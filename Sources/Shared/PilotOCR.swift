import CoreML
import Foundation
import UIKit
import Vision

/// A local observer for the disconnected test. No bundle IDs, app catalogs,
/// fixed coordinates or accessibility-tree queries are used to choose a point.
enum PilotOCR {
    static func read(_ jpeg: Data, refine: Bool = true) -> [PilotWord] {
        guard !jpeg.isEmpty, jpeg.count <= PilotFrame.maximumLocal else { return [] }
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        let first = recognize(jpeg, in: whole)
        // The leading icon in a list is sometimes decoded as the first
        // character. Read the middle separately; Vision coordinates here
        // are relative to this region, not to the original pixel array.
        let center = CGRect(x: 0.185, y: 0.07, width: 0.69, height: 0.85)
        var words = first.compactMap { $0.confident ? $0.word : nil }
        guard refine, !Task.isCancelled else { return words }
        for candidate in recognize(jpeg, in: center) where candidate.confident {
            let point = candidate.word.center
            let row = first.filter { abs($0.word.center.y - point.y) < 12 }
            guard row.contains(where: { !$0.confident && $0.word.label.hasSuffix(candidate.word.label) }),
                  !row.contains(where: { $0.confident && $0.word.label.contains(candidate.word.label) })
            else { continue }
            words.append(candidate.word)
        }
        return words
    }

    private static func recognize(_ jpeg: Data, in region: CGRect) -> [(word: PilotWord, confident: Bool)] {
        let scan = VNRecognizeTextRequest()
        scan.recognitionLevel = .accurate
        scan.minimumTextHeight = 0.003
        scan.recognitionLanguages = ["ja-JP", "en-US"]
        scan.usesLanguageCorrection = false
        scan.regionOfInterest = region
        do {
            // The test runner does not have a background GPU entitlement.
            for (stage, devices) in try scan.supportedComputeStageDevices {
                guard let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false })
                else { return [] }
                scan.setComputeDevice(cpu, for: stage)
            }
            try VNImageRequestHandler(data: jpeg, options: [:]).perform([scan])
        } catch { return [] }
        return (scan.results ?? []).prefix(72).compactMap { observation in
            guard let hit = observation.topCandidates(1).first else { return nil }
            let rect = observation.boundingBox
            let point = PilotPoint(x: Int(((region.minX + rect.midX * region.width) * 1000).rounded()),
                                   y: Int(((1 - region.minY - rect.midY * region.height) * 1000).rounded()))
            guard point.visible, hit.string.utf8.count <= 160 else { return nil }
            return (PilotWord(label: hit.string, center: point), hit.confidence >= 0.35)
        }
    }

    static func unique(_ label: String, in words: [PilotWord]) -> PilotPoint? {
        func key(_ value: String) -> String {
            value.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "ja_JP"))
                .filter { !$0.isWhitespace }
        }
        let term = key(label)
        guard !term.isEmpty else { return nil }
        let found = words.filter { $0.center.visible && key($0.label) == term }
        return found.count == 1 ? found.first?.center : nil
    }
}

/// Each scan belongs to one exact masked JPEG. Start it while the second
/// stability sample is being taken. A late result cannot reach another frame.
@MainActor final class PilotRecognition {
    // Warm up Vision in the runner while the owner chooses. Only generated
    // glyphs are involved. No screen access or permission is requested.
    private static var loading: Task<Void, Never>?

    static func prepare() {
        guard loading == nil else { return }
        let box = CGRect(x: 0, y: 0, width: 238, height: 72)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let sample = UIGraphicsImageRenderer(size: box.size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(box)
            ("文字の読み取り 123" as NSString).draw(at: CGPoint(x: 10, y: 22),
                                                  withAttributes: [.font: UIFont.systemFont(ofSize: 22),
                                                                   .foregroundColor: UIColor.black])
        }
        guard let jpeg = sample.jpegData(compressionQuality: 0.8) else { return }
        loading = Task.detached(priority: .userInitiated) { _ = PilotOCR.read(jpeg, refine: false) }
    }

    private var reader: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var pending: CheckedContinuation<[PilotWord]?, Never>?
    private var finished = false
    private var words: [PilotWord]?

    init(_ jpeg: Data, required: Bool) {
        let end = ContinuousClock.now + .milliseconds(required ? 6000 : 850)
        timer = Task { [weak self] in
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            self?.finish(nil)
        }
        reader = Task.detached(priority: .userInitiated) { [weak self] in
            let result = PilotOCR.read(jpeg, refine: required)
            guard !Task.isCancelled else { return }
            await self?.finish(PilotWord.checked(result))
        }
    }

    func value() async -> [PilotWord]? {
        if finished { return words }
        guard pending == nil, !Task.isCancelled else { return nil }
        return await withCheckedContinuation { pending = $0 }
    }

    func cancel() { finish(nil) }

    private func finish(_ result: [PilotWord]?) {
        guard !finished else { return }
        finished = true
        words = result
        timer?.cancel()
        timer = nil
        reader?.cancel()
        reader = nil
        let continuation = pending
        pending = nil
        continuation?.resume(returning: result)
    }
}

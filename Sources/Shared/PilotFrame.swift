import UIKit

/// Mask everything below the highest keyboard surface, including the
/// suggestion bar. An offscreen hardware-keyboard placeholder must never
/// hide a second, onscreen keyboard from this check.
enum PilotKeyboard: Equatable {
    case hidden, visible(CGFloat), invalid(PilotKeyboardIssue)

    var top: CGFloat? {
        if case .visible(let top) = self { return top }
        return nil
    }

    var failure: PilotKeyboardIssue? {
        if case .invalid(let issue) = self { return issue }
        return nil
    }

    /// Two failed queries never agree, even if they failed the same way.
    func mismatch(with other: Self) -> PilotKeyboardIssue? {
        if let failure = failure ?? other.failure { return failure }
        guard self != other else { return nil }
        return top == nil || other.top == nil ? .visibilityChanged : .positionChanged
    }

    /// A custom input view can be a docked panel in a separate window
    /// without a keyboard role. Geometry is a veto, never typing evidence.
    static func docked(_ box: CGRect, in screen: CGRect) -> Bool {
        guard !screen.isEmpty, !screen.isInfinite, !box.isEmpty, !box.isInfinite else { return false }
        let area = box.intersection(screen)
        return !area.isEmpty && area.width >= screen.width * 0.9 && area.height >= 36 &&
            area.minY > screen.minY + 8 && area.maxY >= screen.maxY - 8
    }

    static func layout(_ frames: [CGRect], in window: CGRect) -> Self {
        guard !frames.isEmpty else { return .hidden }
        guard !window.isEmpty, !window.isInfinite, window.height.isFinite else { return .invalid(.geometry) }
        var edge: CGFloat = 1
        for frame in frames {
            guard !frame.isEmpty, !frame.isInfinite, frame.minY.isFinite, frame.maxY.isFinite
            else { return .invalid(.geometry) }
            if frame.minY >= window.maxY { continue }
            let top = (frame.minY - window.minY - 8) / window.height
            guard (0.1...1).contains(top) else { return .invalid(.geometry) }
            edge = min(edge, top)
        }
        return .visible(edge)
    }
}

/// Captured while the selected app is foreground. iOS can composite overlays
/// on top, so mask the status and home regions before OCR or transmission.
struct PilotFrame {
    static let maximum = 120 * 1024
    static let maximumLocal = 2 * 1024 * 1024
    static let topMask: CGFloat = 0.069
    // Floating tab captions sit at ~95.5% on iPhone 16. Keep them visible
    // when the app has a tab bar, while still covering the home indicator.
    static let bottomMask: CGFloat = 0.047
    static let tabMask: CGFloat = 0.026
    let jpeg: Data
    // A dense image may need a smaller copy for the wire. Keep the
    // original masked detail for local OCR and input review only.
    private let fullSizeJPEG: Data?
    var reviewJPEG: Data { fullSizeJPEG ?? jpeg }
    var reduced: Bool { fullSizeJPEG != nil }
    let size: CGSize
    let keyboardTop: CGFloat?
    let visibleBottom: CGFloat
    private let grid: [UInt8]
    private static let columns = 156
    private static let rows = 324

    /// A local, already masked sample. During a transition only its grid
    /// is needed. Do not spend the sampling window compressing rejected images.
    struct Sample {
        fileprivate let clean: UIImage
        fileprivate let size: CGSize
        fileprivate let visibleBottom: CGFloat
        fileprivate let grid: [UInt8]
        let keyboardTop: CGFloat?

        func encoded() throws -> PilotFrame {
            guard let frame = autoreleasepool(invoking: { PilotFrame(self) }) else { throw PilotBlock.image }
            return frame
        }
    }

    /// A small highlight or ticking label requires another comparison.
    /// Evidence from before a larger change or a different mask is stale.
    struct Stability {
        private var prior: Sample?
        private var confirming = false
        private(set) var openingTimeout: PilotOpeningTimeout = .noSample
        private(set) var keyboardChange: PilotKeyboardIssue?

        /// Only a transition between two valid masks after a field tap can
        /// restart sampling. Neither side counts toward the new stable pair.
        mutating func restart(after issue: PilotKeyboardIssue, expectingKeyboard: Bool) -> Bool {
            guard expectingKeyboard, issue == .visibilityChanged || issue == .positionChanged else { return false }
            self = Self()
            keyboardChange = issue
            return true
        }

        mutating func accept(_ sample: Sample, around point: PilotPoint? = nil, through end: PilotPoint? = nil) -> Bool {
            keyboardChange = nil
            defer { prior = sample }
            guard let prior, sample.size == prior.size, sample.keyboardTop == prior.keyboardTop,
                  sample.visibleBottom == prior.visibleBottom else {
                openingTimeout = prior == nil ? .oneSample : .geometryChanged
                confirming = false
                return false
            }
            let change = PilotFrame.compare(sample.grid, prior.grid, around: point, through: end)
            defer { confirming = change.settled }
            let accepted = change.settled && (point != nil || change.total <= 22 || confirming)
            openingTimeout = accepted ? .finalReview : (change.settled ? .needsConfirmation : .largeChange)
            return accepted
        }
    }

    private static var renderFormat: UIGraphicsImageRendererFormat {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return format
    }

    static func sample(_ original: UIImage, tabBar: Bool = false, keyboardTop: CGFloat? = nil) -> Sample? {
        if let keyboardTop, !(0.1...1).contains(keyboardTop) { return nil }
        let mask = max(tabBar ? Self.tabMask : Self.bottomMask, 1 - (keyboardTop ?? 1))
        let width = original.size.width, height = original.size.height
        guard width >= 280, height > width, height / width < 3, original.imageOrientation == .up else { return nil }
        let output = CGSize(width: 630, height: (630 * height / width).rounded())
        let clean = UIGraphicsImageRenderer(size: output, format: renderFormat).image { draw in
            original.draw(in: CGRect(origin: .zero, size: output))
            UIColor(white: 0.12, alpha: 1).setFill()
            draw.fill(CGRect(x: 0, y: 0, width: output.width, height: output.height * Self.topMask))
            draw.fill(CGRect(x: 0, y: output.height * (1 - mask), width: output.width, height: output.height))
        }
        guard let pixels = clean.cgImage,
              let context = CGContext(data: nil, width: Self.columns, height: Self.rows, bitsPerComponent: 8,
                                      bytesPerRow: Self.columns * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: Self.columns, height: Self.rows))
        guard let bytes = context.data else { return nil }
        let grid = Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self),
                                             count: Self.columns * Self.rows * 4))
        return Sample(clean: clean, size: original.size, visibleBottom: 1 - mask, grid: grid, keyboardTop: keyboardTop)
    }

    init?(_ original: UIImage, tabBar: Bool = false, keyboardTop: CGFloat? = nil) {
        guard let sample = Self.sample(original, tabBar: tabBar, keyboardTop: keyboardTop) else { return nil }
        self.init(sample)
    }

    private init?(_ sample: Sample) {
        (size, keyboardTop, visibleBottom, grid) = (sample.size, sample.keyboardTop, sample.visibleBottom, sample.grid)
        let clean = sample.clean
        var originalJPEG: Data?
        for quality in [0.82, 0.63, 0.44, 0.30] {
            guard let data = clean.jpegData(compressionQuality: quality) else { continue }
            if data.count <= Self.maximum {
                jpeg = data
                fullSizeJPEG = nil
                return
            }
            if originalJPEG == nil, data.count <= Self.maximumLocal { originalJPEG = data }
        }
        // Dense maps and photos can exceed the wire limit even at the
        // lowest normal quality. Resize only the masked image. The safety
        // grid, screen coordinates and local review remain full size.
        guard let originalJPEG else { return nil }
        let output = clean.size
        let format = Self.renderFormat
        for width: CGFloat in [504, 378] {
            let small = CGSize(width: width, height: (width * output.height / output.width).rounded())
            let scaled = UIGraphicsImageRenderer(size: small, format: format).image { _ in
                clean.draw(in: CGRect(origin: .zero, size: small))
            }
            for quality in [0.56, 0.32] {
                if let data = scaled.jpegData(compressionQuality: quality), data.count <= Self.maximum {
                    jpeg = data
                    fullSizeJPEG = originalJPEG
                    return
                }
            }
        }
        return nil
    }

    /// Check the whole screen AND the region to be touched, before each
    /// input. This heuristic cannot prove an action's meaning or success.
    struct Changes {
        let total: Int
        let nearby: Int
        var settled: Bool { total <= 340 && !nearInput }
        var nearInput: Bool { nearby > 9 }
    }

    func matches(_ other: Self) -> Bool {
        guard let diff = changes(from: other) else { return false }
        return diff.total <= 22
    }

    func changes(from other: Self, around focus: PilotPoint? = nil, through end: PilotPoint? = nil) -> Changes? {
        guard size == other.size else { return nil }
        return Self.compare(grid, other.grid, around: focus, through: end)
    }

    private static func compare(_ grid: [UInt8], _ other: [UInt8], around focus: PilotPoint?,
                                through end: PilotPoint?) -> Changes {
        let columns = Self.columns, rows = Self.rows
        let x = (focus?.x ?? 0) * columns / 1000, y = (focus?.y ?? 0) * rows / 1000
        let x2 = end.map { $0.x * columns / 1000 } ?? x
        let y2 = end.map { $0.y * rows / 1000 } ?? y
        // A swipe is axis-aligned. Include the entire path in the local
        // stability test. For a tap this is the original 27 x 23 region.
        let nearX = (min(x, x2) - 13)...(max(x, x2) + 13)
        let nearY = (min(y, y2) - 11)...(max(y, y2) + 11)
        var different = 0, nearby = 0
        for i in stride(from: 0, to: grid.count, by: 4) {
            if abs(Int(grid[i]) - Int(other[i])) > 24 ||
                abs(Int(grid[i+1]) - Int(other[i+1])) > 24 ||
                abs(Int(grid[i+2]) - Int(other[i+2])) > 24 {
                different += 1
                if focus != nil, nearX.contains(i / 4 % columns), nearY.contains(i / 4 / columns) {
                    nearby += 1
                }
            }
        }
        return Changes(total: different, nearby: nearby)
    }
}

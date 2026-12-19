// Independent Vision reader for the offline SDK peer. Only read synthetic JPEGs.
import Foundation
import Vision

let request = VNRecognizeTextRequest()
request.minimumTextHeight = 0.003
request.recognitionLevel = .accurate
request.recognitionLanguages = ["ja-JP", "en-US"]
request.usesLanguageCorrection = false

while let line = readLine(), let jpeg = Data(base64Encoded: line) {
    guard (4...1024 * 1024).contains(jpeg.count), jpeg.starts(with: [0xff, 0xd8]) else { exit(2) }
    try VNImageRequestHandler(data: jpeg, options: [:]).perform([request])
    let rows = (request.results ?? []).compactMap { observed -> [String: Any]? in
        guard let text = observed.topCandidates(1).first?.string else { return nil }
        return ["x": observed.boundingBox.midX, "y": 1 - observed.boundingBox.midY, "value": text]
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: rows))
    FileHandle.standardOutput.write(Data([10]))
}

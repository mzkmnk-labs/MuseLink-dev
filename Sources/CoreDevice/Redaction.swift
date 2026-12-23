import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum Redaction {
    static func render(_ bytes: Data, tree: Tree) throws -> (jpeg: Data, sample: [UInt8]) {
        let masks = try Safety.masks(tree)
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...5000).contains(w), (1...6000).contains(h), w < h,
              abs(Double(w) / Double(h) - tree.width / tree.height) < 0.005,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure.capture }
        let width = min(w, 1080)
        let height = Int((Double(h) / Double(w) * Double(width)).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Failure.capture }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 0, alpha: 1)
        for mask in masks {
            let x = Double(width) / tree.width, y = Double(height) / tree.height
            context.fill(CGRect(x: mask.x * x, y: (tree.height - mask.bottom) * y,
                                width: mask.width * x, height: mask.height * y).integral)
        }
        guard let redacted = context.makeImage() else { throw Failure.capture }
        let output = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure.capture }
        CGImageDestinationAddImage(writer, redacted, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw Failure.capture }
        var sample = [UInt8](repeating: 0, count: 96 * 192)
        try sample.withUnsafeMutableBytes { ptr in
            guard let reduced = CGContext(data: ptr.baseAddress, width: 96, height: 192, bitsPerComponent: 8,
                                          bytesPerRow: 96, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { throw Failure.capture }
            reduced.interpolationQuality = .high
            reduced.draw(redacted, in: CGRect(x: 0, y: 0, width: 96, height: 192))
        }
        return (output as Data, sample)
    }
}

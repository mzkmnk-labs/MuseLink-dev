import UIKit

#if !targetEnvironment(simulator)
#error("Synthetic image fixture requires the dedicated Simulator.")
#endif

/// Reproducible high detail without a saved image or external data.
struct DenseImage {
    let width = 630
    let height = 1366
    var bytes: [UInt8]

    init() {
        var seed: UInt64 = 1
        bytes = [UInt8](repeating: 0, count: width * height)
        for i in bytes.indices {
            seed = seed &* 6364136223846793005 &+ 1
            bytes[i] = UInt8(seed >> 56)
        }
    }

    var image: UIImage {
        let pixels = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                             bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                             provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                             shouldInterpolate: false, intent: .defaultIntent)!
        return UIImage(cgImage: pixels)
    }
}

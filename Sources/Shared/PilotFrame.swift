import UIKit

/// Captured while the selected app is foreground. iOS can composite overlays
/// on top, so mask the status and home regions before OCR or transmission.
struct PilotFrame {
    static let maximum = 120 * 1024
    static let topMask: CGFloat = 0.069
    // Floating tab captions sit at ~95.5% on iPhone 16. Keep them visible
    // when the app has a tab bar, while still covering the home indicator.
    static let bottomMask: CGFloat = 0.047
    static let tabMask: CGFloat = 0.026
    let jpeg: Data
    let size: CGSize
    let keyboardTop: CGFloat?
    let visibleBottom: CGFloat
    private let grid: [UInt8]
    private static let columns = 156
    private static let rows = 324

    init?(_ original: UIImage, tabBar: Bool = false, keyboardTop: CGFloat? = nil) {
        if let keyboardTop, !(0.1...1).contains(keyboardTop) { return nil }
        self.keyboardTop = keyboardTop
        let mask = max(tabBar ? Self.tabMask : Self.bottomMask, 1 - (keyboardTop ?? 1))
        visibleBottom = 1 - mask
        let width = original.size.width, height = original.size.height
        guard width >= 280, height > width, height / width < 3, original.imageOrientation == .up else { return nil }
        size = original.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let output = CGSize(width: 630, height: (630 * height / width).rounded())
        let clean = UIGraphicsImageRenderer(size: output, format: format).image { draw in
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
        grid = Array(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self),
                                         count: Self.columns * Self.rows * 4))
        for quality in [0.82, 0.63, 0.44, 0.30] {
            if let data = clean.jpegData(compressionQuality: quality), data.count <= Self.maximum {
                jpeg = data
                return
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
            if abs(Int(grid[i]) - Int(other.grid[i])) > 24 ||
                abs(Int(grid[i+1]) - Int(other.grid[i+1])) > 24 ||
                abs(Int(grid[i+2]) - Int(other.grid[i+2])) > 24 {
                different += 1
                if focus != nil, nearX.contains(i / 4 % columns), nearY.contains(i / 4 / columns) {
                    nearby += 1
                }
            }
        }
        return Changes(total: different, nearby: nearby)
    }
}

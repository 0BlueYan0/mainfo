import Foundation
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

/// The picture of a quest, decoded. A `CGImage` never changes, so it may cross actors.
struct QuestImage: @unchecked Sendable {
    #if canImport(ImageIO)
    let image: CGImage
    #endif

    static let limit = 64 * 1024
    static let side = 1...64

    /// Looks at the bytes before anything decodes them, so that a huge picture is never opened, nor
    /// one that was cut off.
    static func isPicture(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(limit + 1))
        guard bytes.count <= limit, bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
            return false
        }
        var at = 8
        var pixels = false
        while at + 12 <= bytes.count {
            let length = bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
            let type = String(decoding: bytes[at + 4..<at + 8], as: UTF8.self)
            guard length <= bytes.count - at - 12 else { return false }
            if at == 8 {
                // The header comes first and starts with the width and the height.
                guard type == "IHDR", length == 13 else { return false }
                let width = bytes[at + 8..<at + 12].reduce(0) { $0 << 8 | Int($1) }
                let height = bytes[at + 12..<at + 16].reduce(0) { $0 << 8 | Int($1) }
                guard width == height, side.contains(width) else { return false }
            }
            if type == "IDAT" { pixels = true }
            at += length + 12
            if type == "IEND" { return pixels && at == bytes.count }
        }
        return false
    }

    /// `nil` for anything that is not a small, square and whole PNG.
    static func decode(_ data: Data) -> QuestImage? {
        guard isPicture(data) else { return nil }
        #if canImport(ImageIO)
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, options),
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
            side.contains(image.width), image.width == image.height,
            // Drawn here, so that broken pixels fail here and not on screen.
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage().map { QuestImage(image: $0) }
        #else
        // Without ImageIO only the bytes can be looked at.
        return QuestImage()
        #endif
    }
}

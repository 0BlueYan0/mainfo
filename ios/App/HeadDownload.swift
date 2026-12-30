import Foundation
import MainfoKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

// Compiled into the notification extension too.

#if canImport(ImageIO)
/// A decoded head. A `CGImage` never changes, so it may cross actors.
struct HeadImage: @unchecked Sendable { let cgImage: CGImage }

extension HeadPicture {
    static func decode(_ data: Data) -> HeadImage? {
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard isHead(data), let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, options),
            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
            image.width == 8, image.height == 8,
            // Drawn here, so that broken pixels fail here and not on screen.
            let context = CGContext(
                data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        return context.makeImage().map { HeadImage(cgImage: $0) }
    }

    /// The head as a larger PNG with sharp edges, for where the system does the drawing.
    static func enlarged(_ head: HeadImage) -> Data? {
        let side = 128
        guard
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .none
        context.draw(head.cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        let data = NSMutableData()
        guard let image = context.makeImage(),
            let file = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(file, image, nil)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}
#endif

/// What the app takes for a head: a small, whole PNG of 8 by 8.
enum HeadPicture {
    static let limit = 16 * 1024

    struct TooLarge: Error {}

    /// Looks at the bytes before anything decodes them, so that a huge picture is never opened.
    static func isHead(_ data: Data) -> Bool {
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
                guard type == "IHDR", length == 13,
                    Array(bytes[at + 8..<at + 16]) == [0, 0, 0, 8, 0, 0, 0, 8]
                else { return false }
            }
            if type == "IDAT" { pixels = true }
            at += length + 12
            if type == "IEND" { return pixels && at == bytes.count }
        }
        return false
    }

    /// Whether a view at `frame`, in the space of its scroll view, is in the part that shows.
    /// Without a scroll view there is no such part to be outside of.
    static func inSight(_ frame: CGRect, of viewport: CGSize?) -> Bool {
        guard let viewport else { return true }
        // By hand, since rows that only touch an edge are not in sight.
        return frame.maxX > 0 && frame.minX < viewport.width
            && frame.maxY > 0 && frame.minY < viewport.height
    }

    /// Gives up as soon as there is more than that, without waiting for the rest.
    static func collect<Bytes: AsyncSequence>(
        _ bytes: Bytes, upTo limit: Int = limit
    ) async throws -> Data where Bytes.Element == UInt8 {
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw TooLarge() }
            data.append(byte)
        }
        return data
    }
}

/// The download from mc-heads.net, a third party. It gets the code of a skin and nothing else: not
/// the token, not a name, not a cookie.
struct HeadDownload: Sendable {
    static let timeout: TimeInterval = 15

    static func request(for code: String) -> URLRequest? {
        guard SkinCode.isValid(code), let url = URL(string: "https://mc-heads.net/avatar/\(code)/8")
        else { return nil }
        return URLRequest(url: url, timeoutInterval: timeout)
    }

    #if canImport(Darwin)
    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        return configuration
    }

    /// Lives as long as the app or the extension, like the one owner it has there.
    private let session: URLSession
    private let timeout: TimeInterval

    /// `timeout` is for all of a download.
    init(timeout: TimeInterval = HeadDownload.timeout) {
        let configuration = Self.configuration
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        self.timeout = timeout
    }

    func head(_ code: String) async throws -> Data {
        guard var request = Self.request(for: code) else { throw URLError(.badURL) }
        request.timeoutInterval = timeout
        return try await data(for: request)
    }

    func data(for request: URLRequest) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request)
        // Ends the transfer when it is given up half way.
        defer { bytes.task.cancel() }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try await HeadPicture.collect(bytes)
    }
    #endif
}

#if canImport(Darwin)
/// `URLSession` would repeat the `Authorization` header to wherever a redirect points, and would
/// let a picture of a head come from another site.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
#endif

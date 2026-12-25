import CoreGraphics
import Foundation
import ImageIO

/// A page of a Mihon extension that handles its pictures in its own client: some sites cut a page into strips, and the
/// extension puts them back in order as the picture loads. The app loads pages itself, so it hands each one to the
/// extension afterwards (`TachiyomiSession`'s "image"). The extension answers which part goes where, and the
/// app draws it: the embedded JVM has no JPEG or WebP decoder, and pixels are slow there.
enum TachiyomiPage {
    /// The page as the extension leaves it. One it can't handle here stays as the site sent it, as before; a busy or
    /// stopped runtime throws, so a page still scrambled isn't kept in the cache for that.
    static func handled(_ data: Data, key: String, url: String, type: String?) async throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("extension-page-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("page")
        try data.write(to: file)
        let size = size(of: data)
        let value: [String: Any]
        do {
            value = try await TachiyomiHost.request(key: key, params: [
                "op": "image", "url": url, "file": file.path, "type": type ?? "",
                "width": String(size?.width ?? 0), "height": String(size?.height ?? 0),
            ])
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || error is PluginQueue.Failure { throw error }
            return data
        }
        guard value["changed"] as? Bool == true else { return data }
        if let drawing = value["drawing"] as? [String: Any] {
            guard let page = MangaImages.decode(data), let drawn = draw(drawing, page: page), let encoded = MangaImages.encode(drawn) else { return data }
            return encoded
        }
        return (value["file"] as? String).flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) } ?? data
    }

    private static func size(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    /// Draws the parts the extension listed, each `[left, top, right, bottom]` of the page and then of the result,
    /// from the top left corner.
    static func draw(_ drawing: [String: Any], page: CGImage) -> CGImage? {
        guard let width = MangaValue.int(drawing["width"]), let height = MangaValue.int(drawing["height"]),
              width > 0, height > 0, width <= 64 << 20 / height,
              let parts = drawing["parts"] as? [[Any]], !parts.isEmpty,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for part in parts {
            let edges = part.compactMap { MangaValue.double($0) }.map { CGFloat($0) }
            guard edges.count == 8 else { return nil }
            let from = CGRect(x: edges[0], y: edges[1], width: edges[2] - edges[0], height: edges[3] - edges[1])
            let to = CGRect(x: edges[4], y: CGFloat(height) - edges[7], width: edges[6] - edges[4], height: edges[7] - edges[5])
            guard from.width > 0, from.height > 0, to.width > 0, to.height > 0, let piece = page.cropping(to: from) else { continue }
            context.interpolationQuality = from.size == to.size ? .none : .high
            context.draw(piece, in: to)
        }
        return context.makeImage()
    }
}

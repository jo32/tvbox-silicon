import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// AI Coloring: a black-and-white page coloured by the image model behind the viewer's own API key (Settings ›
/// Assistant). The model's answer gives only the colour: every line and letter shown is the page's own, so a word the
/// model redrew wrongly never reaches the page.
public enum MangaColoring {
    /// Where pages are sent, worked out from the assistant's connection.
    public struct Service: Equatable, Sendable {
        enum Wire: Sendable { case openAI, openRouter }
        /// The server's name as the viewer knows it, for the question before the first page is sent.
        public let name: String
        public let model: String
        let url: URL
        let base: URL
        let wire: Wire
    }

    /// Nil for a connection with no image model this app can ask: the ChatGPT sign-in, and the presets that only chat.
    /// A server typed in by hand is asked as OpenAI's, which is what such servers copy.
    public static func service(for connection: AgentConnection?) -> Service? {
        guard case .apiKey(let key) = connection, let host = key.baseURL.host()?.lowercased() else { return nil }
        switch key.provider {
        case .openRouter:
            return Service(name: "OpenRouter", model: "openai/gpt-image-2.6-flare", url: key.baseURL.appending(path: "images"), base: key.baseURL, wire: .openRouter)
        case .openAI:
            return Service(name: "OpenAI", model: "gpt-image-2.6-flare", url: key.baseURL.appending(path: "images/edits"), base: key.baseURL, wire: .openAI)
        case .custom:
            // The presets' own servers with another API type chosen still have no image model.
            guard !APIKeyProvider.allCases.contains(where: { ![.openAI, .openRouter, .custom].contains($0) && $0.connection?.baseURL.host() == host }) else { return nil }
            if host == "openrouter.ai" {
                return Service(name: "OpenRouter", model: "openai/gpt-image-2.6-flare", url: key.baseURL.appending(path: "images"), base: key.baseURL, wire: .openRouter)
            }
            return Service(name: host, model: "gpt-image-2.6-flare", url: key.baseURL.appending(path: "images/edits"), base: key.baseURL, wire: .openAI)
        default: return nil
        }
    }

    static let prompt = """
    Colour this black-and-white comic page the way a professional colourist would. Only add colour: keep every line, panel \
    border, speech bubble, letter and the composition exactly where they are, at the same size. Keep speech bubbles and the \
    gaps between panels white. Use natural skin, varied hair and clothing colours, coloured backgrounds, and the same colours \
    for the same character in every panel.
    """

    /// The picture sizes every service takes; a page is centred on the nearest one with white around it.
    public struct Canvas: Equatable, Sendable {
        public let width: Int, height: Int
        var ratio: String { width == height ? "1:1" : width < height ? "2:3" : "3:2" }
        /// Where the page sits, in pixels from the top left.
        public let page: CGRect
    }

    /// Nil for a strip too long or too wide to be sent whole: its details would be lost.
    public static func canvas(width: Int, height: Int) -> Canvas? {
        guard width > 0, height > 0 else { return nil }
        let aspect = Double(width) / Double(height)
        guard aspect > 0.4, aspect < 2.5 else { return nil }
        let size = aspect < 0.82 ? (1024, 1536) : aspect > 1.22 ? (1536, 1024) : (1024, 1024)
        let scale = min(Double(size.0) / Double(width), Double(size.1) / Double(height))
        let w = (Double(width) * scale).rounded(), h = (Double(height) * scale).rounded()
        return Canvas(width: size.0, height: size.1, page: CGRect(x: ((Double(size.0) - w) / 2).rounded(), y: ((Double(size.1) - h) / 2).rounded(), width: w, height: h))
    }

    // MARK: Asking

    static func body(_ service: Service, canvas: Canvas, picture: Data) -> JSONValue {
        let address = "data:image/jpeg;base64," + picture.base64EncodedString()
        switch service.wire {
        case .openAI:
            return .object(["model": .string(service.model), "prompt": .string(prompt), "images": .array([.object(["image_url": .string(address)])]),
                            "size": .string("\(canvas.width)x\(canvas.height)"), "quality": .string("medium"), "output_format": .string("jpeg"), "n": .number(1)])
        case .openRouter:
            return .object(["model": .string(service.model), "prompt": .string(prompt),
                            "input_references": .array([.object(["type": .string("image_url"), "image_url": .object(["url": .string(address)])])]),
                            "aspect_ratio": .string(canvas.ratio), "quality": .string("medium"), "output_format": .string("jpeg"), "n": .number(1)])
        }
    }

    static func picture(in answer: Data) throws -> Data {
        let json = try? JSONDecoder().decode(JSONValue.self, from: answer)
        guard let text = json?["data"]?.array?.first?["b64_json"]?.string, let data = Data(base64Encoded: text) else {
            throw AgentFailure(.invalidResponse, L10n.text("The server's answer couldn't be read."))
        }
        return data
    }

    /// `page` in colour, at its own size. Throws `AgentFailure`.
    public static func color(_ page: CGImage, with service: Service, secrets: any AgentSecretStore = AgentKeychain(), session: URLSession = .shared) async throws -> CGImage {
        guard let canvas = canvas(width: page.width, height: page.height) else {
            throw AgentFailure(.unsupported, L10n.text("This page is too long to color."))
        }
        guard let sent = placed(page, on: canvas), let picture = jpeg(sent) else { throw AgentFailure(.unsupported, L10n.text("This page could not be shown.")) }
        let started = Date()
        do {
            var request = try await AgentHTTP.request(service.url, body: body(service, canvas: canvas, picture: picture)) { secrets.apiKey(for: service.base) }
            request.timeoutInterval = 240
            let (data, response) = try await BoundedHTTPData.load(request, session: session, maximumBytes: 32_000_000)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw AgentFailures.failure(status: status, body: data) }
            let answer = try Self.picture(in: data)
            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithData(answer as CFData, nil), let colored = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let cut = colored.cropping(to: canvas.page.applying(.init(scaleX: CGFloat(colored.width) / CGFloat(canvas.width),
                                                                              y: CGFloat(colored.height) / CGFloat(canvas.height)))),
                  let result = apply(cut, to: page) else { throw AgentFailure(.invalidResponse, L10n.text("The server's answer couldn't be read.")) }
            Diagnostics.shared.record(.info, "manga", "colored page \(page.width)x\(page.height) model=\(service.model) \(AgentHTTP.elapsed(started))")
            return result
        } catch {
            let failure = AgentFailures.failure(error)
            if failure.kind != .cancelled {
                Diagnostics.shared.record(.warning, "manga", "page coloring failed kind=\(failure.kind.rawValue) status=\(failure.status.map(String.init) ?? "-") code=\(failure.code ?? "-")")
            }
            throw failure
        }
    }

    // MARK: Pixels

    private static func placed(_ page: CGImage, on canvas: Canvas) -> CGImage? {
        guard let context = context(canvas.width, canvas.height) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
        context.interpolationQuality = .high
        context.draw(page, in: CGRect(x: canvas.page.minX, y: CGFloat(canvas.height) - canvas.page.maxY, width: canvas.page.width, height: canvas.page.height))
        return context.makeImage()
    }

    public static func jpeg(_ image: CGImage, quality: Double = 0.9) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func context(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    private static func pixels(_ image: CGImage, _ width: Int, _ height: Int) -> [UInt8]? {
        guard let context = context(width, height) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.data.map { Array(UnsafeBufferPointer(start: $0.assumingMemoryBound(to: UInt8.self), count: width * height * 4)) }
    }

    /// Whether a page is in colour already (a cover, a colour page, a webtoon): there is nothing to add.
    public static func isColored(_ page: CGImage) -> Bool {
        guard let pixels = pixels(page, 48, 48) else { return false }
        // Yellowed paper is one tint all over; colour is where pixels differ from the page's own tint.
        var mean = [0.0, 0.0]
        for at in stride(from: 0, to: pixels.count, by: 4) {
            mean[0] += Double(pixels[at]) - Double(pixels[at + 1]); mean[1] += Double(pixels[at + 2]) - Double(pixels[at + 1])
        }
        mean = mean.map { $0 / 2304 }
        var colored = 0
        for at in stride(from: 0, to: pixels.count, by: 4) {
            let red = Double(pixels[at]) - Double(pixels[at + 1]) - mean[0], blue = Double(pixels[at + 2]) - Double(pixels[at + 1]) - mean[1]
            if abs(red) + abs(blue) > 36 { colored += 1 }
        }
        return colored * 100 > 2304 * 6
    }

    /// `colored`'s colour under `page`'s drawing: the hue of each spot, and how light the colouring made that part of the
    /// page, taken over an area wider than a letter so nothing the model wrote shows through.
    static func apply(_ colored: CGImage, to page: CGImage) -> CGImage? {
        let width = page.width, height = page.height
        // A soft copy: small, then drawn large again.
        let small = (max(8, width / 10), max(8, height / 10))
        func soft(_ image: CGImage) -> [UInt8]? {
            guard let context = context(small.0, small.1) else { return nil }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: small.0, height: small.1))
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: small.0, height: small.1))
            return context.makeImage().flatMap { pixels($0, width, height) }
        }
        guard let own = pixels(page, width, height), let tint = pixels(colored, width, height), let softOwn = soft(page), let softTint = soft(colored),
              let output = context(width, height), let data = output.data else { return nil }
        let out = data.assumingMemoryBound(to: UInt8.self)
        func light(_ pixels: UnsafeBufferPointer<UInt8>, _ at: Int) -> Float {
            0.299 * Float(pixels[at]) + 0.587 * Float(pixels[at + 1]) + 0.114 * Float(pixels[at + 2])
        }
        own.withUnsafeBufferPointer { own in tint.withUnsafeBufferPointer { tint in softOwn.withUnsafeBufferPointer { softOwn in softTint.withUnsafeBufferPointer { softTint in
            for at in stride(from: 0, to: width * height * 4, by: 4) {
                let drawn = light(own, at)
                let ratio = min(1.25, max(0.4, (light(softTint, at) + 12) / (light(softOwn, at) + 12)))
                let shown = min(255, drawn * ratio), hue = light(tint, at)
                // Ink stays ink: colour fades out of the darkest lines.
                let strength = min(1, max(0, (shown - 10) / 60))
                for channel in 0..<3 {
                    let value = shown + (Float(tint[at + channel]) - hue) * strength
                    out[at + channel] = UInt8(min(255, max(0, value)))
                }
                out[at + 3] = 255
            }
        } } } }
        return output.makeImage()
    }
}

#if DEBUG
extension MangaColoring {
    /// A made-up colouring, for screenshots without a key: washes of colour laid under the page's own lines.
    public static func sample(_ page: CGImage) -> CGImage? {
        guard let context = context(page.width, page.height) else { return nil }
        let columns = 3, rows = 4
        for row in 0..<rows {
            for column in 0..<columns {
                let hue = Double((row * 5 + column * 3) % 12) / 12 * 2 * .pi
                context.setFillColor(CGColor(srgbRed: 0.72 + 0.26 * cos(hue), green: 0.72 + 0.22 * cos(hue - 2.1), blue: 0.72 + 0.26 * cos(hue - 4.2), alpha: 1))
                context.fill(CGRect(x: page.width * column / columns, y: page.height * row / rows, width: page.width / columns + 1, height: page.height / rows + 1))
            }
        }
        context.setBlendMode(.multiply)
        context.draw(page, in: CGRect(x: 0, y: 0, width: page.width, height: page.height))
        return context.makeImage().flatMap { apply($0, to: page) }
    }
}
#endif

/// Pages already coloured, kept on disk rather than in memory. In Caches, at most `budget`; the ones longest unused go first.
public struct MangaColoredPages: Sendable {
    public static let shared = MangaColoredPages(folder: URL.cachesDirectory.appending(path: "com.tvbox.yingxia/MangaColors", directoryHint: .isDirectory))
    /// Coloured on the device, which can do it again: gone after three days unused.
    public static let device = MangaColoredPages(folder: URL.cachesDirectory.appending(path: "com.tvbox.yingxia/MangaColorsDevice", directoryHint: .isDirectory),
                                                 budget: 200 << 20, life: 3 * 86_400)
    let folder: URL
    var budget = 400 << 20
    /// How long a page stays after it was last shown; nil for one a service was paid for.
    var life: TimeInterval?

    private func file(_ key: String) -> URL { folder.appending(path: PluginChecksum.sha256(Data(key.utf8)) + ".jpg") }

    public func has(_ key: String) -> Bool { FileManager.default.fileExists(atPath: file(key).path) }

    public func clear() { try? FileManager.default.removeItem(at: folder) }

    public func image(_ key: String) -> CGImage? {
        let url = file(key)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    public func keep(_ image: CGImage, _ key: String) {
        guard let data = MangaColoring.jpeg(image) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file(key), options: .atomic)
        trim()
    }

    public func trim() {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) else { return }
        let oldest = life.map { Date(timeIntervalSinceNow: -$0) } ?? .distantPast
        let sized = files.compactMap { url -> (URL, Int, Date)? in
            guard let values = try? url.resourceValues(forKeys: keys), let size = values.fileSize else { return nil }
            return (url, size, values.contentModificationDate ?? .distantPast)
        }
        var total = sized.reduce(0) { $0 + $1.1 }
        for (url, size, used) in sized.sorted(by: { $0.2 < $1.2 }) where total > budget || used < oldest {
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }
}

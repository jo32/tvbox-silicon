import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The widgets' folder in the App Group container:
///
///     Widgets/shared.json             WidgetSharedSnapshot
///     Widgets/profiles/<id>.json      WidgetProfileSnapshot, one per profile
///     Widgets/nowplaying.json         WidgetNowPlaying
///     Widgets/images/<sha256>         thumbnails, at most 300 px
public struct WidgetStorage: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// The Info.plist key with the app's App Group (project.yml).
    public static let groupKey = "YingxiaAppGroup"

    /// The groups to try: AltStore and SideStore re-sign sideloaded apps with groups of their own and list them under
    /// `ALTAppGroups`; otherwise the app's own.
    public static func groupIdentifiers(info: [String: Any]) -> [String] {
        var groups = (info["ALTAppGroups"] as? [String]) ?? []
        if let own = info[groupKey] as? String, !own.isEmpty, !own.contains("$(") { groups.append(own) }
        return groups
    }

    /// The container both the app and its widget extension can use, or nil without one (an unsigned build).
    public static func appGroup(bundle: Bundle = .main) -> WidgetStorage? {
        for group in groupIdentifiers(info: bundle.infoDictionary ?? [:]) {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
                return WidgetStorage(root: url.appendingPathComponent("Widgets", isDirectory: true))
            }
        }
        return nil
    }

    // MARK: Files

    public var sharedFile: URL { root.appendingPathComponent("shared.json") }
    public var nowPlayingFile: URL { root.appendingPathComponent("nowplaying.json") }
    public var profilesFolder: URL { root.appendingPathComponent("profiles", isDirectory: true) }
    public var imagesFolder: URL { root.appendingPathComponent("images", isDirectory: true) }

    public func profileFile(_ id: String) -> URL {
        profilesFolder.appendingPathComponent(Self.safeName(id) + ".json")
    }

    /// A profile id as a file name: letters, digits, - and _ as they are, anything else hashed.
    static func safeName(_ id: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        if !id.isEmpty, id.count <= 64, id.unicodeScalars.allSatisfy(allowed.contains) { return id }
        return "h-" + hash(id).prefix(32)
    }

    public func readShared() -> WidgetSharedSnapshot? { read(sharedFile) }
    public func readProfile(_ id: String) -> WidgetProfileSnapshot? { read(profileFile(id)) }
    public func readNowPlaying() -> WidgetNowPlaying? { read(nowPlayingFile) }

    public func write(_ snapshot: WidgetSharedSnapshot) throws { try write(snapshot, to: sharedFile) }
    public func write(_ snapshot: WidgetProfileSnapshot) throws { try write(snapshot, to: profileFile(snapshot.profile.id)) }
    public func write(_ nowPlaying: WidgetNowPlaying) throws { try write(nowPlaying, to: nowPlayingFile) }

    /// Removes the snapshots of profiles that are gone.
    public func removeProfiles(except ids: Set<String>) {
        let keep = Set(ids.map { Self.safeName($0) + ".json" })
        for file in (try? FileManager.default.contentsOfDirectory(at: profilesFolder, includingPropertiesForKeys: nil)) ?? []
        where !keep.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func read<T: Decodable>(_ file: URL) -> T? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? Self.decoder.decode(T.self, from: data)
    }

    private func write<T: Encodable>(_ value: T, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder.encode(value).write(to: file, options: .atomic)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    // MARK: Images

    /// A thumbnail's file name for its source (an image address, or any key that names it).
    public static func imageName(for key: String) -> String { String(hash(key).prefix(40)) }

    public func imageFile(_ name: String) -> URL { imagesFolder.appendingPathComponent(name) }

    public func hasImage(_ name: String) -> Bool { FileManager.default.fileExists(atPath: imageFile(name).path) }

    public func saveImage(_ data: Data, name: String) throws {
        try FileManager.default.createDirectory(at: imagesFolder, withIntermediateDirectories: true)
        try data.write(to: imageFile(name), options: .atomic)
    }

    /// Deletes the thumbnails no snapshot names any more.
    public func removeImages(keeping names: Set<String>) {
        for file in (try? FileManager.default.contentsOfDirectory(at: imagesFolder, includingPropertiesForKeys: nil)) ?? []
        where !names.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Every thumbnail the snapshots on disk name.
    public func referencedImages() -> Set<String> {
        var names = Set<String>()
        if let shared = readShared() {
            for item in shared.comics + shared.novels + shared.airingToday { if let image = item.image { names.insert(image) } }
        }
        for file in (try? FileManager.default.contentsOfDirectory(at: profilesFolder, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: file), let profile = try? Self.decoder.decode(WidgetProfileSnapshot.self, from: data) else { continue }
            for item in profile.watching + profile.favorites + profile.upNext + profile.channels + profile.likedSongs {
                if let image = item.image { names.insert(image) }
            }
        }
        if let image = readNowPlaying()?.image { names.insert(image) }
        return names
    }

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Thumbnails: small enough for a widget's memory limit (about 30 MB), sharp enough for a 2x/3x poster.
public enum WidgetImages {
    public static let maxPixels = 300

    /// A thumbnail of encoded image data: JPEG, or PNG when it has transparency (channel logos).
    public static func thumbnail(_ data: Data, maxPixels: Int = maxPixels) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary) else { return nil }
        return encode(image, maxPixels: maxPixels)
    }

    /// An image already decoded, scaled down to `maxPixels` if it is bigger, then encoded.
    public static func encode(_ image: CGImage, maxPixels: Int = maxPixels) -> Data? {
        let alpha: Bool = switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
        let scaled = scale(image, maxPixels: maxPixels, alpha: alpha) ?? image
        let type = (alpha ? UTType.png : UTType.jpeg).identifier as CFString
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, scaled, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static func scale(_ image: CGImage, maxPixels: Int, alpha: Bool) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > maxPixels else { return nil }
        let ratio = Double(maxPixels) / Double(longest)
        let width = max(1, Int((Double(image.width) * ratio).rounded())), height = max(1, Int((Double(image.height) * ratio).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// A saved thumbnail, decoded.
    public static func load(_ file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

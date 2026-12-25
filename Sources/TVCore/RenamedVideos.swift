import Foundation

/// Videos kept on a drive under an ending that isn't a video's ("第1集.pw", #9954), so the drive leaves them alone. Cloud
/// Files goes by a file's name, so they were dimmed and did nothing. A large file with an ending nobody knows can be
/// tapped: its first bytes say what it is, and it plays under its name with that container's ending added, which every
/// later step (the drive's link, the repackager, Playback History) reads as it does any other file's.
extension CloudFile {
    /// Large, and no kind of file this app or a computer names that way.
    public var mayBeVideo: Bool {
        !isFolder && kind == .other && size >= 10_000_000 && !isBook && !Self.knownEndings.contains((name as NSString).pathExtension.lowercased())
    }

    private static let knownEndings: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "cab", "cbz", "cbr", "cb7", "cbt", "001", "z01", "r00",
        "exe", "msi", "dmg", "pkg", "apk", "apks", "xapk", "ipa", "deb", "rpm", "appimage", "jar", "dll", "img", "vhd", "vmdk", "qcow2", "esd", "wim", "gho",
        "doc", "docx", "xls", "xlsx", "csv", "ppt", "pptx", "key", "pages", "numbers", "pdf", "mobi", "azw", "azw3", "json", "xml", "log", "sql", "db", "sqlite",
        "psd", "ai", "sketch", "fig", "blend", "raw", "cr2", "cr3", "nef", "arw", "dng", "ttf", "otf", "ttc",
        "torrent", "aria2", "xltd", "td", "part", "crdownload", "downloading", "bak", "safetensors", "gguf", "ckpt", "pt", "dsf", "dff", "cue", "mka",
    ]

    /// This file under its name with a container's ending added.
    func named(as container: String) -> CloudFile {
        CloudFile(id: id, name: name + "." + container, isFolder: isFolder, size: size, modified: modified, artwork: artwork, title: title, watched: watched)
    }
}

extension CloudFiles {
    /// The ending of the video container a file starts with these bytes in; nil for anything else.
    static func container(_ head: Data) -> String? {
        let bytes = [UInt8](head)
        guard bytes.count >= 16 else { return nil }
        func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
        if text(4..<8) == "ftyp" { return text(8..<12) == "qt  " ? "mov" : text(8..<11) == "M4A" ? nil : "mp4" }
        if bytes.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return "mkv" }
        // One 0x47 can start anything: a transport stream has one every 188 bytes (192 on a Blu-ray).
        if bytes.count > 376, bytes[0] == 0x47, bytes[188] == 0x47, bytes[376] == 0x47 { return "ts" }
        if bytes.count > 388, bytes[4] == 0x47, bytes[196] == 0x47, bytes[388] == 0x47 { return "m2ts" }
        if text(0..<4) == "RIFF", text(8..<12) == "AVI " { return "avi" }
        if text(0..<3) == "FLV" { return "flv" }
        if bytes.starts(with: [0x30, 0x26, 0xB2, 0x75]) { return "wmv" }
        if text(0..<4) == ".RMF" { return "rmvb" }
        if bytes.starts(with: [0x00, 0x00, 0x01, 0xBA]) { return "mpg" }
        return nil
    }

    /// `file` under the name it plays by, from its first bytes on the drive.
    public static func identified(_ file: CloudFile, in drive: CloudFilesDrive) async throws -> CloudFile {
        var components = URLComponents()
        components.scheme = scheme; components.host = "file"
        components.queryItems = [URLQueryItem(name: "drive", value: drive.key), URLQueryItem(name: "id", value: file.id),
                                 URLQueryItem(name: "name", value: file.name)]
        guard let address = components.url else { throw TVError.invalidURL }
        let found = container(try await head(try await source(address)))
        let ending = (file.name as NSString).pathExtension
        Diagnostics.shared.record(.info, "files", "\(drive.key.prefix { $0 != "." }) unknown ending=\(ending) is=\(found ?? "-")")
        guard let found, drive.plays(file.named(as: found)) else { throw CloudFilesError.unsupportedFormat(ending) }
        return file.named(as: found)
    }

    /// The first bytes of a drive's file, and no more of it: a server that ignores the range is left after them.
    static func head(_ source: CloudStreams.Source, count: Int = 512, session: URLSession = .shared) async throws -> Data {
        if source.url.isFileURL {
            let file = try FileHandle(forReadingFrom: source.url)
            defer { try? file.close() }
            return try file.read(upToCount: count) ?? Data()
        }
        var request = URLRequest(url: source.url, timeoutInterval: 20)
        for (name, value) in source.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=0-\(count - 1)", forHTTPHeaderField: "Range")
        let (bytes, response) = try await session.httpBytes(for: request)
        defer { bytes.task.cancel() }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw TVError.http(http.statusCode) }
        var head = Data()
        for try await byte in bytes {
            head.append(byte)
            if head.count == count { break }
        }
        return head
    }

    /// A folder's files with the ones named like `played` ("第1集.pw.mp4") under names that play too, so the next episode
    /// follows. They are taken for the same container, as a series renamed together is.
    public static func renamed(_ files: [CloudFile], like played: String) -> [CloudFile] {
        let container = (played as NSString).pathExtension
        let ending = ((played as NSString).deletingPathExtension as NSString).pathExtension.lowercased()
        guard !ending.isEmpty, files.contains(where: { $0.mayBeVideo && $0.name + "." + container == played }) else { return files }
        return files.map { $0.mayBeVideo && ($0.name as NSString).pathExtension.lowercased() == ending ? $0.named(as: container) : $0 }
    }
}

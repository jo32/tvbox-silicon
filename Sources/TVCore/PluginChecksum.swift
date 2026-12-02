import Foundation
import CryptoKit

/// Local content identity shared by download artifacts and Java conversion caches.
enum PluginChecksum {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func md5(_ data: Data) -> String {
        Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// The MD5s subscriptions declare for their plugins: a JAR's `address;md5;<hex>` and a CatPawOpen bundle's
/// `index.js.md5`. As in TVBox, a declared MD5 names the plugin's current version: `PluginDownloads` downloads a stored
/// copy that doesn't match again instead of running it (#3455). A fresh download that still doesn't match runs, with a
/// warning in the log: subscriptions often update a JAR but not its MD5, and TVBox runs those too.
final class DeclaredChecksums: @unchecked Sendable {
    static let shared = DeclaredChecksums()
    private let lock = NSLock()
    private var values: [URL: String] = [:]

    /// Notes the MD5 that `checksum` declares for `url`, when it is a well-formed one.
    func declare(_ checksum: String, for url: URL) {
        let md5 = checksum.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard md5.count == 32, md5.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return }
        lock.withLock {
            if values.count > 1_000 { values.removeAll() }
            values[url] = md5
        }
    }
    func md5(for url: URL) -> String? { lock.withLock { values[url] } }
}

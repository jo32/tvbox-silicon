#if DEBUG
import SwiftUI
import TVCore

/// QA for the listener's own servers and folders, for screenshots on throwaway simulators and isolated Mac runs:
/// `-qaMusicServer "http://127.0.0.1:4590|user|password"` adds that server at launch (once);
/// `-qaMusicLocalFolder <path>` adds a folder by path (iOS simulator and Mac);
/// `-qaMusicOwnPage server|local|serverArtist|localArtist` opens that page on the Music page;
/// `-qaMusicOwnSection <section>` picks the list a server or local page opens on;
/// `-qaMusicOwnQuery <text>` searches there; `-qaMusicOwnPlay 1` plays the first song listed;
/// `-qaMusicServerEditor 1` opens the first server's editor in Music Settings (with `-qaMusicSettings 1`).
@MainActor enum MusicOwnQA {
    private static var didSetUp = false
    static var defaults: UserDefaults { .standard }

    static func setUp() async {
        guard !didSetUp else { return }
        didSetUp = true
        // QA's Keychain is kept in memory: a server saved by an earlier run has lost its password, and signs in again.
        let saved = MusicServerLibrary.shared.servers.first
        if let spec = defaults.string(forKey: "qaMusicServer"), saved.map({ MusicServerLibrary.shared.client($0.id) == nil }) ?? true {
            let parts = spec.components(separatedBy: "|")
            if parts.count == 3 {
                do {
                    try await MusicServerLibrary.shared.save(saved ?? MusicServer(name: "", address: parts[0], username: parts[1]), password: parts[2])
                } catch {
                    Diagnostics.shared.record(.warning, "music", "qa server: \(error)")
                }
            }
        }
        if let path = defaults.string(forKey: "qaMusicLocalFolder"), MusicLocalLibrary.isAvailable,
           !MusicLocalLibrary.shared.folders.contains(where: { $0.path == URL(fileURLWithPath: path).standardizedFileURL.path }) {
            try? MusicOwnModel.shared.addFolder(URL(fileURLWithPath: path, isDirectory: true))
        }
    }

    static var page: String? { defaults.string(forKey: "qaMusicOwnPage") }
    static var section: String? { defaults.string(forKey: "qaMusicOwnSection") }
    static var query: String? { defaults.string(forKey: "qaMusicOwnQuery") }
    static var plays: Bool { defaults.bool(forKey: "qaMusicOwnPlay") }
    static var opensEditor: Bool { defaults.bool(forKey: "qaMusicServerEditor") }

    @ViewBuilder static func destination() -> some View {
        switch page {
        case "server":
            if let server = MusicServerLibrary.shared.servers.first { MusicServerView(serverID: server.id) }
        case "serverArtist":
            if let server = MusicServerLibrary.shared.servers.first {
                MusicServerArtistView(serverID: server.id, artistID: nil, name: defaults.string(forKey: "qaMusicOwnArtist") ?? "Test Tone Ensemble")
            }
        #if !os(tvOS)
        case "local": MusicLocalView()
        case "localArtist": MusicLocalArtistView(name: defaults.string(forKey: "qaMusicOwnArtist") ?? "Tone Band")
        #endif
        default: EmptyView()
        }
    }
}
#endif

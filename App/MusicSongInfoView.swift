#if os(iOS) || os(macOS)
import Foundation
import SwiftUI
import TVCore

struct MusicSongInfoView: View {
    @Environment(Store.self) private var store

    var body: some View {
        let music = store.music
        let track = music.track
        let selection = currentSelection(for: music)

        NavigationStack {
            Form {
                Section(L10n.text("Track")) {
                    row("Title", value: track?.title)
                    row("Artist", value: track?.artistLine)
                    row("Album", value: track?.album)
                    row("Duration", value: duration(track: track, selection: selection))
                }
                Section(L10n.text("Audio")) {
                    row("Audio Format", value: selection?.probe.format.label)
                    row("File Size", value: fileSize(selection?.probe.byteLength))
                    row("Completeness", value: completeness(selection?.probe.completeness))
                    row("Lossy fallback", value: selection.map { $0.degraded ? L10n.text("Yes") : L10n.text("No") })
                    row("Source", value: selection?.candidate.name)
                    if let selection,
                       let credit = CloudMusic.current?.channel(selection.candidate.provider)?.credit {
                        row("Source Credit", value: credit)
                    }
                }
            }
            .navigationTitle(L10n.text("Song Info"))
        }
    }

    private func currentSelection(for music: MusicPlaybackSession) -> MusicPlaybackSelection? {
        guard let track = music.track, let selection = music.selection,
              selection.track.id == track.id else { return nil }
        return selection
    }

    private func row(_ key: String, value: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(L10n.text(key))
            Spacer(minLength: 12)
            Text(value.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.text("Unavailable"))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }

    private func fileSize(_ bytes: Int?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func duration(track: TVCore.MusicTrack?, selection: MusicPlaybackSelection?) -> String? {
        guard let seconds = selection?.probe.duration ?? track?.duration,
              seconds.isFinite, seconds > 0 else { return nil }
        return EpisodeSkipSettings.formatTime(seconds)
    }

    private func completeness(_ value: MusicCompleteness?) -> String? {
        guard let value else { return nil }
        return switch value {
        case .complete: L10n.text("Complete")
        case .preview: L10n.text("Preview")
        case .unknown: L10n.text("Unknown")
        }
    }
}
#endif

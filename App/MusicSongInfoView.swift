#if os(iOS) || os(macOS)
import Foundation
import SwiftUI
import TVCore

struct MusicSongInfoView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)]

    var body: some View {
        let music = store.music
        let track = music.track
        let selection = currentSelection(for: music)
        let format = selection?.probe.format

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    trackHeader(track)

                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeading("Audio Details", symbol: "waveform")
                        LazyVGrid(columns: columns, spacing: 10) {
                            specTile("Audio Format", value: format?.codec.name, symbol: "waveform")
                            specTile("File Size", value: fileSize(selection?.probe.byteLength), symbol: "externaldrive")
                            specTile("Sample Rate", value: sampleRate(format?.sampleRate), symbol: "waveform")
                            if format?.isLossless == true {
                                specTile("Bit Depth", value: format?.bitDepth.map { "\($0)-bit" }, symbol: "number")
                            } else {
                                specTile("Bitrate", value: format?.bitrate.map { "\($0) kbps" }, symbol: "number")
                            }
                        }
                        HStack(spacing: 10) {
                            statusTile("Completeness", value: completeness(selection?.probe.completeness), symbol: "checkmark.seal")
                            statusTile("Lossy fallback", value: selection.map { L10n.text($0.degraded ? "Yes" : "No") }, symbol: "waveform")
                        }
                    }

                    detailSection("Track Details", symbol: "music.note.list") {
                        detailRow("Album", value: track?.album, symbol: "square.stack")
                        Divider().padding(.leading, 32)
                        detailRow("Duration", value: duration(track: track, selection: selection), symbol: "clock")
                    }

                    detailSection("Source", symbol: "antenna.radiowaves.left.and.right") {
                        detailRow("Source", value: selection?.candidate.name, symbol: "antenna.radiowaves.left.and.right")
                        if let selection,
                           let credit = CloudMusic.current?.channel(selection.candidate.provider)?.credit {
                            Divider().padding(.leading, 32)
                            detailRow("Source Credit", value: credit, symbol: "quote.bubble")
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .navigationTitle(L10n.text("Song Info"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(L10n.text("Close"))
                }
            }
        }
        #if os(macOS)
        .frame(width: 620, height: 560)
        #else
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private func trackHeader(_ track: TVCore.MusicTrack?) -> some View {
        HStack(spacing: 15) {
            MusicArtwork(url: track?.artwork, size: 72)
            VStack(alignment: .leading, spacing: 5) {
                Text(display(track?.title))
                    .font(.title2.weight(.semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(display(track?.artistLine))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func sectionHeading(_ title: String, symbol: String) -> some View {
        Label(L10n.text(title), systemImage: symbol)
            .font(.headline)
            .foregroundStyle(.primary)
            .padding(.horizontal, 2)
    }

    private func specTile(_ title: String, value: String?, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(L10n.text(title))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(display(value))
                .font(.body.weight(.semibold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
        .padding(12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func statusTile(_ title: String, value: String?, symbol: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.text(title))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(display(value))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .padding(.horizontal, 12)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func detailSection<Content: View>(
        _ title: String,
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading(title, symbol: symbol)
            VStack(spacing: 0, content: content)
                .padding(.horizontal, 13)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func detailRow(_ title: String, value: String?, symbol: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 22)
            Text(L10n.text(title))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 12)
            Text(display(value))
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.vertical, 9)
    }

    private func currentSelection(for music: MusicPlaybackSession) -> MusicPlaybackSelection? {
        guard let track = music.track, let selection = music.selection,
              selection.track.id == track.id else { return nil }
        return selection
    }

    private func display(_ value: String?) -> String {
        value.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.text("Unavailable")
    }

    private func fileSize(_ bytes: Int?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func sampleRate(_ rate: Int?) -> String? {
        guard let rate, rate > 0 else { return nil }
        let khz = Double(rate) / 1000
        return khz.formatted(.number.precision(.fractionLength(0...2))) + " kHz"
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

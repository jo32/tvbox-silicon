#if !os(tvOS)
import SwiftUI
import TVCore
import UniformTypeIdentifiers

/// Other lyrics for the song playing (#3995): QQ Music's and NetEase's entries for a search, the closest to the song
/// first. Picking one shows its lyrics for this song from then on; Automatic goes back to the lyrics found by themselves.
struct MusicLyricsPicker: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [MusicLyricsCandidate] = []
    @State private var searching = false
    @State private var searched = false
    /// Counts searches, so only the latest one's answer is shown.
    @State private var run = 0
    /// The entry whose lyrics are loading, and the one that turned out to have none.
    @State private var loading: String?
    @State private var failed: String?
    @State private var importing = false
    @State private var importSongID: String?
    @State private var importFailed = false

    var body: some View {
        let music = store.music
        MusicSheet(title: L10n.text("Choose Lyrics"), symbol: "quote.bubble") {
            List {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(L10n.text("Song title or artist"), text: $query)
                            .textFieldStyle(.plain)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit { Task { await search() } }
                            .accessibilityIdentifier("music.lyricsPicker.query")
                        if searching { ProgressView().controlSize(.small) }
                    }
                }
                Section {
                    Button { music.useFoundLyrics(); dismiss() } label: {
                        row(title: L10n.text("Automatic"), detail: L10n.text("The lyrics found for this song"), trailing: nil,
                            checked: music.lyricsChoice == nil && !music.usesImportedLyrics)
                    }
                    .buttonStyle(.plain)
                    Button {
                        importSongID = music.track?.id
                        importing = true
                    } label: {
                        row(title: L10n.text("Import TTML…"),
                            detail: (music.usesImportedLyrics ? music.lyrics?.sourceName : nil) ?? L10n.text("Word timing from a local lyrics file"),
                            trailing: nil, checked: music.usesImportedLyrics)
                    }
                    .buttonStyle(.plain)
                    .disabled(music.track == nil || loading != nil)
                }
                Section {
                    if searched, results.isEmpty, !searching {
                        Text(L10n.text("No Results")).foregroundStyle(.secondary)
                    }
                    ForEach(results) { candidate in
                        Button { pick(candidate) } label: {
                            row(title: candidate.title, detail: detail(candidate), trailing: candidate,
                                checked: music.lyricsChoice?.id == candidate.id)
                        }
                        .buttonStyle(.plain)
                        .disabled(loading != nil)
                    }
                } footer: {
                    Text(L10n.text("Pick the entry that matches the song playing. It is kept for this song."))
                }
            }
            #if os(macOS)
            // The bare list ran to the sheet's edges and clipped the search field and rows (#5247); inset it like
            // the header. Only here: the grouped forms in the other Mac music sheets already keep their margins.
            .padding(.horizontal, 20)
            .frame(minWidth: 520, minHeight: 520)
            #endif
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [UTType(filenameExtension: "ttml", conformingTo: .xml) ?? .xml, .xml]) { result in
            if case .failure(let error) = result {
                if (error as? CocoaError)?.code != .userCancelled { importFailed = true }
                return
            }
            guard case .success(let url) = result, let songID = importSongID else { return }
            loading = "import"
            Task {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() }; loading = nil }
                do {
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    let data = try file.read(upToCount: 1_048_577) ?? Data()
                    guard data.count <= 1_048_576, let text = String(data: data, encoding: .utf8),
                          await music.importLyrics(text, name: url.lastPathComponent, for: songID) else {
                        importFailed = true
                        return
                    }
                    dismiss()
                } catch { importFailed = true }
            }
        }
        .alert(L10n.text("Unable to Import Lyrics"), isPresented: $importFailed) {
            Button(L10n.text("OK"), role: .cancel) {}
        } message: {
            Text(L10n.text("Choose a UTF-8 TTML file smaller than 1 MB while the same song is playing."))
        }
        .task {
            guard query.isEmpty, let track = music.track else { return }
            query = MusicLyricsSearch.query(for: track)
            await search()
            #if DEBUG
            // `-qaLyricsPick <n>` picks the nth entry (from 1) once the search answers.
            let pick = UserDefaults.standard.integer(forKey: "qaLyricsPick")
            if pick > 0, results.count >= pick {
                try? await Task.sleep(for: .seconds(2))
                self.pick(results[pick - 1])
            }
            #endif
        }
    }

    private func detail(_ candidate: MusicLyricsCandidate) -> String {
        ([candidate.artistLine] + [candidate.album].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func row(title: String, detail: String, trailing candidate: MusicLyricsCandidate?, checked: Bool) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(checked ? .semibold : .regular)).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                if let candidate, failed == candidate.id {
                    Text(L10n.text("No lyrics in this entry.")).font(.footnote).foregroundStyle(Brand.amber)
                }
            }
            Spacer(minLength: 8)
            if let candidate {
                VStack(alignment: .trailing, spacing: 2) {
                    if let duration = candidate.duration {
                        Text(Self.time(duration)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Text(candidate.platform.name).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            Group {
                if let candidate, loading == candidate.id {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Brand.accent).opacity(checked ? 1 : 0)
                }
            }
            .frame(width: 22)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    private static func time(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    private func search() async {
        let text = query
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        searching = true
        run += 1
        let mine = run
        let found = await MusicLyricsSearch().candidates(text, near: store.music.track)
        // A newer search answers for itself.
        guard mine == run else { return }
        searching = false
        results = found; searched = true
    }

    private func pick(_ candidate: MusicLyricsCandidate) {
        loading = candidate.id; failed = nil
        Task {
            let used = await store.music.useLyrics(candidate)
            loading = nil
            if used { dismiss() } else { failed = candidate.id }
        }
    }
}

#if os(iOS)
/// The lyrics' timing on the iPhone's Now Playing (#3995), opened from its menu and gone again by itself, so it never
/// sits over the lines: the lines earlier or later by half a second, kept for the song, and Reset once they moved.
/// It goes after four seconds without a press, or as soon as the lyrics are scrolled or tapped.
struct MusicLyricsTimingBar: View {
    let music: MusicPlaybackSession
    @Binding var isPresented: Bool
    /// Counts presses, so each one starts the four seconds again.
    @State private var presses = 0

    var body: some View {
        HStack(spacing: 2) {
            step("minus", label: "Lyrics Later", by: -0.5)
            VStack(spacing: 1) {
                Text(L10n.text("Lyrics Timing")).font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.6))
                Text(offset).font(.subheadline.weight(.semibold)).monospacedDigit()
                    .contentTransition(.numericText(value: music.lyricsOffset))
            }
            .lineLimit(1)
            .frame(minWidth: 86)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(music.lyricsOffset == 0 ? L10n.text("Lyrics in sync") : offset)
            step("plus", label: "Lyrics Earlier", by: 0.5)
            if music.lyricsOffset != 0 {
                Rectangle().fill(.white.opacity(0.2)).frame(width: 1, height: 22).padding(.horizontal, 2)
                button("arrow.counterclockwise", label: "Reset") { music.resetLyricsOffset() }
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .frame(height: 52)
        .glassSurface(.regular, in: Capsule())
        .animation(.smooth(duration: 0.25), value: music.lyricsOffset)
        .task(id: presses) {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.smooth) { isPresented = false }
        }
    }

    private var offset: String {
        music.lyricsOffset == 0 ? "0.0 s" : String(format: "%+.1f s", music.lyricsOffset)
    }

    private func step(_ symbol: String, label: String, by seconds: Double) -> some View {
        button(symbol, label: label) { music.adjustLyrics(by: seconds) }
    }

    private func button(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            presses += 1
            action()
        } label: {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .frame(width: 42, height: 42).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text(label))
    }
}
#endif
#endif

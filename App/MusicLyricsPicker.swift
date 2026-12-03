#if !os(tvOS)
import SwiftUI
import TVCore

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
                            checked: music.lyricsChoice == nil)
                    }
                    .buttonStyle(.plain)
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
            .frame(minWidth: 520, minHeight: 520)
            #endif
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
/// Under the lyrics on the iPhone's Now Playing (#3995): the lines earlier or later by half a second, kept for the song
/// (tapping the amount puts it back), and Choose Lyrics. Without timed lyrics only Choose Lyrics is there.
struct MusicLyricsTools: View {
    let music: MusicPlaybackSession
    let choose: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            if music.lyrics?.synced == true {
                button("minus", label: "Lyrics Later") { music.adjustLyrics(by: -0.5) }
                Button { music.resetLyricsOffset() } label: {
                    Text(music.lyricsOffset == 0 ? L10n.text("Lyrics Timing") : String(format: "%+.1f s", music.lyricsOffset))
                        .font(.footnote.weight(.semibold)).monospacedDigit().lineLimit(1)
                        .frame(minWidth: 58)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(music.lyricsOffset == 0 ? L10n.text("Lyrics in sync") : String(format: "%+.1f s", music.lyricsOffset))
                .accessibilityHint(L10n.text("Reset"))
                button("plus", label: "Lyrics Earlier") { music.adjustLyrics(by: 0.5) }
                Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: 18).padding(.horizontal, 4)
            }
            button("text.magnifyingglass", label: "Choose Lyrics…", action: choose)
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 4)
        .frame(height: 40)
        .background(.white.opacity(0.14), in: Capsule())
        .animation(.smooth, value: music.lyricsOffset)
    }

    private func button(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                .frame(width: 36, height: 36).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text(label))
    }
}
#endif
#endif

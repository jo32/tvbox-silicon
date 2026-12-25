import SwiftUI
import TVCore

// MARK: Most Commented on Yingxia
// Discover's shelf of the titles people write recommendation notes about most lately (yingxia-accounts GET
// /v1/commented, Sources/TVCore/Audience.swift): each card is the title with one of its newest notes and who wrote it,
// turning through the notes. Shown, like Popular on Yingxia, only to people with a watch history (DiscoverView).

/// A title on the shelf: TMDB's details and the server's notes for it.
struct CommentedTitle: Identifiable, Codable, Sendable {
    var item: TMDBCatalog.Item
    var entry: Audience.Commented.Entry
    var id: String { entry.work }
}

/// A card on the shelf: the poster, the title, a note in quotes and who wrote it. With more than one note it turns to
/// the next every few seconds. Pressed and held, someone else's note can be reported and the viewer's own deleted; it
/// then leaves the card (`onRemove`).
struct DiscoverCommentCard: View {
    let title: CommentedTitle
    var onRemove: (String) -> Void = { _ in }
    @State private var shown = 0
    @State private var failure: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if !os(tvOS)
    @State private var confirmingReport = false
    #endif

    #if os(tvOS)
    static let width: CGFloat = 560
    private let poster: CGFloat = 140, name: CGFloat = 26, text: CGFloat = 24, small: CGFloat = 20, pad: CGFloat = 20, face: CGFloat = 30
    #else
    static let width: CGFloat = 290
    private let poster: CGFloat = 80, name: CGFloat = 15, text: CGFloat = 14, small: CGFloat = 11.5, pad: CGFloat = 12, face: CGFloat = 18
    #endif
    static var height: CGFloat {
        #if os(tvOS)
        140 * 1.5 + 40
        #else
        80 * 1.5 + 24
        #endif
    }
    private static let interval: Duration = .seconds(6)

    private var notes: [Audience.Commented.Note] { title.entry.notes }
    private var note: Audience.Commented.Note? { notes.isEmpty ? nil : notes[shown % notes.count] }
    private var mine: Bool {
        guard let id = note?.person.id else { return false }
        return AccountStore.shared.account?.social?.id == id
    }

    var body: some View {
        RouteLink { DiscoverDetailView(item: title.item) } label: { card }
            #if os(tvOS)
            .buttonStyle(AudienceTVFocusStyle(corner: 18, inset: 0, scale: 1.04))
            #else
            .buttonStyle(.plain)
            #endif
            .contextMenu { menu }
            .accessibilityIdentifier("discover.title.commented.\(title.item.key)")
            .task(id: notes.map(\.id)) {
                guard notes.count > 1 else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.interval)
                    guard !Task.isCancelled, !reduceMotion else { continue }
                    withAnimation(.easeInOut(duration: 0.45)) { shown = (shown + 1) % notes.count }
                }
            }
            #if !os(tvOS)
            .confirmationDialog(L10n.text("Report this note?"), isPresented: $confirmingReport, titleVisibility: .visible) {
                Button(L10n.text("Report Note"), role: .destructive) { Task { await report() } }
            } message: {
                Text(L10n.text("Report it if it's spam, abusive, or not about the title."))
            }
            #endif
    }

    private var card: some View {
        HStack(alignment: .top, spacing: pad) {
            PosterImage(url: title.item.poster)
                .frame(width: poster, height: poster * 1.5)
                .clipShape(RoundedRectangle(cornerRadius: poster * 0.11, style: .continuous))
                .zoomCover(cornerRadius: poster * 0.11)
            VStack(alignment: .leading, spacing: 5) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title.item.displayName).font(.system(size: name, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(title.item.cardSubtitle)
                        // How many notes it got lately, as a speech bubble and the number (no words to pluralize).
                        if title.entry.count > 1 {
                            Text(verbatim: "·")
                            Label { Text(verbatim: String(title.entry.count)) } icon: { Image(systemName: "text.bubble.fill") }
                        }
                    }
                    .lineLimit(1)
                    .font(.system(size: small, weight: .medium)).foregroundStyle(.primary.opacity(0.55))
                }
                if let note {
                    // One view per note, so a turn crossfades the old one out and the new one in.
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "quote.opening").font(.system(size: text * 0.7, weight: .bold)).foregroundStyle(.primary.opacity(0.45))
                            Text(note.note.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(.system(size: text, design: .serif)).italic().foregroundStyle(.primary.opacity(0.88))
                                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        HStack(spacing: 6) {
                            AudienceAvatar(person: note.person, size: face)
                                .padding(1.5).background(AudienceAvatar.tierStyle(note.person) ?? AnyShapeStyle(.primary.opacity(0.2)), in: Circle())
                            Text(note.person.shownName).font(.system(size: small, weight: .semibold)).foregroundStyle(.primary.opacity(0.8)).lineLimit(1)
                            if let failure {
                                Text(failure).foregroundStyle(.orange).lineLimit(1)
                            } else {
                                Text(Date(timeIntervalSince1970: note.updated ?? note.created), format: .relative(presentation: .named))
                                    .foregroundStyle(.primary.opacity(0.45)).lineLimit(1)
                            }
                        }
                        .font(.system(size: small))
                    }
                    .id(note.id)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(pad)
        .frame(width: Self.width, height: Self.height, alignment: .topLeading)
        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var menu: some View {
        if let note {
            if mine {
                Button(L10n.text("Delete"), menuIcon: "trash", role: .destructive) { Task { await delete(note.id) } }
            } else if AccountStore.shared.signedIn {
                Button(L10n.text("Report Note"), menuIcon: "flag", role: .destructive) {
                    #if os(tvOS)
                    // No dialog on Apple TV: an alert over a pushed page there never goes away (tvOS 27).
                    Task { await report() }
                    #else
                    confirmingReport = true
                    #endif
                }
            }
        }
    }

    private func delete(_ id: String) async {
        do {
            try await AccountStore.shared.deleteRecommendation(id)
            withAnimation(.easeOut(duration: 0.25)) { onRemove(id) }
        } catch {
            failure = error.localizedDescription
        }
    }

    private func report() async {
        guard let id = note?.id else { return }
        do {
            try await AccountStore.shared.reportRecommendation(id)
            withAnimation(.easeOut(duration: 0.25)) { onRemove(id) }
        } catch {
            failure = error.localizedDescription
        }
    }
}

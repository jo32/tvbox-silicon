import SwiftUI
import TVCore

// MARK: Notes on a title's page
// The notes people wrote when they recommended this title (yingxia-accounts GET /v1/works/<work>/notes,
// Sources/TVCore/Audience.swift), on its Discover page: a row of cards below the hero, newest first, and a See All page
// with every note in full, a page at a time. Counted as on Discover's Most Commented on Yingxia shelf (text, not
// hidden, the writer shares what they watch), and drawn like its cards (App/DiscoverCommented.swift). Nothing shows
// while a title has no notes.

/// A title's notes, a page at a time. The page loads the first with the title's details (DiscoverDetailModel); the
/// row and its See All page share it, so a note reported or deleted on one leaves both.
@MainActor @Observable final class TitleNotesModel {
    private(set) var work: String?
    private(set) var notes: [Audience.Commented.Note] = []
    /// Every note on the title, not just the loaded ones.
    private(set) var count = 0
    private(set) var next: Int?
    private(set) var loading = false
    private(set) var failed = false

    /// The first page; `reload` past the device's HTTP cache (after the viewer changed their own note).
    func load(_ work: String, reload: Bool = false) async {
        if work != self.work { self.work = work; notes = []; count = 0; next = nil }
        failed = false
        do {
            let page = try await Audience.notes(work, reload: reload)
            guard !Task.isCancelled, work == self.work else { return }
            notes = page.notes; count = page.count; next = page.next
        } catch {
            // A row that can't load stays away; the See All page offers Try Again.
            if !Task.isCancelled { failed = true }
        }
    }

    func more() async {
        guard !loading, let work, let offset = next else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await Audience.notes(work, offset: offset)
            guard work == self.work else { return }
            let known = Set(notes.map(\.id))
            notes += page.notes.filter { !known.contains($0.id) }
            count = page.count; next = page.next; failed = false
        } catch {
            failed = true
        }
    }

    func remove(_ id: String) {
        guard notes.contains(where: { $0.id == id }) else { return }
        notes.removeAll { $0.id == id }
        count = max(notes.count, count - 1)
    }
}

/// The row on a title's page: "Notes on Yingxia" with how many, the newest notes as cards, and See All when there are
/// more than the row shows or a note is too long for its card. Only placed while there are notes.
struct TitleNotesSection: View {
    let item: TMDBCatalog.Item
    let model: TitleNotesModel

    static let shown = 10
    #if os(tvOS)
    private let gutter = DiscoverLayout.gutter
    #else
    private let gutter: CGFloat = 20
    #endif

    private var notes: ArraySlice<Audience.Commented.Note> { model.notes.prefix(Self.shown) }
    private var hasMore: Bool { model.count > notes.count || notes.contains { $0.note.count > TitleNoteCard.longNote } }

    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 6) {
            heading.font(.system(size: 34, weight: .medium)).opacity(0.6).padding(.horizontal, gutter)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    cards
                    if hasMore {
                        RouteLink { TitleNotesView(item: item, model: model) } label: {
                            VStack(spacing: 14) {
                                Image(systemName: "text.bubble").font(.system(size: 44, weight: .medium))
                                Text(L10n.text("See All")).font(.system(size: 26, weight: .semibold))
                            }
                            .frame(width: 240, height: TitleNoteCard.height)
                            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .buttonStyle(AudienceTVFocusStyle(corner: 18, inset: 0, scale: 1.04))
                        .accessibilityIdentifier("discover.detail.notes.all")
                    }
                }
                .padding(.horizontal, gutter).padding(.vertical, 24)
            }
            .scrollClipDisabled()
        }
        .focusSection()
        #else
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                heading.font(.system(size: 19, weight: .semibold))
                Spacer(minLength: 8)
                if hasMore {
                    RouteLink { TitleNotesView(item: item, model: model) } label: {
                        Text(L10n.text("See All")).font(.system(size: 14, weight: .medium)).opacity(0.65)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("discover.detail.notes.all")
                }
            }
            .padding(.horizontal, gutter)
            DiscoverRail {
                LazyHStack(alignment: .top, spacing: 12) { cards }.padding(.horizontal, gutter)
            }
        }
        #endif
    }

    /// "Notes on Yingxia  12": the count as a number beside the words (nothing to pluralize).
    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(L10n.text("Notes on Yingxia"))
            Text(verbatim: String(model.count)).monospacedDigit().opacity(0.45)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private var cards: some View {
        ForEach(notes) { note in
            TitleNoteCard(item: item, note: note, onRemove: { model.remove($0) }, onEdited: { Task { await model.load(item.key, reload: true) } })
        }
    }
}

/// One note: who wrote it (their picture ringed gold for Pro, violet for Core), when, and the note in quotes. Opens the
/// writer's profile when they have a public one. Pressed and held, someone else's can be reported and the viewer's own
/// edited (not on Apple TV) or deleted. `full`: the whole note, as wide as the list (See All); else a card in the row.
struct TitleNoteCard: View {
    let item: TMDBCatalog.Item
    let note: Audience.Commented.Note
    var full = false
    var onRemove: (String) -> Void = { _ in }
    var onEdited: () -> Void = {}
    @State private var reported = false
    @State private var failure: String?
    #if !os(tvOS)
    @State private var confirmingReport = false
    @State private var editing = false
    #endif

    /// Longer than this, a row's card may not show all of it, so the row offers See All.
    static let longNote = 110
    #if os(tvOS)
    static let width: CGFloat = 560, height: CGFloat = 250
    private let name: CGFloat = 26, noteSize: CGFloat = 25, small: CGFloat = 20, pad: CGFloat = 22, face: CGFloat = 52
    #else
    static let width: CGFloat = 290, height: CGFloat = 150
    private let name: CGFloat = 14, noteSize: CGFloat = 14, small: CGFloat = 11.5, pad: CGFloat = 14, face: CGFloat = 30
    #endif

    private var mine: Bool {
        guard let id = note.person.id else { return false }
        return AccountStore.shared.account?.social?.id == id
    }
    private var text: String { note.note.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            if let id = note.person.id {
                RouteLink { AudienceProfileView(id: id, person: note.person) } label: { card }
                    #if os(tvOS)
                    .buttonStyle(AudienceTVFocusStyle(corner: 18, inset: 0, scale: full ? 1.02 : 1.04))
                    #else
                    .buttonStyle(.plain)
                    #endif
            } else {
                #if os(tvOS)
                // Focusable all the same, to be read and reported with the remote.
                Button {} label: { card }.buttonStyle(AudienceTVFocusStyle(corner: 18, inset: 0, scale: full ? 1.02 : 1.04))
                #else
                card
                #endif
            }
        }
        .contextMenu { menu }
        .accessibilityIdentifier("discover.detail.note.\(note.id)")
        #if !os(tvOS)
        .confirmationDialog(L10n.text("Report this note?"), isPresented: $confirmingReport, titleVisibility: .visible) {
            Button(L10n.text("Report Note"), role: .destructive) { Task { await report() } }
        } message: {
            Text(L10n.text("Report it if it's spam, abusive, or not about the title."))
        }
        .sheet(isPresented: $editing, onDismiss: onEdited) { RecommendSheet(item: item) }
        #endif
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: full ? 12 : 10) {
            HStack(spacing: 10) {
                AudienceAvatar(person: note.person, size: face)
                    .padding(face * 0.06).background(AudienceAvatar.tierStyle(note.person) ?? AnyShapeStyle(.primary.opacity(0.2)), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(note.person.shownName).font(.system(size: name, weight: .semibold))
                        if note.person.isPro {
                            Image(systemName: "crown.fill").font(.system(size: name * 0.7)).foregroundStyle(MemberCard.gold)
                        } else if note.person.isCore {
                            Image(systemName: "sparkles").font(.system(size: name * 0.75, weight: .semibold)).foregroundStyle(MemberCard.violet)
                        }
                    }
                    Group {
                        if let failure {
                            Text(failure).foregroundStyle(.orange)
                        } else {
                            Text(Date(timeIntervalSince1970: note.updated ?? note.created), format: .relative(presentation: .named))
                                .foregroundStyle(.primary.opacity(0.5))
                        }
                    }
                    .font(.system(size: small))
                }
                .lineLimit(1)
            }
            if reported {
                Label(L10n.text("Reported. Thanks, we'll take a look."), systemImage: "flag.fill")
                    .font(.system(size: small, weight: .medium)).foregroundStyle(.primary.opacity(0.6))
            } else {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "quote.opening").font(.system(size: noteSize * 0.7, weight: .bold)).foregroundStyle(.primary.opacity(0.45))
                    Text(text)
                        .font(.system(size: noteSize, design: .serif)).italic().foregroundStyle(.primary.opacity(0.88))
                        .lineLimit(full ? nil : 4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !full { Spacer(minLength: 0) }
        }
        .padding(pad)
        .frame(width: full ? nil : Self.width, height: full ? nil : Self.height, alignment: .topLeading)
        .frame(maxWidth: full ? .infinity : nil, alignment: .leading)
        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var menu: some View {
        if mine {
            #if !os(tvOS)
            Button(L10n.text("Edit"), menuIcon: "square.and.pencil") { editing = true }
            #endif
            Button(L10n.text("Delete"), menuIcon: "trash", role: .destructive) { Task { await delete() } }
        } else if AccountStore.shared.signedIn, !reported {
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

    private func delete() async {
        do {
            try await AccountStore.shared.deleteRecommendation(note.id)
            withAnimation(.easeOut(duration: 0.25)) { onRemove(note.id) }
        } catch {
            failure = error.localizedDescription
        }
    }

    private func report() async {
        do {
            try await AccountStore.shared.reportRecommendation(note.id)
            withAnimation { reported = true }
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// See All: every note on the title in full, newest first; more load as it scrolls. Over the title's art, as the
/// Audience page is.
struct TitleNotesView: View {
    let item: TMDBCatalog.Item
    let model: TitleNotesModel

    #if os(tvOS)
    private let column: CGFloat = 620, gap: CGFloat = 40, gutter: CGFloat = 80
    #else
    private let column: CGFloat = 300, gap: CGFloat = 14, gutter: CGFloat = 20
    #endif

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(item.displayName).lineLimit(1)
                    Text(verbatim: String(model.count)).monospacedDigit().opacity(0.5)
                }
                .font(.system(size: column * 0.06, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                #if os(tvOS)
                .modifier(AudienceTopFocus())
                #endif
                LazyVGrid(columns: [GridItem(.adaptive(minimum: column), spacing: gap, alignment: .top)], alignment: .leading, spacing: gap) {
                    ForEach(model.notes) { note in
                        TitleNoteCard(item: item, note: note, full: true, onRemove: { model.remove($0) },
                                      onEdited: { Task { await model.load(item.key, reload: true) } })
                    }
                }
                if model.failed {
                    Button(L10n.text("Try Again")) {
                        Task { if model.notes.isEmpty { await model.load(item.key, reload: true) } else { await model.more() } }
                    }
                    .frame(maxWidth: .infinity)
                } else if model.next != nil {
                    ProgressView().frame(maxWidth: .infinity).padding(20).id(model.notes.count).onAppear { Task { await model.more() } }
                }
            }
            .padding(.horizontal, gutter).padding(.vertical, 16)
            .frame(maxWidth: 1600).frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background { AudienceBackdrop(url: item.backdrop ?? item.poster) }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .navigationTitle(L10n.text("Notes on Yingxia"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        #endif
    }
}

import SwiftUI
import TVCore

/// Everyone who watched a title, newest first: the title's art blurred behind a header with the count and the first
/// faces, then the people by when they watched, each picture ringed with how far they got (gold for Pro).
struct AudienceView: View {
    let item: TMDBCatalog.Item
    @State private var people: [Audience.Person] = []
    @State private var count = 0
    @State private var next: Int? = 0
    @State private var loading = false
    @State private var failed = false
    @State private var loadedOnce = false

    var body: some View {
        ScrollView {
            // Lazy, so the spinner at the end appears (and asks for the next page) only when scrolled to.
            LazyVStack(spacing: Metrics.sectionGap) {
                header
                if failed, people.isEmpty {
                    retry
                } else if loadedOnce, people.isEmpty {
                    empty
                } else {
                    ForEach(groups, id: \.title) { group in section(group) }
                    if next != nil, !people.isEmpty {
                        // A new spinner for every page: the same one wouldn't appear again.
                        ProgressView().padding(20).id(people.count).onAppear { Task { await loadMore() } }
                    }
                    if loadedOnce, !people.isEmpty { footer }
                }
            }
            .padding(.horizontal, Metrics.gutter).padding(.bottom, 40)
            .frame(maxWidth: Metrics.maxWidth)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background { AudienceBackdrop(url: item.backdrop ?? item.poster) }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .navigationTitle(L10n.text("Audience"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .refreshable { await reload() }
        #elseif os(tvOS)
        // The header names the title. The TV's large title stayed put over the poster as the page scrolled.
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .task { if !loadedOnce { await loadMore() } }
        .audiencePage(allowed: audienceLineupsVisible)
    }

    // MARK: Parts

    private var header: some View {
        VStack(spacing: 14) {
            PosterImage(url: item.poster)
                .frame(width: Metrics.poster, height: Metrics.poster * 1.5)
                .clipShape(RoundedRectangle(cornerRadius: Metrics.poster * 0.09, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: Metrics.poster * 0.09, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5) }
                .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
                #if os(tvOS)
                // Up from the people scrolls back to the header.
                .modifier(AudienceTopFocus(scale: 1.06))
                .accessibilityIdentifier("audience.header")
                #endif
            Text(item.name).font(.system(size: Metrics.title, weight: .bold)).multilineTextAlignment(.center).lineLimit(2)
            if count > 0 {
                VStack(spacing: 2) {
                    Text(count.formatted())
                        .font(.system(size: Metrics.count, weight: .heavy, design: .rounded)).monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.72)], startPoint: .top, endPoint: .bottom))
                    Text(L10n.text("People Watched")).font(.system(size: Metrics.caption, weight: .semibold)).tracking(1.2)
                        .textCase(.uppercase).foregroundStyle(.white.opacity(0.6))
                }
                faces
            } else if loading {
                ProgressView().padding(.top, 10)
            }
        }
        .padding(.top, Metrics.top)
        .frame(maxWidth: .infinity)
        .animation(.spring(duration: 0.45), value: count)
    }

    private var faces: some View {
        AudienceFan(people: people, face: Metrics.face)
            .padding(.top, 6)
            .accessibilityHidden(true)
    }

    private func section(_ group: Bucket) -> some View {
        #if os(tvOS)
        let headingGap: CGFloat = 36  // room for a focused person's plate under the heading
        #else
        let headingGap: CGFloat = 14
        #endif
        return VStack(alignment: .leading, spacing: headingGap) {
            Text(group.title).font(.system(size: Metrics.heading, weight: .bold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Metrics.cell, maximum: Metrics.cell * 1.4), spacing: Metrics.cellGap, alignment: .top)],
                      spacing: Metrics.cellGap + 6) {
                ForEach(group.people.indices, id: \.self) { index in
                    let person = group.people[index]
                    // Each person opens their profile: card, points, what they watched lately.
                    if let id = person.id {
                        RouteLink { AudienceProfileView(id: id, person: person) } label: {
                            AudiencePersonCell(person: person, isShow: item.mediaType == .tv)
                        }
                        #if os(tvOS)
                        .buttonStyle(AudienceTVFocusStyle())
                        #else
                        .buttonStyle(.plain)
                        #endif
                        .accessibilityIdentifier("audience.person.\(id)")
                    } else {
                        AudiencePersonCell(person: person, isShow: item.mediaType == .tv)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.2.fill").font(.system(size: Metrics.title * 1.6)).foregroundStyle(.white.opacity(0.5))
            Text(L10n.text("No one has shared watching this yet")).font(.system(size: Metrics.caption + 3, weight: .semibold))
            Text(L10n.text("Play it to be the first in its audience.")).font(.system(size: Metrics.caption + 1)).foregroundStyle(.white.opacity(0.6))
        }
        .multilineTextAlignment(.center).padding(.top, 20)
    }

    private var retry: some View {
        VStack(spacing: 12) {
            Text(L10n.text("Couldn't load who watched this.")).font(.system(size: Metrics.caption + 2, weight: .medium))
            Button(L10n.text("Try Again")) { Task { await reload() } }
        }
        .padding(.top, 20)
    }

    private var footer: some View {
        Text(L10n.text("People signed in to Yingxia who share what they watch. You can stop sharing in Settings › Account."))
            .font(.system(size: Metrics.caption)).foregroundStyle(.white.opacity(0.45))
            .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 6)
    }

    // MARK: Data

    private struct Bucket { let title: String; let people: [Audience.Person] }

    /// Today, this week, this month, earlier; empty groups are left out.
    private var groups: [Bucket] {
        let now = Date().timeIntervalSince1970
        let calendar = Calendar.current, startOfToday = calendar.startOfDay(for: Date()).timeIntervalSince1970
        var buckets: [[Audience.Person]] = [[], [], [], []]
        for person in people {
            let last = person.last ?? 0
            let bucket = last >= startOfToday ? 0 : now - last < 7 * 86400 ? 1 : now - last < 30 * 86400 ? 2 : 3
            buckets[bucket].append(person)
        }
        let titles = [L10n.text("Today"), L10n.text("This Week"), L10n.text("This Month"), L10n.text("Earlier")]
        return zip(titles, buckets).filter { !$0.1.isEmpty }.map { Bucket(title: $0.0, people: $0.1) }
    }

    private func loadMore() async {
        guard !loading, let offset = next else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await Audience.page(item.key, offset: offset)
            withAnimation(.easeOut(duration: 0.25)) {
                people += page.people
                count = page.count
                next = page.next
            }
            failed = false
        } catch {
            failed = true
        }
        loadedOnce = true
    }

    private func reload() async {
        people = []; next = 0; failed = false
        await loadMore()
    }

    enum Metrics {
        #if os(tvOS)
        static let gutter: CGFloat = 80, maxWidth: CGFloat = 1600, top: CGFloat = 40, poster: CGFloat = 200, title: CGFloat = 48
        static let count: CGFloat = 96, caption: CGFloat = 22, heading: CGFloat = 34, face: CGFloat = 84, cell: CGFloat = 190
        static let cellGap: CGFloat = 40, sectionGap: CGFloat = 50
        #else
        static let gutter: CGFloat = 20, maxWidth: CGFloat = 900, top: CGFloat = 24, poster: CGFloat = 110, title: CGFloat = 24
        static let count: CGFloat = 54, caption: CGFloat = 12, heading: CGFloat = 20, face: CGFloat = 50, cell: CGFloat = 96
        static let cellGap: CGFloat = 14, sectionGap: CGFloat = 30
        #endif
    }
}

/// Up to seven faces in a gently fanned row, the biggest in the middle. With more people than that, every couple of
/// seconds one face makes way for someone not shown yet, so the row keeps turning through the audience.
struct AudienceFan: View {
    let people: [Audience.Person]
    let face: CGFloat
    /// Which people sit in the seven places (indices into `people`).
    @State private var places: [Int] = []
    @State private var upcoming = 0
    @State private var lastPlace = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let capacity = 7, interval = 2.2

    var body: some View {
        let shown = places.isEmpty || places.contains(where: { $0 >= people.count }) ? Array(people.indices.prefix(Self.capacity)) : places
        let order = shown.indices.sorted { abs($0 - shown.count / 2) < abs($1 - shown.count / 2) }
        HStack(spacing: -face * 0.3) {
            ForEach(Array(shown.enumerated()), id: \.element) { place, index in
                let person = people[index]
                let rank = order.firstIndex(of: place) ?? place
                AudienceAvatar(person: person, size: face * (1 - Double(rank) * 0.07))
                    .padding(2.5).background(AudienceAvatar.tierStyle(person) ?? AnyShapeStyle(.white.opacity(0.9)), in: Circle())
                    .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
                    .zIndex(Double(10 - rank))
            }
        }
        .task(id: people.count) {
            if places.isEmpty || places.contains(where: { $0 >= people.count }) {
                places = Array(people.indices.prefix(Self.capacity))
                upcoming = places.count
            }
            guard people.count > Self.capacity else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.interval))
                guard !Task.isCancelled, !reduceMotion else { continue }
                var place = Int.random(in: 0..<places.count)
                if place == lastPlace { place = (place + 1) % places.count }
                var index = upcoming % people.count
                while places.contains(index) { index = (index + 1) % people.count }
                upcoming = index + 1
                lastPlace = place
                withAnimation(.spring(duration: 0.6, bounce: 0.3)) { places[place] = index }
            }
        }
    }
}

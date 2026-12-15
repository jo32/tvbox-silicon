import SwiftUI
import TVCore

// MARK: Points Leaderboard (#6855)
// Settings › Points Leaderboard: the 50 people with the most points, all time or in the last 30 days
// (Sources/TVCore/Leaderboard.swift; the private yingxia-accounts repo src/leaderboard.ts). Signed in, the viewer's own
// row is marked in the list, or pinned under it when they rank lower. People with a public profile open it. Shown where
// Settings › Supporters is: not in App Store builds, and only with extras unlocked.

/// The row on Settings that opens the leaderboard.
struct PointsLeaderboardRow: View {
    var body: some View {
        SettingsLinkRow(symbol: "trophy.fill", tint: Brand.amber, title: L10n.text("Points Leaderboard"),
                        subtitle: L10n.text("All time and the last 30 days")) { PointsLeaderboardView() }
            .accessibilityIdentifier("settings.pointsLeaderboard")
    }
}

struct PointsLeaderboardView: View {
    @State private var period: Leaderboard.Period = Self.initialPeriod
    @State private var boards: [Leaderboard.Period: Leaderboard] = [:]
    @State private var failures: [Leaderboard.Period: String] = [:]
    @State private var loading: Set<Leaderboard.Period> = []

    private var board: Leaderboard? { boards[period] }

    var body: some View {
        page
            .task(id: period) { if boards[period] == nil { await load(period) } }
    }

    // MARK: Layout

    @ViewBuilder private var page: some View {
        #if os(tvOS)
        TVSettingsSubpage(symbol: "trophy", title: L10n.text("Points Leaderboard"), subtitle: myLine) {
            TVSettingsSection { periodPicker }
            content
            if let me = board?.pinnedMe {
                TVSettingsSection(title: L10n.text("You")) { myRow(me) }
            }
        }
        #else
        SettingsPage(title: L10n.text("Points Leaderboard"), symbol: "trophy", glassCards: true) {
            Section { periodPicker }
                #if os(iOS)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                #endif
            content
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let me = board?.pinnedMe { pinnedBar(me) }
        }
        #if os(iOS)
        // The tabs sit close above the list they switch.
        .listSectionSpacing(14)
        .refreshable { await load(period) }
        #elseif os(macOS)
        .toolbar {
            ToolbarItem {
                Button { Task { await load(period) } } label: { Label(L10n.text("Refresh"), systemImage: "arrow.clockwise") }
                    .disabled(loading.contains(period))
            }
        }
        #endif
        #endif
    }

    private var periodPicker: some View {
        Picker(L10n.text("Points Leaderboard"), selection: $period) {
            Text(L10n.text("All Time")).tag(Leaderboard.Period.allTime)
            Text(L10n.text("Last 30 Days")).tag(Leaderboard.Period.lastMonth)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        #if os(tvOS)
        .padding(.horizontal, 28)
        #endif
        .accessibilityIdentifier("leaderboard.period")
    }

    @ViewBuilder private var content: some View {
        if let board {
            if board.people.isEmpty {
                SettingsGroup(footer: footer(board)) {
                    EmptyResults(symbol: "trophy", title: L10n.text("No One Here Yet"),
                                 message: period == .lastMonth ? L10n.text("No one has earned points in the last 30 days yet.") : L10n.text("No one has earned points yet."),
                                 action: L10n.text("Try Again")) { Task { await load(period) } }
                }
            } else {
                SettingsGroup(footer: footer(board)) {
                    ForEach(board.people) { entry in row(entry, mine: board.isMine(entry)) }
                }
            }
        } else if let failure = failures[period] {
            SettingsGroup {
                ErrorState(title: L10n.text("Couldn't Load the Leaderboard"), message: L10n.text("Check your connection and try again."),
                           details: failure, retry: { Task { await load(period) } }, busy: loading.contains(period))
                    .padding(.vertical, 20)
            }
        } else {
            SettingsGroup {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
            }
        }
    }

    private func footer(_ board: Leaderboard) -> String {
        var lines = [board.period == .lastMonth
            ? L10n.text("Points earned in the last 30 days, today included. People with the same points share a rank.")
            : L10n.text("Everyone's points so far. People with the same points share a rank.")]
        if let me = board.me {
            if !me.shown { lines.append(L10n.text("You've left the leaderboards. Turn on Show Me on Leaderboards in Settings › Account to come back.")) }
            else if me.rank == nil { lines.append(L10n.text("You don't have points here yet.")) }
        } else if !AccountStore.shared.signedIn {
            lines.append(L10n.text("Sign in under Settings › Account to see your own rank."))
        }
        if let updated = board.updated {
            lines.append(L10n.text("Updated %@", Date(timeIntervalSince1970: updated).formatted(date: .omitted, time: .shortened)))
        }
        return lines.joined(separator: "\n")
    }

    #if os(tvOS)
    /// The hero's line on Apple TV: the viewer's place, when they have one.
    private var myLine: String? {
        guard let me = board?.me, let rank = me.rank else { return nil }
        return L10n.text("You: No. %lld · %@", rank, Self.points(me.points))
    }
    #endif

    // MARK: Rows

    @ViewBuilder private func row(_ entry: Leaderboard.Entry, mine: Bool) -> some View {
        let label = LeaderboardRowLabel(rank: entry.rank, person: entry.person, points: entry.points, mine: mine)
        if entry.opensProfile {
            RouteLink { AudienceProfileView(id: entry.id, person: entry.person) } label: { label }
                .glassRow()
                .accessibilityIdentifier("leaderboard.row.\(entry.rank)")
        } else {
            #if os(tvOS)
            // Something the remote can rest on, as every row of a TV list is; it opens nothing.
            Button {} label: { label }.glassRow()
            #else
            label
            #endif
        }
    }

    private func myRow(_ me: Leaderboard.Me) -> some View {
        let account = AccountStore.shared.account
        let person = Audience.Person(id: nil, name: account?.displayName ?? "", avatar: account?.social?.avatar,
                                     tier: AccountStore.shared.isPro ? "pro" : AccountStore.shared.isCore ? "core" : "member")
        let label = LeaderboardRowLabel(rank: me.rank ?? 0, person: person, points: me.points, mine: true)
        #if os(tvOS)
        return Button {} label: { label }.glassRow()
        #else
        return label
        #endif
    }

    #if !os(tvOS)
    /// The viewer's own row under the list, when they rank below it.
    private func pinnedBar(_ me: Leaderboard.Me) -> some View {
        myRow(me)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glassSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(.horizontal, 16).padding(.bottom, 8)
            .frame(maxWidth: 700)
            .accessibilityIdentifier("leaderboard.me")
    }
    #endif

    // MARK: Data

    private func load(_ period: Leaderboard.Period) async {
        guard !loading.contains(period) else { return }
        loading.insert(period)
        defer { loading.remove(period) }
        // Its own task: the page's task restarting (switching tabs) mustn't cancel the request halfway.
        // The store first: it drops a session a removed install left in the keychain before anything reads it.
        let accounts = AccountStore.shared
        let fetch = Task { try await Leaderboard.fetch(period, token: AccountKeychain.token()) }
        // Meanwhile the account (read at most every few minutes): the pinned row shows its name and picture.
        await accounts.refresh()
        do {
            let fetched = try await fetch.value
            withAnimation(.easeOut(duration: 0.2)) { boards[period] = fetched }
            failures[period] = nil
        } catch {
            failures[period] = error.localizedDescription
            Diagnostics.shared.record(.warning, "leaderboard", "Leaderboard check failed: \(error.localizedDescription)")
        }
    }

    static func points(_ value: Int) -> String { L10n.text("%lld points", value) }

    /// `-qaLeaderboardPeriod 30d` (debug builds) opens the page on the last 30 days, for screenshots.
    private static var initialPeriod: Leaderboard.Period {
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "qaLeaderboardPeriod"), let period = Leaderboard.Period(rawValue: raw) { return period }
        #endif
        return .allTime
    }
}

/// One place on the leaderboard: the rank (the first three in gold, silver and bronze), the picture, the name and the
/// points. The viewer's own is marked "You".
struct LeaderboardRowLabel: View {
    let rank: Int
    let person: Audience.Person
    let points: Int
    var mine = false

    #if os(tvOS)
    private let face: CGFloat = 56, badge: CGFloat = 48, nameSize: CGFloat = 29, pointsSize: CGFloat = 27
    #else
    private let face: CGFloat = 36, badge: CGFloat = 28, nameSize: CGFloat = 16, pointsSize: CGFloat = 15
    #endif

    var body: some View {
        HStack(spacing: badge * 0.45) {
            rankBadge
            AudienceAvatar(person: person, size: face)
                .padding(max(1.5, face * 0.05))
                .background(AudienceAvatar.tierStyle(person) ?? AnyShapeStyle(Color.clear), in: Circle())
            HStack(spacing: 8) {
                Text(person.shownName).font(.system(size: nameSize, weight: mine ? .semibold : .medium)).lineLimit(1)
                if mine {
                    Text(L10n.text("You"))
                        .font(.system(size: nameSize * 0.68, weight: .bold))
                        .foregroundStyle(Brand.onAccent)
                        .padding(.horizontal, nameSize * 0.4).padding(.vertical, nameSize * 0.12)
                        .background(Color.accentColor, in: Capsule())
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            Text(points.formatted())
                .font(.system(size: pointsSize, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(rank >= 1 && rank <= 3 ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .lineLimit(1)
        }
        #if os(tvOS)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        #else
        .padding(.vertical, 2)
        #endif
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("No. %lld, %@, %@", rank, mine ? L10n.text("You") : person.shownName, PointsLeaderboardView.points(points)))
    }

    @ViewBuilder private var rankBadge: some View {
        let text = rank > 0 ? "\(rank)" : "–"
        if let colors = Self.medal(rank) {
            Text(verbatim: text)
                .font(.system(size: badge * 0.48, weight: .heavy, design: .rounded)).monospacedDigit()
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                .frame(width: badge, height: badge)
                .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1) }
        } else {
            Text(verbatim: text)
                .font(.system(size: badge * 0.5, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(.secondary)
                .minimumScaleFactor(0.6).lineLimit(1)
                .frame(width: badge, height: badge)
        }
    }

    /// Gold, silver and bronze for the first three places.
    static func medal(_ rank: Int) -> [Color]? {
        switch rank {
        case 1: [Color(red: 0.98, green: 0.8, blue: 0.33), Color(red: 0.85, green: 0.6, blue: 0.12)]
        case 2: [Color(red: 0.82, green: 0.84, blue: 0.88), Color(red: 0.6, green: 0.63, blue: 0.68)]
        case 3: [Color(red: 0.9, green: 0.62, blue: 0.4), Color(red: 0.7, green: 0.42, blue: 0.22)]
        default: nil
        }
    }
}

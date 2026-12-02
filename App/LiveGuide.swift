import SwiftUI
import TVCore

/// The program guide of a live playlist (#802): what's on each channel now and next. An XMLTV file loads once for the
/// whole playlist; a per-channel address (DIYP) is asked for each channel as it shows on screen.
@MainActor @Observable final class LiveGuide {
    let address: GuideAddress
    let context: GuideRequestContext
    private(set) var guide: ProgramGuide?
    private(set) var perChannel: [String: [Programme]] = [:]
    /// Why the guide shows nothing, when it doesn't (#3810): it didn't load, or it has nothing for these channels.
    /// Saving an address used to give no sign either way.
    private(set) var problem: String?
    @ObservationIgnored private var asked: [String: Date] = [:]
    @ObservationIgnored private var answered = false
    private let rowOwner = UUID()

    struct RowRequestID: Hashable {
        let owner: UUID
        let name: String
    }

    func rowRequestID(for channel: Channel) -> RowRequestID {
        RowRequestID(owner: rowOwner, name: channel.name)
    }

    init(address: GuideAddress, context: GuideRequestContext = .init()) { self.address = address; self.context = context }

    /// The guide a playlist uses: the address the viewer typed in for it, else its subscription entry's `epg`, else
    /// the `x-tvg-url` its M3U header names.
    static func address(for source: LiveSource, playlist: String?, in store: Store) -> GuideAddress? {
        if let typed = store.guideAddresses[source.url.absoluteString], let address = GuideAddress(typed: typed) { return address }
        for text in [source.guide, playlist].compactMap({ $0 }) {
            if let address = GuideAddress(text, relativeTo: source.url) { return address }
        }
        return nil
    }

    /// What to say when the address typed in for the playlist can't be used; the playlist's own guide is used then.
    static func unusableAddress(for source: LiveSource, in store: Store) -> String? {
        guard let typed = store.guideAddresses[source.url.absoluteString], GuideAddress(typed: typed) == nil else { return nil }
        return L10n.text("This program guide address can't be used. Enter an http(s) address of an XMLTV file, or one with {name} for each channel.")
    }

    private static var nothing: String { L10n.text("The program guide has nothing for these channels right now.") }

    func schedule(for channel: Channel) -> [Programme]? {
        switch address {
        case .xmltv: guide?.schedule(for: channel)
        case .perChannel: perChannel[channel.name]
        }
    }

    /// Loads an XMLTV guide for the playlist's channels.
    func load(_ channels: [Channel]) async {
        guard case let .xmltv(url) = address else { return }
        do {
            let loaded = try await ProgramGuides.shared.guide(url, for: channels, context: context)
            guide = loaded
            // A guide that loads but names none of the channels (or only past days) looks like no guide at all.
            problem = channels.contains { loaded.schedule(for: $0)?.isEmpty == false } ? nil : Self.nothing
        } catch {
            guard !(error is CancellationError) else { return }
            Diagnostics.shared.record(.warning, "live", "guide not loaded host=\(url.host() ?? "-"): \(error.localizedDescription)")
            problem = L10n.text("Couldn't load the program guide: %@", error.localizedDescription)
        }
    }

    /// Asks for today's programmes when the channel reappears, with a short UI retry interval.
    func fetch(_ channel: Channel) async {
        guard case .perChannel = address else { return }
        // DIYP templates ask for the display name; tvg-id may be an opaque XMLTV identifier.
        let name = channel.name, now = Date()
        if let last = asked[name], now.timeIntervalSince(last) < 30 { return }
        asked[name] = now
        if let programmes = await ProgramGuides.shared.schedule(address, name: name, context: context) {
            if !programmes.isEmpty { perChannel[name] = programmes; answered = true; problem = nil }
            else if !answered { problem = Self.nothing }
        } else {
            asked[name] = nil
        }
    }

    /// A day's programs for replay. An XMLTV guide is the one the playlist loaded, which keeps the history its
    /// replayable channels declare; a DIYP address is asked for that (China) date.
    func programmes(for channel: Channel, on date: Date) async -> [Programme] {
        switch address {
        case .xmltv:
            return guide?.schedule(for: channel) ?? []
        case .perChannel:
            return await ProgramGuides.shared.schedule(address, name: channel.name, context: context, on: date) ?? []
        }
    }
}

/// Redraws a programme line when a programme ends, and at no other time.
struct ProgrammeTimes: TimelineSchedule {
    let ends: [Date]
    init(_ schedule: [Programme]) { ends = schedule.map(\.end) }
    func entries(from start: Date, mode: TimelineScheduleMode) -> [Date] { [start] + ends.filter { $0 > start } }
}

/// What's on the channel now, as a line under its name; `otherwise` (or nothing) without a guide or a programme.
struct NowOnText: View {
    let channel: Channel
    var otherwise: String? = nil
    @Environment(LiveGuide.self) private var guide: LiveGuide?
    var body: some View {
        let schedule = guide?.schedule(for: channel) ?? []
        Group {
            if schedule.isEmpty {
                if let otherwise { Text(otherwise) }
            } else {
                TimelineView(ProgrammeTimes(schedule)) { context in
                    if let now = schedule.now(at: context.date) { Text(now.title) } else if let otherwise { Text(otherwise) }
                }
            }
        }
        .task(id: guide?.rowRequestID(for: channel)) { await guide?.fetch(channel) }
    }
}

/// The programme on now, with its times and how far in it is, and the one after: for the Apple TV guide's highlighted
/// channel. Nothing without a guide.
struct NowAndNext: View {
    let channel: Channel
    @Environment(LiveGuide.self) private var guide: LiveGuide?
    var body: some View {
        let schedule = guide?.schedule(for: channel) ?? []
        Group {
            if !schedule.isEmpty {
                TimelineView(.everyMinute) { context in
                    let date = context.date
                    VStack(alignment: .leading, spacing: 10) {
                        if let now = schedule.now(at: date) {
                            line(L10n.text("Now On"), now, emphasis: true)
                            ProgressView(value: date.timeIntervalSince(now.start), total: max(1, now.end.timeIntervalSince(now.start)))
                                .frame(maxWidth: 420)
                        }
                        if let next = schedule.next(after: date) { line(L10n.text("Coming Up"), next, emphasis: false) }
                    }
                }
            }
        }
        .task(id: guide?.rowRequestID(for: channel)) { await guide?.fetch(channel) }
    }

    private func line(_ label: String, _ programme: Programme, emphasis: Bool) -> some View {
        HStack(spacing: 14) {
            Text(label).foregroundStyle(.secondary)
            Text(programme.start, format: .dateTime.hour().minute()).monospacedDigit().foregroundStyle(.secondary)
            Text(programme.title).fontWeight(emphasis ? .semibold : .regular).lineLimit(1)
        }
    }
}

/// Asks for the address of a playlist's guide, or for none to use the playlist's own.
struct GuideAddressAlert: ViewModifier {
    @Binding var isPresented: Bool
    let source: LiveSource
    /// The address the playlist gives itself, shown as the field's placeholder.
    let automatic: String?
    let saved: () -> Void
    @Environment(Store.self) private var store
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .alert(L10n.text("Program Guide"), isPresented: $isPresented) {
                TextField(automatic ?? "https://…/epg.xml.gz", text: $text)
                    .autocorrectionDisabled()
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                Button(L10n.text("Save")) {
                    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    store.guideAddresses[source.url.absoluteString] = value.isEmpty ? nil : value
                    saved()
                }
                Button(L10n.text("Cancel"), role: .cancel) {}
            } message: {
                Text(L10n.text("An XMLTV file (.xml or .xml.gz), or an address with {name} for each channel. Leave it empty to use the playlist's own guide."))
            }
            .onChange(of: isPresented) { _, shown in if shown { text = store.guideAddresses[source.url.absoluteString] ?? "" } }
    }
}

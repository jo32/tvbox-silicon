import Combine
import SwiftUI
import TVCore

/// The program guide of a live playlist (#802): what's on each channel now and next. An XMLTV file loads once for the
/// whole playlist; a per-channel address (DIYP) is asked for each channel as it shows on screen.
@MainActor final class LiveGuide: ObservableObject {
    let address: GuideAddress
    @Published private(set) var guide: ProgramGuide?
    @Published private(set) var perChannel: [String: [Programme]] = [:]
    let context: GuideRequestContext
    private var asked: [String: Date] = [:]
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
        let typed = store.guideAddresses[source.url.absoluteString]
        for text in [typed, source.guide, playlist].compactMap({ $0 }) {
            if let address = GuideAddress(text, relativeTo: source.url) { return address }
        }
        return nil
    }

    func schedule(for channel: Channel) -> [Programme]? {
        switch address {
        case .xmltv: guide?.schedule(for: channel)
        case .perChannel: perChannel[channel.name]
        }
    }

    /// Loads an XMLTV guide for the playlist's channels.
    func load(_ channels: [Channel]) async {
        guard case let .xmltv(url) = address else { return }
        do { guide = try await ProgramGuides.shared.guide(url, for: channels, context: context) }
        catch {
            guard !(error is CancellationError) else { return }
            Diagnostics.shared.record(.warning, "live", "guide not loaded host=\(url.host() ?? "-"): \(error.localizedDescription)")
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
            if !programmes.isEmpty { perChannel[name] = programmes }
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

/// `@EnvironmentObject` 不接受 Optional，這層把可為 nil 的 LiveGuide 放進環境，並轉送它的變更。
@MainActor final class LiveGuideHolder: ObservableObject {
    @Published var value: LiveGuide? {
        didSet {
            cancellation = nil
            if let value {
                cancellation = value.objectWillChange
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _ in self?.objectWillChange.send() }
            }
        }
    }
    private var cancellation: AnyCancellable?
    init(_ value: LiveGuide?) { self.value = value }
}

/// What's on the channel now, as a line under its name; `otherwise` (or nothing) without a guide or a programme.
struct NowOnText: View {
    let channel: Channel
    var otherwise: String? = nil
    @EnvironmentObject private var guide: LiveGuideHolder
    var body: some View {
        let schedule = guide.value?.schedule(for: channel) ?? []
        Group {
            if schedule.isEmpty {
                if let otherwise { Text(otherwise) }
            } else {
                TimelineView(ProgrammeTimes(schedule)) { context in
                    if let now = schedule.now(at: context.date) { Text(now.title) } else if let otherwise { Text(otherwise) }
                }
            }
        }
        .task(id: guide.value?.rowRequestID(for: channel)) { await guide.value?.fetch(channel) }
    }
}

/// The programme on now, with its times and how far in it is, and the one after: for the Apple TV guide's highlighted
/// channel. Nothing without a guide.
struct NowAndNext: View {
    let channel: Channel
    @EnvironmentObject private var guide: LiveGuideHolder
    var body: some View {
        let schedule = guide.value?.schedule(for: channel) ?? []
        Group {
            if !schedule.isEmpty {
                TimelineView(.everyMinute) { context in
                    let date = context.date
                    VStack(alignment: .leading, spacing: 10) {
                        if let now = schedule.now(at: date) {
                            line(L10n.text("Now On"), now, emphasis: true)
                            ProgressView(value: date.timeIntervalSince(now.start), total: now.end.timeIntervalSince(now.start))
                                .frame(maxWidth: 420)
                        }
                        if let next = schedule.next(after: date) { line(L10n.text("Coming Up"), next, emphasis: false) }
                    }
                }
            }
        }
        .task(id: guide.value?.rowRequestID(for: channel)) { await guide.value?.fetch(channel) }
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
    @EnvironmentObject private var store: Store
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
            .compatOnChange(of: isPresented) { _, shown in if shown { text = store.guideAddresses[source.url.absoluteString] ?? "" } }
    }
}

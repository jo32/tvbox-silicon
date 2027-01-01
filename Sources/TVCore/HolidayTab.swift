import Foundation

/// Where the Holidays tab goes among the app's sections while a holiday lasts. The rules only, on any kind of section, so
/// they are tested without the app.
public enum HolidayTab {
    public enum Place: Sendable { case first, last, more }

    /// A phone's bar and More with `tab` at `place`; nil leaves it out (no holiday, or its page is elsewhere). A place it
    /// was dragged to is kept while it fits `place`. A full bar's last tab leads More meanwhile, and comes back after.
    public static func arrange<Section: Equatable>(_ tab: Section, at place: Place?, bar: [Section], more: [Section],
                                                   slots: Int) -> (bar: [Section], more: [Section]) {
        let saved = bar.firstIndex(of: tab)
        switch place {
        case .first where saved == 0, .last where (saved ?? 0) > 0, .more where more.contains(tab): return (bar, more)
        default: break
        }
        var bar = bar.filter { $0 != tab }, more = more.filter { $0 != tab }
        if saved != nil, !more.isEmpty { bar.append(more.removeFirst()) }
        guard let place, !bar.isEmpty else { return (bar, more) }
        if place == .more { more.insert(tab, at: 0); return (bar, more) }
        if bar.count >= slots { more.insert(bar.removeLast(), at: 0) }
        if place == .first { bar.insert(tab, at: 0) } else { bar.append(tab) }
        return (bar, more)
    }

    /// One list, as a sidebar has it: it has no More, so that is its end.
    public static func order<Section: Equatable>(_ tab: Section, at place: Place?, in sections: [Section]) -> [Section] {
        let saved = sections.firstIndex(of: tab) ?? 0, others = sections.filter { $0 != tab }
        switch place {
        case .first: return [tab] + others
        case .last, .more: return saved > 0 ? sections : others + [tab]
        case nil: return others
        }
    }

    /// The exact spot a website's tab was dragged to in the tab bar editor: its place in the bar, or in More.
    public enum Spot: Equatable, Sendable {
        case bar(Int), more(Int)

        public init?(_ saved: String) {
            let parts = saved.split(separator: ":")
            guard parts.count == 2, let index = Int(parts[1]), index >= 0 else { return nil }
            switch parts[0] {
            case "bar": self = .bar(index)
            case "more": self = .more(index)
            default: return nil
            }
        }
        public var saved: String {
            switch self {
            case .bar(let index): "bar:\(index)"
            case .more(let index): "more:\(index)"
            }
        }
        /// Where `tab` is in a bar and More.
        public init?<Section: Equatable>(of tab: Section, bar: [Section], more: [Section]) {
            if let index = bar.firstIndex(of: tab) { self = .bar(index) }
            else if let index = more.firstIndex(of: tab) { self = .more(index) }
            else { return nil }
        }
    }

    /// A sidebar, without `tab` so far, with it at `spot`: one list, so a tab the phone keeps in More is at its end.
    public static func insert<Section>(_ tab: Section, at spot: Spot, in sections: [Section]) -> [Section] {
        var sections = sections
        if case .bar(let index) = spot { sections.insert(tab, at: min(index, sections.count)) } else { sections.append(tab) }
        return sections
    }

    /// A bar and More, without `tab` so far, with it at `spot`. A full bar's last tab leads More meanwhile. A spot past the
    /// bar's places (dragged there in a sidebar, which is one list) is in More.
    public static func insert<Section>(_ tab: Section, at spot: Spot, bar: [Section], more: [Section], slots: Int) -> (bar: [Section], more: [Section]) {
        var bar = bar, more = more
        switch spot {
        case .bar(let index) where index < slots:
            if bar.count >= slots { more.insert(bar.removeLast(), at: 0) }
            bar.insert(tab, at: min(index, bar.count))
        case .bar(let index): more.insert(tab, at: min(index - slots, more.count))
        case .more(let index): more.insert(tab, at: min(index, more.count))
        }
        return (bar, more)
    }
}

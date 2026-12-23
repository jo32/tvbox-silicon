import Foundation

/// Where the Holidays tab goes among the app's sections while a holiday lasts. The rules only, on any kind of section, so
/// they are tested without the app.
public enum HolidayTab {
    public enum Place: Sendable { case first, last, more }

    /// The place in force: the viewer's own once they chose one. Until then `usual`, but at the end of the bar the first
    /// time the app runs in a new holiday, so the holiday is seen once without taking a tab's place for good.
    public static func place(chosen: Place?, usual: Place, arriving: Bool) -> Place {
        chosen ?? (arriving ? .last : usual)
    }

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
}

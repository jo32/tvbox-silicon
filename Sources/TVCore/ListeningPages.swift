import Foundation

/// The listening pages More lists beside the sections (Podcasts, Audiobooks, #9218): they have no
/// `AppSection` of their own, so Hide or Show Sections could not switch them off (#10079, #10033).
public enum ListeningPage: String, CaseIterable, Sendable {
    case podcasts, audiobooks

    /// Where the viewer's own switches are kept, beside `hiddenAppSections`: comma-separated raw
    /// values, per device, not backed up, as the section switches are.
    public static let hiddenKey = "hiddenListeningPages"

    public static func hidden(from stored: String) -> Set<ListeningPage> {
        Set(stored.split(separator: ",").compactMap { ListeningPage(rawValue: String($0)) })
    }
    public static func stored(_ hidden: Set<ListeningPage>) -> String {
        hidden.map(\.rawValue).sorted().joined(separator: ",")
    }
    /// A page shows while its own switch is on, the section it belongs to (Music for Podcasts,
    /// Novels for Audiobooks) is shown, and — for Audiobooks — the shelf holds one.
    public static func shows(_ page: ListeningPage, hidden: Set<ListeningPage>,
                             parentHidden: Bool, hasContent: Bool = true) -> Bool {
        !hidden.contains(page) && !parentHidden && hasContent
    }
}

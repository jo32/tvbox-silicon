import Foundation

/// How many sources of each runtime Global Search asks at once. Each runtime searches in its own lane (`GlobalSearch`),
/// so a slow lane never holds up the others, and each lane's width can be set on its own from the search page's View
/// Options. Script sources spend a search waiting on their sites, not the CPU, so they ask 20 at a time; JAR sources
/// share one JVM and keep 5.
public enum SearchWidths {
    public enum Lane: String, CaseIterable, Identifiable, Sendable {
        /// Python sources: the embedded CPython on iPhone, iPad and Apple TV, one process per source on the Mac.
        case python
        /// JavaScript (drpy and other TVBox scripts): QuickJS on iPhone, iPad and Apple TV, Node on the Mac.
        case javascript
        /// CatPawOpen bundles, which run in Node.
        case node
        /// JAR spiders in the plugin JVM.
        case java
        public var id: String { rawValue }
        /// The setting's name: the runtime, as source authors know it.
        public var title: String {
            switch self {
            case .python: "Python"
            case .javascript: "JavaScript (QuickJS)"
            case .node: "CatPawOpen (Node.js)"
            case .java: "Java (JAR)"
            }
        }
    }

    /// The widths offered. The ceiling keeps one search from starting more runtimes than a phone can hold.
    public static let choices = [1, 2, 3, 5, 8, 10, 15, 20, 25, 30]
    public static var maximum: Int { choices.last ?? 30 }

    public static func defaultWidth(_ lane: Lane) -> Int { lane == .java ? 5 : 20 }

    /// The setting's key. `-searchWidth.python 5` on the command line sets one for a run.
    public static func key(_ lane: Lane) -> String { "searchWidth." + lane.rawValue }

    public static func width(_ lane: Lane, defaults: UserDefaults = .standard) -> Int {
        let stored = defaults.integer(forKey: key(lane))
        return stored > 0 ? min(stored, maximum) : defaultWidth(lane)
    }

    /// Sets a lane's width; nil (or the default) goes back to the default.
    public static func set(_ width: Int?, for lane: Lane, defaults: UserDefaults = .standard) {
        if let width, width != defaultWidth(lane) { defaults.set(min(max(1, width), maximum), forKey: key(lane)) }
        else { defaults.removeObject(forKey: key(lane)) }
    }

    public static func isDefault(defaults: UserDefaults = .standard) -> Bool {
        Lane.allCases.allSatisfy { width($0, defaults: defaults) == defaultWidth($0) }
    }
}

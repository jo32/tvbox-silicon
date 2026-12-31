import Foundation

extension URL {
    /// Where the app keeps files of its own: Application Support, or Caches on Apple TV, which refuses an app any other
    /// folder (the simulator doesn't, so only a real Apple TV shows the failure) and may empty it when space runs low.
    public static var keptFiles: URL {
        #if os(tvOS)
        cachesDirectory
        #else
        applicationSupportDirectory
        #endif
    }
}

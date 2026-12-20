import SwiftUI
import TVCore

extension Store {
    /// A saved film whose source is no longer in the subscription searches every source by its title (#8305) instead
    /// of stopping at the alert. A saved title without words keeps the alert.
    func searchMissingFavoriteSource(_ video: FavoriteVideo) {
        let name = FavoriteSourceRecovery.query(for: video)
        if name.isEmpty { reportMissingFavoriteSource() } else { searchVideos(name) }
    }
}

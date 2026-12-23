import Foundation
import TVCore

/// Reads Watch Now's kept answers off the main thread as the app opens or a profile is switched to (#8845), so its
/// first frame shows the last covers instead of skeletons while the sources answer. Each store's `restore()` is shared
/// with the page's own loads, so the disk is read once and each row goes on screen as soon as it is decoded.
enum WatchNowPreload {
    @MainActor static func start(_ store: Store) {
        Task { await store.watchNowLayout.categoryRows.restore() }
        Task { await store.watchNowHomes.restore() }
        Task {
            guard let config = store.subscription else { return }
            let keys = store.recommendationSites(config).map { site in
                AnswerCache.watchNowRecommendationsKey(config.origin.absoluteString,
                                                       subscriptionDate: config.importedAt, site: site.key)
            }
            await store.recommendationModel.restore(keys)
        }
    }
}

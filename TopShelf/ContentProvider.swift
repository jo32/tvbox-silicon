import Foundation
import TVServices

/// Yingxia's Top Shelf (#3686): Continue Watching and Favorites of the profile open in the app, while Yingxia is in the
/// Home Screen's top row. It shows the snapshot the app writes into the App Group container
/// (App/TopShelfPublisher.swift, Sources/TVCore/TopShelfSnapshot.swift) and does nothing else: no network, none of the
/// app's stores or runtimes. With no rows (nothing watched, a locked profile, Incognito from the start) the system shows
/// the app's own Top Shelf image.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        guard let storage = TopShelfStorage.appGroup(), let snapshot = storage.read() else { return completionHandler(nil) }
        let slides = (snapshot.carousel ?? []).compactMap { item -> TVTopShelfCarouselItem? in
            guard let image = item.image, storage.hasImage(image), let url = item.link.flatMap(URL.init(string:)) else { return nil }
            let slide = TVTopShelfCarouselItem(identifier: item.id)
            slide.title = item.title
            slide.summary = item.subtitle
            slide.setImageURL(storage.imageFile(image), for: .screenScale1x)
            slide.setImageURL(storage.imageFile(image), for: .screenScale2x)
            slide.displayAction = TVTopShelfAction(url: url)
            return slide
        }
        if !slides.isEmpty { return completionHandler(TVTopShelfCarouselContent(style: .details, items: slides)) }
        // Rows that were emptied (the history deleted) are answered as empty content, which the system shows its image for
        // too: after nil, an Apple TV went on showing the rows it had (#10455).
        let sections = snapshot.sections.map { section in
            let collection = TVTopShelfItemCollection(items: section.items.map { Self.item($0, in: section, storage: storage) })
            collection.title = section.title
            return collection
        }
        completionHandler(TVTopShelfSectionedContent(sections: sections))
    }

    private static func item(_ item: TopShelfItem, in section: TopShelfSection, storage: TopShelfStorage) -> TVTopShelfSectionedItem {
        // The same title can be in both rows.
        let shelf = TVTopShelfSectionedItem(identifier: section.id + "/" + item.id)
        shelf.title = item.title
        shelf.imageShape = .poster
        if let image = item.image, storage.hasImage(image) {
            // One poster for both scales: the app saves it large enough for a 4K TV's 2x.
            let file = storage.imageFile(image)
            shelf.setImageURL(file, for: .screenScale1x)
            shelf.setImageURL(file, for: .screenScale2x)
        }
        if let progress = item.progress, progress > 0 { shelf.playbackProgress = progress }
        if let link = item.link.flatMap(URL.init(string:)) { shelf.displayAction = TVTopShelfAction(url: link) }
        if let link = (item.playLink ?? item.link).flatMap(URL.init(string:)) { shelf.playAction = TVTopShelfAction(url: link) }
        return shelf
    }
}

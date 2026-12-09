import MonochromeKit
import TVServices

/// The Top Shelf: the library's recent albums, liked tracks and saved albums,
/// from what the app last wrote into the App Group.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        guard let snapshot = TopShelfSnapshot.load(), !snapshot.sections.isEmpty else { return nil }
        let sections = snapshot.sections.map { section in
            let items = section.items.map { entry in
                let item = TVTopShelfSectionedItem(identifier: entry.id)
                item.title = entry.title
                item.imageShape = .square
                if let url = entry.imageURL { item.setImageURL(url, for: [.screenScale1x, .screenScale2x]) }
                item.playAction = TVTopShelfAction(url: entry.link)
                item.displayAction = TVTopShelfAction(url: entry.link)
                return item
            }
            let collection = TVTopShelfItemCollection(items: items)
            collection.title = section.title
            return collection
        }
        return TVTopShelfSectionedContent(sections: sections)
    }
}

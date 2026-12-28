import CoreGraphics
import Foundation
import Testing
@testable import TVCore

/// Panel by Panel: gutters straight, crossed and slanted, in both reading directions.
@Suite struct MangaPanelsTests {
    /// A white page with framed panels, grey inside, as a scan is.
    private func page(_ width: Int = 480, _ height: Int = 680, paper: CGFloat = 1, draw: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: paper, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Drawn from the top left, as the panels are named.
        context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
        draw(context)
        return context.makeImage()!
    }
    private func panel(_ context: CGContext, _ rect: CGRect, fill: CGFloat? = 0.6) {
        if let fill { context.setFillColor(gray: fill, alpha: 1); context.fill(rect) }
        context.setStrokeColor(gray: 0, alpha: 1); context.setLineWidth(3); context.stroke(rect)
    }
    private func close(_ found: CGRect, _ rect: CGRect, _ width: CGFloat = 480, _ height: CGFloat = 680) -> Bool {
        abs(found.minX * width - rect.minX) < 10 && abs(found.minY * height - rect.minY) < 10
            && abs(found.maxX * width - rect.maxX) < 10 && abs(found.maxY * height - rect.maxY) < 10
    }
    private let grid = [CGRect(x: 20, y: 20, width: 440, height: 200), CGRect(x: 20, y: 236, width: 210, height: 200),
                        CGRect(x: 246, y: 236, width: 214, height: 200), CGRect(x: 20, y: 452, width: 440, height: 208)]

    @Test func readsAGridInTheComicsDirection() {
        let image = page { context in grid.forEach { panel(context, $0) } }
        let left = MangaPanels.find(image, rightToLeft: false), right = MangaPanels.find(image, rightToLeft: true)
        #expect(left.count == 4 && right.count == 4)
        #expect(zip(left, grid).allSatisfy { close($0, $1) })
        #expect(zip(right, [grid[0], grid[2], grid[1], grid[3]]).allSatisfy { close($0, $1) })
    }

    @Test func whiteInsideAPanelIsNotAGutter() {
        let image = page { context in grid.forEach { panel(context, $0, fill: nil) } }
        #expect(MangaPanels.find(image, rightToLeft: false).count == 4)
    }

    @Test func aBubbleOverAGutterDoesNotJoinPanels() {
        let image = page { context in
            grid.forEach { panel(context, $0) }
            context.setFillColor(gray: 0.3, alpha: 1); context.fillEllipse(in: CGRect(x: 300, y: 200, width: 50, height: 60))
        }
        #expect(MangaPanels.find(image, rightToLeft: true).count == 4)
    }

    @Test func blackGutters() {
        let image = page(paper: 0) { context in grid.forEach { context.setFillColor(gray: 0.7, alpha: 1); context.fill($0) } }
        #expect(MangaPanels.find(image, rightToLeft: false).count == 4)
    }

    @Test func slantedGutter() {
        let image = page { context in
            func shape(_ points: [CGPoint]) {
                context.addLines(between: points); context.closePath()
                context.setFillColor(gray: 0.5, alpha: 1); context.setStrokeColor(gray: 0, alpha: 1); context.setLineWidth(3)
                context.drawPath(using: .fillStroke)
            }
            shape([.init(x: 20, y: 20), .init(x: 460, y: 20), .init(x: 460, y: 280), .init(x: 20, y: 360)])
            shape([.init(x: 20, y: 380), .init(x: 460, y: 300), .init(x: 460, y: 660), .init(x: 20, y: 660)])
        }
        let found = MangaPanels.find(image, rightToLeft: true)
        #expect(found.count == 2)
        #expect(found.first.map { $0.minY < 0.05 } == true)
    }

    @Test func oneOrNoPictureReadsWhole() {
        #expect(MangaPanels.find(page { panel($0, CGRect(x: 20, y: 20, width: 440, height: 640)) }, rightToLeft: true).isEmpty)
        #expect(MangaPanels.find(page { _ in }, rightToLeft: true).isEmpty)
        #expect(MangaPanels.find(page { $0.setFillColor(gray: 0.4, alpha: 1); $0.fill(CGRect(x: 0, y: 0, width: 480, height: 680)) }, rightToLeft: true).isEmpty)
    }

    @Test func theCameraCentresAPanel() {
        let page = CGRect(x: 0, y: 100, width: 400, height: 600), screen = CGSize(width: 400, height: 800)
        let whole = MangaPanels.camera(panel: nil, page: page, screen: screen)
        #expect(whole.scale == 1 && whole.offset == .zero)
        let panel = CGRect(x: 0.5, y: 0, width: 0.5, height: 0.25)
        let shot = MangaPanels.camera(panel: panel, page: page, screen: screen, room: 1)
        #expect(shot.scale == 2)
        // The panel's centre (300, 175), magnified about the screen's middle and moved, lands in the middle.
        #expect((300 - 200) * shot.scale + 200 + shot.offset.width == 200)
        #expect((175 - 400) * shot.scale + 400 + shot.offset.height == 400)
    }
}

@Suite struct MangaBookshelfTests {
    private func comic(_ id: String) -> MangaComic { MangaComic(id: id, sourceKey: "s", title: id) }
    private func progress(_ id: String, at index: Int = 0, of count: Int = 10, left: Int? = nil, age: Double = 0) -> MangaLibrary.Progress {
        .init(comic: comic(id), chapterID: "\(index)", chapterTitle: "", chapterIndex: index, chapterCount: count, page: 4, pageCount: 10,
              chaptersLeft: left, updated: Date(timeIntervalSince1970: 1000 - age))
    }
    private func entries(_ category: MangaBookshelf.Category, _ sort: MangaLibrary.FavoriteSort = .updates, showsHistory: Bool = true) -> [String] {
        var updates = MangaUpdates()
        updates.found(3, for: "s@b"); updates.found(5, for: "s@b"); updates.found(7, for: "s@a")
        return MangaBookshelf.entries(category: category,
                                      favorites: [.init(comic: comic("a"), added: Date(timeIntervalSince1970: 1)), .init(comic: comic("b"), added: Date(timeIntervalSince1970: 2))],
                                      history: [progress("c"), progress("a", age: 50)],
                                      bookmarks: [.init(comic: comic("d"), chapterID: "1", chapterTitle: "One", chapterIndex: 0)],
                                      cached: [comic("e"), comic("a")], updates: updates, sort: sort, showsHistory: showsHistory).map(\.comic.id)
    }

    @Test func categories() {
        #expect(entries(.all) == ["b", "a", "c", "d", "e"])
        #expect(entries(.all, showsHistory: false) == ["b", "a", "d", "e"])
        #expect(entries(.favorites) == ["b", "a"])
        #expect(entries(.reading) == ["c", "a"])
        #expect(entries(.new) == ["b"])
        #expect(entries(.bookmarks) == ["d"])
        #expect(entries(.cached) == ["e", "a"])
    }

    @Test func sorts() {
        #expect(entries(.all, .title) == ["a", "b", "c", "d", "e"])
        #expect(entries(.all, .added) == ["b", "a", "c", "d", "e"])
        #expect(entries(.all, .recentlyRead) == ["c", "a", "b", "d", "e"])
    }

    @Test func countsChapters() {
        let entry = MangaBookshelf.Entry(comic: comic("a"), progress: progress("a", at: 6, of: 24))
        #expect(entry.count! == (7, 24))
        #expect(abs(entry.fraction - 6.5 / 24) < 0.0001)
        // A comic told twice (chapters, then volumes) counts the group being read.
        #expect(MangaBookshelf.Entry(comic: comic("a"), progress: progress("a", at: 6, of: 40, left: 3)).count! == (7, 10))
        #expect(MangaBookshelf.Entry(comic: comic("a"), listed: 12).count! == (0, 12))
        #expect(MangaBookshelf.Entry(comic: comic("a"), listed: 12).fraction == 0)
        #expect(MangaBookshelf.Entry(comic: comic("a")).count == nil)
        #expect(MangaBookshelf.Entry(comic: comic("a"), progress: progress("a", at: 0, of: 0)).count == nil)
    }

    @Test func packsShelves() {
        #expect(MangaBookshelf.shelves(widths: [30, 30, 30, 30], room: 70) == [0..<2, 2..<4])
        #expect(MangaBookshelf.shelves(widths: [90, 10], room: 70) == [0..<1, 1..<2])
        #expect(MangaBookshelf.shelves(widths: [], room: 70).isEmpty)
        #expect(MangaBookshelf.build("x", salt: 1) == MangaBookshelf.build("x", salt: 1))
    }

    @Test func spineTitles() {
        #expect(MangaBookshelf.upright("花甲 公主", limit: 8) == "花\n甲\n公\n主")
        #expect(MangaBookshelf.upright("メガネー男", limit: 4) == "メ\nガ\nネ\n︙")
        #expect(MangaBookshelf.upright("Omega Complex", limit: 8) == nil)
        #expect(MangaBookshelf.upright("", limit: 8) == nil)
    }
}

@Suite struct MangaColoringTests {
    private func image(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(context)
        return context.makeImage()!
    }
    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> [Int] {
        let data = image.dataProvider!.data! as Data, at = y * image.bytesPerRow + x * 4
        return (0..<3).map { Int(data[at + $0]) }
    }

    @Test func asksOnlyServersWithAnImageModel() {
        func service(_ provider: APIKeyProvider) -> MangaColoring.Service? { MangaColoring.service(for: provider.connection.map(AgentConnection.apiKey)) }
        #expect(service(.openAI)?.url.absoluteString == "https://api.openai.com/v1/images/edits")
        #expect(service(.openRouter)?.url.absoluteString == "https://openrouter.ai/api/v1/images")
        for provider in [APIKeyProvider.deepSeek, .claude, .kimi, .qwen, .glm] { #expect(service(provider) == nil) }
        #expect(MangaColoring.service(for: .chatGPT(accountLabel: "a")) == nil)
        #expect(MangaColoring.service(for: nil) == nil)
        let own = APIKeyConnection(baseURL: URL(string: "https://relay.example/v1")!, wire: .chatCompletions)
        #expect(MangaColoring.service(for: .apiKey(own))?.url.absoluteString == "https://relay.example/v1/images/edits")
        let claude = APIKeyConnection(baseURL: APIKeyProvider.claude.connection!.baseURL, wire: .responses)
        #expect(MangaColoring.service(for: .apiKey(claude)) == nil)
    }

    @Test func requestAndAnswer() throws {
        let canvas = try #require(MangaColoring.canvas(width: 700, height: 1000))
        let open = MangaColoring.body(MangaColoring.service(for: .apiKey(.openAI))!, canvas: canvas, picture: Data([1]))
        #expect(open["size"]?.string == "1024x1536")
        #expect(open["images"]?.array?.first?["image_url"]?.string == "data:image/jpeg;base64,AQ==")
        let router = MangaColoring.body(MangaColoring.service(for: .apiKey(APIKeyProvider.openRouter.connection!))!, canvas: canvas, picture: Data([1]))
        #expect(router["aspect_ratio"]?.string == "2:3")
        #expect(router["input_references"]?.array?.first?["image_url"]?["url"]?.string == "data:image/jpeg;base64,AQ==")
        #expect(try MangaColoring.picture(in: Data(#"{"data":[{"b64_json":"AQ=="}]}"#.utf8)) == Data([1]))
        #expect(throws: AgentFailure.self) { try MangaColoring.picture(in: Data("{}".utf8)) }
    }

    @Test func pagesFitTheCanvas() throws {
        let page = try #require(MangaColoring.canvas(width: 700, height: 1000))
        #expect(page.page == CGRect(x: 0, y: 36, width: 1024, height: 1463) || page.page == CGRect(x: 0, y: 37, width: 1024, height: 1463))
        #expect(MangaColoring.canvas(width: 1500, height: 1000)?.width == 1536)
        #expect(MangaColoring.canvas(width: 1000, height: 1000)?.height == 1024)
        #expect(MangaColoring.canvas(width: 800, height: 9000) == nil)
    }

    @Test func tellsColorFromYellowedPaper() {
        #expect(!MangaColoring.isColored(image(200, 300) { $0.setFillColor(CGColor(gray: 0.3, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 100, height: 300)) }))
        #expect(!MangaColoring.isColored(image(200, 300) { $0.setFillColor(CGColor(srgbRed: 1, green: 0.95, blue: 0.82, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 200, height: 300)) }))
        #expect(MangaColoring.isColored(image(200, 300) { $0.setFillColor(CGColor(srgbRed: 0.9, green: 0.3, blue: 0.2, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 100, height: 300)) }))
    }

    /// The page's lines stay, the colour comes, and a line only the model drew doesn't show.
    @Test func takesOnlyTheColor() throws {
        let page = image(400, 400) { $0.setFillColor(CGColor(gray: 0, alpha: 1)); $0.fill(CGRect(x: 100, y: 0, width: 4, height: 400)) }
        let colored = image(400, 400) {
            $0.setFillColor(CGColor(srgbRed: 1, green: 0.7, blue: 0.6, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
            $0.setFillColor(CGColor(gray: 0, alpha: 1)); $0.fill(CGRect(x: 300, y: 0, width: 3, height: 400))
        }
        let result = try #require(MangaColoring.apply(colored, to: page))
        #expect(pixel(result, 101, 200).allSatisfy { $0 < 20 })
        let skin = pixel(result, 200, 200)
        #expect(skin[0] > skin[2] + 50)
        #expect(pixel(result, 301, 200).allSatisfy { $0 > 110 })
    }

    @Test func keepsPagesWithinTheBudget() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "manga-colors-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        var pages = MangaColoredPages(folder: folder)
        pages.keep(image(40, 60) { _ in }, "a")
        #expect(pages.image("a")?.width == 40)
        #expect(pages.image("b") == nil)
        pages.budget = 1
        pages.trim()
        #expect(pages.image("a") == nil)
    }

    @Test func pagesUnusedForDaysGo() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "manga-colors-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pages = MangaColoredPages(folder: folder, life: 3 * 86_400)
        pages.keep(image(40, 60) { _ in }, "old")
        let file = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -4 * 86_400)], ofItemAtPath: file.path)
        pages.keep(image(40, 60) { _ in }, "new")
        #expect(!pages.has("old") && pages.has("new"))
        // One a service was paid for stays.
        let paid = MangaColoredPages(folder: folder)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -40 * 86_400)],
                                              ofItemAtPath: try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first).path)
        paid.trim()
        #expect(paid.has("new"))
    }
}

@Suite struct MangaStatsTests {
    @Test func statsLeaveTheGroups() {
        let facts = MangaDetailFacts(tags: [(name: "人气", values: ["4.3万"]), (name: "评分", values: ["10.0分"]), (name: "Followers", values: ["99"]),
                                            (name: "Views", values: ["none yet"]), (name: "female", values: ["glasses"])])
        #expect(facts.stats.map(\.value) == ["99", "4.3万", "10.0分"])
        #expect(facts.stats.map(\.name) == ["Followers", "人气", "评分"])
        #expect(facts.groups.map(\.name) == ["Views", "female"])
    }
}

@Suite struct MangaColorModelTests {
    @Test func pagesArePaddedToTheNetworksGrid() throws {
        let shape = try #require(MangaColorModel.shape(width: 1000, height: 1500, longSide: 384))
        #expect(shape == .init(width: 256, height: 384, contentWidth: 256, contentHeight: 384))
        #expect(MangaColorModel.shape(width: 700, height: 1000, longSide: 384)?.width == 288)
        #expect(MangaColorModel.shape(width: 700, height: 9000, longSide: 384) == nil)
        #expect(MangaColorModel.shape(width: 0, height: 0, longSide: 384) == nil)
    }

    @Test func shortMemoryColorsSmaller() {
        #expect(MangaColorModel.longSide(free: 3 << 30) == 576)
        #expect(MangaColorModel.longSide(free: 1 << 30) == 384)
        #expect(MangaColorModel.longSide(free: 300 << 20) == 288)
    }

    /// Grey in the first channel with white around it, no hints; the answer comes back without that white.
    @Test func picturesGoInAndOut() throws {
        let context = try #require(CGContext(data: nil, width: 40, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let shape = MangaColorModel.Shape(width: 64, height: 64, contentWidth: 40, contentHeight: 64)
        let page = try #require(context.makeImage())
        let input = try #require(MangaColorModel.input(page, shape))
        #expect(input.count == 64 * 64 * 5)
        #expect(input[0] < 0.05 && input[63] == 1)
        #expect(input[(64 * 64)...].allSatisfy { $0 == 0 })
        let picture = try #require(MangaColorModel.picture([Float](repeating: 1, count: 64 * 64 * 3), shape))
        #expect(picture.width == 40 && picture.height == 64)
        #expect(MangaColorModel.picture([Float](repeating: .nan, count: 64 * 64 * 3), shape) == nil)
    }
}

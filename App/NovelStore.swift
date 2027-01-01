import SwiftUI
import TVCore

/// The Novels section's state: subscribed Legado book source lists, the bookshelf and the reader's settings.
@MainActor @Observable final class NovelStore {
    static let shared = NovelStore()

    private(set) var lists: [NovelSourceList] = NovelSources.shared.lists
    /// Lists a page of lists offered, to add one by one in Book Sources.
    private(set) var offers: [NovelSourceOffer] = NovelSources.shared.offers
    private(set) var sources: [NovelSource] = NovelSources.shared.all
    private(set) var enabledKeys: Set<String> = Set(NovelSources.shared.enabled.map(\.key))
    private(set) var shelf: [NovelLibrary.ShelfBook] = NovelProfileStorage.main.shelf()
    /// Whose shelf this is (#7599).
    @ObservationIgnored private var storage = NovelProfileStorage.main
    /// Goes up each time another profile's shelf opens, so work begun for one doesn't land on the next.
    @ObservationIgnored private(set) var shelfGeneration = 0
    /// Every profile's shelf. Set by the app; tests and QA's isolated data have one.
    @ObservationIgnored var allShelves: @MainActor () -> [NovelProfileStorage] = { [] }
    /// What the last search found, kept while the app runs so Back to the search shows it again.
    var lastSearch: (keyword: String, hits: [NovelSearchHit]) = ("", [])
    /// What a change-source search found for each book title, so reopening the picker after picking an unusable source
    /// reuses it instead of searching again (#2971); a Global Search's other copies seed it (#6703). The shelf's books keep
    /// theirs between launches (#4600): Change Source lists them at once, and Search All Sources looks again.
    var sourceAlternatives: [String: [NovelBook]] = NovelLibrary.load("found-sources.json", as: [String: [NovelBook]].self) ?? [:] {
        didSet { saveAlternatives() }
    }
    /// The source keys pinned to the top of each book's Change Source list (#4600), by the book's match: kept apart
    /// from `found-sources.json` so the found lists keep their shape, and kept for a book not on the shelf too.
    var sourcePins: NovelSourcePins = NovelLibrary.load("pinned-sources.json", as: NovelSourcePins.self) ?? NovelSourcePins() {
        didSet { savePins() }
    }
    /// The group search is limited to (nil: every source that is on). Big lists hold thousands of sources.
    var searchGroup: String? {
        didSet { UserDefaults.standard.set(searchGroup, forKey: "novel.searchGroup"); recomputeScope() }
    }
    /// What a novel search matches: the title, or the author (#2974).
    var searchDimension: CatalogSearchDimension = CatalogSearchDimension(rawValue: UserDefaults.standard.string(forKey: "novel.searchDimension") ?? "") ?? .title {
        didSet { UserDefaults.standard.set(searchDimension.rawValue, forKey: "novel.searchDimension") }
    }
    /// How closely a novel search filters source answers.
    var searchMode: CatalogSearchMode = CatalogSearchMode(rawValue: UserDefaults.standard.string(forKey: "novel.searchMode") ?? "") ?? .fuzzy {
        didSet { UserDefaults.standard.set(searchMode.rawValue, forKey: "novel.searchMode") }
    }
    /// Search only the source the section is currently exploring (#2873): the picker cannot list every source
    /// (big lists hold thousands), but the one being browsed is the one the viewer wants to search in.
    var searchSourceKey: String? {
        didSet { UserDefaults.standard.set(searchSourceKey, forKey: "novel.searchSourceKey"); recomputeScope() }
    }
    /// The source a "current source" search asks: the one being explored, when it is searchable.
    var searchSource: NovelSource? { searchSourceKey.flatMap { key in searchable.first { $0.key == key } } }
    /// The source the "current source" scope offers: the one being explored, when it is searchable.
    var currentSearchSource: NovelSource? {
        currentExplore.flatMap { explore in searchable.first { $0.key == explore.key } }
    }
    /// The source whose explore page the section shows.
    var exploreSource: String? {
        didSet { UserDefaults.standard.set(exploreSource, forKey: "novel.exploreSource"); recomputeExplore() }
    }
    var exploreRevisions: [String: Int] = [:]

    // Reader settings.
    var fontSize: Double { didSet { UserDefaults.standard.set(fontSize, forKey: "novel.fontSize") } }
    /// Line pitch as a multiple of the font size.
    var lineHeight: Double { didSet { UserDefaults.standard.set(lineHeight, forKey: "novel.lineHeight") } }
    var autoAdvancePagesPerMinute: Double { didSet { UserDefaults.standard.set(autoAdvancePagesPerMinute, forKey: "novel.autoAdvancePagesPerMinute") } }
    /// Space at the sides of the page, in points.
    var margin: Double { didSet { UserDefaults.standard.set(margin, forKey: "novel.margin") } }
    var font: NovelFontChoice { didSet { UserDefaults.standard.set(font.rawValue, forKey: "novel.font") } }
    var theme: NovelTheme { didSet { UserDefaults.standard.set(theme.rawValue, forKey: "novel.theme") } }
    var alwaysShowStatusBar: Bool { didSet { UserDefaults.standard.set(alwaysShowStatusBar, forKey: "novel.alwaysShowStatusBar") } }
    /// Shows the current time (and battery on iPhone/iPad) on the page (#7956, #8153, #11779).
    var showTimeAndBattery: Bool { didSet { UserDefaults.standard.set(showTimeAndBattery, forKey: "novel.showTimeAndBattery") } }
    var chromeFontSize: Double { didSet { UserDefaults.standard.set(chromeFontSize, forKey: "novel.chromeFontSize") } }
    var chromeColor: NovelTextColor { didSet { UserDefaults.standard.set(chromeColor.rawValue, forKey: "novel.chromeColor") } }
    var chromeMargin: Double? {
        didSet {
            if let chromeMargin { UserDefaults.standard.set(chromeMargin, forKey: "novel.chromeMargin") }
            else { UserDefaults.standard.removeObject(forKey: "novel.chromeMargin") }
        }
    }
    /// The theme to follow when Automatic turns to dark (#3230); nil keeps `theme` for both halves of the day.
    var darkTheme: NovelTheme? {
        didSet {
            if let darkTheme { UserDefaults.standard.set(darkTheme.rawValue, forKey: "novel.darkTheme") }
            else { UserDefaults.standard.removeObject(forKey: "novel.darkTheme") }
        }
    }
    var appearance: NovelAppearance { didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "novel.appearance") } }
    var pageTurn: NovelPageTurn { didSet { UserDefaults.standard.set(pageTurn.rawValue, forKey: "novel.pageTurn") } }
    /// Space after each paragraph as a multiple of the font size (#1430).
    var paragraphSpacing: Double { didSet { UserDefaults.standard.set(paragraphSpacing, forKey: "novel.paragraphSpacing") } }
    /// Space above and below the text, in points, on top of the bands for the title and the page count (#1430).
    var verticalMargin: Double { didSet { UserDefaults.standard.set(verticalMargin, forKey: "novel.verticalMargin") } }
    /// How a page turns: slide, curl, cover, ripple or ink. Saved as `novel.turnStyle`; an older `novel.curl`
    /// is read once when the new key is unset, so a reader that curled keeps curling.
    var turnStyle: NovelTurnStyle { didSet { UserDefaults.standard.set(turnStyle.rawValue, forKey: "novel.turnStyle") } }
    /// The old curl switch, kept as an alias for code and backups that still read it.
    var curl: Bool {
        get { turnStyle == .curl }
        set { turnStyle = newValue ? .curl : .slide }
    }
    /// A tap in the outer zones turns a page (#3175): in scroll mode the top and bottom 30%, in
    /// pages mode the configured left/right direction mapping. Off, a tap only shows or hides the chrome, so a tap near
    /// the top or bottom never jumps a page by mistake.
    var tapToTurn: Bool { didSet { UserDefaults.standard.set(tapToTurn, forKey: "novel.tapToTurn") } }
    /// The left/right direction mapping for taps in paged layout.
    var tapTurnMode: NovelTapTurnMode { didSet { UserDefaults.standard.set(tapTurnMode.rawValue, forKey: "novel.tapTurnMode") } }
    /// The script chapters are shown in (#1007).
    var script: NovelScript { didSet { UserDefaults.standard.set(script.rawValue, forKey: "novel.script") } }
    /// How strongly the background picture shows through the page colour (#1265).
    var backgroundOpacity: Double { didSet { UserDefaults.standard.set(backgroundOpacity, forKey: "novel.backgroundOpacity") } }
    /// The text colour set apart from the theme (#3204); `.theme` follows the theme.
    var textColor: NovelTextColor { didSet { UserDefaults.standard.set(textColor.rawValue, forKey: "novel.textColor") } }
    /// The page colour set apart from the theme (#3231); `.theme` follows the theme.
    var pageColor: NovelPageColor { didSet { UserDefaults.standard.set(pageColor.rawValue, forKey: "novel.pageColor") } }
    /// The text colour when Automatic turns to dark (#5110); `.theme` follows the dark theme.
    var darkTextColor: NovelTextColor { didSet { UserDefaults.standard.set(darkTextColor.rawValue, forKey: "novel.darkTextColor") } }
    /// The page colour when Automatic turns to dark (#5110); `.theme` follows the dark theme.
    var darkPageColor: NovelPageColor { didSet { UserDefaults.standard.set(darkPageColor.rawValue, forKey: "novel.darkPageColor") } }
    /// Reading-page back gestures. The side edges return by default, as an edge swipe does elsewhere in the
    /// app (#9093); the bottom edge stays opt-in, next to the Home gesture. A drag that starts inside an edge
    /// returns; one that starts in the content still turns the page or scrolls. Edge width, travel and axis
    /// ratio are shared by both so two gestures cannot claim one drag.
    var swipeBack: Bool { didSet { UserDefaults.standard.set(swipeBack, forKey: "novel.swipeBack") } }
    var swipeUpBack: Bool { didSet { UserDefaults.standard.set(swipeUpBack, forKey: "novel.swipeUpBack") } }
    /// Pressing and holding a sentence starts Read Aloud there. On by default, as before; a reader who keeps
    /// setting it off by accident while reading can turn just this trigger off (#7426) — the Listen panel and
    /// (on Mac) the context menu still start it.
    var longPressReadAloud: Bool { didSet { UserDefaults.standard.set(longPressReadAloud, forKey: "novel.longPressReadAloud") } }
    /// Text removed from every chapter as it is shown (#3221, #8868): a site's ad lines and
    /// footers. Literal text, kept across books, since the wrapping is the site's, not the book's.
    var purifyRules: [String] { didSet { UserDefaults.standard.set(purifyRules, forKey: "novel.purifyRules") } }
    /// The running head (the chapter's title over the page) and the foot (pages left and the page
    /// count), each the reader's to hide for a bare page (#9002). Both show until turned off.
    var showsChapterTitle: Bool { didSet { UserDefaults.standard.set(showsChapterTitle, forKey: "novel.showsChapterTitle") } }
    var showsPageCount: Bool { didSet { UserDefaults.standard.set(showsPageCount, forKey: "novel.showsPageCount") } }
    /// The book's name in the running head, before the chapter's (#10341), and how far through the book the
    /// reader is in the foot. Both off until chosen, so the page reads as it always has.
    var showsBookTitle: Bool { didSet { UserDefaults.standard.set(showsBookTitle, forKey: "novel.showsBookTitle") } }
    var showsReadingProgress: Bool { didSet { UserDefaults.standard.set(showsReadingProgress, forKey: "novel.showsReadingProgress") } }
    /// What pressing and holding a sentence does (#7562): read aloud from there, as it always
    /// has, or look the word up. `longPressReadAloud` off turns the press off entirely (`longPress`).
    var longPressAction: NovelLongPressAction { didSet { UserDefaults.standard.set(longPressAction.rawValue, forKey: "novel.longPressAction") } }
    /// The two as one choice, for the picker: nil is Off.
    var longPress: NovelLongPressAction? {
        get { longPressReadAloud ? longPressAction : nil }
        set { longPressReadAloud = newValue != nil; if let newValue { longPressAction = newValue } }
    }
    /// The Read Aloud panel's switch (#8915): on only while the press actually reads aloud, so a press set to
    /// look a word up or remove text shows off here rather than claiming to read. Turning it on chooses Read
    /// Aloud; turning it off turns the press off and keeps the action for the Text panel's picker.
    var longPressReadsAloud: Bool {
        get { longPress == .readAloud }
        set { longPress = newValue ? .readAloud : nil }
    }
    /// The picture behind the page, decoded off the main thread when the reader first opens; nil when none is set.
    private(set) var backgroundImage: CGImage?
    @ObservationIgnored private var backgroundLoaded = false

    static let lineHeightRange: ClosedRange<Double> = 1.3...2.4
    static let autoAdvanceRange: ClosedRange<Double> = 2...20
    static let paragraphSpacingRange: ClosedRange<Double> = 0...1.6
    static let backgroundOpacityRange: ClosedRange<Double> = 0.1...1
    #if os(tvOS)
    static let fontRange: ClosedRange<Double> = 26...56
    fileprivate static let defaultFont = 36.0
    static let marginRange: ClosedRange<Double> = 60...260
    fileprivate static let defaultMargin = 140.0
    static let verticalMarginRange: ClosedRange<Double> = 0...200
    #elseif os(macOS)
    static let fontRange: ClosedRange<Double> = 13...36
    fileprivate static let defaultFont = 19.0
    static let marginRange: ClosedRange<Double> = 24...140
    fileprivate static let defaultMargin = 64.0
    static let verticalMarginRange: ClosedRange<Double> = 0...160
    #else
    static let fontRange: ClosedRange<Double> = 13...34
    fileprivate static let defaultFont = 19.0
    static let marginRange: ClosedRange<Double> = 10...56
    fileprivate static let defaultMargin = 26.0
    static let verticalMarginRange: ClosedRange<Double> = 0...80
    #endif
    #if os(tvOS)
    static let chromeFontSizeRange: ClosedRange<Double> = 16...36
    fileprivate static let defaultChromeFontSize = 24.0
    #else
    static let chromeFontSizeRange: ClosedRange<Double> = 8...20
    fileprivate static let defaultChromeFontSize = 12.0
    #endif

    /// Reads the saved background picture once, off the main thread.
    func loadBackground() async {
        guard !backgroundLoaded else { return }
        backgroundLoaded = true
        backgroundImage = await Task.detached(priority: .userInitiated) { NovelBackgroundImage.load() }.value
    }

    /// Keeps a downscaled copy of a picked picture and shows it; false when the data isn't an image.
    func setBackground(_ data: Data) async -> Bool {
        let image: CGImage? = await Task.detached(priority: .userInitiated) {
            guard let jpeg = NovelBackgroundImage.prepare(data), (try? NovelBackgroundImage.save(jpeg)) != nil else { return nil }
            return NovelBackgroundImage.decode(jpeg)
        }.value
        guard let image else { return false }
        backgroundLoaded = true
        backgroundImage = image
        return true
    }

    func removeBackground() {
        NovelBackgroundImage.remove()
        backgroundLoaded = true
        backgroundImage = nil
    }

    /// Puts the reader's settings back to their defaults without opening a book (#7901). The reader is where
    /// these settings are normally changed, so a saved value that stops books from opening also removes the
    /// way back. Assigning each one writes its default through `didSet`, which clears a bad value such as
    /// `novel.turnStyle` and keeps the views in step. Books, sources and the bookshelf are left alone.
    func resetReaderSettings() {
        let defaults = UserDefaults.standard
        NovelReaderSettings.keys.forEach(defaults.removeObject(forKey:))
        // Read back as at launch, so the defaults are the reader's own and can't drift from a copied list.
        let reader = NovelReaderSettings(defaults)
        fontSize = reader.fontSize
        lineHeight = reader.lineHeight
        autoAdvancePagesPerMinute = reader.autoAdvancePagesPerMinute
        margin = reader.margin
        font = reader.font
        theme = reader.theme
        alwaysShowStatusBar = reader.alwaysShowStatusBar
        showTimeAndBattery = reader.showTimeAndBattery
        chromeFontSize = reader.chromeFontSize
        chromeColor = reader.chromeColor
        chromeMargin = reader.chromeMargin
        darkTheme = reader.darkTheme
        appearance = reader.appearance
        pageTurn = reader.pageTurn
        paragraphSpacing = reader.paragraphSpacing
        verticalMargin = reader.verticalMargin
        turnStyle = reader.turnStyle
        tapToTurn = reader.tapToTurn
        tapTurnMode = reader.tapTurnMode
        script = reader.script
        backgroundOpacity = reader.backgroundOpacity
        textColor = reader.textColor
        pageColor = reader.pageColor
        darkTextColor = reader.darkTextColor
        darkPageColor = reader.darkPageColor
        swipeBack = reader.swipeBack
        swipeUpBack = reader.swipeUpBack
        longPressReadAloud = reader.longPressReadAloud
        longPressAction = reader.longPressAction
        showsChapterTitle = reader.showsChapterTitle
        showsPageCount = reader.showsPageCount
        showsBookTitle = reader.showsBookTitle
        showsReadingProgress = reader.showsReadingProgress
        removeBackground()
    }

    private init() {
        let defaults = UserDefaults.standard
        exploreSource = defaults.string(forKey: "novel.exploreSource")
        searchGroup = defaults.string(forKey: "novel.searchGroup")
        searchSourceKey = defaults.string(forKey: "novel.searchSourceKey")
        let reader = NovelReaderSettings(defaults)
        fontSize = reader.fontSize
        lineHeight = reader.lineHeight
        autoAdvancePagesPerMinute = reader.autoAdvancePagesPerMinute
        self.margin = reader.margin
        font = reader.font
        theme = reader.theme
        alwaysShowStatusBar = reader.alwaysShowStatusBar
        showTimeAndBattery = reader.showTimeAndBattery
        chromeFontSize = reader.chromeFontSize
        chromeColor = reader.chromeColor
        chromeMargin = reader.chromeMargin
        darkTheme = reader.darkTheme
        appearance = reader.appearance
        pageTurn = reader.pageTurn
        paragraphSpacing = reader.paragraphSpacing
        verticalMargin = reader.verticalMargin
        turnStyle = reader.turnStyle
        tapToTurn = reader.tapToTurn
        tapTurnMode = reader.tapTurnMode
        script = reader.script
        backgroundOpacity = reader.backgroundOpacity
        textColor = reader.textColor
        pageColor = reader.pageColor
        darkTextColor = reader.darkTextColor
        darkPageColor = reader.darkPageColor
        swipeBack = reader.swipeBack
        swipeUpBack = reader.swipeUpBack
        longPressReadAloud = reader.longPressReadAloud
        purifyRules = defaults.stringArray(forKey: "novel.purifyRules") ?? []
        showsChapterTitle = reader.showsChapterTitle
        showsPageCount = reader.showsPageCount
        showsBookTitle = reader.showsBookTitle
        showsReadingProgress = reader.showsReadingProgress
        longPressAction = reader.longPressAction
        recompute()
        NotificationCenter.default.addObserver(forName: NovelSources.changedNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NovelStore.shared.reloadSources() }
        }
        // Lists that didn't download the last time the app ran.
        Task.detached(priority: .utility) { await NovelSources.shared.downloadMissing() }
    }

    func reloadSources() {
        lists = NovelSources.shared.lists
        offers = NovelSources.shared.offers
        sources = NovelSources.shared.all
        enabledKeys = Set(NovelSources.shared.enabled.map(\.key))
        recompute()
        if let key = exploreSource, !explorable.contains(where: { $0.key == key }) { exploreSource = nil }
        if let group = searchGroup, !searchGroups.contains(where: { $0.name == group }) { searchGroup = nil }
        if let key = searchSourceKey, !searchable.contains(where: { $0.key == key }) { searchSourceKey = nil }
    }

    /// Lists hold thousands of sources, and views read these while scrolling, so they are worked out once per change
    /// instead of on every read.
    private func recompute() {
        enabledSources = sources.filter { enabledKeys.contains($0.key) }
        searchable = enabledSources.filter(\.searchable)
        #if os(tvOS)
        // Apple TV's Novels browses books only: audiobook sources (听书) filled its source list and their recordings
        // didn't belong there (owner, 12-22). Search still finds their titles.
        explorable = enabledSources.filter { $0.explorable && !$0.isAudio }
        #else
        explorable = enabledSources.filter(\.explorable)
        #endif
        // From every enabled source, not `explorable`: on Apple TV that list leaves audiobook sources
        // out for Novels, which emptied this one and the Audiobooks page's source row with it (#10045).
        audioExplorable = NovelSource.audioExplorable(enabledSources)
        audioSearchable = NovelSource.audioSearchable(searchable)
        var counts: [String: Int] = [:]
        for source in searchable { for group in source.groups { counts[group, default: 0] += 1 } }
        searchGroups = counts.map { (name: $0.key, count: $0.value) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
        names = Dictionary(sources.map { ($0.key, $0.name) }, uniquingKeysWith: { first, _ in first })
        recomputeScope()
        recomputeExplore()
    }
    private func recomputeScope() {
        if let source = searchSource {
            searchScope = [source]
        } else {
            searchScope = searchGroup.map { group in searchable.filter { $0.groups.contains(group) } } ?? searchable
        }
    }
    private func recomputeExplore() {
        currentExplore = explorable.first { $0.key == exploreSource } ?? explorable.first
    }

    private(set) var enabledSources: [NovelSource] = []
    private(set) var searchable: [NovelSource] = []
    private(set) var explorable: [NovelSource] = []
    /// The audiobook sources among them, which the Audiobooks page lists (#10045).
    private(set) var audioExplorable: [NovelSource] = []
    /// The searchable audiobook sources, which the Audiobooks page's own search asks (#11219).
    private(set) var audioSearchable: [NovelSource] = []
    /// The sources a search asks: the switched-on ones, in the chosen group.
    private(set) var searchScope: [NovelSource] = []
    /// The groups of the searchable sources, biggest first.
    private(set) var searchGroups: [(name: String, count: Int)] = []
    private(set) var currentExplore: NovelSource?
    @ObservationIgnored private var names: [String: String] = [:]
    func name(of key: String) -> String {
        if key == NovelLibrary.localSourceKey { return L10n.text("Local Files") }
        return names[key] ?? URL(string: key)?.host() ?? key
    }

    // MARK: Lists and sources

    func addList(_ url: URL, data: Data, name: String? = nil) throws {
        try NovelSources.shared.add(url, data: data, name: name)
        reloadSources()
    }
    func removeList(_ url: URL) { NovelSources.shared.remove(url); reloadSources() }
    /// A list's name in rows and titles: the viewer's own (#1099), else what its address gives.
    func title(of url: URL) -> String { lists.first { $0.address == url }.map(NovelSources.title(of:)) ?? NovelSources.title(of: url) }
    func renameList(_ url: URL, to name: String) {
        NovelSources.shared.rename(url, to: name)
        lists = NovelSources.shared.lists
    }
    func offer(_ offers: [NovelSourceOffer]) { NovelSources.shared.offer(offers); reloadSources() }
    /// Downloads an offered list and adds it.
    func add(_ offer: NovelSourceOffer) async throws {
        // The page's label for it, unless it only repeats the address's.
        try await NovelSources.shared.refresh(offer.address, name: offer.name == NovelSources.title(of: offer.address) ? nil : offer.name)
        reloadSources()
    }
    /// Downloads every list again; one that fails keeps its last copy.
    func refreshLists() async -> [SourceRefresh.Failure] {
        let failures = await NovelSources.shared.refreshAll()
        reloadSources()
        return failures
    }
    func refresh(_ url: URL) async throws {
        try await NovelSources.shared.refresh(url)
        reloadSources()
    }
    func setEnabled(_ enabled: Bool, _ keys: [String]) {
        NovelSources.shared.setEnabled(enabled, for: keys)
        reloadSources()
    }

    // MARK: Local import

    /// One file's outcome, so the sheet can name the ones that failed and why.
    struct LocalImportResult: Sendable {
        var fileName: String
        var book: NovelBook?
        var error: String?
    }

    /// Imports local book files one by one: a bad file never stops the rest. Already-imported files refresh their
    /// copy on the shelf instead of piling up a duplicate.
    func importLocalBooks(urls: [URL]) async -> [LocalImportResult] {
        var results: [LocalImportResult] = []
        let asked = storage
        for url in urls {
            let name = url.lastPathComponent
            do {
                // Off the main thread, and mapped rather than read: a large PDF or EPUB is parsed from the file's
                // pages, not from a copy of the whole file in memory. Only the extracted text is kept, in the app's
                // own folder; the picked file itself is never copied or moved.
                let parsed = try await Task.detached(priority: .userInitiated) {
                    let reached = url.startAccessingSecurityScopedResource()
                    defer { if reached { url.stopAccessingSecurityScopedResource() } }
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    return try NovelLocalBook.parse(name: name, data: data)
                }.value
                let book = try await NovelBooks.shared.importLocal(parsed, sourceFile: name)
                if asked != storage {
                    // Another profile opened meanwhile: the book joins the shelf it was imported for.
                    var theirs = Self.shelfWriter.sync { asked.shelf() }
                    if let index = theirs.firstIndex(where: { $0.id == book.match }) ?? NovelLibrary.looseIndex(theirs, for: book) {
                        theirs[index].book = book; theirs[index].chapterCount = parsed.chapters.count
                    } else {
                        theirs.insert(NovelLibrary.ShelfBook(book: book), at: 0)
                    }
                    let snapshot = theirs
                    Self.shelfWriter.sync { asked.save(shelf: snapshot) }
                }
                else if shelfBook(book) == nil { shelf.insert(NovelLibrary.ShelfBook(book: book), at: 0) }
                else if let index = shelfIndex(book) { shelf[index].book = book; shelf[index].chapterCount = parsed.chapters.count }
                // Saved at once, in case another profile opens before the next file is read.
                if asked == storage { writeShelf() }
                results.append(LocalImportResult(fileName: name, book: book, error: nil))
            } catch let failure as NovelLocalBook.Failure {
                results.append(LocalImportResult(fileName: name, book: nil, error: failure.errorDescription))
            } catch {
                results.append(LocalImportResult(fileName: name, book: nil, error: ErrorPresentation.reason(for: error)))
            }
        }
        if asked == storage, results.contains(where: { $0.book != nil }) { saveShelf() }
        return results
    }

    // MARK: Caching whole books

    /// A whole-book cache under way, by shelf entry: kept here, so it goes on and shows on the book after the card
    /// scrolled away or the shelf closed.
    struct Caching: Equatable {
        var done = 0, total = 0
        /// Set when it is over and chapters are missing; the card says so for a moment.
        var failed = 0
        /// The book, for the system's continued-processing progress while the app is off screen.
        var name = ""
        var text: String { total == 0 ? L10n.text("Downloading…") : L10n.text("Downloading… %@ of %@", "\(done)", "\(total)") }
        var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }
    }
    private(set) var caching: [String: Caching] = [:]
    @ObservationIgnored private var cachingTasks: [String: (run: UUID, task: Task<Void, Never>)] = [:]
    /// Chapter downloads started from the reader (the download sheet, the contents' next fifty), kept here
    /// for the same reason: leaving the reader neither loses them nor starts them twice, and the app
    /// leaving the screen keeps them going with the whole-book caches.
    private(set) var looseDownloads: [UUID: Caching] = [:]
    @ObservationIgnored private var looseTasks: [UUID: Task<Void, Never>] = [:]

    /// Every novel download under way, whole-book and reader-started, for the downloads lifecycle:
    /// a stable id and its progress, so the system progress can follow it off screen. One that is over and only says
    /// what is missing is no longer work.
    var cachingWork: [(id: String, work: Caching)] {
        var work: [(id: String, work: Caching)] = []
        for (id, entry) in caching where entry.failed == 0 { work.append((id: "n" + id, work: entry)) }
        for (id, entry) in looseDownloads { work.append((id: "l" + id.uuidString, work: entry)) }
        return work
    }

    /// Runs a reader-started chapter download under the store's keeping: `work` reports settled/total
    /// through the closure it is handed, as it already reports to its own view.
    func trackDownload(name: String, _ work: @escaping @MainActor (@escaping @MainActor @Sendable (Int, Int) -> Void) async -> Void) async {
        let id = UUID()
        looseDownloads[id] = Caching(name: name)
        #if !os(macOS)
        DownloadsLifecycle.started()
        #endif
        let task = Task { @MainActor in
            await work { [weak self] done, total in
                self?.looseDownloads[id]?.done = done
                self?.looseDownloads[id]?.total = total
            }
        }
        looseTasks[id] = task
        await task.value
        looseTasks[id] = nil
        looseDownloads[id] = nil
    }

    /// Caches every chapter not already on disk, without opening the reader first. The freshest table of contents it
    /// can get is the one cached from, so chapters added since come too; offline, the saved contents are used.
    func cacheWholeBook(_ entry: NovelLibrary.ShelfBook) {
        let id = entry.id, book = entry.book, run = UUID()
        cancelCaching(entry)
        caching[id] = Caching(name: entry.book.name)
        #if !os(macOS)
        DownloadsLifecycle.started()
        #endif
        let task = Task {
            var chapters = (try? await NovelBooks.shared.chapters(book, refresh: true)) ?? []
            if chapters.isEmpty { chapters = (try? await NovelBooks.shared.chapters(book)) ?? [] }
            guard cachingTasks[id]?.run == run else { return }
            syncChapters(chapters, for: book)
            let result = await NovelBooks.shared.downloadChapters(book, chapters: chapters, Array(chapters.indices)) { [weak self] done, total in
                guard let self, self.cachingTasks[id]?.run == run else { return }
                self.caching[id]?.done = done
                self.caching[id]?.total = total
            }
            guard cachingTasks[id]?.run == run else { return }
            let missing = result.stopped ? (caching[id]?.total ?? 0) - result.saved : result.failed
            if missing > 0 {
                caching[id]?.failed = missing
                try? await Task.sleep(for: .seconds(8))
                guard cachingTasks[id]?.run == run else { return }
            }
            cachingTasks[id] = nil
            caching[id] = nil
        }
        cachingTasks[id] = (run, task)
    }

    /// Stops after the chapters under way; the ones already cached stay.
    func cancelCaching(_ entry: NovelLibrary.ShelfBook) {
        cachingTasks.removeValue(forKey: entry.id)?.task.cancel()
        caching[entry.id] = nil
    }

    /// The person stopped the system's continued-processing progress: stop every novel download with
    /// the video, music and comic ones, so coming back to the app does not start them again.
    func cancelAllCaching() {
        for entry in cachingTasks.values { entry.task.cancel() }
        cachingTasks = [:]
        caching = [:]
        for task in looseTasks.values { task.cancel() }
    }

    // MARK: Shelf

    /// The shelf's entry for a book, by its exact identity, else by title when the sources disagree on the author
    /// or one leaves it out (#2308, #2315): the same book opened from another source finds its place instead of
    /// starting over at chapter 1.
    private func shelfIndex(_ book: NovelBook) -> Int? {
        shelf.firstIndex { $0.id == book.match } ?? NovelLibrary.looseIndex(shelf, for: book)
    }
    func shelfBook(_ book: NovelBook) -> NovelLibrary.ShelfBook? { shelfIndex(book).map { shelf[$0] } }
    /// Keeps a cover picked from another source's copy (#2046); nil goes back to the source's own.
    /// A book not on the shelf yet is put there, as reading it would.
    func setCoverOverride(_ cover: String?, for book: NovelBook) {
        if let index = shelfIndex(book) {
            shelf[index].chooseCover(cover)
        } else {
            var entry = NovelLibrary.ShelfBook(book: book)
            entry.chooseCover(cover)
            shelf.insert(entry, at: 0)
        }
        saveShelf()
    }
    func isOnShelf(_ book: NovelBook) -> Bool { shelfBook(book) != nil }
    /// Books the details page's shelf button took off in this session, by id: adding one back restores its place and
    /// bookmarks. One Select on On Bookshelf took a started book off, and the next put it back as unread (QA, 12-22).
    @ObservationIgnored private var takenOff: [String: NovelLibrary.ShelfBook] = [:]
    func toggleShelf(_ book: NovelBook, count: Int = 0, chapters: [NovelChapter] = []) {
        if let entry = shelfBook(book) {
            shelf.removeAll { $0.id == entry.id }
            takenOff[entry.id] = entry
        } else if let entry = takenOff.removeValue(forKey: book.match) {
            shelf.insert(entry, at: 0)
        } else {
            var entry = NovelLibrary.ShelfBook(book: book, chapterCount: count)
            entry.found(chapters: chapters)
            shelf.insert(entry, at: 0)
        }
        saveShelf()
    }
    /// Adds a book by its page or table-of-contents address (#7640), for a book search can't find:
    /// the switched-on source for that site reads it the way a search result is read, and only a
    /// book with a title and chapters joins the shelf. A book already there stays there.
    func addToShelf(urlText: String) async throws -> NovelBook {
        let address = try NovelURLImport.sanitized(urlText)
        let asked = shelfGeneration
        // A few same-site sources at most: each try is a page and a contents read on that site.
        let candidates = Array(NovelURLImport.sources(for: address, in: enabledSources).prefix(5))
        guard !candidates.isEmpty else {
            let host = URLComponents(string: address)?.host ?? address
            throw TVError.unsupported(L10n.text("No switched-on book source matches %@. Turn on a source for that site under Book Sources first.", host))
        }
        var failure: Error?
        for source in candidates {
            do { return try await addToShelf(address: address, source: source, asked: asked) }
            catch { failure = error }
        }
        throw failure ?? TVError.unsupported(L10n.text("The source listed no chapters for this book."))
    }

    private func addToShelf(address: String, source: NovelSource, asked: Int) async throws -> NovelBook {
        let seed = NovelBook(sourceKey: source.key, url: address, name: "", isAudio: source.isAudio)
        var book = seed
        var detailFailure: Error?
        do { book = try await NovelBooks.shared.details(seed) }
        catch { detailFailure = error }
        book.name = book.name.trimmingCharacters(in: .whitespacesAndNewlines)
        // What the shelf keeps is a plain address, the pasted one included: a source answering with
        // a signed or credentialed address doesn't get it stored.
        book.url = (try? NovelURLImport.sanitized(book.url)) ?? address
        if !book.tocURL.isEmpty { book.tocURL = (try? NovelURLImport.sanitized(book.tocURL)) ?? "" }
        var chapters: [NovelChapter] = []
        var chapterFailure: Error?
        do { chapters = try await NovelBooks.shared.chapters(book) }
        catch {
            chapterFailure = error
            // The pasted address may be the contents page itself, which the details rules read
            // nothing from: ask for the chapters at the address as pasted before giving up.
            if book.url != address || !book.tocURL.isEmpty {
                var contents = seed
                contents.tocURL = address
                chapters = (try? await NovelBooks.shared.chapters(contents)) ?? []
            }
        }
        guard !book.name.isEmpty else {
            throw TVError.unsupported(L10n.text("That page gave no book title, so nothing was added to the Bookshelf. Check the address, or try the book's contents page."))
        }
        guard !chapters.isEmpty else { throw chapterFailure ?? detailFailure ?? TVError.unsupported(L10n.text("The source listed no chapters for this book.")) }
        guard asked == shelfGeneration else { throw CancellationError() }
        if !isOnShelf(book) { toggleShelf(book, chapters: chapters) }
        return book
    }

    func remove(_ entry: NovelLibrary.ShelfBook) {
        cancelCaching(entry)
        shelf.removeAll { $0.id == entry.id }
        saveShelf()
        clearText([entry])
    }
    /// Takes several books off at once, the way the single removal does (#1845).
    func removeAll(_ entries: [NovelLibrary.ShelfBook]) {
        guard !entries.isEmpty else { return }
        let ids = Set(entries.map(\.id))
        entries.forEach(cancelCaching)
        shelf.removeAll { ids.contains($0.id) }
        saveShelf()
        clearText(entries)
    }

    /// Where reading stopped. Reading a book puts it on the shelf, most recent first.
    func record(_ book: NovelBook, chapter: NovelChapter, count: Int, position: Double, seconds: Double? = nil, chapters: [NovelChapter]? = nil,
                deferDiskWrite: Bool = false) {
        // Incognito (#3021): the place isn't kept and the book doesn't join the shelf; an audiobook's neither.
        guard Incognito.remembers(.novels) else { return }
        var entry = shelfBook(book) ?? NovelLibrary.ShelfBook(book: book)
        // The entry's identity can change with its source's author spelling: drop it under the old one, and under
        // the new one, so a book read from two sources never sits on the shelf twice.
        let oldID = entry.id
        // Saving the same place again (opening, leaving or backgrounding the reader) keeps `updated` (#8254).
        entry.record(chapter, of: book, count: count, position: position, seconds: seconds, chapters: chapters)
        shelf.removeAll { $0.id == oldID || $0.id == entry.id }
        shelf.insert(entry, at: 0)
        saveShelf(deferDiskWrite: deferDiskWrite)
        ReadingReporter.shared.read(.init(book), part: String(chapter.index), chapter: chapter.index, of: count)
        BangumiSync.shared.read(.init(book), part: String(chapter.index), finished: position >= 0.9) { .init(chapter, in: chapters, finished: position >= 0.9) }
    }

    // The check belongs to the shelf, so opening the full grid does not cancel the remaining books.
    @ObservationIgnored private lazy var checks = NovelShelfChecks { [weak self] book, chapters in
        guard let self, self.shelfGeneration == 0 else { return }
        self.syncChapters(chapters, for: book)
    }

    func checkShelf() { checks.start(NovelLibrary.shown(shelf)) }

    /// Pulling the bookshelf down (#10561, #10562): checks the shelf again and waits until every book has answered.
    func refreshShelf() async {
        await checks.restart(NovelLibrary.shown(shelf))
    }

    func chaptersForReading(_ entry: NovelLibrary.ShelfBook) async -> [NovelChapter] {
        let book = entry.book
        // A saved table of contents with more to read after the saved place opens at once, even when the shelf counted
        // more chapters since: a slow source need not delay it. The check runs behind it and `syncChapters` brings the
        // count up to date. At the old end wait for this book's check, so the first addition can open instead.
        if let saved = await NovelBooks.shared.savedChapters(book), !saved.isEmpty,
           !entry.started || saved.dropFirst(entry.chapterIndex + 1).contains(where: { !$0.isVolume }) {
            checks.start(book)
            return saved
        }
        if let fresh = await checks.result(for: book) { return fresh }
        return (try? await NovelBooks.shared.chapters(book)) ?? []
    }

    /// Apply the result to the current place, never to a removed book or another source's copy.
    /// The entry when it now has more new chapters than before, for `ShelfNotifications` (#8139).
    @discardableResult
    func syncChapters(_ chapters: [NovelChapter], for book: NovelBook) -> NovelLibrary.ShelfBook? {
        guard !chapters.isEmpty, let index = shelf.firstIndex(where: { $0.book.id == book.id }) else { return nil }
        let before = shelf[index]
        var entry = before
        entry.found(chapters: chapters)
        guard entry.chapterCount != before.chapterCount || entry.book.lastChapter != before.book.lastChapter else { return nil }
        shelf[index] = entry
        saveShelf(deferDiskWrite: true)
        return entry.newChapters > before.newChapters ? entry : nil
    }

    /// Reads the shelf's book from another source from now on, keeping the place and the bookmarks by chapter title.
    func switchSource(of old: NovelBook, to book: NovelBook, chapters: [NovelChapter]) {
        if NovelLibrary.switchSource(&shelf, from: old, to: book, chapters: chapters) { saveShelf() }
    }

    // MARK: Bookmarks (#1452)

    func bookmarks(_ book: NovelBook, in chapters: [NovelChapter]) -> [NovelBookmark] {
        shelfBook(book)?.matchedBookmarks(in: chapters) ?? []
    }
    /// Marks a place. Reading has already put the book on the shelf.
    func addBookmark(_ bookmark: NovelBookmark, to book: NovelBook) {
        guard let index = shelfIndex(book) else { return }
        shelf[index].mark(bookmark)
        saveShelf()
    }
    func removeBookmark(_ id: NovelBookmark.ID, from book: NovelBook) {
        guard let index = shelfIndex(book) else { return }
        shelf[index].bookmarks.removeAll { $0.id == id }
        saveShelf()
    }
    /// The reader's own words on a bookmark (#7935); an empty note clears it.
    func setBookmarkNote(_ note: String, on id: NovelBookmark.ID, in book: NovelBook) {
        guard let index = shelfIndex(book), let mark = shelf[index].bookmarks.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        shelf[index].bookmarks[mark].note = trimmed.isEmpty ? nil : trimmed
        saveShelf()
    }

    private func saveShelf(deferDiskWrite: Bool = false) {
        writeShelf(deferred: deferDiskWrite)
        NotificationCenter.default.post(name: Self.shelfChanged, object: nil)
    }

    private static let shelfWriter = DispatchQueue(label: "novel.shelf", qos: .utility)

    /// The search's other copies of `book` start its Change Source list, unless that list already has its own.
    func keepAlternatives(_ books: [NovelBook], for book: NovelBook) {
        guard books.count > 1, sourceAlternatives[book.match] == nil else { return }
        sourceAlternatives[book.match] = books
    }

    /// Only the shelf's books, at most 60 sources each and without their intros (a source's page fills it again), so
    /// the file stays small.
    private func saveAlternatives() {
        // Keyed by the book's match (title + author, audio apart), not the title alone: two books that
        // share a title used to share one Change Source list, and picking from it moved the shelf entry
        // to the other book's copy.
        let matches = Set(shelf.map(\.book.match))
        let kept = sourceAlternatives.filter { matches.contains($0.key) }
            .mapValues { books in books.prefix(60).map { book in var book = book; book.intro = ""; return book } }
        let storage = storage
        Self.shelfWriter.async { storage.save(kept, as: "found-sources.json") }
    }

    /// Saves the viewer's pinned sources for each book (#4600) on the same serial writer as the shelf.
    private func savePins() {
        let snapshot = sourcePins
        let storage = storage
        Self.shelfWriter.async { storage.save(snapshot, as: "pinned-sources.json") }
    }

    /// The shelf snapshot is encoded and written on `shelfWriter`, never waited for here: the
    /// non-deferred path used to `sync` on it, so every bookmark, removal and reading place held the
    /// main actor for a whole-shelf encode and write. Order is the queue's: a profile opened after
    /// this reads its shelf on the same queue (`open`), behind this write. `deferred` no longer
    /// changes anything and stays only so callers say which saves may lag; `flushShelf` is the wait.
    private func writeShelf(deferred: Bool = false) {
        let snapshot = shelf, storage = storage
        Self.shelfWriter.async { storage.save(shelf: snapshot) }
    }

    /// For leaving the app: everything queued on `shelfWriter` — the shelf, the found and pinned
    /// sources — is on disk when this returns.
    func flushShelf() {
        Self.shelfWriter.sync {}
    }

    // MARK: Profiles (#7599)

    /// Shows another profile's shelf from now on. What the last one read stays in its folder.
    func open(_ other: NovelProfileStorage) {
        guard other != storage else { return }
        shelfGeneration += 1
        storage = other
        takenOff = [:]
        lastSearch = ("", [])
        let opened = shelfGeneration
        checks = NovelShelfChecks { [weak self] book, chapters in
            guard let self, self.shelfGeneration == opened else { return }
            self.syncChapters(chapters, for: book)
        }
        // On the writer, after any deferred write to this shelf.
        shelf = Self.shelfWriter.sync { other.shelf() }
        sourceAlternatives = Self.shelfWriter.sync { other.load("found-sources.json", as: [String: [NovelBook]].self) } ?? [:]
        sourcePins = Self.shelfWriter.sync { other.load("pinned-sources.json", as: NovelSourcePins.self) } ?? NovelSourcePins()
    }

    private func savedShelf(of other: NovelProfileStorage) -> [NovelLibrary.ShelfBook] {
        other == storage ? shelf : Self.shelfWriter.sync { other.shelf() }
    }

    /// Removes the saved text of books taken off shelf `place`, unless another profile's shelf still has them.
    private func clearText(_ removed: [NovelLibrary.ShelfBook], from place: NovelProfileStorage? = nil) {
        guard !removed.isEmpty else { return }
        let shelves = allShelves()
        let left = place ?? storage
        let kept = shelves.filter { $0 != left }.flatMap { savedShelf(of: $0) }
        for book in NovelProfileStorage.unused(removed.map(\.book), kept: kept) { Task { await NovelBooks.shared.clear(book) } }
    }

    /// What a backup carries of any profile's shelf.
    func backup(of other: NovelProfileStorage) -> [NovelLibrary.ShelfBook] { BackupShelves.books(savedShelf(of: other)) }

    /// A duplicated profile starts with the same books, imported ones included.
    func copyShelf(from source: NovelProfileStorage, to copy: NovelProfileStorage) {
        let books = savedShelf(of: source)
        guard !books.isEmpty, copy != storage else { return }
        Self.shelfWriter.sync { copy.save(shelf: books) }
    }

    func restoreShelf(_ backup: [NovelLibrary.ShelfBook], in other: NovelProfileStorage, mode: BackupMode) {
        if other == storage { restoreShelf(backup, mode: mode); return }
        clearText(Self.shelfWriter.sync { other.restore(backup, mode: mode) }, from: other)
    }

    // MARK: iCloud sync (#2165)

    /// Posted when the shelf, a reading place or a bookmark changes, so iCloud sync uploads it.
    static let shelfChanged = Notification.Name("NovelShelfChanged")

    /// The shelf as other devices left it: books they added or took off, and where they stopped reading.
    func adoptShelf(_ items: [CloudSyncItem<NovelLibrary.ShelfBook>]) {
        let (next, removed) = NovelLibrary.adopt(items, into: shelf)
        guard next != shelf else { return }
        shelf = next
        writeShelf()
        clearText(removed)
    }

    /// The shelf a backup restored (#2165). Unlike a synced shelf it goes up to iCloud as a change made here.
    func restoreShelf(_ backup: [NovelLibrary.ShelfBook], mode: BackupMode) {
        let (next, removed) = BackupShelves.books(shelf, backup, mode: mode)
        guard next != shelf else { return }
        shelf = next
        saveShelf()
        clearText(removed)
    }
}

enum NovelChapterTitle {
    /// A chapter title without spaces and punctuation, to find the same chapter in another source's list.
    static func key(_ title: String) -> String { NovelChapterMatch.key(title) }
}

/// What a press and hold on a sentence does (#7562, #8868).
enum NovelLongPressAction: String, CaseIterable, Identifiable {
    case readAloud, lookUp, removeText
    var id: String { rawValue }
    var title: String {
        switch self {
        case .readAloud: L10n.text("Read Aloud")
        case .lookUp: L10n.text("Look Up")
        case .removeText: L10n.text("Remove Text")
        }
    }
}

/// Turning pages, or one long column to scroll.
enum NovelPageTurn: String, CaseIterable, Identifiable {
    case pages, scroll
    var id: String { rawValue }
    var title: String { self == .pages ? L10n.text("Paged") : L10n.text("Scroll") }
}

extension NovelTurnStyle {
    /// The modes keep their own names in the reader's Page Turn picker.
    var title: String {
        switch self {
        case .slide: L10n.text("Slide")
        case .curl: L10n.text("Curl")
        case .cover: L10n.text("Cover Turn")
        case .ripple: L10n.text("Ripple Turn")
        case .ink: L10n.text("Ink Turn")
        case .instant: L10n.text("None")
        }
    }
}

/// Whether the page follows the system's light or dark appearance or keeps one.
enum NovelAppearance: String, CaseIterable, Identifiable {
    case automatic, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: L10n.text("Automatic")
        case .light: L10n.text("Light")
        case .dark: L10n.text("Dark")
        }
    }
    func isDark(_ system: Bool) -> Bool { self == .dark || (self == .automatic && system) }
}

/// The reader's page colours, each with a light and a dark version (the palettes Readest uses).
enum NovelTheme: String, CaseIterable, Identifiable {
    case standard, gray, sepia, grass, cherry, sky, solarized, gruvbox, nord, contrast, sunset
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: L10n.text("Default")
        case .gray: L10n.text("Gray")
        case .sepia: L10n.text("Sepia")
        case .grass: L10n.text("Grass")
        case .cherry: L10n.text("Cherry")
        case .sky: L10n.text("Sky")
        case .solarized: L10n.text("Solarized")
        case .gruvbox: L10n.text("Gruvbox")
        case .nord: L10n.text("Nord")
        case .contrast: L10n.text("Contrast")
        case .sunset: L10n.text("Sunset")
        }
    }
    /// Background and text, as hex.
    func hex(dark: Bool) -> (background: UInt32, text: UInt32) {
        switch (self, dark) {
        case (.standard, false): (0xFFFFFF, 0x171717)
        case (.standard, true): (0x222222, 0xE0E0E0)
        case (.gray, false): (0xE0E0E0, 0x222222)
        case (.gray, true): (0x444444, 0xC6C6C6)
        case (.sepia, false): (0xF1E8D0, 0x5B4636)
        case (.sepia, true): (0x342E25, 0xFFD595)
        case (.grass, false): (0xD7DBBD, 0x232C16)
        case (.grass, true): (0x333627, 0xD8DEBA)
        case (.cherry, false): (0xF0D1D5, 0x4E1609)
        case (.cherry, true): (0x462F32, 0xE5C4C8)
        case (.sky, false): (0xCEDEF5, 0x262D48)
        case (.sky, true): (0x282E47, 0xBABEE1)
        case (.solarized, false): (0xFDF6E3, 0x586E75)
        case (.solarized, true): (0x002B36, 0x93A1A1)
        case (.gruvbox, false): (0xFBF1C7, 0x3C3836)
        case (.gruvbox, true): (0x282828, 0xEBDBB2)
        case (.nord, false): (0xECEFF4, 0x2E3440)
        case (.nord, true): (0x2E3440, 0xD8DEE9)
        case (.contrast, false): (0xFFFFFF, 0x000000)
        case (.contrast, true): (0x000000, 0xFFFFFF)
        case (.sunset, false): (0xFFF7F0, 0x423126)
        case (.sunset, true): (0x3C2B25, 0xF6E1D7)
        }
    }
    func colors(dark: Bool) -> (background: Color, text: Color) {
        let hex = hex(dark: dark)
        return (Color(novelHex: hex.background), Color(novelHex: hex.text))
    }
}

extension Color {
    init(novelHex hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// The text colour, apart from the theme (#3204): `theme` keeps the theme's own. The reader's white tired
/// the eyes on a long night, and black was the only pair the twelve themes could not offer on their own.
enum NovelTextColor: String, CaseIterable, Identifiable {
    case theme, black, white, gray, sepia, blue
    var id: String { rawValue }
    var title: String {
        switch self {
        case .theme: L10n.text("Theme")
        case .black: L10n.text("Black")
        case .white: L10n.text("White")
        case .gray: L10n.text("Gray")
        case .sepia: L10n.text("Sepia")
        case .blue: L10n.text("Blue")
        }
    }
    /// The colour to use, or nil to follow the theme.
    var hex: UInt32? {
        switch self {
        case .theme: nil
        case .black: 0x1A1A1A
        case .white: 0xF2F2F2
        case .gray: 0x767676
        case .sepia: 0x6B4A2A
        case .blue: 0x2A4A76
        }
    }
    var color: Color? { hex.map { Color(novelHex: $0) } }
}

/// The page colour, apart from the theme (#3231): `theme` keeps the theme's own. Set beside the text colour,
/// the two make a pair no theme had.
enum NovelPageColor: String, CaseIterable, Identifiable {
    case theme, white, black, gray, sepia, green
    var id: String { rawValue }
    var title: String {
        switch self {
        case .theme: L10n.text("Theme")
        case .white: L10n.text("White")
        case .black: L10n.text("Black")
        case .gray: L10n.text("Gray")
        case .sepia: L10n.text("Sepia")
        case .green: L10n.text("Green")
        }
    }
    /// The colour to use, or nil to follow the theme.
    var hex: UInt32? {
        switch self {
        case .theme: nil
        case .white: 0xFFFFFF
        case .black: 0x1C1C1E
        case .gray: 0xD6D6D6
        case .sepia: 0xF1E8D0
        case .green: 0xC9D6B0
        }
    }
    var color: Color? { hex.map { Color(novelHex: $0) } }
}

// MARK: - Covers and cards

/// A book cover from its source (with the headers it asks for); a titled placeholder when it has none.
struct NovelCover: View {
    let book: NovelBook
    /// The drawn cover while the picture loads too, not only when there is none: on a shelf, where every book has its look.
    var atOnce = false
    var body: some View {
        PosterImage(url: book.coverRequest?.url, headers: book.coverRequest?.headers ?? [:], symbol: "book.closed",
                    drawn: DrawnCover(title: book.name, author: book.author), atOnce: atOnce)
        // An audiobook (#1130) is told from the text of the same title by a headphones mark.
        .coverOverlay(alignment: .bottomTrailing) {
            if book.isAudio {
                Image(systemName: "headphones").font(.caption.weight(.bold)).foregroundStyle(.white)
                    .padding(6).background(.black.opacity(0.55), in: Circle()).padding(6)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// A cover with its title and a detail line under it, for shelves and grids.
struct NovelCard: View {
    let book: NovelBook
    let caption: String?
    private let newChapters: Int

    init(book: NovelBook, caption: String? = nil) {
        self.book = book
        self.caption = caption
        newChapters = 0
    }

    init(entry: NovelLibrary.ShelfBook) {
        book = entry.displayBook
        caption = NovelProgressText.short(entry)
        newChapters = entry.newChapters
    }

    var body: some View {
        let detail = caption ?? book.author
        #if os(tvOS)
        VStack(spacing: 5) {
            Color.clear.aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { NovelCover(book: book) }
                .coverOverlay(alignment: .topTrailing) { NovelNewChaptersBadge(count: newChapters) }
                .bangumiScore(.init(book))
            TVCoverCaption(title: ContentText.display(book.name), detail: ContentText.display(detail))
        }
        .accessibilityElement(children: .combine)
        // The badge is painted into the cover, so its count is said here.
        .accessibilityValue(newChapters > 0 ? L10n.text("%lld new chapters", newChapters) : "")
        #else
        VStack(alignment: .leading, spacing: 8) {
            Color.clear.aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay { NovelCover(book: book) }
                .posterClip(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .topTrailing) { NovelNewChaptersBadge(count: newChapters) }
                .bangumiScore(.init(book))
                .zoomCover(cornerRadius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(ContentText.display(book.name)).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                Text(detail.isEmpty ? " " : ContentText.display(detail)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .cardCaption()
        }
        .accessibilityElement(children: .combine)
        #endif
    }
}

/// Opens a book's page. `alternatives` are the same book from other sources (from a search).
struct NovelBookLink: View {
    let book: NovelBook
    var alternatives: [NovelBook] = []
    var continuesReading = false
    var caption: String? = nil
    var body: some View {
        RouteLink { NovelDetailView(book: book, alternatives: alternatives, continuesReading: continuesReading) } label: {
            NovelCard(book: book, caption: caption)
        }
        .cardButton()
    }
}

/// A book on the bookshelf (#7132, #7391, #2276): a tap opens the reader where reading stopped, as the book page's
/// Continue does, from the contents saved with the book (or its source's, when it has new chapters). A long press (a
/// right click on the Mac) offers the book's page and removal; a book that can't be opened here goes to its page,
/// which says why and offers other sources.
struct NovelShelfBookLink: View {
    let entry: NovelLibrary.ShelfBook
    @Binding var reading: NovelReading?
    /// While the shelf is edited: whether the book is ticked. The card stays the same view then, as making every card
    /// anew dropped frames when Edit was pressed (#10135).
    var ticked: Bool? = nil
    var tick: () -> Void = {}

    var body: some View {
        NovelShelfBookButton(entry: entry, reading: $reading, ticked: ticked, tick: tick) { NovelCard(entry: entry) }
            .cardButton()
            .contextMenu { if ticked == nil { NovelShelfBookMenu(entry: entry) } }
            .accessibilityAddTraits(ticked == true ? .isSelected : [])
            .accessibilityIdentifier((ticked == nil ? "novel.shelf.book." : "novel.shelf.select.") + entry.id)
    }
}

/// What opens a shelf book, around any picture of it: a card, or its spine.
struct NovelShelfBookButton<Face: View>: View {
    let entry: NovelLibrary.ShelfBook
    @Binding var reading: NovelReading?
    var ticked: Bool? = nil
    var tick: () -> Void = {}
    @ViewBuilder let face: () -> Face
    @State private var store = NovelStore.shared
    @State private var opening = false
    @State private var cover = CoverZoom()
    @Environment(\.openedCover) private var openedCover
    @Environment(\.openRoute) private var openRoute
    @Environment(Store.self) private var appStore

    var body: some View {
        Button { if ticked == nil { Task { await open() } } else { tick() } } label: {
            face()
                .environment(\.coverZoom, cover)
                .overlay(alignment: .topLeading) {
                    if let ticked {
                        Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(ticked ? Brand.accent : .secondary)
                            .background(Circle().fill(.thinMaterial).padding(2))
                            .padding(6)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: ticked == nil)
                .overlay {
                    if opening {
                        ProgressView().tint(.white).padding(10).background(.black.opacity(0.45), in: Circle())
                            .transition(.opacity)
                    } else if let caching = store.caching[entry.id] {
                        VStack(spacing: 4) {
                            if caching.failed > 0 {
                                Text(L10n.text("Couldn't cache %lld chapters", caching.failed))
                                    .font(.caption2.weight(.medium)).foregroundStyle(.white).multilineTextAlignment(.center)
                            } else {
                                ProgressView(value: Double(caching.done), total: Double(max(1, caching.total))).tint(.white)
                                Text(caching.text).font(.caption2.weight(.medium)).foregroundStyle(.white)
                            }
                        }
                        .padding(8).background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(6)
                        .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: opening)
        }
        #if DEBUG
        .task {
            guard UserDefaults.standard.bool(forKey: "qaNovelShelfTap"), !NovelQA.tapped else { return }
            NovelQA.tapped = true
            try? await Task.sleep(for: .seconds(2))
            await open()
        }
        #endif
    }

    private func open() async {
        guard !opening else { return }
        opening = true
        defer { opening = false }
        guard let next = await NovelShelf.open(entry, in: appStore, details: { openRoute?(Route(cover: cover) { AnyView(NovelDetailView(book: entry.book)) }) }), reading == nil else { return }
        #if os(macOS)
        openRoute?(Route(cover: cover) { AnyView(NovelReaderView(reading: next)) })
        #else
        openedCover?.zoom = cover
        reading = next
        #endif
    }
}

@MainActor enum NovelShelf {
    /// Where reading goes on in a shelf book. Nil when something else opened: an audiobook plays, and a book that can't be
    /// read here shows its page, which says why.
    static func open(_ entry: NovelLibrary.ShelfBook, in appStore: Store, details: () -> Void) async -> NovelReading? {
        let store = NovelStore.shared, book = entry.book
        // An audiobook's current chapter resolves while its table of contents is fetched, so
        // opening waits for the slower of the two, not both in turn. A failure, or a start
        // chapter the fresh table moved, falls back to resolving when the player asks.
        let resolving: Task<(chapter: NovelChapter, channel: Channel)?, Never>? = book.isAudio ? Task {
            guard let saved = await NovelBooks.shared.savedChapters(book) else { return nil }
            let start = entry.readingStart(in: saved, fromShelf: true)
            guard let chapter = saved.first(where: { $0.index == start.chapter && !$0.isVolume }),
                  let channel = try? await NovelListening.channel(for: .init(book: book, chapter: chapter, count: saved.count))
            else { return nil }
            return (chapter, channel)
        } : nil
        let chapters = await store.chaptersForReading(entry)
        guard let current = store.shelfBook(book), current.book.id == book.id else { return nil }
        guard !chapters.isEmpty else { details(); return nil }
        let start = current.readingStart(in: chapters, fromShelf: true)
        // An audiobook's chapters play in the music player (#1130), from the second it stopped.
        if book.isAudio {
            let resolved = await resolving?.value
            let stream = resolved.flatMap { $0.chapter.index == start.chapter && $0.chapter.url == chapters.first(where: { $0.index == start.chapter })?.url ? $0.channel : nil }
            appStore.listen(to: book, chapters: chapters, from: start.chapter, at: start.position > 0 && current.chapterIndex == start.chapter ? current.seconds : nil, stream: stream)
            return nil
        }
        return NovelReading(book: book, chapters: chapters, chapter: min(start.chapter, chapters.count - 1), position: start.position)
    }
}

/// A shelf book's long-press menu, the same on every shelf.
struct NovelShelfBookMenu: View {
    let entry: NovelLibrary.ShelfBook
    @State private var store = NovelStore.shared
    @Environment(\.openRoute) private var openRoute
    var body: some View {
        Button(L10n.text("Show Details"), menuIcon: "info.circle") { openRoute?(Route { AnyView(NovelDetailView(book: entry.book)) }) }
        NovelCacheItem(entry: entry)
        Button(L10n.text("Remove from Bookshelf"), menuIcon: "trash", role: .destructive) { withAnimation(ContinuousMotion.rows) { store.remove(entry) } }
    }
}

/// Cache Whole Book, or stop it. Not for a local book, which is on the device already, nor an audiobook, whose chapters
/// are streams and not text.
struct NovelCacheItem: View {
    let entry: NovelLibrary.ShelfBook
    @State private var store = NovelStore.shared
    var body: some View {
        if !entry.book.isAudio, !NovelLibrary.isLocal(entry.book) {
            if let caching = store.caching[entry.id], caching.failed == 0 {
                Button(L10n.text("Cancel Caching"), menuIcon: "xmark") { store.cancelCaching(entry) }
            } else {
                Button(L10n.text("Cache Whole Book"), menuIcon: "arrow.down.circle") { store.cacheWholeBook(entry) }
            }
        }
    }
}

/// A small badge for chapters added since the reader last opened a book. Hidden at zero.
struct NovelNewChaptersBadge: View {
    let count: Int
    var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : "\(count)")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(Color.red, in: Capsule())
                .padding(6)
                .accessibilityLabel(L10n.text("%lld new chapters", count))
        }
    }
}

enum NovelLayout {
    #if os(tvOS)
    static let cardWidth: CGFloat = 220
    static let columns = [GridItem(.adaptive(minimum: 220, maximum: 260), spacing: 40, alignment: .top)]
    #elseif os(macOS)
    static let cardWidth: CGFloat = 140
    static let columns = [GridItem(.adaptive(minimum: 130, maximum: 170), spacing: 18, alignment: .top)]
    #else
    static let cardWidth: CGFloat = 104
    static let columns = [GridItem(.adaptive(minimum: 98, maximum: 140), spacing: 12, alignment: .top)]
    #endif
}

enum NovelProgressText {
    static func short(_ entry: NovelLibrary.ShelfBook) -> String {
        guard entry.started else { return L10n.text("Not started") }
        if entry.chapterCount > 0 { return L10n.text("%lld of %lld", entry.chapterIndex + 1, entry.chapterCount) }
        return entry.chapterTitle
    }
}

extension Error {
    /// A book source's failure in words.
    var novelMessage: String {
        let text = localizedDescription
        if (self as? URLError)?.code == .timedOut || text.lowercased().contains("timed out") { return L10n.text("The source took too long to answer. Try again, or switch to another source.") }
        return text
    }
}

/// The reader's settings as saved, each one its default when unset or out of range: what the store starts
/// with, and what Reset (#7901) puts back after the saved values are removed. One place for the defaults.
private struct NovelReaderSettings {
    /// Every reader setting's key: Reset removes these.
    static let keys = ["novel.fontSize", "novel.lineHeight", "novel.autoAdvancePagesPerMinute", "novel.margin", "novel.font",
                       "novel.theme", "novel.alwaysShowStatusBar", "novel.showTimeAndBattery", "novel.darkTheme", "novel.appearance", "novel.pageTurn",
                       "novel.chromeFontSize", "novel.chromeColor", "novel.chromeMargin",
                       "novel.paragraphSpacing", "novel.verticalMargin", "novel.curl", "novel.turnStyle", "novel.tapToTurn", "novel.tapTurnMode",
                       "novel.script", "novel.backgroundOpacity", "novel.textColor", "novel.pageColor",
                       "novel.darkTextColor", "novel.darkPageColor",
                       "novel.swipeBack", "novel.swipeUpBack", "novel.longPressReadAloud", "novel.longPressAction",
                       "novel.showsChapterTitle", "novel.showsPageCount", "novel.showsBookTitle", "novel.showsReadingProgress"]
    var fontSize: Double
    var lineHeight: Double
    var autoAdvancePagesPerMinute: Double
    var margin: Double
    var font: NovelFontChoice
    var theme: NovelTheme
    var alwaysShowStatusBar: Bool
    var showTimeAndBattery: Bool
    var chromeFontSize: Double
    var chromeColor: NovelTextColor
    var chromeMargin: Double?
    var darkTheme: NovelTheme?
    var appearance: NovelAppearance
    var pageTurn: NovelPageTurn
    var paragraphSpacing: Double
    var verticalMargin: Double
    var turnStyle: NovelTurnStyle
    var tapToTurn: Bool
    var tapTurnMode: NovelTapTurnMode
    var script: NovelScript
    var backgroundOpacity: Double
    var textColor: NovelTextColor
    var pageColor: NovelPageColor
    var darkTextColor: NovelTextColor
    var darkPageColor: NovelPageColor
    var swipeBack: Bool
    var swipeUpBack: Bool
    var longPressReadAloud: Bool
    var longPressAction: NovelLongPressAction
    var showsChapterTitle: Bool
    var showsPageCount: Bool
    var showsBookTitle: Bool
    var showsReadingProgress: Bool

    @MainActor init(_ defaults: UserDefaults) {
        let size = defaults.double(forKey: "novel.fontSize")
        fontSize = NovelStore.fontRange.contains(size) ? size : NovelStore.defaultFont
        let height = defaults.double(forKey: "novel.lineHeight")
        lineHeight = NovelStore.lineHeightRange.contains(height) ? height : 1.75
        let autoAdvanceSpeed = defaults.object(forKey: "novel.autoAdvancePagesPerMinute") as? Double ?? 8
        autoAdvancePagesPerMinute = min(NovelStore.autoAdvanceRange.upperBound, max(NovelStore.autoAdvanceRange.lowerBound, autoAdvanceSpeed))
        let savedMargin = defaults.double(forKey: "novel.margin")
        margin = NovelStore.marginRange.contains(savedMargin) ? savedMargin : NovelStore.defaultMargin
        font = NovelFontChoice(rawValue: defaults.string(forKey: "novel.font") ?? "") ?? .songti
        theme = NovelTheme(rawValue: defaults.string(forKey: "novel.theme") ?? "") ?? .sepia
        alwaysShowStatusBar = defaults.bool(forKey: "novel.alwaysShowStatusBar")
        // On unless turned off (#11779): readers asked for the time on the page, and a saved false is a choice.
        showTimeAndBattery = defaults.object(forKey: "novel.showTimeAndBattery") as? Bool ?? true
        let savedChromeFontSize = defaults.object(forKey: "novel.chromeFontSize") as? Double ?? NovelStore.defaultChromeFontSize
        chromeFontSize = NovelStore.chromeFontSizeRange.contains(savedChromeFontSize) ? savedChromeFontSize : NovelStore.defaultChromeFontSize
        chromeColor = NovelTextColor(rawValue: defaults.string(forKey: "novel.chromeColor") ?? "") ?? .theme
        if let savedChromeMargin = defaults.object(forKey: "novel.chromeMargin") as? Double,
           NovelStore.marginRange.contains(savedChromeMargin) {
            chromeMargin = savedChromeMargin
        } else {
            chromeMargin = nil
        }
        darkTheme = defaults.string(forKey: "novel.darkTheme").flatMap { NovelTheme(rawValue: $0) }
        appearance = NovelAppearance(rawValue: defaults.string(forKey: "novel.appearance") ?? "") ?? .automatic
        pageTurn = NovelPageTurn(rawValue: defaults.string(forKey: "novel.pageTurn") ?? "") ?? .pages
        let paragraph = defaults.object(forKey: "novel.paragraphSpacing") as? Double ?? NovelTypeStyle.standardParagraphSpacing
        paragraphSpacing = NovelStore.paragraphSpacingRange.contains(paragraph) ? paragraph : NovelTypeStyle.standardParagraphSpacing
        verticalMargin = min(NovelStore.verticalMarginRange.upperBound, max(0, defaults.double(forKey: "novel.verticalMargin")))
        turnStyle = NovelTurnStyle.restore(defaults.string(forKey: "novel.turnStyle"),
                                           legacyCurl: defaults.bool(forKey: "novel.curl"))
        tapToTurn = defaults.object(forKey: "novel.tapToTurn") as? Bool ?? true
        tapTurnMode = NovelTapTurnMode(rawValue: defaults.string(forKey: "novel.tapTurnMode") ?? "") ?? .standard
        // Never picked, with Show Source Text in the App's Script on: the app's own script, so a Traditional
        // interface reads Traditional (#1007). Off, the book stays as written.
        script = NovelScript(rawValue: defaults.string(forKey: "novel.script") ?? "")
            ?? (!ContentText.isOn ? .original
                : L10n.resolvedLanguage() == "zh-Hant" ? .traditional : L10n.resolvedLanguage() == "zh-Hans" ? .simplified : .original)
        let opacity = defaults.object(forKey: "novel.backgroundOpacity") as? Double ?? 0.35
        backgroundOpacity = NovelStore.backgroundOpacityRange.contains(opacity) ? opacity : 0.35
        textColor = NovelTextColor(rawValue: defaults.string(forKey: "novel.textColor") ?? "") ?? .theme
        pageColor = NovelPageColor(rawValue: defaults.string(forKey: "novel.pageColor") ?? "") ?? .theme
        // One choice used to serve light and dark: the dark half starts as that choice, so nobody's page changes, and is
        // saved at once, so a light colour picked later leaves it alone.
        darkTextColor = NovelTextColor(rawValue: defaults.string(forKey: "novel.darkTextColor") ?? "") ?? textColor
        darkPageColor = NovelPageColor(rawValue: defaults.string(forKey: "novel.darkPageColor") ?? "") ?? pageColor
        defaults.set(darkTextColor.rawValue, forKey: "novel.darkTextColor")
        defaults.set(darkPageColor.rawValue, forKey: "novel.darkPageColor")
        // The side edges return unless the viewer turned that off (#9093): an unset value is the default, a
        // saved false is a choice and stays. The bottom edge is off unless turned on.
        swipeBack = defaults.object(forKey: "novel.swipeBack") as? Bool ?? true
        swipeUpBack = defaults.object(forKey: "novel.swipeUpBack") as? Bool ?? false
        // On unless turned off: the press has always started Read Aloud, so only a reader who asks loses it.
        longPressReadAloud = defaults.object(forKey: "novel.longPressReadAloud") as? Bool ?? true
        longPressAction = NovelLongPressAction(rawValue: defaults.string(forKey: "novel.longPressAction") ?? "") ?? .readAloud
        showsChapterTitle = defaults.object(forKey: "novel.showsChapterTitle") as? Bool ?? true
        showsPageCount = defaults.object(forKey: "novel.showsPageCount") as? Bool ?? true
        showsBookTitle = defaults.bool(forKey: "novel.showsBookTitle")
        showsReadingProgress = defaults.bool(forKey: "novel.showsReadingProgress")
    }
}

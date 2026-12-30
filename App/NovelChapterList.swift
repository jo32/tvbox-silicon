import SwiftUI
import TVCore

/// A table of contents row, worked out once: the chapter's number in Arabic digits (from "第一百二十章"), and its title
/// without that part, so numbers line up in a column of their own.
struct NovelChapterRow: Identifiable {
    let index: Int
    let number: String?
    let title: String
    let isVip: Bool
    var id: Int { index }
}

/// The chapters under one volume heading (or under none, before the first).
struct NovelChapterSection: Identifiable {
    let id: Int
    let title: String?
    var rows: [NovelChapterRow]
}

enum NovelChapterNumbers {
    static func sections(_ chapters: [NovelChapter]) -> [NovelChapterSection] {
        var sections: [NovelChapterSection] = []
        var open = NovelChapterSection(id: -1, title: nil, rows: [])
        for chapter in chapters {
            if chapter.isVolume {
                if open.title != nil || !open.rows.isEmpty { sections.append(open) }
                open = NovelChapterSection(id: -2 - chapter.index, title: chapter.title, rows: [])
                continue
            }
            let opening = NovelTypeStyle.opening(chapter.title)
            let number = opening.kicker.flatMap(value(of:)).map(String.init)
            open.rows.append(NovelChapterRow(index: chapter.index, number: number, title: opening.title, isVip: chapter.isVip))
        }
        if open.title != nil || !open.rows.isEmpty { sections.append(open) }
        return sections
    }

    /// The most digits a row's number has, for the column the numbers line up in. Worked out with the sections, once: each
    /// row asked for it and walked every chapter, so a long table of contents took chapters² steps to lay out, and
    /// opening one of 1,760 chapters at the one being read held the iPhone's main thread until the system stopped the
    /// app (#1327).
    static func longestNumber(_ sections: [NovelChapterSection]) -> Int {
        sections.lazy.flatMap(\.rows).compactMap(\.number).map(\.count).max() ?? 0
    }

    /// "第一千零二十章" → 1020, "第12章" → 12.
    static func value(of kicker: String) -> Int? {
        let body = kicker.dropFirst().dropLast()
        guard !body.isEmpty else { return nil }
        let digits = body.compactMap { character -> Int? in
            guard let scalar = character.unicodeScalars.first else { return nil }
            if (0x30...0x39).contains(scalar.value) { return Int(scalar.value - 0x30) }
            if (0xFF10...0xFF19).contains(scalar.value) { return Int(scalar.value - 0xFF10) }
            return nil
        }
        if digits.count == body.count { return digits.reduce(0) { $0 * 10 + $1 } }
        let numerals: [Character: Int] = ["〇": 0, "零": 0, "一": 1, "壹": 1, "二": 2, "两": 2, "贰": 2, "三": 3, "叁": 3, "四": 4, "肆": 4,
                                          "五": 5, "伍": 5, "六": 6, "陆": 6, "七": 7, "柒": 7, "八": 8, "捌": 8, "九": 9, "玖": 9]
        let units: [Character: Int] = ["十": 10, "拾": 10, "百": 100, "佰": 100, "千": 1000, "仟": 1000, "万": 10000]
        var total = 0, section = 0, number = 0, lastWasDigit = false
        for character in body {
            if let digit = numerals[character] {
                // "一二三" written digit by digit.
                number = lastWasDigit ? number * 10 + digit : digit
                lastWasDigit = true
            } else if let unit = units[character] {
                if unit == 10000 {
                    total += (section + number) * unit; section = 0
                } else {
                    section += (number == 0 ? 1 : number) * unit
                }
                number = 0; lastWasDigit = false
            } else {
                return nil
            }
        }
        let value = total + section + number
        return value > 0 ? value : nil
    }
}

/// The colours a table of contents is drawn in: the app's on the book's page, the reader's theme in the reader.
struct NovelListColors {
    var background: Color?
    var text: Color
    var accent: Color
    static var standard: NovelListColors { NovelListColors(background: nil, text: .primary, accent: Brand.accent) }
}

/// The table of contents, for the book's page and the reader: the book at the top with the order and a jump to the
/// chapter being read, a search, volume headings, and rows with the chapter's number in a column of its own. Chapters
/// before the one being read are dimmed.
struct NovelChapterList: View {
    let book: NovelBook
    let chapters: [NovelChapter]
    /// The chapter being read, or last read.
    let current: Int?
    var colors: NovelListColors = .standard
    let open: (Int) -> Void
    /// Saves the chapters in `indexes` for offline reading (#1816), reporting settled/total as it goes;
    /// nil where the app does not offer it.
    var download: ((_ indexes: [Int], _ progress: @escaping @MainActor @Sendable (Int, Int) -> Void) async -> Void)? = nil

    @State private var sections: [NovelChapterSection] = []
    @State private var longestNumber = 0
    @State private var query = ""
    /// Kept for every book, as the video page keeps its episode order (#9397).
    @AppStorage("novelChaptersReversed") private var newestFirst = false
    /// How many chapters a jump group holds (#11142), kept for every book as the order is.
    @AppStorage("novelChapterGroupSize") private var groupSize = 100
    @State private var scrolled = false
    /// The row of the chapter being read has been on screen: the list opened there (#3997).
    @State private var currentShown = false
    @State private var downloading = false
    /// Chapters settled and chapters being fetched, while a download runs.
    @State private var downloadProgress: (Int, Int)?
    /// How many of the book's chapters are saved for reading offline.
    @State private var savedCount = 0
    /// Where the list is and whether it moves, for the fast-scroll handle (#1199). Only the handle reads it: kept as
    /// state of this view, every frame of a scroll ran this body again, and with thousands of chapters dragging the
    /// handle stuttered (#1989).
    @State private var scroll = NovelScrollState()

    private var count: Int { sections.reduce(0) { $0 + $1.rows.count } }
    #if os(tvOS)
    // Callout's digits are about 19 pt wide on the TV: at 17 a two-digit number broke onto two lines.
    private let digitWidth: CGFloat = 21
    #else
    private let digitWidth: CGFloat = 8.5
    #endif
    private var numberWidth: CGFloat {
        longestNumber == 0 ? 0 : CGFloat(max(2, longestNumber)) * digitWidth + 4
    }

    /// The sections as shown: searched and in the chosen order.
    private var shown: [NovelChapterSection] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        var list = sections
        if !needle.isEmpty {
            list = list.compactMap { section in
                var section = section
                section.rows = section.rows.filter { $0.title.localizedCaseInsensitiveContains(needle) || $0.number == needle }
                return section.rows.isEmpty ? nil : section
            }
        }
        if newestFirst {
            list = list.reversed().map { section in var section = section; section.rows.reverse(); return section }
        }
        return list
    }

    var body: some View {
        Group {
            #if os(tvOS)
            tvBody
            #else
            listBody
            #endif
        }
        .task(id: chapters.count) {
            if download != nil { savedCount = await NovelBooks.shared.savedCount(book, chapters: chapters) }
        }
    }

    #if os(tvOS)
    @FocusState private var focusedRow: Int?

    /// Apple TV, as its Settings: the book at the left with the order and a jump to the chapter being read, the chapters
    /// as glass rows filling the right. No search: the system's search line and keyboard took half the screen.
    private var tvBody: some View {
        ScrollViewReader { proxy in
            HStack(alignment: .top, spacing: 60) {
                VStack(alignment: .leading, spacing: 28) {
                    NovelCover(book: book)
                        .frame(width: 240, height: 320)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(ContentText.display(book.name)).font(.title3.weight(.bold)).lineLimit(2)
                        if !book.author.isEmpty { Text(book.author).font(.callout).foregroundStyle(colors.text.opacity(0.6)).lineLimit(1) }
                        Text(L10n.text("%lld chapters", count)).font(.callout).foregroundStyle(colors.text.opacity(0.45))
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        Button { withAnimation(.smooth) { newestFirst.toggle() } } label: {
                            Label(newestFirst ? L10n.text("Newest First") : L10n.text("Oldest First"), systemImage: "arrow.up.arrow.down")
                        }
                        .controlButton()
                        if let current, chapters.indices.contains(current) {
                            Button {
                                withAnimation(.smooth) { proxy.scrollTo(current, anchor: .center) }
                                focusedRow = current
                            } label: { Label(L10n.text("Current Chapter"), systemImage: "book") }
                            .controlButton()
                        }
                    }
                }
                .frame(width: 420, alignment: .leading)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, 30)
                .tvFocusSection()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(shown) { section in
                            if let title = section.title {
                                Text(title).font(.headline).foregroundStyle(colors.text.opacity(0.5))
                                    .padding(.leading, 28).padding(.top, 34).padding(.bottom, 8)
                            }
                            ForEach(section.rows) { row in
                                Button { open(row.index) } label: { tvLabel(row) }
                                    .glassRow()
                                    .focused($focusedRow, equals: row.index)
                                    .id(row.index)
                                    .onAppear { if row.index == current { currentShown = true } }
                            }
                        }
                    }
                    .glassRowInsets()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tvFocusSection()
            }
            .padding(.leading, 80).padding(.trailing, 40)
            .task(id: chapters.count) {
                sections = NovelChapterNumbers.sections(chapters)
                longestNumber = NovelChapterNumbers.longestNumber(sections)
                await scrollToCurrent(proxy)
            }
        }
        .foregroundStyle(colors.text)
    }

    private func tvLabel(_ row: NovelChapterRow) -> some View {
        let isCurrent = row.index == current
        let isRead = current.map { row.index < $0 } ?? false
        return HStack(spacing: 0) {
            if numberWidth > 0 {
                Text(row.number ?? "").font(.callout.monospacedDigit()).foregroundStyle(colors.text.opacity(0.4)).lineLimit(1)
                    .frame(width: numberWidth, alignment: .trailing).padding(.trailing, 24)
            }
            Text(ContentText.display(row.title)).font(.body.weight(isCurrent ? .bold : .regular)).lineLimit(1)
                .foregroundStyle(colors.text.opacity(isRead && !isCurrent ? 0.5 : 1))
            Spacer(minLength: 20)
            if row.isVip { Image(systemName: "lock.fill").font(.callout).foregroundStyle(colors.text.opacity(0.4)) }
            if isCurrent { Image(systemName: "book.fill").font(.callout).padding(.leading, 12) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isCurrent ? L10n.text("%@, last read", row.title) : row.title)
    }
    #endif

    private var listBody: some View {
        ScrollViewReader { proxy in
            #if os(macOS)
            // Inline search instead of .searchable: in the reader's sheet on macOS 15, .searchable inside a
            // NavigationStack sheet triggered an AppKit constraint-update loop (#2138, #2331).
            VStack(spacing: 0) {
                macSearchBar
                    .padding(.horizontal, Layout.gutter)
                    .padding(.top, 4).padding(.bottom, 8)
                chapterScroll(proxy)
            }
            #else
            chapterScroll(proxy)
            #endif
        }
        .foregroundStyle(colors.text)
    }

    private func chapterScroll(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if query.isEmpty { header(proxy) }
                let shown = shown
                if shown.isEmpty, !query.isEmpty {
                    ContentUnavailableView.search(text: query).padding(.top, 40)
                }
                ForEach(shown) { section in
                    if let title = section.title { volume(title) }
                    ForEach(section.rows) { row in
                        Button { open(row.index) } label: { label(row) }
                            .novelChapterButton()
                            .id(row.index)
                            .onAppear { if row.index == current { currentShown = true } }
                    }
                }
            }
            .padding(.horizontal, Layout.gutter)
            .padding(.bottom, 30)
            .frame(maxWidth: 820).frame(maxWidth: .infinity)
            #if os(iOS)
            .modifier(NovelContentFrameProbe())
            #endif
        }
        #if !os(macOS)
        .catalogSearchable(text: $query, prompt: L10n.text("Search Chapters"))
        #endif
        #if os(iOS)
        .modifier(NovelScrollTracking(scroll: scroll))
        // The handle is the list's scroll bar: with the system's as well there were two (#1927).
        .scrollIndicators(count >= NovelChapterScrubber.minimumRows ? .hidden : .automatic)
        .overlay(alignment: .trailing) {
            if count >= NovelChapterScrubber.minimumRows {
                NovelChapterScrubber(rows: shown.flatMap(\.rows), scroll: scroll, colors: colors) { index in
                    proxy.scrollTo(index, anchor: .top)
                }
            }
        }
        #endif
        .task(id: chapters.count) {
            sections = NovelChapterNumbers.sections(chapters)
            longestNumber = NovelChapterNumbers.longestNumber(sections)
            await scrollToCurrent(proxy)
        }
    }

    /// Opens the list at the chapter being read (#3997). In the reader's sheet the rows are not laid out yet when the
    /// chapters arrive: one scroll asked for then was dropped, and the list opened at chapter 1. It asks again, a
    /// tenth of a second apart, until the chapter's row has been on screen (about a second at most).
    private func scrollToCurrent(_ proxy: ScrollViewProxy) async {
        guard !scrolled, let current, chapters.indices.contains(current) else { return }
        scrolled = true
        for _ in 0..<12 {
            await Task.yield()
            proxy.scrollTo(current, anchor: .center)
            #if os(tvOS)
            focusedRow = current
            #endif
            try? await Task.sleep(for: .milliseconds(100))
            if currentShown || Task.isCancelled { return }
        }
    }

    #if os(macOS)
    private var macSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(colors.text.opacity(0.5))
            TextField(L10n.text("Search Chapters"), text: $query)
                .textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(colors.text.opacity(0.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.text("Clear"))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(colors.text.opacity(0.07), in: Capsule())
    }
    #endif

    // MARK: Parts

    private func header(_ proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                NovelCover(book: book)
                    .frame(width: coverSize.width, height: coverSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                VStack(alignment: .leading, spacing: 4) {
                    Text(ContentText.display(book.name)).font(.headline).lineLimit(2)
                    if !book.author.isEmpty {
                        Text(book.author).font(.subheadline).foregroundStyle(colors.text.opacity(0.6)).lineLimit(1)
                    }
                    Text(L10n.text("%lld chapters", count)).font(.footnote).foregroundStyle(colors.text.opacity(0.45))
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                pill(newestFirst ? L10n.text("Newest First") : L10n.text("Oldest First"), symbol: "arrow.up.arrow.down") {
                    withAnimation(.smooth) { newestFirst.toggle() }
                }
                .accessibilityHint(L10n.text("Reverse Order"))
                if let download {
                    pill(downloading ? downloadProgress.map { L10n.text("Downloading… %@ of %@", "\($0.0)", "\($0.1)") } ?? L10n.text("Downloading…")
                                      : savedCount > 0 ? L10n.text("Offline: %lld", savedCount) : L10n.text("Download Offline"),
                         symbol: savedCount > 0 && !downloading ? "checkmark.icloud" : "arrow.down.icloud") {
                        downloadChapters(download)
                    }
                    .disabled(downloading)
                    .accessibilityHint(L10n.text("Save Chapters for Offline Reading"))
                }
                Spacer(minLength: 0)
                if let current, chapters.indices.contains(current) {
                    pill(L10n.text("Current Chapter"), symbol: "book") {
                        withAnimation(.smooth) { proxy.scrollTo(current, anchor: .center) }
                    }
                }
            }
            chapterGroups(proxy)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12).padding(.bottom, 10)
        .tvFocusSection()
    }

    /// Jumps through a long book by groups of 50 or 100 chapters (#11142), as the Apple TV grid's
    /// hundreds do: a group is a stretch of the chapters as shown, so newest first (#11143) its
    /// first group is the book's last chapters. The group holding the chapter being read is marked.
    /// Nothing for a book that fits in one group.
    @ViewBuilder private func chapterGroups(_ proxy: ScrollViewProxy) -> some View {
        let size = NovelChapterGroups.size(groupSize)
        let groups = NovelChapterGroups.make(count: count, size: size, newestFirst: newestFirst)
        if !groups.isEmpty {
            let rows = shown.flatMap(\.rows)
            let currentGroup = current.flatMap { chapter in
                rows.firstIndex { $0.index == chapter }
            }.flatMap { NovelChapterGroups.group(ofPlace: $0, count: count, size: size) }
            HStack(spacing: 8) {
                // The size itself, 50 or 100, beside the groups it makes.
                HStack(spacing: 2) {
                    ForEach(NovelChapterGroups.sizes, id: \.self) { offered in
                        Button { withAnimation(.smooth) { groupSize = offered } } label: {
                            Text("\(offered)").monospacedDigit()
                                .font(.footnote.weight(.medium))
                                .padding(.horizontal, 9).padding(.vertical, 6)
                                .background(colors.text.opacity(offered == size ? 0.16 : 0), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.text("%lld chapters a group", offered))
                        .accessibilityAddTraits(offered == size ? .isSelected : [])
                    }
                }
                .background(colors.text.opacity(0.07), in: Capsule())
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(Array(groups.enumerated()), id: \.element.id) { place, group in
                            Button {
                                withAnimation(.smooth) { proxy.scrollTo(rows[group.offset].index, anchor: .top) }
                            } label: {
                                Text(group.label).monospacedDigit()
                                    .font(.footnote.weight(place == currentGroup ? .semibold : .medium))
                                    .padding(.horizontal, 11).padding(.vertical, 7)
                                    .background(place == currentGroup ? colors.accent.opacity(0.18) : colors.text.opacity(0.07),
                                                in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.text("Chapters %@", group.label))
                            .accessibilityAddTraits(place == currentGroup ? .isSelected : [])
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.text("Chapter Groups"))
        }
    }

    private var coverSize: CGSize {
        #if os(tvOS)
        CGSize(width: 110, height: 147)
        #else
        CGSize(width: 60, height: 80)
        #endif
    }

    /// Saves the next 50 chapters from the one being read for offline reading (#1816) that are not
    /// saved yet, then counts again what is saved. The already-saved ones are left out of the 50,
    /// not just skipped inside it: counting them in the window meant a second tap asked for the
    /// same 50 again and chapter 51 onward could never be reached from here.
    private func downloadChapters(_ download: @escaping ([Int], @escaping @MainActor @Sendable (Int, Int) -> Void) async -> Void) {
        guard !downloading else { return }
        downloading = true
        downloadProgress = nil
        let start = max(0, current ?? 0)
        Task { @MainActor in
            let saved = await NovelBooks.shared.savedIndexes(book, chapters: chapters)
            let indexes = Array(chapters.indices.filter { $0 >= start && !chapters[$0].isVolume && !saved.contains($0) }.prefix(50))
            if !indexes.isEmpty {
                await NovelStore.shared.trackDownload(name: book.name) { report in
                    await download(indexes) { done, total in
                        downloadProgress = (done, total)
                        report(done, total)
                    }
                }
            }
            savedCount = await NovelBooks.shared.savedCount(book, chapters: chapters)
            downloading = false
            downloadProgress = nil
        }
    }

    private func pill(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 7)
                #if !os(tvOS)
                .background(colors.text.opacity(0.07), in: Capsule())
                #endif
        }
        #if os(tvOS)
        .buttonStyle(.bordered)
        #else
        .buttonStyle(.plain)
        #endif
    }

    private func volume(_ title: String) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.footnote.weight(.semibold)).tracking(0.6).lineLimit(1)
            Rectangle().fill(colors.text.opacity(0.12)).frame(height: 0.5)
        }
        .foregroundStyle(colors.text.opacity(0.5))
        .padding(.horizontal, 14)
        .padding(.top, 26).padding(.bottom, 8)
        .accessibilityAddTraits(.isHeader)
    }

    private func label(_ row: NovelChapterRow) -> some View {
        let isCurrent = row.index == current
        let isRead = current.map { row.index < $0 } ?? false
        return HStack(spacing: 0) {
            if numberWidth > 0 {
                Text(row.number ?? "")
                    .font(.footnote.monospacedDigit()).lineLimit(1)
                    .foregroundStyle(colors.text.opacity(isCurrent ? 0.75 : 0.38))
                    .frame(width: numberWidth, alignment: .trailing)
                    .padding(.trailing, 14)
            }
            Text(ContentText.display(row.title))
                .font(.body.weight(isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? colors.accent : colors.text.opacity(isRead ? 0.45 : 0.92))
                .lineLimit(1)
            Spacer(minLength: 10)
            if row.isVip { Image(systemName: "lock.fill").font(.caption).foregroundStyle(colors.text.opacity(0.35)) }
            if isCurrent { Image(systemName: "book.fill").font(.caption).foregroundStyle(colors.accent).padding(.leading, 6) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isCurrent { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(colors.accent.opacity(0.11)) }
        }
        .overlay(alignment: .bottom) {
            if !isCurrent {
                Rectangle().fill(colors.text.opacity(0.07)).frame(height: 0.5)
                    .padding(.leading, 14 + (numberWidth > 0 ? numberWidth + 14 : 0)).padding(.trailing, 14)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isCurrent ? L10n.text("%@, last read", row.title) : row.title)
    }
}

/// Where a table of contents is (0 at the top, 1 at the bottom) and whether it moves. Read only by the handle (iOS).
@MainActor @Observable final class NovelScrollState {
    var progress: Double = 0
    var moving = false
    /// iOS 17: the scroll view's height, for working out `progress` from where the content is.
    @ObservationIgnored var viewport: CGFloat = 0
    static let space = "novelChapterList"

    /// iOS 17: the content's frame in the scroll view. Off by the bars' insets at most, which the ends clamp away.
    func follow(_ content: CGRect) {
        let range = content.height - viewport
        let value = range > 0 ? min(1, max(0, -content.minY / range)) : 0
        if abs(value - progress) > 0.0005 { progress = value }
    }
}

#if os(iOS)
/// Where a scroll view is and whether it moves. iOS 17 has no scroll geometry: the content reports its frame
/// (`NovelContentFrameProbe`), and the handle, which can't tell when the list stops, stays in view. It used to stay at
/// the top there whatever the list showed, and went back to it when let go (#1927).
private struct NovelScrollTracking: ViewModifier {
    let scroll: NovelScrollState
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .onScrollGeometryChange(for: Double.self) { geometry in
                    let range = geometry.contentSize.height - geometry.containerSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
                    return range > 0 ? min(1, max(0, (geometry.contentOffset.y + geometry.contentInsets.top) / range)) : 0
                } action: { _, value in scroll.progress = value }
                .onScrollPhaseChange { _, phase in scroll.moving = phase != .idle }
        } else {
            content
                .coordinateSpace(.named(NovelScrollState.space))
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { scroll.viewport = $0 }
                .onPreferenceChange(NovelContentFrameKey.self) { frame in MainActor.assumeIsolated { scroll.follow(frame) } }
        }
    }
}

private struct NovelContentFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

/// iOS 17: the table of contents' frame in its scroll view, for `NovelScrollTracking`. Nothing on later systems.
private struct NovelContentFrameProbe: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
        } else {
            content.background {
                GeometryReader { geometry in
                    Color.clear.preference(key: NovelContentFrameKey.self, value: geometry.frame(in: .named(NovelScrollState.space)))
                }
            }
        }
    }
}

/// A long table of contents' handle (#1199): at the right edge while the list moves, it drags through thousands of
/// chapters at once, with the chapter under the finger beside it, as a phone's fast scroll does.
private struct NovelChapterScrubber: View {
    /// Shorter lists scroll well enough by themselves.
    static let minimumRows = 80
    let rows: [NovelChapterRow]
    let scroll: NovelScrollState
    let colors: NovelListColors
    let jump: (Int) -> Void
    @State private var dragging: Double?
    /// The row the list was last sent to in this drag: a finger's small moves land on the same row.
    @State private var jumped: Int?
    @State private var shown = false
    @State private var hide: Task<Void, Never>?
    private let handle = CGSize(width: 6, height: 46)
    private let space = "novelChapterScrubber"

    private var tracksScroll: Bool { if #available(iOS 18, *) { true } else { false } }
    private var visible: Bool { dragging != nil || shown || !tracksScroll }

    var body: some View {
        GeometryReader { geometry in
            let track = max(1, geometry.size.height - handle.height)
            let y = track * (dragging ?? scroll.progress)
            ZStack(alignment: .topTrailing) {
                if let dragging, let row = row(at: dragging) {
                    bubble(row)
                        .frame(maxWidth: max(0, geometry.size.width - 90), alignment: .trailing)
                        .offset(x: -40, y: min(max(0, y + handle.height / 2 - 22), geometry.size.height - 44))
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
                Capsule()
                    .fill(colors.text.opacity(dragging == nil ? 0.3 : 0.6))
                    .frame(width: dragging == nil ? handle.width : handle.width + 3, height: handle.height)
                    .frame(width: 44, height: handle.height + 16)
                    .contentShape(Rectangle())
                    .offset(y: y - 8)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
                        .onChanged { value in
                            let fraction = min(1, max(0, (value.location.y - handle.height / 2) / track))
                            if dragging == nil { hide?.cancel(); shown = true }
                            dragging = fraction
                            if let row = row(at: fraction), row.index != jumped { jumped = row.index; jump(row.index) }
                        }
                        .onEnded { _ in
                            jumped = nil
                            withAnimation(.easeOut(duration: 0.2)) { dragging = nil }
                            scheduleHide()
                        })
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topTrailing)
            .coordinateSpace(.named(space))
        }
        .padding(.vertical, 6)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .animation(.easeOut(duration: 0.25), value: visible)
        .sensoryFeedback(.selection, trigger: dragging.flatMap { row(at: $0)?.index })
        .onChange(of: scroll.moving) { _, now in
            if now { hide?.cancel(); shown = true } else { scheduleHide() }
        }
        #if DEBUG
        // `-qaNovelScrub <0...1>` holds the handle there, as a finger would, for screenshots.
        .task {
            guard UserDefaults.standard.object(forKey: "qaNovelScrub") != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            let fraction = UserDefaults.standard.double(forKey: "qaNovelScrub")
            dragging = fraction
            if let row = row(at: fraction) { jump(row.index) }
        }
        #endif
        .accessibilityHidden(true)
    }

    private func row(at fraction: Double) -> NovelChapterRow? {
        rows.isEmpty ? nil : rows[min(rows.count - 1, max(0, Int(fraction * Double(rows.count))))]
    }

    private func bubble(_ row: NovelChapterRow) -> some View {
        HStack(spacing: 8) {
            if let number = row.number { Text(number).font(.headline.monospacedDigit()) }
            Text(ContentText.display(row.title)).font(.subheadline.weight(.medium)).lineLimit(1)
        }
        .foregroundStyle(colors.text)
        .padding(.horizontal, 16).frame(height: 44)
        .background { Capsule().fill(colors.background ?? Color(.secondarySystemBackground)) }
        .overlay { Capsule().strokeBorder(colors.text.opacity(0.08)) }
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }

    private func scheduleHide() {
        hide?.cancel()
        hide = Task {
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled, !scroll.moving, dragging == nil else { return }
            shown = false
        }
    }
}
#endif

extension View {
    @ViewBuilder fileprivate func novelChapterButton() -> some View {
        #if os(tvOS)
        buttonStyle(.card)
        #else
        buttonStyle(.plain)
        #endif
    }
}

#if !os(tvOS)
/// The book page's chapters on the Mac and iPad, under the hero as the comic page's are: a heading with the count, the order and a
/// search, then the chapters in as many columns as the window holds, their numbers in a column of their own. Plain
/// cells, not glass: a novel can have thousands.
struct NovelChapterGrid: View {
    let chapters: [NovelChapter]
    /// The chapter last read.
    let current: Int?
    let open: (Int) -> Void

    @State private var sections: [NovelChapterSection] = []
    @State private var longestNumber = 0
    @State private var query = ""
    /// Kept for every book, as the video page keeps its episode order (#9397).
    @AppStorage("novelChaptersReversed") private var newestFirst = false
    @State private var searching = false
    @FocusState private var searchFocused: Bool

    private var count: Int { sections.reduce(0) { $0 + $1.rows.count } }
    // Ten points a digit: the cell sets its numbers in `.callout.monospacedDigit()` (16 pt), whose figures run
    // about 9.6 points wide. Eight left a three-digit number ("102" is 28.8 points) no room in a 28-point
    // column, and every chapter past 99 showed as "1…" (#3303).
    private var numberWidth: CGFloat {
        longestNumber == 0 ? 0 : CGFloat(max(2, longestNumber)) * 10 + 4
    }
    private var shown: [NovelChapterSection] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        var list = sections
        if !needle.isEmpty {
            list = list.compactMap { section in
                var section = section
                section.rows = section.rows.filter { $0.title.localizedCaseInsensitiveContains(needle) || $0.number == needle }
                return section.rows.isEmpty ? nil : section
            }
        }
        if newestFirst { list = list.reversed().map { var section = $0; section.rows.reverse(); return section } }
        return list
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading
            let shown = shown
            if shown.isEmpty, !query.isEmpty {
                ContentUnavailableView.search(text: query).frame(maxWidth: .infinity).padding(.vertical, 30)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 14, alignment: .leading)], alignment: .leading, spacing: 0) {
                ForEach(shown) { section in
                    Section {
                        ForEach(section.rows) { row in
                            NovelChapterCell(row: row, numberWidth: numberWidth, isCurrent: row.index == current,
                                             isRead: current.map { row.index < $0 } ?? false) { open(row.index) }
                        }
                    } header: {
                        if let title = section.title {
                            HStack(spacing: 10) {
                                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Rectangle().fill(.primary.opacity(0.12)).frame(height: 0.5)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12).padding(.top, 22).padding(.bottom, 6)
                        }
                    }
                }
            }
            // The titles in line with the heading; a cell's plate reaches past them.
            .padding(.horizontal, -12)
        }
        .task(id: chapters.count) {
            sections = NovelChapterNumbers.sections(chapters)
            longestNumber = NovelChapterNumbers.longestNumber(sections)
            #if DEBUG
            // `-qaNovelChapterSearch <text>` opens the search with that text.
            if let text = UserDefaults.standard.string(forKey: "qaNovelChapterSearch") { searching = true; query = text }
            #endif
        }
    }

    private var heading: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(L10n.text("Chapters")).font(.system(size: DiscoverLayout.heading, weight: .semibold))
            Text("\(count)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            if count > 1 {
                Button { withAnimation(.smooth(duration: 0.4)) { newestFirst.toggle() } } label: {
                    Image(systemName: newestFirst ? "arrow.down" : "arrow.up")
                        .font(.subheadline.weight(.bold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 30, height: 30)
                        .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(newestFirst ? L10n.text("Newest First") : L10n.text("Oldest First"))
                .accessibilityLabel(L10n.text("Reverse Order"))
                .accessibilityAddTraits(newestFirst ? .isSelected : [])
            }
            // Search is a round button beside the order one, the same glass; it opens into a field in place.
            if searching {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    TextField(L10n.text("Search Chapters"), text: $query)
                        .textFieldStyle(.plain).focused($searchFocused)
                        #if os(macOS)
                        .onExitCommand { closeSearch() }
                        #endif
                    Button { closeSearch() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel(L10n.text("Clear"))
                }
                .font(.callout)
                .padding(.horizontal, 11).frame(width: 230, height: 30)
                .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: Capsule())
                .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .leading)))
            } else {
                Button {
                    withAnimation(.smooth(duration: 0.3)) { searching = true }
                    searchFocused = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 30, height: 30)
                        .glassOrFill(.regular.interactive(), Color.primary.opacity(0.07), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("f", modifiers: .command)
                .help(L10n.text("Search Chapters"))
                .accessibilityLabel(L10n.text("Search Chapters"))
            }
            Spacer(minLength: 0)
        }
    }

    private func closeSearch() {
        query = ""
        withAnimation(.smooth(duration: 0.3)) { searching = false }
    }
}

/// One chapter in the grid: number, title, a lock for paid ones; the one last read filled with the accent.
private struct NovelChapterCell: View {
    let row: NovelChapterRow
    let numberWidth: CGFloat
    let isCurrent: Bool
    let isRead: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                // A chapter without a number (a notice, a foreword) starts where the numbers do.
                if numberWidth > 0, let number = row.number {
                    Text(number).font(.callout.monospacedDigit())
                        .foregroundStyle(isCurrent ? AnyShapeStyle(Brand.onAccent.opacity(0.75)) : AnyShapeStyle(.tertiary))
                        .frame(width: numberWidth, alignment: .leading)
                        .padding(.trailing, 12)
                }
                Text(ContentText.display(row.title)).font(.body.weight(isCurrent ? .semibold : .regular)).lineLimit(1)
                    .foregroundStyle(isCurrent ? AnyShapeStyle(Brand.onAccent) : AnyShapeStyle(Color.primary.opacity(isRead ? 0.5 : 0.92)))
                Spacer(minLength: 8)
                if row.isVip { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.tertiary) }
                if isCurrent { Image(systemName: "book.fill").font(.caption).foregroundStyle(Brand.onAccent) }
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isCurrent ? AnyShapeStyle(Brand.accent) : AnyShapeStyle(Color.primary.opacity(hovering ? 0.08 : 0)))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(row.title)
        .accessibilityLabel(isCurrent ? L10n.text("%@, last read", row.title) : row.title)
    }
}
#endif

#if os(tvOS)
/// Apple TV's book page chapters, under the hero as the Mac's: a glass pill with the count that turns the order around,
/// then the chapters in columns as glass rows, their numbers in a column of their own.
struct NovelChapterTVGrid: View {
    let chapters: [NovelChapter]
    /// The chapter last read.
    let current: Int?
    let open: (Int) -> Void

    @State private var sections: [NovelChapterSection] = []
    @State private var longestNumber = 0
    /// Kept for every book, as the video page keeps its episode order (#9397).
    @AppStorage("novelChaptersReversed") private var newestFirst = false
    /// Which hundred chapters show, in the order shown.
    @State private var block = 0

    /// Chapters a long book shows at a time. Every chapter a button made each Down weigh them all: 1.7 s a press with
    /// 1,757 chapters, against 0.27 s with 194 (the focus engine's occlusion checks, QA profile 12-22).
    private static let blockSize = 100
    private var count: Int { sections.reduce(0) { $0 + $1.rows.count } }
    private var blocks: Int { count > Self.blockSize * 3 / 2 ? (count + Self.blockSize - 1) / Self.blockSize : 1 }
    private var numberWidth: CGFloat {
        // Callout's digits are about 19 pt wide on the TV: at 15 a two-digit number broke onto two lines.
        longestNumber == 0 ? 0 : CGFloat(max(2, longestNumber)) * 21 + 6
    }
    private var shown: [NovelChapterSection] {
        newestFirst ? sections.reversed().map { var section = $0; section.rows.reverse(); return section } : sections
    }
    /// The chosen hundred of `shown`, each section cut to its part of them.
    private var visible: [NovelChapterSection] {
        let shown = shown
        guard blocks > 1 else { return shown }
        let lower = min(block, blocks - 1) * Self.blockSize, upper = lower + Self.blockSize
        var seen = 0
        return shown.compactMap { section in
            let start = seen
            seen += section.rows.count
            let from = max(lower - start, 0), to = min(upper - start, section.rows.count)
            guard from < to else { return nil }
            var part = section
            part.rows = Array(section.rows[from..<to])
            return part
        }
    }
    /// "1–100", or "1757–1658" newest first: the chapters' places in the book.
    private func blockTitle(_ index: Int) -> String {
        let first = index * Self.blockSize + 1, last = min((index + 1) * Self.blockSize, count)
        return newestFirst ? "\(count - first + 1)–\(count - last + 1)" : "\(first)–\(last)"
    }
    /// The hundred holding the chapter last read.
    private func blockOfCurrent() -> Int {
        guard let current, let place = shown.flatMap(\.rows).firstIndex(where: { $0.index == current }) else { return 0 }
        return place / Self.blockSize
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack {
                Button { withAnimation(.smooth) { newestFirst.toggle(); block = 0 } } label: {
                    HStack(spacing: 12) {
                        Image(systemName: newestFirst ? "arrow.down" : "arrow.up").contentTransition(.symbolEffect(.replace))
                        Text(L10n.text("Chapters"))
                        Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .glassPill()
                .accessibilityLabel(L10n.text("Reverse Order"))
                .accessibilityAddTraits(newestFirst ? .isSelected : [])
                Spacer()
            }
            // In line with the rows' own text, which a row insets by as much.
            .padding(.leading, 28)
            if blocks > 1 {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 14) {
                        ForEach(0..<blocks, id: \.self) { index in
                            Button { block = index } label: { Text(blockTitle(index)).monospacedDigit() }
                                .glassPill(selected: index == block)
                                .accessibilityAddTraits(index == block ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 12).padding(.leading, 28)
                }
                .scrollClipDisabled()
                .scrollIndicators(.hidden)
                .focusSection()
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 540), spacing: 24, alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(visible) { section in
                    Section {
                        ForEach(section.rows) { row in
                            Button { open(row.index) } label: { label(row) }
                                .glassRow()
                                .accessibilityLabel(row.index == current ? L10n.text("%@, last read", row.title) : row.title)
                        }
                    } header: {
                        if let title = section.title {
                            HStack(spacing: 16) {
                                Text(title).font(.headline).lineLimit(1)
                                Rectangle().fill(.primary.opacity(0.15)).frame(height: 1)
                            }
                            .foregroundStyle(.secondary)
                            .padding(.leading, 28).padding(.top, 30).padding(.bottom, 8)
                        }
                    }
                }
            }
        }
        .tvFocusSection()
        .task(id: chapters.count) {
            sections = NovelChapterNumbers.sections(chapters)
            longestNumber = NovelChapterNumbers.longestNumber(sections)
            block = blockOfCurrent()
        }
    }

    private func label(_ row: NovelChapterRow) -> some View {
        let isCurrent = row.index == current
        let isRead = current.map { row.index < $0 } ?? false
        return HStack(spacing: 0) {
            if numberWidth > 0, let number = row.number {
                Text(number).font(.callout.monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1)
                    .frame(width: numberWidth, alignment: .leading).padding(.trailing, 20)
            }
            Text(ContentText.display(row.title)).font(.callout.weight(isCurrent ? .bold : .regular)).lineLimit(1)
                .foregroundStyle(Color.primary.opacity(isRead && !isCurrent ? 0.5 : 1))
            Spacer(minLength: 16)
            if row.isVip { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.tertiary) }
            if isCurrent { Image(systemName: "book.fill").font(.caption).padding(.leading, 10) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif

/// Picks chapters to save for offline reading from the reader's toolbar. Nothing is selected on entry: the reader
/// ticks what it wants, or takes all at once. Chapters already on disk are marked and left alone.
struct NovelDownloadSheet: View {
    let model: NovelReaderModel
    let colors: NovelListColors
    let close: () -> Void

    @State private var selected: Set<Int> = []
    @State private var offline: Set<Int> = []
    /// Whether the saved-chapter scan has finished: Select All and Download wait for it, since `offline` is still
    /// empty until then and would count or tick chapters already on disk.
    @State private var offlineLoaded = false
    @State private var downloading = false
    /// Chapters settled and chapters being fetched, while a download runs.
    @State private var downloadProgress: (Int, Int)?

    @MainActor private var candidates: [NovelChapter] { model.displayChapters.filter { !$0.isVolume } }
    /// The chapters Select All can tick: the candidates not already on disk.
    @MainActor private var selectable: Set<Int> { Set(candidates.map(\.index)).subtracting(offline) }
    /// Whether every selectable chapter is ticked: the one button then offers Deselect All (#4247).
    @MainActor private var allSelected: Bool { !selectable.isEmpty && selected.isSuperset(of: selectable) }
    /// The ticked chapters not yet on disk: what the Download button counts and submits (#4247).
    @MainActor private var toDownload: Set<Int> { selected.intersection(selectable) }

    var body: some View {
        VStack(spacing: 0) {
            // Cancel at the top left, as the issue asked; the title stays centred over the sheet.
            HStack {
                Button(L10n.text("Cancel"), action: close)
                Spacer(minLength: 8)
            }
            .overlay { Text(L10n.text("Select Chapters to Download")).font(.headline) }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            if downloading, let downloadProgress, downloadProgress.1 > 0 {
                VStack(spacing: 4) {
                    ProgressView(value: Double(downloadProgress.0), total: Double(downloadProgress.1))
                    Text(L10n.text("Downloading… %@ of %@", "\(downloadProgress.0)", "\(downloadProgress.1)"))
                        .font(.caption).opacity(0.6)
                }
                .padding(.horizontal, 16).padding(.bottom, 8)
                .accessibilityElement(children: .combine)
            }
            List(candidates) { chapter in
                row(chapter)
                    #if !os(tvOS)
                    .listRowBackground(colors.background)
                    #endif
            }
            .listStyle(.plain)
            Divider()
            HStack(spacing: 12) {
                // One button toggles between Select All and Deselect All (#4247): the rows tick chapters too,
                // so two buttons for the same choice took room without adding anything.
                Button(L10n.text(allSelected ? "Deselect All" : "Select All")) {
                    selected = allSelected ? [] : selectable
                }
                .disabled(selectable.isEmpty || !offlineLoaded)
                .accessibilityIdentifier("novel.download.selectAll")
                Spacer(minLength: 8)
                Text(L10n.text("Offline: %lld", offline.count)).font(.caption).opacity(0.6)
                Button { download() } label: {
                    if downloading {
                        ProgressView().appControlSize(.small).tint(Brand.onAccent)
                    } else {
                        // The sheet's text colour is the reader's: on the prominent button's accent fill
                        // it can be the same darkness as the fill, so the label takes the on-accent colour.
                        Text(L10n.text("Download %lld Chapters", toDownload.count)).foregroundStyle(Brand.onAccent)
                    }
                }
                .disabled(downloading || toDownload.isEmpty || !offlineLoaded)
                .buttonStyle(.borderedProminent)
                .tint(Brand.accent)
            }
            .padding(16)
        }
        .background(colors.background)
        .foregroundStyle(colors.text)
        .task(id: candidates.count) { await loadOffline() }
    }

    /// Notes which chapters are on disk and drops them from the selection (#4247): the read is asynchronous, so
    /// Select All and Download wait for it (`offlineLoaded`), and a scan replaced by a newer one leaves the state
    /// to that one.
    @MainActor private func loadOffline() async {
        offlineLoaded = false
        let saved = await savedChapters()
        guard !Task.isCancelled else { return }
        offline = saved
        selected.formIntersection(selectable)
        offlineLoaded = true
    }

    @MainActor private func row(_ chapter: NovelChapter) -> some View {
        let saved = offline.contains(chapter.index)
        let picked = selected.contains(chapter.index)
        return Button {
            guard !saved else { return }
            if picked { selected.remove(chapter.index) } else { selected.insert(chapter.index) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: saved ? "checkmark.icloud" : (picked ? "checkmark.square.fill" : "square"))
                    .frame(width: 22)
                    .foregroundStyle(colors.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ContentText.display(chapter.title)).font(.callout).lineLimit(1)
                    if saved { Text(L10n.text("Already Offline")).font(.caption2).opacity(0.6) }
                }
                Spacer(minLength: 8)
            }
            .contentShape(Rectangle())
            .opacity(saved ? 0.6 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(chapter.title)
        .accessibilityValue(saved ? L10n.text("Already Offline") : (picked ? L10n.text("Selected") : ""))
    }

    @MainActor private func savedChapters() async -> Set<Int> {
        let book = model.book, chapters = candidates
        var saved: Set<Int> = []
        for chapter in chapters {
            if await NovelBooks.shared.hasContent(book, chapter) { saved.insert(chapter.index) }
        }
        return saved
    }

    @MainActor private func download() {
        let indexes = Array(toDownload).sorted()
        guard offlineLoaded, !downloading, !indexes.isEmpty else { return }
        downloading = true
        downloadProgress = (0, indexes.count)
        let book = model.book, chapters = model.displayChapters
        Task { @MainActor in
            await NovelStore.shared.trackDownload(name: book.name) { report in
                _ = await NovelBooks.shared.downloadChapters(book, chapters: chapters, indexes) { done, total in
                    downloadProgress = (done, total)
                    report(done, total)
                }
            }
            let saved = await savedChapters()
            offline = saved
            selected.formIntersection(selectable)
            downloading = false
            downloadProgress = nil
        }
    }
}

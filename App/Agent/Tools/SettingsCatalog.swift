import SwiftUI
import TVCore

/// One of the viewer's settings as the assistant sees it: the switch or picker on a Settings page, read and written
/// through the same key (and the same side effects) as that row, so the page shows the change at once.
@MainActor struct AgentSetting {
    enum Kind: String { case bool, number, choice, text }
    struct Choice { let value: JSONValue; let label: String }

    /// The id the tools use.
    let id: String
    /// The user-defaults key behind it, for the catalog's completeness test; nil when the store keeps it.
    let key: String?
    let title: () -> String
    /// The localization key of its title, so it is found by its name in every language the app speaks.
    var titleKey: String?
    /// The Settings page it is on.
    let page: () -> String
    let kind: Kind
    var choices: () -> [Choice] = { [] }
    var range: ClosedRange<Double>?
    /// More words people may search for it with.
    var keywords: [String] = []
    /// The Settings row `settings_open` scrolls to (a `SettingsSearchTarget` name).
    var anchor: String?
    /// A page of its own that `settings_open` pushes (the Danmaku page), instead of scrolling to a row.
    var subpage: (@MainActor () -> AnyView)?
    /// Whether this device and app show the row (the App Store build hides the danmaku rows until unlocked).
    var available: @MainActor (Store) -> Bool = { _ in true }
    let read: @MainActor (Store) -> JSONValue
    let write: @MainActor (Store, JSONValue) -> Void

    /// The label of `value` among the choices, or the value itself.
    func label(_ value: JSONValue) -> String {
        if kind == .bool, let on = AgentArguments.flag(value) { return on ? L10n.text("On") : L10n.text("Off") }
        return choices().first { Self.same($0.value, value) }?.label ?? (value.string ?? "")
    }

    static func same(_ a: JSONValue, _ b: JSONValue) -> Bool {
        if case .number(let x) = a, case .number(let y) = b { return abs(x - y) < 0.0001 }
        return a == b
    }

    /// `value` as this setting stores it, or why it can't be.
    func validate(_ value: JSONValue) throws -> JSONValue {
        switch kind {
        case .bool:
            guard let on = AgentArguments.flag(value) else { throw AgentToolError("`\(id)` is on or off: send true or false.") }
            return .bool(on)
        case .number:
            guard let number = value.string.flatMap(Double.init), number.isFinite else { throw AgentToolError("`\(id)` takes a number.") }
            if let range, !range.contains(number) {
                throw AgentToolError("`\(id)` must be between \(range.lowerBound) and \(range.upperBound).")
            }
            return .number(number)
        case .choice:
            let options = choices()
            if let match = options.first(where: { Self.same($0.value, value) }) { return match.value }
            // A choice also by its value as text ("1.5"), or its label in any case.
            let text = (value.string ?? "").trimmingCharacters(in: .whitespaces)
            if let number = Double(text), let match = options.first(where: { Self.same($0.value, .number(number)) }) { return match.value }
            if let match = options.first(where: { $0.value.string?.caseInsensitiveCompare(text) == .orderedSame
                || $0.label.caseInsensitiveCompare(text) == .orderedSame }) { return match.value }
            throw AgentToolError("`\(id)` must be one of: \(options.map { $0.value.string ?? "" }.joined(separator: ", ")).")
        case .text:
            guard case .string(let text) = value else { throw AgentToolError("`\(id)` takes text.") }
            guard text.count <= 4_000 else { throw AgentToolError("`\(id)` is too long.") }
            return .string(text)
        }
    }

    func json(_ store: Store, detailed: Bool) -> JSONValue {
        let value = read(store)
        var fields: [String: JSONValue?] = [
            "id": .str(id), "title": .str(title()), "page": .str(page()), "type": .str(kind.rawValue), "value": value,
        ]
        if kind == .choice {
            fields["value_label"] = .str(label(value))
            if detailed { fields["choices"] = .list(choices().map { .obj(["value": $0.value, "label": .str($0.label)]) }) }
            else { fields["choices"] = .list(choices().map(\.value)) }
        }
        if let range { fields["min"] = .number(range.lowerBound); fields["max"] = .number(range.upperBound) }
        return .obj(fields)
    }
}

/// A Settings page or link (not a value) the assistant can find and open.
@MainActor struct AgentSettingsLink {
    let id: String
    let title: () -> String
    let page: () -> String
    var keywords: [String] = []
    /// The row `settings_open` scrolls to.
    let anchor: String
    var available: @MainActor (Store) -> Bool = { _ in true }
}

/// Every setting the assistant may read and change. Each mirrors a row of App/SettingsView.swift (and its subpages),
/// with that row's key and side effects; `AgentSettingsCatalogTests` checks no Settings key is missing here.
@MainActor enum AgentSettingsCatalog {
    /// The store the tools work in, for the choices that depend on it (the launch page lists the sections shown).
    static weak var store: Store?

    // MARK: Building blocks

    private static func flag(_ id: String, _ key: String, _ title: String, page: @escaping () -> String, standard: Bool,
                             anchor: String? = nil, keywords: [String] = [], available: @escaping @MainActor (Store) -> Bool = { _ in true },
                             changed: (@MainActor (Store, Bool) -> Void)? = nil) -> AgentSetting {
        AgentSetting(id: id, key: key, title: { L10n.text(title) }, titleKey: title, page: page, kind: .bool, keywords: keywords, anchor: anchor,
                     available: available,
                     read: { _ in .bool(UserDefaults.standard.object(forKey: key) as? Bool ?? standard) },
                     write: { store, value in
                         let on = AgentArguments.flag(value) ?? standard
                         UserDefaults.standard.set(on, forKey: key)
                         changed?(store, on)
                     })
    }

    private static func numbers(_ id: String, _ key: String, _ title: String, page: @escaping () -> String, standard: Double,
                                choices: @escaping () -> [Double], normalize: @escaping (Double) -> Double = { $0 },
                                label: @escaping (Double) -> String = { Self.plain($0) },
                                anchor: String? = nil, keywords: [String] = [],
                                available: @escaping @MainActor (Store) -> Bool = { _ in true }) -> AgentSetting {
        AgentSetting(id: id, key: key, title: { L10n.text(title) }, titleKey: title, page: page, kind: .choice,
                     choices: { choices().map { AgentSetting.Choice(value: .number($0), label: label($0)) } },
                     keywords: keywords, anchor: anchor, available: available,
                     read: { _ in .number(normalize(UserDefaults.standard.object(forKey: key) as? Double ?? standard)) },
                     write: { _, value in if let number = value.string.flatMap(Double.init) { UserDefaults.standard.set(number, forKey: key) } })
    }

    private static func texts(_ id: String, _ key: String, _ title: String, page: @escaping () -> String, standard: String,
                              choices: @escaping () -> [(String, String)], anchor: String? = nil, keywords: [String] = [],
                              available: @escaping @MainActor (Store) -> Bool = { _ in true },
                              changed: (@MainActor (Store, String) -> Void)? = nil) -> AgentSetting {
        AgentSetting(id: id, key: key, title: { L10n.text(title) }, titleKey: title, page: page, kind: .choice,
                     choices: { choices().map { AgentSetting.Choice(value: .string($0.0), label: $0.1) } },
                     keywords: keywords, anchor: anchor, available: available,
                     read: { _ in .string(UserDefaults.standard.string(forKey: key) ?? standard) },
                     write: { store, value in
                         if let text = value.string {
                             UserDefaults.standard.set(text, forKey: key)
                             changed?(store, text)
                         }
                     })
    }

    private static func integers(_ id: String, _ key: String, _ title: String, page: @escaping () -> String, standard: Int,
                                 choices: @escaping () -> [(Int, String)], keywords: [String] = [],
                                 available: @escaping @MainActor (Store) -> Bool = { _ in true }) -> AgentSetting {
        AgentSetting(id: id, key: key, title: { L10n.text(title) }, titleKey: title, page: page, kind: .choice,
                     choices: { choices().map { AgentSetting.Choice(value: .number(Double($0.0)), label: $0.1) } },
                     keywords: keywords, available: available,
                     read: { _ in .number(Double(UserDefaults.standard.object(forKey: key) as? Int ?? standard)) },
                     write: { _, value in if let number = value.int { UserDefaults.standard.set(number, forKey: key) } })
    }

    static func plain(_ number: Double) -> String {
        number.rounded() == number ? String(Int(number)) : String(format: "%g", number)
    }

    private static func seconds(_ number: Double) -> String { L10n.text("%@ s", plain(number)) }

    private static var phone: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    private static func on(_ platforms: Set<String>) -> @MainActor (Store) -> Bool {
        let here = AppTools.platform == "iPadOS" ? "iOS" : AppTools.platform
        return { _ in platforms.contains(here) }
    }

    private static let extras: @MainActor (Store) -> Bool = { $0.extrasUnlocked }
    private static func extrasOn(_ platforms: Set<String>) -> @MainActor (Store) -> Bool {
        let platform = on(platforms)
        return { $0.extrasUnlocked && platform($0) }
    }

    // MARK: Pages

    private static let general = { L10n.text("Settings") }
    private static let playback = { L10n.text("Playback") }
    private static let picture = { L10n.text("Picture") }
    private static let gestures = { L10n.text("Gestures") }
    private static let controls = { L10n.text("Controls") }
    private static let playerButtons = { L10n.text("Player Buttons") }
    private static let videoPage = { L10n.text("Video Page") }
    private static let danmaku = { L10n.text("Danmaku") }
    private static let watchNow = { L10n.text("Show on Watch Now") }
    private static let following = { L10n.text("Following") }
    private static let privacy = { L10n.text("Privacy") }
    private static let subtitles = { L10n.text("Subtitles") }
    private static let loadingAnimation = { L10n.text("Loading Animation") }
    private static let tagStyle = { L10n.text("Video Tag Style") }

    // MARK: The settings

    static var settings: [AgentSetting] { cachedSettings }
    private static let cachedSettings: [AgentSetting] = build()

    private static func build() -> [AgentSetting] {
        var list: [AgentSetting] = []
        let mobile = on(["iOS"]), macOrTV = on(["macOS", "tvOS"]), notTV = on(["iOS", "macOS"])
        let danmakuPage: @MainActor () -> AnyView = { AnyView(DanmakuSettingsView()) }

        // General
        list.append(texts("appearance", "app.appearance", "Appearance", page: general, standard: "system",
                          choices: { [("system", L10n.text("System")), ("light", L10n.text("Light")), ("dark", L10n.text("Dark"))] },
                          anchor: "appearance", keywords: ["dark mode", "light mode", "深色", "浅色", "外观"], available: notTV))
        list.append(flag("hero_tint", HeroTintPreference.key, "Cover-Tinted Backgrounds", page: general,
                         standard: HeroTintPreference.standard, anchor: "heroTint",
                         keywords: ["cover", "background", "tint", "discover", "watch now", "沉浸色", "背景", "封面"], available: notTV))
        list.append(flag("home_hero_poster", HomeHeroPosterPreference.key, "Show Home Hero Poster", page: general,
                         standard: HomeHeroPosterPreference.standard, anchor: "homeHeroPoster",
                         keywords: ["home", "hero", "poster", "hide", "watch now", "主页", "大海报", "首页", "现在观看"]))
        #if os(tvOS)
        list.append(flag("top_shelf_carousel", TopShelfPublisher.carouselKey, "Discover Carousel on Apple TV Home Screen",
                         page: general, standard: false, anchor: "topShelfCarousel",
                         keywords: ["top shelf", "discover", "carousel", "主屏幕", "轮播", "海报"]))
        #endif
        list.append(texts("icon_style", IconStyle.key, "Icon Style", page: general, standard: IconStyle.kubai.rawValue,
                          choices: { IconStyle.allCases.map { ($0.rawValue, $0.title) } },
                          anchor: "iconStyle", keywords: ["icons", "kubai", "sf symbols", "图标", "图标样式"]))
        list.append(AgentSetting(
            id: "color_theme", key: "colorTheme", title: { L10n.text("Color Theme") }, titleKey: "Color Theme", page: general, kind: .choice,
            choices: { ColorTheme.choices.filter { $0 != .custom }.map { .init(value: .string($0.rawValue), label: $0.title) } },
            keywords: ["theme", "color", "accent", "主题", "配色"], anchor: "colorTheme",
            read: { _ in .string(ColorThemes.shared.current.rawValue) },
            write: { _, value in if let theme = value.string.flatMap(ColorTheme.init(rawValue:)) { ColorThemes.shared.choose(theme) } }))
        list.append(AgentSetting(
            id: "launch_page", key: nil, title: { L10n.text("Launch Page") }, titleKey: "Launch Page", page: general, kind: .choice,
            choices: {
                let hidden = store?.hiddenSections ?? []
                var choices = AppSection.launchChoices.filter { !hidden.contains($0) }.map { AgentSetting.Choice(value: .string(AgentNavigator.name($0)), label: $0.title) }
                choices.append(.init(value: .string(LastOpenedPage.value), label: L10n.text("Last Opened Page")))
                return choices
            }, keywords: ["start page", "startup", "启动页"], anchor: "launchPage",
            read: { store in .string(store.launchesOnLastPage ? LastOpenedPage.value : AgentNavigator.name(store.launchSection ?? .home)) },
            write: { store, value in
                if value.string == LastOpenedPage.value { store.launchOnLastPage() }
                else if let name = value.string, let section = AgentNavigator.section(named: name) { store.launchSection = section }
            }))
        list.append(flag("source_text_script", ContentText.key, "Show Source Text in the App's Script", page: general, standard: false,
                         anchor: "contentScript", keywords: ["simplified", "traditional", "script", "简体", "繁体", "繁體", "简繁", "转换"],
                         available: { _ in ContentText.offered }))
        list.append(flag("detail_description_script", DetailScript.key, "Detail Description Follows the App's Language", page: general, standard: false,
                         anchor: "detailScript", keywords: ["detail", "description", "synopsis", "overview", "simplified", "traditional", "script", "简介", "详情", "繁简", "转换"],
                         available: { _ in DetailScript.offered() }))
        // Wide covers for every source's lists (#4948); Apple TV has no row for it.
        list.append(texts("cover_shape", CoverShapePreference.key, "Cover Shape", page: general, standard: CoverShapePreference.automatic.rawValue,
                          choices: { CoverShapePreference.allCases.map { ($0.rawValue, $0.title()) } },
                          anchor: "coverShape", keywords: ["cover", "covers", "poster", "landscape", "wide", "封面", "封面形状", "横版", "海报"],
                          available: notTV))
        list.append(flag("full_poster_titles", PosterTitlePreference.key, "Show Full Poster Titles", page: general,
                         standard: PosterTitlePreference.standard, anchor: "fullPosterTitles",
                         keywords: ["poster", "title", "name", "full", "long", "海报", "片名", "完整", "标题"], available: notTV))
        list.append(texts("watch_now_hero_title", WatchNowHeroTitle.key, "Watch Now Hero Title", page: general, standard: WatchNowHeroTitle.logo.rawValue,
                          choices: { WatchNowHeroTitle.allCases.map { ($0.rawValue, $0.title()) } },
                          anchor: "watchNowHeroTitle", keywords: ["watch now", "hero", "title", "logo", "text", "剧名", "标题", "现在观看"],
                          available: notTV))
        list.append(flag("rating_background", RatingBackground.key, "Rating Background", page: general, standard: true, anchor: "ratingSources",
                         keywords: ["rating", "score", "background", "capsule", "评分", "背景", "胶囊"], available: notTV))
        list.append(flag("media_badges", MediaBadgeSetting.key, "Media Badges", page: general, standard: true, anchor: "mediaBadges",
                         keywords: ["badges", "4k", "hdr", "dolby vision", "atmos", "徽章", "媒体徽章"]))
        // The kinds turned off under it (#8169), as the page's switches keep them: a comma-separated list of kind names.
        list.append(AgentSetting(
            id: "hidden_media_badge_kinds", key: MediaBadgeSetting.hiddenKey, title: { L10n.text("Badge Kinds") }, titleKey: "Badge Kinds",
            page: general, kind: .text, keywords: ["badges", "resolution", "frame rate", "codec", "remux", "徽章", "帧率", "编码"],
            anchor: "mediaBadges",
            read: { _ in .list(MediaBadgeSetting.hidden(in: .standard).sorted { $0.rawValue < $1.rawValue }.map { JSONValue.string($0.rawValue) }) },
            write: { _, value in
                UserDefaults.standard.set(MediaBadgeSetting.text(MediaBadgeSetting.hidden(value.string ?? "")), forKey: MediaBadgeSetting.hiddenKey)
            }))
        #if os(macOS)
        list.append(flag("hold_to_quit", MacHoldToQuit.key, "Hold ⌘Q to Quit", page: general, standard: false,
                         keywords: ["quit", "command q", "cmd q", "退出", "长按"]))
        #endif
        #if os(tvOS)
        list.append(flag("back_stays_in_app", TVBack.staysInAppKey, "Back Stays in the App", page: general, standard: false,
                         anchor: "backStaysInApp", keywords: ["back", "exit", "返回", "退出"]))
        list.append(flag("press_back_twice_to_stop", TVBack.twiceToStopKey, "Press Back Twice to Stop", page: general, standard: false,
                         anchor: "backStaysInApp", keywords: ["back", "player", "stop", "返回", "误触"]))
        #endif
        #if os(iOS)
        list.append(flag("tab_bar_labels", PhoneTabs.labelsKey, "Tab Bar Labels", page: general, standard: true,
                         anchor: "tabBarLabels", available: { _ in phone }))
        list.append(flag("collapse_tab_bar", PhoneTabs.collapsesKey, "Collapse Tab Bar When Scrolling", page: general,
                         standard: true, anchor: "collapseTabBar", available: { _ in phone }))
        list.append(flag("expand_category_filters", CategoryFilterRows.key, "Expand Category Filters", page: general, standard: false,
                         anchor: "categoryFilterRows", keywords: ["filter", "filters", "category", "筛选", "分类筛选", "多级筛选"]))
        #endif
        list.append(flag("icloud_sync", CloudSync.enabledKey, "iCloud Sync", page: general, standard: true, anchor: "iCloudSync",
                         keywords: ["sync", "同步"], available: { $0.cloudSync != nil },
                         changed: { store, on in store.cloudSync?.setEnabled(on) }))
        list.append(flag("check_before_importing", SubscriptionImportCheck.key, "Check Before Importing", page: general, standard: false,
                         keywords: ["subscription", "sources", "订阅", "片源"], available: notTV))
        list.append(integers("update_subscriptions_on_launch", Store.autoUpdateIntervalKey, "Auto Update Subscriptions", page: general, standard: 0,
                         choices: { SubscriptionAutoUpdate.allCases.map { ($0.rawValue, $0.title) } },
                         keywords: ["subscription", "refresh", "订阅", "更新"], available: { $0.hasRefreshableSources }))

        // Watch Now
        for section in HomeSection.available {
            list.append(AgentSetting(
                id: "watch_now_" + section.rawValue.snakeCased, key: nil, title: { section.title },
                titleKey: ["upNext": "Up Next", "continueWatching": "Continue Watching", "pinnedSources": "Pinned Sources",
                           "recommendations": "Recommendations", "favorites": "Favorites", "liveTV": "Live TV",
                           "mangaFavorites": "Favorite Comics", "novelFavorites": "Favorite Novels",
                           "mangaRecent": "Recently Read Comics", "novelRecent": "Recently Read Novels"][section.rawValue], page: watchNow,
                kind: .bool, keywords: ["watch now", "home", "首页"], anchor: "watchNow",
                read: { store in .bool(store.watchNowLayout.shows(section.rawValue)) },
                write: { store, value in store.watchNowLayout.setShows(section.rawValue, AgentArguments.flag(value) ?? true) }))
        }
        list.append(flag("history_file_details", HistoryFileDetails.key, "Show File Size and Quality", page: watchNow,
                         standard: false, anchor: "watchNow"))
        #if !os(tvOS)
        list.append(flag("new_episode_alerts", FollowNotifications.alertsEnabledKey, "New Episode Alerts", page: following, standard: true,
                         anchor: "followAlerts", keywords: ["notification", "follow", "new episode", "通知", "追剧", "更新提醒"],
                         changed: { _, on in if on { FollowNotifications.requestAuthorizationIfNeeded() } }))
        list.append(flag("new_chapter_alerts", ShelfNotifications.alertsEnabledKey, "New Chapter Alerts", page: following, standard: false,
                         anchor: "followAlerts", keywords: ["notification", "new chapter", "novel", "comic", "通知", "追更", "章节"],
                         changed: { _, on in ShelfNotifications.changed(on) }))
        #endif

        // Playback
        list.append(flag("show_danmaku", DanmakuPreference.key, "Show Danmaku", page: playback, standard: true, anchor: "showDanmaku",
                         keywords: ["danmaku", "bullet comments", "弹幕"], available: extras))
        list.append(AgentSetting(
            id: "auto_play_next_episode", key: nil, title: { L10n.text("Auto-play next episode") }, titleKey: "Auto-play next episode", page: playback, kind: .bool,
            keywords: ["next episode", "autoplay", "连播", "自动播放"],
            read: { .bool($0.autoPlayNext) }, write: { store, value in store.autoPlayNext = AgentArguments.flag(value) ?? true }))
        list.append(AgentSetting(
            id: "auto_switch_source", key: nil, title: { L10n.text("Switch source automatically when playback fails") },
            titleKey: "Switch source automatically when playback fails", page: playback, kind: .bool,
            keywords: ["source", "fallback", "playback fails", "换源", "自动换源"],
            read: { .bool($0.autoSwitchSource) }, write: { store, value in store.autoSwitchSource = AgentArguments.flag(value) ?? false }))
        list.append(AgentSetting(
            id: "skip_intro_outro", key: nil, title: { L10n.text("Automatically skip intro and outro") }, titleKey: "Automatically skip intro and outro", page: playback,
            kind: .bool, keywords: ["intro", "outro", "opening", "片头", "片尾", "跳过"], anchor: "skipIntroOutro",
            read: { .bool(EpisodeSkipSettings.isAutomatic(defaults: $0.playbackDefaults)) },
            write: { store, value in EpisodeSkipSettings.setAutomatic(AgentArguments.flag(value) ?? false, defaults: store.playbackDefaults) }))
        #if !os(tvOS)
        list.append(flag("return_to_page_at_end", PlaybackEndReturn.key, "Return to Video Page at End", page: playback,
                         standard: PlaybackEndReturn.standard, anchor: "playback.returnsAtEnd",
                         keywords: ["end", "finish", "return", "detail", "page", "播完", "返回", "详情页"]))
        #endif
        list.append(flag("online_skip_markers", PlaybackSkipLookup.enabledKey, "Look Up Intro and Outro Times Online", page: playback,
                         standard: false, anchor: "skipIntroOutro", keywords: ["intro", "outro", "片头"]))
        list.append(flag("fingerprint_skip", FingerprintSkip.enabledKey, "Detect Repeated Intros and Outros", page: playback,
                         standard: false, anchor: "skipIntroOutro", keywords: ["intro", "outro", "detect", "fingerprint", "片头", "片尾", "识别"]))
        list.append(AgentSetting(
            id: "start_speed", key: PlaybackSpeed.key, title: { L10n.text("Start Speed") }, titleKey: "Start Speed", page: playback, kind: .choice,
            choices: { PlaybackSpeed.menuSpeeds().map { .init(value: .number(Double($0)), label: PlaybackSpeed.speedLabel($0)) } },
            // Its own row on the Mac; on iPhone and iPad it is on the Playback page.
            keywords: ["speed", "playback speed", "倍速", "速度"], anchor: AppTools.platform == "macOS" ? "startSpeed" : "playback",
            read: { _ in .number(Double(PlaybackSpeed.load())) },
            write: { _, value in if let speed = value.string.flatMap(Float.init) { PlaybackSpeed.save(speed) } }))
        list.append(texts("video_quality", QualityDefault.key, "Default Quality", page: playback, standard: QualityDefault.standard.rawValue,
                          choices: { QualityDefault.allCases.map { ($0.rawValue, $0.title) } },
                          anchor: AppTools.platform == "macOS" ? "videoQuality" : "playback",
                          keywords: ["quality", "original", "proxy", "清晰度", "画质", "原画", "代理"]))
        list.append(texts("baidu_quality", BaiduQuality.key, "Baidu Playback Quality", page: { L10n.text("Cloud Drive Accounts") }, standard: "",
                          choices: { [("", L10n.text("Automatic"))] + BaiduQuality.heights.map { ($0, $0 + "p") } },
                          anchor: "cloudDrive", keywords: ["baidu", "quality", "百度", "清晰度", "画质"]))
        list.append(flag("show_video_info", PlaybackInfo.key, "Show Video Info", page: playback, standard: false, anchor: "showVideoInfo",
                         keywords: ["codec", "resolution", "bitrate", "信息"]))
        list.append(numbers("video_info_hide_after", PlaybackInfoHide.key, "Hide Video Info After", page: playback, standard: 0,
                            choices: { [0] + PlaybackInfoHide.choices },
                            label: { $0 == 0 ? L10n.text("Never") : L10n.text("%g s", $0) },
                            anchor: AppTools.platform == "macOS" ? "playback.infoHideAfter" : "playback",
                            keywords: ["info", "hide", "timer", "信息", "隐藏"]))
        list.append(flag("show_network_speed", NetworkSpeedReadout.key, "Show Network Speed", page: playback, standard: false,
                         anchor: AppTools.platform == "macOS" ? "playback.networkSpeed" : "playback",
                         keywords: ["network", "speed", "bitrate", "download", "网速", "码率"]))
        list.append(flag("network_speed_always", NetworkSpeedReadout.alwaysKey, "Always Show", page: playback,
                         standard: NetworkSpeedReadout.alwaysStandard,
                         anchor: AppTools.platform == "macOS" ? "playback.networkSpeedAlways" : "playback",
                         keywords: ["network", "speed", "always", "hide", "网速", "始终显示", "自动隐藏"]))
        list.append(numbers("buffer_ahead_minutes", BufferAhead.key, "Buffer Ahead", page: playback, standard: 0,
                            choices: { BufferAhead.choices.map(Double.init) }, label: { BufferAhead.label(Int($0)) },
                            anchor: AppTools.platform == "macOS" ? "playback.bufferAhead" : "playback",
                            keywords: ["buffer", "cache", "preload", "seek", "stall", "缓冲", "预加载", "卡顿"]))
        list.append(numbers("buffer_storage_limit_gb", BufferAhead.capKey, "Buffer Storage Limit", page: playback, standard: 0,
                            choices: { BufferAhead.capChoices.map(Double.init) }, label: { BufferAhead.capLabel(Int($0)) },
                            anchor: AppTools.platform == "macOS" ? "playback.bufferCap" : "playback",
                            keywords: ["buffer", "cache", "limit", "cap", "storage", "disk", "缓存", "上限", "空间"]))
        // The Live TV rows: whether favorited live rooms show if they are on the air.
        list.append(flag("live_on_air_badges", LiveStatusProbe.enabledKey, "On-Air Badges", page: playback, standard: true,
                         anchor: AppTools.platform == "macOS" ? "playback.liveOnAirBadges" : "playback",
                         keywords: ["live", "on air", "off air", "badge", "favorites", "broadcasting", "直播", "开播", "未开播", "收藏"]))
        list.append(flag("live_play_last_channel", LastLiveChannel.resumeKey, "Play Last Channel", page: playback, standard: false,
                         anchor: AppTools.platform == "macOS" ? "playback.liveLastChannel" : "playback",
                         keywords: ["live", "last channel", "resume", "直播", "上次频道"]))
        list.append(flag("live_play_last_channel_quickly", LastLiveChannel.quickKey, "Start Without Waiting", page: playback, standard: false,
                         anchor: AppTools.platform == "macOS" ? "playback.liveLastChannel" : "playback",
                         keywords: ["live", "last channel", "slow playlist", "直播", "上次频道"]))
        list.append(flag("cache_next_episode", DownloadLibrary.cachesNextKey, "Cache the Next Episode Automatically", page: playback, standard: false,
                         anchor: "playback", keywords: ["cache", "download", "next episode", "offline", "缓存", "下载", "下一集"]))
        // The clock on the picture (Apple TV): off, with the controls, or always (#10915). Always Show Clock
        // from before the choice existed is kept in step either way it is changed.
        list.append(texts("player_clock", TVPlayerClock.Mode.key, "Player Clock", page: playback,
                          standard: TVPlayerClock.Mode.withControls.rawValue,
                          choices: { TVPlayerClock.Mode.allCases.map { ($0.rawValue, $0.title()) } }, anchor: "playback",
                          keywords: ["clock", "time", "off", "controls", "always", "时钟", "时间", "关闭", "控制列", "始终显示"],
                          available: on(["tvOS"]),
                          changed: { _, mode in
                              UserDefaults.standard.set(mode == TVPlayerClock.Mode.always.rawValue, forKey: TVPlayerClock.alwaysKey)
                          }))
        list.append(flag("always_show_clock", TVPlayerClock.alwaysKey, "Always Show Clock", page: playback, standard: false,
                         anchor: "playback", keywords: ["clock", "time", "always", "时钟", "时间", "始终显示"],
                         available: { _ in AppTools.platform == "tvOS" },
                         changed: { _, on in
                             let mode = TVPlayerClock.Mode(stored: UserDefaults.standard.string(forKey: TVPlayerClock.Mode.key), always: on)
                             if on || mode != .off {
                                 UserDefaults.standard.set((on ? TVPlayerClock.Mode.always : .withControls).rawValue,
                                                           forKey: TVPlayerClock.Mode.key)
                             }
                         }))
        list.append(texts("clock_position", TVPlayerClock.Corner.key, "Clock Position", page: playback, standard: TVPlayerClock.Corner.topRight.rawValue,
                          choices: { TVPlayerClock.Corner.allCases.map { ($0.rawValue, $0.title()) } }, anchor: "playback",
                          keywords: ["clock", "time", "corner", "position", "时钟", "时间", "位置"], available: on(["tvOS"])))
        list.append(flag("show_time_on_the_hour", PlayerHourlyClock.key, "Show Time on the Hour", page: playback, standard: false,
                         anchor: "playback", keywords: ["clock", "time", "hour", "整点", "时间", "报时"], available: on(["iOS", "tvOS"])))
        list.append(flag("data_saver", DataSaver.key, "Data Saver", page: playback, standard: false,
                         anchor: "playback.dataSaver", keywords: ["cellular", "mobile data", "traffic", "picture", "流量", "省流量", "蜂窝"], available: on(["iOS", "macOS"])))
        list.append(flag("remote_steps_episodes", RemoteEpisodeStep.key, "Up and Down Switch Episodes", page: playback, standard: false,
                         anchor: "playback", keywords: ["remote", "up", "down", "episode", "next", "previous", "遥控器", "上下键", "切集"],
                         available: on(["tvOS"])))
        // The remote's Select on a playing live channel (Apple TV).
        list.append(flag("live_select_opens_channels", LiveChannelZap.selectKey, "Select Opens the Channel List", page: playback, standard: true,
                         anchor: "playback", keywords: ["live", "remote", "select", "channel list", "直播", "遥控器", "确认键", "频道列表"],
                         available: { _ in AppTools.platform == "tvOS" }))
        list.append(flag("live_sort_lines", LiveLineRanking.sortsKey, "Sort Lines by Response Time", page: playback, standard: false,
                         anchor: AppTools.platform == "macOS" ? "playback.liveSortLines" : "playback",
                         keywords: ["live", "lines", "sort", "response", "speed", "直播", "线路", "排序", "响应"]))
        // Same-named channels of different playlists as one channel with all their lines (#5947).
        list.append(flag("live_merge_playlists", LiveLineIndex.enabledKey, "Merge Channels Across Playlists", page: playback, standard: false,
                         anchor: AppTools.platform == "macOS" ? "playback.liveMergePlaylists" : "playback",
                         keywords: ["live", "merge", "playlists", "lines", "backup", "直播", "合并", "线路", "播放列表", "备用"]))
        #if !os(tvOS)
        list.append(flag("mini_progress_bar", MiniProgress.key, "Mini Progress Bar", page: playback, standard: false, anchor: "playback",
                         keywords: ["progress", "bar", "line", "进度条", "迷你"], available: { _ in AppTools.platform != "macOS" }))
        list.append(flag("time_beside_seek_bar", TimeBesideBar.key, "Time Beside the Progress Bar", page: playback, standard: false, anchor: "playback",
                         keywords: ["progress", "bar", "time", "remaining", "进度条", "时间", "剩余"], available: { _ in AppTools.platform != "macOS" }))
        list.append(flag("show_finish_time", FinishTime.key, "Show Finish Time", page: playback, standard: false, anchor: "playback",
                         keywords: ["finish", "ends", "end time", "clock", "progress", "bar", "播完", "结束时间", "进度条", "时间"], available: { _ in AppTools.platform != "macOS" }))
        list.append(flag("skip_settings_button", PlayerButtons.skipKey, "Skip intro / outro", page: playback, standard: false,
                         anchor: AppTools.platform == "macOS" ? "playback.buttonSkip" : "playback",
                         keywords: ["intro", "outro", "skip", "button", "片头", "片尾", "按钮"]))
        list.append(flag("change_source_button", PlayerButtons.sourceKey, "Change Source", page: playback, standard: false, anchor: "playback",
                         keywords: ["source", "line", "switch", "button", "换源", "线路", "按钮"], available: { _ in AppTools.platform != "macOS" }))
        // The Fine Playback Speed row is on the Mac and iPhone/iPad pages only.
        list.append(flag("fine_playback_speed", PlaybackSpeed.fineControlKey, "Fine Playback Speed", page: playback, standard: false,
                         anchor: "playback",
                         keywords: ["speed", "fine", "0.1", "倍速", "精细"]))
        // The player's buttons on Liquid Glass or Classic (#3453), on the Mac and iPhone/iPad Playback pages.
        list.append(texts("player_controls_style", PlayerControlsStyle.key, "Controls Style", page: playback,
                          standard: PlayerControlsStyle.glass.rawValue,
                          choices: { PlayerControlsStyle.allCases.map { ($0.rawValue, $0.title) } },
                          anchor: AppTools.platform == "macOS" ? "playback.controlsStyle" : "playback",
                          keywords: ["controls", "buttons", "liquid glass", "classic", "控件", "按钮", "液态玻璃", "经典"]))
        #endif
        #if os(iOS)
        list.append(flag("audio_button", PlayerButtons.audioKey, "Audio", page: playback, standard: false, anchor: "playback",
                         keywords: ["audio", "track", "language", "button", "音轨", "音频", "按钮"]))
        list.append(flag("new_player_controls", NewPlayerControls.key, "New Player Controls (Beta)", page: playback, standard: NewPlayerControls.standard,
                         anchor: "playback",
                         keywords: ["new player", "uikit", "beta", "controls", "新播放器", "测试", "控件"]))
        #endif
        list.append(numbers("subtitle_search_time_limit", SubtitleSearchPolicy.timeLimitKey, "Search Time Limit", page: subtitles,
                            standard: SubtitleSearchPolicy.defaultTimeLimit, choices: { SubtitleSearchPolicy.timeLimits },
                            label: seconds, anchor: "subtitleSources", keywords: ["subtitles", "字幕"]))
        // Ad skipping and keeping the controls up steer playback on every platform, and each now has
        // a row on the Mac and Apple TV pages too, not only on iPhone and iPad.
        list.append(flag("skip_ads", AdSkip.key, "Skip Ad Segments", page: playback, standard: true,
                         anchor: AppTools.platform == "macOS" ? "playback.skipAds" : "playback",
                         keywords: ["ads", "advert", "广告"]))
        #if !os(tvOS) // Apple TV has no check windows (no WebKit).
        list.append(flag("show_cloudflare_checks", CloudflareCheckWindows.key, "Show Cloudflare Checks", page: playback, standard: true,
                         anchor: AppTools.platform == "macOS" ? "playback.cloudflareChecks" : "playback",
                         keywords: ["cloudflare", "captcha", "human check", "popup", "验证", "弹窗"]))
        #endif
        list.append(flag("hide_fast_lines", PlaybackLineFilter.hideFastKey, "Hide Fast Lines", page: playback, standard: false,
                         anchor: AppTools.platform == "macOS" ? "playback.hideFastLines" : "playback",
                         keywords: ["fast", "line", "lines", "hide", "original", "极速", "线路", "隐藏", "原画"]))
        list.append(texts("preferred_cloud_line", PreferredCloudLine.key, "Preferred Cloud Line", page: playback,
                          standard: PreferredCloudLine.standard.rawValue,
                          choices: { PreferredCloudLine.allCases.map { ($0.rawValue, $0.title) } },
                          anchor: AppTools.platform == "macOS" ? "playback.preferredCloudLine" : "playback",
                          keywords: ["cloud", "drive", "line", "preferred", "网盘", "线路", "首选"]))
        list.append(flag("keep_controls_visible", PlayerControlsVisibility.key, "Keep Controls Visible", page: controls,
                         standard: false, anchor: AppTools.platform == "macOS" ? "playback.keepControls" : "playback"))
        #if !os(tvOS)
        // The desktop player reads these three as well; Apple TV's transport bar does not.
        list.append(numbers("controls_hide_delay", PlayerControlsHideDelay.key, "Controls Hide After", page: controls,
                            standard: 0, choices: { [0] + PlayerControlsHideDelay.choices }, normalize: PlayerControlsHideDelay.normalized,
                            label: { $0 == 0 ? L10n.text("Default") : L10n.text("%g s", $0) },
                            anchor: AppTools.platform == "macOS" ? "playback.controlsHideDelay" : "playback",
                            keywords: ["controls", "hide", "delay", "timer", "控件", "隐藏"]))
        list.append(numbers("touch_and_hold_speed", SpeedBoost.key, "Touch and Hold Speed", page: gestures, standard: SpeedBoost.standard,
                            // The Mac's held arrow key has no Off (its page offers none), so neither does the assistant there.
                            choices: { (AppTools.platform == "macOS" ? [] : [SpeedBoost.off]) + SpeedBoost.startRates },
                            label: { $0 == SpeedBoost.off ? L10n.text("Off") : PlaybackSpeed.speedLabel(Float($0)) },
                            anchor: AppTools.platform == "macOS" ? "playback.holdSpeed" : "playback",
                            keywords: ["long press", "hold", "arrow", "长按", "倍速"]))
        list.append(numbers("skip_interval", SkipInterval.key, "Skip Interval", page: gestures, standard: SkipInterval.standard,
                            choices: { SkipInterval.choices }, label: seconds,
                            anchor: AppTools.platform == "macOS" ? "playback.skipInterval" : "playback",
                            keywords: ["seek", "skip", "快进", "快退"]))
        #endif
        #if os(iOS)
        list.append(flag("show_video_tags", PlaybackTags.key, "Show Video Tags", page: playback, standard: true, anchor: "playback"))
        list.append(flag("always_show_title_artwork", TitleArtwork.alwaysKey, "Always Show Title Artwork", page: playback, standard: false, anchor: "playback",
                         keywords: ["title", "artwork", "logo", "always", "艺术剧名", "剧名", "始终显示"]))
        list.append(flag("picture_in_picture", PictureInPicturePreference.key, "Picture in Picture", page: controls, standard: true,
                         anchor: "playback", keywords: ["pip", "画中画"]))
        #if os(iOS)
        var returnsFullScreen = flag("pip_return_full_screen", PictureInPicturePreference.returnsFullScreenKey, "Return to Full Screen", page: controls,
                                     standard: false, anchor: "playback", keywords: ["pip", "full screen", "画中画", "全屏", "返回"])
        // On Settings' Playback page, as the rows of `playbackPage` below are.
        returnsFullScreen.subpage = { AnyView(PlaybackSettingsView()) }
        list.append(returnsFullScreen)
        #endif
        list.append(texts("lock_button_side", LockButtonSide.key, "Lock Button", page: controls, standard: LockButtonSide.left.rawValue,
                          choices: { [("left", L10n.text("Left")), ("right", L10n.text("Right"))] }, anchor: "playback"))
        list.append(numbers("slide_seek_span", PictureSeek.spanKey, "Slide Seek Span", page: gestures, standard: PictureSeek.span,
                            choices: { PictureSeek.spanChoices }, normalize: PictureSeek.normalizedSpan,
                            label: { L10n.text("%lld min", Int($0 / 60)) }, anchor: "playback",
                            keywords: ["swipe", "seek", "span", "滑动", "快进", "快退", "步长"]))
        list.append(texts("double_tap", PictureDoubleTap.key, "Double-Tap", page: gestures, standard: PictureDoubleTap.standard().rawValue,
                          choices: {
                              [("playPause", L10n.text("Play/Pause")), ("seek", L10n.text("Seek"))]
                                  + (phone ? [("fullScreen", L10n.text("Full Screen"))] : []) + [("off", L10n.text("Off"))]
                          }, anchor: "playback", keywords: ["double tap", "seek", "full screen", "双击", "快进", "全屏"]))
        list.append(flag("play_sound_in_background", BackgroundSound.key, "Play Sound in Background", page: controls, standard: false,
                         anchor: "playback", keywords: ["background audio", "后台播放", "音频"]))
        #if os(iOS)
        list.append(flag("pause_when_locked", LockPause.key, "Pause When Locked", page: controls, standard: false,
                         anchor: "playback", keywords: ["lock", "lock screen", "pause", "锁屏", "锁定", "暂停"]))
        list.append(flag("pause_while_settings_open", "player.pauseOnSettings", "Pause While Settings Open", page: controls, standard: false,
                         anchor: "playback", keywords: ["settings panel", "pause", "设置面板", "暂停"]))
        list.append(flag("respect_silent_switch", SilentSwitch.key, "Respect Silent Switch", page: controls, standard: false,
                         anchor: "playback", keywords: ["silent switch", "ring silent", "mute", "静音开关", "静音"]))
        #endif
        list.append(flag("start_muted", PlayerStartMuted.key, "Start Muted", page: playback, standard: false, anchor: "playback",
                         keywords: ["mute", "muted", "silent", "sound off", "静音", "无声", "声音"]))
        // Dolby Vision 7 FEL composed in AetherEngine (Docs/dolby-vision-fel.md); only where the switch is offered.
        list.append(flag("full_dolby_vision_fel", DolbyVisionFEL.key, "Full Dolby Vision (FEL)", page: playback, standard: true,
                         anchor: AppTools.platform == "macOS" ? "playback.dolbyVisionFEL" : "playback",
                         keywords: ["dolby vision", "dv", "fel", "profile 7", "blu-ray", "杜比视界", "双层", "蓝光"],
                         available: { _ in DolbyVisionFEL.offered(aetherRuns: AetherEngineLoader.isAvailable) }))
        // TrueHD Atmos and DTS:X rendered with their heights (Docs/object-audio.md); only where the switch is offered.
        list.append(flag("lossless_atmos_dtsx", ObjectAudio.key, "Lossless Atmos & DTS:X", page: playback, standard: false,
                         anchor: AppTools.platform == "macOS" ? "playback.objectAudio" : "playback",
                         keywords: ["truehd", "atmos", "dts:x", "spatial audio", "passthrough", "全景声", "空间音频", "直通"],
                         available: { _ in ObjectAudio.offered(aetherRuns: AetherEngineLoader.isAvailable) }))
        // Surround as binaural stereo on headphones (Docs/object-audio.md).
        list.append(flag("surround_on_headphones", HeadphoneSurround.key, "Surround on Headphones", page: playback, standard: false,
                         anchor: AppTools.platform == "macOS" ? "playback.headphoneSurround" : "playback",
                         keywords: ["headphones", "binaural", "surround", "spatial audio", "耳机", "双耳渲染", "环绕声"],
                         available: { _ in AetherEngineLoader.isAvailable }))
        list.append(flag("airplay_button", PlayerButtons.airPlayKey, "AirPlay", page: playerButtons, standard: true, anchor: "playback",
                         keywords: ["button", "投屏", "按钮"]))
        list.append(flag("picture_size_button", PlayerButtons.pictureSizeKey, "Picture Size", page: playerButtons, standard: false,
                         anchor: "playback", keywords: ["button", "fill", "画面尺寸", "按钮"]))
        list.append(flag("picture_aspect_button", PlayerButtons.pictureAspectKey, "Picture Aspect Ratio", page: playerButtons, standard: false,
                         anchor: "playback", keywords: ["button", "aspect", "ratio", "画面比例", "比例", "按钮"]))
        list.append(flag("aspect_by_orientation", PictureAspect.byOrientationKey, "Aspect Ratio by Orientation", page: playback, standard: false,
                         anchor: AppTools.platform == "macOS" ? "playback.aspectByOrientation" : "playback", keywords: ["aspect", "ratio", "portrait", "landscape", "orientation", "画面比例", "横屏", "竖屏", "比例"]))
        list.append(flag("danmaku_button", PlayerButtons.danmakuKey, "Danmaku", page: playerButtons, standard: true, anchor: "playback",
                         keywords: ["button", "弹幕", "按钮"], available: extras))
        list.append(flag("subtitles_button", PlayerButtons.subtitlesKey, "Subtitles", page: playerButtons, standard: true, anchor: "playback",
                         keywords: ["button", "captions", "字幕", "按钮"]))
        list.append(flag("speed_button", PlayerButtons.speedKey, "Speed", page: playerButtons, standard: true, anchor: "playback",
                         keywords: ["button", "playback speed", "倍速", "按钮"]))
        list.append(flag("episodes_button", PlayerButtons.episodesKey, "Episodes", page: playerButtons, standard: true, anchor: "playback",
                         keywords: ["button", "episode list", "选集", "按钮"]))
        list.append(flag("rotate_button", PlayerButtons.rotateKey, "Rotate", page: playerButtons, standard: true, anchor: "playback",
                         keywords: ["button", "旋转", "按钮"], available: { _ in phone }))
        list.append(flag("save_frame_button", PlayerButtons.saveFrameKey, "Save Frame", page: playerButtons, standard: false,
                         anchor: "playback", keywords: ["screenshot", "button", "截图", "按钮"]))
        list.append(flag("favorite_button", PlayerButtons.favoriteKey, "Favorite", page: playerButtons, standard: false,
                         anchor: "playback", keywords: ["button", "heart", "live", "收藏", "按钮"]))
        list.append(flag("brightness_and_volume", PictureLevel.key, "Brightness and Volume", page: gestures, standard: true,
                         anchor: "playback", keywords: ["swipe", "brightness", "volume", "亮度", "音量"]))
        list.append(flag("slide_switches_episodes", PictureSlide.episodesKey, "Switch Episodes", page: gestures, standard: false,
                         anchor: "playback", keywords: ["swipe", "slide", "next episode", "short drama", "上滑", "滑动", "下一集", "短剧"]))
        list.append(flag("slide_right_switches_episodes", PictureSlide.rightEpisodesKey, "Brightness Left, Episodes Right", page: gestures, standard: false,
                         anchor: "playback", keywords: ["swipe", "slide", "next episode", "short drama", "brightness", "上滑", "下一集", "短剧", "亮度"]))
        list.append(flag("scrub_preview_thumbnails", ScrubPreview.thumbnailsKey, "Scrub Preview Thumbnails", page: gestures, standard: true,
                         anchor: "playback", keywords: ["scrub", "preview", "thumbnail", "seek", "预览", "缩略图", "进度"]))
        list.append(texts("full_screen_orientation", FullScreenOrientation.key, "Full Screen Orientation", page: playback,
                          standard: FullScreenOrientation.standard.rawValue,
                          choices: { FullScreenOrientation.allCases.map { ($0.rawValue, $0.title) } }, anchor: "playback",
                          keywords: ["portrait", "landscape", "rotate", "vertical", "全屏", "方向", "竖屏", "横屏"], available: { _ in phone }))
        list.append(flag("watch_page_full_screen", WatchPage.fullScreenKey, "Start in Full Screen", page: videoPage, standard: false,
                         anchor: "playback", available: { _ in phone || WatchPage.playsOnPad }))
        list.append(flag("downloads_portrait_playback", DownloadPortraitPlayback.key, "Portrait Playback for Offline Downloads",
                         page: playback, standard: false, anchor: "playback",
                         keywords: ["download", "offline", "portrait", "vertical", "离线", "缓存", "竖屏"], available: { _ in phone }))
        #endif
        // Every platform's video page (#6671): on by default on iPhone and iPad, off on the Mac and Apple TV.
        list.append(flag("watch_page_auto_play", PageAutoPlay.key, "Play Automatically", page: videoPage, standard: PageAutoPlay.standard,
                         anchor: "playback"))
        list.append(flag("watch_page_auto_play_series", PageAutoPlay.seriesKey, "Play Series Automatically", page: videoPage,
                         standard: PageAutoPlay.seriesStandard, anchor: "playback"))
        #if os(macOS)
        list.append(texts("player_window_size", MacPlayerWindowSize.key, "Default Window Size", page: playback,
                          standard: MacPlayerWindowSize.keep.rawValue, choices: { MacPlayerWindowSize.allCases.map { ($0.rawValue, $0.title) } },
                          anchor: "playerWindowSize"))
        #endif
        #if os(macOS) || os(tvOS)
        list.append(flag("cast_from_bilibili", BilibiliCastController.key, "Cast from the Bilibili App", page: playback, standard: true,
                         anchor: "bilibiliCast", keywords: ["cast", "投屏"], available: extrasOn(["macOS", "tvOS"]),
                         changed: { store, on in if on { BilibiliCastController.shared.start(store) } else { BilibiliCastController.shared.stop() } }))
        list.append(flag("play_from_other_devices", PlayOnController.key, "Play from Other Devices", page: playback, standard: true,
                         anchor: "playOn", keywords: ["play on", "airplay", "receive", "接收"], available: macOrTV,
                         changed: { store, on in if on { PlayOnController.shared.start(store) } else { PlayOnController.shared.stop() } }))
        #endif
        #if os(tvOS)
        list.append(flag("match_dynamic_range_hdr_only", DisplayModeRule.hdrOnlyKey, "Match Dynamic Range for HDR Only", page: playback,
                         standard: false, keywords: ["hdr", "sdr", "black screen", "frame rate", "黑屏", "动态范围"]))
        #endif

        // Picture
        list.append(flag("sharper_picture", VideoEnhancement.upscaleKey, "Sharper Picture", page: picture, standard: false,
                         anchor: "sharperPicture", keywords: ["upscale", "super resolution", "超分"],
                         available: { _ in VideoEnhancement.canUpscale }))
        list.append(flag("smooth_motion", VideoEnhancement.smoothKey, "Smooth Motion (60 fps)", page: picture, standard: false,
                         anchor: "smoothMotion", keywords: ["60fps", "frame", "补帧"], available: { _ in VideoEnhancement.canSmooth }))
        list.append(flag("sdr_to_hdr", VideoEnhancement.hdrKey, "SDR to HDR", page: picture, standard: false,
                         anchor: "sdrToHDR", keywords: ["hdr", "hlg", "highlights", "高动态"], available: { _ in VideoEnhancement.canConvertHDR }))
        list.append(texts("hdr_strength", HDRStrength.key, "HDR Strength", page: picture, standard: HDRStrength.standard.rawValue,
                          choices: { HDRStrength.allCases.map { ($0.rawValue, $0.title) } }, anchor: "sdrToHDR",
                          keywords: ["hdr", "strength", "brightness", "强度", "亮度"], available: { _ in VideoEnhancement.canConvertHDR }))

        // Privacy
        list.append(flag("send_error_reports", ErrorReports.key, "Send Error Reports", page: privacy, standard: true, anchor: "errorReports",
                         keywords: ["crash", "report", "崩溃"], changed: { _, on in if !on { ErrorReports.shared.discard() } }))
        list.append(flag("look_up_titles_on_tmdb", TMDBMatch.key, "Look Up Titles on TMDB", page: privacy, standard: true,
                         anchor: "tmdbLookup", keywords: ["tmdb", "poster", "metadata"]))
        list.append(flag("load_through_yingxia", MetadataProxy.key, "Load Pictures and Info Through Yingxia", page: privacy, standard: true,
                         anchor: "metadataProxy", keywords: ["proxy", "cloudflare", "douban", "poster", "代理"]))
        list.append(flag("keep_source_intro", TMDBMatch.introKey, "Keep the Source's Own Intro", page: privacy, standard: false,
                         anchor: "tmdbLookup", keywords: ["tmdb", "intro", "description", "简介"]))

        // Local Cache
        list.append(flag("enhance_low_bitrate_songs", MusicEnhancer.key, "Enhance Low-Bitrate Songs", page: { L10n.text("Local Cache") }, standard: false,
                         anchor: "enhanceSongs", keywords: ["music", "song", "mp3", "enhance", "音质", "增强"],
                         available: { _ in MusicEnhancer.isAvailable }, changed: { _, _ in MusicEnhancer.shared.settingChanged() }))

        // Loading Animation page (Settings › Playback › Loading Animation, in App/DotPatterns.swift): the style,
        // the dot pattern and how the video comes in. Each pattern's tuning numbers stay the page's own.
        var loadingSettings: [AgentSetting] = [
            texts("loading_style", LoadingStyle.key, "Style", page: loadingAnimation, standard: LoadingStyle.dots.rawValue,
                  choices: { LoadingStyle.allCases.map { ($0.rawValue, $0.title) } },
                  keywords: ["loading", "animation", "dots", "classic", "加载", "动画", "圆点"]),
            texts("loading_pattern", DotPattern.key, "Pattern", page: loadingAnimation, standard: DotPattern.standard.rawValue,
                  choices: { DotPattern.allCases.map { ($0.rawValue, $0.title) } },
                  keywords: ["loading", "pattern", "dots", "加载", "图案"]),
            texts("loading_reveal", DotReveal.key, "Reveal", page: loadingAnimation, standard: "",
                  choices: { [("", L10n.text("Matching Pattern"))] + DotReveal.allCases.map { ($0.rawValue, $0.title) }
                      + [(LoadingReveal.offValue, L10n.text("Off"))] },
                  keywords: ["loading", "reveal", "off", "加载", "显现", "出现方式", "关闭"]),
        ]
        for var setting in loadingSettings {
            setting.subpage = { AnyView(LoadingAnimationSettingsView()) }
            list.append(setting)
        }

        // Video Tag Style page (Settings › Playback › Video Tag Style, in App/PlaybackTagStyleView.swift): the
        // look and size of the tags over the seek bar, and which kinds show. The badge pack's address is left
        // alone, as addresses are. The look reads as the page shows it: a viewer who never picked one keeps
        // the badges (or the plain tags) their saved address implies.
        var tagSettings: [AgentSetting] = [
            AgentSetting(
                id: "tag_style", key: PlaybackTagStyle.lookKey, title: { L10n.text("Style") }, titleKey: "Style",
                page: tagStyle, kind: .choice,
                choices: { PlaybackTagStyle.Look.allCases.map { .init(value: .string($0.rawValue), label: $0.title) } },
                keywords: ["tags", "badges", "capsules", "标签", "徽章"],
                subpage: { AnyView(PlaybackTagStyleView()) },
                read: { _ in .string(PlaybackTagStyle.load().look.rawValue) },
                write: { _, value in
                    if let look = value.string { UserDefaults.standard.set(look, forKey: PlaybackTagStyle.lookKey) }
                }),
            texts("tag_size", PlaybackTagStyle.sizeKey, "Size", page: tagStyle,
                  standard: PlaybackTagStyle.Size.standard.rawValue,
                  choices: { PlaybackTagStyle.Size.allCases.map { ($0.rawValue, $0.title) } },
                  keywords: ["tags", "size", "标签", "大小"]),
            // The glass tile behind each badge (#6480): off draws the pack's pictures alone.
            AgentSetting(
                id: "tag_badge_background", key: PlaybackTagStyle.badgeBackgroundKey, title: { L10n.text("Badge Background") },
                titleKey: "Badge Background", page: tagStyle, kind: .bool,
                keywords: ["badges", "background", "glass", "transparent", "徽章", "背景", "气泡", "透明"],
                read: { _ in .bool(PlaybackTagStyle.load().badgeBackground) },
                write: { _, value in
                    UserDefaults.standard.set(AgentArguments.flag(value) ?? true, forKey: PlaybackTagStyle.badgeBackgroundKey)
                }),
        ]
        for kind in PlaybackTagStyle.Kind.allCases {
            tagSettings.append(AgentSetting(
                id: "tag_" + kind.rawValue.snakeCased, key: PlaybackTagStyle.hiddenKey, title: { kind.title },
                titleKey: ["decoding": "Hardware Decoding", "range": "Dynamic Range", "codec": "Video Format",
                           "resolution": "Resolution", "frameRate": "Frame Rate", "bitrate": "Bitrate",
                           "fileSize": "File Size"][kind.rawValue],
                page: tagStyle, kind: .bool, keywords: ["tags", "标签", kind.sample],
                read: { _ in .bool(!PlaybackTagStyle.load().hidden.contains(kind)) },
                write: { _, value in
                    var hidden = PlaybackTagStyle.load().hidden
                    if AgentArguments.flag(value) ?? true { hidden.remove(kind) } else { hidden.insert(kind) }
                    UserDefaults.standard.set(PlaybackTagStyle.text(hidden), forKey: PlaybackTagStyle.hiddenKey)
                }))
        }
        for var setting in tagSettings {
            if setting.subpage == nil { setting.subpage = { AnyView(PlaybackTagStyleView()) } }
            list.append(setting)
        }

        // Danmaku page
        var danmakuSettings: [AgentSetting] = []
        danmakuSettings.append(integers("danmaku_area", DanmakuArea.key, "Area", page: danmaku, standard: DanmakuArea.standard.rawValue,
                                        choices: { DanmakuArea.allCases.map { ($0.rawValue, $0.title) } }))
        // The choices include the stored value, as the menus do: a value the older slider left between
        // the standard choices stays listed, so it can be read back and set again.
        danmakuSettings.append(numbers("danmaku_text_size", DanmakuStyle.fontSizeKey, "Text Size", page: danmaku,
                                       standard: DanmakuStyle.standardFontSize,
                                       choices: { DanmakuStyle.fontSizes(including: UserDefaults.standard.object(forKey: DanmakuStyle.fontSizeKey) as? Double ?? DanmakuStyle.standardFontSize) },
                                       keywords: ["font", "字号"]))
        danmakuSettings.append(numbers("danmaku_opacity", DanmakuStyle.opacityKey, "Opacity", page: danmaku,
                                       standard: DanmakuStyle.standardOpacity,
                                       choices: { DanmakuStyle.opacities(including: UserDefaults.standard.object(forKey: DanmakuStyle.opacityKey) as? Double ?? DanmakuStyle.standardOpacity) },
                                       label: { "\(Int(($0 * 100).rounded()))%" }, keywords: ["transparency", "透明度"]))
        danmakuSettings.append(numbers("danmaku_speed", DanmakuStyle.speedKey, "Scroll Speed", page: danmaku, standard: DanmakuStyle.standardSpeed,
                                       choices: { DanmakuStyle.speeds(including: UserDefaults.standard.object(forKey: DanmakuStyle.speedKey) as? Double ?? DanmakuStyle.standardSpeed) },
                                       label: { PlaybackSpeed.speedLabel(Float($0)) }))
        let spacingTitles = ["Compact", "Standard", "Relaxed", "Wide"]
        danmakuSettings.append(numbers("danmaku_line_spacing", DanmakuStyle.spacingKey, "Line Spacing", page: danmaku,
                                       standard: DanmakuStyle.standardSpacing, choices: { DanmakuStyle.spacings },
                                       label: { value in
                                           DanmakuStyle.spacings.firstIndex(of: value).map { L10n.text(spacingTitles[min($0, spacingTitles.count - 1)]) } ?? plain(value)
                                       }))
        danmakuSettings.append(integers("danmaku_density", DanmakuDensity.key, "Density", page: danmaku, standard: DanmakuDensity.standard.rawValue,
                                        choices: { DanmakuDensity.allCases.map { ($0.rawValue, $0.title) } }))
        danmakuSettings.append(flag("danmaku_scrolling", DanmakuStyle.scrollKey, "Scrolling Comments", page: danmaku, standard: true))
        danmakuSettings.append(flag("danmaku_top", DanmakuStyle.topKey, "Top Comments", page: danmaku, standard: true))
        danmakuSettings.append(flag("danmaku_bottom", DanmakuStyle.bottomKey, "Bottom Comments", page: danmaku, standard: true))
        danmakuSettings.append(flag("danmaku_colors", DanmakuFilter.colorsKey, "Colored Comments", page: danmaku, standard: true))
        danmakuSettings.append(flag("danmaku_fancy", DanmakuFancy.key, "Fancy Comments", page: danmaku, standard: false))
        danmakuSettings.append(AgentSetting(
            id: "danmaku_blocked_words", key: DanmakuFilter.wordsKey, title: { L10n.text("Blocked Words") }, titleKey: "Blocked Words", page: danmaku, kind: .text,
            keywords: ["block", "filter", "屏蔽"],
            read: { _ in .list(DanmakuFilter.words(UserDefaults.standard.string(forKey: DanmakuFilter.wordsKey) ?? "").map { JSONValue.string($0) }) },
            write: { _, value in
                let words = (value.string ?? "").split(whereSeparator: { $0 == "\n" || $0 == "," }).map { $0.trimmingCharacters(in: .whitespaces) }
                UserDefaults.standard.set(DanmakuFilter.stored(words.filter { !$0.isEmpty }), forKey: DanmakuFilter.wordsKey)
            }))
        danmakuSettings.append(flag("danmaku_auto_match", DanmakuService.automaticKey, "Automatically match the current episode",
                                    page: danmaku, standard: true,
                                    changed: { _, _ in NotificationCenter.default.post(name: DanmakuService.changed, object: nil) }))
        danmakuSettings.append(flag("danmaku_viewers", ViewerDanmaku.enabledKey, "Comments from Yingxia Viewers", page: danmaku, standard: true))
        danmakuSettings.append(flag("danmaku_official_lookup", DanmakuService.officialLookupKey, "Find official episodes for dmku",
                                    page: danmaku, standard: true))
        #if os(iOS)
        // On iPhone and iPad these rows are on Settings' Playback and Privacy pages, not its main list.
        let playbackPage: Set<String> = ["preferred_cloud_line", "return_to_page_at_end", "show_danmaku", "online_skip_markers", "show_video_info", "show_video_tags", "skip_ads",
                                         "picture_in_picture", "keep_controls_visible", "lock_button_side", "touch_and_hold_speed",
                                         "skip_interval", "slide_seek_span", "double_tap", "brightness_and_volume", "slide_switches_episodes", "watch_page_auto_play",
                                         "watch_page_full_screen", "sharper_picture", "smooth_motion", "sdr_to_hdr",
                                         "play_sound_in_background", "live_sort_lines", "airplay_button", "picture_size_button", "picture_aspect_button", "aspect_by_orientation", "danmaku_button",
                                         "subtitles_button", "rotate_button", "save_frame_button", "skip_settings_button", "audio_button",
                                         "speed_button", "episodes_button", "change_source_button"]
        let privacyPage: Set<String> = ["send_error_reports", "look_up_titles_on_tmdb", "keep_source_intro"]
        for index in list.indices {
            if playbackPage.contains(list[index].id) { list[index].subpage = { AnyView(PlaybackSettingsView()) } }
            if privacyPage.contains(list[index].id) { list[index].subpage = { AnyView(PrivacySettingsView()) } }
            if list[index].id == "enhance_low_bitrate_songs" { list[index].subpage = { AnyView(CacheSettingsView()) } }
        }
        #endif
        for var setting in danmakuSettings {
            setting.subpage = danmakuPage
            setting.available = extras
            setting.keywords += ["danmaku", "弹幕"]
            list.append(setting)
        }
        return list
    }

    // MARK: Pages and links

    static var links: [AgentSettingsLink] {
        [
            AgentSettingsLink(id: "page_danmaku", title: { L10n.text("Danmaku Settings") }, page: playback,
                              keywords: ["danmaku", "弹幕"], anchor: "danmakuSettings", available: extras),
            AgentSettingsLink(id: "page_local_cache", title: { L10n.text("Local Cache") }, page: { L10n.text("Advanced") },
                              keywords: ["cache", "storage", "clear", "缓存"], anchor: "localCache"),
            AgentSettingsLink(id: "page_ai_models", title: { L10n.text("Downloaded Models") }, page: { L10n.text("Advanced") },
                              keywords: ["model", "download", "模型"], anchor: "aiModels"),
            AgentSettingsLink(id: "page_diagnostics", title: { L10n.text("Diagnostic Logs") }, page: { L10n.text("Advanced") },
                              keywords: ["log", "debug", "日志"], anchor: "diagnostics"),
            AgentSettingsLink(id: "page_jar_runtime", title: { L10n.text("JAR Runtime and Compatibility") }, page: { L10n.text("Advanced") },
                              keywords: ["jar", "python", "runtime"], anchor: "jarRuntime", available: extras),
            AgentSettingsLink(id: "page_watch_now", title: { L10n.text("Watch Now") }, page: general,
                              keywords: ["home", "首页"], anchor: "watchNow"),
            AgentSettingsLink(id: "page_launch_recommendation", title: { L10n.text("Recommendation Source") }, page: general,
                              keywords: ["launch", "startup", "watch now", "source", "启动", "推荐源"], anchor: "launchPage",
                              available: { $0.openingSection == .home && $0.subscription != nil }),
            AgentSettingsLink(id: "page_color_theme", title: { L10n.text("Color Theme") }, page: general,
                              keywords: ["theme", "主题"], anchor: "colorTheme"),
            AgentSettingsLink(id: "page_subtitle_sources", title: { L10n.text("Subtitles") }, page: playback,
                              keywords: ["subtitles", "字幕"], anchor: "subtitleSources"),
        ]
    }

    static func available(_ store: Store) -> [AgentSetting] { settings.filter { $0.available(store) } }

    static func setting(_ id: String, store: Store) throws -> AgentSetting {
        guard let setting = available(store).first(where: { $0.id == id }) else {
            throw AgentToolError("No setting has the id `\(id)` here. Use settings_search to find the id.")
        }
        return setting
    }

    /// The settings and pages that match `query`, best first, through the Settings page's own search.
    static func search(_ query: String, store: Store) -> [(setting: AgentSetting?, link: AgentSettingsLink?)] {
        let settings = available(store), links = self.links.filter { $0.available(store) }
        var items: [SettingsSearchItem<String>] = []
        for (order, setting) in settings.enumerated() {
            items.append(SettingsSearchItem(id: setting.id, title: setting.title(), section: setting.page(),
                                            keywords: words(setting), order: order))
        }
        for (order, link) in links.enumerated() {
            items.append(SettingsSearchItem(id: link.id, title: link.title(), section: link.page(), keywords: link.keywords,
                                            order: settings.count + order))
        }
        var found = SettingsSearchEngine.search(query: query, in: items)
        if found.isEmpty {
            // Run-together words (弹幕透明度) are one token to the engine: rank by how much of the query each one's
            // words cover instead.
            let text = query.lowercased().filter { !$0.isWhitespace }
            let scored = items.compactMap { item -> (SettingsSearchItem<String>, Int)? in
                let terms = Set(([item.title, item.section] + item.keywords).map { $0.lowercased().filter { !$0.isWhitespace } }).filter { $0.count >= 2 }
                let score = terms.filter { text.contains($0) }.reduce(0) { $0 + $1.count }
                return score > 0 ? (item, score) : nil
            }
            found = scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.order < $1.0.order }.map(\.0)
        }
        return found.map { item in (settings.first { $0.id == item.id }, links.first { $0.id == item.id }) }
    }

    /// What a setting is found by: its keywords, its choices' labels, and its title and page in every language.
    private static func words(_ setting: AgentSetting) -> [String] {
        var words = setting.keywords + setting.choices().map(\.label) + [setting.id.replacingOccurrences(of: "_", with: " ")]
        if let key = setting.titleKey { words += L10n.supportedLanguages.map { L10n.text(key, language: $0) } }
        return words
    }
}

private extension String {
    /// "continueWatching" as "continue_watching".
    var snakeCased: String {
        reduce(into: "") { result, character in
            if character.isUppercase { result += "_" + character.lowercased() } else { result.append(character) }
        }
    }
}

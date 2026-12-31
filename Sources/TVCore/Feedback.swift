import CryptoKit
import Foundation

/// Feedback written in Settings, posted as an issue on the app's public GitHub repository by the
/// error-report server (Services/error-reports, /v1/feedback). The server holds the GitHub token, so
/// nobody needs a GitHub account. The issue is public: the message, the app and system versions, the
/// device model and the app's language. The install's random ID goes to the server only, which keeps
/// it with the issue number, so the developer can find the same install's error reports.
public enum Feedback {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case bug, idea, other
        public var title: String {
            switch self {
            case .bug: L10n.text("Problem")
            case .idea: L10n.text("Suggestion")
            case .other: L10n.text("Other")
            }
        }
    }

    public struct Issue: Decodable, Equatable, Sendable {
        public let number: Int
        public let url: URL
        /// "pro" or "core": sent by a Pro member (paid) or a Core member (given Pro's feedback perks by the developer),
        /// so it is taken first and the server labels it so. Nil for everyone else, and from a server from before.
        public var tier: String?
        /// The issue's key, which only the app that sent it is given: Add Details proves with it that the issue is this
        /// app's own (`addDetails`). Nil from a server from before keys.
        public var key: String?
        public init(number: Int, url: URL, tier: String? = nil, key: String? = nil) {
            self.number = number; self.url = url; self.tier = tier; self.key = key
        }
    }

    public enum Failure: LocalizedError, Equatable {
        /// The server's caps, as its 429 names them: a minute's for this network, or the last 24 hours' for
        /// this install (`max` messages) or for everyone. `until` is when one more message fits.
        case tooFast
        case installLimit(max: Int, until: Date?)
        case everyoneLimit(until: Date?)
        /// A 429 that doesn't say which cap (a server from before it did).
        case tooMany
        /// The last 24 hours' pictures and videos from this install.
        case uploadLimit(until: Date?)
        /// Not a picture or a video, or one the system can't read.
        case unsupportedAttachment
        /// Larger than `Feedback.sizeLimit` takes.
        case attachmentTooLarge(Attachment.Kind)
        case failed
        public var errorDescription: String? {
            switch self {
            case .tooFast: L10n.text("You're sending feedback too quickly. Wait a minute and try again.")
            case .installLimit(let max, let until):
                until.map { L10n.text("You can send %lld messages in 24 hours and have sent them all. You can send another after %@.", max, Feedback.moment($0)) }
                    ?? L10n.text("You can send %lld messages in 24 hours and have sent them all. Please try again tomorrow.", max)
            case .everyoneLimit(let until):
                until.map { L10n.text("Today's feedback from everyone has reached its limit. You can send yours after %@.", Feedback.moment($0)) }
                    ?? L10n.text("Today's feedback from everyone has reached its limit. Please try again later.")
            case .tooMany: L10n.text("You've sent a lot of feedback. Please try again later.")
            case .uploadLimit(let until):
                until.map { L10n.text("You've uploaded a lot of pictures and videos today. You can send more after %@.", Feedback.moment($0)) }
                    ?? L10n.text("You've uploaded a lot of pictures and videos today. Please try again tomorrow.")
            case .unsupportedAttachment: L10n.text("This file can't be added. Choose a picture or a video.")
            case .attachmentTooLarge(let kind):
                L10n.text(kind == .video ? "Videos can be up to %@. Choose a shorter one." : "Pictures can be up to %@.",
                          ByteCountFormatter.string(fromByteCount: Feedback.sizeLimit(kind), countStyle: .binary))
            case .failed: L10n.text("Couldn't send feedback. Please try again later.")
            }
        }
    }

    /// Which cap refused a message, from the server's 429 body `{"limit", "max", "retryAfter"}` (seconds).
    static func refusal(_ data: Data, now: Date = Date()) -> Failure {
        struct Body: Decodable { let limit: String; let max: Int?; let retryAfter: Double? }
        guard let body = try? JSONDecoder().decode(Body.self, from: data) else { return .tooMany }
        let until = body.retryAfter.flatMap { $0.isFinite && $0 > 0 ? now.addingTimeInterval($0) : nil }
        switch body.limit {
        case "minute": return .tooFast
        case "install": return body.max.map { .installLimit(max: $0, until: until) } ?? .tooMany
        case "everyone": return .everyoneLimit(until: until)
        case "uploads": return .uploadLimit(until: until)
        default: return .tooMany
        }
    }

    /// A time later today, or a day and time.
    static func moment(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: L10n.locale)) : date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: L10n.locale))
    }

    /// Characters kept; the server cuts there too.
    public static let limit = 5000
    static let endpoint = URL(string: "https://yingxia-reports.getmegaportal.com/v1/feedback")!

    /// What goes with a message, as the issue shows it, so the page can say so before it is sent.
    public struct Details: Sendable {
        public let app, system, model, language: String
    }

    public static var details: Details {
        let system = switch ErrorReports.platform { case "tvos": "tvOS"; case "ios": "iOS"; default: "macOS" }
        return Details(app: "\(ErrorReports.bundleValue("CFBundleShortVersionString")) (\(ErrorReports.bundleValue("CFBundleVersion")))",
                       system: "\(system) \(ErrorReports.osVersion)", model: ErrorReports.model, language: L10n.resolvedLanguage())
    }

    /// UserDefaults key for whether Included Details is sent with feedback.
    public static let includeDetailsKey = "feedbackIncludeDetails"

    /// What the app was set up with and played lately, as text the page puts under the message for
    /// the viewer to edit or switch off before sending: the subscriptions (domain only, plus a
    /// public Telegram channel's handle, with why one last failed) and the latest playback history.
    public static func context(subscriptions: [SubscriptionEntry], errors: [String: String] = [:],
                               history: [PlaybackHistoryEntry], timeZone: TimeZone = .current) -> String {
        var lines = ["Subscriptions:"]
        if subscriptions.isEmpty { lines.append("- none") }
        for entry in subscriptions.prefix(contextItems) {
            let address = shareable(entry.address)
            lines.append("- " + (entry.name.isEmpty ? address : "\(entry.name): \(address)") + (entry.enabled ? "" : " (off)"))
            if let error = errors[entry.address] {
                let masked = entry.address.isEmpty ? error : error.replacingOccurrences(of: entry.address, with: address)
                lines.append("  - failed: " + Diagnostics.redact(masked).prefix(200))
            }
        }
        if subscriptions.count > contextItems { lines.append("- and \(subscriptions.count - contextItems) more") }
        lines += ["", "Recently played:"]
        if history.isEmpty { lines.append("- nothing") }
        let time = Date.ISO8601FormatStyle(dateSeparator: .dash, dateTimeSeparator: .space, timeZone: timeZone)
            .year().month().day().time(includingFractionalSeconds: false).timeZone(separator: .omitted)
        for entry in history.prefix(contextItems) {
            let item = entry.context
            let title = item.episodeName.isEmpty || item.episodeName == item.videoName ? item.videoName : "\(item.videoName) · \(item.episodeName)"
            let source = item.sourceName.isEmpty || item.sourceName == item.sourceKey ? item.sourceKey : "\(item.sourceName) (\(item.sourceKey))"
            let place = entry.duration > 0 ? "\(clock(entry.position)) / \(clock(entry.duration))" : clock(entry.position)
            lines.append("- \(title), \(source), \(place), \(entry.updatedAt.formatted(time))")
        }
        return lines.joined(separator: "\n")
    }

    static let contextItems = 5

    /// The subscription's origin (scheme, host and optional port) only: credentials, path, query and
    /// fragment stay off the public issue, because private subscriptions often carry tokens in the
    /// path or under arbitrary query names. Local and imported files keep only their file name.
    /// A public Telegram subscription keeps its channel handle as well: the handle is the public
    /// address of the channel, every recent play already names the channel it played from, and
    /// without it every Telegram subscription reads as the same bare `https://t.me`, which is no
    /// help with a Telegram bug (#2251). Invite links and private channels name no public handle,
    /// so their paths stay cut like every other address (see `TelegramSource.channel`).
    static func shareable(_ address: String) -> String {
        let components = URLComponents(string: address).flatMap { $0.scheme != nil ? $0 : nil }
            ?? (try? WebAddress.resolve(typed: address)).flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        guard var parts = components, let scheme = parts.scheme?.lowercased() else { return Diagnostics.redact(address) }
        if scheme == "file" || parts.host?.lowercased() == ImportedFiles.host {
            return "file: " + (parts.path.split(separator: "/").last.map(String.init) ?? "")
        }
        guard let host = parts.host, !host.isEmpty else { return Diagnostics.redact(address) }
        if let channel = parts.url.flatMap(TelegramSource.channel) { return "\(scheme)://\(host)/\(channel)" }
        parts.scheme = scheme
        parts.user = nil
        parts.password = nil
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        return parts.string ?? "\(scheme)://\(host)"
    }

    private static func clock(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// The message and, after a blank line, whatever is left of the context.
    public static func combined(_ message: String, context: String) -> String {
        let context = context.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return context.isEmpty ? message : message + "\n\n" + context
    }

    /// Uploads the attachments one after another, telling `progress` how far they have got together
    /// (0...1), then posts the message with them.
    public static func send(_ message: String, kind: Kind, attachments: [Attachment] = [], defaults: UserDefaults = .standard,
                            progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Issue {
        try await submit(message, kind: kind, attachments: attachments, defaults: defaults, progress: progress).issue
    }

    /// Whether this request opened an issue or was recognised as a previous message. The latter isn't proof that a
    /// draft's current kind and attachments were sent (the duplicate hash deliberately covers only normalized text).
    public struct Submission: Sendable {
        public let issue: Issue
        public let alreadySent: Bool
    }

    public static func submit(_ message: String, kind: Kind, attachments: [Attachment] = [], defaults: UserDefaults = .standard,
                              progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Submission {
        // An identical message sent again within minutes opens nothing new: it is the issue it already opened (#2322).
        if let existing = duplicate(of: message, defaults: defaults) {
            return Submission(issue: Issue(number: existing.number, url: existing.url, tier: existing.tier, key: existing.key), alreadySent: true)
        }
        #if DEBUG
        // Debug builds and simulators only send with `-qaFeedback <url>` (e.g. a local `wrangler dev`).
        guard let address = defaults.string(forKey: "qaFeedback").flatMap(URL.init(string:)) else { throw Failure.failed }
        #else
        let address = endpoint
        #endif
        var request = URLRequest(url: address, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let install = ErrorReports.shared.install
        let meter = UploadMeter(total: attachments.reduce(0) { $0 + $1.size }, report: progress)
        var uploaded: [String] = []
        for attachment in attachments {
            do {
                uploaded.append(try await upload(attachment, to: address, install: install) { meter.sending($0) })
            } catch where attachment.kind == .log && !(error is CancellationError) {
                // The log only helps: the message goes without it (a server from before uploads, too).
            }
            meter.finished(attachment.size)
        }
        request.httpBody = try JSONEncoder().encode(payload(message, kind: kind, install: install, attachments: uploaded))
        let (data, response) = try await URLSession.shared.data(for: ServerPass.signed(request))
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300:
            guard let issue = try? JSONDecoder().decode(Issue.self, from: data) else { throw Failure.failed }
            remember(issue, message: message, kind: kind, defaults: defaults)
            return Submission(issue: issue, alreadySent: false)
        case 429: throw refusal(data)
        default: throw Failure.failed
        }
    }

    struct Payload: Encodable {
        let install, platform, os, model, lang, app, build, kind, message: String
        /// The uploads' ids, in order; left out when there are none.
        var attachments: [String]?
    }

    static func payload(_ message: String, kind: Kind, install: String, attachments: [String] = []) -> Payload {
        Payload(install: install, platform: ErrorReports.platform, os: ErrorReports.osVersion, model: ErrorReports.model,
                lang: L10n.resolvedLanguage(), app: ErrorReports.bundleValue("CFBundleShortVersionString"),
                build: ErrorReports.bundleValue("CFBundleVersion"), kind: kind.rawValue,
                message: String(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit)),
                attachments: attachments.isEmpty ? nil : attachments)
    }

    // MARK: Your Feedback
    // The issues sent from this device, kept here (the server forgets the install's after 30 days), and
    // how each is doing on GitHub: asked from the server only while Send Feedback is open. The list itself
    // syncs through iCloud (`sentSyncValues`), so feedback sent on the phone shows on the Mac and the
    // other way round (#8895); an issue's key never leaves the device that sent it.

    public struct Sent: Codable, Equatable, Identifiable, Sendable {
        public let number: Int
        public let url: URL
        public let title: String
        public let kind: Kind
        public let date: Date
        /// A stable hash of the message as sent, so an identical message sent again is recognised (#2322).
        /// Nil in entries saved before hashes were kept.
        public var hash: String?
        /// How many replies the viewer has read, so newer ones can be marked.
        public var seen = 0
        /// "pro" or "core" (`Issue.tier`), as the server said when it was sent; `Status.tier` is newer when there is one.
        public var tier: String?
        /// `Issue.key`: Add Details shows only for issues that have one (sent from this version on).
        public var key: String?
        public var id: Int { number }
    }

    static let sentKey = "feedbackSent"
    /// Kept so the viewer can see everything sent from here before writing it again (#7173). Not
    /// more: the list lives in UserDefaults, which is small on Apple TV.
    static let sentLimit = 100
    /// How many are asked about at once; the server answers no more in one request.
    public static let checked = 10
    /// How many of the newest are asked about when Your Feedback opens: two requests, as when only
    /// 20 were kept. The server takes ten requests a minute from a network, error reports included,
    /// so older ones are asked about when the viewer opens one (`toCheck(opening:in:known:)`).
    public static let checkedAtOpen = 20
    /// The most asked about on opening, the older ones opened on this visit included.
    static let checkedAtMost = 30

    /// Newest first.
    public static func sent(defaults: UserDefaults = .standard) -> [Sent] {
        defaults.data(forKey: sentKey).flatMap { try? JSONDecoder().decode([Sent].self, from: $0) } ?? []
    }

    /// Told after the sent list changes here, so iCloud sync can carry it (`Store.setUpCloudSync`).
    nonisolated(unsafe) public static var onSentChange: (@Sendable () -> Void)?

    static func save(_ list: [Sent], defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(Array(list.prefix(sentLimit))) { defaults.set(data, forKey: sentKey) }
        onSentChange?()
    }

    /// Your Feedback as sync carries it, by issue number (#8895). The key stays on the device that sent
    /// the issue: it proves ownership to the server, so another device gets the record, its replies and
    /// its read state, but not Add Details.
    public static func sentSyncValues(defaults: UserDefaults = .standard) -> [String: Sent] {
        Dictionary(sent(defaults: defaults).map { item in
            var item = item
            item.key = nil
            return (String(item.number), item)
        }, uniquingKeysWith: { first, _ in first })
    }

    /// The merged list from the viewer's other devices, newest first and capped as a local list is. A
    /// key this device holds for an issue stays: the synced copy never carries one.
    public static func adoptSent(_ synced: [CloudSyncItem<Sent>], defaults: UserDefaults = .standard) {
        let keys = Dictionary(sent(defaults: defaults).compactMap { item in item.key.map { (item.number, $0) } },
                              uniquingKeysWith: { first, _ in first })
        let next = synced.map(\.value).sorted { ($0.date, $1.number) > ($1.date, $0.number) }.map { item in
            var item = item
            if item.key == nil { item.key = keys[item.number] }
            return item
        }
        guard next != sent(defaults: defaults) else { return }
        save(next, defaults: defaults)
    }

    static func remember(_ issue: Issue, message: String, kind: Kind, date: Date = Date(), defaults: UserDefaults) {
        let sent = Sent(number: issue.number, url: issue.url, title: title(message), kind: kind, date: date, hash: hash(message), tier: issue.tier,
                        key: issue.key)
        save([sent] + self.sent(defaults: defaults).filter { $0.number != issue.number }, defaults: defaults)
    }

    /// A stable hash of the message as sent. Normalised — trimmed, case-folded, runs of whitespace
    /// collapsed — so a retyped copy counts as the same message.
    public static func hash(_ message: String) -> String {
        let normalized = message.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return SHA256.hash(data: Data(normalized.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The issue an identical message already opened within `seconds`, if any (#2322).
    public static func duplicate(of message: String, within seconds: TimeInterval = 600, defaults: UserDefaults = .standard) -> Sent? {
        let hash = hash(message)
        return sent(defaults: defaults).first { $0.hash == hash && Date().timeIntervalSince($0.date) < seconds }
    }

    /// The viewer has read an issue's first `replies` replies.
    public static func markSeen(_ number: Int, replies: Int, defaults: UserDefaults = .standard) {
        var list = sent(defaults: defaults)
        guard let index = list.firstIndex(where: { $0.number == number }), list[index].seen != replies else { return }
        list[index].seen = replies
        save(list, defaults: defaults)
    }

    /// The message's first line, as the server titles the issue.
    static func title(_ message: String) -> String {
        let line = message.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return line.count > 80 ? String(line.prefix(79)).trimmingCharacters(in: .whitespaces) + "…" : line
    }

    /// An issue's state and the developer's replies, oldest first (Services/error-reports, /v1/feedback/replies).
    public struct Status: Decodable, Equatable, Sendable {
        /// Closed is done; declined is closed as not planned.
        public enum State: String, Decodable, Sendable { case open, closed, declined }
        public struct Reply: Decodable, Equatable, Hashable, Sendable {
            public let date: Date
            public let text: String
        }
        public let number: Int
        public let state: State
        public let replies: [Reply]
        /// "pro" or "core": has that label (a Pro or Core member's, taken first). Nil for neither, and from a server from before.
        public let tier: String?
        /// "fixed" or "adopted": the developer's label, also while the issue is still open (fixed for the next update).
        /// Nil for neither, and from a server from before.
        public var resolution: String? = nil
        /// What the sender added with Add Details, oldest first. Nil from a server from before.
        public var details: [Reply]? = nil

        /// Keep unread counts based on developer replies alone, but display both sides together.
        public var conversation: [(reply: Reply, fromSender: Bool)] {
            let developer = replies.map { (reply: $0, fromSender: false) }
            let sender = (details ?? []).map { (reply: $0, fromSender: true) }
            return (developer + sender).sorted { $0.reply.date < $1.reply.date }
        }
    }

    /// Your Feedback split by kind (#7173): Problems, Suggestions, then Other, each newest first,
    /// as the list is kept. Kinds with nothing sent are left out.
    public struct Group: Equatable, Identifiable, Sendable {
        public let kind: Kind
        public let items: [Sent]
        public var id: Kind { kind }
        /// How many have replies the viewer hasn't read.
        public func unread(_ statuses: [Int: Status]) -> Int {
            items.filter { (statuses[$0.number]?.replies.count ?? 0) > $0.seen }.count
        }
    }

    public static func grouped(_ list: [Sent]) -> [Group] {
        Kind.allCases.compactMap { kind in
            let items = list.filter { $0.kind == kind }
            return items.isEmpty ? nil : Group(kind: kind, items: items)
        }
    }

    /// What to ask about when the page opens, or after something was sent or added: the newest
    /// `checkedAtOpen`, then the older ones the viewer opened on this visit, newest first, up to
    /// `checkedAtMost`.
    public static func toCheck(_ list: [Sent], opened: Set<Int> = []) -> [Int] {
        let newest = list.prefix(checkedAtOpen).map(\.number)
        let older = list.dropFirst(checkedAtOpen).map(\.number).filter { opened.contains($0) }
        return Array((newest + older).prefix(checkedAtMost))
    }

    /// Opening one that hasn't been asked about (older than `checkedAtOpen`): it and the next ones
    /// of its kind that haven't been either, one request's worth, so the rows around it show how
    /// they are doing too. Nothing when it is already `known` or isn't in the list.
    public static func toCheck(opening number: Int, in list: [Sent], known: Set<Int>) -> [Int] {
        guard !known.contains(number), let item = list.first(where: { $0.number == number }) else { return [] }
        let sameKind = list.filter { $0.kind == item.kind }
        let after = sameKind.drop(while: { $0.number != number }).dropFirst().map(\.number).filter { !known.contains($0) }
        return Array(([number] + after).prefix(checked))
    }

    /// The issues' statuses by number, asked for `checked` at a time (the ones `toCheck` picks, so
    /// older feedback still shows how it is doing, #8618, #7173). Ones that are gone, or no longer
    /// feedback, are left out. A later batch failing keeps what the earlier ones answered.
    public static func statuses(of numbers: [Int], defaults: UserDefaults = .standard) async throws -> [Int: Status] {
        guard !numbers.isEmpty else { return [:] }
        #if DEBUG
        guard let base = defaults.string(forKey: "qaFeedback").flatMap(URL.init(string:)) else { throw Failure.failed }
        #else
        let base = endpoint
        #endif
        var found: [Int: Status] = [:]
        for start in stride(from: 0, to: numbers.count, by: checked) {
            do {
                let issues = numbers[start..<min(start + checked, numbers.count)].map(String.init).joined(separator: ",")
                let address = base.appending(path: "replies").appending(queryItems: [URLQueryItem(name: "issues", value: issues)])
                let (data, response) = try await URLSession.shared.data(for: ServerPass.signed(URLRequest(url: address, timeoutInterval: 20)))
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.failed }
                found.merge(try statuses(data)) { first, _ in first }
            } catch {
                if found.isEmpty { throw error }
                break
            }
        }
        return found
    }

    static func statuses(_ data: Data) throws -> [Int: Status] {
        struct Body: Decodable { let issues: [Status] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return Dictionary(try decoder.decode(Body.self, from: data).issues.map { ($0.number, $0) }) { first, _ in first }
    }

    // MARK: Add Details
    // The sender adds text, pictures and videos to an issue it sent (#7234, #6980, #8800): a comment on it, posted
    // by the server with the issue's key, which only this app was given. Attachments go up first, as a message's do.

    struct DetailsPayload: Encodable {
        let install, platform, app, build, key, message: String
        let issue: Int
        var attachments: [String]?
    }

    static func detailsPayload(_ message: String, issue: Int, key: String, install: String, attachments: [String] = []) -> DetailsPayload {
        DetailsPayload(install: install, platform: ErrorReports.platform, app: ErrorReports.bundleValue("CFBundleShortVersionString"),
                       build: ErrorReports.bundleValue("CFBundleVersion"), key: key,
                       message: String(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit)), issue: issue,
                       attachments: attachments.isEmpty ? nil : attachments)
    }

    /// Adds `message` and `pictures` to `sent`'s issue. Throws `Failure.failed` for an issue without a key.
    public static func addDetails(_ message: String, to sent: Sent, pictures: [Attachment] = [], defaults: UserDefaults = .standard,
                                  progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard let key = sent.key else { throw Failure.failed }
        #if DEBUG
        guard let base = defaults.string(forKey: "qaFeedback").flatMap(URL.init(string:)) else { throw Failure.failed }
        #else
        let base = endpoint
        #endif
        let install = ErrorReports.shared.install
        let meter = UploadMeter(total: pictures.reduce(0) { $0 + $1.size }, report: progress)
        var uploaded: [String] = []
        for picture in pictures {
            uploaded.append(try await upload(picture, to: base, install: install) { meter.sending($0) })
            meter.finished(picture.size)
        }
        var request = URLRequest(url: base.appending(path: "details"), timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(detailsPayload(message, issue: sent.number, key: key, install: install, attachments: uploaded))
        let (data, response) = try await URLSession.shared.data(for: ServerPass.signed(request))
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return
        case 429: throw refusal(data)
        default: throw Failure.failed
        }
    }

    /// A reply's markdown (links, bold, code) as text; lists and headings stay as written.
    public static func reply(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

import AVFoundation

/// The sound tracks of an MP4 or MOV that puts none of them in an alternate group, as a file with a Mandarin and a
/// Cantonese dub often does (#428). AVFoundation then has nothing to choose between: the asset has no audible
/// selection group, so the player shows no Audio choice, and it plays every enabled track at once. The player keeps
/// one playing and offers the others itself. A file that groups its tracks, and HLS, have a selection group:
/// AVFoundation plays one of them and the player offers its options.
public enum UngroupedAudio {
    public struct Choice: Identifiable, Equatable, Sendable {
        public let id: CMPersistentTrackID
        public let name: String
        /// Its language tag; nil when it has none. Kept so a picked dub is found again in the next episode (#2184).
        public let language: String?
        /// Its codec and channels, as "AAC 5.1"; nil when they can't be read. Shown after the name, not part of it,
        /// so a remembered pick still matches by name (#3557).
        public var format: String? = nil

        /// What the Audio menus show: the name, then the format, so a stereo and a surround track that have neither
        /// title nor language aren't just "Audio 1" and "Audio 2" (#3557).
        public var label: String { format.map { "\(name) · \($0)" } ?? name }
    }

    /// Leaves only one enabled sound track playing when the item plays more than one at once; true when it switched
    /// any off. Keeps `preferred` when it is among the enabled tracks, otherwise the first enabled track; never one of
    /// `unplayable` (`PlayableSound`) while one that decodes plays too: a TrueHD dub before an AAC one was all it kept.
    @MainActor @discardableResult public static func playOne(_ item: AVPlayerItem, keeping preferred: CMPersistentTrackID? = nil,
                                                             avoiding unplayable: Set<CMPersistentTrackID> = []) -> Bool {
        let playing = audio(item).filter(\.isEnabled)
        guard playing.count > 1 else { return false }
        let decodes = { (track: AVPlayerItemTrack) in track.assetTrack.map { !unplayable.contains($0.trackID) } ?? true }
        let kept = preferred.flatMap { id in playing.first { $0.assetTrack?.trackID == id && decodes($0) } }
            ?? playing.first(where: decodes) ?? playing.first
        for track in playing where track !== kept { track.isEnabled = false }
        return true
    }

    /// Plays the first track that decodes in place of the ones playing when none of those does; true when it switched.
    @MainActor @discardableResult public static func playDecodable(_ item: AVPlayerItem, avoiding unplayable: Set<CMPersistentTrackID>) -> Bool {
        guard !unplayable.isEmpty else { return false }
        let tracks = audio(item).compactMap { track in track.assetTrack.map { (enabled: track.isEnabled, id: $0.trackID) } }
        guard let index = PlayableSound.replacement(playing: tracks.map(\.enabled), decodes: tracks.map { !unplayable.contains($0.id) })
        else { return false }
        play(tracks[index].id, in: item)
        return true
    }

    /// The item's audio track IDs in order, so the player can detect when tracks populate or change after `.readyToPlay` (#1694).
    @MainActor public static func trackIDs(_ item: AVPlayerItem) -> [CMPersistentTrackID] {
        audio(item).compactMap { $0.assetTrack?.trackID }
    }

    /// Whether the item needs our own track picker instead of relying solely on the `.audible` selection group: true
    /// when there are multiple audio tracks and the selection group does not cover all of them (ungrouped dubs,
    /// separate alternate groups, or an ungrouped track alongside a grouped pair).
    static func needsPicker(trackCount: Int, audibleOptionCount: Int) -> Bool {
        trackCount > 1 && audibleOptionCount < trackCount
    }

    /// The sound tracks to choose between, in the file's order; empty when there is only one, or when the file's
    /// `.audible` selection group already covers every audio track.
    @MainActor public static func choices(_ item: AVPlayerItem) async -> [Choice] {
        let tracks = audio(item).compactMap(\.assetTrack)
        guard tracks.count > 1 else { return [] }
        let grouped = (try? await item.asset.loadMediaSelectionGroup(for: .audible))?.options.count ?? 0
        guard needsPicker(trackCount: tracks.count, audibleOptionCount: grouped) else { return [] }
        var titles: [String?] = [], languages: [String?] = [], formats: [String?] = []
        for track in tracks {
            let loaded = try? await track.load(.extendedLanguageTag, .languageCode, .commonMetadata, .formatDescriptions)
            languages.append(loaded?.0 ?? loaded?.1)
            let title = loaded?.2.first { $0.commonKey == .commonKeyTitle }
            titles.append(try? await title?.load(.stringValue))
            let audio = loaded?.3.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
            formats.append(audio.flatMap { TrackLabel.format(subType: $0.mFormatID, channels: Int($0.mChannelsPerFrame)) })
        }
        return zip(tracks, zip(names(titles: titles, languages: languages), zip(languages, formats))).map {
            Choice(id: $0.trackID, name: $1.0, language: $1.1.0, format: $1.1.1)
        }
    }

    /// The sound track playing now.
    @MainActor public static func playing(_ item: AVPlayerItem) -> CMPersistentTrackID? {
        audio(item).first(where: \.isEnabled)?.assetTrack?.trackID
    }

    /// Plays the sound track `id` in place of the one playing.
    @MainActor public static func play(_ id: CMPersistentTrackID, in item: AVPlayerItem) {
        let tracks = audio(item)
        guard tracks.contains(where: { $0.assetTrack?.trackID == id }) else { return }
        // The others go off first, so the two never play together.
        for track in tracks where track.assetTrack?.trackID != id { track.isEnabled = false }
        for track in tracks where track.assetTrack?.trackID == id { track.isEnabled = true }
    }

    /// Each track's title, else its language in the app's, else "Audio" and its number; a name two tracks share
    /// gets their numbers too.
    static func names(titles: [String?], languages: [String?], language: String? = nil) -> [String] {
        let locale = Locale(identifier: L10n.resolvedLanguage(language))
        let named = zip(titles, languages).map { title, code -> String? in
            if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
            guard let code, !code.isEmpty, code != "und" else { return nil }
            return locale.localizedString(forIdentifier: code)
        }
        return named.enumerated().map { index, name in
            guard let name else { return L10n.text("Audio", language: language) + " \(index + 1)" }
            return named.filter { $0 == name }.count > 1 ? "\(name) \(index + 1)" : name
        }
    }

    @MainActor private static func audio(_ item: AVPlayerItem) -> [AVPlayerItemTrack] {
        item.tracks.filter { $0.assetTrack?.mediaType == .audio }
    }
}

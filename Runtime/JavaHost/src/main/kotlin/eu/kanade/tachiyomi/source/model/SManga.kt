package eu.kanade.tachiyomi.source.model

import kotlinx.serialization.json.JsonObject

/**
 * Host implementation of the tachiyomix 1.6/1.7 manga model. The property set is the
 * union of both: keiyoushi extensions declare extensionLib 1.6 but already reference
 * the 1.7 fields (banner, genres, trackers, contentRating, readingMode, ...), so a
 * 1.6-only interface would fail to link them.
 */
@Suppress("PropertyName")
interface SManga {
    var url: String
    var title: String
    var altTitles: List<String>
    var thumbnail_url: String?
    var banner: String?
    var artist: String?
    var author: String?
    var status: Int
    var language: String?
    var originalLanguage: String?
    var contentRating: ContentRating?
    var rating: Rating?
    var description: String?

    @Deprecated("Provide SManga.genres instead")
    var genre: String?
    var genres: List<String>
    var externalLinks: List<ExternalLink>
    var extraInfo: List<ExtraInfo>
    var trackers: Map<Tracker, String>
    var stats: Stats
    var readingMode: ReadingMode?
    var update_strategy: UpdateStrategy
    var memo: JsonObject
    var initialized: Boolean

    class Rating(
        val score: Int,
        val votes: Int? = null,
    )

    class ExternalLink(
        val label: String,
        val url: String,
        val language: String? = null,
    )

    class ExtraInfo(
        val label: String,
        val value: String,
    )

    enum class Tracker {
        AniList,
        Bangumi,
        Comick,
        Hikka,
        Kitsu,
        MangaBaka,
        MangaUpdates,
        MyAnimeList,
        Shikimori,
        AnimePlanet,
        NovelUpdates,
    }

    data class Stats(
        val views: Long? = null,
        val likes: Long? = null,
        val followers: Long? = null,
    )

    enum class ContentRating {
        Everyone,
        Teen,
        Mature,
        Adults,
    }

    enum class ReadingMode {
        RightToLeft,
        LeftToRight,
        LongStrip,
    }

    companion object {
        const val UNKNOWN = 0
        const val ONGOING = 1
        const val COMPLETED = 2
        const val LICENSED = 3
        const val PUBLISHING_FINISHED = 4
        const val CANCELLED = 5
        const val ON_HIATUS = 6
        const val DROPPED = 7
        const val UPCOMING = 8

        fun create(): SManga = SMangaImpl()
    }
}

@Suppress("PropertyName", "DEPRECATION")
class SMangaImpl : SManga {
    override var url: String = ""
    override var title: String = ""
    override var altTitles: List<String> = emptyList()
    override var thumbnail_url: String? = null
    override var banner: String? = null
    override var artist: String? = null
    override var author: String? = null
    override var status: Int = SManga.UNKNOWN
    override var language: String? = null
    override var originalLanguage: String? = null
    override var contentRating: SManga.ContentRating? = null
    override var rating: SManga.Rating? = null
    override var description: String? = null

    // genre and genres are two spellings of the same data; keep them in sync so a
    // source writing the old comma-joined string is read back through the list.
    override var genres: List<String> = emptyList()
    override var genre: String?
        get() = genres.joinToString(", ").ifEmpty { null }
        set(value) {
            genres = value?.split(",")?.map { it.trim() }?.filter { it.isNotEmpty() } ?: emptyList()
        }

    override var externalLinks: List<SManga.ExternalLink> = emptyList()
    override var extraInfo: List<SManga.ExtraInfo> = emptyList()
    override var trackers: Map<SManga.Tracker, String> = emptyMap()
    override var stats: SManga.Stats = SManga.Stats()
    override var readingMode: SManga.ReadingMode? = null
    override var update_strategy: UpdateStrategy = UpdateStrategy.ALWAYS_UPDATE
    override var memo: JsonObject = JsonObject(emptyMap())
    override var initialized: Boolean = false
}

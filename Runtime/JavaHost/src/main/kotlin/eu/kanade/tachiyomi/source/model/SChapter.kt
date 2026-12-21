package eu.kanade.tachiyomi.source.model

import kotlinx.serialization.json.JsonObject
import kotlin.time.Instant

/** Host implementation of the tachiyomix 1.6/1.7 chapter model (union of both). */
@Suppress("PropertyName")
interface SChapter {
    var url: String
    var name: String
    var thumbnail: Thumbnail?
    var volume: String?

    @Deprecated("Provide SChapter.number instead")
    var chapter_number: Float
    var number: String?

    @Deprecated("Provide SChapter.scanlators instead")
    var scanlator: String?
    var scanlators: List<String>
    var date_upload: Long
    var language: String?
    var contentAccess: ContentAccess
    var note: String?
    var stats: Stats
    var hasMusic: Boolean
    var memo: JsonObject

    class Thumbnail(
        val url: String,
        val aspectRatio: Double = 1.0,
    )

    data class Stats(
        val views: Long? = null,
        val likes: Long? = null,
    )

    sealed interface ContentAccess {
        data object Open : ContentAccess
        data object Unlocked : ContentAccess
        data object Locked : ContentAccess
        data class Scheduled(val unlockAt: Instant) : ContentAccess
    }

    companion object {
        fun create(): SChapter = SChapterImpl()
    }
}

@Suppress("PropertyName", "DEPRECATION")
class SChapterImpl : SChapter {
    override var url: String = ""
    override var name: String = ""
    override var thumbnail: SChapter.Thumbnail? = null
    override var volume: String? = null

    // chapter_number (Float) and number (String) are two spellings of the same data.
    private var numberValue: String? = null
    override var number: String?
        get() = numberValue
        set(value) {
            numberValue = value
        }
    override var chapter_number: Float
        get() = numberValue?.toFloatOrNull() ?: -1f
        set(value) {
            numberValue = when {
                value < 0f -> null
                value % 1f == 0f -> value.toInt().toString()
                else -> value.toString()
            }
        }

    override var scanlators: List<String> = emptyList()
    override var scanlator: String?
        get() = scanlators.joinToString(", ").ifEmpty { null }
        set(value) {
            scanlators = value?.split(",")?.map { it.trim() }?.filter { it.isNotEmpty() } ?: emptyList()
        }

    override var date_upload: Long = 0L
    override var language: String? = null
    override var contentAccess: SChapter.ContentAccess = SChapter.ContentAccess.Open
    override var note: String? = null
    override var stats: SChapter.Stats = SChapter.Stats()
    override var hasMusic: Boolean = false
    override var memo: JsonObject = JsonObject(emptyMap())
}

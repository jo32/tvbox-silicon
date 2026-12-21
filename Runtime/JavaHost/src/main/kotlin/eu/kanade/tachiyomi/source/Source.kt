package eu.kanade.tachiyomi.source

import androidx.preference.PreferenceScreen
import eu.kanade.tachiyomi.source.model.FilterList
import eu.kanade.tachiyomi.source.model.MangasPage
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.model.SMangaUpdate

interface Source {
    val id: Long
    val name: String

    /** BCP 47 language tag; "mul" for multi-language, "und" for language-independent. */
    val language: String get() = "und"

    val supportsLatest: Boolean

    fun getFilterList(): FilterList = FilterList()

    suspend fun getPopularManga(page: Int): MangasPage

    suspend fun getLatestUpdates(page: Int): MangasPage

    suspend fun getSearchManga(page: Int, query: String, filters: FilterList): MangasPage

    suspend fun getMangaUpdate(
        manga: SManga,
        chapters: List<SChapter>,
        fetchDetails: Boolean,
        fetchChapters: Boolean,
    ): SMangaUpdate

    suspend fun getPageList(chapter: SChapter): List<Page>
}

interface CatalogueSource : Source {
    @Deprecated("Use the language API instead", ReplaceWith("language"))
    val lang: String

    @Suppress("DEPRECATION")
    override val language: String
        get() = when (lang) {
            "all" -> "mul"
            "other" -> "und"
            else -> lang
        }

    val supportsRelatedMangas: Boolean get() = false
    val disableRelatedMangasBySearch: Boolean get() = false
    val disableRelatedMangas: Boolean get() = false

    suspend fun fetchRelatedMangaList(manga: SManga): List<SManga> =
        throw UnsupportedOperationException("Unsupported!")
}

interface ConfigurableSource {
    fun setupPreferenceScreen(screen: PreferenceScreen)
}

interface SourceFactory {
    fun createSources(): List<Source>
}

/** A source that explicitly doesn't require traffic considerations (self-hosted). */
interface UnmeteredSource

interface ResolvableSource {
    fun isResolvable(url: String): Boolean

    suspend fun resolve(url: String): Resource

    sealed interface Resource {
        class Manga(
            val manga: SManga,
            val chapter: SChapter? = null,
        ) : Resource
    }
}

interface SourceMigrator {
    val version: Int
    val sourceId: Long
    val fromSourceIds: Set<Long> get() = emptySet()

    suspend fun migrate(entries: List<Entry>): List<SManga?>

    class Entry(val sourceId: Long, val manga: SManga)
}

interface SourceMigrators {
    operator fun invoke(): List<SourceMigrator>
}

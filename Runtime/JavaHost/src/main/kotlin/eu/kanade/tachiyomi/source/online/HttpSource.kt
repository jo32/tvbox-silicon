package eu.kanade.tachiyomi.source.online

import eu.kanade.tachiyomi.network.DEFAULT_USER_AGENT
import eu.kanade.tachiyomi.network.GET
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.source.CatalogueSource
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import okhttp3.Headers
import okhttp3.OkHttpClient
import okhttp3.Request
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.injectLazy
import java.net.URI
import java.security.MessageDigest

/**
 * A simple implementation for sources from a website.
 *
 * Two invisible contracts with KeiSource: [headers] must stay a `by lazy` delegate
 * (KeiSource reflectively replaces the `headers$delegate` field to swap in its own
 * headers), and the default [client] must be the host NetworkHelper client whose
 * interceptors KeiSource checks by class name.
 */
abstract class HttpSource : CatalogueSource {

    protected val network: NetworkHelper by Injekt.injectLazy()

    abstract val baseUrl: String

    open fun getHomeUrl(): String = baseUrl

    open val versionId: Int = 1

    /**
     * Generated from the first 64 bits of the MD5 of "sourcename/language/versionId"
     * (name lowercased), with the sign bit cleared.
     */
    @Suppress("DEPRECATION")
    override val id: Long by lazy { generateId(name, lang, versionId) }

    val headers: Headers by lazy { headersBuilder().build() }

    open val client: OkHttpClient
        get() = network.client

    protected open fun headersBuilder(): Headers.Builder =
        Headers.Builder().add("User-Agent", DEFAULT_USER_AGENT)

    override fun toString(): String = "$name (${language.uppercase()})"

    /** Only called when [Page.imageUrl] is null. */
    open suspend fun getImageUrl(page: Page): String =
        throw UnsupportedOperationException("getImageUrl is not implemented by $name")

    protected open fun imageRequest(page: Page): Request =
        GET(page.imageUrl ?: throw IllegalStateException("Page has no imageUrl"), headers)

    protected open suspend fun musicRequest(page: Page): Request =
        GET(page.musicKey ?: throw IllegalStateException("Page has no musicKey"), headers)

    fun SChapter.setUrlWithoutDomain(url: String) {
        this.url = getUrlWithoutDomain(url)
    }

    fun SManga.setUrlWithoutDomain(url: String) {
        this.url = getUrlWithoutDomain(url)
    }

    private fun getUrlWithoutDomain(orig: String): String =
        try {
            val uri = URI(orig)
            buildString {
                append(uri.rawPath ?: "")
                if (uri.rawQuery != null) append('?').append(uri.rawQuery)
                if (uri.rawFragment != null) append('#').append(uri.rawFragment)
            }
        } catch (error: Exception) {
            orig
        }

    open fun getMangaUrl(manga: SManga): String = baseUrl + manga.url

    open fun getChapterUrl(chapter: SChapter): String = baseUrl + chapter.url

    companion object {
        fun generateId(name: String, lang: String, versionId: Int): Long {
            val key = "${name.lowercase()}/$lang/$versionId"
            val bytes = MessageDigest.getInstance("MD5").digest(key.toByteArray(Charsets.UTF_8))
            var id = 0L
            for (i in 0 until 8) id = (id shl 8) or (bytes[i].toLong() and 0xFF)
            return id and Long.MAX_VALUE
        }
    }
}

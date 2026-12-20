package eu.kanade.tachiyomi

import eu.kanade.tachiyomi.source.model.SManga

/** Fixed host identity reported to extensions (used for User-Agent strings). */
object AppInfo {
    fun getVersionCode(): Int = 1

    fun getVersionName(): String = "1.0.0"

    /** No content-rating cap: the app filters at its own layer. */
    fun getMaxContentRating(): SManga.ContentRating = SManga.ContentRating.Adults
}

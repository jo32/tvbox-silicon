package tvbox.runtime

import android.app.Application
import android.content.SharedPreferences
import androidx.preference.CheckBoxPreference
import androidx.preference.EditTextPreference
import androidx.preference.ListPreference
import androidx.preference.MultiSelectListPreference
import androidx.preference.Preference
import androidx.preference.PreferenceGroup
import androidx.preference.PreferenceScreen
import androidx.preference.SeekBarPreference
import androidx.preference.SwitchPreferenceCompat
import androidx.preference.TwoStatePreference
import eu.kanade.tachiyomi.source.CatalogueSource
import eu.kanade.tachiyomi.source.ConfigurableSource
import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.SourceFactory
import eu.kanade.tachiyomi.source.model.Filter
import eu.kanade.tachiyomi.source.model.FilterList
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.model.SManga
import eu.kanade.tachiyomi.source.online.HttpSource
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.ResponseBody.Companion.toResponseBody
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.TimeoutException
import java.util.zip.ZipFile

/**
 * One Tachiyomi source of one extension archive, spoken to in the app's op protocol:
 * params.op is info / explore / search / details / pages / headers / preferences.
 * The extension is selected by ext = "<packageName>#<sourceId>"; ext = "" is the
 * install probe, whose info lists every source the archive creates.
 *
 * Filter and setting state crosses as strings (see filterJson/settingJson): a
 * select/sort/checkbox/tristate default is the chosen choice's value, a group's
 * default is a JSON array string of the selected child values, and search sends
 * the same strings back in info order.
 *
 * Errors are thrown, not returned: NativeProbe.failure / InProcessHost turn them
 * into the {"error": ..., "errorCode": ...} envelope, as for PluginSession.
 */
class TachiyomiSession(
    jar: File,
    private val loader: ClassLoader,
    private val context: Application,
    ext: String,
) : HostSession {

    private val packageName: String
    private val sources: List<Source>
    private val source: Source
    private val preferences: SharedPreferences
    private val probe: Boolean = ext.isBlank()

    init {
        // Extensions pull Application/NetworkHelper/Json through Injekt, some of
        // them while their source objects are being constructed.
        TachiyomiHost.register(context)
        val manifest = readManifest(jar)
        packageName = manifest.packageName
        sources = manifest.entryClasses.flatMap { entryClass ->
            val instance = loader.loadClass(entryClass).getDeclaredConstructor().newInstance()
            when (instance) {
                is SourceFactory -> instance.createSources()
                is Source -> listOf(instance)
                else -> throw IllegalStateException(
                    "$entryClass is neither a SourceFactory nor a Source (${instance.javaClass.name})",
                )
            }
        }
        if (sources.isEmpty()) throw IllegalStateException("Extension ${manifest.packageName} created no sources")
        source = selectSource(ext)
        preferences = context.getSharedPreferences("source_${source.id}", 0)
    }

    private fun selectSource(ext: String): Source {
        val wanted = ext.trim()
        if (wanted.isEmpty()) return sources.first()
        val idPart = wanted.substringAfterLast('#', wanted)
        idPart.toLongOrNull()?.let { id ->
            return sources.firstOrNull { it.id == id }
                ?: throw IllegalArgumentException(
                    "No source $id in $packageName; available: " +
                        sources.joinToString { "${it.id} (${it.name}/${langOf(it)})" },
                )
        }
        return sources.firstOrNull { langOf(it) == wanted || it.language == wanted }
            ?: throw IllegalArgumentException("No source for ext \"$ext\" in $packageName")
    }

    override fun request(params: JSONObject): String {
        if (params.optBoolean("_warm")) return "{}"
        val op = params.optString("op", "info")
        val timeoutMs = timeoutMs(params)
        return try {
            runBlocking { withTimeout(timeoutMs) { dispatch(op, params) } }
        } catch (error: TimeoutCancellationException) {
            throw TimeoutException("Tachiyomi source ${source.name} timed out after ${timeoutMs / 1000}s (op=$op)")
        }
    }

    private fun timeoutMs(params: JSONObject): Long {
        var limit = DEFAULT_TIMEOUT_MS
        val deadlineSeconds = params.optLong("_deadline", 0)
        if (deadlineSeconds > 0) limit = minOf(limit, deadlineSeconds * 1000)
        val stopAt = (params.opt("_stopAt") as? java.util.concurrent.atomic.AtomicLong)?.get() ?: 0L
        if (stopAt > 0) limit = minOf(limit, (stopAt - System.currentTimeMillis()).coerceAtLeast(1))
        return limit
    }

    private suspend fun dispatch(op: String, params: JSONObject): String = when (op) {
        "info" -> info(params)
        "explore" -> explore(params)
        "search" -> search(params)
        "details" -> details(params)
        "pages" -> pages(params)
        "headers" -> headers(params)
        "image" -> image(params)
        "preferences" -> preferences(params)
        else -> throw IllegalArgumentException("Unknown tachiyomi op \"$op\"")
    }

    // ---- ops ---------------------------------------------------------------

    private fun info(params: JSONObject): String {
        // ext="" is the install probe: list every source. A selected source
        // answers with its own Info only.
        return if (probe) {
            JSONObject().put("sources", JSONArray(sources.map { infoJson(it) })).toString()
        } else {
            infoJson(source).toString()
        }
    }

    private fun infoJson(target: Source): JSONObject {
        val json = JSONObject()
            .put("id", target.id.toString())
            .put("name", target.name)
            .put("lang", langOf(target))
            .put("baseUrl", (target as? HttpSource)?.baseUrl ?: "")
            .put("packageName", packageName)
            .put("supportsLatest", target.supportsLatest)
        val filters = JSONArray()
        runCatching { target.getFilterList() }.getOrDefault(FilterList())
            .forEach { filter -> filterJson(filter)?.let { filters.put(it) } }
        json.put("filters", filters)
        json.put("settings", runCatching { settingsJson(target) }.getOrDefault(JSONArray()))
        return json
    }

    private suspend fun explore(params: JSONObject): String {
        val page = params.optInt("page", 1).coerceAtLeast(1)
        val result = when (params.optString("kind", "popular")) {
            "latest" -> source.getLatestUpdates(page)
            else -> source.getPopularManga(page)
        }
        return mangasJson(result.mangas, result.hasNextPage)
    }

    private suspend fun search(params: JSONObject): String {
        val page = params.optInt("page", 1).coerceAtLeast(1)
        val query = params.optString("query", "")
        val filters = source.getFilterList()
        val states = parseStateArray(params.opt("filters"))
        // States line up with the filters info reported (header/separator dropped).
        val visible = filters.filter { it !is Filter.Header && it !is Filter.Separator }
        visible.forEachIndexed { index, filter ->
            states.getOrNull(index)?.let { applyFilterState(filter, it) }
        }
        val result = source.getSearchManga(page, query, filters)
        return mangasJson(result.mangas, result.hasNextPage)
    }

    private fun mangasJson(mangas: List<SManga>, hasNext: Boolean): String {
        val comics = JSONArray()
        for (manga in mangas) {
            val comic = JSONObject()
                .put("id", manga.url)
                .put("url", manga.url)
                .put("title", manga.title)
                .put("cover", manga.thumbnail_url ?: "")
            manga.author?.takeIf { it.isNotBlank() }?.let { comic.put("subtitle", it) }
            manga.description?.takeIf { it.isNotBlank() }?.let { comic.put("description", it) }
            memoString(manga.memo)?.let { comic.put("memo", it) }
            comics.put(comic)
        }
        return JSONObject().put("comics", comics).put("hasNext", hasNext).toString()
    }

    private suspend fun details(params: JSONObject): String {
        val manga = SManga.create().apply {
            url = params.optString("url", params.optString("id", ""))
            title = params.optString("title", "")
            memo = parseMemo(params.optString("memo", ""))
        }
        val update = source.getMangaUpdate(manga, emptyList(), fetchDetails = true, fetchChapters = true)
        val updated = update.manga()
        val chapters = update.chapters()
        val comic = JSONObject()
            .put("id", updated.url)
            .put("url", updated.url)
            .put("title", updated.title)
            .put("cover", updated.thumbnail_url ?: "")
        memoString(updated.memo)?.let { comic.put("memo", it) }
        updated.author?.takeIf { it.isNotBlank() }?.let { comic.put("subtitle", it) }
        val chapterArray = JSONArray()
        for (chapter in chapters) {
            val item = JSONObject()
                .put("id", chapter.url)
                .put("url", chapter.url)
                .put("name", chapter.name)
                .put("number", chapterNumber(chapter))
                .put("date", chapter.date_upload)
                .put("scanlator", chapter.scanlators.joinToString(", "))
            memoString(chapter.memo)?.let { item.put("memo", it) }
            chapterArray.put(item)
        }
        val json = JSONObject()
            .put("comic", comic)
            .put("description", updated.description ?: "")
            .put("author", updated.author ?: "")
            .put("artist", updated.artist ?: "")
            .put("status", statusName(updated.status))
            .put("genre", JSONArray(updated.genres))
            .put("cover", updated.thumbnail_url ?: "")
            .put("chapters", chapterArray)
        (source as? HttpSource)?.let { json.put("url", it.getMangaUrl(updated)) }
        return json.toString()
    }

    private suspend fun pages(params: JSONObject): String {
        val chapter = SChapter.create().apply {
            url = params.optString("chapterUrl", params.optString("url", params.optString("id", "")))
            memo = parseMemo(params.optString("chapterMemo", params.optString("memo", "")))
        }
        val pageList = source.getPageList(chapter)
        val array = JSONArray()
        for (page in pageList) {
            var imageUrl = page.imageUrl ?: ""
            val http = source as? HttpSource
            if (imageUrl.isBlank() && http != null) {
                // An unresolved page keeps an empty imageUrl instead of failing the chapter.
                imageUrl = runCatching { http.getImageUrl(page) }.getOrDefault("")
                if (imageUrl.isNotBlank()) page.imageUrl = imageUrl
            }
            array.put(JSONObject().put("url", page.url).put("imageUrl", imageUrl))
        }
        return JSONObject().put("pages", array).toString()
    }

    private fun headers(params: JSONObject): String {
        val url = params.optString("url", "")
        val merged = LinkedHashMap<String, String>()
        val http = source as? HttpSource
        if (http != null) {
            for ((name, value) in http.headers) merged[name] = value
            if (url.isNotBlank()) {
                // imageRequest is protected; sources override it to sign image URLs
                // or add per-image headers, so ask it through reflection.
                runCatching { for ((name, value) in imageRequest(http, url).headers) merged[name] = value }
            }
            if (merged.keys.none { it.equals("Referer", ignoreCase = true) }) {
                merged["Referer"] = http.baseUrl.trimEnd('/') + "/"
            }
        }
        val json = JSONObject()
        for ((name, value) in merged) json.put(name, value)
        return JSONObject().put("headers", json).put("handlesImages", http != null && pageInterceptors(http).isNotEmpty()).toString()
    }

    private fun imageRequest(http: HttpSource, url: String): okhttp3.Request {
        val method = findMethod(http.javaClass, "imageRequest", Page::class.java)
        method.isAccessible = true
        return method.invoke(http, Page(url = url, imageUrl = url)) as okhttp3.Request
    }

    /**
     * What the extension itself added to its client: it may decrypt a page or put its strips back in order. The app
     * loads pages with its own network, so these never ran and such a page stayed scrambled (#9668). The host's own
     * interceptors are left out, and so are rate limits: they are for the site, which answered already.
     */
    private fun pageInterceptors(http: HttpSource): List<okhttp3.Interceptor> =
        http.client.interceptors.filter {
            it.javaClass.classLoader !== TachiyomiSession::class.java.classLoader &&
                !it.javaClass.name.startsWith("okhttp3.") && !it.javaClass.name.contains("RateLimit", ignoreCase = true)
        }

    /** Hands a page the app loaded (`file`) to the extension's interceptors as the site's answer. */
    private fun image(params: JSONObject): String {
        val unchanged = JSONObject().put("changed", false).toString()
        val http = source as? HttpSource ?: return unchanged
        val interceptors = pageInterceptors(http)
        if (interceptors.isEmpty()) return unchanged
        val file = File(params.getString("file"))
        val bytes = file.readBytes()
        val type = params.optString("type").toMediaTypeOrNull()
        // It never connects: without TLS there is no trust store to load for each page.
        val client = okhttp3.OkHttpClient.Builder().connectionSpecs(listOf(okhttp3.ConnectionSpec.CLEARTEXT)).apply {
            interceptors.forEach(::addInterceptor)
            addInterceptor { chain ->
                okhttp3.Response.Builder().request(chain.request()).protocol(okhttp3.Protocol.HTTP_1_1).code(200).message("OK")
                    .apply { if (type != null) header("Content-Type", type.toString()) }
                    .body(bytes.toResponseBody(type)).build()
            }
        }.build()
        val output = android.graphics.PageDrawing.during(bytes, params.optInt("width"), params.optInt("height")) {
            client.newCall(imageRequest(http, params.getString("url"))).execute().use { it.body.bytes() }
        }
        android.graphics.PageDrawing.drawing(output)?.let { return JSONObject().put("changed", true).put("drawing", JSONObject(it)).toString() }
        if (output.contentEquals(bytes)) return unchanged
        val result = File(file.path + ".out")
        result.writeBytes(output)
        return JSONObject().put("changed", true).put("file", result.path).toString()
    }

    private fun preferences(params: JSONObject): String {
        val values = parseStringObject(params.opt("values"))
        if (values.isNotEmpty()) {
            val screen = preferenceScreen(source)
            val byKey = flattenPreferences(screen).filter { it.key != null }.associateBy { it.key }
            for ((key, value) in values) {
                val preference = byKey[key]
                if (preference == null) {
                    preferences.edit().putString(key, value).apply()
                    continue
                }
                val typed: Any = when (preference) {
                    is TwoStatePreference -> value.toBoolean()
                    is MultiSelectListPreference -> parseStateArray(value).toSet()
                    is SeekBarPreference -> value.toIntOrNull() ?: continue
                    else -> value
                }
                if (!preference.callChangeListener(typed)) continue
                when (preference) {
                    is TwoStatePreference -> preference.isChecked = typed as Boolean
                    is MultiSelectListPreference -> preference.values = (typed as Set<*>).filterIsInstance<String>().toSet()
                    is ListPreference -> preference.value = typed as String
                    is EditTextPreference -> preference.text = typed as String
                    is SeekBarPreference -> preference.value = typed as Int
                    else -> preferences.edit().putString(key, value).apply()
                }
            }
        }
        return "{}"
    }

    override fun closeSource() {
        (source as? AutoCloseable)?.close()
    }

    // ---- filters -------------------------------------------------------------

    /** Null for header/separator: they carry no state and are dropped from info. */
    private fun filterJson(filter: Filter<*>): JSONObject? = when (filter) {
        is Filter.Header, is Filter.Separator -> null
        is Filter.Select<*> -> JSONObject()
            .put("type", "select")
            .put("label", filter.name)
            .put("choices", JSONArray(filter.values.mapIndexed { index, value ->
                choice(index.toString(), value.toString())
            }))
            .put("default", filter.state.toString())
        is Filter.Sort -> JSONObject()
            .put("type", "sort")
            .put("label", filter.name)
            .put("choices", JSONArray(filter.values.flatMapIndexed { index, value ->
                listOf(
                    choice("$index:1", "$value ↑"),
                    choice("$index:0", "$value ↓"),
                )
            }))
            .put("default", filter.state?.let { "${it.index}:${if (it.ascending) 1 else 0}" } ?: "")
        is Filter.CheckBox -> JSONObject()
            .put("type", "checkbox")
            .put("label", filter.name)
            .put("choices", JSONArray(listOf(choice("true", "是"), choice("false", "否"))))
            .put("default", filter.state.toString())
        is Filter.TriState -> JSONObject()
            .put("type", "tristate")
            .put("label", filter.name)
            .put("choices", JSONArray(listOf(
                choice("0", "忽略"),
                choice("1", "包含"),
                choice("2", "排除"),
            )))
            .put("default", filter.state.toString())
        is Filter.Text -> JSONObject()
            .put("type", "text")
            .put("label", filter.name)
            .put("choices", JSONArray())
            .put("default", filter.state)
        is Filter.Group<*> -> groupFilterJson(filter)
        else -> null
    }

    private fun groupFilterJson(filter: Filter.Group<*>): JSONObject {
        val children = filter.state.filterIsInstance<Filter<*>>()
        val childType = when (children.firstOrNull()) {
            is Filter.TriState -> "tristate"
            is Filter.Select<*> -> "select"
            is Filter.Text -> "text"
            else -> "checkbox"
        }
        val selected = mutableListOf<String>()
        children.forEachIndexed { index, child ->
            when (child) {
                is Filter.CheckBox -> if (child.state) selected += index.toString()
                // A tristate child crosses as its index when included; the reader's
                // multi-select row has no exclude state, so excluded children are
                // dropped from the default (select/text children keep "index:state").
                is Filter.TriState -> if (child.state == Filter.TriState.STATE_INCLUDE) selected += index.toString()
                is Filter.Select<*> -> selected += "$index:${child.state}"
                is Filter.Text -> if (child.state.isNotEmpty()) selected += "$index:${child.state}"
                else -> {}
            }
        }
        return JSONObject()
            .put("type", "group")
            .put("label", filter.name)
            .put("childType", childType)
            .put("choices", JSONArray(children.mapIndexed { index, child -> choice(index.toString(), child.name) }))
            .put("default", JSONArray(selected).toString())
    }

    private fun choice(value: String, text: String): JSONObject =
        JSONObject().put("value", value).put("text", text)

    @Suppress("UNCHECKED_CAST")
    private fun applyFilterState(filter: Filter<*>, state: String) {
        when (filter) {
            is Filter.Select<*> -> (filter as Filter<Int>).state =
                state.toIntOrNull()?.takeIf { it in filter.values.indices } ?: filter.state
            is Filter.Sort -> {
                val parts = state.split(":")
                val index = parts.getOrNull(0)?.toIntOrNull()
                (filter as Filter<Filter.Sort.Selection?>).state =
                    if (index != null && index in filter.values.indices) {
                        Filter.Sort.Selection(index, parts.getOrNull(1) != "0")
                    } else {
                        null
                    }
            }
            is Filter.CheckBox -> (filter as Filter<Boolean>).state = state.toBoolean()
            is Filter.TriState -> (filter as Filter<Int>).state =
                state.toIntOrNull()?.takeIf { it in 0..2 } ?: Filter.TriState.STATE_IGNORE
            is Filter.Text -> (filter as Filter<String>).state = state
            is Filter.Group<*> -> applyGroupState(filter, parseStateArray(state))
            else -> {}
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun applyGroupState(filter: Filter.Group<*>, selected: List<String>) {
        val children = filter.state.filterIsInstance<Filter<*>>()
        val byIndex = selected.associate { entry ->
            val index = entry.substringBefore(':').toIntOrNull()
            index to entry.substringAfter(':', "")
        }
        children.forEachIndexed { index, child ->
            val value = byIndex[index]
            when (child) {
                is Filter.CheckBox -> (child as Filter<Boolean>).state = value != null
                is Filter.TriState -> (child as Filter<Int>).state = when {
                    value == null -> Filter.TriState.STATE_IGNORE
                    value == "2" -> Filter.TriState.STATE_EXCLUDE
                    else -> Filter.TriState.STATE_INCLUDE
                }
                is Filter.Select<*> -> if (value != null) {
                    (child as Filter<Int>).state = value.toIntOrNull() ?: child.state
                }
                is Filter.Text -> (child as Filter<String>).state = value ?: ""
                else -> {}
            }
        }
    }

    // ---- settings --------------------------------------------------------------

    private fun preferenceScreen(target: Source): PreferenceScreen? {
        val configurable = target as? ConfigurableSource ?: return null
        val screen = PreferenceScreen(context, context.getSharedPreferences("source_${target.id}", 0))
        configurable.setupPreferenceScreen(screen)
        return screen
    }

    private fun flattenPreferences(group: PreferenceGroup?): List<Preference> {
        if (group == null) return emptyList()
        val result = mutableListOf<Preference>()
        for (child in group.getPreferences()) {
            if (child is PreferenceGroup) result += flattenPreferences(child) else result += child
        }
        return result
    }

    private fun settingsJson(target: Source): JSONArray {
        val result = JSONArray()
        for (preference in flattenPreferences(preferenceScreen(target))) {
            val key = preference.key ?: continue
            val setting = JSONObject()
                .put("key", key)
                .put("title", preference.title?.toString() ?: key)
            when (preference) {
                is SwitchPreferenceCompat, is CheckBoxPreference -> setting
                    .put("type", "switch")
                    .put("options", JSONArray())
                    .put("default", (preference as TwoStatePreference).isChecked.toString())
                is MultiSelectListPreference -> setting
                    .put("type", "multi")
                    .put("options", optionsJson(preference.entries, preference.entryValues))
                    .put("default", JSONArray(preference.values.toList()).toString())
                is ListPreference -> setting
                    .put("type", "select")
                    .put("options", optionsJson(preference.entries, preference.entryValues))
                    .put("default", preference.value ?: "")
                is EditTextPreference -> setting
                    .put("type", "text")
                    .put("options", JSONArray())
                    .put("default", preference.text ?: "")
                is SeekBarPreference -> setting
                    .put("type", "text")
                    .put("options", JSONArray())
                    .put("default", preference.value.toString())
                else -> continue
            }
            result.put(setting)
        }
        return result
    }

    private fun optionsJson(entries: Array<CharSequence>?, values: Array<CharSequence>?): JSONArray {
        val result = JSONArray()
        val count = maxOf(entries?.size ?: 0, values?.size ?: 0)
        for (index in 0 until count) {
            val value = values?.getOrNull(index)?.toString() ?: index.toString()
            val text = entries?.getOrNull(index)?.toString() ?: value
            result.put(choice(value, text))
        }
        return result
    }

    // ---- helpers -----------------------------------------------------------------

    @Suppress("DEPRECATION")
    private fun langOf(target: Source): String =
        (target as? CatalogueSource)?.lang ?: target.language

    private fun statusName(status: Int): String = when (status) {
        SManga.ONGOING -> "Ongoing"
        SManga.COMPLETED -> "Completed"
        SManga.LICENSED -> "Licensed"
        SManga.PUBLISHING_FINISHED -> "Publishing finished"
        SManga.CANCELLED -> "Cancelled"
        SManga.ON_HIATUS -> "On hiatus"
        SManga.DROPPED -> "Dropped"
        SManga.UPCOMING -> "Upcoming"
        else -> ""
    }

    private fun chapterNumber(chapter: SChapter): Double {
        @Suppress("DEPRECATION")
        val number = chapter.chapter_number
        return if (number >= 0f) number.toDouble() else chapter.number?.toDoubleOrNull() ?: 0.0
    }

    private fun memoString(memo: JsonObject): String? =
        if (memo.isEmpty()) null else memo.toString()

    private fun parseMemo(text: String): JsonObject =
        if (text.isBlank()) {
            JsonObject(emptyMap())
        } else {
            runCatching { Json.parseToJsonElement(text).jsonObject }.getOrDefault(JsonObject(emptyMap()))
        }

    /** A JSON array string (or an already-parsed array) of state strings. */
    private fun parseStateArray(value: Any?): List<String> {
        val array = when (value) {
            is JSONArray -> value
            is String -> if (value.isBlank()) JSONArray() else runCatching { JSONArray(value) }.getOrDefault(JSONArray())
            else -> JSONArray()
        }
        return (0 until array.length()).map { array.optString(it, "") }
    }

    /** A JSON object string (or an already-parsed object) with string values. */
    private fun parseStringObject(value: Any?): Map<String, String> {
        val obj = when (value) {
            is JSONObject -> value
            is String -> if (value.isBlank()) JSONObject() else runCatching { JSONObject(value) }.getOrDefault(JSONObject())
            else -> JSONObject()
        }
        val result = LinkedHashMap<String, String>()
        for (key in obj.keys()) result[key as String] = obj.optString(key as String, "")
        return result
    }

    private fun findMethod(type: Class<*>, name: String, vararg parameters: Class<*>): java.lang.reflect.Method {
        var current: Class<*>? = type
        while (current != null) {
            runCatching { return current.getDeclaredMethod(name, *parameters) }
            current = current.superclass
        }
        throw NoSuchMethodException(name)
    }

    private data class Manifest(val packageName: String, val entryClasses: List<String>)

    private fun readManifest(jar: File): Manifest {
        val text = ZipFile(jar).use { zip ->
            val entry = zip.getEntry("AndroidManifest.xml")
                ?: throw IllegalStateException("No AndroidManifest.xml in ${jar.name}")
            zip.getInputStream(entry).readBytes().toString(Charsets.UTF_8)
        }
        if (!text.trimStart().startsWith("<")) {
            throw IllegalStateException("AndroidManifest.xml in ${jar.name} is not text XML")
        }
        val packageName = Regex("""package\s*=\s*"([^"]+)"""").find(text)?.groupValues?.get(1) ?: ""
        val nameFirst = Regex(
            """<meta-data[^>]*android:name\s*=\s*"tachiyomi\.extension\.(?:class|factory)"[^>]*android:value\s*=\s*"([^"]+)"""",
        ).find(text)
        val valueFirst = Regex(
            """<meta-data[^>]*android:value\s*=\s*"([^"]+)"[^>]*android:name\s*=\s*"tachiyomi\.extension\.(?:class|factory)"""",
        ).find(text)
        val value = (nameFirst ?: valueFirst)?.groupValues?.get(1)
            ?: throw IllegalStateException("No tachiyomi.extension.class meta-data in ${jar.name}")
        val classes = value.split(',').map { it.trim() }.filter { it.isNotEmpty() }.map { name ->
            if (name.startsWith(".")) packageName + name else name
        }
        return Manifest(packageName, classes)
    }

    companion object {
        private const val DEFAULT_TIMEOUT_MS = 120_000L
    }
}

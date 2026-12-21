package eu.kanade.tachiyomi.network

import android.content.Context
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.CacheControl
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CompressionInterceptor
import okhttp3.Cookie
import okhttp3.CookieJar
import okhttp3.FormBody
import okhttp3.Gzip
import okhttp3.Headers
import okhttp3.HttpUrl
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.Response
import okhttp3.brotli.Brotli
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

class HttpException(val code: Int) : IllegalStateException("HTTP error $code")

const val DEFAULT_USER_AGENT =
    "Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) " +
        "Chrome/124.0.0.0 Mobile Safari/537.36"

/**
 * KeiSource checks the host's default client by interceptor class name: the
 * application interceptors must include UncaughtExceptionInterceptor,
 * UserAgentInterceptor and CloudflareInterceptor, and the network interceptors must
 * not include the legacy IgnoreGzipInterceptor/BrotliInterceptor. Decompression is
 * therefore the application-level CompressionInterceptor: gzip and brotli, both decoded in
 * Java. Not zstd: its decoder is native code the embedded iOS/tvOS JVM cannot load, so it is
 * never advertised in Accept-Encoding (see okhttp3.zstd.Zstd in this shim).
 */
class UncaughtExceptionInterceptor : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response =
        try {
            chain.proceed(chain.request())
        } catch (error: IOException) {
            throw error
        } catch (error: Throwable) {
            throw IOException(error)
        }
}

class UserAgentInterceptor(private val userAgent: String = DEFAULT_USER_AGENT) : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val request = chain.request()
        if (request.header("User-Agent") != null) return chain.proceed(request)
        return chain.proceed(request.newBuilder().header("User-Agent", userAgent).build())
    }
}

/**
 * Pass-through for now: the app solves Cloudflare challenges at its own layer
 * (CloudflareRelay) and hands the clearance cookie over through the cookie jar.
 * The class must exist under this name for KeiSource's client check.
 */
class CloudflareInterceptor : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response = chain.proceed(chain.request())
}

/** In-memory cookie jar so a source's login session survives within the runtime. */
class HostCookieJar : CookieJar {
    private val store = ConcurrentHashMap<String, MutableList<Cookie>>()

    override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) {
        val now = System.currentTimeMillis()
        val jar = store.computeIfAbsent(url.host) { mutableListOf() }
        synchronized(jar) {
            for (cookie in cookies) {
                jar.removeAll { it.name == cookie.name && it.domain == cookie.domain && it.path == cookie.path }
                if (cookie.expiresAt > now) jar.add(cookie)
            }
        }
    }

    override fun loadForRequest(url: HttpUrl): List<Cookie> {
        val now = System.currentTimeMillis()
        val result = mutableListOf<Cookie>()
        for ((host, jar) in store) {
            if (url.host != host && !url.host.endsWith(".$host")) continue
            synchronized(jar) {
                jar.removeAll { it.expiresAt <= now }
                result += jar.filter { it.matches(url) }
            }
        }
        return result
    }

    fun setCookie(url: HttpUrl, cookie: Cookie) = saveFromResponse(url, listOf(cookie))
}

class NetworkHelper(context: Context) {
    val cookieJar = HostCookieJar()

    val client: OkHttpClient = OkHttpClient.Builder()
        .apply { applySystemProxy(this) }
        .cookieJar(cookieJar)
        .connectTimeout(30, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .writeTimeout(30, TimeUnit.SECONDS)
        .addInterceptor(UncaughtExceptionInterceptor())
        .addInterceptor(UserAgentInterceptor())
        .addInterceptor(CloudflareInterceptor())
        .addInterceptor(CompressionInterceptor(Gzip, Brotli))
        .build()

    /** Legacy name older sources still reference. */
    val cloudflareClient: OkHttpClient get() = client

    /** Honours the usual https.proxyHost/https.proxyPort system properties when set. */
    private fun applySystemProxy(builder: OkHttpClient.Builder) {
        val host = System.getProperty("https.proxyHost") ?: System.getProperty("http.proxyHost") ?: return
        val port = (System.getProperty("https.proxyPort") ?: System.getProperty("http.proxyPort"))
            ?.toIntOrNull() ?: 8080
        builder.proxy(java.net.Proxy(java.net.Proxy.Type.HTTP, java.net.InetSocketAddress(host, port)))
        val user = System.getProperty("https.proxyUser") ?: System.getProperty("http.proxyUser")
        val password = System.getProperty("https.proxyPassword") ?: System.getProperty("http.proxyPassword")
        if (user != null && password != null) {
            builder.proxyAuthenticator { _, response ->
                if (response.request.header("Proxy-Authorization") != null) {
                    null
                } else {
                    response.request.newBuilder()
                        .header("Proxy-Authorization", okhttp3.Credentials.basic(user, password))
                        .build()
                }
            }
        }
    }
}

class JavaScriptEngine(context: Context) {
    @Suppress("RedundantSuspendModifier", "UNCHECKED_CAST")
    suspend fun <T> evaluate(script: String): T =
        throw UnsupportedOperationException("JavaScriptEngine is not available in this host")
}

private val DEFAULT_CACHE_CONTROL: CacheControl =
    CacheControl.Builder().maxAge(10, TimeUnit.MINUTES).build()
private val DEFAULT_HEADERS: Headers = Headers.Builder().build()
private val DEFAULT_BODY: RequestBody = FormBody.Builder().build()

@Suppress("FunctionName")
fun GET(
    url: String,
    headers: Headers = DEFAULT_HEADERS,
    cache: CacheControl = DEFAULT_CACHE_CONTROL,
): Request = Request.Builder().url(url).headers(headers).cacheControl(cache).build()

@Suppress("FunctionName")
fun GET(
    url: HttpUrl,
    headers: Headers = DEFAULT_HEADERS,
    cache: CacheControl = DEFAULT_CACHE_CONTROL,
): Request = Request.Builder().url(url).headers(headers).cacheControl(cache).build()

@Suppress("FunctionName")
fun POST(
    url: String,
    headers: Headers = DEFAULT_HEADERS,
    body: RequestBody = DEFAULT_BODY,
    cache: CacheControl = DEFAULT_CACHE_CONTROL,
): Request = Request.Builder().url(url).headers(headers).cacheControl(cache).post(body).build()

@Suppress("FunctionName")
fun POST(
    url: HttpUrl,
    headers: Headers = DEFAULT_HEADERS,
    body: RequestBody = DEFAULT_BODY,
    cache: CacheControl = DEFAULT_CACHE_CONTROL,
): Request = Request.Builder().url(url).headers(headers).cacheControl(cache).post(body).build()

suspend fun Call.await(): Response = suspendCancellableCoroutine { continuation ->
    continuation.invokeOnCancellation { cancel() }
    enqueue(object : Callback {
        override fun onFailure(call: Call, e: IOException) {
            if (continuation.isActive) continuation.resumeWithException(e)
        }

        override fun onResponse(call: Call, response: Response) {
            if (continuation.isActive) continuation.resume(response) else response.close()
        }
    })
}

/** Like [await] but throws [HttpException] when the response is not successful. */
suspend fun Call.awaitSuccess(): Response {
    val response = await()
    if (!response.isSuccessful) {
        response.close()
        throw HttpException(response.code)
    }
    return response
}

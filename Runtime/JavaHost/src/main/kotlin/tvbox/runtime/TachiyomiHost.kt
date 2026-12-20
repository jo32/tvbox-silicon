package tvbox.runtime

import android.app.Application
import android.content.Context
import eu.kanade.tachiyomi.network.NetworkHelper
import kotlinx.serialization.json.Json
import java.lang.reflect.Type

/**
 * Host bindings extensions pull through Injekt (`injectLazy<Application>()`,
 * `injectLazy<NetworkHelper>()`, `injectLazy<Json>()`). One archive runs in its own
 * class loader, so these statics belong to that archive alone. The session registers
 * the application before it instantiates any extension class.
 */
object TachiyomiHost {
    @Volatile
    var application: Application? = null
        private set

    @Volatile
    private var networkHelper: NetworkHelper? = null

    val json: Json = Json {
        ignoreUnknownKeys = true
        isLenient = true
        explicitNulls = false
    }

    fun register(app: Application) {
        application = app
        // Android sets http.agent; sources build their User-Agent from it and
        // would otherwise send "Tachiyomi null".
        if (System.getProperty("http.agent") == null) {
            System.setProperty("http.agent", eu.kanade.tachiyomi.network.DEFAULT_USER_AGENT)
        }
    }

    fun network(): NetworkHelper {
        networkHelper?.let { return it }
        val app = application ?: throw IllegalStateException("Tachiyomi host not registered yet")
        return synchronized(this) { networkHelper ?: NetworkHelper(app).also { networkHelper = it } }
    }

    /** Injekt fallback for host types; null lets Injekt report the missing binding. */
    fun resolve(type: Type): Any? {
        val raw = when (type) {
            is Class<*> -> type
            is java.lang.reflect.ParameterizedType -> type.rawType as? Class<*>
            else -> null
        } ?: return null
        return when (raw) {
            Application::class.java -> application
            Context::class.java -> application
            NetworkHelper::class.java -> if (application != null) network() else null
            Json::class.java -> json
            else -> null
        }
    }
}

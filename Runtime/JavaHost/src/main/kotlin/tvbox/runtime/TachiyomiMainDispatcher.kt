package tvbox.runtime

import kotlinx.coroutines.InternalCoroutinesApi
import kotlinx.coroutines.MainCoroutineDispatcher
import kotlinx.coroutines.internal.MainDispatcherFactory
import java.util.concurrent.Executors
import kotlin.coroutines.CoroutineContext

/**
 * kotlinx-coroutines-core-jvm ships no Dispatchers.Main; extensions that touch it
 * (preference screens, some KeiSource helpers) would fail with "Module with the
 * Main dispatcher is missing". Registered through META-INF/services, this gives
 * them a single daemon thread standing in for the Android main thread.
 */
@OptIn(InternalCoroutinesApi::class)
class TachiyomiMainDispatcherFactory : MainDispatcherFactory {
    override val loadPriority: Int = 100

    override fun createDispatcher(allFactories: List<MainDispatcherFactory>): MainCoroutineDispatcher =
        TachiyomiMainDispatcher

    override fun hintOnError(): String? = null
}

internal object TachiyomiMainDispatcher : MainCoroutineDispatcher() {
    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "tachiyomi-main").apply { isDaemon = true }
    }

    override val immediate: MainCoroutineDispatcher get() = this

    override fun dispatch(context: CoroutineContext, block: Runnable) {
        executor.execute(block)
    }

    override fun toString(): String = "Dispatchers.Main"
}

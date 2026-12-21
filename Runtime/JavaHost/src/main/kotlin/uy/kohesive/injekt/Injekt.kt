package uy.kohesive.injekt

import tvbox.runtime.TachiyomiHost
import uy.kohesive.injekt.api.FullTypeReference
import uy.kohesive.injekt.api.InjektScope
import java.lang.reflect.ParameterizedType
import java.lang.reflect.Type
import java.util.concurrent.ConcurrentHashMap

/** The one global scope; per-archive class loaders keep archives apart. */
val Injekt: InjektScope = HostInjektScope()

internal class HostInjektScope : InjektScope {
    private val singletons = ConcurrentHashMap<Type, Any>()
    private val singletonFactories = ConcurrentHashMap<Type, () -> Any?>()
    private val factories = ConcurrentHashMap<Type, () -> Any?>()
    private val perThread = ConcurrentHashMap<Type, ThreadLocal<Any?>>()

    @Suppress("UNCHECKED_CAST")
    override fun <T> getInstance(type: Type): T =
        getInstanceOrNull<T>(type) ?: throw IllegalStateException("No instance registered for $type")

    @Suppress("UNCHECKED_CAST")
    override fun <T> getInstanceOrNull(type: Type): T? {
        singletons[type]?.let { return it as T }
        singletonFactories[type]?.let { factory ->
            val value = factory() ?: return null
            singletons.putIfAbsent(type, value)
            return singletons[type] as T
        }
        factories[type]?.let { return it() as T? }
        perThread[type]?.let { local ->
            if (local.get() == null) local.set(factories[type]?.invoke())
            return local.get() as T?
        }
        // Host-provided bindings (Application, Context, NetworkHelper, Json, ...).
        return TachiyomiHost.resolve(type) as T?
    }

    override fun <T> getInstanceFactory(type: Type): () -> T = { getInstance(type) }

    override fun <T> addSingleton(type: Type, instance: T) {
        if (instance != null) singletons[type] = instance
    }

    override fun <T> addSingletonFactory(type: Type, factory: () -> T) {
        singletonFactories[type] = factory
    }

    override fun <T> addFactory(type: Type, factory: () -> T) {
        factories[type] = factory
    }

    override fun <T> addPerThreadFactory(type: Type, factory: () -> T) {
        factories[type] = factory
        perThread[type] = ThreadLocal()
    }

    override fun <T> addPerThreadSingletonFactory(type: Type, factory: () -> T) {
        factories[type] = factory
        perThread[type] = ThreadLocal()
    }
}

inline fun <reified T> InjektScope.get(): T =
    getInstance(object : FullTypeReference<T>() {}.type)

inline fun <reified T> InjektScope.getOrNull(): T? =
    getInstanceOrNull(object : FullTypeReference<T>() {}.type)

inline fun <reified T> InjektScope.injectLazy(): Lazy<T> = lazy { get<T>() }

inline fun <reified T> InjektScope.addSingleton(instance: T) =
    addSingleton(object : FullTypeReference<T>() {}.type, instance)

inline fun <reified T> InjektScope.addSingletonFactory(noinline factory: () -> T) =
    addSingletonFactory(object : FullTypeReference<T>() {}.type, factory)

inline fun <reified T> InjektScope.addFactory(noinline factory: () -> T) =
    addFactory(object : FullTypeReference<T>() {}.type, factory)

/** Raw class of a (possibly parameterized) type, for host binding lookup. */
internal fun Type.rawClass(): Class<*>? = when (this) {
    is Class<*> -> this
    is ParameterizedType -> rawType as? Class<*>
    else -> null
}

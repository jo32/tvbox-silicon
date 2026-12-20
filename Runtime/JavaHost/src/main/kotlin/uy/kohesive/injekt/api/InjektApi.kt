package uy.kohesive.injekt.api

import java.lang.reflect.ParameterizedType
import java.lang.reflect.Type

/**
 * Minimal Injekt surface: compiled extensions only reference [FullTypeReference],
 * [InjektFactory.getInstance] and `InjektKt.getInjekt` (the reified helpers are
 * inlined at their compile time). The registrar methods are here so sources that
 * register their own singletons link too.
 */
abstract class FullTypeReference<T> {
    val type: Type
        get() {
            val superclass = javaClass.genericSuperclass
            return if (superclass is ParameterizedType) superclass.actualTypeArguments[0] else Any::class.java
        }
}

interface InjektFactory {
    fun <T> getInstance(type: Type): T
    fun <T> getInstanceOrNull(type: Type): T?
    fun <T> getInstanceFactory(type: Type): () -> T
}

interface InjektRegistrar {
    fun <T> addSingleton(type: Type, instance: T)
    fun <T> addSingletonFactory(type: Type, factory: () -> T)
    fun <T> addFactory(type: Type, factory: () -> T)
    fun <T> addPerThreadFactory(type: Type, factory: () -> T)
    fun <T> addPerThreadSingletonFactory(type: Type, factory: () -> T)
}

interface InjektScope : InjektFactory, InjektRegistrar {
    val subScopes: List<InjektScope> get() = emptyList()
}

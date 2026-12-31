package tvbox.runtime;

import java.security.AccessController;
import java.security.PrivilegedAction;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import okhttp3.Address;
import okhttp3.internal.concurrent.TaskRunner;
import okhttp3.internal.connection.RealConnection;
import okhttp3.internal.connection.RealConnectionPool;

/**
 * Every plugin runtime uses the host's one copy of OkHttp, whose worker threads and pooled connections outlive the
 * plugin that started them. A thread keeps its creator's context class loader and inherited values, and OkHttp 5
 * connects on these threads, so closed runtimes stayed in memory with all their classes (their class metadata, heap
 * and the connections' reader threads) for as long as any plugin kept using the network.
 */
final class SharedHttp {
    private SharedHttp() { }

    /** OkHttp's shared threads belong to the host: they take nothing from the plugin request that starts them. */
    static void install() {
        try {
            var threads = ((TaskRunner.RealBackend) TaskRunner.INSTANCE.getBackend()).getExecutor();
            threads.setThreadFactory(task -> AccessController.doPrivileged((PrivilegedAction<Thread>) () -> {
                Thread thread = new Thread(null, task, "OkHttp TaskRunner", 0, false);
                thread.setDaemon(true);
                thread.setContextClassLoader(SharedHttp.class.getClassLoader());
                return thread;
            }));
        } catch (Throwable changed) { System.err.println("SHARED_HTTP_UNAVAILABLE " + changed); }
    }

    /**
     * Closes the idle connections of a closed runtime. A connection refers to its plugin's trust manager or host name
     * check, and OkHttp keeps it, with a reader thread for HTTP/2, for five more minutes.
     */
    static void release(ClassLoader runtime) {
        try {
            Set<RealConnectionPool> pools = new HashSet<>();
            try { pools.add(pool(((okhttp3.OkHttpClient) runtime.loadClass("com.github.catvod.crawler.Spider").getMethod("client").invoke(null)).connectionPool())); }
            catch (ReflectiveOperationException | LinkageError unused) { }
            // A pool with an idle connection has its clean-up scheduled.
            for (var queue : TaskRunner.INSTANCE.activeQueues()) {
                for (var task : queue.getScheduledTasks()) {
                    for (var field : task.getClass().getDeclaredFields()) {
                        if (field.getType() != RealConnectionPool.class) continue;
                        field.setAccessible(true);
                        var pool = (RealConnectionPool) field.get(task);
                        if (pool != null && uses(pool, runtime)) pools.add(pool);
                    }
                }
            }
            for (var pool : pools) pool.evictAll();
        } catch (Throwable changed) { System.err.println("SHARED_HTTP_UNAVAILABLE " + changed); }
    }

    private static RealConnectionPool pool(okhttp3.ConnectionPool pool) { return pool.getDelegate$okhttp(); }

    private static boolean uses(RealConnectionPool pool, ClassLoader runtime) throws ReflectiveOperationException {
        var field = RealConnectionPool.class.getDeclaredField("connections");
        field.setAccessible(true);
        for (Object connection : (Iterable<?>) field.get(pool)) {
            for (Object part : parts(((RealConnection) connection).route().address())) if (part != null && within(part.getClass().getClassLoader(), runtime)) return true;
        }
        return false;
    }

    private static List<Object> parts(Address address) {
        List<Object> parts = new ArrayList<>();
        parts.add(address.dns()); parts.add(address.hostnameVerifier()); parts.add(address.sslSocketFactory());
        parts.add(address.socketFactory()); parts.add(address.proxySelector()); parts.add(address.proxyAuthenticator());
        return parts;
    }

    private static boolean within(ClassLoader loader, ClassLoader runtime) {
        for (; loader != null; loader = loader.getParent()) if (loader == runtime) return true;
        return false;
    }
}

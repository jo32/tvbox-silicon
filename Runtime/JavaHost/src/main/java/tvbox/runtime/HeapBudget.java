package tvbox.runtime;

/**
 * Java heap headroom. On Apple platforms one JVM serves every source, so plugin runtimes and
 * spiders are kept only while the heap has room for the next one, not up to a fixed count.
 */
public final class HeapBudget {
    private static final long MB = 1024 * 1024;
    private HeapBudget() {}

    private static long used() { var runtime = Runtime.getRuntime(); return runtime.totalMemory() - runtime.freeMemory(); }
    private static long max() { return Runtime.getRuntime().maxMemory(); }

    /**
     * Free heap kept in reserve before opening another runtime or source: a quarter of the heap,
     * at least 96 MB. Opening a plugin archive and its Init needs tens of megabytes at once.
     */
    private static long reserve() { return Math.max(96 * MB, max() / 4); }

    /**
     * True when the heap, or the class metadata, is short of its reserve even after a full collection. The
     * collection runs only when the cheap estimate is already short, since garbage counts as used; it also
     * unloads the classes of runtimes already closed.
     */
    public static boolean low() {
        if (max() - used() >= reserve() && !classSpaceShort()) return false;
        System.gc();
        return max() - used() < reserve() || classSpaceShort();
    }

    /**
     * Class metadata (Metaspace) holds every class each open plugin runtime loaded. Apple platforms cap it
     * (-XX:MaxMetaspaceSize in AppleRuntime.m), so running out is an OutOfMemoryError the host recovers from,
     * not a fatal error that ends the app (#4932). Keep a reserve so a runtime opens only when there is room for
     * its classes: a quarter of the cap, at least 32 MB. Unbounded (desktop) metaspace is never short.
     */
    private static boolean classSpaceShort() {
        var pool = METASPACE;
        if (pool == null) return false;
        var usage = pool.getUsage();
        long max = usage.getMax();
        return max > 0 && max - usage.getUsed() < Math.max(32 * MB, max / 4);
    }

    private static final java.lang.management.MemoryPoolMXBean METASPACE = metaspacePool();
    private static java.lang.management.MemoryPoolMXBean metaspacePool() {
        try {
            for (var pool : java.lang.management.ManagementFactory.getMemoryPoolMXBeans()) {
                if (pool.getName().equals("Metaspace")) return pool;
            }
        } catch (Throwable unavailable) { }
        return null;
    }

    /** Reflection, class initialization and executors wrap the error the plugin hit. */
    public static boolean outOfMemory(Throwable error) {
        for (int depth = 0; error != null && depth < 16; depth++, error = error.getCause()) {
            if (error instanceof OutOfMemoryError) return true;
        }
        return false;
    }

    public static String describe() {
        String text = "heap=" + used() / MB + "/" + max() / MB + "MB";
        var pool = METASPACE;
        if (pool == null) return text;
        var usage = pool.getUsage();
        return text + " metaspace=" + usage.getUsed() / MB + "/" + (usage.getMax() > 0 ? usage.getMax() / MB + "MB" : "-");
    }
}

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
     * True when the heap, the class metadata, or the address space the metadata grows into is short of its reserve
     * even after a full collection. The
     * collection runs only when the cheap estimate is already short, since garbage counts as used; it also
     * unloads the classes of runtimes already closed.
     */
    public static boolean low() {
        if (max() - used() >= reserve() && !classSpaceShort() && !classBlockShort()) return false;
        System.gc();
        return max() - used() < reserve() || classSpaceShort() || classBlockShort();
    }

    /**
     * Class metadata outside the compressed class space sits in blocks of 64 MB of address space. The JVM reserves
     * the next one when the last is full, below the cap too, and ends the app when it can't ("Failed to reserve
     * memory for metaspace", report 7392994b6b62). It keeps a block once reserved, so closed runtimes make room in it.
     */
    private static final long CLASS_BLOCK = 64 * MB;
    /** Room kept in the reserved blocks: a runtime of a large plugin takes about 15 MB. */
    private static final long CLASS_BLOCK_RESERVE = 24 * MB;

    /** True when opening a plugin may need another block and no free address space is left for one. */
    private static boolean classBlockShort() {
        if (METASPACE == null || CLASS_SPACE == null || !Boolean.getBoolean("tvbox.apple")) return false;
        long committed = METASPACE.getUsage().getCommitted() - CLASS_SPACE.getUsage().getCommitted();
        long peak = METASPACE.getPeakUsage().getCommitted() - CLASS_SPACE.getPeakUsage().getCommitted();
        return needsClassBlock(committed, peak) && !AddressSpace.canReserve(CLASS_BLOCK);
    }

    /** Whether metadata of {@code committed} bytes, {@code peak} at most so far, is about to fill the blocks reserved for it. */
    public static boolean needsClassBlock(long committed, long peak) {
        long blocks = Math.max(1, (Math.max(committed, peak) + CLASS_BLOCK - 1) / CLASS_BLOCK);
        return blocks * CLASS_BLOCK - committed < CLASS_BLOCK_RESERVE;
    }

    /**
     * Asked right before a plugin's classes load, after idle runtimes were closed: an error the host recovers from
     * (it closes everything idle and tries once more) instead of the JVM ending the app.
     */
    static void requireClassBlock() {
        if (!classBlockShort()) return;
        System.err.println("PLUGIN_CLASSES_NO_ADDRESS_SPACE " + describe());
        throw new OutOfMemoryError("Not enough free address space to load the plugin");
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

    private static final java.lang.management.MemoryPoolMXBean METASPACE = pool("Metaspace");
    private static final java.lang.management.MemoryPoolMXBean CLASS_SPACE = pool("Compressed Class Space");
    private static java.lang.management.MemoryPoolMXBean pool(String name) {
        try {
            for (var pool : java.lang.management.ManagementFactory.getMemoryPoolMXBeans()) {
                if (pool.getName().equals(name)) return pool;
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

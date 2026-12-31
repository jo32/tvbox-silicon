import java.lang.management.ManagementFactory;
import java.nio.file.*;
import java.util.*;
import java.util.zip.*;
import org.json.JSONObject;
import tvbox.runtime.*;

/**
 * A long global search opens one plugin runtime after another (#4932). Closed runtimes must unload: each
 * runtime's own /proxy server kept its class loader, and every class its plugin had loaded, until the
 * class metadata ran out. So did the threads and pooled connections of the OkHttp every plugin shares, once a plugin
 * had made a request with its own client. Requests run on a new thread each, as the app's JNI workers attach per request.
 */
public class RuntimeUnloadTest {
    private static void check(boolean condition, String message) { if (!condition) throw new AssertionError(message); }
    private static long metaspace() {
        for (var pool : ManagementFactory.getMemoryPoolMXBeans()) if (pool.getName().equals("Metaspace")) return pool.getUsage().getUsed();
        throw new AssertionError("No Metaspace pool");
    }
    private static long threads(String name) {
        return Thread.getAllStackTraces().keySet().stream().filter(thread -> thread.getName().equals(name)).count();
    }
    public static void main(String[] args) throws Exception {
        // Plugin threads that outlive a failed check must not keep the JVM (and the test script) waiting.
        try { run(); } catch (Throwable failure) { failure.printStackTrace(); System.exit(1); }
        System.exit(0);
    }

    private static void run() throws Exception {
        Path root = Files.createTempDirectory("runtime-unload-test");
        Path sources = root.resolve("src/com/github/catvod/spider"); Files.createDirectories(sources);
        List<String> files = new ArrayList<>();
        StringBuilder touch = new StringBuilder();
        for (int index = 0; index < 60; index++) {
            Path file = sources.resolve("Part" + index + ".java");
            Files.writeString(file, "package com.github.catvod.spider;\npublic final class Part" + index
                + " { public static int size(String text) { return (text + \"part-" + index + "\").length(); } }\n");
            files.add(file.toString());
            touch.append("total += Part").append(index).append(".size(query);");
        }
        var server = com.sun.net.httpserver.HttpServer.create(new java.net.InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/", exchange -> { exchange.sendResponseHeaders(200, 2); exchange.getResponseBody().write("ok".getBytes()); exchange.close(); });
        server.start();
        Path spider = sources.resolve("UnloadFixture.java");
        Files.writeString(spider, "package com.github.catvod.spider;\npublic final class UnloadFixture extends com.github.catvod.crawler.Spider {\n"
            + "  static final okhttp3.OkHttpClient HTTP = new okhttp3.OkHttpClient.Builder().dns(new okhttp3.Dns() {\n"
            + "    public java.util.List<java.net.InetAddress> lookup(String host) throws java.net.UnknownHostException { return okhttp3.Dns.SYSTEM.lookup(host); } }).build();\n"
            + "  public String searchContent(String query, boolean quick, String page) throws Exception { int total = 0; " + touch
            + " try (var answer = HTTP.newCall(new okhttp3.Request.Builder().url(\"http://127.0.0.1:" + server.getAddress().getPort() + "/\").build()).execute()) { answer.body().string(); }"
            + " return \"{\\\"list\\\":[{\\\"vod_id\\\":\\\"\" + total + \"\\\"}]}\"; }\n}\n");
        files.add(spider.toString());
        Path classes = root.resolve("classes"); Files.createDirectories(classes);
        List<String> javac = new ArrayList<>(List.of("-cp", System.getProperty("java.class.path"), "-d", classes.toString()));
        javac.addAll(files);
        check(javax.tools.ToolProvider.getSystemJavaCompiler().run(null, null, null, javac.toArray(String[]::new)) == 0, "Fixture compilation failed");
        long before = 0;
        for (int index = 0; index < 30; index++) {
            // A different archive each time, so each request opens its own runtime, and the oldest closes.
            Path jar = root.resolve("plugin-" + index + ".jar");
            try (var zip = new ZipOutputStream(Files.newOutputStream(jar)); var walk = Files.walk(classes)) {
                for (Path file : walk.filter(Files::isRegularFile).toList()) {
                    zip.putNextEntry(new ZipEntry(classes.relativize(file).toString())); zip.write(Files.readAllBytes(file)); zip.closeEntry();
                }
                zip.putNextEntry(new ZipEntry("assets/id.txt")); zip.write(Integer.toString(index).getBytes()); zip.closeEntry();
            }
            Path job = Files.createDirectories(root.resolve("job-" + index));
            JSONObject input = new JSONObject().put("session", "source-" + index).put("runtime", "archive-" + index)
                .put("runtimeCache", root.resolve("runtime-" + index).toString()).put("jar", jar.toString()).put("cache", job.toString())
                .put("conversionCache", root.resolve("converted").toString()).put("api", "csp_UnloadFixture").put("key", "source-" + index)
                .put("params", new JSONObject().put("wd", "query").put("pg", "1"));
            String[] response = new String[1];
            Thread worker = new Thread(() -> response[0] = InProcessHost.request(input.toString()));
            worker.start(); worker.join();
            check(!new JSONObject(response[0]).has("error"), "Search failed: " + response[0]);
            if (index == 4) { System.gc(); before = metaspace(); }
        }
        server.stop(0);
        // Two runtimes stay open (each with its source's proxy and its /proxy server); the other 28 closed, and
        // their servers must have stopped with them.
        check(threads("HTTP-Dispatcher") <= 4, "Closed runtimes left their /proxy servers running: " + threads("HTTP-Dispatcher"));
        System.gc();
        long after = metaspace();
        long unloaded = ManagementFactory.getClassLoadingMXBean().getUnloadedClassCount();
        check(unloaded >= 20 * 60, "Closed runtimes' classes stayed loaded: " + unloaded + " unloaded");
        check(after - before < 8L << 20, "Class metadata grew with every runtime: " + (before >> 20) + " MB -> " + (after >> 20) + " MB");
        InProcessHost.closeAll();
        check(threads("HTTP-Dispatcher") == 0 && threads("tvbox-proxy") == 0, "closeAll left /proxy servers running");
        System.out.println("Runtime unload checks passed: " + unloaded + " classes unloaded, metaspace " + (before >> 20) + " MB -> " + (after >> 20) + " MB");
    }
}

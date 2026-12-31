import java.nio.file.*;
import java.util.*;
import org.json.JSONObject;
import tvbox.runtime.InProcessHost;

/**
 * A plugin whose sign-in code ran out remembers that and answers every later play with a message. The host must open
 * it afresh for the next request, so Retry shows a code again (#9633); a play that worked keeps its spider.
 */
public final class UnansweredCodeTest {
    static void check(boolean value, String message) { if (!value) throw new AssertionError(message); }

    private static final String SPIDER = """
        package com.github.catvod.spider;
        public class CodeFixture extends com.github.catvod.crawler.Spider {
            static boolean ranOut; static int plays;
            public String playerContent(String flag, String id, java.util.List<String> vip) throws Exception {
                plays++;
                if (ranOut) return "{\\"msg\\":\\"code ran out\\",\\"url\\":\\"\\"}";
                if (id.equals("signed-in")) return "{\\"parse\\":0,\\"url\\":\\"https://example.invalid/" + plays + "\\"}";
                var prompted = Class.forName("tvbox.runtime.HttpDiagnostics").getDeclaredMethod("prompted");
                prompted.setAccessible(true); prompted.invoke(null);
                if (id.equals("played")) return "{\\"parse\\":0,\\"url\\":\\"https://example.invalid/" + plays + "\\"}";
                ranOut = true;
                if (id.equals("message")) return "{\\"msg\\":\\"code ran out\\",\\"url\\":\\"\\"}";
                while (true) { try { android.os.SystemClock.sleep(50); } catch (Exception kept) { } }
            }
        }
        """;

    /** The address the play answered with, read as JSON: Android's writer escapes its slashes. */
    private static boolean plays(JSONObject answer, int count) {
        return answer.toString().replace("\\", "").contains("invalid/" + count);
    }

    private static JSONObject play(Path root, Path jar, String id) throws Exception {
        var input = new JSONObject().put("key", "code").put("session", "code").put("api", "csp_CodeFixture").put("jar", jar.toString())
            .put("cache", root.resolve("source").toString()).put("conversionCache", root.resolve("converted").toString())
            .put("params", new JSONObject().put("flag", "line").put("play", id)).put("deadline", 1);
        return new JSONObject(InProcessHost.request(input.toString()));
    }

    public static void main(String[] args) throws Exception {
        Path root = Files.createTempDirectory("unanswered-code");
        try {
            Path source = Files.createDirectories(root.resolve("src/com/github/catvod/spider")).resolve("CodeFixture.java");
            Files.writeString(source, SPIDER);
            Path classes = Files.createDirectories(root.resolve("classes"));
            int built = javax.tools.ToolProvider.getSystemJavaCompiler().run(null, null, null,
                "-cp", System.getProperty("java.class.path"), "-d", classes.toString(), source.toString());
            check(built == 0, "The fixture did not compile");
            Path jar = root.resolve("fixture.jar");
            try (var zip = new java.util.zip.ZipOutputStream(Files.newOutputStream(jar))) {
                zip.putNextEntry(new java.util.zip.ZipEntry("com/github/catvod/spider/CodeFixture.class"));
                zip.write(Files.readAllBytes(classes.resolve("com/github/catvod/spider/CodeFixture.class")));
                zip.closeEntry();
            }
            check(plays(play(root, jar, "signed-in"), 1), "First play");
            check(plays(play(root, jar, "played"), 2), "A second play");
            var kept = play(root, jar, "signed-in");
            check(plays(kept, 3), "A play that worked must keep its spider: " + kept);

            var waited = play(root, jar, "waits");
            check("source_timeout".equals(waited.optString("errorCode")), "The unanswered code should time out: " + waited);
            var retried = play(root, jar, "message");
            check(retried.toString().contains("code ran out"), "The retry asks again and is told: " + retried);
            var fresh = play(root, jar, "signed-in");
            check(plays(fresh, 1), "After a code ran out the next play needs a fresh spider: " + fresh);
            System.out.println("UNANSWERED_CODE_OK");
        } finally {
            InProcessHost.closeAll();
            try (var files = Files.walk(root)) { for (Path p : files.sorted(Comparator.reverseOrder()).toList()) Files.deleteIfExists(p); }
        }
        System.exit(0);
    }
}

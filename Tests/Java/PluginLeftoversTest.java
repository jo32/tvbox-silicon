import java.io.*;
import java.nio.file.*;
import java.util.Comparator;
import tvbox.runtime.PluginLeftovers;

/** A guarded plugin's unpacked code left read-only by an app that was stopped must not block the next start (#9638). */
public final class PluginLeftoversTest {
    static void check(boolean value, String message) { if (!value) throw new AssertionError(message); }

    public static void main(String[] args) throws Exception {
        Path profile = Files.createTempDirectory("plugin-leftovers");
        try {
            Path folder = Files.createDirectories(profile.resolve("code_cache/sharedb"));
            File left = Files.writeString(folder.resolve("config.jar"), "old").toFile();
            check(left.setReadOnly(), "The fixture should be read-only");
            boolean refused = false;
            try (var out = new FileOutputStream(left)) { } catch (FileNotFoundException denied) { refused = true; }
            check(refused, "A read-only leftover should refuse a new copy, as on a device");
            PluginLeftovers.unlock(profile.toFile());
            try (var out = new FileOutputStream(left)) { out.write('n'); }
            check(Files.readString(left.toPath()).equals("n"), "The plugin should be able to write its file again");
            PluginLeftovers.unlock(profile.resolve("missing").toFile());
            System.out.println("PLUGIN_LEFTOVERS_OK");
        } finally {
            try (var files = Files.walk(profile)) { for (Path p : files.sorted(Comparator.reverseOrder()).toList()) Files.deleteIfExists(p); }
        }
    }
}

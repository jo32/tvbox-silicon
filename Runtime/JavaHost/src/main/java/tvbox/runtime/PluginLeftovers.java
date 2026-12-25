package tvbox.runtime;

import java.io.File;
import java.nio.file.FileVisitResult;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.SimpleFileVisitor;
import java.nio.file.attribute.BasicFileAttributes;

/**
 * Files a plugin made read-only and never got to delete. A guarded plugin unpacks its code into the code cache, marks
 * the file read-only (Android 14 asks for that), loads it and deletes it. An app stopped in between leaves the file,
 * and from then on writing it again fails with "Permission denied": the source said it needs unsupported Android
 * features at every start, for good (#9638, #9642). Its owner may write to such a file again before the plugin starts.
 */
public final class PluginLeftovers {
    private PluginLeftovers() {}

    public static void unlock(File profile) {
        try {
            Files.walkFileTree(profile.toPath(), java.util.Set.of(), 5, new SimpleFileVisitor<Path>() {
                @Override public FileVisitResult visitFile(Path file, BasicFileAttributes attributes) {
                    if (Files.isRegularFile(file, LinkOption.NOFOLLOW_LINKS) && !Files.isWritable(file)) file.toFile().setWritable(true, true);
                    return FileVisitResult.CONTINUE;
                }
                @Override public FileVisitResult visitFileFailed(Path file, java.io.IOException error) { return FileVisitResult.CONTINUE; }
            });
        } catch (java.io.IOException | RuntimeException unreadable) {
            // A new profile has no folder yet.
        }
    }
}

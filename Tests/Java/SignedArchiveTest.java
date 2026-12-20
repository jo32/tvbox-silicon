import java.io.ByteArrayOutputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;
import org.objectweb.asm.ClassWriter;
import org.objectweb.asm.Opcodes;

/**
 * A signed JVM archive (a Tachiyomi extension JAR) is rewritten into an unsigned one: the
 * signature's digests name the original classes, and kept beside the rewritten classes they
 * made every class load fail with "SHA-256 digest error".
 */
public class SignedArchiveTest {
    public static void main(String[] args) throws Exception {
        Path folder = Files.createTempDirectory("signed-archive-");
        Path original = folder.resolve("extension.jar");
        ClassWriter writer = new ClassWriter(0);
        writer.visit(Opcodes.V1_8, Opcodes.ACC_PUBLIC, "demo/Source", null, "java/lang/Object", null);
        writer.visitEnd();
        var bytes = new ByteArrayOutputStream();
        try (var zip = new ZipOutputStream(bytes)) {
            put(zip, "META-INF/MANIFEST.MF", "Manifest-Version: 1.0\r\n\r\nName: demo/Source.class\r\nSHA-256-Digest: AAAA\r\n\r\n".getBytes());
            put(zip, "META-INF/CERT.SF", "Signature-Version: 1.0\r\n".getBytes());
            put(zip, "META-INF/CERT.RSA", new byte[]{1, 2, 3});
            put(zip, "META-INF/SIG-OTHER", new byte[]{4});
            put(zip, "META-INF/services/demo.Service", "demo.Source\n".getBytes());
            put(zip, "demo/Source.class", writer.toByteArray());
        }
        Files.write(original, bytes.toByteArray());
        Path rewritten = folder.resolve("rewritten.jar");
        tvbox.runtime.BytecodeCompatibility.rewrite(original, rewritten);
        var names = new ArrayList<String>();
        try (var zip = new ZipFile(rewritten.toFile())) { zip.stream().forEach(entry -> names.add(entry.getName())); }
        for (String gone : new String[]{"META-INF/CERT.SF", "META-INF/CERT.RSA", "META-INF/SIG-OTHER"}) {
            if (names.contains(gone)) throw new AssertionError(gone + " kept in " + names);
        }
        for (String kept : new String[]{"META-INF/MANIFEST.MF", "META-INF/services/demo.Service", "demo/Source.class"}) {
            if (!names.contains(kept)) throw new AssertionError(kept + " missing from " + names);
        }
        // The rewritten archive loads: no signature left to check the rewritten class against.
        try (var loader = new java.net.URLClassLoader(new java.net.URL[]{rewritten.toUri().toURL()}, null)) {
            loader.loadClass("demo.Source");
        }
        System.out.println("Signed archive tests passed");
    }

    private static void put(ZipOutputStream zip, String name, byte[] data) throws Exception {
        zip.putNextEntry(new ZipEntry(name));
        zip.write(data);
        zip.closeEntry();
    }
}

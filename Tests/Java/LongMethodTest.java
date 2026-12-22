import dalvik.system.DexClassLoader;
import java.nio.file.*;
import java.util.*;
import java.util.zip.*;
import org.jf.dexlib2.*;
import org.jf.dexlib2.iface.instruction.Instruction;
import org.jf.dexlib2.immutable.*;
import org.jf.dexlib2.immutable.instruction.*;
import org.jf.dexlib2.immutable.reference.*;
import org.jf.dexlib2.writer.io.MemoryDataStore;
import org.jf.dexlib2.writer.pool.DexPool;

/**
 * pg.jar builds hundreds of encrypted strings from byte arrays in one long method. dex2jar loaded each small number from the
 * constant pool, which took the method past the JVM's 65535 bytes: "Invalid method Code length 66360".
 */
public final class LongMethodTest {
    static final String PROBE = "Ltvbox/LongMethodProbe;";
    static final int ARRAYS = 620, LENGTH = 16;
    static final List<byte[]> taken = new ArrayList<>();
    /** Called by the converted method with each array it builds. */
    public static void take(byte[] array) { taken.add(array); }
    static void check(boolean value, String message) { if (!value) throw new AssertionError(message); }
    static byte value(int index) { return (byte) (index * 37); }

    static byte[] probeDex() throws Exception {
        var kept = new ImmutableFieldReference(PROBE, "kept", "Ljava/lang/String;");
        // Fills the constant pool's first 255 places, so that later constants need the wide form.
        var fill = new ArrayList<Instruction>();
        for (int i = 0; i < 400; i++) {
            fill.add(new ImmutableInstruction21c(Opcode.CONST_STRING, 0, new ImmutableStringReference("text " + i)));
            fill.add(new ImmutableInstruction21c(Opcode.SPUT_OBJECT, 0, kept));
        }
        fill.add(new ImmutableInstruction10x(Opcode.RETURN_VOID));
        // Many short arrays filled from data, then the data itself. dex2jar keeps one long array as a string.
        var take = new ImmutableMethodReference("LLongMethodTest;", "take", List.of("[B"), "V");
        var build = new ArrayList<Instruction>();
        int perArray = 2 + 2 + 3 + 3, perPayload = 4 + LENGTH / 2; // in 16-bit units
        for (int array = 0; array < ARRAYS; array++) {
            build.add(new ImmutableInstruction21s(Opcode.CONST_16, 0, LENGTH));
            build.add(new ImmutableInstruction22c(Opcode.NEW_ARRAY, 0, 0, new ImmutableTypeReference("[B")));
            int at = array * perArray + 4, data = ARRAYS * perArray + 2 + array * perPayload;
            build.add(new ImmutableInstruction31t(Opcode.FILL_ARRAY_DATA, 0, data - at));
            build.add(new ImmutableInstruction35c(Opcode.INVOKE_STATIC, 1, 0, 0, 0, 0, 0, take));
        }
        build.add(new ImmutableInstruction10x(Opcode.RETURN_VOID));
        build.add(new ImmutableInstruction10x(Opcode.NOP));
        for (int array = 0; array < ARRAYS; array++) {
            var values = new ArrayList<Number>();
            for (int i = 0; i < LENGTH; i++) values.add(value(array * LENGTH + i));
            build.add(new ImmutableArrayPayload(1, values));
        }
        int access = AccessFlags.PUBLIC.getValue() | AccessFlags.STATIC.getValue();
        var pool = new DexPool(Opcodes.getDefault());
        pool.internClass(new ImmutableClassDef(PROBE, AccessFlags.PUBLIC.getValue(), "Ljava/lang/Object;", List.of(), null, Set.of(),
            List.of(new ImmutableField(PROBE, "kept", "Ljava/lang/String;", access, null, Set.of(), Set.of())),
            List.of(new ImmutableMethod(PROBE, "a", List.of(), "V", access, Set.of(), Set.of(), new ImmutableMethodImplementation(1, fill, null, null)),
                    new ImmutableMethod(PROBE, "build", List.of(), "V", access, Set.of(), Set.of(), new ImmutableMethodImplementation(3, build, null, null)))));
        var store = new MemoryDataStore();
        pool.writeTo(store);
        return Arrays.copyOf(store.getBuffer(), store.getSize());
    }

    public static void main(String[] args) throws Exception {
        System.setProperty("tvbox.lazyDex", "true");
        Path root = Files.createTempDirectory("long-method-test");
        try {
            Path jar = root.resolve("probe.jar");
            try (var zip = new ZipOutputStream(Files.newOutputStream(jar))) {
                zip.putNextEntry(new ZipEntry("classes.dex"));
                zip.write(probeDex());
            }
            try (var loader = new DexClassLoader(jar.toString(), root.toString(), "", LongMethodTest.class.getClassLoader())) {
                loader.loadClass("tvbox.LongMethodProbe").getMethod("build").invoke(null);
                check(taken.size() == ARRAYS, "arrays lost in conversion");
                for (int i = 0; i < ARRAYS * LENGTH; i++) check(taken.get(i / LENGTH)[i % LENGTH] == value(i), "value " + i + " changed in conversion");
            }
        } finally {
            try (var files = Files.walk(root)) { for (Path p : files.sorted(Comparator.reverseOrder()).toList()) Files.deleteIfExists(p); }
        }
        System.out.println("LongMethodTest passed: a method of small constants stays under the JVM's 64 KB after conversion");
    }
}

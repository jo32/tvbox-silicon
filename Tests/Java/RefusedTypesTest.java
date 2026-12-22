import dalvik.system.DexClassLoader;
import java.lang.reflect.InvocationTargetException;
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
 * 919TY calls a method of Exception on a Throwable, and merge/g9 returns an Object as a g9. The verifier refused the
 * whole class for one such value, and every source that needed it failed. Each is cast where it is used now.
 */
public final class RefusedTypesTest {
    static final String PROBE = "Ltvbox/RefusedProbe;", OBJECT = "Ljava/lang/Object;", STRING = "Ljava/lang/String;";
    static void check(boolean value, String message) { if (!value) throw new AssertionError(message); }

    static ImmutableMethod method(String name, String result, List<String> parameters, int registers, Instruction... code) {
        var types = parameters.stream().map(type -> new ImmutableMethodParameter(type, Set.of(), null)).toList();
        return new ImmutableMethod(PROBE, name, types, result, AccessFlags.PUBLIC.getValue() | AccessFlags.STATIC.getValue(), Set.of(), Set.of(),
            new ImmutableMethodImplementation(registers, List.of(code), null, null));
    }

    static byte[] probeDex() throws Exception {
        var init = new ImmutableMethod(PROBE, "<init>", List.of(), "V", AccessFlags.PUBLIC.getValue() | AccessFlags.CONSTRUCTOR.getValue(), Set.of(), Set.of(),
            new ImmutableMethodImplementation(1, List.of(
                new ImmutableInstruction35c(Opcode.INVOKE_DIRECT, 1, 0, 0, 0, 0, 0, new ImmutableMethodReference(OBJECT, "<init>", List.of(), "V")),
                new ImmutableInstruction10x(Opcode.RETURN_VOID)), null, null));
        var getMessage = new ImmutableMethodReference("Ljava/lang/Exception;", "getMessage", List.of(), STRING);
        var take = new ImmutableMethodReference(PROBE, "take", List.of(PROBE, "J", STRING), STRING);
        var compare = new ImmutableMethodReference("Ljava/lang/Comparable;", "compareTo", List.of(OBJECT), "I");
        var pool = new DexPool(Opcodes.forDexVersion(39)); // converts to classes checked against their stack map frames
        pool.internClass(new ImmutableClassDef(PROBE, AccessFlags.PUBLIC.getValue(), OBJECT, List.of(), null, Set.of(), List.of(), List.of(init,
            method("message", STRING, List.of("Ljava/lang/Throwable;"), 1,
                new ImmutableInstruction35c(Opcode.INVOKE_VIRTUAL, 1, 0, 0, 0, 0, 0, getMessage),
                new ImmutableInstruction11x(Opcode.MOVE_RESULT_OBJECT, 0), new ImmutableInstruction11x(Opcode.RETURN_OBJECT, 0)),
            method("self", PROBE, List.of(OBJECT), 1, new ImmutableInstruction11x(Opcode.RETURN_OBJECT, 0)),
            method("take", STRING, List.of(PROBE, "J", STRING), 4, new ImmutableInstruction11x(Opcode.RETURN_OBJECT, 3)),
            // The operand to cast is under a long and a String that needs no cast.
            method("under", STRING, List.of(OBJECT, "J", STRING), 4,
                new ImmutableInstruction35c(Opcode.INVOKE_STATIC, 4, 0, 1, 2, 3, 0, take),
                new ImmutableInstruction11x(Opcode.MOVE_RESULT_OBJECT, 0), new ImmutableInstruction11x(Opcode.RETURN_OBJECT, 0)),
            // A library class the archive lacks: ART lets any object pass as one until it is used.
            method("keep", OBJECT, List.of("Lgone/Library;"), 1, new ImmutableInstruction11x(Opcode.RETURN_OBJECT, 0)),
            method("missing", OBJECT, List.of(OBJECT), 1,
                new ImmutableInstruction35c(Opcode.INVOKE_STATIC, 1, 0, 0, 0, 0, 0, new ImmutableMethodReference(PROBE, "keep", List.of("Lgone/Library;"), OBJECT)),
                new ImmutableInstruction11x(Opcode.MOVE_RESULT_OBJECT, 0), new ImmutableInstruction11x(Opcode.RETURN_OBJECT, 0)),
            // Gson's date adapters: java.sql is in none of the bundled Java runtimes.
            method("time", OBJECT, List.of(), 3,
                new ImmutableInstruction21c(Opcode.NEW_INSTANCE, 0, new ImmutableTypeReference("Ljava/sql/Time;")),
                new ImmutableInstruction21s(Opcode.CONST_WIDE_16, 1, 0),
                new ImmutableInstruction35c(Opcode.INVOKE_DIRECT, 3, 0, 1, 2, 0, 0, new ImmutableMethodReference("Ljava/sql/Time;", "<init>", List.of("J"), "V")),
                new ImmutableInstruction11x(Opcode.RETURN_OBJECT, 0)),
            // An interface takes any object: no cast, so a wrong one still fails as it did.
            method("compare", "I", List.of(OBJECT, OBJECT), 2,
                new ImmutableInstruction35c(Opcode.INVOKE_INTERFACE, 2, 0, 1, 0, 0, 0, compare),
                new ImmutableInstruction11x(Opcode.MOVE_RESULT, 0), new ImmutableInstruction11x(Opcode.RETURN, 0)))));
        var store = new MemoryDataStore();
        pool.writeTo(store);
        return Arrays.copyOf(store.getBuffer(), store.getSize());
    }

    public static void main(String[] args) throws Exception {
        for (String lazy : new String[]{ "true", "false" }) run(lazy);
        System.out.println("RefusedTypesTest passed: a value the verifier refuses is cast where it is used");
    }

    static void run(String lazy) throws Exception {
        System.setProperty("tvbox.lazyDex", lazy);
        Path root = Files.createTempDirectory("refused-types-test");
        try {
            Path jar = root.resolve("probe.jar");
            try (var zip = new ZipOutputStream(Files.newOutputStream(jar))) {
                zip.putNextEntry(new ZipEntry("classes.dex"));
                zip.write(probeDex());
            }
            try (var loader = new DexClassLoader(jar.toString(), root.toString(), "", RefusedTypesTest.class.getClassLoader())) {
                Class<?> probe = loader.loadClass("tvbox.RefusedProbe");
                Object self = probe.getDeclaredConstructor().newInstance();
                check("why".equals(probe.getMethod("message", Throwable.class).invoke(null, new Exception("why"))), "message of an Exception");
                check(probe.getMethod("self", Object.class).invoke(null, self) == self, "an Object returned as the probe");
                check("text".equals(probe.getMethod("under", Object.class, long.class, String.class).invoke(null, self, 5L, "text")), "an operand under others");
                check(probe.getMethod("compare", Object.class, Object.class).invoke(null, 1, 1).equals(0), "an interface call");
                Object time = probe.getMethod("time").invoke(null);
                check(time instanceof Date && time.getClass().getName().equals("tvbox.runtime.sql.Time"), "java.sql.Time is " + time.getClass());
                check("text".equals(probe.getMethod("missing", Object.class).invoke(null, "text")), "an object passed as a missing type");
                try {
                    probe.getMethod("self", Object.class).invoke(null, "text");
                    throw new AssertionError("a String was returned as the probe");
                } catch (InvocationTargetException wrong) { check(wrong.getCause() instanceof ClassCastException, "wrong failure: " + wrong.getCause()); }
            }
        } finally {
            try (var files = Files.walk(root)) { for (Path p : files.sorted(Comparator.reverseOrder()).toList()) Files.deleteIfExists(p); }
        }
    }
}

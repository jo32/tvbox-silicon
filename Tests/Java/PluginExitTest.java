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
 * A plugin that calls System.exit, Runtime.exit or Runtime.halt fails that call and nothing else: the JVM runs inside the
 * app on iPhone, iPad and Apple TV, and the app ended with it (#9777). Without the rewrite this test's own JVM ends.
 */
public final class PluginExitTest {
    static final String PROBE = "Ltvbox/ExitProbe;";
    static void check(boolean value, String message) { if (!value) throw new AssertionError(message); }

    static ImmutableMethod method(String name, int access, int registers, Instruction... code) {
        return new ImmutableMethod(PROBE, name, List.of(), "V", access, Set.of(), Set.of(),
            new ImmutableMethodImplementation(registers, List.of(code), null, null));
    }

    /** v0 = the runtime, v1 = the status. */
    static ImmutableMethod throughRuntime(String name) {
        return method(name, AccessFlags.PUBLIC.getValue() | AccessFlags.STATIC.getValue(), 2,
            new ImmutableInstruction35c(Opcode.INVOKE_STATIC, 0, 0, 0, 0, 0, 0, new ImmutableMethodReference("Ljava/lang/Runtime;", "getRuntime", List.of(), "Ljava/lang/Runtime;")),
            new ImmutableInstruction11x(Opcode.MOVE_RESULT_OBJECT, 0),
            new ImmutableInstruction11n(Opcode.CONST_4, 1, 3),
            new ImmutableInstruction35c(Opcode.INVOKE_VIRTUAL, 2, 0, 1, 0, 0, 0, new ImmutableMethodReference("Ljava/lang/Runtime;", name, List.of("I"), "V")),
            new ImmutableInstruction10x(Opcode.RETURN_VOID));
    }

    static byte[] probeDex() throws Exception {
        var pool = new DexPool(Opcodes.getDefault());
        pool.internClass(new ImmutableClassDef(PROBE, AccessFlags.PUBLIC.getValue(), "Ljava/lang/Object;", List.of(), null, Set.of(), List.of(), List.of(
            method("system", AccessFlags.PUBLIC.getValue() | AccessFlags.STATIC.getValue(), 1,
                new ImmutableInstruction11n(Opcode.CONST_4, 0, 3),
                new ImmutableInstruction35c(Opcode.INVOKE_STATIC, 1, 0, 0, 0, 0, 0, new ImmutableMethodReference("Ljava/lang/System;", "exit", List.of("I"), "V")),
                new ImmutableInstruction10x(Opcode.RETURN_VOID)),
            throughRuntime("exit"), throughRuntime("halt"))));
        var store = new MemoryDataStore();
        pool.writeTo(store);
        return Arrays.copyOf(store.getBuffer(), store.getSize());
    }

    public static void main(String[] args) throws Exception {
        // An exit that gets through ends this JVM with the probe's status 3; `passed` tells it from a normal end.
        Path root = Files.createTempDirectory("plugin-exit-test");
        try {
            Path jar = root.resolve("probe.jar");
            try (var zip = new ZipOutputStream(Files.newOutputStream(jar))) {
                zip.putNextEntry(new ZipEntry("classes.dex"));
                zip.write(probeDex());
            }
            try (var loader = new DexClassLoader(jar.toString(), root.toString(), "", PluginExitTest.class.getClassLoader())) {
                Class<?> probe = Class.forName("tvbox.ExitProbe", true, loader);
                for (String name : List.of("system", "exit", "halt")) {
                    try { probe.getMethod(name).invoke(null); check(false, name + " returned to the plugin"); }
                    catch (InvocationTargetException refused) { check(refused.getCause() instanceof IllegalStateException, name + " failed with " + refused.getCause()); }
                }
            }
            for (var exit : List.of(System.class.getMethod("exit", int.class), Runtime.class.getMethod("halt", int.class))) {
                try { tvbox.runtime.ReflectionDiagnostics.invoke(exit, Runtime.getRuntime(), new Object[] { 3 }); check(false, exit + " returned to the plugin"); }
                catch (InvocationTargetException refused) { check(refused.getCause() instanceof IllegalStateException, exit + " failed with " + refused.getCause()); }
            }
        } finally {
            try (var files = Files.walk(root)) { for (Path p : files.sorted(Comparator.reverseOrder()).toList()) Files.deleteIfExists(p); }
        }
        System.out.println("PluginExitTest passed: a plugin's System.exit, Runtime.exit and Runtime.halt fail its own call only");
    }
}

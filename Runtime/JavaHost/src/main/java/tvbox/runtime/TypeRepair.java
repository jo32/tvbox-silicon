package tvbox.runtime;

import org.objectweb.asm.*;
import org.objectweb.asm.commons.AnalyzerAdapter;
import org.objectweb.asm.tree.*;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Casts values the JVM's verifier would refuse. One such value takes its whole class down (VerifyError), and the
 * source with it, even when the code around it never runs. They come from registers whose type was lost where
 * branches meet (919TY passes a Throwable to a method of Exception, a merge/g9 is returned as an Object) and from
 * obfuscated archives whose library classes are empty placeholders. With the cast the class loads, and only a
 * value that really is of another type fails, where it is used. Only certain refusals are cast: an interface takes
 * any object, and a type that can't be looked up is left as it is. A type the archive lacks counts as the empty
 * placeholder its loader makes (DanglingTypes).
 */
final class TypeRepair {
    private static final String OBJECT = "java/lang/Object", SPIDERS = "com/github/catvod/spider/";

    /** A class's superclass (null for Object), and whether it is an interface. */
    private record Shape(String superName, boolean isInterface) { }
    private static final Shape UNKNOWN = new Shape(null, false);
    private static final Map<String, Shape> hostShapes = new ConcurrentHashMap<>();

    private TypeRepair() { }

    static byte[] repair(byte[] bytes) {
        ClassReader reader = new ClassReader(bytes);
        if (reader.readUnsignedShort(6) < Opcodes.V1_6) return bytes; // no stack map frames to follow the types by
        // Method index -> (index among its checked instructions -> the types to cast its operands to, top first).
        Map<Integer, Map<Integer, String[]>> found = new HashMap<>();
        try { reader.accept(new Finder(reader.getClassName(), found), ClassReader.EXPAND_FRAMES | ClassReader.SKIP_DEBUG); }
        catch (RuntimeException unusual) { return bytes; } // Left for the verifier to report.
        if (found.isEmpty()) return bytes;
        ClassNode node = new ClassNode();
        reader.accept(node, ClassReader.EXPAND_FRAMES);
        for (var entry : found.entrySet()) cast(node.methods.get(entry.getKey()), entry.getValue());
        ClassWriter writer = new ClassWriter(ClassWriter.COMPUTE_MAXS);
        node.accept(writer);
        return writer.toByteArray();
    }

    private static final class Finder extends ClassVisitor {
        final String self;
        final Map<Integer, Map<Integer, String[]>> found;
        int methods = 0;
        Finder(String self, Map<Integer, Map<Integer, String[]>> found) { super(Opcodes.ASM9); this.self = self; this.found = found; }

        @Override public MethodVisitor visitMethod(int access, String method, String signature, String generic, String[] exceptions) {
            int index = methods++;
            String result = Type.getReturnType(signature).getDescriptor();
            return new AnalyzerAdapter(Opcodes.ASM9, self, access, method, signature, null) {
                int checked = 0;

                @Override public void visitMethodInsn(int opcode, String owner, String name, String descriptor, boolean isInterface) {
                    check(operands(opcode, owner, descriptor));
                    super.visitMethodInsn(opcode, owner, name, descriptor, isInterface);
                }
                @Override public void visitFieldInsn(int opcode, String owner, String name, String descriptor) {
                    check(operands(opcode, owner, descriptor));
                    super.visitFieldInsn(opcode, owner, name, descriptor);
                }
                @Override public void visitInsn(int opcode) {
                    if (opcode == Opcodes.ARETURN) check(new String[]{ result });
                    else if (opcode == Opcodes.ATHROW) check(new String[]{ "Ljava/lang/Throwable;" });
                    super.visitInsn(opcode);
                }
                private void check(String[] expected) {
                    int at = checked++;
                    if (stack == null) return; // unreachable
                    String[] casts = null;
                    int slot = stack.size();
                    for (int i = 0; i < expected.length; i++) {
                        String type = expected[i];
                        slot -= size(type);
                        if (slot < 0) return;
                        if (!type.startsWith("L") || !(stack.get(slot) instanceof String actual)) continue;
                        String wanted = type.substring(1, type.length() - 1);
                        if (!refused(actual, wanted)) continue;
                        if (casts == null) casts = new String[expected.length];
                        casts[i] = wanted;
                    }
                    if (casts != null) found.computeIfAbsent(index, key -> new HashMap<>()).put(at, casts);
                }
            };
        }
    }

    /** What an instruction takes off the stack, top first, as descriptors. Special calls' receivers are left out. */
    private static String[] operands(int opcode, String owner, String descriptor) {
        List<String> result = new ArrayList<>();
        if (descriptor.startsWith("(")) {
            for (Type argument : Type.getArgumentTypes(descriptor)) result.add(0, argument.getDescriptor());
            if (opcode == Opcodes.INVOKEVIRTUAL) result.add(Type.getObjectType(owner).getDescriptor());
        } else {
            if (opcode == Opcodes.PUTFIELD || opcode == Opcodes.PUTSTATIC) result.add(descriptor);
            if (opcode == Opcodes.PUTFIELD || opcode == Opcodes.GETFIELD) result.add(Type.getObjectType(owner).getDescriptor());
        }
        return result.toArray(String[]::new);
    }
    private static int size(String descriptor) { return descriptor.equals("J") || descriptor.equals("D") ? 2 : 1; }

    /** Whether the verifier would certainly refuse an `actual` where a `wanted` belongs (internal names). */
    private static boolean refused(String actual, String wanted) {
        if (actual.equals(wanted) || wanted.equals(OBJECT) || actual.startsWith("[")) return false;
        Shape target = shape(wanted);
        if (target == UNKNOWN || target.isInterface()) return false;
        String name = actual;
        for (int depth = 0; depth < 64; depth++) {
            Shape shape = shape(name);
            if (shape == UNKNOWN) return false;
            name = shape.superName();
            if (name == null) return true;
            if (name.equals(wanted)) return false;
        }
        return false;
    }

    /** As DexClassLoader finds classes: the host's first, except a plugin's own spider classes. */
    private static Shape shape(String name) {
        if (name.startsWith(SPIDERS)) {
            Shape own = pluginShape(name);
            if (own != UNKNOWN) return own;
        }
        Shape host = hostShapes.computeIfAbsent(name, key -> {
            try {
                Class<?> type = Class.forName(key.replace('/', '.'), false, TypeRepair.class.getClassLoader());
                Class<?> parent = type.isInterface() ? Object.class : type.getSuperclass();
                return new Shape(parent == null ? null : Type.getInternalName(parent), type.isInterface());
            } catch (ClassNotFoundException | LinkageError missing) { return UNKNOWN; }
        });
        return host != UNKNOWN ? host : pluginShape(name);
    }
    private static Shape pluginShape(String name) {
        ConstructorRepair.Declared declared = ConstructorRepair.declared(name);
        return declared == null || declared.superName() == null ? UNKNOWN : new Shape(declared.superName(), declared.isInterface());
    }

    private static void cast(MethodNode method, Map<Integer, String[]> casts) {
        int checked = 0;
        for (AbstractInsnNode insn : method.instructions.toArray()) {
            String[] operands;
            if (insn instanceof MethodInsnNode call) operands = operands(call.getOpcode(), call.owner, call.desc);
            else if (insn instanceof FieldInsnNode field) operands = operands(field.getOpcode(), field.owner, field.desc);
            else if (insn.getOpcode() == Opcodes.ARETURN || insn.getOpcode() == Opcodes.ATHROW) operands = new String[]{ "L" + OBJECT + ";" };
            else continue;
            String[] wanted = casts.get(checked++);
            if (wanted == null) continue;
            int deepest = 0;
            for (int i = 0; i < wanted.length; i++) if (wanted[i] != null) deepest = i;
            // The operands above the deepest one to cast wait in new locals; later frames don't name those.
            InsnList before = new InsnList(), after = new InsnList();
            int local = method.maxLocals;
            for (int i = 0; i < deepest; i++) {
                Type type = Type.getType(operands[i]);
                before.add(new VarInsnNode(type.getOpcode(Opcodes.ISTORE), local));
                InsnList load = new InsnList();
                load.add(new VarInsnNode(type.getOpcode(Opcodes.ILOAD), local));
                if (wanted[i] != null) load.add(new TypeInsnNode(Opcodes.CHECKCAST, wanted[i]));
                after.insert(load);
                local += type.getSize();
            }
            before.add(new TypeInsnNode(Opcodes.CHECKCAST, wanted[deepest]));
            before.add(after);
            method.instructions.insertBefore(insn, before);
        }
    }
}

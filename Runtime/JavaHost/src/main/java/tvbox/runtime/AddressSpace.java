package tvbox.runtime;

import com.sun.jna.Native;
import com.sun.jna.NativeLibrary;
import com.sun.jna.Pointer;

/**
 * Free address space, checked before a native guest starts. iOS and tvOS give an app a few GB of it,
 * shared by the Java heap, the other plugin runtimes and every thread's stack. A guest's interpreter
 * reserves a 32 MB translation buffer on its first memory map, and ends the whole app with exit(1)
 * when it can't (#563, #5611): no error comes back to Java. So ask first. Running out is an
 * OutOfMemoryError, which the host answers by closing idle plugin runtimes (their guests free their
 * buffers) and trying once more; after that it is this one source's error, not the app's.
 */
public final class AddressSpace {
    /** The translation buffer and as much again for the guest's own stack, heap and libraries. */
    public static final long GUEST = 64L << 20;
    private static final int PROT_NONE = 0, MAP_PRIVATE = 0x0002, MAP_ANON = 0x1000;

    private AddressSpace() {}

    private static final class C {
        static { Native.register(C.class, NativeLibrary.getProcess()); }
        static native Pointer mmap(Pointer address, long length, int protection, int flags, int file, long offset);
        static native int munmap(Pointer address, long length);
    }

    /** Only the embedded runtime is short of address space; a desktop host process has terabytes. */
    static void requireRoomForGuest() { requireRoom(GUEST); }

    public static void requireRoom(long bytes) {
        if (Boolean.getBoolean("tvbox.apple") && !canReserve(bytes)) {
            System.err.println("NATIVE_GUEST_NO_ADDRESS_SPACE " + HeapBudget.describe());
            throw new OutOfMemoryError("Not enough free address space to start the plugin's native code");
        }
    }

    /** True when one free block of {@code bytes} exists right now; nothing stays reserved. */
    public static boolean canReserve(long bytes) {
        try {
            Pointer block = C.mmap(null, bytes, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
            if (block == null || Pointer.nativeValue(block) == -1L) return false;
            C.munmap(block, bytes);
            return true;
        } catch (LinkageError unavailable) {
            // No way to ask: start the guest as before.
            return true;
        }
    }
}

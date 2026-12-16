import com.github.unidbg.arm.backend.AppleInterpreterFactory;
import com.github.unidbg.debugger.Debugger;
import com.github.unidbg.linux.android.AndroidARM64Emulator;
import com.sun.jna.NativeLibrary;
import java.io.File;
import java.nio.file.Files;
import java.util.List;
import tvbox.runtime.HeadlessAndroidEmulator;
import tvbox.runtime.HeapBudget;

/**
 * A native guest that cannot get its address space fails its source, not the app (crash groups 0faba4838c59,
 * 5a7b2ed6b081, 0f3debf208c7). Run by Scripts/test-guest-start-failure.sh with the iOS interpreter build of
 * Unicorn and Tests/Native/AddressSpaceShortage.c, which acts out a device with no address space left.
 * "unchecked" starts a guest the way the FTY loader did before the fix: Unicorn calls exit(1).
 * "checked" starts guests through HeadlessAndroidEmulator.start, as every path now does.
 */
public final class GuestStartFailureTest {
    private static final NativeLibrary PROCESS = NativeLibrary.getProcess();

    public static void main(String[] arguments) throws Exception {
        System.load(new File(arguments[0]).getAbsolutePath());
        System.setProperty("tvbox.apple", "true");
        File root = Files.createTempDirectory("guest-start-").toFile();
        if (arguments[1].equals("unchecked")) {
            call("tvbox_test_address_space_short", 1);
            new AndroidARM64Emulator("com.fongmi.android.tv", root, List.of(new AppleInterpreterFactory())) {
                @Override protected Debugger createConsoleDebugger() { throw new UnsupportedOperationException(); }
            };
            System.out.println("UNCHECKED_GUEST_STARTED");
            return;
        }
        call("tvbox_test_address_space_short", 1);
        try {
            HeadlessAndroidEmulator.start(root).close();
            throw new AssertionError("a guest started without address space");
        } catch (OutOfMemoryError expected) {
            // InProcessHost frees idle runtimes and tries once more on this, then answers with the source's error.
            check(HeapBudget.outOfMemory(new IllegalStateException(expected)), "the host treats it as out of memory");
            System.out.println("CHECKED_GUEST_REFUSED " + expected.getMessage());
        }
        call("tvbox_test_address_space_short", 0);
        // Room again: guests start, and each one gives back what it reserved when closed.
        long kept = 0;
        for (int i = 0; i < 20; i++) {
            call("tvbox_test_address_space_count", 1);
            var guest = HeadlessAndroidEmulator.start(root);
            long reserved = (Long) PROCESS.getFunction("tvbox_test_address_space_mapped").invoke(Long.class, new Object[0]);
            guest.close();
            long released = (Long) PROCESS.getFunction("tvbox_test_address_space_unmapped").invoke(Long.class, new Object[0]);
            call("tvbox_test_address_space_count", 0);
            if (i == 0) System.out.printf("GUEST_RESERVED %d MB, released %d MB on close%n", reserved >> 20, released >> 20);
            kept += reserved - released;
        }
        System.out.printf("GUEST_KEPT_AFTER_20 %d MB%n", kept >> 20);
        check(kept < (32L << 20), "closed guests give their translation buffers back");
        System.out.println("GuestStartFailureTest passed");
    }

    private static void call(String function, int value) {
        PROCESS.getFunction(function).invokeVoid(new Object[] { value });
    }

    private static void check(boolean condition, String what) {
        if (!condition) throw new AssertionError(what);
    }
}

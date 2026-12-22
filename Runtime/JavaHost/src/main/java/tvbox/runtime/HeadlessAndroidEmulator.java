package tvbox.runtime;

import java.io.File;
import java.util.List;
import com.github.unidbg.arm.backend.Unicorn2Factory;
import com.github.unidbg.debugger.Debugger;
import com.github.unidbg.linux.android.AndroidARM64Emulator;

/** The worker's stdin carries requests, never an interactive native debugger. */
public final class HeadlessAndroidEmulator extends AndroidARM64Emulator {
    /**
     * The only way to make a guest: on iOS and tvOS its interpreter ends the whole app with exit(1) when it
     * can't reserve its translation buffer, so the address space is checked first and a shortage is this
     * source's OutOfMemoryError (see AddressSpace). Every guest-starting path goes through here.
     */
    public static HeadlessAndroidEmulator start(File root) {
        AddressSpace.requireRoomForGuest();
        GuestFailures.listen();
        return new HeadlessAndroidEmulator(root);
    }

    private HeadlessAndroidEmulator(File root) {
        super("com.fongmi.android.tv", root, List.of(Boolean.getBoolean("tvbox.apple") ? new com.github.unidbg.arm.backend.AppleInterpreterFactory() : new Unicorn2Factory(true)));
    }
    @Override protected Debugger createConsoleDebugger() {
        throw new UnsupportedOperationException("The plugin requires an Android native operation that this runtime cannot execute.", GuestFailures.take());
    }
}

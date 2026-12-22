import tvbox.runtime.GuestFailures;
import tvbox.runtime.NativeProbe;

/** A guest that stops tells why, though unidbg only prints the reason (#8256). */
public final class GuestFailuresTest {
    public static void main(String[] arguments) throws Exception {
        GuestFailures.listen();
        var first = System.out;
        GuestFailures.listen();
        check(System.out == first, "listening twice wraps System.out once");
        check(GuestFailures.take() == null, "nothing failed yet");

        var reason = new IllegalStateException("Invalid memory read (UC_ERR_READ_UNMAPPED)");
        reason.printStackTrace(System.out);
        var other = new Throwable[1];
        var thread = new Thread(() -> other[0] = GuestFailures.take());
        thread.start();
        thread.join();
        check(other[0] == null, "another thread's guest is not blamed");
        var failure = new UnsupportedOperationException("no debugger", GuestFailures.take());
        check(failure.getCause() == reason, "the printed exception is the cause");
        check(GuestFailures.take() == null, "a reason is used once");

        var result = NativeProbe.failure(failure);
        check(result.getString("errorCode").equals("unsupported_android"), "the message people see stays the same");
        check(result.getString("error").contains("UC_ERR_READ_UNMAPPED"), "diagnostics name the reason");
        System.out.println("GuestFailuresTest passed");
    }

    private static void check(boolean condition, String what) {
        if (!condition) throw new AssertionError(what);
    }
}

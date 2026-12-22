package tvbox.runtime;

import java.io.PrintStream;

/**
 * Why a native guest stopped. unidbg prints the exception that ended the guest to System.out and then asks for its
 * console debugger without passing it on, so a plugin's failure named only the missing debugger (#8256).
 * Throwable.printStackTrace hands the exception itself to println, where it is kept for the thread that printed it.
 */
public final class GuestFailures extends PrintStream {
    private static final ThreadLocal<Throwable> LAST = new ThreadLocal<>();

    private GuestFailures(PrintStream output) { super(output, true); }

    /** Starts listening, once, on whatever System.out is now. */
    public static synchronized void listen() {
        LAST.remove();
        if (!(System.out instanceof GuestFailures)) System.setOut(new GuestFailures(System.out));
    }

    /** The exception this thread printed last, forgotten once taken. */
    public static Throwable take() {
        Throwable last = LAST.get();
        LAST.remove();
        return last;
    }

    @Override public void println(Object value) {
        if (value instanceof Throwable failure) LAST.set(failure);
        super.println(value);
    }
}

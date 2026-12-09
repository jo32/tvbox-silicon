import tvbox.runtime.AddressSpace;
import tvbox.runtime.HeapBudget;

/** A native guest starts only when its address space can be reserved; otherwise the source gets an error (#5611). */
public final class AddressSpaceTest {
    public static void main(String[] arguments) {
        long impossible = 1L << 50; // more than any process's address space
        check(AddressSpace.canReserve(AddressSpace.GUEST), "a free block is found");
        check(!AddressSpace.canReserve(impossible), "a block that cannot exist is refused");
        // Nothing stays reserved: the same question keeps its answer.
        for (int i = 0; i < 2000; i++) check(AddressSpace.canReserve(AddressSpace.GUEST), "probe " + i + " leaves nothing behind");
        // A desktop host process never refuses: it has no shortage to ask about.
        AddressSpace.requireRoom(impossible);
        System.setProperty("tvbox.apple", "true");
        AddressSpace.requireRoom(AddressSpace.GUEST);
        try {
            AddressSpace.requireRoom(impossible);
            throw new AssertionError("expected OutOfMemoryError");
        } catch (OutOfMemoryError expected) {
            // The host's recovery (close idle runtimes, try once more) keys on this.
            check(HeapBudget.outOfMemory(new IllegalStateException(expected)), "the host treats it as out of memory");
        }
        System.out.println("AddressSpaceTest passed");
    }

    private static void check(boolean condition, String what) {
        if (!condition) throw new AssertionError(what);
    }
}

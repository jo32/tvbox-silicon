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
        // Class metadata: another 64 MB block is asked for only when the reserved ones are nearly full (7392994b6b62).
        long mb = 1L << 20;
        check(!HeapBudget.needsClassBlock(10 * mb, 10 * mb), "a new runtime's first block has room");
        check(HeapBudget.needsClassBlock(45 * mb, 45 * mb), "a nearly full block needs another");
        check(!HeapBudget.needsClassBlock(70 * mb, 70 * mb), "the second block has room");
        check(!HeapBudget.needsClassBlock(45 * mb, 100 * mb), "a block stays reserved after runtimes close");
        check(HeapBudget.needsClassBlock(110 * mb, 110 * mb), "a nearly full second block needs a third");
        // With address space to spare nothing is short, whatever the metadata holds.
        check(!HeapBudget.low(), "a fresh host is not short");
        System.out.println("AddressSpaceTest passed");
    }

    private static void check(boolean condition, String what) {
        if (!condition) throw new AssertionError(what);
    }
}

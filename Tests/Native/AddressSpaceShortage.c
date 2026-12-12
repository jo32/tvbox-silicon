// Inserted into the Java test process (DYLD_INSERT_LIBRARIES) to act out an iPhone or Apple TV that is out of
// address space: once tvbox_test_address_space_short(1) is called, every anonymous mapping of 16 MB or more
// fails, as it does there. The Unicorn interpreter's 32 MB translation buffer is one, and so is the runtime's
// own check (AddressSpace). Smaller mappings still work, so the JVM keeps running.
// It also counts the anonymous mappings made and released between tvbox_test_address_space_count(1) and (0),
// to measure what one native guest reserves.
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mman.h>

static atomic_int shortage, counting;
static atomic_llong mapped, unmapped;

void tvbox_test_address_space_short(int on) { atomic_store(&shortage, on); }
void tvbox_test_address_space_count(int on) {
    if (on) { atomic_store(&mapped, 0); atomic_store(&unmapped, 0); }
    atomic_store(&counting, on);
}
long long tvbox_test_address_space_mapped(void) { return atomic_load(&mapped); }
long long tvbox_test_address_space_unmapped(void) { return atomic_load(&unmapped); }

static void *test_mmap(void *address, size_t length, int protection, int flags, int file, off_t offset) {
    int anonymous = (flags & MAP_ANON) && file == -1;
    if (anonymous && atomic_load(&shortage) && length >= ((size_t)16 << 20)) {
        fprintf(stderr, "ADDRESS_SPACE_SHORT refused %zu MB\n", length >> 20);
        return MAP_FAILED;
    }
    void *result = mmap(address, length, protection, flags, file, offset);
    if (anonymous && result != MAP_FAILED && atomic_load(&counting)) atomic_fetch_add(&mapped, (long long)length);
    return result;
}

static int test_munmap(void *address, size_t length) {
    int result = munmap(address, length);
    if (result == 0 && atomic_load(&counting)) atomic_fetch_add(&unmapped, (long long)length);
    return result;
}

__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *replacement, *original; } interposers[] = {
    { (const void *)test_mmap, (const void *)mmap },
    { (const void *)test_munmap, (const void *)munmap },
};

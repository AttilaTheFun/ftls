// Only in the instrumented wasm32 test twin. Never allocate in a hook.
// A marked block must survive the entire test. Reusing its address after
// freeing it cannot hide a different allocation at the same address.
typedef unsigned Size;
typedef struct { void *address; unsigned baseline, object; } Block;
#ifndef LEDGER_CAPACITY
#define LEDGER_CAPACITY 256
#endif
static Block live[LEDGER_CAPACITY];
static unsigned count, objects, total, created, marked;
static void require(int valid) { if (!valid) __builtin_trap(); }

static unsigned find(void *p) {
    for (unsigned i = 0; i < count; ++i) if (live[i].address == p) return i;
    return count;
}
static void *insert(void *p) {
    if (!p) return p;
    require(count < LEDGER_CAPACITY && find(p) == count);
    live[count++] = (Block){.address = p};
    ++total;
    return p;
}
static void removeBlock(unsigned index) {
    require(index < count && !live[index].baseline);
    objects -= live[index].object;
    live[index] = live[--count];
}
static void *object(void *p) {
    unsigned i = find(p);
    require(i < count && !live[i].object);
    live[i].object = 1;
    ++objects;
    ++created;
    return p;
}

extern void *__real_malloc(Size);
extern void *__real_calloc(Size, Size);
extern void *__real_realloc(void *, Size);
extern void __real_free(void *);
extern void *__real_aligned_alloc(Size, Size);
extern int __real_posix_memalign(void **, Size, Size);
extern void *__real_swift_allocObject(void *, Size, Size);
extern void *__real_swift_bufferAllocate(void *, Size, Size, void *, void *);

void *__wrap_malloc(Size n) { return insert(__real_malloc(n)); }
void *__wrap_calloc(Size n, Size size) { return insert(__real_calloc(n, size)); }
void __wrap_free(void *p) {
    if (p) removeBlock(find(p));
    __real_free(p);
}
void *__wrap___libc_malloc(Size n) { return __wrap_malloc(n); }
void *__wrap___libc_calloc(Size n, Size size) { return __wrap_calloc(n, size); }
void __wrap___libc_free(void *p) { __wrap_free(p); }

void *__wrap_aligned_alloc(Size alignment, Size n) {
    return insert(__real_aligned_alloc(alignment, n));
}
int __wrap_posix_memalign(void **out, Size alignment, Size n) {
    int status = __real_posix_memalign(out, alignment, n);
    if (status == 0) insert(*out);
    return status;
}
void *__wrap_realloc(void *p, Size n) {
    unsigned i = find(p);
    require(!p || (i < count && !live[i].object && !live[i].baseline));
    Size before = (Size)p;
    void *result = __real_realloc(p, n);
    if (!before) return insert(result);
    if (!result) {
        require(n != 0); // This libc returns a minimum-size block for zero.
        return 0;
    }
    if ((Size)result != before) {
        removeBlock(i);
        insert(result);
    }
    return result;
}

// Tag the underlying blocks returned by the two Swift object creation
// paths. The libc hook has already counted each of these blocks once.
void *__wrap_swift_allocObject(void *metadata, Size n, Size mask) {
    return object(__real_swift_allocObject(metadata, n, mask));
}
void *__wrap_swift_bufferAllocate(void *metadata, Size n, Size mask, void *context, void *error) {
    return object(__real_swift_bufferAllocate(metadata, n, mask, context, error));
}
void markBaseline(void) {
    require(!marked);
    for (unsigned i = 0; i < count; ++i) live[i].baseline = 1;
    marked = 1;
}
unsigned liveBlocks(void) { return count; }
unsigned liveObjects(void) { return objects; }
unsigned allocatedBlocks(void) { return total; }
unsigned allocatedObjects(void) { return created; }

// Test twin only. Bracket one addressor at a time. Forward to the real
// runtime and count actual callback entries, independently of requests.
typedef void (*Callback)(void *);
extern void __real_swift_once(void *, Callback, void *);
static void *token;
static Callback initializer;
static unsigned armed, requests, executions;

static void count(void *context) {
    ++executions;
    initializer(context);
}
void watch(void) {
    if (armed) __builtin_trap();
    armed = 1;
}
unsigned observed(void) {
    if (armed) __builtin_trap();
    return requests;
}
unsigned initialized(void) { return executions; }
void __wrap_swift_once(void *key, Callback body, void *context) {
    if (armed) {
        armed = 0;
        if (!key || !body || (requests && (key != token || body != initializer))) __builtin_trap();
        token = key;
        initializer = body;
    }
    if (key && key == token) {
        if (body != initializer) __builtin_trap();
        ++requests;
        __real_swift_once(key, count, context);
    } else {
        __real_swift_once(key, body, context);
    }
}

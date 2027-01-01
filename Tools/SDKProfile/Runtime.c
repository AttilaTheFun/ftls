// Freestanding ABI fixtures for the pinned WASI libc. This object is linked
// only into the offline test profile. No host API is called by a refusal.
static int guardRequested;
static int initializing = 1;
static volatile int reason;

static __attribute__((noreturn)) void deny(int code) {
    reason = code;
    __builtin_trap();
}

int refusal(void) { return reason; }

// End trusted runtime initialization before any client runs.
int seal(void) {
    if (!initializing || !guardRequested) deny(90);
    initializing = 0;
    return 1;
}

char *__wrap_getenv(const char *key) {
    if (!initializing) deny(34);
    if (!__builtin_strcmp(key, "SWIFT_DETERMINISTIC_HASHING")) return "1";
    return (char *)0;
}

int __imported_wasi_snapshot_preview1_random_get(int address, int length) {
    // __wasilibc_init_ssp handles unavailable entropy. Never report
    // success, write dummy entropy or answer an application request.
    if (initializing && !guardRequested && length == sizeof(void *)) {
        guardRequested = 1;
        return 52; // WASI ENOSYS
    }
    deny(33);
}

#define REFUSE(code, name, ...) \
    int __imported_wasi_snapshot_preview1_##name(__VA_ARGS__) { deny(code); }

REFUSE(1, args_get, int, int)
REFUSE(2, args_sizes_get, int, int)
REFUSE(3, environ_get, int, int)
REFUSE(4, environ_sizes_get, int, int)
REFUSE(5, clock_res_get, int, int)
REFUSE(6, clock_time_get, int, long long, int)
REFUSE(7, fd_close, int)
REFUSE(8, fd_fdstat_get, int, int)
REFUSE(9, fd_fdstat_set_flags, int, int)
REFUSE(10, fd_filestat_get, int, int)
REFUSE(11, fd_filestat_set_size, int, long long)
REFUSE(12, fd_filestat_set_times, int, long long, long long, int)
REFUSE(13, fd_pread, int, int, int, long long, int)
REFUSE(14, fd_prestat_get, int, int)
REFUSE(15, fd_prestat_dir_name, int, int, int)
REFUSE(16, fd_read, int, int, int, int)
REFUSE(17, fd_readdir, int, int, int, long long, int)
REFUSE(18, fd_seek, int, long long, int, int)
REFUSE(19, fd_sync, int)
REFUSE(20, fd_write, int, int, int, int)
REFUSE(21, path_create_directory, int, int, int)
REFUSE(22, path_filestat_get, int, int, int, int, int)
REFUSE(23, path_filestat_set_times, int, int, int, int, long long, long long, int)
REFUSE(24, path_link, int, int, int, int, int, int, int)
REFUSE(25, path_open, int, int, int, int, int, long long, long long, int, int)
REFUSE(26, path_readlink, int, int, int, int, int, int)
REFUSE(27, path_remove_directory, int, int, int)
REFUSE(28, path_rename, int, int, int, int, int, int)
REFUSE(29, path_symlink, int, int, int, int, int)
REFUSE(30, path_unlink_file, int, int, int)
REFUSE(31, poll_oneoff, int, int, int, int)
void __imported_wasi_snapshot_preview1_proc_exit(int status) { deny(32); }

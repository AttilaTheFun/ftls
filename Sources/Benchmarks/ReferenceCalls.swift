#if os(Linux)
import Foundation

/// Run the same client object against both providers. Swift's optimizer
/// may remove unobservable allocations and matching retain/release pairs.
/// Compare conservation per path, and count the boundary operations that
/// cannot disappear in this opaque client.
func verifyReferenceCalls(_ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("ReferenceCalls")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    func write(_ name: String, _ source: String) throws {
        try source.write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    try write("Cells.swift", #"""
        public final class Point {
            public let value: Int
            public init(_ value: Int) { self.value = value }
        }
        public final class Box {
            public let item: Point
            public init(_ item: Point) { self.item = item }
        }
        """#)
    try write("Functions.swift", #"""
        public func forward(_ p: Point) -> Point { p }
        public func unwrap(_ box: Box) -> Point { box.item }
        public func read(_ box: Box) -> Int { box.item.value }
        public func choose(_ p: Point, _ existing: Bool) -> Point {
            guard existing else { return Point(-1) }
            return p
        }
        public func checked(_ p: Point, _ fail: Bool, _ error: any Error) throws -> Point {
            let earlier = Point(1)
            if fail { throw error }
            let later = Point(2)
            if p.value > 0 { return p }
            if p.value == 0 { return earlier }
            return later
        }
        public func nested(_ p: Point, _ fail: Bool, _ error: any Error) throws -> Box {
            let prior = Box(p)
            return Box(try checked(prior.item, fail, error))
        }
        public func branch(_ p: Point, _ skip: Bool, _ fail: Bool, _ error: any Error) throws -> Box {
            return skip ? Box(p) : try nested(p, fail, error)
        }
        public func short(_ p: Point, _ test: Bool, _ fail: Bool, _ error: any Error) throws -> Point {
            if try test && checked(p, fail, error).value > 0 { return p }
            return Point(-1)
        }
        public func pick(_ box: Box, _ q: Point) -> Point {
            if q.value > 0 { return box.item }
            return q
        }
        public func sibling(_ p: Point, _ fail: Bool, _ error: any Error) throws -> Point {
            return pick(Box(p), try checked(p, fail, error))
        }
        public func sum(_ limit: Int) -> Int {
            var total = 0
            for i in 0..<limit {
                let item = Point(i)
                if item.value == 1 { continue }
                if item.value == 5 { break }
                total += item.value
            }
            return total
        }
        public func payload(_ p: Point) -> Int { p.value }
        """#)
    try write("Probe.c", #"""
        #include <stdint.h>
        #include <stdlib.h>
        #include <stdio.h>
        #include <string.h>
        #include <pthread.h>

        extern char point __asm__("$s5Cells5PointCN");
        extern char box __asm__("$s5Cells3BoxCN");
        extern void *__real_swift_allocObject(void *, size_t, size_t);
        extern void __real_swift_deallocClassInstance(void *, size_t, size_t);
        extern void *__real_swift_retain(void *);
        extern void __real_swift_release(void *);

        // A small quarantine keeps addresses unique after destruction. Ignore
        // runtime allocations that do not belong to these two test types.
        static void *alive[128], *dead[64];
        static int next, allocations, retains, releases, frees;
        static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
        static const uintptr_t pattern = UINT64_C(0x5a5a5a5a5a5a5a5a);
        static void *find(void **set, int count, void *object) {
            for (int i=0; i<count; ++i) if (set[i] == object) return set + i;
            return NULL;
        }
        void *__wrap_swift_allocObject(void *metadata, size_t size, size_t mask) {
            void *result = __real_swift_allocObject(metadata, size, mask);
            if (metadata == &point || metadata == &box) {
                if (size != 24 || mask != 7) abort();
                pthread_mutex_lock(&lock);
                void **slot = find(alive, 128, NULL);
                if (!slot) abort();
                *slot = result;
                ++allocations;
                pthread_mutex_unlock(&lock);
            }
            return result;
        }
        static void count(void *object, int *counter) {
            if (!object) return;
            pthread_mutex_lock(&lock);
            if (find(dead, 64, object)) _Exit(93);
            if (find(alive, 128, object)) ++*counter;
            pthread_mutex_unlock(&lock);
        }
        void *__wrap_swift_retain(void *object) {
            count(object, &retains);
            return __real_swift_retain(object);
        }
        void __wrap_swift_release(void *object) {
            count(object, &releases);
            __real_swift_release(object);
        }
        static void reclaim(void *object) {
            if (!object) return;
            uintptr_t payload;
            memcpy(&payload, (char *)object + 16, 8);
            if (payload != pattern) _Exit(94);
            __real_swift_deallocClassInstance(object, 24, 7);
        }
        void __wrap_swift_deallocClassInstance(void *object, size_t size, size_t mask) {
            pthread_mutex_lock(&lock);
            void **slot = find(alive, 128, object);
            if (!slot) {
                pthread_mutex_unlock(&lock);
                __real_swift_deallocClassInstance(object, size, mask);
                return;
            }
            if (size != 24 || mask != 7) abort();
            *slot = NULL;
            ++frees;
            memcpy((char *)object + 16, &pattern, 8);
            void *previous = dead[next];
            dead[next] = object;
            next = (next + 1) % 64;
            pthread_mutex_unlock(&lock);
            reclaim(previous);
        }
        void report(int tag) {
            printf("%d %d %d %d %d\n", tag, allocations, retains, releases, frees);
            fflush(stdout);
            if (allocations != frees || allocations + retains != releases) abort();
            allocations = retains = releases = frees = 0;
            for (int i=0; i<64; ++i) { reclaim(dead[i]); dead[i] = NULL; }
        }
        extern intptr_t readPayload(void *) __asm__("$s5Cells7payloadySiAA5PointCF");
        void positive(int mode) {
            void *last = dead[(next + 63) % 64];
            if (!last) abort();
            if (mode == 1 && readPayload(last) == pattern) _Exit(92);
            if (mode == 2) __wrap_swift_release(last);
            if (mode == 3) { memset((char *)last + 16, 0, 8); reclaim(last); }
            abort();
        }
        """#)
    try write("main.swift", #"""
        import Cells
        import Glibc
        @_silgen_name("report") func report(_ tag: Int32)
        @_silgen_name("positive") func positive(_ tag: Int32)
        enum Fault: Error { case first(Int) }

        @inline(never) func test(_ tag: Int, _ i: Int) throws {
            let p = Point(i)
            switch tag {
            case 0: precondition(forward(p) === p)
            case 1: precondition(choose(p, true) === p)
            case 2: precondition(choose(p, false).value == -1)
            case 3: precondition(unwrap(Box(p)) === p)
            case 4: precondition(read(Box(p)) == i)
            case 5, 6:
                do {
                    if tag == 5 { _ = try checked(p, true, Fault.first(i)) }
                    else { _ = try nested(p, true, Fault.first(i)) }
                    preconditionFailure()
                } catch Fault.first(let value) { precondition(value == i) }
            case 7:
                let q = try checked(p, false, Fault.first(i))
                precondition(q.value == (i > 0 ? i : i == 0 ? 1 : 2))
            case 8:
                let q = try nested(p, false, Fault.first(i))
                precondition(q.item.value == (i > 0 ? i : i == 0 ? 1 : 2))
            case 9: precondition(sum(20) == 9)
            case 11, 12, 13:
                do {
                    if tag == 11 { _ = try branch(p, false, true, Fault.first(i)) }
                    if tag == 12 { _ = try short(p, true, true, Fault.first(i)) }
                    if tag == 13 { _ = try sibling(p, true, Fault.first(i)) }
                    preconditionFailure()
                } catch Fault.first(let value) { precondition(value == i) }
            case 14:
                let q = try branch(p, true, true, Fault.first(i))
                precondition(q.item === p)
            case 15:
                let q = try short(p, false, true, Fault.first(i))
                precondition(q.value == -1)
            case 16:
                let q = try sibling(p, false, Fault.first(i))
                precondition(q === p)
            case 17:
                let q = try branch(p, false, false, Fault.first(i))
                precondition(q.item.value == (i > 0 ? i : i == 0 ? 1 : 2))
            case 18:
                let q = try short(p, true, false, Fault.first(i))
                precondition(q === p)
            default: preconditionFailure()
            }
        }
        @inline(never) func make(_ i: Int) -> UnsafeMutableRawPointer {
            Unmanaged.passRetained(Point(i)).toOpaque()
        }
        @inline(never) func call(_ raw: UnsafeMutableRawPointer) -> Point {
            forward(Unmanaged<Point>.fromOpaque(raw).takeUnretainedValue())
        }
        func release(_ raw: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
            Unmanaged<Point>.fromOpaque(raw!).release()
            return nil
        }
        @inline(never) func transfer(_ i: Int) {
            let raw = make(i)
            let result = call(raw)
            var worker = pthread_t()
            let start = pthread_create(&worker, nil, release, raw)
            precondition(start == 0)
            let done = pthread_join(worker, nil)
            precondition(done == 0)
            precondition(payload(result) == i)
        }
        if let argument = CommandLine.arguments.dropFirst().first {
            let raw = make(42)
            _ = release(raw)
            positive(Int32(argument)!)
        }
        for tag in 0...9 {
            for i in -500..<500 { try test(tag, i) }
            report(Int32(tag))
        }
        for i in 0..<64 { transfer(i) }
        report(10)
        for tag in 11...18 {
            for i in -500..<500 { try test(tag, i) }
            report(Int32(tag))
        }
        """#)

    try run(["clang", "-c", path("Probe.c"), "-o", path("Probe.o")])
    let wrap = ["swift_allocObject", "swift_deallocClassInstance", "swift_retain", "swift_release"]
    let linker = ["-use-ld=bfd", "-Xlinker", "-z", "-Xlinker", "separate-code"]
        + wrap.flatMap { ["-Xlinker", "--wrap=" + $0] }
    let source = [path("Cells.swift"), path("Functions.swift")]
    let interface = path("Cells.swiftinterface")
    for opt in ["-Onone", "-O"] {
        let flags = [opt, "-swift-version", "6", "-parse-as-library", "-module-name", "Cells", "-c"]
        try run(["swiftc", "-whole-module-optimization"] + flags + source + ["-o", path("stock.o")])
        try run([driver, "--compatible", "--ftls-runtime"] + flags + source +
                ["-o", path("ftls.o"), "-emit-module-interface-path", interface])
        try run(["swiftc", "-frontend", "-compile-module-from-interface", interface,
                 "-module-name", "Cells", "-o", path("Cells.swiftmodule")])
        try run(["swiftc", opt, "-swift-version", "6", "-I", dir.path, "-c", path("main.swift"),
                 "-o", path("Client.o")])
        for provider in ["stock", "ftls"] {
            let binary = path("check")
            try run(["swiftc", path("Client.o"), path(provider + ".o"), path("Probe.o"), "-o", binary] + linker)
            let output = try run([binary])
            let rows = output.split(separator: "\n").map { $0.split(separator: " ").compactMap { Int($0) } }
            guard rows.count == 19 else { throw Failure("missing ownership paths") }
            for (tag, row) in rows.enumerated() {
                guard row.count == 5, row[0] == tag, row[1] == row[4], row[1] + row[2] == row[3] else {
                    throw Failure("unbalanced class ownership at path \(tag)")
                }
            }
            // Forward, return a borrowed argument, or return a fresh owner.
            // The final case releases the caller's sole owner on a thread.
            guard rows[0][1] == 1000, rows[1][1] == 1000, rows[2][1] == 2000,
                  rows[1][2] > rows[2][2], rows[10][1] == 64 else {
                throw Failure("incorrect reference transfer")
            }
            if provider == "ftls" {
                // The throwing argument prevents the final Box from being
                // allocated. The loop visits six allocations per invocation.
                guard rows[5][1] == 2000, rows[6][1] == 3000, rows[9][1] == 7000 else {
                    throw Failure("incorrect cleanup on an early exit")
                }
                // Throwing branches, skipped calls and successful calls. The
                // first argument of pick is live across the throwing second.
                guard rows[11...18].map({ $0[1] }) == [3000, 2000, 3000, 2000, 2000, 4000, 5000, 3000] else {
                    throw Failure("incorrect allocation on a conditional or sibling path")
                }
            }
            // Read a poisoned payload through the generated function. Also
            // check that the probe catches a late release and a late write.
            for mode in 1...3 {
                let control = Process()
                control.executableURL = URL(fileURLWithPath: binary)
                control.arguments = [String(mode)]
                try control.run()
                control.waitUntilExit()
                guard control.terminationReason == .exit, control.terminationStatus == 91 + Int32(mode) else {
                    throw Failure("inactive lifetime control \(mode)")
                }
            }
            let totals = (1...4).map { i in rows.reduce(0) { $0 + $1[i] } }
            print(provider, opt, "alloc retain release dealloc", totals)
        }
    }
    print("Reference call ownership checks passed")
}
#endif

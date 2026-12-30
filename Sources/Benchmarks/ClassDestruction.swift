#if os(Linux)
import Foundation

/// Observe destruction via a separate module call. Looking at the bytes
/// just before reclamation cannot test an otherwise dead final store.
func verifyClassDestruction(_ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("Destruction")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    func write(_ name: String, _ source: String) throws {
        try source.write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    try write("Events.swift", "public func observe(_ value: Int) -> Int { value }")
    try write("Cells.swift", #"""
        import Events
        public final class Trace {
            public var value: Int
            public init(_ value: Int) { self.value = value }
            deinit { self.value = observe(value * 10 + 3) }
        }
        public final class Leaf {
            public let trace: Trace
            public init(_ trace: Trace) { self.trace = trace }
            deinit {
                let state = trace
                state.value = state.value * 10 + 2
            }
        }
        public final class Root {
            public var leaf: Leaf
            public init(_ leaf: Leaf) { self.leaf = leaf }
            deinit {
                let state = self.leaf.trace
                if state.value < 0 {
                    state.value = 4
                    return
                }
                state.value = state.value * 10 + 1
            }
        }
        public final class Owner {
            public var trace: Trace
            public init(_ trace: Trace) { self.trace = trace }
        }
        """#)
    try write("Probe.c", #"""
        #include <stdint.h>
        extern intptr_t during(intptr_t);
        intptr_t observe(intptr_t x) __asm__("__wrap_$s6Events7observeyS2iF");
        intptr_t observe(intptr_t x) { return during(x); }
        """#)
    try write("main.swift", #"""
        import Cells
        import Glibc

        nonisolated(unsafe) var owner: Owner?
        nonisolated(unsafe) var pending: UnsafeMutableRawPointer?
        nonisolated(unsafe) var keep: Trace?
        nonisolated(unsafe) var destroyer: pthread_t = 0
        nonisolated(unsafe) var observed = 0

        @_cdecl("during")
        func during(_ value: Int) -> Int {
            precondition(observed == 0)
            observed = value
            if value == 13 {
                // An old value's deinit reads the new value through its owner.
                precondition(owner!.trace.value == 2)
            } else if let pending {
                destroyer = pthread_self()
                keep = Unmanaged<Trace>.fromOpaque(pending).takeUnretainedValue()
                precondition(keep!.value * 10 + 3 == value)
                if value != 73 { keep = nil }
            }
            return value
        }

        // Keep the weak probe on heap storage even in an optimized client.
        @inline(never) func makeRoot(_ child: Leaf) -> Root { Root(child) }
        @inline(never) func clear<T>(_ owner: inout T?) { owner = nil }
        @inline(never) func change(_ box: Owner) { box.trace = Trace(2) }
        @inline(never) func round(_ mode: Int) {
            observed = 0
            var log: Trace? = Trace(mode == 1 ? -1 : 0)
            var child: Leaf? = Leaf(log!)
            var root: Root? = makeRoot(child!)
            weak let parent = root
            weak let weakLeaf = child
            weak let weakLog = log
            if mode == 2 {
                clear(&child)
                clear(&log)
                clear(&root)
            } else {
                clear(&root)
                precondition(parent == nil && weakLeaf != nil && log!.value == (mode == 1 ? 4 : 1))
                clear(&child)
                precondition(weakLeaf == nil && log!.value == (mode == 1 ? 42 : 12))
                clear(&log)
            }
            precondition(parent == nil && weakLeaf == nil && weakLog == nil)
            precondition(observed == (mode == 1 ? 423 : 123))
        }
        @inline(never) func create(_ value: Int) -> UnsafeMutableRawPointer {
            let instance = Trace(value)
            precondition(instance.value == value)
            return Unmanaged.passRetained(instance).toOpaque()
        }
        func release(_ pointer: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
            Unmanaged<Trace>.fromOpaque(pointer!).release()
            return nil
        }
        switch CommandLine.arguments.last {
        case "escape":
            pending = create(7)
            _ = release(pending)
            fatalError("unexpected resurrection")
        case "reenter":
            owner = Owner(Trace(1))
            change(owner!)
            precondition(observed == 13)
            observed = 0
            owner = nil
            precondition(observed == 23)
            print("replacement read")
        default:
            for _ in 0..<4096 { for i in 0..<3 { round(i) } }
            for _ in 0..<64 {
                observed = 0
                pending = create(5)
                var thread = pthread_t()
                precondition(pthread_create(&thread, nil, release, pending) == 0)
                precondition(pthread_join(thread, nil) == 0)
                precondition(keep == nil && observed == 53 && destroyer == thread && destroyer != pthread_self())
            }
            print("12288 lifetimes and 64 remote releases")
        }
        """#)
    func expectAbort(_ binary: String, _ argument: String, containing message: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = [argument]
        var environment = ProcessInfo.processInfo.environment
        environment["SWIFT_BACKTRACE"] = "disable"
        process.environment = environment
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let log = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationReason == .uncaughtSignal, process.terminationStatus == SIGABRT,
              log.contains(message) else { throw Failure("missing \(argument) diagnostic") }
    }

    let flags = ["-swift-version", "6", "-parse-as-library", "-c"]
    let ftls = [driver, "--compatible", "--ftls-runtime"]
    let events = flags + ["-module-name", "Events", path("Events.swift")]
    try run(["swiftc", "-enable-library-evolution"] + events +
            ["-emit-module-path", path("Events.swiftmodule"), "-o", path("Events.o")])
    try run(ftls + events + ["-emit-module-path", path("Events.ftlsmodule"), "-o", path("EventsFTLS.o")])
    try run(["clang", "-c", path("Probe.c"), "-o", path("Probe.o")])
    for opt in ["-Onone", "-O"] {
        let cells = flags + [opt, "-module-name", "Cells", path("Cells.swift")]
        try run(["swiftc", "-enable-library-evolution", "-I", dir.path] + cells +
                ["-emit-module-path", path("Cells.swiftmodule"), "-o", path("stock.o")])
        try run(ftls + cells + ["--ftls-import", path("Events.ftlsmodule"), "-o", path("ftls.o")])
        try run(["swiftc", opt, "-swift-version", "6", "-I", dir.path, "-c", path("main.swift"),
                 "-o", path("Client.o")])
        let imports = try run(["nm", "-u", path("Client.o")])
        guard imports.contains("$s5Cells5OwnerC5traceAA5TraceCvs") else {
            throw Failure("client bypassed the strong setter")
        }
        for provider in ["stock", "ftls"] {
            let binary = path("check")
            try linkNative(["swiftc", path("Client.o"), path(provider + ".o"), path("Probe.o"),
                            path("Events.o"), "-Xlinker", "--wrap=$s6Events7observeyS2iF", "-o", binary])
            guard try run([binary]) == "12288 lifetimes and 64 remote releases" else {
                throw Failure("incorrect destruction order")
            }
            try expectAbort(binary, "escape", containing: "non-zero retain count")
            // Swift 6.4 tracks the setter's access across release at -Onone.
            // FTLS ends it after the store to match optimized Swift in both modes.
            if provider == "stock" && opt == "-Onone" {
                try expectAbort(binary, "reenter", containing: "Simultaneous accesses")
            } else if try run([binary, "reenter"]) != "replacement read" {
                throw Failure("deinit failed to read the replacement")
            }
        }
    }
    print("Class destruction checks passed")
}
#endif

#if os(Linux)
import Foundation

/// Force an opaque property boundary. With a fixed-layout interface a stock
/// client can address the stored field directly, bypassing all three methods.
func verifyClassAccess(_ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("ClassAccess")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    func write(_ name: String, _ source: String) throws {
        try source.write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    try write("Cells.swift", #"""
        public final class Point {
            public var value: Int
            public init(_ value: Int) { self.value = value }
        }
        public final class Box {
            public var item: Point
            public init(_ item: Point) { self.item = item }
        }
        """#)
    try write("Access.swift", #"""
        import Cells
        public func change(_ p: Point, _ n: Int) -> Int {
            p.value = n
            return p.value
        }
        public func replace(_ b: Box, _ p: Point) -> Point {
            b.item = p
            return b.item
        }
        public func copyItem(_ b: Box, _ other: Box) -> Point {
            b.item = other.item
            return b.item
        }
        """#)
    try write("main.swift", #"""
        import Cells
        import Access
        enum Stop: Error { case now }

        @inline(never) func edit(_ x: inout Int, _ p: Point, _ kind: String) throws {
            if kind == "read" { print(p.value) }
            if kind == "write" { p.value = 33 }
            if kind == "client" { print(change(p, 33)) }
            x += 4
            if kind == "throw" { throw Stop.now }
        }
        @inline(never) func edit(_ x: inout Point, _ b: Box, _ kind: String) throws {
            if kind == "readRef" { print(b.item.value) }
            if kind == "writeRef" { b.item = Point(33) }
            if kind == "clientRef" { print(replace(b, Point(33)).value) }
            x = Point(x.value + 5)
            if kind == "throw" { throw Stop.now }
        }
        @inline(never) func check(_ kind: String) throws {
            let a = Point(0)
            let b = Point(1)
            let first = Box(a)
            let second = Box(b)
            precondition(change(a, 2) == 2)
            try edit(&a.value, a, kind)
            precondition(a.value == 6)
            do { try edit(&a.value, b, "throw"); fatalError() } catch Stop.now {}
            a.value += 1
            swap(&a.value, &b.value)
            precondition(a.value == 1 && b.value == 11)
            try edit(&first.item, first, kind)
            precondition(first.item.value == 6)
            weak var old = first.item
            do { try edit(&first.item, second, "throw"); fatalError() } catch Stop.now {}
            precondition(old == nil && first.item.value == 11)
            old = first.item
            precondition(copyItem(first, first) === old)
            swap(&first.item, &second.item)
            precondition(first.item === b && second.item === old)
            precondition(replace(first, a) === a)
            precondition(first.item === a && b.value == 11)
            precondition(copyItem(second, first) === a && old == nil)
        }
        try check(CommandLine.arguments.last!)
        print("ok")
        """#)

    func overlap(_ binary: String, _ mode: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = [mode]
        var environment = ProcessInfo.processInfo.environment
        environment["SWIFT_BACKTRACE"] = "disable"
        process.environment = environment
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let log = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let operation = mode.hasPrefix("read") ? "a read" : "a modification"
        guard process.terminationReason == .uncaughtSignal, process.terminationStatus == SIGABRT,
              log.contains("Simultaneous accesses"), log.contains("Previous access (a modification)"),
              log.contains("Current access (\(operation))") else {
            throw Failure("missing simultaneous access trap for \(mode)")
        }
    }
    for opt in ["-Onone", "-O"] {
        let flags = [opt, "-swift-version", "6", "-parse-as-library", "-c"]
        let provider = flags + ["-module-name", "Cells", path("Cells.swift")]
        try run(["swiftc", "-enable-library-evolution"] + provider +
                ["-o", path("stock.o"), "-emit-module-path", path("Cells.swiftmodule")])
        let ftls = [driver, "--compatible", "--ftls-runtime"]
        try run(ftls + provider + ["-o", path("ftls.o"), "-emit-module-path", path("Cells.ftlsmodule")])
        try run(ftls + flags + ["-module-name", "Access", "--ftls-import", path("Cells.ftlsmodule"),
                 path("Access.swift"), "-o", path("Access.o"), "-emit-module-interface-path", path("Access.swiftinterface")])
        try run(["swiftc", "-frontend", "-compile-module-from-interface", path("Access.swiftinterface"),
                 "-module-name", "Access", "-I", dir.path, "-o", path("Access.swiftmodule")])
        try run(["swiftc", opt, "-swift-version", "6", "-I", dir.path, "-c", path("main.swift"),
                 "-o", path("Client.o")])
        let client = try run(["nm", "-u", path("Client.o")])
        let access = try run(["nm", "-u", path("Access.o")])
        for property in ["$s5Cells5PointC5valueSiv", "$s5Cells3BoxC4itemAA5PointCv"] {
            guard ["g", "s", "M"].allSatisfy({ client.contains(property + $0) }),
                  ["g", "s"].allSatisfy({ access.contains(property + $0) }) else {
                throw Failure("test did not exercise \(property) across modules")
            }
        }
        for implementation in ["stock", "ftls"] {
            let binary = path("check")
            try linkNative(["swiftc", path("Client.o"), path("Access.o"), path(implementation + ".o"), "-o", binary])
            guard try run([binary, "normal"]) == "ok" else { throw Failure("incorrect mutable storage") }
            for mode in ["read", "write", "readRef", "writeRef", "client", "clientRef"] {
                try overlap(binary, mode)
            }
        }
    }
    print("Mutable class access checks passed")
}
#endif

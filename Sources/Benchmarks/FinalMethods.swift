#if os(Linux)
import Foundation

/// Compile the same provider, helper and caller across both module
/// interfaces. A stock client must obtain the real method symbols from
/// the class declaration, without an explicit linkage-name override.
func verifyFinalMethods(_ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("FinalMethods")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    func write(_ name: String, _ source: String) throws {
        try source.write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    try write("Point.swift", #"""
        public final class Point {
            public var value: Int
            public init(_ value: Int) { self.value = value }

            public func add(_ delta: Int) -> Int {
                value = value + delta
                return value
            }
            public func write(_ n: Int) { self.value = n }
            public func current() -> Int { value }
            public func choose(_ other: Point, existing: Bool) -> Point {
                if existing { return self }
                return other
            }
            public final func check(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ f: Int, _ g: Int, _ h: Int) -> Int {
                a + 2 * b + 3 * c + 4 * d + 5 * e + 6 * f + 7 * g + 8 * h
            }
            public func above(limit: Int) -> Bool { value > limit }
            public func bump(_ other: Point) -> Int {
                let delta = other.add(1)
                return add(delta)
            }
        }
        """#)
    try write("Box.swift", #"""
        public final class Box {
            public var item: Point
            public init(_ item: Point) { self.item = item }
            public func replace(_ replacement: Point) -> Point {
                let old = item
                item = replacement
                return old
            }
            public func current() -> Point { self.item }
            public func update(by: Int) -> Int { self.item.add(by) }
        }
        """#)
    try write("Access.swift", #"""
        import Cells
        public func adjust(_ a: Point, _ b: Point) -> Int {
            a.write(5)
            return a.bump(b)
        }
        public func change(_ box: Box, _ p: Point) -> Point {
            let old = box.replace(p)
            let current = box.current()
            let n = current.add(1)
            return current.choose(old, existing: current.above(limit: n))
        }
        public func many(_ p: Point) -> Int {
            p.check(1,2,3,4,5,6,7,8)
        }
        """#)
    try write("main.swift", #"""
        import Cells
        import Access
        @inline(never) func run(_ i: Int) {
            let a = Point(i)
            let b = Point(2)
            precondition(a.current() == i)
            precondition(a.add(3) == i + 3)
            a.write(5)
            precondition(a.bump(b) == 8)
            precondition(b.value == 3)
            precondition(a.choose(b, existing: true) === a && a.choose(b, existing: false) === b)
            precondition(a.check(1,2,3,4,5,6,7,8) == 204)
            precondition(a.above(limit: 7) && !a.above(limit: 8))
            let box = Box(a)
            precondition(box.current() === a)
            precondition(box.update(by: 1) == 9)
            precondition(box.replace(b) === a)
            precondition(box.replace(b) === b)
            precondition(change(box, a) === b && box.current() === a && a.value == 10)
            precondition(adjust(a, b) == 9 && b.current() == 4)
            precondition(many(a) == 204)
        }
        @inline(never) func clear<T>(_ value: inout T?) { value = nil }
        @inline(never) func checkLifetime() {
            var box: Box? = Box(Point(1))
            weak let old: Point? = box!.current()
            var held: Point? = box!.replace(Point(2))
            weak let replacement: Point? = box!.current()
            clear(&box)
            precondition(replacement == nil && held === old && held!.value == 1)
            clear(&held)
            precondition(old == nil)
        }
        for i in 0..<4096 { run(i); checkLifetime() }
        print("4096 final method passes")
        """#)
    let implementations = ["stock", "ftls"]
    for name in implementations {
        try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: false)
    }
    for opt in ["-Onone", "-O"] {
        let opts = [opt, "-swift-version", "6", "-parse-as-library", "-c"]
        let provider = opts + ["-module-name", "Cells", path("Point.swift"), path("Box.swift")]
        let client = opts + ["-module-name", "Access", path("Access.swift")]
        let stock = ["swiftc", "-whole-module-optimization"]
        let ftls = [driver, "--compatible", "--ftls-runtime"]
        try run(stock + provider + ["-o", path("stock/Cells.o"), "-emit-module-path", path("stock/Cells.swiftmodule")])
        try run(stock + client + ["-I", path("stock"), "-o", path("stock/Access.o"),
                                  "-emit-module-path", path("stock/Access.swiftmodule")])
        try run(ftls + provider + ["-o", path("ftls/Cells.o"), "-emit-module-path", path("ftls/Cells.ftlsmodule"),
                                   "-emit-module-interface-path", path("ftls/Cells.swiftinterface")])
        try run(ftls + client + ["--ftls-import", path("ftls/Cells.ftlsmodule"), "-o", path("ftls/Access.o"),
                                 "-emit-module-interface-path", path("ftls/Access.swiftinterface")])
        for module in ["Cells", "Access"] {
            try run(["swiftc", "-frontend", "-compile-module-from-interface", path("ftls/" + module + ".swiftinterface"),
                     "-module-name", module, "-I", path("ftls"), "-o", path("ftls/" + module + ".swiftmodule")])
        }
        for headers in implementations {
            let main = path(headers + "/Client.o")
            try run(["swiftc", opt, "-swift-version", "6", "-I", path(headers), "-c", path("main.swift"), "-o", main])
            for helper in implementations {
                for classes in implementations {
                    let binary = path("check")
                    try linkNative(["swiftc", main, path(helper + "/Access.o"), path(classes + "/Cells.o"), "-o", binary])
                    guard try run([binary]) == "4096 final method passes" else {
                        throw Failure("incorrect method call with \(headers) interface, \(helper) helper and \(classes) provider")
                    }
                }
            }
        }
    }
    print("Final method checks passed")
}
#endif

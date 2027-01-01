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
    try checkClassModules(dir, driver, sources: ["Point.swift", "Box.swift"], expected: "4096 final method passes")
    print("Final method checks passed")
}

func verifyClassFields(_ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("ClassFields")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    func write(_ name: String, _ source: String) throws {
        try source.write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    try write("Cells.swift", #"""
        public final class Point {
            public var value: Int
            public init(value: Int) { self.value = value }
        }
        public final class Box {
            public let first: Point
            public var count: Int
            public var last: Point
            public let limit: Int
            public init(_ end: Point, start: Point, limit stop: Int, count: Int) {
                self.limit = stop
                self.last = end
                self.count = count
                self.first = start
            }
            public func total() -> Int { return first.value + last.value + count + limit }
            public func update(_ value: Point) { self.last = value }
        }
        public final class Eight {
            public let a: Int
            public let b: Int
            public var c: Int
            public let d: Int
            public let e: Int
            public let f: Int
            public let g: Int
            public var h: Int
            public init(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ f: Int, _ g: Int, _ h: Int) {
                self.a = h
                self.b = g
                self.c = f
                self.d = e
                self.e = d
                self.f = c
                self.g = b
                self.h = a
            }
        }
        """#)
    try write("Access.swift", #"""
        import Cells
        public func make(_ first: Point, _ last: Point) -> Box {
            return Box(last, start: first, limit: 10, count: 20)
        }
        public func eight() -> Eight {
            return Eight(1, 2, 3, 4, 5, 6, 7, 8)
        }
        public func increment(_ box: Box) -> Int {
            box.last = box.first
            box.count = box.count + 1
            return box.total()
        }
        public func checked(_ value: Point, _ fail: Bool, _ error: any Error) throws -> Point {
            if fail { throw error }
            return value
        }
        public func attempt(_ value: Point, _ fail: Bool, _ error: any Error) throws -> Box {
            return Box(try checked(value, false, error), start: try checked(value, fail, error), limit: 2, count: 1)
        }
        """#)
    try write("main.swift", #"""
        import Cells
        import Access
        enum Fault: Error { case stop }
        @inline(never) func adjust(_ n: inout Int, _ other: inout Point, _ p: Point) {
            n += 2
            other = p
        }
        @inline(never) func check(_ n: Int) {
            let p = Point(value: n)
            let q = Point(value: 3)
            let b = make(p, q)
            precondition(b.first === p && b.last === q && b.limit == 10 && b.count == 20)
            precondition(b.total() == n + 33)
            precondition(increment(b) == 2 * n + 31 && b.last === p)
            adjust(&b.count, &b.last, q)
            precondition(b.count == 23 && b.last === q)
            b.update(p)
            precondition(b.total() == 2 * n + 33)
            let e = eight()
            precondition([e.a, e.b, e.c, e.d, e.e, e.f, e.g, e.h] == [8,7,6,5,4,3,2,1])
            e.h += 8
            precondition(e.h == 9 && e.c == 6)
            if n == 0 {
                let m = Array(Mirror(reflecting: b).children)
                precondition(m.map { $0.label } == ["first", "count", "last", "limit"])
                precondition((m[0].value as? Point) === p && m[1].value as? Int == 23)
                precondition((m[2].value as? Point) === p && m[3].value as? Int == 10)
            }
        }
        @inline(never) func attemptBoth(_ p: Point) {
            do { _ = try attempt(p, true, Fault.stop); fatalError() }
            catch Fault.stop {} catch { fatalError() }
            let b = try! attempt(p, false, Fault.stop)
            precondition(b.first === p && b.last === p)
        }
        @inline(never) func clear<T>(_ p: inout T?) { p = nil }
        @inline(never) func lifetimes() {
            var p: Point? = Point(value: 1)
            weak let first = p
            attemptBoth(p!)
            var b: Box? = make(p!, Point(value: 2))
            weak let last = b!.last
            clear(&p)
            precondition(first != nil && last != nil)
            b!.update(b!.first)
            precondition(first != nil && last == nil)
            clear(&b)
            precondition(first == nil)
        }
        for n in 0..<4096 { check(n); lifetimes() }
        print("4096 field passes")
        """#)
    try checkClassModules(dir, driver, sources: ["Cells.swift"], expected: "4096 field passes")
    print("Class field checks passed")
}

func verifyMainActorFinalClasses(_ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("MainActorClasses")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    func write(_ name: String, _ source: String) throws {
        try (source + "\n").write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    try write("Cells.swift", """
        @MainActor
        public final class Counter {
            public let start: Int
            public var value: Int
            public init(start: Int, value: Int) {
                self.start = start
                self.value = value
            }
            public func increment() -> Int {
                value = value + 1
                return value
            }
        }
        """)
    // A nonisolated function can read this Sendable let only in its defining module.
    try write("Initial.swift", "public func initial(_ counter: Counter) -> Int { counter.start }")
    try write("Access.swift", """
        import Cells
        @MainActor
        public final class Controller {
            public var step: Int
            public init(_ step: Int) { self.step = step }
            public func update(_ counter: Counter) -> Int {
                counter.value = counter.value + step
                return counter.increment()
            }
            public func make(_ n: Int) -> Counter { Counter(start: n, value: n) }
        }
        """)
    try write("main.swift", """
        import Cells
        import Access
        @MainActor @inline(never) func check(_ n: Int) {
            let controller = Controller(3)
            let counter = controller.make(n)
            precondition(counter.start == n && counter.value == n)
            precondition(controller.update(counter) == n + 4 && counter.value == n + 4)
            controller.step = 1
            counter.value = n + 10
            precondition(controller.update(counter) == n + 12)
            precondition(counter.increment() == n + 13 && initial(counter) == n)
        }
        for n in 0..<4096 { check(n) }
        print("4096 MainActor final class passes")
        """)
    try checkClassModules(dir, driver, sources: ["Cells.swift", "Initial.swift"],
                          expected: "4096 MainActor final class passes")
    let flags = ["-swift-version", "6", "-parse-as-library", "-module-name", "Outside"]
    for (member, source) in [
        ("start", "public func read(_ c: Counter) -> Int { c.start }"),
        ("value", "public func read(_ c: Counter) -> Int { c.value }"),
        ("value", "public func write(_ c: Counter) -> Int { c.value = 42; return 0 }"),
        ("increment", "public func call(_ c: Counter) -> Int { c.increment() }"),
        ("init", "public func make() -> Counter { Counter(start: 0, value: 0) }"),
    ] {
        try write("Outside.swift", "import Cells\n" + source)
        let outside = path("Outside.swift")
        for headers in ["stock", "ftls"] {
            try expectIsolationError(["swiftc"] + flags + ["-I", path(headers), "-typecheck", outside], member)
        }
        try expectIsolationError([driver, "--compatible", "--ftls-runtime"] + flags +
            ["--ftls-import", path("ftls/Cells.ftlsmodule"), "-c", outside, "-o", path("Outside.o")], "Counter")
    }
    print("MainActor final class checks passed")
}

func verifyClassDefaults(_ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("ClassDefaults")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    func write(_ name: String, _ source: String) throws {
        try source.write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    try write("Cells.swift", #"""
        public final class Point {
            public let origin = -9223372036854775808
            public var x: Int = 4294967297
            public let next: Int = 9223372036854775807
            public init() {}
            public func update(_ n: Int) { x = n }
        }
        public final class Box {
            public var count = -17
            public let head: Point
            public let index: Int
            public var tail: Point
            public let bias: Int = 42
            public init(_ end: Point, index: Int, first: Point) {
                self.index = index
                self.tail = end
                self.head = first
            }
        }
        """#)
    try write("Access.swift", #"""
        import Cells
        public func make(_ i: Int) -> Box {
            return Box(Point(), index: i, first: Point())
        }
        public func bump(_ p: Point) -> Int {
            p.update(p.x + 1)
            return p.x
        }
        """#)
    try write("main.swift", #"""
        import Cells
        import Access
        @inline(never) func check(_ i: Int) {
            let b = make(i)
            precondition(b.count == -17 && b.index == i && b.bias == 42)
            precondition(b.head !== b.tail)
            precondition(b.head.origin == Int.min && b.tail.next == Int.max)
            precondition(bump(b.tail) == 4294967298 && b.head.x == 4294967297)
            b.count += 1
            let p = Point()
            let other = Box(p, index: i, first: p)
            precondition(other.head === other.tail && other.count == -17)
            precondition(b.count == -16 && p.x == 4294967297)
            if i == 0 {
                let m = Array(Mirror(reflecting: b).children)
                precondition(m.map { $0.label } == ["count", "head", "index", "tail", "bias"])
                precondition(m[0].value as? Int == -16 && (m[1].value as? Point) === b.head)
            }
        }
        for i in 0..<4096 { check(i) }
        print("4096 default passes")
        """#)
    try checkClassModules(dir, driver, sources: ["Cells.swift"], expected: "4096 default passes")
    print("Class default checks passed")
}

func verifyStaticInstances(_ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("StaticInstances")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    func write(_ name: String, _ source: String) throws {
        try source.write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    try write("Cells.swift", #"""
        @MainActor
        public final class Handler {
            public static let shared = Handler()
            public static let second: Handler = Handler()
            public private(set) var value = 0
            public var revision = -17
            public init() {}
            public func bump() -> Int { value = value + 1; return value }
            public func primary() -> Handler { Handler.shared }
        }
        """#)
    try write("Access.swift", #"""
        import Cells
        @MainActor
        public final class Accessor {
            public private(set) var calls = 0
            public init() {}
            public func primary() -> Handler { Handler.shared }
            public func update() -> Int {
                calls = calls + 1
                return Handler.shared.bump()
            }
        }
        """#)
    try write("main.swift", #"""
        import Cells
        import Access
        @MainActor @inline(never) func check() {
            let helper = Accessor()
            let first = helper.primary()
            precondition(first === Handler.shared)
            precondition(first !== Handler.second)
            precondition(Handler.second.primary() === first)
            weak var alive = Handler.second
            for n in 1...4096 {
                precondition(first === helper.primary())
                // A stock client may use a fixed offset for the field after
                // a private setter. Writing it must leave value untouched.
                first.revision = -n
                precondition(helper.update() == n && first.revision == -n)
                precondition(Handler.shared.value == n && helper.calls == n)
                precondition(Handler.second.value == 0 && alive === Handler.second)
                precondition(Handler().value == 0)
            }
        }
        check()
        print("4096 static passes")
        """#)
    try checkClassModules(dir, driver, sources: ["Cells.swift"], expected: "4096 static passes")
    try write("Bad.swift", "import Cells\npublic func read() -> Handler { Handler.shared }")
    let flags = ["-swift-version", "6", "-parse-as-library", "-module-name", "Outside"]
    for headers in ["stock", "ftls"] {
        try expectIsolationError(["swiftc"] + flags + ["-I", path(headers), "-typecheck", path("Bad.swift")], "shared")
    }
    print("Static instance checks passed")
}

func verifyClassText(_ root: URL, _ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("ClassText")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func write(_ name: String, _ source: String) throws {
        try source.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    try write("Cells.swift", #"""
        @MainActor
        public final class Handler {
            public static let shared = Handler()
            public private(set) var token: String?
            public private(set) var topic = ""
            public var revision = 0
            public var user: String = ""
            public var key: String?
            public init() {}
            public func copy(_ other: Handler) {
                token = other.key
                topic = other.user
                revision = revision + 1
            }
            public func clear() {
                token = nil
                topic = ""
            }
        }
        """#)
    try write("Access.swift", #"""
        import Cells
        @MainActor
        public final class Accessor {
            public let version = 1
            public init() {}
            public func swap(_ first: Handler, _ second: Handler) {
                let a = first.user
                let b = first.key
                first.user = second.topic
                first.key = second.token
                second.user = a
                second.key = b
            }
        }
        """#)
    try write("main.swift", #"""
        import Cells
        import Access
        @MainActor @inline(never) func check() {
            let helper = Accessor()
            let first = Handler.shared
            let second = Handler()
            precondition(first.token == nil && first.key == nil && first.topic.isEmpty && first.user.isEmpty)
            precondition(Mirror(reflecting: first).children.map(\.label) == ["token","topic","revision","user","key"])
            for n in 1...4096 {
                let text = String(repeating: "\(n)🌈", count: n % 19)
                let key: String? = n % 3 == 0 ? nil : String(repeating: "hello\(n)", count: n % 8)
                first.user = text
                first.key = key
                first.copy(first)
                precondition(first.token == key && first.topic == text && first.revision == n)
                second.user = String(text.reversed())
                second.key = second.user
                second.copy(second)
                helper.swap(first, second)
                precondition(first.user == String(text.reversed()) && first.key == first.user)
                precondition(second.user == text && second.key == key)
                second.user += "!"
                second.key?.append("!")
                precondition(second.user == text + "!" && second.key == key.map { $0 + "!" })
                first.clear()
                precondition(first.token == nil && first.topic.isEmpty && first.revision == n)
            }
        }
        check()
        print("4096 string passes")
        """#)
    let runtime = dir.appendingPathComponent("Strings.o").path
    try run(["swiftc", "-parse-as-library", "-c", root.appendingPathComponent("Sources/FTLSRuntime/Strings.swift").path,
             "-o", runtime])
    try checkClassModules(dir, driver, sources: ["Cells.swift"], expected: "4096 string passes", runtime: [runtime])
    print("Stored String and optional String checks passed")
}

func verifyClassStringMethods(_ root: URL, _ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("ClassStringMethods")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func write(_ name: String, _ source: String) throws {
        try source.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    try write("Cells.swift", #"""
        @MainActor
        public final class Handler {
            public static let shared = Handler()
            public private(set) var token: String?
            public private(set) var platform = ""
            public private(set) var environment = ""
            public private(set) var topic = ""
            public var count = 0
            public init() {}
            public func update(token: String, platform: String, environment: String, topic: String) {
                self.token = token
                self.platform = platform
                self.environment = environment
                self.topic = topic
            }
            public func change(_ s: String, n: Int, _ t: String, pin: Bool) -> Int {
                if pin { topic = s } else { topic = t }
                count = n
                return count
            }
        }
        """#)
    try write("Access.swift", #"""
        import Cells
        @MainActor
        public final class Accessor {
            public let version = 1
            public init() {}
            public func rotate(_ first: Handler) {
                first.update(token: first.topic, platform: first.environment, environment: first.platform, topic: first.platform)
            }
            public func install(_ a: String, _ b: String, _ c: String, _ d: String) {
                Handler.shared.update(token: a, platform: b, environment: c, topic: d)
            }
        }
        """#)
    try write("main.swift", #"""
        import Cells
        import Access
        @MainActor @inline(never) func check() {
            let helper = Accessor()
            let item = Handler.shared
            for n in 1...4096 {
                let a = String(repeating: "\(n)🌈", count: n % 19)
                let b = String(repeating: "ab", count: n % 17)
                let c = "c\(n)"
                let d = String(repeating: "d\(n)", count: n % 13)
                helper.install(a, b, c, d)
                precondition(item.token == a && item.platform == b && item.environment == c && item.topic == d)
                helper.rotate(item)
                precondition(item.token == d && item.platform == c && item.environment == b && item.topic == b)
                let pin = n % 2 == 0
                precondition(item.change(a, n: n, d, pin: pin) == n && item.topic == (pin ? a : d))
            }
        }
        check()
        print("4096 string passes")
        """#)
    let runtime = dir.appendingPathComponent("Strings.o").path
    try run(["swiftc", "-parse-as-library", "-c", root.appendingPathComponent("Sources/FTLSRuntime/Strings.swift").path,
             "-o", runtime])
    try checkClassModules(dir, driver, sources: ["Cells.swift"], expected: "4096 string passes", runtime: [runtime])
    print("ClassStringMethods checks passed")
}

func verifyClassCallbacks(_ root: URL, _ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("ClassCallbacks")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func write(_ name: String, _ source: String) throws {
        try source.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    try write("Cells.swift", #"""
        @MainActor
        public final class Handler {
            public var onToken: (() -> Void)?
            public var count = 0
            public var text = ""
            public init() {}
            public func notify() {
                count = count + 1
                onToken?()
                count = count + 1
            }
        }
        """#)
    try write("Access.swift", #"""
        import Cells
        @MainActor
        public final class Accessor {
            public var count = 0
            public init() {}
            public func update(_ handler: Handler) {
                handler.onToken?()
                count = count + 1
            }
        }
        """#)
    try write("main.swift", #"""
        import Cells
        import Access
        final class Key { let n: Int; init(_ n: Int) { self.n = n } }
        @MainActor func clear(_ callback: inout (() -> Void)?) { callback = nil }
        @MainActor @inline(never) func check() {
            let helper = Accessor()
            let item = Handler()
            precondition(item.onToken == nil)
            item.notify()
            helper.update(item)
            precondition(item.count == 2 && helper.count == 1)
            precondition(Mirror(reflecting: item).children.map(\.label) == ["onToken","count","text"])
            for n in 1...4096 {
                weak var alive: Key?
                let text = String(repeating: "abc", count:n % 15)
                do {
                    let capture = Key(n)
                    alive = capture
                    item.onToken = { [capture, weak item] in
                        guard let item else { preconditionFailure() }
                        item.onToken = nil
                        precondition(capture === alive && capture.n == n)
                        item.text = text
                    }
                }
                precondition(alive != nil)
                if n % 2 == 0 { item.notify() } else { helper.update(item) }
                precondition(item.onToken == nil && alive == nil && item.text == text)
                item.onToken = { [weak item] in item?.text = "again" }
                item.notify()
                precondition(item.text == "again")
                clear(&item.onToken)
                precondition(item.onToken == nil)
            }
            precondition(item.count == 12290 && helper.count == 2049)
            weak var final: Key?
            do {
                let other = Handler()
                let key = Key(123)
                final = key
                other.onToken = { [key] in precondition(key.n == 123) }
            }
            precondition(final == nil)
        }
        check()
        print("4096 callback passes")
        """#)
    try checkClassModules(dir, driver, sources: ["Cells.swift"], expected: "4096 callback passes")
    print("ClassCallbacks checks passed")
}

func verifyClassDestinations(_ root: URL, _ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("ClassDestinations")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func write(_ name: String, _ source: String) throws {
        try source.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    try write("Cells.swift", #"""
        public struct Destination: Sendable, Equatable {
            public let computer: String
            public let session: String
            public init(computer: String, session: String) {
                self.computer = computer
                self.session = session
            }
        }
        @MainActor
        public final class Handler {
            public static let shared = Handler()
            public var number = 0
            public var viewing: Destination?
            public var pending: Destination?
            public var count = 0
            public init() {}
            public func save() { pending = viewing }
            public func reset() { viewing = nil; pending = nil }
        }
        """#)
    try write("Access.swift", #"""
        import Cells
        @MainActor
        public final class Accessor {
            public var count = 0
            public init() {}
            public func copy(_ item: Handler) { item.save(); count = count + 1 }
        }
        """#)
    try write("main.swift", #"""
        import Cells
        import Access
        @MainActor @inline(never) func clear(_ v: inout Destination?) { v = nil }
        @MainActor @inline(never) func check() {
            let helper = Accessor()
            let item = Handler.shared
            precondition(item.viewing == nil && item.pending == nil)
            precondition(Mirror(reflecting: item).children.map(\.label) == ["number","viewing","pending","count"])
            for n in 1...4096 {
                let address = String(repeating:"büro-\(n)",count:n % 17)
                let session = String(repeating:"🍎\(n)",count:17 - n % 17)
                let current = Destination(computer: address, session: session)
                item.number = n
                item.count = 2 * n
                item.viewing = current
                if n % 2 == 0 { item.save() } else { helper.copy(item) }
                precondition(item.pending == current)
                clear(&item.viewing)
                precondition(item.viewing == nil && item.pending == current)
                item.viewing = item.pending
                let tmp = Handler()
                tmp.pending = item.viewing
                tmp.viewing = current
                item.reset()
                precondition(item.pending == nil && item.viewing == nil && tmp.pending == current)
                precondition(item.number == n && item.count == 2 * n)
                if n % 37 == 0 { item.save() }
            }
            precondition(helper.count == 2048)
        }
        check()
        print("4096 destination passes")
        """#)
    let runtime = dir.appendingPathComponent("Runtime.o").path
    let sources = ["Strings", "Records", "EnumPayloads", "EnumCollections", "Arrays", "IntegerValues",
                   "FoundationStrings"].map { root.appendingPathComponent("Sources/FTLSRuntime/\($0).swift").path }
    try run(["swiftc", "-parse-as-library", "-whole-module-optimization", "-c"] + sources + ["-o", runtime])
    try checkClassModules(dir, driver, sources: ["Cells.swift"], expected: "4096 destination passes", runtime: [runtime])
    print("ClassDestinations checks passed")
}

func verifyClassObservers(_ root: URL, _ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("ClassObservers")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func write(_ name: String, _ source: String) throws {
        try source.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    try write("Cells.swift", #"""
        public struct Place: Sendable, Equatable {
            public let region: String
            public let room: String
            public init(region: String, room: String) { self.region = region; self.room = room }
        }
        @MainActor
        public final class Viewer {
            public static let shared = Viewer()
            public var active: Place?
            public func permits(_ data: [String: String]) -> Bool {
                guard let active else { return true }
                return !(data["region"] == active.region && data["room"] == active.room)
            }
            public func select(_ data: [String: String]) {
                guard let region = data["region"], let room = data["room"] else { return }
                let next = Place(region: region, room: room)
                active = next
            }

            public var onSelect: ((Place) -> Void)? {
                didSet {
                    if let pending, let onSelect { self.pending = nil; onSelect(pending) }
                }
            }
            private var pending: Place?
            public init() {}
            public func publish() {
                guard let active else { return }
                if let onSelect { onSelect(active) } else { pending = active }
            }
        }
        """#)
    try write("Access.swift", #"""
        import Cells
        @MainActor
        public final class Accessor {
            public var count = 0
            public init() {}
            public func test(_ data: [String: String]) -> Bool { Viewer.shared.permits(data) }
            public func apply(_ data: [String: String]) { Viewer.shared.select(data) }
        }
        """#)
    try write("main.swift", #"""
        import Cells
        import Access
        final class Marker {}
        enum Mistake: Error { case interrupted }
        @inline(never) func assign(_ slot: inout ((Place) -> Void)?, _ replacement: ((Place) -> Void)?, _ fail: Bool) throws {
            slot = replacement
            if fail { throw Mistake.interrupted }
        }
        @MainActor @inline(never)
        func run() {
            var reached = [0,0,0,0]
            for i in 0..<4096 {
                let item = Viewer.shared
                let helper = Accessor()
                let value = Place(region: String(repeating: "🔥ê", count: i % 32), room: "Room " + String(i))
                item.publish()
                let data = ["room": value.room, "region": value.region]
                precondition(helper.test(data))
                helper.apply(data)
                precondition(!helper.test(data) && helper.test(["room": value.room]))
                item.publish()
                item.active = nil
                item.onSelect = nil
                weak var lifetime: Marker?
                var calls = 0
                do {
                    let token = Marker()
                    lifetime = token
                    let send: (Place) -> Void = { [weak item] target in
                        precondition(target == value && calls == 0)
                        calls += 1
                        item!.onSelect = nil
                        item!.onSelect = { _ in fatalError("stale delivery") }
                        item!.onSelect = nil
                        precondition(lifetime === token)
                    }
                    switch i % 4 {
                    case 0: item.onSelect = send
                    case 1: try! assign(&item.onSelect, send, false)
                    case 2: try? assign(&item.onSelect, send, true)
                    default:
                        var temporary: ((Place) -> Void)? = send
                        swap(&item.onSelect, &temporary)
                    }
                    reached[i % 4] += calls
                    if calls == 0 { item.onSelect = send }
                }
                precondition(lifetime == nil && calls == 1)
                item.onSelect = { [weak item] target in
                    item!.active = nil
                    item!.onSelect = nil
                    precondition(target == value)
                    calls += 1
                }
                item.active = value
                item.publish()
                item.publish()
                precondition(calls == 2 && item.onSelect == nil)
            }
            precondition(reached == [1024, 1024, 1024, 1024])
            print("4096 observer passes")
        }
        run()
        """#)
    let runtime = dir.appendingPathComponent("Runtime.o").path
    let sources = ["Strings", "Records", "EnumPayloads", "EnumCollections", "Arrays", "IntegerValues",
                   "FoundationStrings"].map { root.appendingPathComponent("Sources/FTLSRuntime/\($0).swift").path }
    try run(["swiftc", "-parse-as-library", "-whole-module-optimization", "-c"] + sources + ["-o", runtime])
    try checkClassModules(dir, driver, sources: ["Cells.swift"], expected: "4096 observer passes", runtime: [runtime])
    print("ClassObservers checks passed")
}

private func checkClassModules(_ dir: URL, _ driver: String, sources: [String], expected: String,
                               runtime: [String] = []) throws {
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    let implementations = ["stock", "ftls"]
    for name in implementations {
        try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: false)
    }
    for opt in ["-Onone", "-O"] {
        let opts = [opt, "-swift-version", "6", "-parse-as-library", "-c"]
        let provider = opts + ["-module-name", "Cells"] + sources.map(path)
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
                    try linkNative(["swiftc", main, path(helper + "/Access.o"), path(classes + "/Cells.o"), "-o", binary] + runtime)
                    guard try run([binary]) == expected else {
                        throw Failure("incorrect class behavior with \(headers) interface, \(helper) helper and \(classes) provider")
                    }
                }
            }
        }
    }
}
#endif

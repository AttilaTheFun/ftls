import Foundation
import FTLS

/// Exercise the shipped driver twice (SwiftPM and Bazel in Tools/CI.swift).
/// The linker gets only the split objects, so an incorrect primary-file
/// relocation cannot be hidden by the whole-module image.
func verifyNativeDriver(_ temp: URL, _ driver: String, _ platform: ARM64Platform) throws {
    let dir = temp.appendingPathComponent("native module")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    func write(_ name: String, _ contents: String) throws {
        try contents.write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    let a = path("Public.swift"), b = path("Private.swift")
    try write("Public.swift", "public func scale(_ x: Int, plus y: Int) -> Int { twice(x) + y }")
    try write("Private.swift", "func twice(_ x: Int) -> Int { x * 2 }")
    try write("sources", a + "\n" + b + "\n")
    let map = [a: ["object": path("A.o"), "dependencies": path("A.d")], b: ["object": path("B.o")]]
    try JSONEncoder().encode(map).write(to: dir.appendingPathComponent("outputs.json"))
    try write("files", "-filelist \"\(path("sources"))\" -output-file-map \"\(path("outputs.json"))\"")
    try write("options", """
        -parse-as-library -module-name Numbers -c -swift-version 6 -Onone
        -emit-module-path "\(path("Numbers.ftlsmodule"))"
        -emit-module-interface-path "\(path("Numbers.swiftinterface"))"
        --ftls-manifest "\(path("coverage.json"))"
        @"\(path("files"))"
        """)
    try run([driver, "@" + path("options")])
    for mode in ["5", "6"] {
        let output = path("Mode" + mode + ".swiftinterface")
        try run([driver, "-parse-as-library", "-module-name", "Numbers", "-c",
                 "-swift-version", mode, "-emit-module-interface-path", output,
                 "-o", path("Mode" + mode + ".o"), a, b])
        let flags = try String(contentsOfFile: output, encoding: .utf8)
            .split(separator: "\n").filter { $0.hasPrefix("// swift-module-flags:") }
        guard flags.count == 1, flags[0].contains(" -swift-version \(mode) -module-name Numbers") else {
            throw Failure("native interface lost Swift language mode \(mode)")
        }
    }
    let deps = try String(contentsOfFile: path("A.d"), encoding: .utf8)
    struct Manifest: Decodable {
        struct Source: Decodable { let path: String, object: String, lines: Int, symbols: [String] }
        let compiler: String, module: String, sources: [Source]
    }
    let report = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: dir.appendingPathComponent("coverage.json")))
    guard deps.contains("native\\ module/Private.swift"), report.compiler == "FTLS", report.module == "Numbers",
          report.sources.map(\.path) == [a, b], report.sources.map(\.object) == [path("A.o"), path("B.o")],
          report.sources.allSatisfy({ $0.lines == 1 && $0.symbols.count == 1 }) else {
        throw Failure("wrong primary outputs or provenance")
    }
    struct Checked: Decodable {
        struct Source: Decodable { let object: String?, symbols: [String], declarations: [String] }
        let sources: [Source]
    }
    try run([driver, "-module-name", "Numbers", "-typecheck", "--ftls-manifest", path("checked.json"), a, b])
    let checked = try JSONDecoder().decode(Checked.self, from: Data(contentsOf: dir.appendingPathComponent("checked.json")))
    guard checked.sources.allSatisfy({ $0.object == nil }),
          checked.sources.map(\.symbols) == report.sources.map(\.symbols),
          checked.sources.map(\.declarations) == [["scale"], ["twice"]] else {
        throw Failure("typecheck manifest claimed an object or disagreed with compilation")
    }
    let api = ModuleInterface(name: "Host", platform: platform, exports: [
        .init(name: "maybe", labels: ["_"], parameters: ["UInt16"], result: "UInt16?", symbol: "official_maybe"),
        .init(name: "adjust", labels: ["_"], parameters: ["Int"], result: "Int", symbol: "official_adjust"),
    ])
    try JSONEncoder().encode(api).write(to: dir.appendingPathComponent("Host.ftlsmodule"))
    try write("Client.swift", """
        import Numbers
        import Host
        struct Offset {
            let delta: Int
            func scale(_ n: Int, plus value: Int) -> Int { n + value + delta }
        }
        struct Container {
            let Numbers: Offset
            func result() -> Int { Numbers.scale(3, plus: 4) }
        }
        public func shadowed() -> Int { Container(Numbers: Offset(delta: 5)).result() }
        public func recover(_ x: UInt16) -> UInt16 { Host.maybe(x) ?? 7 }
        public func answer(_ n: Int) -> Int { Host.adjust(Numbers.scale(n, plus: 1)) }
        """)
    try run([driver, "-module-name", "Client", "-I", dir.path, "-O", "-c", path("Client.swift"),
             "--ftls-declarations", path("Declarations.swift"), "-o", path("Client.o")])
    try write("Symbols.swift", #"""
        public func decode(_ x: Unicode.Scalar) -> UInt32? {
            switch x {
            case "0" ... "9": return x.value - 48
            case "A" ... "F": return x.value - 55
            default: return nil
            }
        }
        public func small(_ x: UInt8) -> UInt8? {
            switch x {
            case 1...255: x
            default: nil
            }
        }
        public func same(_ x: UInt16) -> UInt16? {
            if x == 0 { return nil }
            return x
        }
        public func high(_ x: UInt32) -> UInt32? {
            if x == 0 { return nil }
            return x
        }
        public func indirect(_ x: UInt32) -> UInt32 { high(x) ?? 9 }
        public func special(_ c: Unicode.Scalar) -> Bool {
            c == "\0" || ("é"..."λ").contains(c) || ("😁"..<"\u{1F610}").contains(c)
        }
        public func difference() -> Bool {
            let a: Unicode.Scalar = "Å"
            let b: Unicode.Scalar = "Å"
            return a.value != b.value
        }
        """#)
    try run([driver, "-module-name", "Symbols", "-c", path("Symbols.swift"), "-o", path("Symbols.o"),
             "--ftls-declarations", path("SymbolsAPI.swift")])
    try write("main.swift", """
        import Numbers
        @_silgen_name("official_adjust")
        public func adjust(_ n: Int) -> Int { n + 1 }
        @_silgen_name("official_maybe")
        public func maybe(_ n: UInt16) -> UInt16? { n == 0 ? nil : n }
        precondition(shadowed() == 12)
        precondition(recover(0) == 7 && recover(.max) == .max)
        precondition(small(0) == nil && small(.max) == .max)
        precondition(same(0) == nil && same(.max) == .max)
        precondition(high(0) == nil && high(.max) == .max)
        precondition(indirect(0) == 9 && indirect(.max) == .max)
        precondition(decode("F") == 15 && decode("0") == 0 && decode("f") == nil)
        precondition(difference())
        for i in 0...0x10ffff {
            guard let c = Unicode.Scalar(i) else { continue }
            let expected = i == 0 || (233...955).contains(i) || (0x1f601..<0x1f610).contains(i)
            precondition(special(c) == expected)
        }
        print(answer(20), scale(10, plus: 3))
        """)
    try linkNative(["swiftc", "-I", dir.path, path("main.swift"), path("Declarations.swift"),
             path("SymbolsAPI.swift"), path("Symbols.o"), path("Client.o"), path("A.o"), path("B.o"), "-o", path("integration")])
    guard try run([path("integration")]) == "42 23" else {
        throw Failure("Swift to FTLS to Swift native round trip failed")
    }

    let range = #"{"source":"Input.swift","module":"App","library":"Numbers","generated":"Public.swift","function":"scale","firstLine":3,"lastLine":5}"#
    try write("source-map.json", "[" + range + "]")
    let coverage = try Headless.parse([path("integration"), "--symbols-only", "--manifest", path("coverage.json"),
                                       "--source-map", path("source-map.json")])
    try coverage.run()
    try write("source-map.json", "[" + range + "," + range + "]")
    do {
        try coverage.run()
        throw Failure("duplicate coverage accepted")
    } catch let error as Failure where error.description.contains("ambiguous definition") {}

    try write("cycle", "@\"\(path("cycle"))\"")
    try write("invalid", "'unclosed")
    let base = ["-module-name", "Numbers", "-incremental", "-typecheck", a, b, "--timings"]
    try write("Conditional.swift", """
        #if ENABLED
        func enabled() -> Bool { true }
        #else
        func disabled() -> Bool { unknown }
        #endif
        """)
    let conditional = ["-incremental", "-typecheck", path("Conditional.swift")]
    var requests = [base, base, ["@" + path("cycle")], ["@" + path("invalid")],
                    ["-c", a, b, "-o", a], ["-c", a, b, "-unknown-option"],
                    ["-emit-module-path", path("Numbers.swiftmodule"), a, b], base,
                    conditional + ["-DENABLED"], conditional, conditional + ["-D", "ENABLED"]]
    let alternate = ["-module-name", "Other", "-incremental", "-typecheck", a, b, "--timings"]
    let cold = ["-module-name", "Numbers", "-typecheck", a, b, "--timings"]
    requests += [alternate, base, cold, base, alternate]
    // Eight distinct new keys must evict even the newest older key.
    requests += (0..<8).map { ["-module-name", "Fresh" + String($0), "-incremental", "-typecheck", a, b] }
    requests.append(alternate)

    // Keep the consumer's arguments, paths and source bytes identical
    // while replacing the interface in place. A cached module must not
    // hide a change to an imported result type.
    try write("Caller.swift", """
        import Numbers
        public func calculate(_ x: Int) -> Int { Numbers.scale(x, plus: 2) }
        """)
    try write("Different.swift", "public func scale(_ x: Int, plus y: Int) -> Bool { x == y }")
    let numbersInterface = path("Numbers.swiftinterface")
    let consumer = ["-module-name", "Caller", "--ftls-import", numbersInterface,
                    "-incremental", "-typecheck", path("Caller.swift"), "--timings"]
    let emit = ["-module-name", "Numbers", "-emit-module-interface-path", numbersInterface]
    let firstConsumer = requests.count
    requests += [consumer, consumer, emit + [path("Different.swift")], consumer, emit + [a, b], consumer]
    requests += ["4", "7", "bad"].map { base + ["-swift-version", $0] }
    struct Request: Encodable { let requestId: Int, arguments: [String] }
    struct Response: Decodable { let requestId: Int, exitCode: Int, output: String }
    let input = try requests.enumerated().map { i, args in
        String(decoding: try JSONEncoder().encode(Request(requestId: i + 1, arguments: args)), as: UTF8.self)
    }.joined(separator: "\n") + "\n"
    let replies = try run([driver, "--persistent_worker"], input: input).split(separator: "\n").map {
        try JSONDecoder().decode(Response.self, from: Data($0.utf8))
    }
    guard replies.map(\.requestId) == Array(1...requests.count),
          replies.prefix(firstConsumer).map(\.exitCode) == [0, 0, 1, 1, 1, 1, 1, 0, 0, 1, 0] + Array(repeating: 0, count: 14),
          replies.dropFirst(firstConsumer).map(\.exitCode) == [0, 0, 0, 1, 0, 0, 1, 1, 1],
          replies.suffix(3).allSatisfy({ $0.output.contains("expected -swift-version 5 or 6") }),
          replies[firstConsumer + 3].output.contains("Caller.swift"),
          try JSONDecoder().decode(Metrics.self, from: Data(replies[0].output.utf8)).filesParsed == 2,
          try JSONDecoder().decode(Metrics.self, from: Data(replies[1].output.utf8)).functionsReused == 2,
          replies[2].output.contains("recursive"), replies[4].output.contains("overwriting") else {
        throw Failure("persistent worker failed response, reuse or recovery checks")
    }
    for (slot, expected) in [(11, 2), (12, 0), (13, 2), (14, 0), (15, 0), (24, 2),
                             (firstConsumer, 1), (firstConsumer + 1, 0), (firstConsumer + 5, 0)] {
        let metrics = try JSONDecoder().decode(Metrics.self, from: Data(replies[slot].output.utf8))
        guard metrics.filesParsed == expected, metrics.encodingNS == 0, metrics.linkingNS == 0 else {
            throw Failure("wrong typecheck metrics at request " + String(slot + 1))
        }
    }
    print("native driver split objects, module round trip and worker passed")
}

/// Compile standard Swift declarations to a *binary* swiftmodule with
/// official Swift. Compile their actual definitions to objects only with
/// FTLS. In the opposite direction, read the official textual interface.
func verifySwiftSymbols(_ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("SwiftInterop")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    func write(_ name: String, _ contents: String) throws {
        try contents.write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    try write("Stock.swift", """
        public func offset(_ n: Int, by k: Int) -> Int { n + k }
        public func isEven(_ n: Int) -> Bool { n % 2 == 0 }
        public func increment(value: Int) -> Int { value + 1 }
        public func negate(value: Float) -> Float { -value }
        public func positive(value: Int) -> Bool { value > 0 }
        public func subtract(first: Int, second: Int) -> Int { first - second }
        public func sum(_ a: Int, _ b: Int) -> Int { a + b }
        public func constant() -> Int { 42 }
        public func discard(value: Int) {}
        """)
    try run(["swiftc", "-parse-as-library", "-swift-version", "6", "-module-name", "Stock",
             "-enable-library-evolution", "-emit-module-path", path("Stock.swiftmodule"),
             "-emit-module-interface-path", path("Stock.swiftinterface"),
             "-c", path("Stock.swift"), "-o", path("Stock.o")])
    try write("Demo.swift", """
        import Stock
        public func answer() -> Int { Stock.offset(40, by: 2) }
        public func add(_ x: Int, _ y: Int) -> Int { x + y }
        public func runDemo(_ x: Float) -> Double { Double(x) }
        public func pair(_ n: Int, plus other: Int) -> Bool { isEven(n + other) }
        public func flag(_ x: Bool) -> Bool { !x }
        public func plain(_ x: Int) -> Int { sum(x, constant()) }
        public func labeled(value: Int) -> Int { increment(value: value) }
        public func flip(value: Float) -> Float { negate(value: value) }
        public func check(value: Int) -> Bool { positive(value: value) }
        public func difference(first: Int, second: Int) -> Int { subtract(first: first, second: second) }
        public func ignore(value: Int) { discard(value: value) }
        """)
    try run(["swiftc", "-parse-as-library", "-I", dir.path, "-module-name", "Demo", "-swift-version", "6",
             "-emit-module", "-emit-module-path", path("Demo.swiftmodule"),
             "-c", path("Demo.swift"), "-o", path("Oracle.o")])
    try run([driver, "-module-name", "Demo", "--ftls-import", path("Stock.swiftinterface"),
             "-c", path("Demo.swift"), "-o", path("Demo.o")])
    // Compare the global function symbols directly. The stock reference
    // object is deliberately excluded from the final link.
    func symbols(_ object: String, _ prefix: String) throws -> Set<String> {
        let output = try run(["nm", "-g", path(object)])
        return Set(output.split(separator: "\n").compactMap { line in
            guard let field = line.split(whereSeparator: \.isWhitespace).last else { return nil }
            let symbol = field.drop(while: { $0 == "_" })
            return symbol.hasPrefix(prefix) && symbol.hasSuffix("F") ? String(symbol) : nil
        })
    }
    let expected = try symbols("Oracle.o", "$s4Demo")
    let imports = try symbols("Stock.o", "$s5Stock")
    guard expected.count == 11, imports.count == 9,
          try symbols("Demo.o", "$s4Demo") == expected,
          try symbols("Demo.o", "$s5Stock") == imports else {
        throw Failure("stock and FTLS Swift symbol sets differ")
    }
    try write("main.swift", """
        import Demo
        ignore(value: 1)
        precondition(plain(0) == 42 && labeled(value: 41) == 42)
        precondition(flip(value: 1.5) == -1.5 && check(value: 3))
        precondition(difference(first: 45, second: 3) == 42)
        print(answer(), add(19, 23), pair(15, plus: 17), flag(true), runDemo(1.5))
        """)
    try linkNative(["swiftc", "-I", dir.path, path("main.swift"), path("Demo.o"), path("Stock.o"), "-o", path("app")])
    guard try run([path("app")]) == "42 42 true false 1.5" else {
        throw Failure("stock module and FTLS symbol results differ")
    }
    #if os(Linux)
    // Compile the same module with the stock compiler for the ABI comparison.
    // The client's type metadata, reflection records and code must all link
    // using just FTLS's objects. Test two owners in one file and a third in
    // another, including word substitution in an owner and a cross-file call.
    try write("First.swift", """
        public enum DemoTools {
            public static func run(_ n: Int) -> Int { More.twice(n) }
            public static func answer() -> Int { 42 }
        }
        public enum Empty { public static func one() -> Int { 1 } }
        """)
    try write("Second.swift", """
        public enum More { public static func twice(_ n: Int) -> Int { n + n } }
        """)
    let sources = [path("First.swift"), path("Second.swift")]
    let objects = [path("First.o"), path("Second.o")]
    let outputs = Dictionary(uniqueKeysWithValues: zip(sources, objects).map { ($0, ["object": $1]) })
    try JSONEncoder().encode(outputs).write(to: dir.appendingPathComponent("split.json"))
    let flags = ["-parse-as-library", "-module-name", "DemoKit", "-swift-version", "6"]
    try run(["swiftc"] + flags + ["-whole-module-optimization", "-emit-module-path", path("DemoKit.swiftmodule"),
                                   "-c", "-o", path("Reference.o")] + sources)
    try run([driver] + flags + ["-c", "-o", path("All.o")] + sources)
    try run([driver] + flags + ["-c", "-output-file-map", path("split.json")] + sources)
    func defined(_ object: String) throws -> Set<String> {
        let output = try run(["nm", "-g", "--defined-only", path(object)])
        return Set(output.split(separator: "\n").compactMap { line in
            guard let field = line.split(whereSeparator: \.isWhitespace).last, field.hasPrefix("$s7DemoKit"), field != "$s7DemoKitMXM" else {
                return nil
            }
            return String(field)
        })
    }
    let oracle = try defined("Reference.o")
    let left = try defined("First.o"), right = try defined("Second.o")
    guard oracle.count == 13, try defined("All.o") == oracle,
          left.isDisjoint(with: right), left.union(right) == oracle else {
        throw Failure("namespace ABI symbols disagree with Swift or duplicate a split definition")
    }
    try write("main.swift", """
        import DemoKit
        func check<T>(_ type: T.Type, _ name: String) {
            precondition(String(reflecting: type) == name)
            precondition(_typeByName(_mangledTypeName(type)!) == type)
            precondition(MemoryLayout<T>.size == 0 && MemoryLayout<T>.stride == 1)
        }
        check(DemoTools.self, "DemoKit.DemoTools")
        check(Empty.self, "DemoKit.Empty")
        check(More.self, "DemoKit.More")
        precondition(DemoTools.run(21) == DemoTools.answer() && Empty.one() == 1)
        print("ok")
        """)
    try run(["swiftc", "-I", dir.path, "-c", path("main.swift"), "-o", path("Client.o")])
    for files in [[path("All.o")], objects] {
        try linkNative(["swiftc", path("Client.o"), "-o", path("client")] + files)
        guard try run([path("client")]) == "ok" else { throw Failure("Swift namespace metadata failed") }
    }
    print("ARM64 ELF namespace symbols, reflection, type lookup and split objects passed")
    #endif
    print("bidirectional Swift interface and Swift symbol round trip passed")
}

#if os(Linux)
private func verifyNamespaceConstants(_ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("LayoutKit")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    try """
        import Foundation
        enum Dimensions {
            static let glyph: CGFloat = 16
            static let gap: CGFloat = 8
            static let inset: CGFloat = 12.375
            static let wide: Double = 430.5
        }
        enum Spacing { static let value: Double = 17 }
        """.write(toFile: path("Dimensions.swift"), atomically: true, encoding: .utf8)
    // Keep the raw ABI probe independent of the module import. The addressor
    // returns Builtin.RawPointer in SIL, which cannot be spelled in Swift.
    try """
        import Foundation
        @_silgen_name("$s9LayoutKit10DimensionsO5glyph10Foundation7CGFloatVvau")
        func glyphAddress() -> UnsafePointer<CGFloat>
        @_silgen_name("$s9LayoutKit10DimensionsO5glyph10Foundation7CGFloatVvgZ")
        func glyphValue() -> CGFloat
        let pointer = glyphAddress()
        precondition(Int(bitPattern: pointer) & 7 == 0 && pointer == glyphAddress())
        precondition(pointer.pointee == glyphValue() && glyphValue() == 16)
        print("ok")
        """.write(toFile: path("Storage.swift"), atomically: true, encoding: .utf8)
    try """
        import Foundation
        @testable import LayoutKit
        @inline(never) func name<T>(_ type: T.Type) -> String { String(reflecting: type) }
        precondition(Dimensions.inset == 12.375 && Dimensions.wide == 430.5)
        print(name(Dimensions.self), name(Spacing.self), Dimensions.glyph, Dimensions.gap, Spacing.value)
        """.write(toFile: path("main.swift"), atomically: true, encoding: .utf8)
    for opt in ["-Onone", "-O"] {
        let provider = [opt, "-swift-version", "6", "-parse-as-library", "-c",
                        "-module-name", "LayoutKit", path("Dimensions.swift")]
        try run(["swiftc", "-enable-testing"] + provider +
                ["-o", path("stock.o"), "-emit-module-path", path("LayoutKit.swiftmodule")])
        try run([driver, "--compatible", "--ftls-runtime"] + provider +
                ["-o", path("ftls.o"), "-emit-module-path", path("LayoutKit.ftlsmodule")])
        try run(["swiftc", opt, "-swift-version", "6", "-I", dir.path, "-c", path("main.swift"),
                 "-o", path("Client.o")])
        try run(["swiftc", opt, "-swift-version", "6", "-c", path("Storage.swift"),
                 "-o", path("Storage.o")])
        for implementation in ["stock", "ftls"] {
            try linkNative(["swiftc", path("Storage.o"), path(implementation + ".o"), "-o", path("storage")])
            guard try run([path("storage")]) == "ok" else { throw Failure("invalid constant addressor") }
            try linkNative(["swiftc", path("Client.o"), path(implementation + ".o"), "-o", path("check")])
            guard try run([path("check")]) == "LayoutKit.Dimensions LayoutKit.Spacing 16.0 8.0 17.0" else {
                throw Failure("incorrect internal namespace storage or metadata")
            }
        }
    }
    print("Internal geometry constant and reflection checks passed")
}

private func verifyPairEnums(_ root: URL, _ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("Pairs")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    try """
        public struct Selection: Hashable {
            public var device: String
            public var id: String
        }
        """.write(toFile: path("Row.swift"), atomically: true, encoding: .utf8)
    try """
        enum Choice: Hashable { case empty, some(Selection) }
        enum Reverse: Hashable { case some(Selection), empty }
        enum Path: Hashable {
            case base(String)
            case pair(left: String, right: String)
            case alias(String)
        }
        public func matches(_ a: String, _ b: String, _ c: String, _ d: String) -> Bool {
            let left: Choice = Choice.some(Selection(device: a, id: b))
            let right: Choice = Choice.some(Selection(device: c, id: d))
            return left != .empty && right == left
        }
        """.write(toFile: path("Choices.swift"), atomically: true, encoding: .utf8)
    try #"""
        @testable import Pairs
        @inline(never) func expected(_ tag: Int, _ payload: Selection?) -> Int {
            var h = Hasher()
            h.combine(tag)
            if let row = payload {
                h.combine(row.device)
                h.combine(row.id)
            }
            return h.finalize()
        }
        @inline(never) func verify<T: Hashable>(_ values: [T], _ tags: [Int], _ rows: [Selection?]) {
            precondition(MemoryLayout<T>.size == 32 && MemoryLayout<T>.alignment == 8)
            precondition(MemoryLayout<T??>.size == 32)
            precondition(_typeByName(_mangledTypeName(T.self)!) == T.self)
            let boxes = values.map { $0 as Any }
            var copies = values
            for i in values.indices {
                let a = boxes[i] as! T
                let erased = boxes[i] as! any Hashable
                let hash = expected(tags[i], rows[i])
                var h = Hasher()
                a.hash(into: &h)
                precondition(h.finalize() == hash && erased.hashValue == hash)
                let children = Mirror(reflecting: a).children
                if let row = rows[i] {
                    precondition(children.count == 1 && children.first?.label == "some")
                    precondition(children.first?.value as? Selection == row)
                } else { precondition(children.isEmpty) }
                for j in values.indices {
                    let b = copies[j]
                    precondition((a == b) == (rows[i] == rows[j]))
                    let nested: [T??] = [nil, .some(nil), .some(.some(a)), .some(.some(b))]
                    precondition(nested[0] == nil && nested[1] != nil && nested[1]! == nil)
                    precondition(nested[2]!! == a && nested[3]!! == b)
                    copies[j] = a
                    precondition(copies[j] == a)
                    copies[j] = b
                }
            }
            precondition(Set(values).count == Set(rows).count && values == copies)
        }
        let texts = ["", "Café", "Cafe\u{301}", "tea", String(repeating: "salt", count: 300), "💫"]
        let rows: [Selection?] = [nil] + texts.flatMap { x in texts.map { Selection(device: x, id: $0) } }
        let choices = rows.map { $0.map(Choice.some) ?? .empty }
        let reversed = rows.map { $0.map(Reverse.some) ?? .empty }
        let tags = rows.map { $0 == nil ? 0 : 1 }
        verify(choices, tags, rows)
        verify(reversed, tags.map { 1 - $0 }, rows)
        struct Guarded<T> { var value: T; var tail: UInt8 }
        @inline(never) func verifyPaths<T: Hashable>(_ values: [T], _ ids: [Int], _ hashes: [Int]) {
            precondition(MemoryLayout<T>.size == 33 && MemoryLayout<T>.stride == 40)
            precondition(MemoryLayout<T??>.size == 33 && MemoryLayout<Guarded<T>>.size == 34)
            precondition(_typeByName(_mangledTypeName(T.self)!) == T.self)
            var boxes: [Any] = values
            var guarded = values.map { Guarded(value: $0, tail: 71) }
            for i in values.indices {
                let a = boxes[i] as! T
                var h = Hasher()
                a.hash(into: &h)
                precondition(h.finalize() == hashes[i] && (boxes[i] as! any Hashable).hashValue == hashes[i])
                for j in values.indices {
                    let b = guarded[j].value
                    precondition((a == b) == (ids[i] == ids[j]))
                    let nested: [T??] = [nil, .some(nil), .some(.some(a)), .some(.some(b))]
                    precondition(withUnsafeBytes(of: nested[0]) { $0[32] } == 254)
                    precondition(withUnsafeBytes(of: nested[1]) { $0[32] } == 255)
                    precondition(nested[2]!! == a && nested[3]!! == b)
                    guarded[j].value = a
                    precondition(guarded[j].tail == 71 && guarded[j].value == a)
                    guarded[j].value = b
                    boxes[j] = a
                    precondition(boxes[j] as! T == a)
                    boxes[j] = b
                }
            }
            precondition(Set(values).count == Set(ids).count)
        }
        let long = String(repeating: "Ä🧭", count: 64)
        let paths: [Path] = [.base(""), .pair(left: "", right: ""), .alias(""), .base(long), .alias(long),
                             .pair(left: long, right: ""), .pair(left: "", right: long),
                             .pair(left: "Café", right: long), .pair(left: "Cafe\u{301}", right: long), .base(long)]
        let ids = [0, 1, 2, 3, 4, 5, 6, 7, 7, 3]
        var hashes = [Int]()
        for (i, x) in paths.enumerated() {
            let mirror = Mirror(reflecting: x)
            precondition(mirror.displayStyle == .enum && mirror.children.count == 1)
            let child = mirror.children.first!
            var h = Hasher()
            switch x {
            case .base(let s):
                h.combine(0)
                h.combine(s)
                precondition(child.label == "base" && child.value as? String == s)
            case .pair(let a, let b):
                h.combine(1)
                h.combine(a)
                h.combine(b)
                let tuple = Mirror(reflecting: child.value)
                precondition(child.label == "pair" && tuple.displayStyle == .tuple)
                precondition(tuple.children.map(\.label) == ["left", "right"])
                precondition(tuple.children.compactMap { $0.value as? String } == [a, b])
            case .alias(let s):
                h.combine(2)
                h.combine(s)
                precondition(child.label == "alias" && child.value as? String == s)
            }
            let hash = h.finalize()
            hashes.append(hash)
            precondition(x.hashValue == hash)
            var direct = Hasher()
            x.hash(into: &direct)
            precondition(direct.finalize() == hash)
            for j in paths.indices { precondition((x == paths[j]) == (ids[i] == ids[j])) }
        }
        verifyPaths(paths, ids, hashes)
        for i in choices.indices {
            precondition(choices[i].hashValue == expected(tags[i], rows[i]))
            precondition(reversed[i].hashValue == expected(1 - tags[i], rows[i]))
            for j in choices.indices {
                let equal = rows[i] == rows[j]
                precondition((choices[i] == choices[j]) == equal && (reversed[i] == reversed[j]) == equal)
                if let a = rows[i], let b = rows[j] {
                    precondition(matches(a.device, a.id, b.device, b.id) == equal)
                }
            }
        }
        print("ok")
        """#.write(toFile: path("main.swift"), atomically: true, encoding: .utf8)
    let runtime = root.appendingPathComponent("Sources/FTLSRuntime")
    let files = try FileManager.default.contentsOfDirectory(at: runtime, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "swift" }.map(\.path).sorted()
    try run(["swiftc", "-parse-as-library", "-module-name", "FTLSRuntime", "-whole-module-optimization",
             "-c", "-o", path("Runtime.o")] + files)
    let sources = [path("Choices.swift"), path("Row.swift")]
    let objects = [path("Choices.o"), path("Row.o")]
    let map = Dictionary(uniqueKeysWithValues: zip(sources, objects.map { ["object": $0] }))
    try JSONEncoder().encode(map).write(to: URL(fileURLWithPath: path("map.json")))
    let flags = ["-parse-as-library", "-module-name", "Pairs", "-c"]
    let compile = [driver, "--compatible", "--ftls-runtime"] + flags
    try run(compile + sources + ["-o", path("Whole.o"), "-emit-module-interface-path", path("Pairs.swiftinterface")])
    let interface = try String(contentsOfFile: path("Pairs.swiftinterface"), encoding: .utf8)
    guard !interface.contains("Choice"), !interface.contains("Reverse"), !interface.contains("Path") else {
        throw Failure("internal payload enum leaked into the public interface")
    }
    try run(compile + ["-output-file-map", path("map.json")] + sources)
    for mode in ["-Onone", "-O"] {
        try run(["swiftc", mode, "-enable-testing", "-whole-module-optimization"] + flags + sources +
                ["-o", path("Stock.o"), "-emit-module-path", path("Pairs.swiftmodule")])
        try run(["swiftc", mode, "-I", dir.path, "-c", path("main.swift"), "-o", path("Client.o")])
        for inputs in [[path("Stock.o")], [path("Whole.o"), path("Runtime.o")], objects + [path("Runtime.o")]] {
            try linkNative(["swiftc", path("Client.o"), "-o", path("client")] + inputs)
            guard try run([path("client")]) == "ok" else { throw Failure("pair enum check failed") }
        }
    }
    print("Internal Hashable payload enum witnesses, layout and reflection passed")
}

private func verifyPayloadConversion(_ root: URL, _ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("PayloadABI")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    let source = """
        public enum Value: Equatable {
            case empty, flag(Bool), number(Double), text(String), list([Value]), table([String: Value])
        }
        public struct Edit: Equatable {
            public enum Limit: Equatable { case count(Int), reset, unknown(Value) }
            public var label: String?
            public var lower: Limit?
            public var labels: Labels?
            public var upper: Limit?
            public init(label: String? = nil, lower: Limit? = nil, upper: Limit? = nil) {
                self.label = label
                self.lower = lower
                self.upper = upper
            }
            public init(value: Value) {
                self.init()
                if case .text(let text) = value { labels = Labels(title: text) }
                lower = .unknown(value)
            }
            public var value: Value {
                if let lower, case .unknown(let value) = lower { return value }
                return .empty
            }
            public static func label(_ group: Labels) -> Edit {
                var item = Edit()
                item.labels = group
                return item
            }
        }
        public struct Details: Codable, Equatable {
            public var title: String
            public var first: String
            public var second: String
            public var last: String
            public init(title: String, first: String, second: String, last: String) {
                self.title = title
                self.first = first
                self.second = second
                self.last = last
            }
        }
        public struct Revision: Equatable {
            public enum Limit: Equatable { case count(Int), reset, unknown(Value) }
            public var label: String?
            public var first: Labels?
            public var details: Details?
            public var bound: Limit?
            public var names: [String]?
            public var second: Labels?
            public init(label: String? = nil, bound: Limit? = nil) {
                self.label = label
                self.bound = bound
            }
            public static func update(_ group: Labels, second: Bool) -> Revision {
                var item = Revision()
                if second { item.second = group } else { item.first = group }
                return item
            }
            public static func withNames(_ names: [String]? = nil) -> Revision {
                var item = Revision()
                item.names = names
                return item
            }
        }
        public struct Preferences: Equatable {
            public var title = ""
            public var state = State()
            public init() {}
            public struct State: Equatable {
                public var user: String
                public var labels = Labels()
                public var level: Int?
                public init(user: String = "", level: Int? = nil) {
                    self.user = user
                    self.level = level
                }
            }
        }
        public struct Labels: Codable, Equatable {
            public var title: String
            public var first: String
            public var second: String
            public init(title: String = "", first: String = "", second: String = "") {
                self.title = title + "!"
                self.first = first
                self.second = second
            }
        }
        public struct Fields: Hashable {
            public let first: String
            public let second: String
            public let third: String
            public init?(_ s: String) {
                guard Self.issue(s) == nil else { return nil }
                first = s
                second = s + "2"
                third = s + "3"
            }
            public static func issue(_ s: String) -> String? { s.isEmpty ? "empty" : nil }
            public var warning: String? { first == "skip" ? nil : second }
            public var again: Fields { Fields(third)! }
        }
        public enum Input: Equatable { case empty, text(String), number(Int) }
        public enum ResultValue: Equatable {
            case count(items: Int)
            case error(String)
            public init?(from input: Input) {
                switch input {
                case .empty: return nil
                case .number(let n): self = .count(items: n)
                case .text(let s): self = .error(s)
                }
            }
        }
        """
    let client = """
        import Payloads
        precondition(MemoryLayout<Edit>.size == 105 && MemoryLayout<Edit>.stride == 112)
        precondition(MemoryLayout<Edit>.offset(of: \\.labels) == 40)
        precondition(MemoryLayout<Edit>.offset(of: \\.upper) == 88)
        print(MemoryLayout<Revision>.size, MemoryLayout<Revision>.stride,
              MemoryLayout<Revision>.offset(of: \\.first)!, MemoryLayout<Revision>.offset(of: \\.details)!,
              MemoryLayout<Revision>.offset(of: \\.bound)!, MemoryLayout<Revision>.offset(of: \\.names)!,
              MemoryLayout<Revision>.offset(of: \\.second)!)
        precondition(MemoryLayout<Labels?>.size != MemoryLayout<Details?>.size)
        func equal<T: Equatable>(_ a: T, _ b: T) -> Bool { a == b }
        for n in 0..<100 {
            let s = String(repeating: String(n), count: 32)
            let projected = Edit(value: .text(s))
            precondition(projected.value == .text(s) && projected.labels?.title == s + "!")
            let nested = Value.table(["items": .list([.text(s)])])
            let missing = Revision.withNames()
            let empty = Revision.withNames([])
            precondition(missing.names == nil && empty.names == [] && !equal(missing, empty))
            var original = Revision.withNames([s, s + " tail"])
            original.bound = .unknown(nested)
            original.second = Labels(title: s)
            var copied = [original, empty]
            var independent = Revision.withNames([String(s), s + " tail"])
            independent.bound = .unknown(nested)
            independent.second = Labels(title: s)
            precondition(equal(copied[0], independent) && copied[0] == independent)
            copied[0].names?[1] = s + " changed"
            precondition(!equal(copied[0], original) && copied[0] != independent)
            precondition(original.names == [s, s + " tail"] && copied[0].second == original.second)
            copied[1] = copied[0]
            copied[0].names = nil
            precondition(copied[1].names == [s, s + " changed"] && copied[0].bound == original.bound)
            let record = Edit(value: nested)
            precondition(record.value == nested && record.labels == nil)
            let left = Revision.update(Labels(title: s), second: false)
            let right = Revision.update(Labels(title: s), second: true)
            precondition(left.first?.title == s + "!" && left.second == nil)
            precondition(right.first == nil && right.second?.title == s + "!")
            precondition(left != right && !equal(left, right))
            var both = left
            both.second = right.second
            both.bound = .unknown(nested)
            var duplicate = Revision(bound: .unknown(nested))
            duplicate.first = Labels(title: s)
            duplicate.second = Labels(title: s)
            precondition(both == duplicate && equal(both, duplicate))
            // Only the middle child has a fourth string. Detect a reused
            // child descriptor in the copy, destroy and equality witnesses.
            both.details = Details(title: s, first: s, second: s, last: s + " tail")
            precondition(both != duplicate && !equal(both, duplicate))
            var saved = [both]
            saved.append(duplicate)
            duplicate = saved[0]
            duplicate.details?.last = s + " changed"
            precondition(both != duplicate && !equal(both, duplicate))
            both.details = nil
            precondition(both == saved[1] && equal(both, saved[1]))
            precondition(saved[0].details?.last == s + " tail")
            precondition(duplicate.details?.last == s + " changed")
            saved.removeAll()
            precondition(duplicate.details?.last == s + " changed")
            duplicate.details = nil
            precondition(both == duplicate && equal(both, duplicate))
            duplicate.second?.second = s
            precondition(both != duplicate && !equal(both, duplicate))
            precondition(both.second?.second == "" && duplicate.first?.second == "")
            duplicate.second = nil
            precondition(both != duplicate && !equal(both, duplicate))
            duplicate.bound = nil
            precondition(duplicate == left && equal(duplicate, left))
            duplicate.first = nil
            precondition(duplicate == Revision() && equal(duplicate, Revision()))
            precondition(left.first?.title == s + "!" && both.second?.title == s + "!")
            let edit = Edit.label(Labels(title: s))
            var copy = edit
            copy.labels?.first = s
            precondition(edit != copy && !equal(edit, copy))
            copy.lower = .unknown(nested)
            copy.upper = .count(n)
            var other = Edit(lower: .unknown(nested), upper: .count(n))
            other.labels = Labels(title: s, first: s)
            precondition(other == copy && equal(other, copy))
            copy.labels = nil
            precondition(other != copy && !equal(other, copy))
            let initial = Preferences()
            var changed = initial
            precondition(initial.state.labels.title == "!")
            changed.state = Preferences.State(user: s, level: n)
            changed.state.labels.first = s
            precondition(changed.state.labels.first == s && changed.state.level == n)
            precondition(changed != initial && initial.state.labels.first.isEmpty)
            let fields = Fields(s)!
            let dictionary = [fields: n]
            precondition(dictionary[Fields(s)!] == n && Fields("") == nil)
            precondition(Fields.issue(s) == nil && Fields.issue("") == "empty")
            precondition(fields.again.first == s + "3" && fields.warning == s + "2")
            precondition(Fields("skip")!.warning == nil)
            precondition(ResultValue(from: .empty) == nil)
            precondition(ResultValue(from: .text(s)) == .error(s))
            let result = ResultValue(from: .number(n))!
            precondition(result == .count(items: n))
            let payload = Mirror(reflecting: result).children.first!
            let field = Mirror(reflecting: payload.value).children.first!
            precondition(field.label == "items" && field.value as? Int == n)
        }
        print("ok")
        """
    try source.write(toFile: path("Payloads.swift"), atomically: true, encoding: .utf8)
    try client.write(toFile: path("main.swift"), atomically: true, encoding: .utf8)
    try run([driver, "--compatible", "--ftls-runtime", "-module-name", "Payloads", "-parse-as-library",
             "-emit-module-interface-path", path("Payloads.swiftinterface"), "-c", path("Payloads.swift"), "-o", path("Payloads.o")])
    let runtime = root.appendingPathComponent("Sources/FTLSRuntime")
    let files = try FileManager.default.contentsOfDirectory(at: runtime, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "swift" }.map(\.path).sorted()
    try linkNative(["swiftc", "-j4", "-I", dir.path, path("main.swift"), path("Payloads.o"), "-o", path("client")] + files)
    // Compile the same client against a separate stock module, so a
    // matching declaration alone cannot hide an offset or stride error.
    try FileManager.default.createDirectory(atPath: path("stock"), withIntermediateDirectories: false)
    try run(["swiftc", "-parse-as-library", "-emit-module", "-module-name", "Payloads",
             "-emit-module-path", path("stock/Payloads.swiftmodule"), "-c", path("Payloads.swift"),
             "-o", path("stock/Payloads.o")])
    try linkNative(["swiftc", "-I", path("stock"), path("main.swift"), path("stock/Payloads.o"),
                    "-o", path("stock/client")])
    let reference = try run([path("stock/client")])
    guard reference.hasSuffix("ok"), try run([path("client")]) == reference else {
        throw Failure("payload layout, conversion or reflection differs from stock Swift")
    }
}
#endif

func verifyNativeStrings(_ root: URL, _ temp: URL, _ driver: String) throws {
    #if os(Linux)
    try verifyNamespaceConstants(temp, driver)
    try verifyPairEnums(root, temp, driver)
    try verifyPayloadConversion(root, temp, driver)
    #endif
    let dir = temp.appendingPathComponent("StringABI")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    // Compile the same mutations into the FTLS library and into the
    // stock Swift client. Each state transition appends a decimal digit.
    let order = """
        import Foundation
        public func traceOrderToken(_ input: String, _ tag: String) -> String? {
            let text = Array("\\(input)")
            let token = Array(tag)
            guard text.count >= token.count else { return nil }
            for start in 0...(text.count - token.count) where Array(text[start..<start + token.count]) == token {
                let rest = text[(start + token.count)...].drop { $0.isNumber }
                guard rest.first == ":" else { return nil }
                let digits = text[(start + token.count)...].prefix { $0.isNumber }
                return String(digits) + "|" + String(rest.dropFirst().drop { $0 == " " })
            }
            return nil
        }
        public func traceOrderIndices(_ input: String, _ skip: Int) -> String {
            let values = Array(input)
            let tail = values.dropFirst(skip)
            let part = tail[..<tail.endIndex].drop(while: { c in c.isNumber })
            let fresh = Array(part)
            if part.isEmpty { return String(part.startIndex) }
            let first = part[part.startIndex...part.startIndex]
            guard first == part[...part.startIndex], part[part.startIndex] == fresh[0] else { return "mismatch" }
            return "\\(part.startIndex):\\(part.endIndex):\\(fresh.startIndex):" + String(first)
        }
        public func traceOrderSearch(_ text: String) -> String {
            let tail = text.dropFirst()
            guard let first = tail.firstIndex(where: { !$0.isWhitespace }),
                  let last = tail.lastIndex(where: { !$0.isWhitespace }) else { return "" }
            let part = tail[first...last]
            guard let marker = part.firstIndex(where: \\.isNumber) else { return String(part) }
            return String(text[first..<marker]) + String(part[marker...].prefix(while: \\.isNumber))
        }
        public func traceOrderJoin(_ text: String, _ count: Int) -> String {
            let pieces = text.components(separatedBy: "/")
            return pieces.dropLast(count).joined(separator: pieces[1])
        }
        public func traceOrderMeasure(_ text: String, _ key: String) -> Int {
            let components = text.components(separatedBy: key)
            guard let marker = text.range(of: key) else { return components.count }
            return components.count + text[marker.upperBound...].utf8.count + text.utf8.count
        }
        public func traceOrderBounds(_ text: String, _ skip: Bool) -> String {
            let parts = text.dropFirst().split(separator: "/", omittingEmptySubsequences: skip)
            guard parts.count > 1 else { return "" }
            let part = parts[1]
            return String(text[..<part.startIndex]) + "|" + String(text[part.endIndex...])
        }
        public func traceOrderSplit(_ text: String) -> String {
            let parts = text.dropFirst().split(separator: "🎨", omittingEmptySubsequences: false)
            guard parts.count >= 2 else { return "" }
            let fields = parts[1].split(separator: "/", omittingEmptySubsequences: true)
            guard let part = fields.last, let marker = part.range(of: "=") else { return "" }
            return String(text[marker.upperBound...])
        }
        public func traceOrderLoop(_ text: String) -> String {
            let parts = text.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            for field in parts {
                if let marker = field.firstIndex(of: "=") { return String(text[..<marker]) }
            }
            return ""
        }
        func traceOrderValid(_ field: Substring) -> Bool {
            !field.isEmpty && field != "?"
        }
        public func traceOrderTail(_ text: String) -> String {
            let parts = text.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.dropFirst().allSatisfy(traceOrderValid),
                  let i = parts.firstIndex(where: { !$0.isEmpty }) else { return "-" }
            return parts[(i + 1)...].joined(separator: "/")
        }
        public func traceOrderSlice(_ text: String) -> String {
            var value = Substring(text)
            guard let marker = value.range(of: "=") else { return "" }
            value = value.dropFirst()
            return String(value[marker.upperBound...])
        }
        public func traceOrderBase(_ text: String) -> String {
            guard let marker = text.firstIndex(of: "=") else { return "" }
            let value = Substring(text).dropFirst()
            return String(value[..<marker])
        }
        public func traceOrderBack(_ text: String) -> String {
            let value = Substring(text).dropFirst()
            guard let marker = value.firstIndex(of: "=") else { return "" }
            return String(text[marker...])
        }
        public func traceOrderReslice(_ text: String) -> String {
            var value = Substring(text).dropFirst()
            guard let marker = value.range(of: "=") else { return "" }
            value = value[marker.upperBound...]
            guard let last = value.firstIndex(of: "&") else { return "" }
            return String(text[...last])
        }
        enum Item: Equatable {
            case number(Int)
            case nested([String: Item])
        }

        struct Trace {
            var log: Int
            mutating func key() -> String { log = log * 10 + 1; return "k" }
            mutating func item() -> Item { log = log * 10 + 2; return .number(log) }
            mutating func index() -> Int { log = log * 10 + 3; return 0 }
            mutating func value() -> Int { log = log * 10 + 4; return log }
        }
        public func traceOrder() -> Int {
            var t = Trace(log: 0)
            var dict: [String: Item] = [:]
            dict[t.key()] = t.item()
            var array: [Int] = [0]
            array[t.index()] = t.value()
            array.append(t.value())
            var tree: [Item] = []
            tree.append(t.item())
            guard let x = dict["k"] else { return -1 }
            guard case .number(let saved) = x else { return -2 }
            guard case .number(let last) = tree[0] else { return -3 }
            // Each stored number is a prefix of the final call sequence.
            if saved != t.log / 10000 || array[0] != t.log / 100 { return -4 }
            if array[1] != t.log / 10 || last != t.log { return -5 }
            return t.log
        }
        """
    let literals = ###"""
        public func traceOrderLines(_ name: String?) -> String {
            """
            Message “\(name ?? "the agent")”…
              before \("nested \(name ?? "fallback")") after

            #if false
            // text /* not a comment
            joined \
            lines \t \u{1F642} "quotes" \\
            """
        }
        public func traceOrderRaw(_ name: String) -> String {
            ##"""
            "quoted" \n \#(name) \##(name) #if true
             \##n\##t \##("more \(name)") // /*
            """##
        }
        public func traceOrderNested(_ name: String?) -> String {
            "Text \("“\(name ?? "none")”") // /* #if \(")")"
        }
        """###
    let common = order + "\n" + literals
    let library = common + "\n" + #"""
        public func characterRange(_ bounds: String, _ closed: Bool) -> Bool {
            let slice = Substring(bounds)
            guard let lower = slice.first, let upper = slice.last else { return false }
            if closed { return (lower...upper).contains(lower) }
            return (lower..<upper).contains(lower)
        }
        func isToken(_ c: Character) -> Bool {
            ("a"..."z").contains(c) || ("0"..<"9").contains(c)
        }
        func allowed(_ value: Substring) -> Bool {
            value.allSatisfy { isToken($0) || $0 == "-" }
        }
        public func scalarToken(_ text: String) -> Bool {
            text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        }
        public func scalarLimit(_ text: String, _ limit: UInt32) -> Bool {
            text.unicodeScalars.allSatisfy { item in item.value < limit }
        }
        public func scalarQuotients(_ text: String, _ numerator: UInt32) -> Bool {
            text.unicodeScalars.allSatisfy { numerator / $0.value == 1 }
        }
        public func tokenSuffix(_ s: String) -> Bool {
            let suffix = s.dropFirst()
            return allowed(suffix) && suffix.contains { $0.isLetter }
        }
        private struct PairReader {
            let digits: [Unicode.Scalar]
            var position: Int
            func current() -> Unicode.Scalar? {
                position < digits.count ? digits[position] : nil
            }
            func digit(_ c: Unicode.Scalar) -> UInt32? {
                switch c {
                case "0" ... "9": return c.value - 48
                default: return nil
                }
            }
            mutating func read() -> UInt32? {
                func pair() -> UInt32? {
                    var value: UInt32 = 0
                    for _ in 0..<2 {
                        guard let c = current(), let d = digit(c) else { return nil }
                        value = value * 10 + d
                        position += 1
                    }
                    return value
                }
                guard let a = pair(), let b = pair() else { return nil }
                return a * 100 + b
            }
        }
        public func scanDigits(_ text: String) -> Int {
            var reader = PairReader(digits: Array(text.unicodeScalars), position: 0)
            while true {
                guard let n = reader.read() else { return -1 - reader.position }
                if n != 0 { return Int(n) }
            }
        }
        enum Branch: Equatable {
            case absent
            case count(Int)
            case flag(Bool)
            case ratio(Double)
            case text(String)
            case label(String)
            case list([Branch])
            case map([String: Branch])
        }

        func score(_ item: Branch) -> Int {
            switch item {
            case .absent: return -1
            case .flag(let enabled): return enabled ? 8 : 1
            case .count(let n): return n
            case .ratio(let n): return n == 3.5 ? 3 : -1
            case .text(let text): return text.count
            case .label(let text): return text.count + 2
            case .list(let list): return list.count + score(list[0])
            case .map(let map): return map.count + score(map["path"] ?? .absent)
            }
        }

        public func inspect(_ text: String, _ n: Int) -> Int {
            var list: [Branch] = [.text(text), .ratio(3.5), .flag(true), .count(n)]
            let old = list
            list.append(.label(text))
            if old.count != 4 || list == old || list[0] == list[4] { return -10 }
            var map: [String: Branch] = ["path": .list(list)]
            let saved = map
            map["path"] = .map(saved)
            map["one"] = .absent
            if saved == map || map["missing"] != nil || saved["path"] != .list(list) { return -11 }
            let nested = Branch.map(map)
            let copy = nested
            if copy != nested { return -12 }
            return score(nested) + score(list[1]) + score(list[2]) + score(list[3]) + score(list[4])
        }
        func display(_ node: Branch) -> String {
            switch node {
            case .ratio(let n):
                if n == n.rounded() && abs(n) < 1e15 { return String(Int64(n)) }
                return String(n)
            case .text(let t): return t
            case .list(let children):
                return children.map { $0.displayText() }.joined(separator: ",")
            case .map(let fields):
                let parts = fields.map { "\($0.key)=\($0.value.displayText())" }
                return parts.joined(separator: ";")
            default: return "-"
            }
        }
        extension Branch {
            func displayText() -> String { display(self) }
        }
        public func report(_ text: String, _ n: Double) -> String {
            let tree = Branch.map(["items": .list([.text(text), .ratio(n), .ratio(n.rounded(.towardZero))])])
            return display(tree)
        }
        public func matching(_ c: UInt32) -> String {
            let scalar = Unicode.Scalar(c)
            var result = "x"
            if scalar == "a" { result.append("b") }
            if "c" != scalar { result.append("d") }
            switch scalar {
            case "a", "c": result.append("!")
            case nil: result.append("?")
            default: result.append(".")
            }
            return result
        }
        enum Link: String, CaseIterable {
            case local, remote = "remote-link"
            static let legacy = "older connection type"
            static var everyName: [String] { allCases.map(\.rawValue) + [legacy] }
        }
        public func linkNames(_ legacy: Bool) -> [String] {
            if legacy { return Link.everyName }
            return Link.allCases.map { link in link.rawValue }
        }
        public func raw(_ remote: Bool) -> String {
            let value: Link = remote ? .remote : .local
            return value.rawValue
        }
        public func sameText(_ x: String, _ y: String) -> Bool { x == y }
        public func echo(_ x: String) -> String { x }
        public func pick(_ a: String, _ b: String) -> String { a < b ? a : b }
        public func starts(_ text: String) -> Bool {
            !text.isEmpty && text.hasPrefix("A") && text.contains("-") && text.hasSuffix("ß")
        }
        public func width(_ text: String) -> Int { text.count }
        public func fifteen() -> String { "0123456789abcde" }
        public func unicode() -> String { "abcdefghi😊" }
        public func label(_ name: String?, _ suffix: String?) -> String {
            guard let name, !name.isEmpty, let suffix = possible(suffix ?? "") else { return "none" }
            if let lower = possible(name), lower.split(separator: ".").count < 3 {
                return "\(name) (\(suffix))"
            }
            return name
        }
        public func describe(_ value: String, _ n: Int8, _ wide: UInt64, _ flag: Bool) -> String {
            "📱\(value):\(n) \(wide) \(flag) \\(\(echo("(\(value))")))"
        }
        public func scalarEscape(_ input: String) -> String {
            var output = ""
            for c in input.unicodeScalars {
                switch c {
                case "\n": output += "\\n"
                case "\t": output += "\\t"
                case "\"": output += "\\\""
                case "\\": output += "\\\\"
                default:
                    if c.value < 32 {
                        let digits = String(c.value, radix: 16)
                        output += "\\u" + String(repeating: "0", count: 4 - digits.count) + digits
                    } else {
                        output.unicodeScalars.append(c)
                    }
                }
            }
            return output
        }
        public func scalarSlice(_ input: String, _ lower: Int, _ upper: Int) -> String {
            let scalars = Array(input.unicodeScalars)
            var result = ""
            result.unicodeScalars.append(contentsOf: scalars[lower..<upper])
            return result
        }
        public func scalarMatch(_ input: String, _ literal: String, _ start: Int) -> Bool {
            let text = Array(input.unicodeScalars)
            let pattern = Array(literal.unicodeScalars)
            guard start >= 0, start + pattern.count <= text.count else { return false }
            for (offset, scalar) in pattern.enumerated() where text[start + offset] != scalar {
                return false
            }
            return true
        }
        public func numericText(_ input: String) -> String {
            guard let n = Double(input) else { return "invalid" }
            return String(n)
        }
        public func signedDigits(_ number: Int64, _ base: Int) -> String {
            String(number, radix: base, uppercase: true)
        }
        public func unsignedDigits(_ number: UInt64) -> String { String(number, radix: 16) }
        public func scalarCode(_ code: UInt32) -> String {
            guard let item = Unicode.Scalar(code) else { return "invalid" }
            var text = ""
            text.unicodeScalars.append(Unicode.Scalar(8))
            text.unicodeScalars.append(item)
            return text
        }
        public func escaped() -> String { "12345678901234😊\0x\n\t\u{1F30D}more text" }
        public func joinFive(_ a: String, _ b: String, _ c: String, _ d: String, _ e: String) -> String {
            a + b + c + d + e
        }
        public func nested(_ a: String) -> String { joinFive(a, " ", a, " ", a) }
        public func joined(_ a: String, _ b: String) -> String {
            let first = echo(a)
            var text = first + "\n\n"
            text += b
            return text
        }
        public func sameStart(_ a: String, _ b: String) -> Bool {
            a.split(separator: "/").first == b.split(separator: "/").first
        }
        public func normalize(_ a: String) -> String {
            a.replacing("\\n", with: " ").split(whereSeparator: \.isWhitespace).joined(separator: "|")
        }
        public func samePrefix(_ a: String, _ b: String) -> Bool { a.prefix(2) == b.prefix(2) }
        public func stripped(_ value: String) -> String {
            var path = value
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            return path
        }
        public func roundTrip(_ s: String) -> String {
            let bytes = Array(s.utf8)
            return String(decoding: bytes, as: UTF8.self)
        }
        public func repaired(_ b: [UInt8]) -> String { String(decoding: b, as: UTF8.self) }
        struct Message {
            var title: String
            var content: [UInt8]
            mutating func append(_ other: String) {
                title += other
                content.append(65)
            }
        }
        func make(_ value: String) -> Message {
            Message(title: value.uppercased(), content: Array(value.utf8))
        }
        public func rendered(_ a: String, _ b: String) -> String {
            var text = make(a)
            let original = text
            text.append(b)
            let tail = String(decoding: text.content, as: UTF8.self)
            return original.title + text.title + tail + make(b).title
        }
        func possible(_ x: String) -> String? {
            if x.isEmpty { return nil }
            return x.lowercased()
        }
        public func fallback(_ x: String) -> String { possible(x) ?? escaped() }
        func ownedCandidate(_ x: String, _ hit: Bool) -> String? {
            if hit { return x.lowercased() }
            return nil
        }
        func ownedFallback(_ x: String) -> String {
            if !x.isEmpty { return x.uppercased() }
            return "empty"
        }
        public func ownedChoice(_ x: String, _ hit: Bool) -> String {
            ownedCandidate(x, hit) ?? ownedFallback(x)
        }
        """#
    let host = common.replacingOccurrences(of: "traceOrder", with: "stockOrder") + "\n" + #"""
        import Foundation
        for name: String? in [nil, "", "Ω", "🧑‍🚀", "a\nlonger string with quotes \" …"] {
            precondition(traceOrderLines(name).utf8.elementsEqual(stockOrderLines(name).utf8))
            precondition(traceOrderNested(name).utf8.elementsEqual(stockOrderNested(name).utf8))
            let raw = name ?? "\\n"
            precondition(traceOrderRaw(raw).utf8.elementsEqual(stockOrderRaw(raw).utf8))
        }
        if let flag = CommandLine.arguments.dropFirst().first {
            if flag == "scalar-zero" {
                // A passes, so the following NUL must reach the division.
                print(scalarQuotients("A\0", 100))
                exit(0)
            }
            if flag == "drop-count" {
                // A negative drop count must trap before trying to read
                // the absent separator element.
                print(traceOrderJoin("solo", -1))
                exit(0)
            }
            print(characterRange("za", flag == "closed"))
            exit(0)
        }
        for count in 0...5 {
            let input = "first/🧭/third/fourth"
            precondition(traceOrderJoin(input, count) == stockOrderJoin(input, count))
        }
        precondition(characterRange("az", true) && characterRange("az", false))
        precondition(characterRange("aa", true) && !characterRange("aa", false))
        for input in ["", "é", "🧭a#１２𝟠:   👨‍👧", "e\u{301}3:   two", "#99", "##3: other", "🔥:  ", "2: text",
                      String(repeating: "a👨‍👧", count: 60) + "#123: " + String(repeating: "β", count: 50)] {
            for tag in ["#", "é", "👨", "👨‍👧", "", "🧭a#", "not present"] {
                precondition(traceOrderToken(input, tag) == stockOrderToken(input, tag))
            }
            for n in [0, 1, 2, input.count, input.count + 4] {
                precondition(traceOrderIndices(input, n) == stockOrderIndices(input, n))
            }
        }
        for input in ["éa//β/💬", "🍓me/e\u{301}🌊/λ", "x//", "xab/end", "z///", "x/β/中/"] {
            for skip in [true, false] {
                precondition(traceOrderBounds(input, skip) == stockOrderBounds(input, skip))
            }
        }
        for input in ["", "λ", "🌱  \n", "🔖  １２𝟠🧭10 ", "a2", "a e\u{301}🧭\t", "🔥 🍓6 more １", "a👨‍👧",
                      String(repeating: "a ３", count: 128)] {
            precondition(traceOrderSearch(input) == stockOrderSearch(input))
            for key in ["", " ", "é", "👨", "３", "  "] {
                precondition(traceOrderMeasure(input, key) == stockOrderMeasure(input, key))
            }
        }
        for input in ["😀pré=雪&fin", "👨‍👧é=答案&", "e\u{301}β=result&more", "😀missing"] {
            precondition(traceOrderSlice(input) == stockOrderSlice(input))
            precondition(traceOrderBase(input) == stockOrderBase(input))
            precondition(traceOrderBack(input) == stockOrderBack(input))
            precondition(traceOrderReslice(input) == stockOrderReslice(input))
        }
        // A failed predicate must stop the loop before the zero divisor.
        for input in ["", "ABC", "!\0", "A!\0", "🌱\0"] {
            let expected = input.unicodeScalars.allSatisfy { 100 / $0.value == 1 }
            precondition(scalarQuotients(input, 100) == expected)
        }
        for input in ["", "a0-z9", "A", "\0", "é", "e\u{301}", "😀", "\u{10ffff}", "👨‍👧",
                      "!" + String(repeating: "x", count: 64), String(repeating: "x", count: 64) + "!"] {
            let valid = input.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
            precondition(scalarToken(input) == valid)
            for limit: UInt32 in [0, 128, 256, 0x10000, 0x10ffff, 0x110000] {
                precondition(scalarLimit(input, limit) == input.unicodeScalars.allSatisfy { $0.value < limit })
            }
        }
        for input in ["", "🎨", "1--", "1a2", "xa9", "1abc8", "xA", "xab-Z", "Éx", "x🍓", "xe\u{301}", "xabz", "x0a",
                      "x" + String(repeating: "abc-0", count: 512)] {
            let suffix = input.dropFirst()
            let valid = suffix.allSatisfy { ("a"..."z").contains($0) || ("0"..<"9").contains($0) || $0 == "-" }
            precondition(tokenSuffix(input) == (valid && suffix.contains { $0.isLetter }))
        }
        for input in ["", "a🎨", "👪🎨//", "x🎨/e\u{301}=🍓/🎨tail", "😀🎨a//λ=foo🎨end", "/a/b", "a/?",
                      "x🎨/" + String(repeating: "abc😀", count: 128) + "=long/"] {
            precondition(traceOrderLoop(input) == stockOrderLoop(input))
            precondition(traceOrderSplit(input) == stockOrderSplit(input))
            precondition(traceOrderTail(input) == stockOrderTail(input))
        }
        precondition(stockOrder() == 123442 && traceOrder() == stockOrder())
        @inline(never) func output(_ i: Int) -> String {
            echo(String(repeating: "λ", count: i) + String(i))
        }
        let results = (16...1024).map(output)
        for (i, value) in results.enumerated() {
            precondition(value == String(repeating: "λ", count: i + 16) + String(i + 16))
        }
        precondition(matching(97) == "xbd!" && matching(99) == "x!" && matching(0xd800) == "xd?")
        precondition(scanDigits("") == -1 && scanDigits("a123") == -1)
        precondition(scanDigits("7") == -2 && scanDigits("12é") == -3)
        precondition(scanDigits("123") == -4 && scanDigits("1234") == 1234)
        precondition(scanDigits("000000001234") == 1234)
        precondition(report("🌿", -3.5) == "items=🌿,-3.5,-3")
        precondition(inspect("🌿", 3) == 26)
        precondition(linkNames(false) == ["local", "remote-link"])
        precondition(linkNames(true) == ["local", "remote-link", "older connection type"])
        precondition(raw(true) == "remote-link" && raw(false) == "local")
        precondition(pick("z", "a") == "a" && fifteen() == "0123456789abcde")
        precondition(unicode() == "abcdefghi😊" && echo("").isEmpty)
        precondition(sameText("Å", "A\u{30a}") && !sameText("aa", "ab"))
        precondition(starts("A-ß") && !starts("A-ss") && !starts(""))
        precondition(width("A👨‍👧β") == 3)
        precondition(label(nil, "abc") == "none")
        precondition(label("a", nil) == "none")
        precondition(label("", "xyz") == "none")
        precondition(label("a.b", "XY") == "a.b (xy)")
        precondition(label("a.b.c", "XY") == "a.b.c")
        precondition(describe("λ", -128, .max, false) == "📱λ:-128 18446744073709551615 false \\((λ))")
        let samples = ["", "\0\u{1}\n\t\u{1f}\"\\", "🧑🏽‍💻λe\u{301}"]
        for text in samples {
            var expected = ""
            for scalar in text.unicodeScalars {
                switch scalar.value {
                case 10: expected += "\\n"
                case 9: expected += "\\t"
                case 34, 92: expected += "\\" + String(scalar)
                case 0..<32:
                    let hex = String(scalar.value, radix: 16)
                    expected += "\\u" + String(repeating: "0", count: 4 - hex.count) + hex
                default: expected.unicodeScalars.append(scalar)
                }
            }
            precondition(scalarEscape(text).utf8.elementsEqual(expected.utf8))
            let units = Array(text.unicodeScalars)
            for start in 0...units.count {
                for end in start...units.count {
                    let part = String(String.UnicodeScalarView(units[start..<end]))
                    precondition(scalarSlice(text, start, end).utf8.elementsEqual(part.utf8))
                    precondition(scalarMatch(text, part, start))
                }
            }
        }
        precondition(!scalarMatch("abcdef", "bcdX", 1) && !scalarMatch("", "a", 0))
        for n in [0, 0xd7ff, 0xd800, 0xdfff, 0xe000, 0x10ffff, 0x110000, UInt32.max] {
            let expected = Unicode.Scalar(n).map { "\u{8}" + String($0) } ?? "invalid"
            precondition(scalarCode(n).utf8.elementsEqual(expected.utf8))
        }
        for token in ["-0", "1.2345e22", "-1e-304", "nan", "inf", "xxx", "", "0.125"] {
            precondition(numericText(token) == (Double(token).map { String($0) } ?? "invalid"))
        }
        for radix in [2, 10, 16, 36] {
            precondition(signedDigits(.min, radix) == String(Int64.min, radix: radix, uppercase: true))
        }
        precondition(unsignedDigits(.max) == "ffffffffffffffff")
        precondition(escaped() == "12345678901234😊\0x\n\t\u{1F30D}more text")
        precondition(sameStart("///café/path", "cafe\u{301}/other") && sameStart("/", ""))
        precondition(!sameStart("/a", "") && !sameStart("a/1", "b/1"))
        precondition(normalize("  one\\ntwo\t three\n") == "one|two|three")
        precondition(samePrefix("🇨🇦a1", "🇨🇦a2") && !samePrefix("🇨🇦a", "🇨🇦b"))
        precondition(stripped("/") == "/" && stripped("abc///") == "abc")
        precondition(fallback("") == escaped())
        let longInput = String(repeating: "Keys-É", count: 64 + CommandLine.arguments.count)
        for _ in 0..<64 {
            precondition(ownedChoice(longInput, true) == longInput.lowercased())
            precondition(ownedChoice(longInput, false) == longInput.uppercased())
        }
        precondition(ownedChoice("", false) == "empty")
        precondition(repaired([255, 97, 128]) == "�a�")
        for x in results {
            precondition(report(x, 4.0) == "items=" + x + ",4,4")
            precondition(inspect(x, x.count) == 3 * x.count + 21)
            let y = "ß😅" + x
            precondition(roundTrip(y) == y && joined(x, y) == x + "\n\n" + y)
            precondition(fallback(y) == y.lowercased())
            precondition(joinFive("a", "b", x, "c", y) == "ab" + x + "c" + y)
            precondition(nested(y) == y + " " + y + " " + y)
            let expected = y.uppercased() + y.uppercased() + x + y + "A" + x.uppercased()
            precondition(rendered(y, x) == expected)
        }
        print("strings")
        """#
    try library.write(toFile: path("Text.swift"), atomically: true, encoding: .utf8)
    try host.write(toFile: path("main.swift"), atomically: true, encoding: .utf8)
    for mode in ["-Onone", "-O"] {
        try run([driver, "-module-name", "TextTools", "--ftls-runtime", "--fast", mode,
                 "--ftls-declarations", path("API.swift"), "-c", path("Text.swift"), "-o", path("Text.o")])
        try linkNative(["swiftc", mode, root.appendingPathComponent("Sources/FTLSRuntime/Strings.swift").path,
                 root.appendingPathComponent("Sources/FTLSRuntime/FoundationStrings.swift").path,
                 root.appendingPathComponent("Sources/FTLSRuntime/Arrays.swift").path,
                 root.appendingPathComponent("Sources/FTLSRuntime/PayloadCells.swift").path,
                 path("Text.o"), path("API.swift"), path("main.swift"), "-o", path("app")])
        guard try run([path("app")]) == "strings" else { throw Failure("String runtime result differs") }
        for flag in ["closed", "half-open", "drop-count", "scalar-zero"] {
            let probe = Process()
            probe.executableURL = URL(fileURLWithPath: path("app"))
            probe.arguments = [flag]
            probe.environment = ProcessInfo.processInfo.environment.merging(["SWIFT_BACKTRACE": "disable"]) { _, new in new }
            probe.standardError = FileHandle.nullDevice
            try probe.run()
            probe.waitUntilExit()
            guard probe.terminationReason == .uncaughtSignal, probe.terminationStatus == SIGTRAP else {
                throw Failure("expected an ARM64 trap for \(flag)")
            }
        }
    }
    print("String ABI, Unicode and owned return checks passed")
    #if os(Linux)
    try verifyEnumWitnesses(root, temp, driver)
    try verifyRootClasses(temp, driver)
    try verifyReferenceCalls(temp, driver)
    try verifyClassAccess(temp, driver)
    try verifyClassDestruction(temp, driver)
    try verifyFinalMethods(temp, driver)
    try verifyClassFields(temp, driver)
    try verifyMainActorFinalClasses(temp, driver)
    try verifyClassDefaults(temp, driver)
    try verifyStaticInstances(temp, driver)
    try verifyClassText(root, temp, driver)
    try verifyClassDestinations(root, temp, driver)
    try verifyClassObservers(root, temp, driver)
    try verifyClassCallbacks(root, temp, driver)
    try verifyClassStringMethods(root, temp, driver)
    try verifyRawEnums(root, temp, driver)
    #endif
}

#if os(Linux)
/// Count actual calls out of both object implementations. The client
/// owns control flow, weak references and threads. Only the provider
/// supplies the class metadata, initialization, access and destruction.
private func verifyRootClasses(_ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("Classes")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    func write(_ name: String, _ source: String) throws {
        try source.write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    try write("Point.swift", """
        public final class Point {
            public let value: Int
            public init(_ value: Int) { self.value = value }
        }
        """)
    try write("Box.swift", """
        public final class Box {
            public let item: Point
            public init(_ item: Point) { self.item = item }
        }
        """)
    try write("Probe.c", """
        #include <stdatomic.h>
        #include <stdint.h>
        #include <stddef.h>
        extern char point __asm__("$s5Cells5PointCN");
        extern char box __asm__("$s5Cells3BoxCN");
        static _Atomic intptr_t points, boxes;
        void __real_swift_deallocClassInstance(void *, size_t, size_t);
        void __wrap_swift_deallocClassInstance(void *object, size_t size, size_t mask) {
            void *metadata = *(void **)object;
            if (metadata == &point || metadata == &box) {
                if (size != 24 || mask != 7) __builtin_trap();
                atomic_fetch_add(metadata == &point ? &points : &boxes, 1);
            }
            __real_swift_deallocClassInstance(object, size, mask);
        }
        int counts(intptr_t p, intptr_t b) { return p == points && b == boxes; }
        """)
    try write("Client.swift", #"""
        import Cells
        import Glibc

        @inline(never) func makePoint(_ value: Int) -> Point { Point(value) }
        @inline(never) func wrap(_ point: Point) -> Box { Box(point) }
        @inline(never) func project(_ any: Any) -> Point {
            precondition(!(any is Point))
            let box = any as! Box
            let point = box.item
            precondition(point === box[keyPath: \Box.item])
            precondition(point.value == point[keyPath: \Point.value])
            return point
        }
        @inline(never) func test(_ i: Int) {
            weak var tracked: Point?
            weak var container: Box?
            do {
                var box: Box? = wrap(makePoint(i))
                container = box
                tracked = box!.item
                let escaped = project(box!)
                box = nil
                precondition(container == nil)
                precondition(tracked === escaped && escaped.value == i)
                if i == 0 {
                    let fields = Mirror(reflecting: escaped).children
                    precondition(fields.count == 1 && fields.first?.label == "value" && fields.first?.value as? Int == 0)
                    let other = wrap(escaped)
                    let outer = Mirror(reflecting: other).children
                    precondition(outer.count == 1 && outer.first?.label == "item" && outer.first?.value as? Point === escaped)
                    print(String(reflecting: type(of: other)), String(reflecting: type(of: escaped)), escaped.value)
                }
            }
            precondition(tracked == nil)
        }

        enum Stop: Error { case requested }
        @inline(never) func branch(_ i: Int) throws -> Point? {
            let a = wrap(makePoint(i))
            guard i % 5 != 0 else { return nil }
            if i % 5 == 1 { return a.item }
            if i % 5 == 2 { throw Stop.requested }
            let b = wrap(makePoint(-i))
            if i % 5 == 3 { return b.item }
            withExtendedLifetime((a, b)) {}
            throw Stop.requested
        }
        @inline(never) func exerciseExits() {
            for i in 0..<10_000 {
                do {
                    let result = try branch(i)
                    switch i % 5 {
                    case 0: precondition(result == nil)
                    case 1: precondition(result?.value == i)
                    case 3: precondition(result?.value == -i)
                    default: preconditionFailure()
                    }
                } catch Stop.requested {
                    precondition(i % 5 == 2 || i % 5 == 4)
                } catch { preconditionFailure() }
            }
            for i in 0..<100 {
                let box = wrap(makePoint(i))
                if i == 32 { break }
                if i % 2 == 0 { continue }
                precondition(box.item.value == i)
            }
        }

        // A stock client can load final fields directly. Bind both getter
        // entry points explicitly to exercise the owned result convention.
        extension Box {
            @_silgen_name("$s5Cells3BoxC4itemAA5PointCvg") func loadPoint() -> Point
        }
        extension Point {
            @_silgen_name("$s5Cells5PointC5valueSivg") func loadValue() -> Int
        }
        // Otherwise the optimizer can hoist the immutable reads out of
        // the loop and even replace getter calls with direct loads.
        @_optimize(none) func reader(_ raw: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
            let box = Unmanaged<Box>.fromOpaque(raw!).takeRetainedValue()
            for _ in 0..<10_000 {
                precondition(box.loadPoint().loadValue() == -42)
            }
            return nil
        }
        @inline(never) func concurrentReads() {
            let shared = wrap(makePoint(-42))
            var a = pthread_t(), b = pthread_t()
            let first = pthread_create(&a, nil, reader, Unmanaged.passRetained(shared).toOpaque())
            let second = pthread_create(&b, nil, reader, Unmanaged.passRetained(shared).toOpaque())
            precondition(first == 0 && second == 0)
            let joined = pthread_join(a, nil)
            let done = pthread_join(b, nil)
            precondition(joined == 0 && done == 0)
        }

        @_silgen_name("counts") func counts(_ points: Int, _ boxes: Int) -> Int32
        \#u{40}main struct Run {
            static func main() {
                for i in -128...128 { test(i) }
                precondition(counts(257, 258) == 1)
                exerciseExits()
                precondition(counts(257 + 14_033, 258 + 14_033) == 1)
                concurrentReads()
                precondition(counts(14_291, 14_292) == 1)
                print("14291 Points and 14292 Boxes released")
            }
        }
        """#)
    try run(["clang", "-c", path("Probe.c"), "-o", path("Probe.o")])
    let source = [path("Box.swift"), path("Point.swift")]
    let options = ["-swift-version", "6", "-parse-as-library", "-module-name", "Cells"]
    let stock = path("stock"), ftls = path("ftls")
    for folder in [stock, ftls] {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
    }
    try run(["swiftc"] + options + ["-whole-module-optimization", "-emit-module", "-emit-module-path",
             stock + "/Cells.swiftmodule", "-c"] + source + ["-o", stock + "/Cells.o"])
    let objects = [path("Box.o"), path("Point.o")]
    let outputs = Dictionary(uniqueKeysWithValues: zip(source, objects).map { ($0, ["object": $1]) })
    try JSONEncoder().encode(outputs).write(to: dir.appendingPathComponent("outputs.json"))
    try run([driver, "--compatible", "--ftls-runtime"] + options + ["-emit-module-interface-path",
             ftls + "/Cells.swiftinterface", "-output-file-map", path("outputs.json"), "-c"] + source)
    try run(["swiftc", "-frontend", "-compile-module-from-interface", ftls + "/Cells.swiftinterface",
             "-module-name", "Cells", "-o", ftls + "/Cells.swiftmodule"])
    for headers in [stock, ftls] {
        for provider in [[stock + "/Cells.o"], objects] {
            for opt in ["-Onone", "-O"] {
                let flags = ["swiftc", "-swift-version", "6", "-parse-as-library", "-use-ld=bfd",
                             "-Xlinker", "-z", "-Xlinker", "separate-code",
                             "-Xlinker", "--wrap=swift_deallocClassInstance", opt, "-I", headers]
                try run(flags + [path("Client.swift"), path("Probe.o")] + provider + ["-o", path("use")])
                guard try run([path("use")]) == "Cells.Box Cells.Point 0\n14291 Points and 14292 Boxes released" else {
                    throw Failure("root class ownership or metadata mismatch")
                }
            }
        }
    }
    print("Root class ownership checks passed")
}

/// Use the official compiler for an internal declaration module and a
/// consumer. No reference implementation object participates in the link.
private func verifyEnumWitnesses(_ root: URL, _ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("EnumABI")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    func write(_ name: String, _ source: String) throws {
        try source.write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    func tags(_ count: Int) -> String { (0..<count).map { "t\($0)" }.joined(separator: ", ") }
    try write("First.swift", """
        enum Status: String, CaseIterable { case idle, ready, running, stopped = "arrêt de service 📱", noRoute = "no-route" }
        enum Other { case up, down }
        extension String {
            var foldedLabel: String { self.lowercased() }
            func aligned(_ width: Int) -> String {
                count >= width ? self : String(repeating: ".", count: width - count) + self
            }
            func aligned(to count: Int) -> String {
                self.count >= count ? self : self + String(repeating: ".", count: count - self.count)
            }
            func annotated(_ n: Int) -> String {
                let count = n
                let isEmpty = count == 0
                return isEmpty ? "-" : self
            }
            func caption(_ n: Int) -> String {
                isEmpty ? "empty" : self
            }
        }
        public enum EnumTools {
            public static func name() -> String { Status.noRoute.rawValue }
        }
        """)
    try write("Second.swift", """
        enum Pair { case one, two }
        enum AlmostFull { case \(tags(255)) }
        enum Full { case \(tags(256)) }
        public func identify() -> Int { 42 }
        public func foldLabel(_ text: String) -> String { text.foldedLabel }
        public func align(_ text: String, _ width: Int) -> String {
            text.aligned(width).aligned(to: width)
        }
        """)
    let sources = [path("First.swift"), path("Second.swift")]
    let flags = ["-parse-as-library", "-module-name", "EnumLab"]
    try run(["swiftc"] + flags + ["-enable-testing", "-emit-module", "-emit-module-path",
                                   path("EnumLab.swiftmodule")] + sources)
    try write("main.swift", """
        @testable import EnumLab
        @inline(never) func check<T>(_ value: T, _ name: String, _ label: String, _ spare: Int) {
            precondition(String(reflecting: T.self) == "EnumLab." + name)
            precondition(_typeByName(_mangledTypeName(T.self)!) == T.self)
            precondition(MemoryLayout<T>.size == 1 && MemoryLayout<T>.alignment == 1)
            precondition(MemoryLayout<T?>.size == (spare == 0 ? 2 : 1))
            precondition(MemoryLayout<T??>.size == 1 + max(0, 2 - spare))
            let values: [T??] = [nil, .some(nil), .some(.some(value))]
            let boxed: Any = values[2]!!
            guard case .none = values[0], case .some(.none) = values[1],
                  let copy = boxed as? T else { fatalError("wrong enum tag") }
            precondition(String(describing: copy) == label)
            precondition(Mirror(reflecting: copy).displayStyle == .enum)
        }
        let expected = ["idle", "ready", "running", "arrêt de service 📱", "no-route"]
        // The stock compiler sees the internal members via @testable.
        // Only the FTLS object supplies the getter and method bodies.
        for label in ["", "ABC", String(repeating: "É🪐AZ", count: 32)] {
            precondition(label.foldedLabel == label.lowercased())
            precondition(foldLabel(label) == label.lowercased())
            for width in [Int.min, -3, 0, 1, 5, 144] {
                let fill = width <= label.count ? "" : String(repeating: ".", count: width - label.count)
                precondition(label.aligned(width) == fill + label)
                precondition(label.aligned(to: width) == label + fill)
                precondition(align(label, width) == fill + label)
                precondition(label.annotated(width) == (width == 0 ? "-" : label))
                precondition(label.caption(width) == (label.isEmpty ? "empty" : label))
            }
        }
        var cases = Status.allCases
        precondition(cases.map { $0.rawValue } == expected)
        let saved = cases
        cases.removeFirst()
        precondition(saved.count == 5 && cases.count == 4)
        precondition((saved as Any) is [Status])
        for name in expected {
            guard let item = Status(rawValue: name) else { fatalError("missing case") }
            precondition(item.rawValue == name)
        }
        guard case .stopped? = Status(rawValue: "arre\\u{302}t de service 📱"),
              case nil = Status(rawValue: "unknown") else { fatalError("invalid lookup") }
        check(Status.idle, "Status", "idle", 251)
        check(Status.noRoute, "Status", "noRoute", 251)
        check(Other.down, "Other", "down", 254)
        check(Pair.one, "Pair", "one", 254)
        check(AlmostFull.t254, "AlmostFull", "t254", 1)
        check(Full.t255, "Full", "t255", 0)
        precondition(EnumTools.name() == "no-route" && identify() == 42)
        print("ok")
        """)
    let split = [path("First.o"), path("Second.o")]
    let outputs = Dictionary(uniqueKeysWithValues: zip(sources, split).map { ($0, ["object": $1]) })
    try JSONEncoder().encode(outputs).write(to: dir.appendingPathComponent("split.json"))
    let compile = [driver] + flags + ["--ftls-runtime", "--fast", "-c"]
    try run(compile + ["-o", path("All.o")] + sources)
    try run(compile + ["-output-file-map", path("split.json")] + sources)
    // A reference from a different primary in the same module stays hidden.
    for object in [path("All.o")] + split {
        let symbols = try run(["LC_ALL=C", "readelf", "--wide", "--symbols", object])
        let table = symbols.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace) }
        for suffix in ["11foldedLabelSSvg", "7alignedySSSiF", "7aligned2toSSSi_tF"] {
            let symbol = Substring("$sSS7EnumLabE" + suffix)
            let rows = table.filter { $0.last == symbol }
            guard rows.count == 1, let row = rows.first, row.count == 8, row[3] == "FUNC",
                  row[4] == "GLOBAL", row[5] == "HIDDEN", (row[6] == "UND") == (object == split[1]) else {
                throw Failure("invalid String extension symbol \(suffix) in \(object)")
            }
        }
    }
    for objects in [[path("All.o")], split] {
        let runtime = ["Arrays", "Strings"].map { root.appendingPathComponent("Sources/FTLSRuntime/\($0).swift").path }
        try linkNative(["swiftc", "-I", dir.path, path("main.swift")] + runtime + objects + ["-o", path("client")])
        guard try run([path("client")]) == "ok" else { throw Failure("enum value witnesses failed") }
    }
    print("ARM64 ELF enum value witnesses, reflection and nested optionals passed")
}

/// Mix inputs with no function slots and records with one each. The frontend reads only
/// FTLS's textual interface. Check concrete calls and indirect witnesses
/// separately at the last spare tag and the first two-byte Optional.
// Swift 6 infers Sendable for global-actor-isolated closures. A client
// must see the same protocol requirement through either module producer.
private func verifyCallbackModes(_ dir: URL, _ driver: String) throws {
    let module = "CallbackABI"
    let source = dir.appendingPathComponent("Protocols.swift").path
    let client = dir.appendingPathComponent("CallbackClient.swift")
    try """
        import CallbackABI
        func requiresSendable<T: Sendable>(_ type: T.Type) {}
        @MainActor final class Recorder: Source {
            var name = "recorder"
            var onChange: (@MainActor () -> Void)?
            func fetch(limit: Int) async throws -> String { name }
        }
        @MainActor func replace(_ source: any Source) {
            requiresSendable(Bindings.self)
            var saved: (@MainActor () -> Void)?
            swap(&source.onChange, &saved)
            swap(&Bindings.onReset, &saved)
        }
        """.write(to: client, atomically: true, encoding: .utf8)
    for version in ["5", "6"] {
        for producer in ["stock", "ftls"] {
            let folder = dir.appendingPathComponent("\(producer)-\(version)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let binary = folder.appendingPathComponent("\(module).swiftmodule").path
            let flags = ["-swift-version", version, "-module-name", module, "-parse-as-library"]
            if producer == "stock" {
                try run(["swiftc"] + flags + ["-emit-module", "-emit-module-path", binary, source])
            } else {
                let header = folder.appendingPathComponent("\(module).swiftinterface").path
                let object = folder.appendingPathComponent("\(module).o").path
                try run([driver, "--compatible", "--ftls-runtime"] + flags +
                        ["-emit-module-interface-path", header, "-c", source, "-o", object])
                let bytes = try Data(contentsOf: URL(fileURLWithPath: object))
                let callback = version == "5" ? "yyScMYccSg" : "yyYbScMYccSg"
                guard bytes.range(of: Data(("7onReset" + callback + "vgZ").utf8)) != nil else {
                    throw Failure("wrong Swift \(version) callback symbol")
                }
                if version == "6" {
                    let implicit = folder.appendingPathComponent("implicit.o")
                    try run([driver, "--compatible", "--ftls-runtime", "-module-name", module,
                             "-parse-as-library", "-c", source, "-o", implicit.path])
                    guard try Data(contentsOf: implicit) == bytes else {
                        throw Failure("implicit Swift mode differs from Swift 6")
                    }
                }
                try run(["swiftc", "-frontend", "-compile-module-from-interface", header,
                         "-module-name", module, "-o", binary])
            }
            for mode in ["5", "6"] {
                let check = Process()
                check.executableURL = URL(fileURLWithPath: "/usr/bin/env")
                check.arguments = ["swiftc", "-swift-version", mode, "-typecheck", "-I", folder.path, client.path]
                let errors = Pipe()
                check.standardError = errors
                try check.run()
                let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                check.waitUntilExit()
                // Swift 6 rejects the conformance against a Swift 5 module.
                // In the opposite direction the inout swap would write a
                // non-Sendable callback into a Sendable requirement.
                let expected: String? = version == mode ? nil :
                    (mode == "6" ? "sendability of function types" : "converting non-Sendable function value")
                guard check.terminationReason == .exit, check.terminationStatus == (expected == nil ? 0 : 1),
                      expected.map({ message.contains("error: " + $0) && message.contains("onChange") }) ?? true else {
                    throw Failure("\(producer) module in Swift \(version), Swift \(mode) client: \(message)")
                }
            }
        }
    }
}

/// A stock client calls an FTLS reader. The reader must call back into
/// a stock conformance from a different module without taking ownership.
private func verifyBorrowedGetter(_ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("Borrowed")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    func write(_ name: String, _ source: String) throws {
        try source.write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    try write("API.swift", """
        // An async requirement alone requires _Concurrency in the interface.
        public protocol Remote { func fetch() async throws -> Bool }
        public protocol Availability {
            var inverted: Bool { get }
            var isAvailable: Bool { get }
        }
        """)
    try write("Calls.swift", """
        public func available(_ candidate: any Availability) -> Bool { candidate.isAvailable }
        public func inverted(_ candidate: any Availability) -> Bool { return candidate.inverted }
        """)
    try write("Models.swift", """
        import Gates
        public struct Inline: Availability {
            let a, b, c: Int
            public init(_ flag: Bool) { a = -5; b = 7; c = flag ? 3 : 4 }
            public var isAvailable: Bool { a + b + c == 5 }
            public var inverted: Bool { !isAvailable }
        }
        public struct Box: Availability {
            let a, b, c, d: Int
            public init(_ flag: Bool) { a = -5; b = 7; c = 3; d = flag ? 11 : 12 }
            public var isAvailable: Bool { a + b + c + d == 16 }
            public var inverted: Bool { !isAvailable }
        }
        public struct Aligned: Availability {
            let lanes: SIMD2<Int>
            public init(_ flag: Bool) { lanes = SIMD2(0, flag ? 17 : 23) }
            public var isAvailable: Bool { lanes[0] == 0 && lanes[1] == 17 }
            public var inverted: Bool { !isAvailable }
        }
        public final class Reference: Availability {
            public var isAvailable: Bool
            public var inverted: Bool { !isAvailable }
            public init(_ flag: Bool) { isAvailable = flag }
        }
        """)
    try write("Use.swift", """
        import Gates
        import Models
        @inline(never) func verify(_ candidate: any Availability, _ expected: Bool) {
            for _ in 0..<64 {
                precondition(available(candidate) == expected)
                precondition(inverted(candidate) != expected)
            }
        }
        precondition(MemoryLayout<Inline>.size == 3 * MemoryLayout<Int>.size)
        precondition(MemoryLayout<Box>.size == 4 * MemoryLayout<Int>.size)
        precondition(MemoryLayout<Aligned>.size == 2 * MemoryLayout<Int>.size)
        precondition(MemoryLayout<Aligned>.alignment == 16)
        // Passing the existential directly to withUnsafeBytes opens it.
        // Wrap it to inspect the container instead of the concrete value.
        struct Storage { let value: any Availability }
        for flag in [true, false] {
            verify(Inline(flag), flag)
            verify(Box(flag), flag)
            let aligned = Storage(value: Aligned(flag))
            // The concrete first word is zero. A nonzero first word in
            // this opaque existential is the reference to its box.
            withUnsafeBytes(of: aligned) { bytes in
                precondition(bytes.count == 5 * MemoryLayout<Int>.size)
                precondition(bytes.load(as: UInt.self) != 0)
            }
            verify(aligned.value, flag)
            weak var weakRef: Reference?
            do {
                let object = Reference(flag)
                weakRef = object
                withExtendedLifetime(object) {
                    let before = _getRetainCount(object)
                    verify(object, flag)
                    // Do not measure from inside the assertion's autoclosure.
                    let after = _getRetainCount(object)
                    precondition(after == before)
                    object.isAvailable.toggle()
                    verify(object, !flag)
                }
            }
            precondition(weakRef == nil)
        }
        print("borrowed")
        """)
    let flags = ["-swift-version", "6", "-parse-as-library", "-module-name", "Gates"]
    let inputs = [path("API.swift"), path("Calls.swift")]
    let stock = path("stock"), ftls = path("ftls")
    for folder in [stock, ftls] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false) }
    try run(["swiftc"] + flags + ["-whole-module-optimization", "-emit-module", "-emit-module-path",
            stock + "/Gates.swiftmodule", "-c"] + inputs + ["-o", stock + "/Gates.o"])
    try run([driver, "--compatible", "--ftls-runtime"] + flags + ["-emit-module-interface-path",
            ftls + "/Gates.swiftinterface", "-c"] + inputs + ["-o", ftls + "/Gates.o"])
    try run(["swiftc", "-frontend", "-compile-module-from-interface", ftls + "/Gates.swiftinterface",
             "-module-name", "Gates", "-o", ftls + "/Gates.swiftmodule"])
    for headers in [stock, ftls] {
        try run(["swiftc", "-swift-version", "6", "-parse-as-library", "-module-name", "Models",
                 "-I", headers, "-emit-module", "-emit-module-path", headers + "/Models.swiftmodule",
                 "-c", path("Models.swift"), "-o", headers + "/Models.o"])
        for object in [stock, ftls] where headers == stock || object == ftls {
            for opt in ["-Onone", "-O"] {
                try run(["swiftc", "-swift-version", "6", "-use-ld=bfd", "-Xlinker", "-z", "-Xlinker", "separate-code",
                         opt, "-I", headers, path("Use.swift"), headers + "/Models.o", object + "/Gates.o", "-o", path("use")])
                guard try run([path("use")]) == "borrowed" else { throw Failure("borrowed protocol getter") }
            }
        }
    }
    print("Borrowed Bool witness checks passed")
}

func expectIsolationError(_ command: [String], _ name: String) throws {
    let check = Process()
    check.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    check.arguments = command
    let errors = Pipe()
    check.standardError = errors
    try check.run()
    let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    check.waitUntilExit()
    guard check.terminationReason == .exit, check.terminationStatus == 1,
          message.split(separator: "\n").contains(where: { line in
              guard let prefix = line.range(of: "error:") else { return false }
              let diagnostic = line[prefix.upperBound...]
              return diagnostic.contains(name) && diagnostic.lowercased().contains("actor")
          }) else {
        throw Failure("expected isolation error for \(name) from \(command): \(message)")
    }
}

/// Check isolation in the producer, across the interface and in an
/// independently compiled Swift witness. No executor hop is needed.
private func verifyIsolatedGetter(_ temp: URL, _ driver: String, classBound: Bool) throws {
    let dir = temp.appendingPathComponent(classBound ? "ClassBound" : "Isolated")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func write(_ name: String, _ source: String) throws -> String {
        let file = dir.appendingPathComponent(name)
        try source.write(to: file, atomically: true, encoding: .utf8)
        return file.path
    }
    let constraint = classBound ? ": AnyObject" : ""
    let api = try write("Status.swift", """
        @MainActor public protocol Status\(constraint) {
            var onChange: (@MainActor () -> Void)? { get set }
            var online: Bool { get }
        }
        """)
    let read = "public func active(_ item: any Status) -> Bool { item.online }"
    let good = try write("Read.swift", "@MainActor " + read)
    let bad = try write("Bad.swift", read)
    let off = try write("Off.swift", """
        import Network
        func invalid(_ value: any Status) -> Bool { active(value) }
        """)
    let model = try write("Connection.swift", """
        import Network
        @MainActor public class Connection: Status {
            public init() {}
            public var onChange: (@MainActor () -> Void)?
            public var flag = false
            public var reads = 0
            public var online: Bool {
                MainActor.preconditionIsolated()
                reads += 1
                return flag
            }
        }
        public final class Inverted: Connection {
            public override var online: Bool { !super.online }
        }
        """)
    let client = try write("Use.swift", """
        import Network
        import Models
        \u{40}main struct Run {
            @MainActor static func main() {
                precondition(MemoryLayout<any Status>.size == \(classBound ? 2 : 5) * MemoryLayout<Int>.size)
                check(false)
                check(true)
                print("isolated")
            }
            @MainActor @inline(never) static func check(_ inverted: Bool) {
                weak var observed: Connection?
                do {
                    let connection = inverted ? Inverted() : Connection()
                    observed = connection
                    let value: any Status = connection
                    withExtendedLifetime(value) {
                        let before = _getRetainCount(connection)
                        for index in 1...32 {
                            connection.flag.toggle()
                            let result = active(value)
                            precondition(result == (connection.flag != inverted) && connection.reads == index)
                        }
                        let after = _getRetainCount(connection)
                        precondition(before == after)
                    }
                }
                precondition(observed == nil)
            }
        }
        """)
    for mode in ["5", "6"] {
        let flags = ["-swift-version", mode, "-parse-as-library", "-module-name", "Network"]
        let fast = [driver, "--compatible", "--ftls-runtime"] + flags
        try expectIsolationError(["swiftc"] + flags + ["-typecheck", api, bad], "online")
        try expectIsolationError(fast + ["-c", api, bad, "-o", dir.appendingPathComponent("bad.o").path], "Status")
        for producer in ["stock", "ftls"] {
            let folder = dir.appendingPathComponent("\(producer)-\(mode)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let base = folder.appendingPathComponent("Network").path
            let object = base + ".o", binary = base + ".swiftmodule"
            if producer == "stock" {
                try run(["swiftc"] + flags + ["-whole-module-optimization", "-emit-module",
                        "-emit-module-path", binary, "-c", api, good, "-o", object])
            } else {
                let header = base + ".swiftinterface"
                try run(fast + ["-emit-module-interface-path", header, "-c", api, good, "-o", object])
                try run(["swiftc", "-frontend", "-compile-module-from-interface", header,
                         "-module-name", "Network", "-o", binary])
            }
            let consumer = ["swiftc", "-swift-version", mode, "-parse-as-library", "-I", folder.path]
            try expectIsolationError(consumer + ["-typecheck", off], "active")
            let models = folder.appendingPathComponent("Models").path
            try run(consumer + ["-module-name", "Models", "-emit-module", "-emit-module-path",
                                models + ".swiftmodule", "-c", model, "-o", models + ".o"])
            let executable = folder.appendingPathComponent("use").path
            for opt in ["-Onone", "-O"] {
                try linkNative(consumer + [opt, client, models + ".o", object, "-o", executable])
                guard try run([executable]) == "isolated" else { throw Failure("isolated witness") }
            }
        }
    }
    let kind = classBound ? "Class-bound" : "MainActor"
    print("\(kind) Bool witness checks passed in Swift 5 and 6")
}

private func verifyScalarRecords(_ root: URL, _ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("Pair")
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    for sub in ["stock", "fast"] {
        try FileManager.default.createDirectory(atPath: path(sub), withIntermediateDirectories: true)
    }
    let source = #"""
        public struct Badge: Equatable, Sendable {
            public var label: String
            public var visible: Bool
            public init(label: String, visible: Bool) {
                self.label = label
                self.visible = visible
            }
        }
        public struct Catalog: Equatable, Sendable {
            public var title: String
            public var names: [String]
            public var active: Bool
            public init(title: String, names: [String], active: Bool = true) {
                self.title = title
                self.names = names
                self.active = active
            }
        }
        public struct Selection: Equatable, Sendable {
            public let enabled: Bool
            public let elements: [String]
            public let name: String
            public init(enabled: Bool = false, elements: [String] = [], name: String) {
                self.enabled = enabled
                self.elements = elements
                self.name = name
            }
        }
        public struct Batch: Equatable {
            public var icons: [String]
            public var visible: Bool
            public var label: String
            public init(icons: [String] = ["first", "a longer default value"], visible: Bool, label: String) {
                self.icons = icons
                self.visible = visible
                self.label = label
            }
        }
        public struct Symbol: RawRepresentable, Codable, Hashable {
            public let rawValue: String
            public init(rawValue: String) { self.rawValue = rawValue }
            public init(from input: Decoder) throws {
                rawValue = try input.singleValueContainer().decode(String.self)
            }
            public func encode(to output: Encoder) throws {
                var box = output.singleValueContainer()
                try box.encode(rawValue)
            }
        }

        public struct Revision: Codable, Equatable, Sendable {
            public var first: String?
            public var second: String?
            public var fixed: Bool
            public init(first: String? = nil, second: String? = nil, fixed: Bool = false) {
                self.first = first
                self.second = second
                self.fixed = fixed
            }
        }

        public struct Comment: Codable, Hashable {
            public var number: Int
            public var title: String?
            public var body: String?
            public init(number: Int, title: String? = nil, body: String? = nil) {
                self.number = number
                self.title = title
                self.body = body
            }
        }

        public struct RequiredBody: Codable, Equatable {
            public var title: String?
            public var body: String
            public var fixed: Bool
            public init(title: String?, body: String, fixed: Bool) {
                self.title = title
                self.body = body
                self.fixed = fixed
            }
        }

        public struct Options: Equatable, Sendable {
            public var x: Bool
            public var y: Bool
            public init(x: Bool = false, y: Bool = true) {
                self.x = x
                self.y = y
            }
            public static let first = Options()
            public static let second: Options = Options(x: true, y: false)
            public static let both = Options(x: true)
            public static let neither = Options(y: false)
        }

        public struct Swapped: Equatable {
            public var x: Bool
            public var y: Bool
            public init(x: Bool, y: Bool) {
                self.x = y
                self.y = x
            }
            public static let selected = Swapped(x: true, y: false)
        }

        public struct Reading: Equatable, Sendable {
            public var live: Bool
            public var count: Int
            public var sample: Double?
            public var muted: Bool
            public var ready: Bool
            public var dirty: Bool
            public init(live: Bool, count: Int = 0, sample: Double? = nil, muted: Bool = false,
                        ready: Bool = true, dirty: Bool = false) {
                self.live = live
                self.count = count
                self.sample = sample
                self.muted = muted
                self.ready = ready
                self.dirty = dirty
            }
            public var visible: Bool { live && !muted && ready || dirty }
            public var title: String? {
                guard visible else { return nil }
                if dirty { return "Waiting for an update" }
                return "Showing \(count) sample\(count == 1 ? "" : "s")"
            }
        }

        public struct Endpoint: Equatable, Sendable {
            public var group: String
            public var label: String
            public var enabled: Bool
            public var delay: Double?
            public init(group: String, label: String, enabled: Bool, delay: Double? = nil) {
                self.group = group
                self.label = label
                self.enabled = enabled
                self.delay = delay
            }
            public var path: String { Self.path(group: group, label: label) }
            public var description: String {
                guard enabled else { return label }
                if let delay, delay > 0 { return group }
                return path
            }
            public static func path(group: String, label: String) -> String { group + "/" + label }
            public static func copy(text: String) -> String { text }
            public static func matches(_ text: String, label: String) -> Bool { text == label }
            public static func accepts(_ text: String) -> Bool {
                (1...12).contains(text.utf8.count) && plain(text)
            }
            private static func plain(_ text: String) -> Bool {
                text.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || $0 == "-" }
            }
        }

        public struct Instrument: Equatable, Sendable {
            public var label: String
            public var sample: Reading?
            public var active: Bool
            public var notes: [String]
            public init(label: String, active: Bool, notes: [String]) {
                self.label = label
                self.active = active
                self.notes = notes
            }
            public var ready: Bool { sample?.live ?? false }
        }
        public struct VersionList: Equatable, Sendable {
            public var current: String?
            public var history: [String]
            public var chosen: String?
            public init(current: String?, history: [String], chosen: String?) {
                self.current = current
                self.history = history
                self.chosen = chosen
            }
        }
        public enum CatalogKind: String, Sendable { case first, second }
        public struct CatalogEntry: Identifiable, Equatable, Sendable {
            public var kind: CatalogKind
            public var versions: VersionList
            public var previous: String?
            public var tested: String
            public var active = false
            public var count = 0
            public init(kind: CatalogKind, versions: VersionList, tested: String) {
                self.kind = kind
                self.versions = versions
                self.tested = tested
            }
            public var id: String { kind.rawValue }
            public var inUse: String? { versions.chosen ?? versions.current }
        }
        public enum Packet: Equatable { case empty, count(Int), text(String) }
        extension CatalogEntry {
            public static func collect(from input: Packet) -> [CatalogEntry]? {
                switch input {
                case .empty: return nil
                case .count: return []
                case .text(let label):
                    let versions = VersionList(current: label, history: [label], chosen: nil)
                    return [CatalogEntry(kind: .second, versions: versions, tested: label)]
                }
            }
        }
        public struct Roster: Codable, Equatable, Sendable {
            public var before: [String]
            public var label: String
            public var after: [String]
            public init(before: [String], label: String, after: [String]) {
                self.before = before
                self.label = label
                self.after = after
            }
        }
        public struct Device: Equatable, Sendable {
            public struct Limits: Equatable, Sendable {
                public var i0: Int?
                public var i1: Int?
                public var i2: Int?
                public var i3: Int?
                public var i4: Int?
                public var i5: Int?
                public var i6: Int?
                public var i7: Int?
                public var i8: Int?
                public var i9: Int?
                public var i10: Int?
                public var i11: Int?
                public var i12: Int?
                public var i13: Int?
                public var note: String
                public init(note: String) { self.note = note }
                public static func warning(value x: Int, above y: Int) -> String? {
                    if x > y { return "High" }
                    return nil
                }
            }
            public var name: String
            public var limits: Limits?
            public var members: Roster?
            public var active: Bool
            public init(name: String, active: Bool) {
                self.name = name
                self.active = active
            }
        }
        extension Roster {
            public var packet: Packet {
                if before.count == after.count { return .empty }
                return .text(label)
            }
            public init?(packet: Packet) {
                guard case .text(let text) = packet else { return nil }
                self.init(before: [text], label: text, after: [])
            }
        }
        extension Reading {
            public var packet: Packet {
                guard live && !muted && ready && !dirty else { return .empty }
                if sample != nil { return .count(count) }
                return .text("Waiting for an update")
            }
            public init?(packet: Packet) {
                guard case .count(let n) = packet else { return nil }
                self.init(live: n > 0, count: n, sample: -12.5, muted: n < 0, ready: n != 0, dirty: n == 0)
            }
        }

        public struct Event: Equatable {
            public var enabled: Bool
            public var time: Double?
            public var first: Bool
            public var last: Bool
            public init(enabled: Bool, time: Double?, first: Bool, last: Bool) {
                self.enabled = enabled
                self.time = time
                self.first = first
                self.last = last
            }
            public var active: Bool { enabled && (first || last) }
        }
        extension Event {
            public var packet: Packet {
                if enabled && first && !last { return .count(17) }
                return .empty
            }
            public init?(packet: Packet) {
                guard case .text(let s) = packet else { return nil }
                self.init(enabled: !s.isEmpty, time: nil, first: true, last: false)
            }
        }
        """#
    let client = #"""
        import Model

        import Foundation
        import Glibc

        // Resolve the addressor separately. Redeclaring it under its Swift
        // symbol would collide with the serialized Builtin.RawPointer result.
        let firstAddress = unsafeBitCast(dlsym(nil, "$s5Model7OptionsV5firstACvau")!,
                                         to: (@convention(thin) () -> UnsafePointer<Options>).self)

        @inline(never) func compare<T: Equatable>(_ a: T, _ b: T, _ expected: Bool) {
            precondition((a == b) == expected)
            let elements: [T??] = [nil, .some(nil), .some(.some(a)), .some(.some(b))]
            precondition(elements[0] != elements[1] && elements[1] != elements[2])
            precondition((elements[2] == elements[3]) == expected)
            precondition(MemoryLayout<T>.size == 2 && MemoryLayout<T>.stride == 2)
            precondition(MemoryLayout<T>.alignment == 1 && MemoryLayout<T??>.stride == 2)
            let copy: Any = a
            precondition(copy as? T == a)
        }
        let start = firstAddress()
        precondition(start == firstAddress() && start.pointee == Options.first)
        let flags = [Options.neither, Options.second, Options.first, Options.both]
        precondition(MemoryLayout<Options>.offset(of: \.x) == 0)
        precondition(MemoryLayout<Options>.offset(of: \.y) == 1)
        for (i, item) in flags.enumerated() {
            let x = i & 1 != 0, y = i & 2 != 0
            precondition(item.x == x && item.y == y)
            precondition(item == Options(x: x, y: y))
            for (j, other) in flags.enumerated() {
                compare(item, other, i == j)
                precondition((item == other) == (i == j))
            }
            var changed = item
            changed.x.toggle()
            changed[keyPath: \.y] = !y
            precondition(changed == flags[3 - i])
            precondition(Mirror(reflecting: item).children.compactMap { $0.value as? Bool } == [x, y])
        }
        precondition(start.pointee == Options())
        precondition(!Swapped.selected.x && Swapped.selected.y)
        for x in [false, true] {
            for y in [false, true] {
                let value = Swapped(x: x, y: y)
                precondition(value.x == y && value.y == x)
            }
        }
        @inline(never) func check<T: Equatable>(_ x: T, _ y: T, _ expected: Bool) {
            precondition((x == y) == expected)
            let values: [T??] = [nil, .some(nil), .some(.some(x)), .some(.some(y))]
            precondition(values[0] != values[1] && values[1] != values[2])
            precondition((values[2] == values[3]) == expected)
            let any: Any = x
            precondition(((any as! T) == y) == expected)
        }
        @inline(never) func inspect(_ item: Instrument) -> Reading? { item.sample }
        @inline(never) func set(_ item: inout Instrument, _ sample: Reading?) { item.sample = sample }
        for value: Double? in [nil, -0.0, -12.5, .infinity] {
            for n in 0..<32 {
                let active = n & 16 != 0
                var item = Instrument(label: "a", active: active, notes: ["first"])
                let empty = item
                precondition(inspect(item) == nil && !item.ready)
                let reading = Reading(live: n & 1 != 0, count: n, sample: value, muted: n & 2 != 0,
                                      ready: n & 4 != 0, dirty: n & 8 != 0)
                set(&item, reading)
                precondition(inspect(item) == reading && item.ready == reading.live && item.active == active)
                precondition(inspect(item)?.sample?.bitPattern == value?.bitPattern)
                let copy = item
                item.sample?.dirty.toggle()
                check(copy, item, false)
                precondition(copy.sample == reading && item.active == active)
                set(&item, nil)
                check(item, empty, true)
                precondition(!item.ready && inspect(item) == nil)
            }
        }
        precondition(CatalogEntry.collect(from: .empty) == nil)
        precondition(CatalogEntry.collect(from: .count(-1)) == [])
        @inline(never) func catalogID<T: Identifiable>(_ item: T) -> String where T.ID == String { item.id }
        for label in ["", "🌿", String(repeating: "α", count: 100)] {
            let input = Packet.text(label)
            let original = CatalogEntry.collect(from: input)!
            var copy = original
            copy[0].versions.history.append("new")
            precondition(original.count == 1 && original[0].versions.history == [label])
            precondition(copy != original && CatalogEntry.collect(from: input) == original)
            for current: String? in [nil, label] {
                let versions = VersionList(current: current, history: [label], chosen: nil)
                let item = CatalogEntry(kind: .first, versions: versions, tested: label)
                let erased: any Identifiable<String> = item
                precondition(erased.id == "first" && item[keyPath: \.id] == "first" && item.inUse == current)
                check(item.versions, versions, true)
                var copy = item
                copy.kind = .second
                copy.versions.history.append(label)
                copy.versions.chosen = "replacement"
                check(item, copy, false)
                precondition(catalogID(copy) == "second" && copy.inUse == "replacement")
                precondition(item.versions == versions && copy.versions.history.count == 2)
            }
        }
        precondition(MemoryLayout<Reading>.size == 28 && MemoryLayout<Reading>.stride == 32)
        @inline(never) func members(_ item: Device) -> Roster? { item.members }
        @inline(never) func replace(_ item: inout Device, _ value: Roster?) { item.members = value }
        for n in 0..<32 {
            let name = String(repeating: "🧪", count: n)
            let empty = Device(name: name, active: n % 2 == 0)
            precondition(empty.limits == nil && members(empty) == nil)
            var value = empty
            let roster = Roster(before: [name], label: name, after: ["z", name])
            replace(&value, roster)
            var limits = Device.Limits(note: name)
            limits.i13 = n
            value.limits = limits
            let saved = value
            value.members?.after.append("new")
            value.limits?.note += " new"
            check(value, saved, false)
            precondition(members(saved) == roster && saved.limits == limits)
            precondition(value.active == empty.active && value.members?.after.count == 3)
            replace(&value, members(saved))
            replace(&value, nil)
            value.limits = nil
            check(value, empty, true)
            precondition(Device.Limits.warning(value: n, above: 12) == (n > 12 ? "High" : nil))
        }
        precondition(Roster(packet: .empty) == nil && Roster(packet: .count(7)) == nil)
        for label in ["", "🌿", String(repeating: "α", count: 100)] {
            let roster = Roster(packet: .text(label))!
            precondition(roster.before == [label] && roster.label == label && roster.after == [])
            var copy = roster
            copy.after.append(label)
            precondition(copy.packet == .empty && roster[keyPath: \.packet] == .text(label))
        }
        precondition(MemoryLayout<Reading??>.size == 28 && MemoryLayout<Reading>.alignment == 8)
        precondition(MemoryLayout<Reading>.offset(of: \.sample) == 16)
        precondition(MemoryLayout<Reading>.offset(of: \.dirty) == 27)
        precondition(MemoryLayout<Event>.size == 19 && MemoryLayout<Event??>.stride == 24)
        precondition(Reading(live: true).title == "Showing 0 samples")
        for mask in 0..<16 {
            let a = mask & 1 != 0, b = mask & 2 != 0, c = mask & 4 != 0, d = mask & 8 != 0
            for sample: Double? in [nil, 0, -0.0, -11.5, .infinity, .nan] {
                let count = mask - 4
                let x = Reading(live: a, count: count, sample: sample, muted: b, ready: c, dirty: d)
                precondition(x.live == a && x.count == count && x.sample?.bitPattern == sample?.bitPattern)
                precondition(x.muted == b && x.ready == c && x.dirty == d)
                precondition(x.visible == ((a && !b && c) || d))
                let title = "Showing \(count) sample\(count == 1 ? "" : "s")"
                precondition(x.title == (d ? "Waiting for an update" : x.visible ? title : nil))
                let packet: Packet = a && !b && c && !d
                    ? (sample == nil ? .text("Waiting for an update") : .count(count)) : .empty
                precondition(x.packet == packet)
                precondition(x[keyPath: \.packet] == packet)
                let same = sample?.isNaN != true
                check(x, x, same)
                precondition((x == x) == same)
                var y = x
                y.sample = sample == 0 ? -(sample!) : sample
                check(x, y, same)
                for key in [\Reading.live, \Reading.muted, \Reading.ready, \Reading.dirty] {
                    y[keyPath: key].toggle()
                    check(x, y, false)
                    precondition(y != x)
                    y[keyPath: key].toggle()
                }
                y.sample = sample == nil ? 12 : nil
                precondition(x != y && y.dirty == d && y.muted == b && y.ready == c)
                check(x, y, false)
                let e = Event(enabled: a, time: sample, first: b, last: c)
                precondition(e.packet == (a && b && !c ? .count(17) : .empty))
                precondition(e.active == (a && (b || c)) && e.time?.bitPattern == sample?.bitPattern)
                check(e, e, same)
            }
        }
        @inline(never) func delayedPath(_ label: String) -> String {
            let group = String(repeating: "λ", count: 20) + label
            var value = Endpoint(group: group, label: label, enabled: true)
            precondition(value.path == group + "/" + label && value.description == value.path)
            precondition(value.path == Endpoint.path(group: group, label: label))
            value.delay = -1
            precondition(value.description == value.path)
            value.delay = 2.5
            precondition(value.description == group)
            value.enabled = false
            precondition(value.description == label)
            value.enabled = true
            return value.description
        }
        for label in ["", "a", "-", "z-y", "A", "é", "e\u{301}", "a1", "📱", "abcdefghijkl",
                      "abcdefghijklm", String(repeating: "a", count: 200)] {
            let expected = (1...12).contains(label.utf8.count) &&
                label.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || $0 == "-" }
            precondition(Endpoint.accepts(label) == expected)
            let copied = Endpoint.copy(text: label)
            precondition(copied.utf8.elementsEqual(label.utf8))
            precondition(Endpoint.matches(copied, label: label))
            precondition(!Endpoint.matches(copied + "x", label: label))
            let result = delayedPath(label)
            precondition(result.utf8.elementsEqual((String(repeating: "λ", count: 20) + label).utf8))
        }
        @inline(never) func nested<T: Equatable>(_ value: T) {
            var items: [T???] = [nil, .some(nil), .some(.some(nil)), .some(.some(.some(value)))]
            for i in items.indices {
                for j in items.indices { precondition((items[i] == items[j]) == (i == j)) }
            }
            let saved = items
            items[0] = items[3]
            items[3] = nil
            precondition(items[0] == saved[3] && items[3] == saved[0])
            let boxed: Any = value
            precondition((boxed as! T) == value)
        }
        precondition(MemoryLayout<Revision>.size == 33 && MemoryLayout<Revision>.stride == 40)
        precondition(MemoryLayout<Revision???>.size == 33 && MemoryLayout<Comment???>.size == 40)
        precondition(MemoryLayout<Revision>.offset(of: \.fixed) == 32)
        precondition(MemoryLayout<Comment>.offset(of: \.title) == 8)
        // Reading and writing through the same witnesses could mask a
        // misplaced tag. Check the object word selected by Swift directly.
        @inline(never) func nilWord<T>(_ type: T.Type, at offset: Int) -> UInt {
            withUnsafeBytes(of: Optional<T>.none) {
                $0.loadUnaligned(fromByteOffset: offset, as: UInt.self)
            }
        }
        precondition(nilWord(Revision.self, at: 8) == 1)
        precondition(nilWord(Revision?.self, at: 8) == 2)
        precondition(nilWord(Revision??.self, at: 8) == 3)
        precondition(nilWord(Comment.self, at: 16) == 1)
        precondition(nilWord(Comment?.self, at: 16) == 2)
        // A required String has one more spare value, even when
        // an optional String appears first in declaration order.
        precondition(nilWord(RequiredBody?.self, at: 24) == 1)
        nested(RequiredBody(title: nil, body: "a heap-backed required body", fixed: true))
        let writer = JSONEncoder()
        writer.outputFormatting = [.sortedKeys]
        let reader = JSONDecoder()
        let empty = try reader.decode(Revision.self, from: Data("{\"fixed\":false,\"first\":null}".utf8))
        precondition(empty == Revision())
        let encoded = try writer.encode(empty)
        precondition(String(decoding: encoded, as: UTF8.self) == "{\"fixed\":false}")
        for json in ["{}", "{\"fixed\":null}", "{\"fixed\":1}", "{\"first\":true,\"fixed\":true}",
                     "{\"first\":\"a long heap-backed string\",\"second\":2,\"fixed\":false}"] {
            precondition((try? reader.decode(Revision.self, from: Data(json.utf8))) == nil)
        }
        let names: [String?] = [nil, "", "é", String(repeating: "🍎", count: 100)]
        for a in names {
            for b in names {
                for flag in [false, true] {
                    let original = Revision(first: a, second: b, fixed: flag)
                    precondition(original.first == a && original.second == b && original.fixed == flag)
                    nested(original)
                    let data = try writer.encode(original)
                    let roundTrip = try reader.decode(Revision.self, from: data)
                    precondition(original == roundTrip)
                    var changed = original
                    changed.first = "another heap-backed string"
                    changed.second = nil
                    precondition(changed != original && original.first == a && original.second == b)
                    let comment = Comment(number: flag ? 1 : 0, title: a, body: b)
                    nested(comment)
                    let copy = try reader.decode(Comment.self, from: writer.encode(comment))
                    precondition(Set([copy, comment]).count == 1)
                }
            }
        }
        for n in [Int.min, -1, 0, 1, Int.max] {
            let expected = Reading(live: n > 0, count: n, sample: -12.5, muted: n < 0, ready: n != 0, dirty: n == 0)
            precondition(Reading(packet: .count(n)) == expected)
            precondition(Event(packet: .count(n)) == nil)
        }
        precondition(Reading(packet: .empty) == nil && Event(packet: .empty) == nil)
        for i in 0..<128 {
            let s = String(repeating: "é", count: i)
            let p = Packet.text(s)
            precondition(Reading(packet: p) == nil)
            precondition(Event(packet: p) == Event(enabled: i != 0, time: nil, first: true, last: false))
            precondition(p == .text(s))
        }
        let keyed = Symbol(rawValue: "property")
        precondition(keyed[keyPath: \.hashValue] == keyed.hashValue)
        // Only the low bit of each standalone Bool register is defined.
        let badgeEqual = unsafeBitCast(dlsym(nil, "$s5Model5BadgeV23__derived_struct_equalsySbAC_ACtFZ")!,
                                       to: (@convention(thin) (String, UInt, String, UInt) -> Bool).self)
        let catalogEqual = unsafeBitCast(dlsym(nil, "$s5Model7CatalogV23__derived_struct_equalsySbAC_ACtFZ")!,
                                         to: (@convention(thin) (String, [String], UInt, String, [String], UInt) -> Bool).self)
        for bit: UInt in [0, 1] {
            let text = String(repeating: "catalog", count: 64)
            precondition(badgeEqual(text, 254 | bit, text, 252 | bit))
            precondition(!badgeEqual(text, 254 | bit, text, 252 | (bit ^ 1)))
            precondition(catalogEqual(text, [text], 254 | bit, text, [text], 252 | bit))
            precondition(!catalogEqual(text, [text], 254 | bit, text, [text], 252 | (bit ^ 1)))
        }
        @inline(never) func compareCatalogs<T: Equatable & Sendable>(_ first: T, _ second: T) -> Bool {
            first == second
        }
        @inline(never) func exerciseCatalog(_ source: [String], _ text: String) {
            let record = Catalog(title: text, names: source)
            precondition(record.active && record.names == source && record.title == text)
            var copy = Catalog(title: text, names: source, active: true)
            precondition(record == copy && compareCatalogs(record, copy))
            let boxed: Any = copy
            precondition(boxed as? Catalog == record)
            copy.names[0] += "!"
            precondition(copy != record && !compareCatalogs(record, copy) && record.names == source)
            copy.names = source
            copy.active.toggle()
            precondition(copy != record && !compareCatalogs(copy, record))
            copy.active = true
            copy.title += "?"
            precondition(copy != record && !compareCatalogs(copy, record))
            let selection = Selection(name: text)
            precondition(!selection.enabled && selection.elements.isEmpty && selection.name == text)
            let batch = Batch(visible: true, label: text)
            precondition(batch.icons == ["first", "a longer default value"] && batch.visible && batch.label == text)
            precondition(Batch(icons: source, visible: false, label: text) != batch)
        }
        precondition(MemoryLayout<Catalog>.size == 25 && MemoryLayout<Catalog>.stride == 32)
        precondition(MemoryLayout<Catalog>.alignment == 8 && MemoryLayout<Catalog>.offset(of: \.title) == 0)
        precondition(MemoryLayout<Catalog>.offset(of: \.names) == 16 && MemoryLayout<Catalog>.offset(of: \.active) == 24)
        precondition(MemoryLayout<Selection>.size == 32 && MemoryLayout<Selection>.offset(of: \.elements) == 8)
        precondition(MemoryLayout<Batch>.size == 32 && MemoryLayout<Batch>.offset(of: \.label) == 16)
        for n in 1...32 {
            let text = String(repeating: "café 🦦", count: n)
            var names = Array(repeating: text, count: n)
            let base = names.withUnsafeMutableBufferPointer { UInt(bitPattern: $0.baseAddress!) }
            exerciseCatalog(names, text)
            // A leaked owned argument would force a copy on the next mutation.
            let after = names.withUnsafeMutableBufferPointer { UInt(bitPattern: $0.baseAddress!) }
            precondition(base == after)
        }
        print("packed Bool pairs")
        """#
    try source.write(toFile: path("Options.swift"), atomically: true, encoding: .utf8)
    try client.write(toFile: path("main.swift"), atomically: true, encoding: .utf8)
    // Check concrete and generic equality imported from the textual
    // interface against the stock object's synthesized witnesses.
    try """
        import Model
        @inline(never) func same<T: Equatable>(_ a: T, _ b: T) -> Bool { a == b }
        @inline(never) func hash<T: Hashable>(_ value: T) -> Int { value.hashValue }
        @inline(never) func equal(_ x: Packet, _ y: Packet) -> Bool { x == y }
        for text in ["", "short", String(repeating: "long 🦦", count: 64)] {
            precondition(equal(.text(text), .text(text)) && !equal(.text(text), .count(42)))
            precondition(same(Packet.empty, Packet.empty))
            let x = Comment(number: 7, title: text)
            let y = Comment(number: 7, title: text + "!")
            precondition(x == x && x != y && same(x, x) && !same(x, y))
            precondition(Options(x: true) == Options(x: true, y: true))
            precondition(Device.Limits(note: text) != Device.Limits(note: text + "!"))
            let entry = Catalog(title: text, names: [text])
            precondition(entry == Catalog(title: text, names: [text], active: true))
            precondition(!same(entry, Catalog(title: text, names: [text], active: false)))
            precondition(Selection(name: text) == Selection(enabled: false, elements: [], name: text))
            precondition(Batch(visible: true, label: text).icons == ["first", "a longer default value"])
            let token = Symbol(rawValue: text), other = Symbol(rawValue: text + "!")
            precondition(token != other && same(token, token))
            precondition(Set([token, token, other]).count == 2 && token.hashValue == hash(token))
        }
        print("record equality")
        """.write(toFile: path("Equality.swift"), atomically: true, encoding: .utf8)
    let flags = ["-swift-version", "5", "-parse-as-library", "-module-name", "Model", "-c", path("Options.swift")]
    try run(["swiftc"] + flags + ["-emit-module", "-emit-module-path", path("stock/Model.swiftmodule"),
                                   "-o", path("stock/Model.o")])
    try run([driver, "--compatible", "--ftls-runtime"] + flags + [
        "-emit-module-interface-path", path("fast/Model.swiftinterface"), "-o", path("fast/Model.o")])
    try run(["swiftc", "-frontend", "-compile-module-from-interface", path("fast/Model.swiftinterface"),
             "-module-name", "Model", "-o", path("fast/Model.swiftmodule")])
    let runtime = root.appendingPathComponent("Sources/FTLSRuntime")
    let files = try FileManager.default.contentsOfDirectory(at: runtime, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "swift" }.map(\.path).sorted()
    try run(["swiftc", "-parse-as-library", "-module-name", "Support", "-whole-module-optimization",
             "-c", "-o", path("Support.o")] + files)
    // A client importing the serialized module may inline defaults. A sibling
    // primary calls the hidden generator in the defining file instead.
    try """
        let list = Catalog(title: "a", names: ["b"])
        let item = Selection(name: "d")
        precondition(list.active && !item.enabled && item.elements.isEmpty)
        var batch = Batch(visible: true, label: "e")
        precondition(batch.icons == ["first", "a longer default value"])
        batch.icons.append("changed")
        let next = Batch(visible: false, label: "f")
        precondition(next.icons == ["first", "a longer default value"] && batch.icons.count == 3)
        print("sibling defaults")
        """.write(toFile: path("stock/main.swift"), atomically: true, encoding: .utf8)
    try run(["swiftc", "-frontend", "-c", "-swift-version", "5", "-Onone", "-module-name", "Model",
             "-primary-file", path("stock/main.swift"), path("Options.swift"), "-o", path("Sibling.o")])
    for provider in ["stock", "fast"] {
        try linkNative(["swiftc", path("Sibling.o"), path(provider + "/Model.o"), path("Support.o"),
                        "-o", path("sibling")])
        guard try run([path("sibling")]) == "sibling defaults" else { throw Failure("sibling default arguments") }
    }
    for mode in ["-Onone", "-O"] {
        for (headers, implementation) in [("stock", "stock"), ("stock", "fast"), ("fast", "fast")] {
            try linkNative(["swiftc", mode, "-swift-version", "5", "-I", path(headers), path("main.swift"),
                            path(implementation + "/Model.o"), path("Support.o"), "-Xlinker", "--export-dynamic",
                            "-o", path("client")])
            guard try run([path("client")]) == "packed Bool pairs" else { throw Failure("packed Bool pair ABI") }
        }
        try linkNative(["swiftc", mode, "-swift-version", "5", "-I", path("fast"), path("Equality.swift"),
                        path("stock/Model.o"), "-o", path("equality")])
        guard try run([path("equality")]) == "record equality" else { throw Failure("record equality ABI") }
    }
    try verifyImportedTag(dir, driver)
    try verifyImportedRecord(dir, driver)
    print("Packed Bool pair checks passed")
}

private func verifyImportedTag(_ dir: URL, _ driver: String) throws {
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    try """
        public struct Ticket: Codable, Hashable, Sendable {
            public enum Phase: String, Codable, Sendable { case opened, closed = "finished" }
            public var title: String
            public var phase: Phase
            public init(title: String, phase: Phase) { self.title = title; self.phase = phase }
        }
        """.write(toFile: path("Values.swift"), atomically: true, encoding: .utf8)
    try """
        import Values
        public struct Match: Sendable, Equatable {
            public let group: String
            public let key: String
            public let phase: Ticket.Phase
            public let label: String
            public init(group: String, key: String, phase: Ticket.Phase, label: String) {
                self.group = group; self.key = key; self.phase = phase; self.label = label
            }
        }
        """.write(toFile: path("Matches.swift"), atomically: true, encoding: .utf8)
    try #"""
        import Values
        import Matches
        @inline(never) func equal<T: Equatable>(_ a: T, _ b: T) -> Bool { a == b }
        @inline(never) func make(_ phase: Ticket.Phase, _ label: String) -> Match {
            Match(group: "team", key: "42", phase: phase, label: label)
        }
        precondition(MemoryLayout<Match>.offset(of: \.phase) == 32)
        precondition(MemoryLayout<Match>.offset(of: \.label) == 40)
        for i in 0..<1024 {
            let text = String(repeating: "résumé 🦋", count: i % 19)
            let item = make(.closed, text)
            precondition(item.label == text && item.phase.rawValue == "finished")
            precondition(equal(item, make(.closed, text)) && !equal(item, make(.opened, text)))
            precondition(item == make(.closed, text) && item != make(.opened, text))
            let field = Array(Mirror(reflecting: item).children)[2]
            precondition(field.label == "phase" && field.value as? Ticket.Phase == .closed)
        }
        print("imported tag")
        """#.write(toFile: path("Consumer.swift"), atomically: true, encoding: .utf8)
    try verifyImportedPair(dir, driver, provider: "Values", consumer: "Matches", client: "Consumer.swift",
                           expected: "imported tag")
    print("Imported nested enum checks passed")
}

private func verifyImportedRecord(_ dir: URL, _ driver: String) throws {
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    try """
        public struct Ticket: Codable, Hashable, Sendable {
            public enum Phase: String, Codable, Sendable { case opened, closed }
            public var key: String
            public var phase: Phase
            public var title: String
            public var tags: [String]
            public var note: String?
            public init(key: String, phase: Phase, title: String, tags: [String], note: String?) {
                self.key = key
                self.phase = phase
                self.title = title
                self.tags = tags
                self.note = note
            }
        }
        """.write(toFile: path("Tickets.swift"), atomically: true, encoding: .utf8)
    try """
        import Tickets
        public struct Row: Equatable, Sendable {
            public let item: Ticket
            public let index: Int
            public let origin: String?
            public init(item: Ticket, index: Int, origin: String? = nil) {
                self.item = item
                self.index = index
                self.origin = origin
            }
        }
        """.write(toFile: path("Rows.swift"), atomically: true, encoding: .utf8)
    try #"""
        import Tickets
        import Rows

        @inline(never) func identity<T>(_ x: T) -> T { x }
        @inline(never) func equal<T: Equatable>(_ a: T, _ b: T) -> Bool { a == b }
        precondition(MemoryLayout<Ticket>.size == 64)
        precondition(MemoryLayout<Row>.size == 88 && MemoryLayout<Row??>.size == 88)
        precondition(MemoryLayout<Row>.offset(of: \.index) == 64)
        precondition(MemoryLayout<Row>.offset(of: \.origin) == 72)
        let large = String(repeating: "résumé", count: 9)
        for i in 0..<256 {
            var first = Ticket(key: large, phase: .opened, title: "name", tags: [large], note: i % 2 == 0 ? large : nil)
            let row = Row(item: first, index: i)
            let explicit = Row(item: first, index: i, origin: nil)
            precondition(row.item == first && row == explicit && equal(row, explicit))
            first.tags[0] += "!"
            precondition(row.item.tags == [large] && row != Row(item: first, index: i))
            first.tags[0] = large
            first.phase = .closed
            precondition(!equal(row, Row(item: first, index: i)))
            let tagged = Row(item: row.item, index: i, origin: large)
            let list: [Row??] = [nil, .some(nil), .some(.some(row)), .some(.some(tagged))]
            let other = identity(list)
            precondition(other[0] == nil && other[1] == .some(nil) && other[2] == .some(.some(row)))
            precondition(other[3] == .some(.some(tagged)) && tagged != row)
            precondition(Mirror(reflecting: row).children.first?.value as? Ticket == row.item)
        }
        print("imported records")
        """#.write(toFile: path("RowClient.swift"), atomically: true, encoding: .utf8)
    try verifyImportedPair(dir, driver, provider: "Tickets", consumer: "Rows", client: "RowClient.swift",
                           expected: "imported records")
    print("Imported record checks passed")
}

private func verifyImportedPair(_ dir: URL, _ driver: String, provider: String, consumer: String,
                                client: String, expected: String) throws {
    func path(_ file: String) -> String { dir.appendingPathComponent(file).path }
    for name in [provider, consumer] {
        let args = ["-parse-as-library", "-swift-version", "6", "-module-name", name, "-c", path(name + ".swift")]
        let stock = path("stock/" + name)
        let fast = path("fast/" + name)
        try run(["swiftc", "-I", path("stock")] + args + ["-emit-module", "-emit-module-path",
                                                          stock + ".swiftmodule", "-o", stock + ".o"])
        let imports = name == provider ? [] : ["--ftls-import", path("fast/" + provider + ".ftlsmodule")]
        try run([driver, "--compatible", "--ftls-runtime"] + args + imports + [
            "-emit-module-path", fast + ".ftlsmodule", "-emit-module-interface-path",
            fast + ".swiftinterface", "-o", fast + ".o"])
        try run(["swiftc", "-frontend", "-compile-module-from-interface", fast + ".swiftinterface",
                 "-module-name", name, "-I", path("fast"), "-o", fast + ".swiftmodule"])
    }
    for (headers, values, matches) in [("stock", "fast", "fast"), ("fast", "stock", "stock"),
                                      ("stock", "stock", "fast"), ("fast", "fast", "stock")] {
        try linkNative(["swiftc", "-O", "-swift-version", "6", "-I", path(headers), path(client),
                        path(values + "/" + provider + ".o"), path(matches + "/" + consumer + ".o"), path("Support.o"),
                        "-o", path("client")])
        guard try run([path("client")]) == expected else { throw Failure("imported pair ABI") }
    }
}


// Each optional BundlePart contributes presence and three String pairs.
// Vary the Double? count so the last lane belongs to the last String.
private func projectionFixture(_ width: Int) -> (definition: String, client: String) {
    let floats = (1...7).first { (width - 2 - 2 * $0).isMultiple(of: 7) }!
    let parts = (width - 2 - 2 * floats) / 7
    let name = "Batch\(width)"
    var fields = "", reads = "", writes = ""
    for i in 0..<floats {
        fields += "public var sample\(i): Double?\n"
        reads += "if let n = sample\(i) { items.append(.number(n)) } else { items.append(.empty) }\n"
        writes += """
            if keep(\(i)) {
                batch.sample\(i) = -\(i + 1).25
                expected.append(.number(-\(i + 1).25))
            } else { expected.append(.empty) }

            """
    }
    for i in 0..<parts {
        fields += "public var part\(i): BundlePart?\n"
        reads += """
            if let p = part\(i) {
                items.append(.text(p.label))
                items.append(.text(p.source))
                items.append(.text(p.text))
            } else { items.append(.empty) }

            """
        writes += "add(&batch.part\(i), \(i))\n"
    }
    let definition = """
        public struct \(name): Codable {
            public var name: String
            \(fields)
            public init(name: String) { self.name = name }
            public var snapshot: Tree {
                var items: [Tree] = [.text(name)]
                \(reads)
                return .children(items)
            }
        }

        """
    let client = """
        func check\(name)() {
            for pattern in 0..<4 {
                func keep(_ i: Int) -> Bool { pattern == 0 || pattern == 1 + i % 2 }
                var batch = \(name)(name: "start")
                var expected: [Tree] = [.text("start")]
                func add(_ slot: inout BundlePart?, _ i: Int) {
                    guard keep(i) else { expected.append(.empty); return }
                    let a = "label-" + String(i)
                    let b = "source-" + String(i)
                    let c = long + String(i)
                    slot = BundlePart(label: a, source: b, text: c)
                    expected += [.text(a), .text(b), .text(c)]
                }
                \(writes)
                precondition(batch.snapshot == .children(expected))
                precondition(batch[keyPath: \\.snapshot] == .children(expected))
            }
        }
        check\(name)()

        """
    return (definition, client)
}

private func verifyRawEnums(_ root: URL, _ temp: URL, _ driver: String) throws {
    try verifyScalarRecords(root, temp, driver)
    try verifyBorrowedGetter(temp, driver)
    try verifyIsolatedGetter(temp, driver, classBound: false)
    try verifyIsolatedGetter(temp, driver, classBound: true)
    let dir = temp.appendingPathComponent("WireABI")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    func write(_ name: String, _ source: String) throws {
        try source.write(toFile: path(name), atomically: true, encoding: .utf8)
    }
    // Cover each direct optional width with its payload starting in
    // x6 or x7. Swift splits the remaining arguments across the stack.
    var edges = ""
    var calls = ""
    for width in 1...3 {
        let child = "Payload" + String(width)
        let words = (0..<width).map { "p" + String($0) }
        let declarations = words.map { "public var \($0): Int" }.joined(separator: "\n")
        let parameters = words.map { "\($0): Int" }.joined(separator: ", ")
        let assignments = words.map { "self.\($0) = \($0)" }.joined(separator: "\n")
        let values = words.enumerated().map { "\($1): \(-41 - $0)" }.joined(separator: ", ")
        edges += """
            public struct \(child): Codable, Hashable {
                \(declarations)
                public init(\(parameters)) {
                    \(assignments)
                }
            }

            """
        for first in [6, 7] {
            let parent = "Spill" + String(width) + "At" + String(first)
            let pad = first == 7 ? "public var pad: Int" : ""
            let argument = first == 7 ? "pad: Int, " : ""
            let assign = first == 7 ? "self.pad = pad" : ""
            let extra = first == 7 ? "pad: 71, " : ""
            edges += """
                public struct \(parent): Codable, Hashable {
                    public var left: String
                    public var middle: String
                    public var right: String
                    \(pad)
                    public var item: \(child)?
                    public var last: Int
                    public init(left: String, middle: String, right: String, \(argument)item: \(child)?, last: Int) {
                        self.left = left
                        self.middle = middle
                        self.right = right
                        \(assign)
                        self.item = item
                        self.last = last
                    }
                }

                """
            calls += """
                for item in [nil, \(child)(\(values))] {
                    let row = \(parent)(left: long, middle: "m", right: long, \(extra)item: item, last: -73)
                    precondition(row.item == item && row.last == -73 && row.right == long)
                }

                """
        }
    }
    // Cross the former getter limit, a large nested layout, and the
    // upper bound for a record. Exercise whole and split-object calls.
    for width in [247, 248, 249, 455, 457, 499, 500] {
        let fixture = projectionFixture(width)
        edges += fixture.definition
        calls += fixture.client
    }
    try write("Spills.swift", edges)
    // Exercise a high mask bit, scattered ARC fields, outgoing spills,
    // extended substitutions, and a getter past the old fixed LR slot.
    let slots = 0..<72
    let kinds = slots.map { i in
        switch i {
        case 67: "String"
        case 68, 71: "Bool"
        case 69: "Int?"
        default: i % 5 == 0 ? "String?" : "Int"
        }
    }
    let fields = slots.map { "public var v\($0): " + kinds[$0] }
    let arguments = slots.map { "v\($0): " + kinds[$0] + (kinds[$0].hasSuffix("?") ? " = nil" : "") }
    let values = slots.map { i in
        let value = switch i {
        case 0, 65, 67: "long"
        case 68, 71: "true"
        case 69: "-17"
        default: kinds[i] == "Int" ? String(i) : "nil"
        }
        return "v\(i): " + value
    }
    let assignments = slots.map { "self.v\($0) = v\($0)" }
    try write("Wide.swift", """
        public struct Sparse: Codable, Hashable {
            public var name: String
            \((0..<84).map { "public var value\($0): String?" }.joined(separator: "\n"))
            public var count: Int?
            public init(name: String) { self.name = name }
        }
        public struct Wide: Codable, Hashable, Identifiable {
            public var title: String
            \(fields.joined(separator: "\n"))
            public var id: String { title }
            public var ready: Bool { v71 }
            public init(title: String, \(arguments.joined(separator: ", "))) {
                self.title = title
                \(assignments.joined(separator: "\n"))
            }
        }
        """)
    for (name, count) in [("Almost", 255), ("Full", 256)] {
        let cases = (0..<count).map { "t\($0)" }.joined(separator: ", ")
        let initializer = count == 256 ? """
            public init?(key: String) {
                guard key == "t255" else { return nil }
                self = .t255
            }
            """ : ""
        try write(name + ".swift", """
            public enum \(name): String, Hashable, Sendable {
                case \(cases)
                \(initializer)
            }
            """)
    }
    try write("Kind.swift", """
        public struct PathSummary: Equatable {
            public let name: String
            public let visible: Bool
            public let groups: [String]
            public let paths: [String]
            public init(name: String, visible: Bool, groups: [String], paths: [String]) {
                self.name = name
                self.visible = visible
                self.groups = groups
                self.paths = paths
            }
            public var title: String? {
                guard visible else { return nil }
                let prefix = switch (groups.contains("a"), groups.contains("b")) {
                case (true, true): name + " both"
                case (false, true): "second"
                default: "other"
                }
                let list = paths.count > 1 ? paths.dropLast().joined(separator: ",") + "/" + paths[paths.count - 1] : paths.first
                return prefix + ":" + (list ?? "none")
            }
        }
        public func matchingPart(_ text: String, _ skip: Bool) -> Bool {
            text.split(separator: "/", omittingEmptySubsequences: skip).dropFirst().contains { ["", "a", "é"].contains($0) }
        }
        public func validParts(_ text: String) -> Bool {
            let parts = text.split(separator: "/", omittingEmptySubsequences: false)
            return parts.dropFirst().allSatisfy { !$0.isEmpty }
        }
        public func matchPosition(_ values: [String]) -> Int {
            values.dropFirst().firstIndex { $0 == "a" } ?? -1
        }
        private struct Coordinates {
            let point: (x: Int, y: Int)
            init(_ point: (Int, Int)) { self.point = point }
        }
        public func coordinateDifference(_ x: Int, _ y: Int) -> Int {
            let location = Coordinates((x, y))
            return location.point.y - location.point.x
        }
        func unnamedPair(_ first: String, _ second: String) -> (String, String) {
            (first, second)
        }
        public func reversedPair(_ first: String, _ second: String) -> String {
            let named: (start: String, end: String) = unnamedPair(first, second)
            let plain: (String, String) = named
            return named.end + plain.0
        }
        public func interveningCount(_ rows: [String], _ previous: [String]) -> Int {
            let retained = Set(previous)
            let last = rows.lastIndex { retained.contains($0) } ?? -1
            return rows.prefix(last + 1).filter { !retained.contains($0) }.count
        }
        public func latestNonzero(_ values: [Int], _ n: Int) -> Int {
            values.prefix(n).lastIndex(where: { $0 != 0 }) ?? -1
        }
        public func latestTail(_ values: [Int]) -> Int {
            values.dropFirst().lastIndex { value in value < 0 } ?? -1
        }
        public func latestDivisor(_ values: [Int]) -> Int {
            values.lastIndex { 88 / $0 == 11 } ?? -1
        }
        public func firstNonempty(_ values: [String], _ n: Int) -> String? {
            values.prefix(n).first { !$0.isEmpty }
        }
        public func missingCount(_ values: [String], _ retained: [String]) -> Int {
            let present = Set(retained)
            return values.filter { !present.contains($0) }.count
        }
        public func membership(_ a: [String], _ b: [String], _ key: String) -> Int {
            var values = Set(a)
            let snapshot = values
            values = Set(b)
            if values == snapshot { return values.count }
            if snapshot.contains(key) { return -1 }
            if values.isEmpty { return -2 }
            return Set(a + b).contains(key) ? -3 : -4
        }
        public func distinctString(_ values: [String]) -> Int { Set(values).count }
        public func distinctInt(_ values: [Int]) -> Int { Set(values).count }
        public func distinctUInt8(_ values: [UInt8]) -> Int { Set(values).count }
        public func distinctBool(_ values: [Bool]) -> Int { Set(values).count }
        public func combined(_ a: [String], _ b: [String]) -> Int {
            Set(a + b).count
        }
        public func picked(_ head: String, _ words: [String]) -> String? {
            var local = words
            for word in [head] + local where !word.isEmpty {
                local.append("added")
                for prefix in ["+", "-"] where word.hasPrefix(prefix) {
                    return word
                }
            }
            return nil
        }
        public func joinedPrefix(_ values: [String], _ count: Int) -> String {
            values.dropLast(count).joined(separator: "|")
        }
        struct SegmentSummary: CustomStringConvertible {
            let active: Bool
            let bounds: (low: Int, high: Int)
            let length: Int
            let gaps: Int
            init?(words: [String], seen: [String], active: Bool, bounds: (Int, Int)) {
                let found = Set(seen)
                self.active = active
                self.bounds = bounds
                length = words.count
                gaps = words.filter { !found.contains($0) }.count
                guard active || gaps > 0 else { return nil }
            }
            var description: String {
                let state = active ? "yes" : "no"
                return "\\(state) \\(bounds.low) \\(bounds.high) \\(length) \\(gaps)"
            }
        }
        public func segmentText(_ words: [String], _ seen: [String], _ valid: Bool) -> String {
            guard let record = SegmentSummary(words: words, seen: seen, active: valid, bounds: (3, 9)) else { return "none" }
            return record.description
        }
        public struct Refusal: Error, Sendable, CustomStringConvertible {
            public let reason: String
            public init(_ reason: String) { self.reason = reason }
            public var description: String { reason }
        }
        public struct Caption: CustomStringConvertible {
            public let description: String
            public init(description: String) { self.description = description }
        }
        public func selectLabel(_ text: String) -> String {
            let item = Labels.Item(title: "!", value: "?", note: "none")
            return item.select(text)
        }
        public enum Kind: String, Codable, CaseIterable, Sendable {
            case local, remote = "on-another-computer", special = "⚠️"
            public static func accepts(_ label: String) -> Bool { Labels.parse(label) != nil }
            public static let legacy = "previous-generation-channel"
            public static var everyKind: [String] { allCases.map(\\.rawValue) + [legacy] }
        }
        """)
    try write("Labels.swift", #"""
        private extension StringProtocol {
            var unpadded: String {
                var value = Substring(self)
                while let first = value.first, first.isWhitespace { value.removeFirst() }
                while let last = value.last, last.isWhitespace { value.removeLast() }
                return String(value)
            }
        }
        public enum Labels {
            public struct Item: Equatable, Sendable {
                public var title: String
                public var value: String
                public var note: String
                public init(title: String, value: String, note: String) {
                    self.title = title
                    self.value = value
                    self.note = note
                }
                static func cleaned(_ value: Substring) -> String { String(value.dropFirst()) }
                func select(_ text: String) -> String {
                    let parts = text.split(separator: "/", omittingEmptySubsequences: false)
                    let match = parts.first(where: { $0.hasPrefix(title) }) ?? parts.first(where: { $0.hasPrefix(value) })
                    return match.map(Self.cleaned) ?? note
                }
            }
            public static func decorate(_ text: String) -> String { "#" + text }
            public static func parse(_ text: String) -> Item? {
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                guard let index = lines.firstIndex(where: { !$0.unpadded.isEmpty }) else { return nil }
                let head = lines[index].unpadded.dropFirst(1)
                guard let range = head.ranges(of: "::").last else { return nil }
                let title = head[..<range.lowerBound].unpadded
                let value = head[range.upperBound...].unpadded
                let note = lines[(index + 1)...].joined(separator: "\n").unpadded
                return Item(title: title, value: value, note: note)
            }
        }
        """#)
    try write("Swapped.swift", """
        public struct Swapped: Codable, Hashable {
            public let x: Int
            public let y: Int
            public init(x: Int, y: Int) { self.x = y; self.y = x }
        }
        """)
    try write("Endpoints.swift", """
        public struct Endpoints: Codable, Hashable {
            public var start: Int?
            public var end: Int?
            public init(start: Int?, end: Int?) { self.start = start; self.end = end }
        }
        """)
    try write("Flags.swift", """
        public func decide(_ flag: Bool) -> Int { flag ? 83 : 17 }
        """)
    try write("Integer.swift", """
        extension FixedWidthInteger {
            public init(bounded x: Double) {
                if x.isNaN { self = 0 }
                else if let n = Self(exactly: x.rounded(.towardZero)) { self = n }
                else { self = x < 0 ? .min : .max }
            }
        }
        public func narrow(_ x: Double) -> Int { Int(bounded: x) }
        public func wide(_ x: Double) -> Int64 { Int64(bounded: x) }
        """)
    try write("Tree.swift", """
        public enum Tree: Equatable, Sendable {
            case empty
            case name(String)
            case pending
            case text(String)
            case number(Double)
            case retired
            case flag(Bool)
            case children([Tree])
            case fields([String: Tree])
        }
        """)
    try write("TreeMembers.swift", """
        extension Tree {
            public var number: Double? {
                if case .number(let n) = self { return n }
                return nil
            }
            public var text: String? {
                if case .text(let t) = self { return t }
                return nil
            }
            public var flag: Bool? {
                if case .flag(let b) = self { return b }
                return nil
            }
            public var items: [Tree]? {
                if case .children(let items) = self { return items }
                return nil
            }
            public subscript(key: String) -> Tree {
                if case .fields(let items) = self { return items[key] ?? .empty }
                return .empty
            }
            public subscript(i: Int) -> Tree {
                if case .children(let items) = self, i >= 0, i < items.count { return items[i] }
                return .empty
            }
        }
        public func nested(_ value: String) -> Tree? {
            if value.isEmpty { return nil }
            return .fields(["k": .children([.text(value), .number(-3.25), .flag(false)])])
        }
        public func roundTripTree(_ text: String) -> Int {
            var children: [Tree] = [.text(text), .number(-3.5)]
            let snapshot = children
            children.append(.name(text))
            children.append(.pending)
            children.append(.retired)
            guard case .pending = children[3], case .retired = children[4] else { return -7 }
            if children == snapshot || children[0] == children[2] { return -1 }
            var fields: [String: Tree] = ["first": .children(children)]
            let original = fields
            fields["first"] = .fields(original)
            if fields == original || fields["absent"] != nil { return -2 }
            guard case .fields(let inner) = fields["first"] ?? .empty else { return -3 }
            guard case .children(let items) = inner["first"] ?? .empty else { return -4 }
            guard case .number(let d) = items[1], d == -3.5 else { return -5 }
            guard case .text(let value) = items[0] else { return -6 }
            return value.count
        }
        """)
    try write("Log.swift", """
        public struct BundlePart: Codable, Hashable {
            public var label: String
            public var source: String
            public var text: String
            public init(label: String, source: String, text: String) {
                self.label = label
                self.source = source
                self.text = text
            }
        }
        public struct Volume: Codable, Hashable {
            public var count: Int
            public var start: Int64
            public var end: Int64
            public init(count: Int, start: Int64, end: Int64) {
                self.count = count
                self.start = start
                self.end = end
            }
        }
        public struct Mount: Codable, Hashable {
            public var name: String
            public var label: String?
            public var volume: Volume?
            public var path: String?
            public init(name: String, label: String? = nil, volume: Volume? = nil, path: String? = nil) {
                self.name = name
                self.label = label
                self.volume = volume
                self.path = path
            }
        }
        public struct Paths: Codable, Equatable {
            public var folder: String
            public var paths: [String]
            public static let root = "a long default folder value"
            public static let fallback = ["a", "the second default path", "a"]
            public init(folder: String = Paths.root, paths: [String] = Paths.fallback) {
                self.folder = folder
                self.paths = paths
            }
            enum CodingKeys: String, CodingKey { case folder, paths }
            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                folder = try c.decodeIfPresent(String.self, forKey: .folder) ?? Self.root
                paths = try c.decodeIfPresent([String].self, forKey: .paths) ?? Paths.fallback
            }
        }
        public struct Folder: Codable, Equatable {
            public var label: String
            public var paths: [String]
            public init(label: String, paths: [String]) {
                self.label = label
                self.paths = paths
            }
            public var hint: String? {
                if paths.isEmpty { return nil }
                return label
            }
        }
        public struct Group: Codable, Equatable {
            public var paths: [String]
            public var label: String
            public var other: [String]
            public init(paths: [String], label: String, other: [String]) {
                self.paths = paths
                self.label = label
                self.other = other
            }
            public var hint: String? {
                if paths.count == other.count { return nil }
                return label
            }
        }
        public struct SavedPaths: Codable, Equatable {
            public var name: String
            public var title: String
            public var paths: [String]
            private enum CodingKeys: String, CodingKey {
                case name
                case title = "label"
                case paths = "folders"
            }
            public init(name: String, title: String, paths: [String]) {
                self.name = name
                self.title = title
                self.paths = paths
            }
            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                name = try c.decode(String.self, forKey: .name)
                title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
                paths = try c.decodeIfPresent([String].self, forKey: .paths) ?? []
            }
        }
        public struct Entry: Codable, Hashable {
            public enum Level: String, Codable { case verbose, info, warn }
            public var key: String
            public var level: Level
            public var label: String
            public var notes: [String]
            public var author: String?

            public init(key: String, level: Level, label: String, notes: [String] = [], author: String? = nil) {
                self.key = key
                self.level = level
                self.label = label
                self.notes = notes
                self.author = author
            }

            public init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                key = try values.decode(String.self, forKey: .key)
                level = try values.decodeIfPresent(Level.self, forKey: .level) ?? .info
                label = try values.decodeIfPresent(String.self, forKey: .label) ?? ""
                notes = try values.decodeIfPresent([String].self, forKey: .notes) ?? []
                author = try values.decodeIfPresent(String.self, forKey: .author)
            }
        }
        public struct Log: Codable, Hashable {
            public enum State: String, Codable { case off, on }
            public var time: Double
            public var state: State
            public var source: String
            public var target: String
            public var note: String?
            public init(time: Double, state: State, source: String, target: String, note: String? = nil) {
                self.time = time
                self.state = state
                self.source = source
                self.target = target
                self.note = note
            }
        }
        """)
    try write("Projection.swift", """
        public struct Directory: Codable, Hashable {
            public var name: String
            public var channels: [Channel]
            public var names: [String: String]
            public var answers: [String: String]?
            public init(name: String, channels: [Channel], names: [String: String] = [:], answers: [String: String]? = nil) {
                self.name = name
                self.channels = channels
                self.names = names
                self.answers = answers
            }
        }
        public func selectedValue(_ map: [String: String], _ label: String) -> String {
            map.first { $0.key.lowercased() == label }?.value ?? ""
        }
        public func selectedKey(_ map: [String: String], _ value: String) -> String {
            let hit = map.first(where: { pair in pair.value == value })
            return hit?.key ?? ""
        }
        public func dictionaryText(_ label: String) -> String {
            var names: [String: String] = ["one": label]
            names["two"] = "b"
            var values = names.mapValues(Tree.text)
            values["three"] = .flag(false)
            let strings = values.compactMapValues { $0.text }
            return (strings["one"] ?? "") + (strings["two"] ?? "") + (strings["three"] ?? "!")
        }
        public struct PartFirst: Codable, Hashable {
            public var source: BundlePart
            public var name: String
            public init(source: BundlePart, name: String) {
                self.source = source
                self.name = name
            }
        }
        public struct Page: Codable, Hashable {
            public enum Phase: String, Codable, Hashable { case ready, blank }
            public var phase: Phase
            public var rows: [BundlePart]
            public init(_ phase: Phase, rows: [BundlePart] = []) {
                self.phase = phase
                self.rows = phase == .ready ? rows : []
            }
            public static func choose(first: [BundlePart], second: [BundlePart]) -> Page {
                let copies = (first.isEmpty ? second : first).map { copy($0) }
                return Page(.ready, rows: copies)
            }
            static func copy(_ part: BundlePart) -> BundlePart {
                BundlePart(label: part.label, source: part.source, text: part.text)
            }
            public static let blank = Page(.blank)
            public var isBlank: Bool { phase == .blank }
        }
        public struct Attachment: Codable, Hashable {
            public var key: String
            public var label: String
            public var links: [String]?
            public init(key: String, label: String, links: [String]? = nil) {
                self.key = key
                self.label = label
                self.links = links
            }
        }
        public struct FilterSettings: Codable, Hashable {
            public var title: String
            public var first: Kind?
            public var enabled: Bool = true
            public var page: Page?
            public var count: Int = 0
            public var muted: [String]?
            public var attachment: Attachment?
            public var second: Kind?
            public var timestamp: Double
            private var starred: Bool?
            public var favorite: Bool {
                get { starred == true }
                set { starred = newValue ? true : nil }
            }
            public var display: String { title }
            public var filtered: Bool { muted != nil }
            public func hides(_ name: String) -> Bool { (muted ?? []).contains(name) }
            public func allows(_ kind: Kind) -> Bool {
                enabled && !(muted ?? []).contains(kind.rawValue) && second != kind
            }
            public init(title: String, timestamp: Double) {
                self.title = title
                self.timestamp = timestamp
            }
        }
        public struct SavedFilter: Codable, Equatable {
            public var name: String
            public var settings: FilterSettings
            public var attachments: [Attachment]
            public init(name: String, settings: FilterSettings, attachments: [Attachment]) {
                self.name = name
                self.settings = settings
                self.attachments = attachments
            }
            public var total: Int { attachments.reduce(0) { $0 + $1.key.count } }
        }
        public struct Delivery: Codable {
            public var subject: String
            public var target: String?
            public var filter: SavedFilter?
            public var page: Page?
            public var file: Attachment?
            public var details: [String: String]?
            public var enabled: Bool?
            public var items: [FilterSettings]?
            public init(subject: String) { self.subject = subject }
            public func title() -> String {
                var values: [String: Tree] = ["title": .text(subject)]
                func put(_ key: String, _ value: String?) {
                    if let value { values[key] = .text(value) }
                }
                put("title", target)
                put("ignored", nil)
                return Tree.fields(values)["title"].text ?? ""
            }
            public static func make(_ name: String, target: String? = nil) -> Delivery? {
                if name.isEmpty { return nil }
                var result = Delivery(subject: name)
                result.target = target
                return result
            }
            public static let revision: UInt16 = 32769
            public static func package(subject: String, target: String?, page: Page, items: [FilterSettings],
                                       enabled: Bool, file: Attachment?, details: [String: String]? = nil) -> Delivery {
                var result = Delivery(subject: subject)
                result.target = target
                result.page = page
                result.items = items
                result.enabled = enabled
                result.file = file
                result.details = details
                return result
            }
        }
        public struct Preferences: Codable, Hashable {
            public var name: String
            public var path: String
            public var enabled: Bool
            public var count: Int
            public var date: Double
            public var visible: Bool?
            public var local: Bool?
            public var kind: Kind?
            public var page: Page?
            public var attachment: Attachment?
            public init(name: String, path: String, enabled: Bool, count: Int, date: Double) {
                self.name = name
                self.path = path
                self.enabled = enabled
                self.count = count
                self.date = date
            }
            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                name = try c.decode(String.self, forKey: .name)
                path = try c.decodeIfPresent(String.self, forKey: .path) ?? "~"
                enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
                count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
                date = try c.decodeIfPresent(Double.self, forKey: .date) ?? 0
                visible = try c.decodeIfPresent(Bool.self, forKey: .visible) == true ? true : nil
                kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? nil
                attachment = try? c.decodeIfPresent(Attachment.self, forKey: .attachment)
            }
        }
        public struct Bulletin: Codable, Hashable {
            public var name: String
            public var page: Page?
            public var source: BundlePart?
            public var muted: Bool?
            public var sequence: Int?
            public var labels: [String]?
            public var attachment: Attachment?
            public init(name: String) { self.name = name }
        }
        public struct Packet: Codable, Hashable {
            public var name: String
            public var source: BundlePart?
            public var counter: Int
            public var attachment: Attachment?
            public var destination: BundlePart?
            public var tail: String
            public init(name: String, source: BundlePart? = nil, counter: Int, attachment: Attachment? = nil, destination: BundlePart? = nil, tail: String) {
                self.name = name
                self.source = source
                self.counter = counter
                self.attachment = attachment
                self.destination = destination
                self.tail = tail
            }
        }
        public struct Archive: Codable {
            public var name: String
            public var rows: [Wide]
            public var labels: [String]
            public var count: Int
            public init(name: String, rows: [Wide], labels: [String], count: Int) {
                self.name = name
                self.rows = rows
                self.labels = labels
                self.count = count
            }
        }
        public func loadWide(_ value: String) -> String {
            let source: [Tree] = [.text(value), .empty]
            let rows = source.compactMap(Wide.init(tree:))
            let archive = Archive(name: "sample", rows: rows, labels: [], count: 1)
            return archive.rows[0].v67
        }
        extension Wide {
            public var tree: Tree { .text(v67) }
            public init?(tree: Tree) {
                guard let long = tree.text else { return nil }
                self.init(title: long, \(values.joined(separator: ", ")))
            }
        }
        extension Log {
            public var tree: Tree {
                var fields: [String: Tree] = ["state": .text(state.rawValue), "time": .number(time),
                                             "source": .text(source), "target": .text(target)]
                if let note { fields["note"] = .text(note) }
                return .fields(fields)
            }
            public init?(tree: Tree) {
                guard let s = tree["state"].text.flatMap(State.init(rawValue:)) else { return nil }
                self.init(time: tree["time"].number ?? 0, state: s, source: tree["source"].text ?? "",
                          target: tree["target"].text ?? "", note: tree["note"].text)
            }
        }
        """)
    try write("Timing.swift", """
        public struct Transition: Codable, Hashable {
            public enum State: String, Codable { case start, end }
            public var state: State
            public var label: String
            public var title: String
            public var prior: Log.State?
            public init(state: State, label: String, title: String, prior: Log.State? = nil) {
                self.state = state
                self.label = label
                self.title = title
                self.prior = prior
            }
        }
        public struct Timing: Codable, Hashable {
            public var label: String
            public var note: String?
            public var end: Double?
            public init(label: String, note: String?, end: Double?) {
                self.label = label
                self.note = note
                self.end = end
            }
        }
        """)
    try write("Span.swift", """
        public struct Span: Codable, Hashable {
            public enum Mode: String, Codable { case active, paused }
            public var label: String
            public var start: Double
            public var end: Double?
            public var mode: Mode
            public var pinned: Bool
            public var elapsed: Double?
            public var reason: String?

            public init(label: String, start: Double, end: Double? = nil, mode: Mode = .active, pinned: Bool = false) {
                self.label = label
                self.start = start
                self.end = end
                self.mode = mode
                self.pinned = pinned
            }
            public var active: Bool { mode == .active }
        }
        """)
    try write("Tags.swift", """
        public struct Tags: Codable, Hashable {
            public var label: String
            public var names: [String]
            public var visible: Bool
            public var title: String
            public init(label: String, names: [String] = [], visible: Bool, title: String) {
                self.label = label
                self.names = names
                self.visible = visible
                self.title = title
            }
        }
        """)
    try write("Endpoint.swift", """
        public struct Endpoint: RawRepresentable, Codable, Hashable {
            public let rawValue: String
            public init(rawValue: String) { self.rawValue = rawValue }
            public static let local = Endpoint(rawValue: "here")
            public static let defaults: [Endpoint] = [.local]
            public func key(for channel: Channel) -> String { rawValue + ":" + channel.rawValue }
            public static func resolve(from value: String) -> (channel: Channel, endpoint: Endpoint?) {
                for item in defaults {
                    for channel in Channel.allCases where item.key(for: channel) == value {
                        return (channel, item)
                    }
                }
                return (.retired, nil)
            }
            public init(from input: Decoder) throws {
                rawValue = try input.singleValueContainer().decode(String.self)
            }
            public func encode(to output: Encoder) throws {
                var box = output.singleValueContainer()
                try box.encode(rawValue)
            }
        }
        """)
    try write("Inbox.swift", """
        public struct Contact: Equatable, Identifiable {
            public var label: String
            public var note: String?
            public var groups: [String]
            public var id: String { label }
            public init(label: String, note: String? = nil, groups: [String] = ["friends", "work"]) {
                self.label = label
                self.note = note
                self.groups = groups
            }
        }
        public func groupCount(_ label: String) -> Int { Contact(label: label).groups.count }
        import Foundation
        public struct Notice: Codable, Hashable {
            public enum State: String, Codable { case started, finished }
            public enum Reason: String, Codable { case user, timeout = "time-out" }
            public var label: String
            public var state: State
            public var summary: String
            public var done: Bool?
            public var reason: Reason?
            public var stamp: Date
            public var expires: Date?
            public init(label: String, state: State, summary: String, done: Bool? = nil,
                        reason: Reason? = nil, stamp: Date, expires: Date? = nil) {
                self.label = label
                self.state = state
                self.summary = summary
                self.done = done
                self.reason = reason
                self.stamp = stamp
                self.expires = expires
            }
        }
        public func seconds(_ input: Double) -> Double {
            Date(timeIntervalSince1970: input).timeIntervalSince1970
        }
        public struct Capacity: Codable, Hashable {
            public var count: Int
            public var length: Int64
            public var width: Int64
            public var height: Int64
            public init(count: Int, length: Int64, width: Int64, height: Int64) {
                self.count = count
                self.length = length
                self.width = width
                self.height = height
            }
            public static let scale: Int64 = 1_073_741_824
            public static let normal = Capacity(count: 3, length: 4 * scale, width: 5 * scale, height: 6 * scale)
        }
        public struct DocumentName: Equatable, Sendable {
            public enum Mode: Equatable, Sendable { case view, edit, preview }
            public let title: String
            public let mode: Mode
            public init(_ title: String, mode: Mode = .view) {
                self.title = title
                self.mode = mode
            }
        }
        public struct DisplayTitle: Equatable {
            public var text: String
            public init(text: String) { self.text = text }
            public var upper: String { text.uppercased() }
            public init?(reading value: String) {
                guard !value.isEmpty else { return nil }
                self.init(text: value)
            }
        }
        public struct MailRoute: Equatable {
            public static let prefix = "wire="
            public var title: String
            public var subtitle: String
            public var items: [String]
            public init(title: String, subtitle: String, items: [String] = []) {
                self.title = title
                self.subtitle = subtitle
                self.items = items
            }
            public var label: String { Self.prefix + title }
            public var preferred: MailRoute? { selecting(.priority) }
            public func selecting(_ channel: Channel) -> MailRoute? {
                guard let item = items.first(where: channel.accepts) else { return nil }
                return MailRoute(title: item, subtitle: subtitle)
            }
            public init?(reading text: String) {
                var value = Substring(text)
                while let last = value.last, last.isWhitespace { value = value.dropLast() }
                guard let range = value.range(of: Self.prefix) else { return nil }
                value = value[range.upperBound...]
                self.init(title: String(value), subtitle: "")
            }
        }
        public struct RouteLabels: Equatable {
            public var original: String
            public var alternative: String?
            public var other: String?
            public init(original: String, alternative: String? = nil, other: String? = nil) {
                self.other = other
                self.original = original
                self.alternative = alternative
            }
            public init(_ mailRoute: MailRoute) {
                self.init(original: mailRoute.label, alternative: mailRoute.preferred?.title)
            }
            public func text(for channel: Channel) -> String? {
                channel == .priority ? alternative : original
            }
        }
        public struct Poll: Codable, Hashable {
            public struct Answer: Codable, Hashable {
                public var label: String
                public var detail: String
                public init(label: String, detail: String = "") {
                    self.label = label
                    self.detail = detail
                }
            }
            public var title: String
            public var subtitle: String
            public var answers: [Answer]
            public init(title: String, subtitle: String = "", answers: [Answer]) {
                self.title = title
                self.subtitle = subtitle
                self.answers = answers
            }
        }
        public struct Survey: Codable, Hashable {
            public var title: String
            public var subtitle: String
            public var polls: [Poll]?
            public init(title: String, subtitle: String, polls: [Poll]? = nil) {
                self.title = title
                self.subtitle = subtitle
                self.polls = polls
            }
        }
        public struct Revision: Codable, Hashable {
            public static let version = 7
            public var version: Int
            public var name: String
            public var channel: Channel
            public var tags: [String]
            public var kind: Kind
            public init(name: String, channel: Channel, tags: [String] = [], kind: Kind, version: Int = Self.version) {
                self.version = version
                self.name = name
                self.channel = channel
                self.tags = tags
                self.kind = kind
            }
        }
        public func currentRevision(_ text: String) -> Int {
            Revision(name: text, channel: .normal, kind: .remote).version
        }
        public struct Destination: Hashable {
            public let channel: Channel
            public let endpoint: Endpoint?
            public init(_ channel: Channel, via endpoint: Endpoint? = nil) {
                self.channel = channel
                self.endpoint = endpoint
            }
            public var key: String { endpoint?.key(for: channel) ?? channel.rawValue }
            public func key(among entries: [Destination]) -> String {
                entries.contains { $0.channel == channel && $0.endpoint != nil } ? "multiple" : key
            }
        }
        public struct Handle: Hashable, Sendable {
            public let text: String
            public init(text: String) { self.text = text }
        }
        public struct Inbox: Codable, Hashable {
            public var channel: Channel
            public var endpoint: Endpoint
            public var entries: [Meter]
            public var name: String?
            public var pending: [Meter]
            public var history: [Batch]
            public var batch: Batch?
            public var flags: [String] = []
            public init(channel: Channel, endpoint: Endpoint, entries: [Meter] = [], name: String? = nil, pending: [Meter] = [],
                        history: [Batch] = [], batch: Batch? = nil) {
                self.channel = channel
                self.endpoint = endpoint
                self.entries = entries
                self.name = name
                self.pending = pending
                self.history = history
                self.batch = batch
            }
            public func via(_ target: Endpoint?) -> Inbox {
                guard let target else { return self }
                return Inbox(channel: channel, endpoint: target, batch: batch)
            }
            public func tags(for text: String?) -> Tags? {
                guard let text else { return nil }
                return Tags(label: text, names: flags, visible: true, title: endpoint.rawValue)
            }
            public func equal(_ left: String?, to right: String?) -> Bool? {
                guard let left, let right else { return nil }
                return left == right
            }
            public func lookup(key: String?) -> String? {
                guard let key else { return batch?.note }
                func prefix(_ label: String) -> String { label.split(separator: "-").first.map(String.init) ?? label }
                return prefix(key) + prefix(key)
            }
            public static func channels(in boxes: [Inbox]) -> [Channel] {
                Channel.allCases.filter { value in boxes.contains { $0.channel == value } }
            }
            public static func formatted(_ text: String) -> String { text + "!" }
        }
        public func selectedChannel(_ key: String?) -> String? {
            key.flatMap(Channel.init(key:))?.rawValue
        }
        public func storedBatch(_ text: String) -> String {
            let batch = Batch(note: text, label: text)
            let present = Inbox(channel: .normal, endpoint: .local, batch: batch)
            let missing = Inbox(channel: .normal, endpoint: .local)
            let all = [missing, present]
            return all.first { $0.batch != nil }?.batch?.label ?? "missing"
        }
        """)
    try write("Channel.swift", """
        public enum Channel: String, CaseIterable, Codable {
            case normal, priority, retired
            public func accepts(_ value: String) -> Bool { value == rawValue }

            public static var allCases: [Channel] { [.priority, .normal] }

            public init?(key: String) {
                switch key {
                case "default": self = .normal
                case "urgent": self = .priority
                default: self.init(rawValue: key)
                }
            }

            public init(from input: Decoder) throws {
                let raw = try input.singleValueContainer().decode(String.self)
                self = Channel(key: raw) ?? .retired
            }
        }
        """)
    try write("Map.swift", #"""
        extension Meter {
            var tree: Tree { .text(label) }
            init?(tree: Tree) {
                guard let value = tree.text else { return nil }
                self.init(label: value, level: 3.5, scale: .high)
            }
        }
        // Each Meter has eight private lanes. The array, layout and spare
        // discriminator are live across the metadata call. With metadata
        // on the stack only the first lane still fits a register.
        public func appendBatch(_ value: String) -> Bool {
            var first = Meter(label: value, level: -2.5, scale: .low)
            first.peak = 5.25
            var batch = Batch(entries: [first], label: value)
            let previous = batch.entries
            var next = previous[0]
            next.scale = .high
            next.level = nil
            next.peak = 8.75
            batch.entries.append(next)
            let pair = batch.entries
            batch.entries.append(previous[0])
            return previous.count == 1 && pair.count == 2 && batch.entries.count == 3 &&
                previous[0].peak == 5.25 && previous[0].scale == .low && previous[0].level == -2.5 &&
                pair[1].level == nil && pair[1].scale == .high && pair[1].peak == 8.75 &&
                batch.entries[2].level == -2.5 && batch.entries[2].label == value && pair[1].label == value
        }
        public func headWord(_ text: String, _ fallback: String) -> String {
            text.split(separator: "[").first.map(String.init) ?? fallback
        }
        public func expandChannels(_ text: String) -> Bool {
            let input: [Meter] = [Meter(label: text), Meter(label: "tail")]
            let output: [Meter] = Channel.allCases.flatMap { channel in
                [Meter(label: channel.rawValue)] + input.map { Meter(label: $0.label + channel.rawValue) }
            }
            return input.count == 2 && input[0].label == text && output.count == 6 &&
                output[0].label == "priority" && output[1].label == text + "priority" &&
                output[3].label == "normal" && output[5].label == "tailnormal"
        }
        public func formatWords(_ text: String) -> String {
            let parts = text.split(separator: "-").map(String.init)
            var words: [String] = []
            for part in parts {
                if part.allSatisfy(\.isNumber) {
                    words.append(part)
                } else {
                    words.append(part.prefix(1).uppercased() + part.dropFirst())
                }
            }
            return words.joined(separator: " ")
        }
        public func inspectBatch(_ value: String) -> Bool {
            var batch = Batch(label: value)
            batch.entries = [Meter(label: value, level: 1), Meter(label: "second"), Meter(label: value, level: 3)]
            let chosen = batch.entries.filter { $0.level != nil }
            guard chosen.count == 2, let first = chosen.first(where: { $0.level == 3 }),
                  first.label == value, chosen.contains(where: { $0.level == 1 }),
                  chosen.allSatisfy({ $0.label == value }) else { return false }
            var total = 0
            for entry in batch.entries where entry.level != nil {
                total += 1
                batch.entries.append(entry)
            }
            guard total == 2, batch.entries.count == 5 else { return false }
            for channel in Channel.allCases where channel.rawValue == "normal" {
                return Channel.allCases.first { $0.rawValue == "priority" } == .priority
            }
            return false
        }
        public func mapBatch(_ value: String) -> Bool {
            var batch = Batch(label: value)
            batch.entries.append(Meter(label: value, level: 2.5))
            let input: [Tree] = [.empty, batch.entries[0].tree, .number(1), .text("last")]
            batch.entries = input.compactMap(Meter.init(tree:))
            guard batch.entries.count == 2, batch.entries[0].level == 3.5,
                  batch.entries[1].scale == .high else { return false }
            let mapped: [Tree] = batch.entries.map(\.tree)
            let labels = mapped.compactMap(\.text)
            let wrapped: [Tree] = labels.map(Tree.text)
            return labels[0] == value && labels[1] == "last" && wrapped == mapped
        }
        """#)
    try write("Batch.swift", """
        public func keptCount(_ value: String) -> Int {
            let keep = Batch(note: value, label: "keep")
            let skip = Batch(label: "skip")
            let input: [Batch] = [skip, keep, skip, keep]
            let result = input.compactMap { item -> Meter? in
                guard let note = item.note, !note.isEmpty else { return nil }
                return Meter(label: note)
            }
            return result.count
        }
        public struct Batch: Codable, Hashable {
            public var note: String?
            public var entries: [Meter]
            public var label: String
            public init(note: String? = nil, entries: [Meter] = [], label: String) {
                self.note = note
                self.entries = entries
                self.label = label
            }
        }
        """)
    try write("Meter.swift", """
        public struct Meter: Codable, Hashable {
            public static let units = ["m", "a long unit name with é", "", "m"]
            public static let empty: [String] = []
            public static func parts(from input: String) -> (name: String, unit: String)? {
                let fields = input.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                guard fields.count > 1, !fields[0].isEmpty else { return nil }
                return (fields[0], fields[1])
            }
            public enum Scale: String, Codable { case low, high }
            public var label: String
            public var level: Double?
            public var scale: Scale?
            public var peak: Double?

            public init(label: String, level: Double? = nil, scale: Scale? = nil) {
                self.label = label
                self.level = level
                self.scale = scale
            }
        }
        public func localUnits() -> [String] { Meter.units }
        """)
    try write("UnitReaders.swift", """
        public func remoteUnits() -> [String] { Meter.units }
        public func readUnit(_ text: String) -> String? {
            guard let fields = Meter.parts(from: text) else { return nil }
            return fields.unit
        }
        public func readDefault() -> [String] {
            Paths().paths
        }
        public func nameOfDefault() -> String {
            Paths().folder
        }
        """)
    try write("FieldNames.swift", """
        import Foundation
        public enum FieldNames {
            public static let defaultName = "a long " + "static " + "name"
            public static func accepts(_ name: String) -> Bool {
                let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
                return !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isNumber || $0.isLetter || "-_".contains($0)) }
            }
            public static func parts(_ input: String) -> (key: String, rest: String)? {
                let head = input.prefix { $0 != "/" }
                guard !head.isEmpty else { return nil }
                return (String(head), String(input.dropFirst(head.count)))
            }
            public static func covers(_ a: [String], _ b: [String]) -> Bool {
                Set(b).isSubset(of: Set(a))
            }
        }
        """)
    try write("LinkName.swift", """
        public struct LinkName: Hashable, Sendable {
            public let name: String
            public init?(_ input: String) {
                guard let pair = FieldNames.parts(input) else { return nil }
                name = pair.key
            }
            public var isLocal: Bool { name.hasPrefix("local") }
        }
        """)
    try write("Ranked.swift", """
        public struct Ranked: Hashable, Sendable {
            public var key: String
            public var value: String
            public init(key: String, value: String) {
                self.key = key
                self.value = value
            }
            public init(_ text: String) { self.init(key: text, value: text) }
            public func match(prefix text: String) -> String? {
                guard text.hasPrefix(key) else { return nil }
                return value
            }
        }
        extension Array where Element == Ranked {
            public func match(prefix text: String) -> String? {
                compactMap { entry in entry.match(prefix: text).map { (entry.key.count, $0) } }.max { $0.0 < $1.0 }?.1
            }
        }
        """)
    try write("Action.swift", #"""
        public enum Action: Equatable, Sendable {
            case show(String?)
            case hide(String?)
            case reset(String?)
            public static let suggestions = [Ranked(key: "show", value: "Show everything in the directory")]
            public init?(_ input: String) {
                let text = input.drop(while: \.isWhitespace)
                let name = text.prefix { !$0.isWhitespace }
                let tail = text.dropFirst(name.count).drop(while: \.isWhitespace)
                let value = tail.isEmpty ? nil : String(tail)
                switch name {
                case "show": self = .show(value)
                case "hide": self = .hide(value)
                case "reset": self = .reset(value)
                default: return nil
                }
            }
        }
        """#)
    try write("Itinerary.swift", """
        public struct Itinerary: Hashable, Sendable {
            public struct Stop: Hashable, Sendable {
                public var city: String
                public var code: String
                public var number: Int
                public init(city: String, code: String, number: Int) {
                    self.city = city
                    self.code = code
                    self.number = number
                }
                public init?(_ text: Substring) {
                    guard let i = text.lastIndex(of: "#"),
                          let n = Int(text[text.index(after: i)...]) else { return nil }
                    self.init(city: String(text[..<i]), code: "XYZ", number: n)
                }
                public var label: String { city + code }
            }
            public var end: Stop
            public var earlier: [Stop]
            public var note: String?
            public init(end: Stop, earlier: [Stop] = [], note: String? = nil) {
                self.end = end
                self.earlier = earlier
                self.note = note
            }
            public var stops: [Stop] { earlier + [end] }
            public static func title(_ stop: Stop) -> String { stop.label }
        }
        """)
    try write("Selection.swift", """
        public struct Selection: Equatable, Sendable {
            public var enabled: Bool?
            public var display: String?
            public var items: [Ranked]
            public var fallback: String
            public init(enabled: Bool? = nil, display: String? = nil, items: [Ranked] = [], fallback: String) {
                self.enabled = enabled
                self.display = display
                self.items = items
                self.fallback = fallback
            }
            public var options: RouteOptions {
                let found = items.filter({ fallback.contains($0.key) }).max(by: { $0.key.count < $1.key.count })
                return RouteOptions(name: found?.value ?? fallback)
            }
        }
        """)
    try write("RouteOptions.swift", """
        public struct RouteOptions: Equatable, Sendable {
            public struct Settings: Equatable, Sendable {
                public var name: String
                public var start: Int
                public var finish: Int
                public var backup = ""
                public var retries = 7
                public var enabled = false
                public init(name: String = "local", start: Int = 3, finish: Int = 19) {
                    self.name = name
                    self.start = start
                    self.finish = finish
                }
            }
            public var name: String
            public var settings = Settings()
            public var selection: Selection?
            public var routes: [String: [Ranked]]?
            public var a: String?
            public var b: String?
            public var c: String?
            public var d: String?
            public var e: String?
            public var f: String?
            public var g: String?
            public var h: String?
            public var i: String?
            public var j: String?
            public var k: String?
            public var l: String?
            public init(name: String) { self.name = name }
        }
        """)
    try write("Choices.swift", """
        public enum Variant: Equatable, Sendable {
            case empty
            case flag(Bool)
            case number(Double)
            case text(String)
            case list([Variant])
            case table([String: Variant])
        }
        public struct Choices: Equatable, Sendable {
            public enum Limit: Equatable, Sendable {
                case count(Int)
                case reset
                case invalid(Variant)
            }
            public var label: String?
            public var active: Bool?
            public var first: Limit?
            public var second: Limit?
            public var third: Limit?
            public init(label: String? = nil, active: Bool? = nil, first: Limit? = nil,
                        second: Limit? = nil, third: Limit? = nil) {
                self.label = label
                self.active = active
                self.first = first
                self.second = second
                self.third = third
            }
            public static func select(_ limit: Limit, last: Bool) -> Choices {
                var result = Choices()
                if last { result.third = limit } else { result.first = limit }
                return result
            }
            public static func make(_ active: Bool? = nil, first: Limit? = nil, second: Limit? = nil,
                                    third: Limit? = nil, label: String? = nil) -> Choices {
                Choices(label: label, active: active, first: first, second: second, third: third)
            }
        }
        extension Choices.Limit {
            public var value: Variant {
                switch self {
                case .count(let n): .number(Double(n))
                case .reset: .empty
                case .invalid(let v): v
                }
            }
        }
        """)
    try write("Protocols.swift", """
        @MainActor public enum Bindings {
            public static var journal: (any Journal)?
            public static var source: (any Source)?
            public static var second: (any Source)?
            public static var third: (any Source)?
            public static var fourth: (any Source)?
            public static var fallback: (any Journal)?
            public static var title = ""
            public static var enabled = true
            public static var onReset: (@MainActor () -> Void)?
        }
        @MainActor public func configure(journal: any Journal, source: any Source,
                                         second: (any Source)? = nil, third: (any Source)? = nil,
                                         fourth: (any Source)? = nil, title: String = "",
                                         fallback: (any Journal)? = nil) {
            Bindings.journal = journal
            Bindings.source = source
            Bindings.second = second
            Bindings.third = third
            Bindings.fourth = fourth
            Bindings.title = title
            Bindings.fallback = fallback
        }
        public protocol Relay: Sendable {
            func send(_ operation: String, path: String, body: String, token: String) async throws -> String
            func send(_ operation: String, path: String, body: String, metadata: [String: String]) async throws -> String
        }
        public extension Relay {
            func send(_ operation: String, path: String, body: String, metadata: [String: String]) async throws -> String {
                let key = metadata["key"] ?? ""
                let token = "token:" + key.lowercased()
                return try await send(operation, path: path, body: body, token: token)
            }
        }
        public protocol Inspection: Sendable {
            func message(of issue: Error) -> String?
            func number(of issue: any Error) -> Int?
            func signed(_ issue: Error) -> Int?
        }
        public extension Inspection {
            func message(of fault: Error) -> String? {
                let text = Array("\\(fault)")
                let marker = Array("code=")
                guard text.count >= marker.count else { return nil }
                for start in 0...(text.count - marker.count) where Array(text[start..<start + marker.count]) == marker {
                    let rest = text[(start + marker.count)...].drop { $0.isNumber }
                    guard rest.first == ":" else { return nil }
                    return String(rest.dropFirst().drop { $0 == " " })
                }
                return nil
            }
            func number(of error: Error) -> Int? {
                let text = Array("\\(error)")
                let marker = Array("code=")
                guard text.count >= marker.count else { return nil }
                for start in 0...(text.count - marker.count) where Array(text[start..<start + marker.count]) == marker {
                    return Int(String(text[(start + marker.count)...].prefix { $0.isNumber }))
                }
                return nil
            }
            func signed(_ value: any Error) -> Int? { Int("\\(value)") }
        }
        @MainActor public protocol Loader: AnyObject {
            func fetch(_ names: [String], keys: [String?]) async throws -> any Reply
        }
        @MainActor public protocol Reply: AnyObject {
            var values: [String] { get }
            func length(of index: Int) async throws -> Int
        }
        public enum Issue: Error, Equatable, Sendable {
            case cancelled
            case reason(String)
            case invalid
        }
        public enum RequestError: Error, Equatable, Sendable {
            case unavailable
            case details(String)
            case missing
            case rejected([String])
        }
        public enum Problem: Error, Equatable, Sendable {
            case names([String])
            case reason(String)
        }
        @MainActor public protocol Journal {
            var changed: (@MainActor () -> Void)? { get set }
            func read(_ key: String) -> String
            func write(_ key: String, contents: String)
            func backup(_ key: String) -> String
            func combine(_ a: String, _ b: String, _ c: String) -> String
        }
        public extension Journal {
            func backup(_ key: String) -> String { read("saved." + key) }
            func record(_ key: String, text: String) -> String {
                let current = backup(key)
                if !current.isEmpty { return current }
                write(key, contents: text)
                return read(key)
            }
            func merge(_ a: String, _ b: String, _ c: String) -> String {
                combine(a, b, c)
            }
        }
        @MainActor public protocol Visitor {
            func visit(_ text: String)
            func subscribe(samples: @escaping @Sendable ([Float]) -> Void,
                           level: @escaping @MainActor @Sendable (Double) -> Void) async throws
            func deliver()
            func reset()
            func capacity() -> Int
            var reconnects: Bool { get }
            func join(name: String) -> Int32
            func join(name: String, tags: [String: String]) -> Int32
        }
        public extension Visitor {
            func reset() {}
            func capacity() -> Int { 6 * 7 }
            var reconnects: Bool { false }
            func join(name text: String, tags: [String: String]) -> Int32 { join(name: text) }
        }
        @MainActor public protocol Source: AnyObject {
            var name: String { get }
            var onChange: (@MainActor () -> Void)? { get set }
            func fetch(limit: Int) async throws -> String
        }
        public protocol Marker: Sendable {
            func score(_ value: Double) -> Double
            func enabled() -> Bool
            var weight: Int { get }
        }
        public extension Marker {
            func enabled() -> Bool { true }
            var weight: Int { get { 4 * 3 } }
        }
        """)
    try verifyCallbackModes(dir, driver)
    try write("BundlePair.swift", """
        public struct BundlePair: Codable, Hashable {
            public var name: String
            public var first: BundlePart
            public var second: BundlePart
            public var limit: Int
            public var note: String?
            public init(name: String, first: BundlePart, second: BundlePart, limit: Int = 17, note: String? = nil) {
                self.name = name
                self.first = first
                self.second = second
                self.limit = limit
                self.note = note
            }
        }
        """)
    let names = ["Protocols", "BundlePair", "Choices", "Selection", "RouteOptions", "Itinerary", "Ranked", "Action", "LinkName", "FieldNames", "Spills", "Labels", "Wide", "Almost", "Full", "Swapped", "Kind", "Endpoints", "Flags", "Integer", "TreeMembers", "Tree",
                 "Projection", "Log", "Timing", "Span", "Meter", "UnitReaders", "Batch", "Tags", "Map", "Channel", "Inbox", "Endpoint"]
    let inputs = names.map { path($0 + ".swift") }
    let objects = names.map { path($0 + ".o") }
    let outputs = Dictionary(uniqueKeysWithValues: zip(inputs, objects).map { ($0, ["object": $1]) })
    try JSONEncoder().encode(outputs).write(to: dir.appendingPathComponent("split.json"))
    let interface = path("WireABI.swiftinterface")
    let compile = [driver, "-module-name", "WireABI", "-parse-as-library", "--compatible", "--ftls-runtime", "-c"]
    try run(compile + ["-emit-module-interface-path", interface, "-o", path("Whole.o")] + inputs)
    try run(compile + ["-output-file-map", path("split.json")] + inputs)
    // Meter lives in another file. Its internal extension on the map
    // side owns both the Swift entry points and the FTLS bodies.
    for object in ["Whole.o", "Map.o", "Meter.o"] {
        let table = try run(["LC_ALL=C", "readelf", "--wide", "--symbols", path(object)])
        let rows = table.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace) }
        for suffix in ["AA4TreeOvg", "ACSgAA4TreeO_tcfC"] {
            let name = "$s7WireABI5MeterV4tree" + suffix
            for symbol in [name, name + "_ftls"] {
                let matches = rows.filter { $0.last == symbol[...] }
                guard matches.count == (object == "Meter.o" ? 0 : 1),
                      matches.allSatisfy({ $0.count == 8 && $0[3] == "FUNC" && $0[4] == "GLOBAL" &&
                          $0[5] == "HIDDEN" && $0[6] != "UND" }) else {
                    throw Failure("invalid internal projection \(symbol) in \(object)")
                }
            }
        }
    }
    try run(["swiftc", "-frontend", "-compile-module-from-interface", interface, "-module-name", "WireABI",
             "-o", path("WireABI.swiftmodule")])
    // A stock caller must observe isolation even for the default body.
    try write("OffActor.swift", """
        import WireABI
        func publish(_ visitor: any Visitor) {
            visitor.visit("outside")
            visitor.reset()
            _ = visitor.reconnects
        }
        """)
    let offActor = Process()
    offActor.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    offActor.arguments = ["swiftc", "-swift-version", "6", "-typecheck", "-I", dir.path, path("OffActor.swift")]
    let errors = Pipe()
    offActor.standardError = errors
    try offActor.run()
    let diagnostic = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    offActor.waitUntilExit()
    guard offActor.terminationReason == .exit, offActor.terminationStatus == 1,
          diagnostic.contains("main actor-isolated"), diagnostic.contains("visit"), diagnostic.contains("reset"),
          diagnostic.contains("reconnects") else {
        throw Failure("expected main actor isolation on Visitor.visit and reset, got \(diagnostic)")
    }
    // Escape the entry attribute so SwiftPM sees only the benchmark driver as the entry point.
    try write("Dispatch.swift", """
        import WireABI
        @MainActor @inline(never) func checkBindings(_ source: any Source) {
            precondition(Bindings.journal == nil && Bindings.source == nil)
            precondition(Bindings.enabled && Bindings.title.isEmpty && Bindings.onReset == nil)
            Bindings.source = source
            precondition(Bindings.source === source)
            let text = String(repeating: "café", count: 50)
            Bindings.title += text
            Bindings.enabled.toggle()
            precondition(!Bindings.enabled && Bindings.title == text)
            weak var weakBook: Notebook?
            do {
                let book = Notebook()
                weakBook = book
                Bindings.journal = book
                Bindings.onReset = { book.write("name", contents: text) }
            }
            Bindings.onReset?()
            precondition(Bindings.journal?.read("name") == text)
            var next: (any Journal)? = Preview()
            swap(&Bindings.journal, &next)
            precondition(Bindings.journal?.backup("new") == "new" && next?.read("name") == text)
            next = nil
            precondition(weakBook != nil)
            Bindings.onReset = nil
            precondition(weakBook == nil)
            weak var weakFourth: Client?
            do {
                let fourth = Client(), other = Notebook()
                weakFourth = fourth
                weakBook = other
                configure(journal: Preview(), source: source, second: Client(), third: source,
                          fourth: fourth, title: text, fallback: other)
            }
            precondition(Bindings.source === source && Bindings.third === source && Bindings.second !== source)
            precondition(weakFourth != nil && Bindings.fourth === weakFourth && Bindings.title == text)
            Bindings.fallback?.write("saved", contents: text)
            precondition(weakBook?.read("saved") == text)
            configure(journal: Preview(), source: source)
            precondition(weakFourth == nil && weakBook == nil && Bindings.title.isEmpty)
            precondition(Bindings.second == nil && Bindings.third == nil && Bindings.fourth == nil)
            Bindings.journal = nil
            Bindings.source = nil
            Bindings.title = ""
            Bindings.enabled = true
        }
        enum RelayState { @TaskLocal static var attempt = 0 }
        final class RelayFault: Error {}
        actor RelayTarget: Relay {
            let fault = RelayFault()
            private var blocked: CheckedContinuation<Void, Never>?
            private var waiting: CheckedContinuation<Void, Never>?
            func waitForCall() async {
                if blocked == nil { await withCheckedContinuation { waiting = $0 } }
            }
            func resume() {
                blocked?.resume()
                blocked = nil
            }
            func send(_ operation: String, path: String, body: String, token: String) async throws -> String {
                let i = RelayState.attempt
                preconditionIsolated()
                await withCheckedContinuation {
                    blocked = $0
                    waiting?.resume()
                    waiting = nil
                }
                preconditionIsolated()
                precondition(RelayState.attempt == i && operation == String(i) && body == path)
                precondition(token == "token:" + path.lowercased())
                if i == 1 { throw fault }
                try Task.checkCancellation()
                return token
            }
        }
        @MainActor @inline(never)
        func transmit(_ relay: any Relay, _ text: String) async throws -> String {
            try await relay.send(String(RelayState.attempt), path: text, body: text, metadata: ["key": text])
        }
        @MainActor func checkRelay() async throws {
            let target = RelayTarget()
            let text = String(repeating: "🍏É", count: 45)
            for i in 1...3 {
                let task = Task { @MainActor in
                    try await RelayState.$attempt.withValue(i) { try await transmit(target, text) }
                }
                await target.waitForCall()
                if i == 2 { task.cancel() }
                await target.resume()
                do {
                    let result = try await task.value
                    precondition(i == 3 && result == "token:" + text.lowercased())
                } catch let error as RelayFault {
                    precondition(i == 1 && error === target.fault)
                } catch is CancellationError { precondition(i == 2) }
                MainActor.preconditionIsolated()
            }
        }
        struct Inspector: Inspection {}
        struct OtherInspector: Inspection {
            func number(of source: any Error) -> Int? { -7 }
        }
        struct Note: Error, CustomStringConvertible {
            let description: String
        }
        @inline(never) func describe(_ reader: any Inspection, _ error: any Error) -> (Int?, String?) {
            (reader.number(of: error), reader.message(of: error))
        }
        @inline(never) func checkInspection(_ reader: any Inspection) {
            let text = String(repeating: "🍓", count: 40)
            let cases: [(String, Int?, String?)] = [
                ("", nil, nil), ("no marker", nil, nil), ("code=", nil, nil),
                ("code=123", 123, nil), ("code=:", nil, ""), ("code=７: seven", nil, "seven"),
                (text + "code=008:  " + text, 8, text), ("code=2:  code=3: ", 2, "code=3: "),
                ("code=bad code=4: ok", nil, nil), ("code=41:\\tkeep", 41, "\\tkeep"),
                ("code=18446744073709551615: overflow", nil, "overflow")
            ]
            for (value, number, message) in cases {
                let error = Note(description: value)
                let (n, s) = describe(reader, error)
                precondition(n == number && s == message)
                precondition(describe(OtherInspector(), error).0 == -7)
            }
            for value in [Int.min, Int.max, -1, 0, 1] {
                precondition(reader.signed(Note(description: String(value))) == value)
            }
            precondition(reader.signed(Note(description: "not signed")) == nil)
        }
        @MainActor final class Output: Reply {
            let values: [String]
            init(_ values: [String]) { self.values = values }
            func length(of index: Int) async throws -> Int { values[index].count }
        }
        @MainActor final class LoaderImpl: Loader {
            func fetch(_ names: [String], keys: [String?]) async throws -> any Reply {
                if names.count != keys.count { throw Issue.cancelled }
                if names.count == 0 { throw Issue.invalid }
                guard let key = keys.last! else { throw Issue.reason(names.last!) }
                return Output(names + [key])
            }
        }
        // Compare against a separate enum whose witnesses stock Swift emits
        // in this client. The ARM64 value witness table pointer precedes the
        // metadata address point by one pointer. The first eight words are functions.
        private enum LocalFailure: Error, Equatable, Sendable {
            case reason(String)
            case cancelled, invalid
        }
        @inline(never) private func checkFailureLayout<T>(_ type: T.Type) {
            let address = unsafeBitCast(type, to: UnsafeRawPointer.self)
            let table = address.load(fromByteOffset: -8, as: UnsafeRawPointer.self)
            precondition(table.load(fromByteOffset: 64, as: UInt.self) == 16)
            precondition(table.load(fromByteOffset: 72, as: UInt.self) == 16)
            precondition(table.load(fromByteOffset: 80, as: UInt32.self) == 0x02210007)
            precondition(table.load(fromByteOffset: 84, as: UInt32.self) == 4094)
        }
        @inline(never) func exerciseErrors<T: Error & Equatable>(_ values: [T]) {
            checkFailureLayout(LocalFailure.self)
            checkFailureLayout(T.self)
            precondition(MemoryLayout<T>.size == 16 && MemoryLayout<T>.stride == 16)
            precondition(MemoryLayout<T?>.size == 16 && MemoryLayout<T??>.stride == 16)
            var copy = values
            var optional: [T?] = [nil] + values.map(Optional.some)
            var boxes: [Any] = []
            for i in values.indices {
                let x = values[i]
                precondition(x._code == i && x._userInfo == nil)
                for j in values.indices {
                    let y = values[j]
                    precondition((x == y) == (i == j))
                    copy[j] = x
                    boxes.append(copy[j])
                    precondition(copy[j] == x)
                    optional[j] = y
                    precondition(optional[j] == y)
                    optional[j] = nil
                    precondition(optional[j] == nil)
                }
            }
            precondition(boxes.count == values.count * values.count)
            for i in boxes.indices {
                precondition((boxes[i] as! T) == values[i / values.count])
            }
        }
        @MainActor @inline(never) func exerciseLoader(_ loader: any Loader, _ text: String) async throws {
            let result = try await loader.fetch(["one", text], keys: [nil, "two"])
            precondition(result.values == ["one", text, "two"])
            let length = try await result.length(of: 1)
            precondition(length == text.count)
            let failures: [Issue] = [.reason(text), .cancelled, .invalid]
            exerciseErrors(failures)
            for i in failures.indices {
                do {
                    _ = try await loader.fetch(i == 2 ? [] : [text], keys: i == 0 ? [nil] : [])
                    fatalError("missing throw")
                } catch let issue as Issue {
                    precondition(issue == failures[i])
                    precondition(issue._domain.hasSuffix(".Issue"))
                    if case .reason(let value) = issue {
                        precondition(value == text)
                        precondition(Mirror(reflecting: issue).children.first?.label == "reason")
                    } else {
                        precondition(Mirror(reflecting: issue).children.isEmpty)
                    }
                }
            }
            precondition(Issue.reason("é") == .reason("e\\u{301}"))
            precondition(Issue.reason("") != .cancelled && Issue.invalid != .cancelled)
        }
        @MainActor final class Notebook: Journal {
            var changed: (@MainActor () -> Void)?
            var entries: [String: String] = [:]
            func read(_ key: String) -> String { entries[key] ?? "" }
            func write(_ key: String, contents: String) { entries[key] = contents }
            func combine(_ a: String, _ b: String, _ c: String) -> String { a + b + c }
        }
        @MainActor struct Preview: Journal {
            var changed: (@MainActor () -> Void)?
            func read(_ key: String) -> String { fatalError() }
            func write(_ key: String, contents: String) { fatalError() }
            func backup(_ key: String) -> String { key }
            func combine(_ a: String, _ b: String, _ c: String) -> String { c + b + a }
        }
        @MainActor @inline(never) func record(_ journal: any Journal, _ key: String, _ text: String) -> String {
            journal.record(key, text: text)
        }
        @MainActor final class Client: Visitor, Source {
            var name = "input"
            var onChange: (@MainActor () -> Void)?
            private var samples: (@Sendable ([Float]) -> Void)?
            private var level: (@MainActor @Sendable (Double) -> Void)?
            func visit(_ text: String) { name = text }
            func join(name: String) -> Int32 { Int32(name.utf8.count) }
            func subscribe(samples: @escaping @Sendable ([Float]) -> Void,
                           level: @escaping @MainActor @Sendable (Double) -> Void) async throws {
                self.samples = samples
                self.level = level
            }
            func deliver() {
                samples?([0.25, 0.5])
                level?(0.75)
            }
            func fetch(limit: Int) async throws -> String {
                if limit == 0 { throw Refusal(name) }
                return String(name.prefix(limit))
            }
        }
        struct Plus: Marker { func score(_ value: Double) -> Double { value + 1 } }
        struct Disabled: Marker {
            func score(_ value: Double) -> Double { value }
            func enabled() -> Bool { false }
            var weight: Int { 7 }
        }
        @inline(never) func weight(_ marker: any Marker) -> Int { marker.weight }
        @inline(never) func isEnabled(_ marker: any Marker) -> Bool { marker.enabled() }
        \u{40}main enum Run {
            @MainActor @inline(never) static func test(_ object: Any, _ marker: Any) async throws {
                guard let visitor = object as? any Visitor, let source = object as? any Source,
                      let plus = marker as? any Marker else { fatalError("protocol cast") }
                visitor.visit("changed")
                visitor.reset()
                precondition(visitor.capacity() == 42 && plus.enabled())
                precondition(!visitor.reconnects && plus.weight == 12)
                precondition(!Client()[keyPath: \\.reconnects])
                checkInspection(Inspector())
                checkBindings(source)
                try await checkRelay()
                let text = String(repeating: "é", count: 150)
                try await exerciseLoader(LoaderImpl(), text)
                try await exerciseLoader(LoaderImpl(), "")
                let notebook = Notebook()
                precondition(record(notebook, text, "first") == "first")
                notebook.write("saved." + text, contents: text)
                precondition(record(notebook, text, "other") == text && notebook.read(text) == "first")
                precondition(record(Preview(), text, "other") == text)
                precondition(notebook.merge("(", text, ")") == "(" + text + ")")
                precondition(visitor.join(name: text, tags: ["key": text]) == 300)
                let enabled = Plus(), disabled = Disabled()
                precondition(weight(enabled) == 12 && weight(disabled) == 7)
                precondition(enabled.enabled() && !disabled.enabled())
                precondition(isEnabled(enabled) && !isEnabled(disabled))
                var received = 0.0
                try await visitor.subscribe(samples: { precondition($0 == [0.25, 0.5]) },
                                            level: { received = $0 })
                precondition(received == 0)
                visitor.deliver()
                precondition(received == 0.75)
                precondition(source.onChange == nil)
                source.onChange = { received += 1 }
                source.onChange?()
                var saved: (@MainActor () -> Void)?
                swap(&source.onChange, &saved)
                precondition(source.onChange == nil && received == 1.75)
                saved?()
                precondition(received == 2.75)
                let output = try await source.fetch(limit: 3)
                precondition(source.name == "changed" && output == "cha" && plus.score(1) == 2)
                do {
                    _ = try await source.fetch(limit: 0)
                    fatalError("missing throw")
                } catch let refusal as Refusal { precondition(refusal.reason == "changed") }
            }
            @MainActor static func main() async throws {
                try await test(Client(), Plus())
                print("ok")
            }
        }
        """)
    try write("main.swift", #"""
        import Foundation
        import WireABI
        import Glibc
        @inline(never) func indirect<T: Equatable>(_ item: T, _ other: T) {
            let erased: Any = item
            precondition(erased as? T == item && erased is any Equatable)
            var a: [T???] = [nil, .some(nil), .some(.some(nil)), .some(.some(.some(item)))]
            let clone = a
            a[3] = other
            precondition(a != clone && a[0] != a[1] && a[1] != a[2] && a[2] != a[3])
        }
        let long = String(repeating: CommandLine.arguments[1], count: 48)
        indirect(Issue.reason(long), Issue.cancelled)
        indirect(Issue.invalid, Issue.reason(long))
        precondition(MemoryLayout<RequestError>.size == 17 && MemoryLayout<RequestError>.stride == 24)
        precondition(MemoryLayout<RequestError?>.size == 17 && MemoryLayout<RequestError>.alignment == 8)
        indirect(RequestError.details(long), RequestError.rejected([long]))
        indirect(RequestError.rejected([long, long]), RequestError.rejected([long]))
        indirect(RequestError.unavailable, RequestError.missing)
        indirect(Problem.names([long]), Problem.reason(long))
        precondition(RequestError.rejected(["é", long]) == .rejected(["e\u{301}", long]))
        precondition(RequestError.rejected([long, ""]) != .rejected(["", long]))
        precondition(RequestError.rejected([]) != .details(""))
        let rejection = RequestError.rejected([long, "é"])
        do {
            throw rejection
        } catch let error as RequestError {
            precondition(error == rejection && error._domain.hasSuffix(".RequestError"))
            guard case .rejected(let names) = error else { fatalError() }
            precondition(names == [long, "é"])
        } catch { fatalError() }
        \#(calls)
        let volume = Volume(count: 3, start: 1 << 34, end: 1 << 42)
        let mount = Mount(name: long, label: long, volume: volume, path: long)
        var alternate = mount
        alternate.volume = nil
        precondition(alternate.volume == nil && mount.volume == volume && alternate.path == long)
        for value in [mount, alternate] {
            let data = try JSONEncoder().encode(value)
            let decoded = try JSONDecoder().decode(Mount.self, from: data)
            precondition(decoded.volume == value.volume && Set([value, decoded]).count == 1)
        }
        alternate.volume = volume
        alternate.volume?.count = 4
        precondition(alternate.volume?.count == 4 && mount.volume?.count == 3)
        precondition(dictionaryText(long) == long + "b!")
        let options = ["Fast": long, "FAST": long + "!", long: long, "other": ""]
        precondition(selectedValue([:], "fast") == "")
        precondition(selectedValue(options, "miss") == "")
        precondition(selectedValue(options, "fast") == options.first { $0.key.lowercased() == "fast" }?.value)
        precondition(selectedKey(options, long) == options.first { $0.value == long }?.key)
        precondition(selectedKey(options, "") == "other")
        let defaults = Directory(name: long, channels: [])
        precondition(defaults.names.isEmpty && defaults.answers == nil)
        let directoryValue = Directory(name: long, channels: [.priority, .normal], names: [long:"first"], answers: ["q": long])
        for directory in [defaults, directoryValue] {
            let bytes = try JSONEncoder().encode(directory)
            let restored = try JSONDecoder().decode(Directory.self, from: bytes)
            precondition(restored.answers == directory.answers && restored.channels == directory.channels)
            precondition(restored.names == directory.names && Set([directory, restored]).count == 1)
        }
        var sparseRecord = Sparse(name: long)
        precondition(sparseRecord.value0 == nil && sparseRecord.value83 == nil && sparseRecord.count == nil)
        sparseRecord.value83 = long
        sparseRecord.count = -9
        let sparseData = try JSONEncoder().encode(sparseRecord)
        let sparseCopy = try JSONDecoder().decode(Sparse.self, from: sparseData)
        precondition(sparseCopy == sparseRecord && sparseCopy.value83 == long && sparseCopy.count == -9)
        let leftPart = BundlePart(label: long, source: "one", text: long)
        let rightPart = BundlePart(label: "two", source: long, text: "ok")
        struct StockPart: Codable, Hashable {
            var label, source, text: String
        }
        struct StockPartFirst: Codable, Hashable {
            var source: StockPart
            var name: String
        }
        @inline(never) func isPresent<T>(_ value: T?) -> Bool { value != nil }
        @inline(never) func checkOptional<T: Equatable>(_ value: T?, _ example: T) -> [Bool] {
            var array: [T?] = [nil, value, example]
            let copy = array
            array[2] = nil
            var table: [Int: T] = [1: example]
            table[2] = value
            return [isPresent(value), isPresent(array[0]), isPresent(array[1]),
                    isPresent(array[2]), copy[2] == example, table[1] == example,
                    isPresent(table[2]), isPresent(table[3])]
        }
        @inline(never) func outerNil<T>(_: T.Type) -> T?? { nil }
        let leading = PartFirst(source: leftPart, name: long)
        let stockLeading = StockPartFirst(source: StockPart(label: long, source: "one", text: long), name: long)
        precondition(MemoryLayout<PartFirst>.size == MemoryLayout<StockPartFirst>.size)
        precondition(MemoryLayout<PartFirst?>.stride == MemoryLayout<StockPartFirst?>.stride)
        precondition(MemoryLayout<PartFirst?>.alignment == MemoryLayout<StockPartFirst?>.alignment)
        for present in [false, true] {
            let value: PartFirst? = present ? leading : nil
            let stockValue: StockPartFirst? = present ? stockLeading : nil
            let expected = checkOptional(stockValue, stockLeading)
            precondition(expected == [present, false, present, false, true, true, present, false])
            precondition(checkOptional(value, leading) == expected)
        }
        // The outer nil has a nonzero extra inhabitant. A plain nil can
        // zero the entire record and conceal a misplaced discriminator.
        let tagWord = withUnsafeBytes(of: outerNil(PartFirst.self)) { $0.load(fromByteOffset: 8, as: UInt.self) }
        let stockWord = withUnsafeBytes(of: outerNil(StockPartFirst.self)) { $0.load(fromByteOffset: 8, as: UInt.self) }
        precondition(stockWord == 1 && tagWord == stockWord)
        let page = Page(.ready, rows: [leftPart])
        precondition(Page.choose(first: [], second: [leftPart]) == page)
        precondition(Page.blank.isBlank && Page.blank.rows.isEmpty)
        precondition(!page.isBlank && page.rows == [leftPart])
        precondition(Page(.blank, rows: [leftPart]) == Page.blank)
        var changedPage = page
        changedPage.rows.append(rightPart)
        precondition(page.rows.count == 1 && changedPage.rows.count == 2)
        let pages: [Page?] = [page, nil, .blank, changedPage]
        let encodedPages = try JSONEncoder().encode(pages)
        let decodedPages = try JSONDecoder().decode([Page?].self, from: encodedPages)
        precondition(decodedPages == pages && Set(decodedPages).count == 4)
        let legacyData = try JSONSerialization.data(withJSONObject: [
            "name": long, "local": true, "visible": false, "kind": "future", "attachment": 42,
        ])
        // The private Swift ABI writes a single byte into each tag slot.
        // Poison the upper bytes so an accidental word read sees nonzero.
        var absent = [UInt](repeating: UInt.max & ~255, count: 4)
        var childBytes = [UInt](repeating: .max, count: 4)
        childBytes.withUnsafeMutableBytes { buffer in
            // Two fields, Int then Int?, followed by the outer nil byte.
            let shape = (1 << 62) | (6 << 8) | 2
            writeChild(buffer.baseAddress!, shape, &absent)
            precondition(buffer[17] == 1 && buffer[0..<4].allSatisfy { $0 == 0 })
        }
        var settings = FilterSettings(title: long, timestamp: 1.25)
        precondition(!settings.favorite && settings.display == long && !settings.filtered && settings.allows(.local))
        precondition(!settings.hides(long))
        settings.favorite = true
        settings.muted = [Kind.remote.rawValue]
        precondition(settings.hides(Kind.remote.rawValue) && !settings.hides(long))
        settings.second = .special
        precondition(settings.favorite && settings.filtered && !settings.allows(.remote))
        precondition(settings.allows(.local) && !settings.allows(.special))
        let filteredData = try JSONEncoder().encode(settings)
        let restoredSettings = try JSONDecoder().decode(FilterSettings.self, from: filteredData)
        precondition(settings == restoredSettings && restoredSettings.favorite)
        settings.favorite = false
        let nestedAttachment = Attachment(key: "xyz", label: long)
        let savedFilter = SavedFilter(name: long, settings: settings, attachments: [nestedAttachment, nestedAttachment])
        precondition(savedFilter.total == 6)
        var delivery = Delivery.package(subject: long, target: nil, page: page, items: [settings], enabled: false,
                                        file: nestedAttachment, details: ["identifier":long])
        precondition(Delivery.revision == 32769 && delivery.filter == nil && delivery.file == nestedAttachment)
        precondition(delivery.title() == long && Delivery.make("") == nil)
        precondition(Delivery.make("old", target: long)?.title() == long)
        delivery.filter = savedFilter
        let archivedDelivery = try JSONEncoder().encode(delivery)
        let decodedDelivery = try JSONDecoder().decode(Delivery.self, from: archivedDelivery)
        delivery.filter = nil
        precondition(decodedDelivery.filter == savedFilter && decodedDelivery.items == [settings])
        precondition(decodedDelivery.details == ["identifier":long] && decodedDelivery.enabled == false)
        precondition(decodedDelivery.page == page && decodedDelivery.target == nil && decodedDelivery.subject == long)
        let unstarred = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as! [String: Any]
        precondition(unstarred["starred"] == nil)
        let preferences = try JSONDecoder().decode(Preferences.self, from: legacyData)
        precondition(preferences.path == "~" && preferences.count == 0 && preferences.enabled && preferences.date == 0)
        precondition(preferences.kind == nil && preferences.visible == nil && preferences.local == nil && preferences.attachment == nil)
        var current = Preferences(name: long, path: "/", enabled: false, count: 7, date: 1.25)
        current.kind = .remote
        current.visible = false
        precondition(current.visible == false)
        current.visible = nil
        precondition(current.visible == nil)
        current.visible = true
        current.attachment = Attachment(key: long, label: "saved")
        current.page = page
        current.local = true
        let preferenceData = try JSONEncoder().encode(current)
        let wirePreferences = try JSONSerialization.jsonObject(with: preferenceData) as! [String: Any]
        precondition(wirePreferences["page"] != nil && wirePreferences["local"] as? Bool == true)
        let restoredPreferences = try JSONDecoder().decode(Preferences.self, from: preferenceData)
        current.page = nil
        current.local = nil
        precondition(restoredPreferences == current)
        var bulletin = Bulletin(name: long)
        precondition(bulletin.source == nil && bulletin.attachment == nil && bulletin.labels == nil)
        precondition(bulletin.muted == nil && bulletin.sequence == nil)
        precondition(bulletin.page == nil)
        bulletin.page = page
        let savedBulletin = bulletin
        bulletin.page = nil
        precondition(savedBulletin.page == page && bulletin.page == nil)
        bulletin.page = changedPage
        bulletin.source = leftPart
        bulletin.attachment = Attachment(key: long, label: "bulletin", links: [long])
        bulletin.sequence = -19
        bulletin.labels = [long]
        bulletin.muted = false
        let bulletinData = try JSONEncoder().encode(bulletin)
        let restoredBulletin = try JSONDecoder().decode(Bulletin.self, from: bulletinData)
        precondition(bulletin == restoredBulletin && Set([bulletin, restoredBulletin]).count == 1)
        for source: BundlePart? in [nil, leftPart] {
            for item: Attachment? in [nil, Attachment(key: long, label: "a"), Attachment(key: "key", label: long, links: [long])] {
                let packet = Packet(name: long, source: source, counter: -27, attachment: item, destination: rightPart, tail: long)
                precondition(packet.source == source && packet.attachment == item)
                precondition(packet.counter == -27 && packet.tail == long && packet.destination == rightPart)
                var changed = packet
                changed.source = rightPart
                changed.attachment = nil
                precondition(changed.source == rightPart && changed.attachment == nil && packet.attachment == item)
                let data = try JSONEncoder().encode(packet)
                let restored = try JSONDecoder().decode(Packet.self, from: data)
                precondition(restored == packet && Set([packet, changed, restored]).count == 2)
                indirect(packet, changed)
            }
        }
        let pair = BundlePair(name: long, first: leftPart, second: rightPart, note: long)
        var edited = pair
        edited.first = rightPart
        edited.second.label = long
        precondition(edited.first == rightPart && pair.first == leftPart && pair.limit == 17)
        let pairBytes = try JSONEncoder().encode(pair)
        let pairCopy = try JSONDecoder().decode(BundlePair.self, from: pairBytes)
        precondition(pairCopy == pair && Set([pairCopy, pair, edited]).count == 2)
        let pathDefaults = Paths.fallback
        precondition(pathDefaults == ["a", "the second default path", "a"])
        precondition(nameOfDefault() == Paths.root && Paths().folder == "a long default folder value")
        var customized = Paths(folder: long)
        pathDefaults.withUnsafeBufferPointer { buffer in
            for paths in [readDefault(), customized.paths, Paths().paths] {
                paths.withUnsafeBufferPointer { other in precondition(other.baseAddress == buffer.baseAddress) }
            }
        }
        customized.paths.append(long)
        precondition(customized.folder == long && readDefault() == pathDefaults)
        precondition(Paths(paths: []).folder == Paths.root && Paths().paths == pathDefaults)
        for input: [String: Any] in [[:], ["folder": NSNull(), "paths": NSNull()], ["folder": "", "paths": []]] {
            let bytes = try JSONSerialization.data(withJSONObject: input)
            var value = try JSONDecoder().decode(Paths.self, from: bytes)
            precondition(value.folder == (input["folder"] as? String ?? Paths.root))
            precondition(value.paths == (input["paths"] as? [String] ?? pathDefaults))
            if !value.paths.isEmpty {
                pathDefaults.withUnsafeBufferPointer { a in
                    value.paths.withUnsafeBufferPointer { b in precondition(a.baseAddress == b.baseAddress) }
                }
            }
            value.paths.append(long)
            precondition(Paths.fallback == pathDefaults)
        }
        for field in ["folder", "paths"] {
            let bad = try JSONSerialization.data(withJSONObject: [field: false])
            do {
                _ = try JSONDecoder().decode(Paths.self, from: bad)
                preconditionFailure("invalid field used its fallback")
            } catch DecodingError.typeMismatch(_, let context) {
                precondition(context.codingPath.map { $0.stringValue } == [field])
            }
        }
        func checkLists<T: Codable & Equatable>(_ input: T) throws {
            let encoded = try JSONEncoder().encode(input)
            let value = try JSONDecoder().decode(T.self, from: encoded)
            let erased: Any = value
            let values: [T?] = [nil, input, value, nil]
            precondition(erased as? T == input)
            precondition(values[0] == nil && values[1] == values[2] && values[3] == nil)
        }
        precondition(MemoryLayout<Folder>.size == 24 && MemoryLayout<Group>.size == 32)
        for value in ["", "a", "a/", "//", "/a", "x/e\u{301}", "🧑‍🚀/x///a"] {
            for omit in [true, false] {
                let tail = value.split(separator: "/", omittingEmptySubsequences: omit).dropFirst()
                precondition(matchingPart(value, omit) == tail.contains { ["", "a", "é"].contains($0) })
                if !omit { precondition(validParts(value) == tail.allSatisfy { !$0.isEmpty }) }
            }
        }
        precondition(matchPosition(["a", "", "a"]) == 2 && matchPosition(["a"]) == -1)
        precondition(distinctString([]) == 0 && distinctString(["é", "e\u{301}", long, long]) == 2)
        precondition(distinctUInt8([255, 0, 255]) == 2 && distinctBool([true, true, false]) == 2)
        precondition(distinctInt([.min, .max, .min, 1]) == 3)
        precondition(combined(["a", "b", long], [long, "a", ""]) == 4)
        precondition(missingCount([], []) == 0)
        precondition(missingCount(["é", "e\u{301}", long, long, ""], ["é", ""]) == 2)
        precondition(membership(["é", long, "é"], [long, "e\u{301}"], "") == 2)
        precondition(membership([long], [], long) == -1)
        precondition(membership(["a"], [], "b") == -2)
        precondition(membership([], [long], long) == -3)
        precondition(membership(["a"], ["b"], "c") == -4)
        precondition(interveningCount([], []) == 0)
        precondition(interveningCount(["a", "b"], ["x"]) == 0)
        precondition(interveningCount(["a", "é", long, "b", "a", long], ["e\u{301}", "b"]) == 2)
        precondition(latestNonzero([9, 0, 8], 0) == -1)
        precondition(latestNonzero([9, 0, 8], 2) == 0)
        precondition(latestNonzero([9, 0, 8], Int.max) == 2)
        precondition(latestTail([-4]) == -1 && latestTail([-1, -2, 0]) == 1)
        precondition(latestDivisor([0, 8, 9]) == 1)
        precondition(firstNonempty(["", long, "a"], 1) == nil)
        precondition(firstNonempty(["", long, "a"], 2) == long)
        precondition(coordinateDifference(11, 4) == -7)
        precondition(reversedPair(long, "hi") == "hi" + long)
        precondition(segmentText([], [], false) == "none")
        precondition(segmentText(["x"], ["x"], true) == "yes 3 9 1 0")
        precondition(segmentText(["é", "x", "x"], ["e\u{301}"], false) == "no 3 9 3 2")
        for head in ["", "+", long] {
            for tail in [[], ["a", "", "b"], ["", "-" + long, "+"], ["+" + long]] {
                let expected = ([head] + tail).first { $0.hasPrefix("+") || $0.hasPrefix("-") }
                precondition(picked(head, tail) == expected)
            }
        }
        for items in [[], [long], ["", "é", long, long]] {
            let folder = Folder(label: long, paths: items)
            let group = Group(paths: items, label: long, other: [])
            let hint = items.isEmpty ? nil : long
            precondition(folder.hint == hint && group.hint == hint)
            precondition(folder[keyPath: \Folder.hint] == hint && group[keyPath: \Group.hint] == hint)
            try checkLists(folder)
            try checkLists(group)
            var x = folder
            var y = group
            x[keyPath: \Folder.paths].append("!")
            y[keyPath: \Group.other].append(long)
            precondition(x.hint == long && y.hint == (items.count == 1 ? nil : long))
            precondition(x != folder && folder.paths == items && x.label == folder.label)
            precondition(y != group && group.other.isEmpty && y.paths == items && group.label == long)
            try checkLists(x)
            try checkLists(y)
        }
        for record: [String: Any] in [
            ["name": long], ["name": long, "label": NSNull(), "folders": NSNull()],
            ["name": long, "title": "ignored", "paths": [false]],
            ["name": long, "label": "title", "folders": [long, ""]],
        ] {
            let bytes = try JSONSerialization.data(withJSONObject: record)
            let decoded = try JSONDecoder().decode(SavedPaths.self, from: bytes)
            let title = record["label"] as? String ?? ""
            let paths = record["folders"] as? [String] ?? []
            precondition(decoded == SavedPaths(name: long, title: title, paths: paths))
            let encoded = try JSONEncoder().encode(decoded)
            let fields = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
            precondition(fields.count == 3 && fields["name"] as? String == long)
            precondition(fields["label"] as? String == title && fields["folders"] as? [String] == paths)
        }
        let invalidPaths = try JSONSerialization.data(withJSONObject: ["name": long, "label": false, "folders": 2] as [String: Any])
        do {
            _ = try JSONDecoder().decode(SavedPaths.self, from: invalidPaths)
            preconditionFailure("accepted an invalid label")
        } catch DecodingError.typeMismatch(_, let context) {
            precondition(context.codingPath.map { $0.stringValue } == ["label"])
        }
        let sparse = Entry(key: long, level: .info, label: "")
        for record: [String: Any] in [["key": long], ["key": long, "level": NSNull(), "label": NSNull(), "notes": NSNull()]] {
            let bytes = try JSONSerialization.data(withJSONObject: record)
            let value = try JSONDecoder().decode(Entry.self, from: bytes)
            precondition(value == sparse)
        }
        let rich = Entry(key: long, level: .warn, label: long, notes: [long], author: long)
        let richBytes = try JSONEncoder().encode(rich)
        let restoredEntry = try JSONDecoder().decode(Entry.self, from: richBytes)
        precondition(restoredEntry == rich)
        for invalid: [String: Any] in [[:], ["key": long, "level": "unknown"], ["key": long, "notes": [4]]] {
            let bytes = try JSONSerialization.data(withJSONObject: invalid)
            precondition((try? JSONDecoder().decode(Entry.self, from: bytes)) == nil)
        }
        var transition = Transition(state: .start, label: long, title: long)
        for prior in [nil, Log.State.off, .on] {
            transition.prior = prior
            let data = try JSONEncoder().encode(transition)
            let restored = try JSONDecoder().decode(Transition.self, from: data)
            precondition(restored.prior == prior && Set([transition, restored]).count == 1)
            let children = Array(Mirror(reflecting: restored).children)
            precondition((children[3].value as? Log.State?) == .some(prior))
        }
        let large = Wide(title: long, \#(values.joined(separator: ", ")))
        precondition(loadWide(long) == long)
        precondition(large.id == long && large.ready && large.v68 && large.v65 == long && large.v70 == nil)
        precondition(large.v67 == long && large.v69 == -17 && large.v66 == 66)
        precondition(Wide(tree: large.tree) == large && Wide(tree: .number(2)) == nil)
        var changed = large
        changed.v69 = nil
        precondition(changed.v69 == nil)
        changed.v65 = nil
        changed.v71 = false
        precondition(!changed.ready && changed != large && large.v65 == long)
        let largeBytes = try JSONEncoder().encode(large)
        let largeCopy = try JSONDecoder().decode(Wide.self, from: largeBytes)
        precondition(largeCopy == large && Set([largeCopy, changed, large]).count == 2)
        precondition(roundTripTree(long) == long.count)
        precondition(formatWords("-hello-ßeta-１２--") == "Hello SSeta １２")
        precondition(formatWords("---") == "")
        precondition(headWord("α[large]", long) == "α")
        precondition(headWord("[[", long) == long)
        precondition(headWord("[[abc[tail", "") == "abc")
        precondition(expandChannels(long))
        precondition(formatWords("🦉test-owl") == "🦉test Owl")
        @inline(never) func make<T: RawRepresentable>(_ type: T.Type, _ value: T.RawValue) -> T.RawValue {
            type.init(rawValue: value)!.rawValue
        }
        let destination = Destination(.priority)
        let custom = Destination(.priority, via: Endpoint(rawValue: long))
        precondition(MemoryLayout<Destination?>.size == 24 && MemoryLayout<Destination??>.size == 24)
        precondition(destination.endpoint == nil && custom.endpoint?.rawValue == long)
        precondition(custom.key == long + ":priority")
        precondition(destination.key(among: [destination, custom]) == "multiple")
        precondition(destination.key(among: [Destination(.retired, via: .local)]) == "priority")
        precondition(Set([destination, custom, Destination(.retired)]).count == 3)
        indirect(custom, destination)
        indirect(destination, custom)
        let handle: Any = Handle(text: long)
        precondition(handle is any Hashable)
        precondition(!(handle is any Encodable) && !(handle is any Decodable))
        precondition((handle as? Handle)?.text == long)
        precondition(make(Endpoint.self, long) == long)
        precondition(Endpoint.defaults == [.local])
        precondition(Endpoint.local.key(for: .priority) == "here:priority")
        let match = Endpoint.resolve(from: "here:normal")
        precondition(match.channel == .normal && match.endpoint == .local)
        let missing = Endpoint.resolve(from: long)
        precondition(missing.channel == .retired && missing.endpoint == nil)
        func identity<T: Identifiable>(_ item: T) -> String where T.ID == String { item.id }
        var contact = Contact(label: long, note: long)
        precondition(contact.id == long && identity(contact) == long)
        precondition(contact.groups == ["friends", "work"] && groupCount(long) == 2)
        contact.label = "new"
        precondition(identity(contact) == "new")
        let stop = Itinerary.Stop(("🪐/" + long + "#42").dropFirst(2))!
        precondition(stop.number == 42 && Itinerary.title(stop) == long + "XYZ")
        precondition(Itinerary.Stop("invalid"[...]) == nil)
        let trip = Itinerary(end: stop, earlier: [stop], note: long)
        precondition(trip.stops == [stop, stop] && Set([trip, trip]).count == 1)
        let ranked = [Ranked("a"), Ranked(key: "abc", value: long), Ranked(key: "abc", value: "tie")]
        do {
            typealias Limit = Choices.Limit
            func genericEqual<T: Equatable>(_ a: T, _ b: T) -> Bool { a == b }
            let bad: Variant = .table([long: .list([.text(long), .flag(true)])])
            let samples: [Limit?] = [nil, .count(-4), .reset, .invalid(.flag(false)), .invalid(.empty),
                                     .invalid(.text(long)), .invalid(.number(0.5)), .invalid(.list([bad])), .invalid(bad)]
            for v in samples {
                if let v {
                    precondition(Choices.select(v, last: false) == Choices(first: v))
                    precondition(Choices.select(v, last: true) == Choices(third: v))
                }
                let left = Choices(label: long, active: false, first: v, second: .count(2), third: .reset)
                var right = Choices.make(false, first: v, second: .count(2), third: .reset, label: long)
                precondition(genericEqual(left, right) && genericEqual(left.first, v))
                precondition(right.second?.value == .number(2) && right.third?.value == .empty)
                right.first = .count(42)
                precondition(left != right && left.first == v)
            }
            precondition(Choices.make() == Choices())
            precondition(Limit.invalid(bad).value == bad)
        }
        precondition(Selection(fallback: long).options.name == long)
        precondition(Selection(enabled: false, items: ranked, fallback: "abcd").options.name == long)
        var prefs = RouteOptions(name: long)
        precondition(prefs.routes == nil && prefs.settings.name == "local")
        precondition(prefs.settings.start == 3 && prefs.settings.finish == 19)
        precondition(prefs.settings.retries == 7 && !prefs.settings.enabled && prefs.settings.backup == "")
        precondition(prefs.selection == nil)
        prefs.selection = Selection(enabled: true, display: long, items: ranked, fallback: "abcd")
        precondition(prefs.selection?.options.name == long)
        prefs.routes = [long: ranked]
        var otherPrefs = prefs
        otherPrefs.routes?[long]?.removeLast()
        precondition(prefs != otherPrefs && prefs.routes?[long] == ranked)
        precondition(ranked.match(prefix: "abcd") == long && ranked.match(prefix: "xyz") == nil)
        precondition(ranked[0].match(prefix: "a") == "a" && [Ranked]().match(prefix: "a") == nil)
        precondition(Action.suggestions.first?.value == "Show everything in the directory")
        let actions = [Action("  show " + long), Action("hide"), Action("reset   "), Action("unknown")]
        precondition(actions == [.show(long), .hide(nil), .reset(nil), nil])
        let parts = FieldNames.parts(long + "/🇨🇦")
        precondition(parts?.key == long && parts?.rest == "/🇨🇦")
        precondition(LinkName("/missing") == nil && LinkName("local/root")?.isLocal == true)
        precondition(LinkName(long)?.name == long)
        precondition(FieldNames.defaultName == "a long static name")
        let units = remoteUnits()
        let meterFields = Meter.parts(from: long + ":" + long)
        precondition(meterFields?.name == long && meterFields?.unit == long)
        precondition(Meter.parts(from: ":m") == nil && readUnit(long) == nil)
        precondition(readUnit(long + "::m") == "" && readUnit("é:" + long) == long)
        precondition(units == ["m", "a long unit name with é", "", "m"] && Meter.empty.isEmpty)
        units.withUnsafeBufferPointer { first in
            for read in [Meter.units, localUnits(), remoteUnits()] {
                read.withUnsafeBufferPointer { next in precondition(first.baseAddress == next.baseAddress) }
            }
        }
        var changedUnits = remoteUnits()
        changedUnits[0] = "s"
        precondition(changedUnits != units && Meter.units == units && localUnits() == units && remoteUnits() == units)
        precondition(FieldNames.accepts(" \nA_b-1") && !FieldNames.accepts("🇨🇦") && !FieldNames.accepts("a b"))
        precondition(FieldNames.covers(["a", "b"], ["b", "b"]) && !FieldNames.covers([], ["b"]))
        let stamp = Date(timeIntervalSince1970: -8.75)
        precondition(seconds(-8.75) == stamp.timeIntervalSince1970)
        for done: Bool? in [nil, true, false] {
            for reason: Notice.Reason? in [nil, .user, .timeout] {
                let event = Notice(label: long, state: .started, summary: long, done: done, reason: reason, stamp: stamp, expires: done == true ? stamp : nil)
                precondition(event.expires == (done == true ? stamp : nil))
                precondition(event.done == done && event.reason == reason && event.stamp == stamp)
                let writer = JSONEncoder()
                writer.dateEncodingStrategy = .millisecondsSince1970
                let data = try writer.encode(event)
                let attributes = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                precondition(attributes["stamp"] as? Double == -8750)
                let reader = JSONDecoder()
                reader.dateDecodingStrategy = .millisecondsSince1970
                let copy = try reader.decode(Notice.self, from: data)
                precondition(Set([event, copy]).count == 1)
            }
        }
        let answer = Poll.Answer(label: long)
        precondition(Capacity.scale == 1073741824)
        let capacity = Capacity(count: 3, length: 4294967296, width: 5368709120, height: 6442450944)
        precondition(Capacity.normal == capacity && Set([capacity, Capacity.normal]).count == 1)
        let document = DocumentName(long)
        precondition(document.mode == .view && document != DocumentName(long, mode: .edit))
        let modes: Set<DocumentName.Mode> = [.view, .preview, .view]
        precondition(modes.count == 2 && modes.contains(document.mode))
        var documentHasher = Hasher()
        document.mode.hash(into: &documentHasher)
        precondition(documentHasher.finalize() == document.mode.hashValue)
        let display = DisplayTitle(text: long)
        precondition(DisplayTitle(reading: long) == display && display.upper == long.uppercased())
        precondition(DisplayTitle(reading: "") == nil)
        let mailRoute = MailRoute(title: long, subtitle: "two", items: ["normal", "priority"])
        precondition(mailRoute.label == MailRoute.prefix + long)
        precondition(mailRoute.preferred?.title == "priority" && mailRoute.selecting(.retired) == nil)
        precondition(MailRoute(reading: "😀" + mailRoute.label + "  ")?.title == long)
        precondition(MailRoute(reading: "bad") == nil)
        let routeLabels = RouteLabels(mailRoute)
        precondition(routeLabels.original == mailRoute.label && routeLabels.text(for: .priority) == "priority")
        precondition(RouteLabels(original: long).text(for: .priority) == nil)
        let poll = Poll(title: "How?", answers: [answer])
        let encodedPoll = try JSONEncoder().encode(poll)
        let copyPoll = try JSONDecoder().decode(Poll.self, from: encodedPoll)
        precondition(poll == copyPoll && answer == copyPoll.answers.first)
        precondition(String(reflecting: Poll.Answer.self) == "WireABI.Poll.Answer")
        precondition(answer[keyPath: \Poll.Answer.label] == long)
        var survey = Survey(title: long, subtitle: "")
        let absentSurvey = survey
        survey.polls = []
        let emptySurvey = survey
        survey.polls = [poll]
        let fullSurvey = survey
        survey.polls?[0].answers[0].label = "changed"
        precondition(survey != fullSurvey && fullSurvey.polls == [poll])
        survey.polls = nil
        precondition(survey == absentSurvey && absentSurvey != emptySurvey)
        for original in [absentSurvey, emptySurvey, fullSurvey] {
            let bytes = try JSONEncoder().encode(original)
            let copy = try JSONDecoder().decode(Survey.self, from: bytes)
            precondition(Set([original, copy]).count == 1 && copy.polls == original.polls)
        }
        let revision = Revision(name: long, channel: .priority, tags: [long], kind: .special)
        precondition(currentRevision(long) == 7 && revision.version == Revision.version)
        let previous = Revision(name: long, channel: .normal, kind: .local, version: 2)
        precondition(previous.version == 2 && previous.tags.isEmpty)
        let encodedRevision = try JSONEncoder().encode(revision)
        let decodedRevision = try JSONDecoder().decode(Revision.self, from: encodedRevision)
        precondition(revision == decodedRevision && Set([decodedRevision, revision, previous]).count == 2)
        var inbox = Inbox(channel: .normal, endpoint: .local)
        precondition(keptCount(long) == 2 && keptCount("") == 0)
        precondition(storedBatch(long) == long)
        let saved = inbox
        let nestedBatch = Batch(note: long, entries: [Meter(label: long)], label: long)
        let populated = Inbox(channel: .normal, endpoint: .local, batch: nestedBatch)
        let archived = Inbox(channel: .normal, endpoint: .local, history: [nestedBatch], batch: nestedBatch)
        precondition(archived.history.first == archived.batch && archived.batch == nestedBatch)
        precondition(populated.batch == nestedBatch && saved.batch == nil)
        inbox.batch = nestedBatch
        var cleared = inbox
        cleared.batch?.entries.removeAll()
        precondition(inbox.batch?.entries.count == 1 && cleared.batch?.entries.isEmpty == true)
        cleared.batch = nil
        precondition(cleared == saved && inbox == populated)
        inbox.endpoint = Endpoint(rawValue: long)
        inbox.entries.append(Meter(label: long))
        inbox.flags.append(long)
        inbox.pending.append(Meter(label: "later"))
        precondition(saved.endpoint == .local && saved.entries.isEmpty)
        precondition(saved.flags.isEmpty && saved.pending.isEmpty)
        precondition(inbox.via(nil) == inbox && inbox.via(.local).batch == nestedBatch)
        precondition(inbox.tags(for: long)?.names == [long] && inbox.tags(for: nil) == nil)
        precondition(inbox.equal(long, to: long) == true && inbox.equal(long, to: "different") == false)
        precondition(inbox.equal(nil, to: long) == nil && saved.lookup(key: nil) == nil)
        precondition(inbox.lookup(key: nil) == long && inbox.lookup(key: "abc-123") == "abcabc")
        precondition(Inbox.channels(in: [saved, inbox]) == [.normal])
        precondition(Inbox.formatted(long) == long + "!")
        precondition(selectedChannel("urgent") == "priority" && selectedChannel(nil) == nil)
        var revised = inbox
        revised.pending.removeAll()
        precondition(revised != inbox && inbox.pending.count == 1)
        precondition(Mirror(reflecting: inbox).children.first?.value is Channel)
        let payload = try JSONEncoder().encode(inbox)
        let decodedInbox = try JSONDecoder().decode(Inbox.self, from: payload)
        precondition(inbox == decodedInbox && Set([inbox, decodedInbox]).count == 1)
        let fields = try JSONSerialization.jsonObject(with: payload) as! [String: Any]
        precondition(fields["endpoint"] as? String == long)
        precondition(fields["flags"] as? [String] == [long])
        precondition(decodedInbox.pending.first?.label == "later")
        var legacy = fields
        legacy["channel"] = "urgent"
        let old = try JSONSerialization.data(withJSONObject: legacy)
        let migrated = try JSONDecoder().decode(Inbox.self, from: old)
        precondition(migrated.channel == .priority)
        func instances<T: CaseIterable>(_ type: T.Type) -> [T] { Array(T.allCases) }
        precondition(Channel.allCases == [.priority, .normal])
        precondition(instances(Channel.self) == [.priority, .normal])
        precondition(Channel(rawValue: "default") == nil)
        for (key, expected): (String, Channel?) in [("default", .normal), ("urgent", .priority),
                                                    ("normal", .normal), ("retired", .retired), (long, nil)] {
            precondition(Channel(key: key) == expected)
            let raw = try JSONEncoder().encode(key)
            let value = try JSONDecoder().decode(Channel.self, from: raw)
            precondition(value == expected ?? .retired)
        }
        do {
            _ = try JSONDecoder().decode(Channel.self, from: Data("42".utf8))
            fatalError("expected decoder type mismatch")
        } catch DecodingError.typeMismatch { }
        @inline(never) func references(_ value: String) -> Int {
            let bits = unsafeBitCast(value, to: (UInt, UInt).self)
            precondition(bits.1 >> 60 == 0)
            let count = unsafeBitCast(dlsym(nil, "swift_retainCount")!,
                                      to: (@convention(c) (UnsafeRawPointer) -> Int).self)
            return withExtendedLifetime(value) { count(UnsafeRawPointer(bitPattern: bits.1)!) }
        }
        @inline(never) func checkTags(_ value: String) throws {
            let empty = Tags(label: "a", visible: true, title: "b")
            precondition(empty.names.isEmpty)
            var row = Tags(label: "a", names: [value], visible: true, title: "b")
            let snapshot = row
            row.names.append("second")
            precondition(row.names == [value, "second"] && snapshot.names == [value])
            row.visible = false
            precondition(!row.visible && snapshot.visible && row.title == "b")
            indirect(row, snapshot)
            let copy = try JSONDecoder().decode(Tags.self, from: JSONEncoder().encode(row))
            precondition(copy == row && Set([copy, snapshot, row]).count == 2)
            row.names = []
            precondition(copy.names.count == 2 && snapshot.names.count == 1)
        }
        precondition(MemoryLayout<Tags>.offset(of: \Tags.names) == 16)
        precondition(MemoryLayout<Tags>.offset(of: \Tags.visible) == 24)
        let tracked = String(repeating: "owned", count: 100 + CommandLine.arguments.count)
        let before = references(tracked)
        for _ in 0..<32 {
            try checkTags(tracked)
            precondition(inspectBatch(tracked))
            precondition(appendBatch(tracked))
            precondition(mapBatch(tracked))
        }
        // Measure outside precondition's autoclosure, which can retain tracked.
        let after = references(tracked)
        precondition(after == before)
        precondition(MemoryLayout<Meter>.offset(of: \Meter.scale) == 25)
        for scale: Meter.Scale? in [nil, .low, .high] {
            var meter = Meter(label: long, level: 2.5, scale: scale)
            precondition(meter.scale == scale && meter.level == 2.5 && meter.peak == nil)
            let encoded = try JSONEncoder().encode(meter)
            let decoded = try JSONDecoder().decode(Meter.self, from: encoded)
            precondition(decoded == meter && decoded.hashValue == meter.hashValue)
            meter.level = nil
            precondition(meter.scale == scale && meter != decoded)
            indirect(meter, decoded)
            var batch = Batch(label: long)
            precondition(batch.entries.isEmpty)
            batch.entries = [meter, decoded]
            let other = batch
            batch.entries.removeLast()
            let data = try JSONEncoder().encode(other)
            let clone = try JSONDecoder().decode(Batch.self, from: data)
            precondition(clone == other && clone.entries.count == 2 && Set([batch, clone, other]).count == 2)
            indirect(batch, other)
        }
        struct StockTiming: Hashable {
            var label: String
            var note: String?
            var end: Double?
        }
        var leftTiming = Timing(label: long, note: nil, end: 0.0)
        var rightTiming = Timing(label: long, note: nil, end: -0.0)
        func checkTiming() {
            let stock = StockTiming(label: long, note: nil, end: leftTiming.end)
            precondition(leftTiming == rightTiming && leftTiming.hashValue == rightTiming.hashValue && Set([leftTiming]).contains(rightTiming))
            precondition(leftTiming.hashValue == stock.hashValue)
        }
        checkTiming()
        leftTiming.end = 3.25
        rightTiming.end = -4
        precondition(leftTiming.hashValue == StockTiming(label: long, note: nil, end: 3.25).hashValue)
        leftTiming.end = nil
        rightTiming.end = nil
        checkTiming()
        var span = Span(label: long, start: -3.5)
        precondition(span.active && span.elapsed == nil && span.end == nil && span.reason == nil)
        precondition(MemoryLayout<Span>.offset(of: \Span.mode) == 33)
        precondition(!span.pinned && MemoryLayout<Span>.offset(of: \Span.pinned) == 34)
        span.pinned = true
        span.mode = .paused
        span.end = 3.5
        span.reason = long
        span.elapsed = 7
        precondition(!span.active && span.end == 3.5)
        let serialized = try JSONEncoder().encode(span)
        let restored = try JSONDecoder().decode(Span.self, from: serialized)
        precondition(restored == span && restored.hashValue == span.hashValue)
        span.end = nil
        precondition(span.mode == .paused && span.pinned && span != restored)
        for note: String? in [nil, long] {
            var row = Log(time: 1.25, state: .on, source: long, target: "dst", note: note)
            row.time += 1
            precondition(row.time == 2.25 && Log(tree: row.tree) == row)
            precondition(Log(tree: .fields(["state": .text("invalid")])) == nil)
            let data = try JSONEncoder().encode(row)
            let other = try JSONDecoder().decode(Log.self, from: data)
            precondition(other == row && Set([row, other]).count == 1)
            row.time = .nan
            precondition(row != row)
        }
        precondition(nested("") == nil)
        let root = nested(long)!
        let items = root["k"]
        precondition(items[0].text == long && items[0].number == nil && items[0].flag == nil)
        precondition(items[1].number == -3.25 && items[2].flag == false)
        precondition(items[3] == .empty && root["missing"] == .empty)
        var values = items.items!
        values[0] = .empty
        precondition(items[0] == .text(long) && values[0] == .empty)
        precondition(Tree.children([.retired, .pending])[0] == .retired)
        precondition(Tree.fields(["k": .pending])["k"] == .pending)
        precondition(String(describing: Tree.retired) == "retired")
        let nodes: [Tree] = [.empty, .pending, .retired, .flag(true), .name(long), .text(long), .number(1.25),
                             .children([.text(long)]), .fields(["x": .children([.name(long)])])]
        let labels = [nil, nil, nil, "flag", "name", "text", "number", "children", "fields"]
        var index = 0
        for node in nodes {
            precondition(index < labels.count)
            precondition(Mirror(reflecting: node).children.first?.label == labels[index])
            let other = nodes[(index + 1) % nodes.count]
            precondition(node == node && node != other)
            indirect(node, other)
            index += 1
        }
        precondition(index == nodes.count && Tree.number(.nan) != Tree.number(.nan))
        precondition(Tree.text("é") == Tree.text("e\u{301}"))
        @inline(never) func bounded<T: FixedWidthInteger>(_ type: T.Type, _ x: Double) {
            let expected = T(exactly: x.rounded(.towardZero)) ?? (x.isNaN ? .zero : x < 0 ? .min : .max)
            precondition(T(bounded: x) == expected)
        }
        for x: Double in [.nan, -.infinity, .infinity, -0.5, -129, -2.75, 255.99, 256, Double(Int.max)] {
            bounded(Int8.self, x)
            bounded(UInt8.self, x)
            bounded(Int128.self, x)
            bounded(UInt128.self, x)
            precondition(narrow(x) == Int(bounded: x) && wide(x) == Int64(bounded: x))
        }
        // Use a wider register argument to exercise both i1 values with
        // nonzero high bits, including within the low byte.
        @_silgen_name("$s7WireABI6decideySiSbF")
        func dirty(_ raw: UInt) -> Int
        precondition(dirty(UInt.max - 1) == 17 && dirty(UInt.max) == 83)
        @inline(never) func boundary<T: RawRepresentable & Hashable>(_ first: T, _ last: T, _ end: String)
            where T.RawValue == String {
            precondition(first.rawValue == "t0" && last.rawValue == end)
            precondition(T(rawValue: "t0") == first && T(rawValue: end) == last)
            precondition(T(rawValue: "unknown") == nil)
            precondition(Set([first, last, first]).count == 2)
        }
        @inline(never) func check<T: CaseIterable & Codable & RawRepresentable & Hashable>(_ type: T.Type) throws
            where T.RawValue == String {
            let values = Array(type.allCases)
            let names = ["local", "on-another-computer", "⚠️"]
            precondition(values.map(\.rawValue) == names)
            for (item, name) in zip(values, names) {
                guard let other = T(rawValue: name) else { fatalError("missing enum case") }
                precondition(item.hashValue == other.hashValue && [item: 1][other] == 1)
                precondition(item._rawHashValue(seed: 17) == other._rawHashValue(seed: 17))
                var a = Hasher(), b = Hasher()
                item.hash(into: &a)
                other.hash(into: &b)
                precondition(a.finalize() == b.finalize())
                let erased: Any = item
                precondition(erased is any Encodable && erased is any Hashable)
            }
            let bytes = try JSONEncoder().encode(values)
            let wire = try JSONDecoder().decode([String].self, from: bytes)
            let decoded = try JSONDecoder().decode([T].self, from: bytes)
            precondition(wire == names && decoded == values)
            do {
                _ = try JSONDecoder().decode(T.self, from: Data("\"unknown\"".utf8))
                fatalError("accepted an invalid raw value")
            } catch DecodingError.dataCorrupted { }
        }
        let first = CommandLine.arguments[1], a = CommandLine.arguments[2]
        let b = CommandLine.arguments[3], bad = CommandLine.arguments[4]
        guard case .t0? = Almost(rawValue: first), case .t254? = Almost(rawValue: a),
              case nil = Almost(rawValue: bad), case .t0? = Full(rawValue: first),
              case .t255? = Full(rawValue: b), case nil = Full(rawValue: bad) else { fatalError("tag") }
        boundary(Almost.t0, Almost.t254, a)
        boundary(Full.t0, Full.t255, b)
        // Full? needs a second byte. Every one-byte pattern is a case.
        guard case .t255? = Full(key: b), case nil = Full(key: bad),
              case nil = Full(key: long) else { fatalError("full failable initializer") }
        for groups in [["a"], ["b"], ["b", "a"], []] {
            let prefix = groups.count == 2 ? long + " both" : groups == ["b"] ? "second" : "other"
            for paths in [[], [long], ["🍎", long], ["one", "two", long, "🇳🇿"]] {
                let hidden = PathSummary(name: long, visible: false, groups: groups, paths: paths)
                let shown = PathSummary(name: long, visible: true, groups: groups, paths: paths)
                var list = paths.first ?? "none"
                if paths.count > 1 { list = paths.dropLast().joined(separator: ",") + "/" + paths.last! }
                precondition(hidden.title == nil && shown.title == prefix + ":" + list)
                for n in 0...(paths.count + 1) {
                    precondition(joinedPrefix(paths, n) == paths.dropLast(n).joined(separator: "|"))
                }
            }
        }
        precondition(selectLabel("unmarked") == "none")
        precondition(selectLabel("?second/!" + long) == long)
        precondition(selectLabel("?second/other") == "second")
        @inline(never) func describe<T: CustomStringConvertible>(_ value: T) -> String { value.description }
        @inline(never) func refuse(_ reason: String) throws { throw Refusal(reason) }
        for message in ["", "📱", long] {
            precondition(describe(Caption(description: message)) == message)
            precondition(describe(Refusal(message)) == message)
            do {
                try refuse(message)
                fatalError("missing throw")
            } catch {
                precondition((error as? Refusal)?.reason == message)
                precondition(String(describing: error) == message)
                precondition(error._domain == "WireABI.Refusal" && error._code == 1 && error._userInfo == nil)
            }
        }
        let decorated = Labels.decorate("🇳🇿::🥝 :: " + long + "\n\n 🌱\n\n" + long + "  ")
        let labelItem = Labels.Item(title: "🇳🇿::🥝", value: long, note: "🌱\n\n" + long)
        precondition(Labels.parse("\n  \n\u{2003}" + decorated) == labelItem)
        precondition(Kind.accepts(decorated) && !Kind.accepts("not a pair"))
        precondition(Labels.parse("   ") == nil)
        precondition(String(reflecting: Labels.Item.self) == "WireABI.Labels.Item")
        try check(Kind.self)
        precondition(Kind.legacy == "previous-generation-channel")
        var names = Kind.everyKind
        precondition(names.removeLast() == Kind.legacy)
        precondition(names == Kind.allCases.map(\.rawValue))
        precondition(Kind.everyKind.count == 4)
        let swapped = Swapped(x: 21, y: -4)
        precondition(swapped.x == -4 && swapped.y == 21)
        // Call the concrete methods as well as the indirect protocol witnesses.
        struct Envelope: Codable {
            let value: Endpoints
            init(_ item: Endpoints) { value = item }
            init(from decoder: any Decoder) throws { value = try Endpoints(from: decoder) }
            func encode(to encoder: any Encoder) throws { try value.encode(to: encoder) }
        }
        for x: Int? in [nil, 0, Int.min] {
            for y: Int? in [nil, 0, Int.max] {
                let range = Endpoints(start: x, end: y)
                precondition(range.start == x && range.end == y)
                let bytes = try JSONEncoder().encode(Envelope(range))
                let decoded = try JSONDecoder().decode(Endpoints.self, from: bytes)
                let encoded = try JSONEncoder().encode(range)
                let direct = try JSONDecoder().decode(Envelope.self, from: encoded)
                precondition(range == direct.value && Set([range, decoded]).count == 1)
            }
        }
        print("ok")
        """#)
    let runtime = ["Arrays", "Strings", "FoundationStrings", "Records", "IntegerValues", "EnumPayloads", "EnumCollections"].map { root.appendingPathComponent("Sources/FTLSRuntime/\($0).swift").path }
    // A single static link could resolve direct metadata references.
    // Export the field types from the executable. The shared library uses
    // BundlePart twice, and Inbox uses both Batch? and [Batch] alongside
    // arrays of Meter, an Endpoint wrapper and a Codable Channel enum.
    let consumers = [path("BundlePair.o"), path("Inbox.o")]
    try linkNative(["swiftc", "-emit-library"] + consumers + ["-o", path("libPair.so")])
    let shared = objects.filter { !consumers.contains($0) } + [
        "-L", dir.path, "-lPair", "-Xlinker", "-rpath", "-Xlinker", dir.path, "-Xlinker", "--export-dynamic",
    ]
    for (mode, link) in [("-Onone", [path("Whole.o")]), ("-O", objects), ("-O", shared)] {
        try linkNative(["swiftc", mode, "-swift-version", "6", "-parse-as-library", "-I", dir.path, path("Dispatch.swift")]
                + runtime + link + ["-o", path("dispatch")])
        guard try run([path("dispatch")]) == "ok" else { throw Failure("protocol dispatch failed") }
        try linkNative(["swiftc", mode, "-I", dir.path, path("main.swift")] + runtime + link + ["-o", path("client")])
        guard try run([path("client"), "t0", "t254", "t255", "unknown"]) == "ok" else {
            throw Failure("public raw enum ABI failed")
        }
    }
    print("ARM64 ELF public raw enums and records, Codable, Hashable and 255/256 cases passed")
}
#endif

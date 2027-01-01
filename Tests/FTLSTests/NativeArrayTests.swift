import Foundation
import FTLS
import Testing

@Test func reverseAndBoundedPredicates() throws {
    let source = """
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
        """
    for mode in [Configuration.TypeChecking.fast, .compatible] {
        let compiler = Compiler(configuration: .init(typeChecking: mode), module: NativeModule("Lists", runtime: true))
        _ = try compiler.compile(source, to: .arm64(.linux))
        for invalid in [
            "func f(_ a: [String]) -> Int { a.lastIndex { $0.count } ?? -1 }",
            "func f(_ a: [Int]) -> Int { a.lastIndex { $0 == 0 } }",
            "func f(_ a: [Int]) -> Int { a.prefix(true).filter { $0 > 0 }.count }",
            "func f(_ a: [Int]) -> Int { a.prefix(limit: 1).filter { $0 > 0 }.count }",
            "func f(_ a: [Int]) -> [Int] { a.prefix(1) }",
            "func f(_ a: [Int]) -> Int { a.prefix(1).filter { $0 }.count }"
        ] {
            #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
        }
    }
}

@Test func droppedArrayPredicates() throws {
    let source = """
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
        """
    let compiler = Compiler(configuration: .init(typeChecking: .fast), module: NativeModule("Lists", runtime: true))
    _ = try compiler.compile(source, to: .arm64(.linux))
    for invalid in [
        "func f(_ x: String, _ a: [String]) -> Bool { a.contains(x.dropFirst()) }",
        "func f(_ a: [Int]) -> Bool { a.dropFirst().contains { $0 + 1 } }",
        "func f(_ a: [Int]) -> Bool { a.dropFirst(2).contains { $0 == 0 } }"
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
    }
}

@Test func localStringSets() throws {
    let source = """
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
        """
    for mode in [Configuration.TypeChecking.fast, .compatible] {
        let compiler = Compiler(configuration: .init(typeChecking: mode), module: NativeModule("Lists", runtime: true))
        let bytes = try compiler.compile(source, to: .arm64(.linux))
        let object = String(decoding: bytes, as: UTF8.self)
        for operation in ["FromArray", "Copy", "Release", "Contains", "Count", "Equal"] {
            #expect(object.contains("ftls1_string_set\(operation)\0"))
        }
        for invalid in [
            "func f(_ Set: Int, _ a: [String]) -> Bool { Set(a).contains(\"x\") }",
            "func f(_ a: [String]) -> Bool { Set(items: a).contains(\"x\") }",
            "func f(_ a: [Int]) -> Bool { let s = Set(a); return s.contains(2) }",
            "func f(_ a: [String]) -> Bool { Set(a).contains(2) }",
            "func f(_ a: [String]) -> Bool { Set(a).contains(key: \"x\") }",
            "func f(_ a: [String]) -> Bool { Set(a) == a }",
            "func f(_ a: [String]) -> String { Set(a)[0] }",
            "func f(_ a: [String]) -> [String] { Set(a) }",
            "func f(_ a: [String]) -> Bool { let s = Set(a); return s.add(\"x\") }",
            "func f() -> Bool { Set([]).isEmpty }",
            "func Set(_ a: [String]) -> Int { 7 }\nfunc f(_ a: [String]) -> Bool { Set(a).contains(\"x\") }"
        ] {
            #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
        }
    }
}

@Test func setCountOnArrays() throws {
    let source = """
        public func distinctString(_ values: [String]) -> Int { Set(values).count }
        public func distinctInt(_ values: [Int]) -> Int { Set(values).count }
        public func distinctUInt8(_ values: [UInt8]) -> Int { Set(values).count }
        public func distinctBool(_ values: [Bool]) -> Int { Set(values).count }
        public func combined(_ a: [String], _ b: [String]) -> Int {
            Set(a + b).count
        }
        """
    let compiler = Compiler(configuration: .init(typeChecking: .fast), module: NativeModule("Lists", runtime: true))
    let bytes = try compiler.compile(source, to: .arm64(.linux))
    let object = String(decoding: bytes, as: UTF8.self)
    for prefix in ["strings", "bytes", "ints", "bools"] {
        #expect(object.contains("ftls1_\(prefix)_distinctCount\0"))
    }
    for invalid in [
        "func f(_ Set: Int, _ a: [Int]) -> Int { Set(a).count }",
        "func f(_ a: [Int]) -> Int { Set(items: a).count }",
        "func f(_ a: [Int]) -> Int { Set(a, a).count }",
        "func f(_ a: [Int]) -> Int { Set(a) }",
        "func f() -> Int { Set([]).count }",
        "func Set(_ a: [Int]) -> Int { 7 }\nfunc f(_ a: [Int]) -> Int { Set(a).count }"
    ] {
        #expect(throws: CompilerDiagnostic.self) { try compiler.compile(invalid, to: .arm64(.linux)) }
    }
}

@Test func arrayExpressionLoops() throws {
    let source = """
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
        public func total(_ values: [Int]) -> Int {
            var result = 0
            for n in values + [1, 2] { result += n }
            return result
        }
        """
    for platform in [ARM64Platform.linux, .macOS] {
        let compiler = Compiler(configuration: .init(typeChecking: .fast), module: NativeModule("Lists", runtime: true))
        _ = try compiler.compile(source, to: .arm64(platform))
        for invalid in ["head + head", "1 + 2", "[head] + [42]", "[]"] {
            let text = source.replacingOccurrences(of: "[head] + local", with: invalid)
            #expect(throws: CompilerDiagnostic.self) { try compiler.compile(text, to: .arm64(platform)) }
        }
    }
}

@Test func arrayInterfaces() async throws {
    let input = SourceFile(name: "Sources.swift", source: """
        public func fill(_ value: UInt8, count: Int) -> [UInt8] {
            [UInt8](repeating: value, count: count)
        }
        public func words(_ input: [String]?) -> [String]? { input }
        public func identity(_ words: [Int]) -> [Int] { words }
        """)
    let config = Configuration(typeChecking: .fast)
    for platform in [ARM64Platform.linux, .macOS] {
        let module = NativeModule("Buffers", runtime: true)
        var session = Compiler(configuration: config, module: module).makeSession()
        session.update(input)
        _ = try session.compile(to: .arm64(platform))
        let published = session.moduleInterface
        let api = try #require(published)
        let declarations = try api.swiftDeclarations()
        #expect(declarations.contains("[Swift.String]?"))
        #expect(declarations.contains("[Swift.Int]"))
        #expect(declarations.contains("[Swift.UInt8]"))
        let triple = platform == .linux ? "aarch64-unknown-linux-gnu" : "arm64-apple-macosx15.0"
        let header = """
            // swift-interface-format-version: 1.0
            // swift-module-flags: -target \(triple) -module-name Buffers

            """
        let file = SourceFile(name: "Buffers.swiftinterface", source: header + declarations)
        let decoded = try ModuleInterface(swiftInterface: file, platform: platform)
        #expect(decoded.exports == api.exports)
        let use = SourceFile(name: "Client.swift", source: """
            import Buffers
            public func names(_ input: [String]) -> [String]? { words(input) }
            public func make(_ n: Int) -> [UInt8] {
                var a = fill(3, count: n)
                for i in 0..<n { a[i] ^= UInt8(i & 255) }
                return a
            }
            """)
        let client = NativeModule("Client", dependencies: [decoded], runtime: true)
        let compiler = Compiler(configuration: config, module: client)
        let serial = try compiler.compile(sources: [use], to: .arm64(platform))
        let concurrent = try await compiler.compileConcurrently(sources: [use], to: .arm64(platform))
        #expect(serial.bytes == concurrent.bytes)
        let disabled = NativeModule("Client", dependencies: [decoded])
        #expect(throws: CompilerDiagnostic.self) {
            try Compiler(configuration: config, module: disabled).compile(sources: [use], to: .arm64(platform))
        }
    }
}

@Test(arguments: [
    "func f(_ input: [UInt8]) { input[0] = 1 }",
    "func f(_ input: [Int]) { input.append(1) }",
    "func f(_ input: [Int]) -> UInt8 { input[0] }",
    "func f(_ input: [Int], _ i: UInt8) -> Int { input[i] }",
    "func f(_ input: [Int]) { var a = input; a[0] = true }",
    "func f(_ input: [Int]) { let a = input; a = input }",
    "func f(_ input: [Int]) -> [Int]?? { input }",
    "func f(_ input: [Double]) -> Int { input.count }",
    #"func f(_ input: [String]) { var a = input; a[0] ^= "x" }"#,
    "func f(_ input: [String]) -> String { input.joined(separator: 1) }",
    #"func f(_ input: [String]) -> String { input.joined(",") }"#,
    "func f(_ input: [Int]) -> String { input.joined() }",
    "func f(_ input: [Int]) -> Int { [Int](repeating: 0, count: true).count }",
    "func f(_ a: [Int]) -> [Int] { a }\nfunc g(_ a: [Int]) -> Bool { f(a) == [true] }",
    "struct X { let a: [Int] }\nfunc f(_ x: X) { x.a.append(3) }",
    "func f(_ x: [Int], _ y: Int) -> Int { x[y] }\nfunc g(_ a: [Int]) -> Int { var b = a; return f(b, b.removeFirst(), 0) }",
])
func rejectUnsupportedArrays(_ text: String) {
    let compiler = Compiler(configuration: .init(typeChecking: .fast), module: NativeModule("A", runtime: true))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(text, to: .arm64(.linux)) }
}

@Test(arguments: [
    #"input.filter { $0 + 1 }"#,
    #"input.contains({ $0 > 0 })"#,
    #"input.contains(when: { $0 > 0 })"#,
    #"input.allSatisfy(where: { $0 > 0 })"#,
    #"input.filter({ item in $0 > item })"#,
    #"input.map({ value in value }, { $0 })"#,
    #"input.allSatisfy { $0 }"#,
    #"input.contains(where: \.self)"#,
    #"input.map(\.missing)"#,
    #"input.map(\Int.self)"#,
    #"input.map(\.self.count)"#,
    #"input.filter(\.self)"#,
    #"input.compactMap { $0 }"#,
    #"input.contains(\.self)"#,
    #"input.allSatisfy(where: \.self)"#,
    #"input.map(\.[0])"#,
])
func rejectInvalidProjections(_ expression: String) {
    let source = "public func f(_ input: [Int]) -> Int { let result = \(expression); return 1 }"
    let compiler = Compiler(configuration: .init(typeChecking: .fast), module: NativeModule("A", runtime: true))
    #expect(throws: CompilerDiagnostic.self) { try compiler.compile(source, to: .arm64(.linux)) }
}

@Test func keyPathProjectsLikeClosure() throws {
    let path = #"""
        struct Size { let height: Int32 }
        struct Frame { let size: Size }
        func f(_ n: Int32, _ present: Bool) -> Int32 {
            let item: Frame? = present ? Frame(size: Size(height: n)) : nil
            return item.map(\.size.height) ?? 0
        }
        """#
    let closure = path.replacingOccurrences(of: #"map(\.size.height)"#, with: "map { $0.size.height }")
    let parenthesized = path.replacingOccurrences(of: #"map(\.size.height)"#, with: "map({ value in value.size.height })")
    for mode: Configuration.TypeChecking in [.explicit, .fast, .compatible] {
        let compiler = Compiler(configuration: .init(typeChecking: mode))
        for target in [Target.wasm, .arm64(.macOS), .arm64(.linux)] {
            let expected = try compiler.compile(closure, to: target)
            #expect(try compiler.compile(path, to: target) == expected)
            #expect(try compiler.compile(parenthesized, to: target) == expected)
        }
    }
}

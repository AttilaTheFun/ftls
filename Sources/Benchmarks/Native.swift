import Foundation
import FTLS

var hostPlatform: ARM64Platform? {
    #if arch(arm64) && os(macOS)
    .macOS
    #elseif arch(arm64) && os(Linux)
    .linux
    #else
    nil
    #endif
}

extension ARM64Platform {
    var flag: String { self == .macOS ? "arm64-macos" : "arm64-linux" }
}

/// Swift's fixed-width arithmetic supplies the exact oracle. A small C host
/// invokes the functions using the platform's scalar calling convention and
/// checks both values and synchronous overflow traps.
private struct IntegerProbes {
    var source = ""
    var header = ""
    var entries: [String] = []
    var cases = ""
    var count = 0

    mutating func conversions<S: FixedWidthInteger, D: FixedWidthInteger>(_ from: S.Type, _ to: D.Type) {
        let name = "convert\(S.self)To\(D.self)"
        let input = (S.isSigned ? "int" : "uint") + "\(S.bitWidth)_t"
        let output = (D.isSigned ? "int" : "uint") + "\(D.bitWidth)_t"
        source += "public func \(name)(_ x: \(S.self)) -> \(D.self) { \(D.self)(x) }\n"
        header += """
            extern \(output) \(name)(\(input));
            static uint64_t wrap_\(name)(uint64_t a,uint64_t b) {
                return (uint\(D.bitWidth)_t)\(name)((\(input))a);
            }

            """
        let slot = entries.count
        entries.append("wrap_" + name)
        var values: [S] = [.min, .max, 0, 1]
        if S.isSigned { values.append(0 &- 1) }
        for bound in [D.min, D.max] {
            if let edge = S(exactly: bound) {
                values += [edge &- 1, edge, edge &+ 1]
            }
        }
        for value in values {
            let result = D(exactly: value)
            let bits = UInt64(truncatingIfNeeded: D.Magnitude(truncatingIfNeeded: result ?? 0))
            cases += "\(slot) \(UInt64(truncatingIfNeeded: value)) 0 \(bits) \(result == nil ? 1 : 0)\n"
            count += 1
        }
    }

    mutating func add<T: FixedWidthInteger>(_ type: T.Type) {
        conversions(type, Int8.self)
        conversions(type, UInt8.self)
        conversions(type, Int16.self)
        conversions(type, UInt16.self)
        conversions(type, Int32.self)
        conversions(type, UInt32.self)
        conversions(type, Int64.self)
        conversions(type, UInt64.self)
        let c = (T.isSigned ? "int" : "uint") + "\(T.bitWidth)_t"
        let unsigned = "uint\(T.bitWidth)_t"
        let values: [T] = [.min, .min + 1, 0, 1, 2, .max / 2, .max - 1, .max]
            + (T.isSigned ? [-2, -1] : [])
        let ops = integerProbeOperations
        for (i, op) in ops.enumerated() {
            let name = "op\(T.self)_\(i)"
            source += integerProbeDefinition(name, "\(T.self)", op)
            header += """
            extern \(c) \(name)(\(c),\(c));
            static uint64_t wrap_\(name)(uint64_t a,uint64_t b) {
                return (\(unsigned))\(name)((\(c))a,(\(c))b);
            }

            """
            let slot = entries.count
            entries.append("wrap_" + name)
            for lhs in values {
                for rhs in values {
                    let result: (partialValue: T, overflow: Bool)
                    switch op {
                    case "+", "&+": result = lhs.addingReportingOverflow(rhs)
                    case "-", "&-": result = lhs.subtractingReportingOverflow(rhs)
                    case "*", "&*", "multiplyAssign": result = lhs.multipliedReportingOverflow(by: rhs)
                    case "/": result = lhs.dividedReportingOverflow(by: rhs)
                    case "choose": result = (lhs > rhs ? lhs &+ rhs : lhs, false)
                    case "selectedCall": result = (rhs == 1 ? lhs &+ rhs : lhs, false)
                    case "scale": result = (lhs &* 33 &- 11 &+ 17, false)
                    case "guarded": result = (lhs < rhs ? lhs + 1 : lhs, false)
                    default: result = lhs.remainderReportingOverflow(dividingBy: rhs)
                    }
                    let expected = UInt64(truncatingIfNeeded: T.Magnitude(truncatingIfNeeded: result.partialValue))
                    let trap = result.overflow && (i < 5 || op == "multiplyAssign")
                    cases += "\(slot) \(UInt64(truncatingIfNeeded: lhs)) \(UInt64(truncatingIfNeeded: rhs)) \(expected) \(trap ? 1 : 0)\n"
                    count += 1
                }
            }
        }
    }
}

func verifyARM64(_ root: URL, _ temp: URL, _ platform: ARM64Platform, files: [SourceFile],
                 expected: String, driver: String?, paths: [URL]) throws {
    let abi = root.appendingPathComponent("Tests/ABI")
    let fixture = try String(contentsOf: abi.appendingPathComponent("Functions.swift"), encoding: .utf8)
    let swiftCaller = temp.appendingPathComponent("Oracle.swift")
    let checks = try String(contentsOf: abi.appendingPathComponent("SwiftCaller.swift"), encoding: .utf8)
    try (checks + "\n" + fixture).write(to: swiftCaller, atomically: true, encoding: .utf8)
    var probes = IntegerProbes()
    probes.add(Int8.self)
    probes.add(Int16.self)
    probes.add(Int32.self)
    probes.add(Int64.self)
    probes.add(UInt8.self)
    probes.add(UInt16.self)
    probes.add(UInt32.self)
    probes.add(UInt64.self)
    let header = probes.header + "static Probe probes[] = {" + probes.entries.joined(separator: ",") + "};\n"
    let input = temp.appendingPathComponent("Cases.txt")
    try probes.cases.write(to: input, atomically: true, encoding: .utf8)
    try header.write(to: temp.appendingPathComponent("Probes.h"), atomically: true, encoding: .utf8)
    let target = FTLS.Target.arm64(platform)
    let examples = temp.appendingPathComponent("Examples.o")
    let tests = temp.appendingPathComponent("Checks.o")
    let caller = temp.appendingPathComponent("Caller.o")
    let binary = temp.appendingPathComponent("Check")
    // Compile only the independent C test fixture, then link FTLS objects.
    try run(["clang", "-O2", "-I", temp.path, "-c", abi.appendingPathComponent("Caller.c").path, "-o", caller.path])
    for optimize in [true, false] {
        let compiler = Compiler(configuration: .init(optimize: optimize))
        let artifact = try compiler.compile(sources: files, to: target)
        try Data(artifact.bytes).write(to: examples)
        let bytes = try compiler.compile(fixture + "\n" + probes.source, to: target)
        try Data(bytes).write(to: tests)
        if let driver, optimize {
            let cli = temp.appendingPathComponent("CLI.o")
            try run([driver, "--target", platform.flag, "-o", cli.path] + paths.map(\.path))
            guard try Data(contentsOf: cli) == Data(artifact.bytes) else { throw Failure("ARM64 CLI output differs") }
        }
        try linkNative(["swiftc", optimize ? "-O" : "-Onone", swiftCaller.path,
                 examples.path, tests.path, "-o", binary.path])
        guard try run([binary.path]) == "Swift scalar calls passed" else {
            throw Failure("Swift scalar call probe failed")
        }
        try linkNative(["clang", caller.path, examples.path, tests.path, "-o", binary.path])
        var output = try run([binary.path, input.path]).components(separatedBy: "\n")
        guard output.count >= 2 else { throw Failure("no native output") }
        let time = output.removeLast()
        let cases = output.removeLast()
        guard cases == String(probes.count), output.joined(separator: "\n") == expected else {
            throw Failure("official Swift \(expected), native \(output), probes \(cases)")
        }
        print("\(platform.flag) optimize=\(optimize) object_bytes=\(artifact.bytes.count) integer_cases=\(cases) execution_ms=\(time) results=\(output)")
    }
}

import Foundation
import FTLS

// Each host enumerates identical, exactly representable Float inputs. The
// index of a mismatch identifies operation, seed, row and column.
private let swiftHost = """
for test in 0..<13 {
    for seed in -8...8 {
        for row in 0..<4 {
            for column in 0..<4 {
                print(threeProbe(Int32(test), Float(seed) / 4, row, column))
            }
        }
    }
}
for i: Int32 in -64...64 { print(valueProbe(i)) }
for test: Int32 in 0..<14 { print(semanticsProbe(test, 5)) }
for seed in -15...15 {
    for i in 0..<4 { print(packedProbe(Float(seed) / 8, i)) }
}
for permutation: Int32 in 0..<6 {
    for seed in -8...8 {
        for channel in 0..<15 { print(rotationProbe(permutation, Float(seed) / 8, channel)) }
    }
}
for test: Int32 in 0..<14 {
    for seed in -16...16 { print(geometryProbe(test, Float(seed) / 8)) }
}
let begin = ContinuousClock.now
let checksum = threeKernel(100000, 0.375)
let elapsed = begin.duration(to: .now).components
print(checksum)
print(Double(elapsed.seconds)*1000 + Double(elapsed.attoseconds)/1e15)
"""

private let nativeHost = """
#include <stdint.h>
#include <stdio.h>
#include <time.h>
float geometryProbe(int32_t, float);
float threeProbe(int32_t, float, int64_t, int64_t);
float threeKernel(int32_t, float);
int32_t valueProbe(int32_t);
int32_t semanticsProbe(int32_t, int32_t);
float packedProbe(float, int64_t);
float rotationProbe(int32_t, float, int64_t);
int main(void) {
    for (int test = 0; test < 13; test++)
        for (int seed = -8; seed <= 8; seed++)
            for (int row = 0; row < 4; row++)
                for (int col = 0; col < 4; col++)
                    printf("%.9g\\n", threeProbe(test, seed / 4.0f, row, col));
    for (int i = -64; i <= 64; i++) printf("%d\\n", valueProbe(i));
    for (int i = 0; i < 14; i++) printf("%d\\n", semanticsProbe(i, 5));
    for (int seed = -15; seed <= 15; seed++)
        for (int i = 0; i < 4; i++) printf("%.9g\\n", packedProbe(seed / 8.0f, i));
    for (int p = 0; p < 6; p++)
        for (int seed = -8; seed <= 8; seed++)
            for (int i = 0; i < 15; i++) printf("%.9g\\n", rotationProbe(p, seed / 8.0f, i));
    for (int test = 0; test < 14; test++)
        for (int seed = -16; seed <= 16; seed++) printf("%.9g\\n", geometryProbe(test, seed / 8.0f));
    struct timespec begin, end;
    clock_gettime(CLOCK_MONOTONIC, &begin);
    float checksum = threeKernel(100000, 0.375f);
    clock_gettime(CLOCK_MONOTONIC, &end);
    printf("%.9g\\n%f\\n", checksum, (end.tv_sec-begin.tv_sec)*1000.0+(end.tv_nsec-begin.tv_nsec)/1e6);
}
"""

private let wasmHost = """
const bytes = require('fs').readFileSync(process.argv[1]);
const env = { sinf: Math.sin, cosf: Math.cos, acosf: Math.acos, asinf: Math.asin, atan2f: Math.atan2 };
const e = new WebAssembly.Instance(new WebAssembly.Module(bytes), {env}).exports;
for (let test = 0; test < 13; test++)
    for (let seed = -8; seed <= 8; seed++)
        for (let row = 0; row < 4; row++)
            for (let col = 0; col < 4; col++)
                console.log(e.threeProbe(test, seed / 4, row, col));
for (let i = -64; i <= 64; i++) console.log(e.valueProbe(i));
for (let i = 0; i < 14; i++) console.log(e.semanticsProbe(i, 5));
for (let seed = -15; seed <= 15; seed++)
    for (let i = 0; i < 4; i++) console.log(e.packedProbe(seed / 8, i));
for (let p = 0; p < 6; p++)
    for (let seed = -8; seed <= 8; seed++)
        for (let channel = 0; channel < 15; channel++) console.log(e.rotationProbe(p, seed / 8, channel));
for (let test = 0; test < 14; test++)
    for (let seed = -16; seed <= 16; seed++) console.log(e.geometryProbe(test, seed / 8));
const begin = performance.now();
const checksum = e.threeKernel(100000, 0.375);
const elapsed = performance.now() - begin;
console.log(checksum);
console.log(elapsed);
"""

private func compareThree(_ output: String, _ label: String, expected: [Float] = []) throws -> [Float] {
    var lines = output.split(separator: "\n")
    guard let time = lines.popLast(), Double(time) != nil, lines.count == 13 * 17 * 16 + 129 + 14 + 124 + 6 * 17 * 15 + 14 * 33 + 1 else {
        throw Failure("invalid ThreeCore output from \(label)")
    }
    var values: [Float] = []
    var maxError: Float = 0
    for (i, text) in lines.enumerated() {
        guard let actual = Float(text), actual.isFinite else { throw Failure("non-finite value at \(i)") }
        values.append(actual)
        if expected.isEmpty { continue }
        let error = abs(actual - expected[i])
        guard error <= 0.00001 * max(1, abs(expected[i])) else {
            if i >= 13 * 17 * 16 {
                throw Failure("\(label) value case \(i - 13 * 17 * 16) gave \(actual), expected \(expected[i])")
            }
            throw Failure("\(label) test \(i/272), seed \(i/16%17-8), row \(i/4%4), col \(i%4) gave \(actual), expected \(expected[i])")
        }
        maxError = max(maxError, error)
    }
    print("ThreeCore \(label) cases=\(values.count) max_abs_error=\(maxError) kernel_ms=\(time)")
    return values
}

func verifyThree(_ root: URL, _ temp: URL, driver: String?, nativeOnly: Bool) throws {
    let directory = root.appendingPathComponent("Tests/ThreeCore")
    let paths = [directory.appendingPathComponent("Matrix4.swift"), directory.appendingPathComponent("Probes.swift"),
                 root.appendingPathComponent("Tests/Rotation/Rotation.swift"),
                 root.appendingPathComponent("Tests/Rotation/EulerProbes.swift"),
                 root.appendingPathComponent("Tests/Geometry/Ray.swift"),
                 root.appendingPathComponent("Tests/Geometry/Vertex.swift"),
                 root.appendingPathComponent("Tests/Geometry/GeometryProbes.swift"),
                 root.appendingPathComponent("Tests/Values/Operations.swift")]
    let files = try paths.map { SourceFile(name: $0.lastPathComponent, source: try String(contentsOf: $0, encoding: .utf8)) }
    let main = temp.appendingPathComponent("main.swift")
    let binary = temp.appendingPathComponent("ThreeCheck")
    try swiftHost.write(to: main, atomically: true, encoding: .utf8)
    var expected: [Float] = []
    for mode in ["-Onone", "-O"] {
        try linkNative(["swiftc", mode] + paths.map(\.path) + [main.path, "-lm", "-o", binary.path])
        let values = try compareThree(run([binary.path]), "swiftc \(mode)", expected: expected)
        if expected.isEmpty { expected = values }
    }
    var targets: [Target] = nativeOnly ? [] : [.wasm]
    if let platform = hostPlatform { targets.append(.arm64(platform)) }
    let file = temp.appendingPathComponent("Three.o")
    let host = temp.appendingPathComponent("ThreeHost.c")
    try nativeHost.write(to: host, atomically: true, encoding: .utf8)
    for target in targets {
        for optimize in [false, true] {
            let compiler = Compiler(configuration: .init(typeChecking: .fast, optimize: optimize))
            let artifact = try compiler.compile(sources: files, to: target)
            try Data(artifact.bytes).write(to: file)
            let output: String
            let flag: String
            switch target {
            case .wasm:
                flag = "wasm"
                if available("wasm-validate") { try run(["wasm-validate", file.path]) }
                output = try run(["node", "-e", wasmHost, file.path])
            case .arm64(let platform):
                flag = platform.flag
                try linkNative(["clang", "-O2", host.path, file.path, "-lm", "-o", binary.path])
                output = try run([binary.path])
            }
            if let driver, optimize {
                let cli = temp.appendingPathComponent("ThreeCLI.o")
                try run([driver, "--fast", "--target", flag, "-o", cli.path] + paths.map(\.path))
                guard try Data(contentsOf: cli) == Data(artifact.bytes) else { throw Failure("ThreeCore CLI differs") }
            }
            _ = try compareThree(output, "\(flag) optimize=\(optimize) bytes=\(artifact.bytes.count)", expected: expected)
        }
    }
}

// Run from the repository root, with Swift, Bazel and Node on PATH.
import Foundation

func check(_ args: String...) throws {
    FileHandle.standardOutput.write(Data(("+ " + args.joined(separator: " ") + "\n").utf8))
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = args
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 { exit(process.terminationStatus) }
}

try check("swift", "--version")
try check("swiftc", "--version")
try check("bazel", "--version")
try check("node", "--version")
let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
if path.split(separator: ":").contains(where: {
    FileManager.default.isExecutableFile(atPath: "\($0)/wasm-validate")
}) {
    try check("wasm-validate", "--version")
} else {
    print("Optional wasm-validate absent. Using Node for validation and execution.")
}

try check("swift", "test")
try check("swift", "test", "--package-path", "Reference")
try check("swift", "build")
try check(".build/debug/Benchmarks", "--driver", ".build/debug/swiftc", "--functions", "200", "--runs", "1")
// A long-lived Bazel server can inherit Foundation.Process descriptors on Linux.
// Batch mode keeps the CI command self-contained and builds non-test targets too.
try check("bazel", "--batch", "test", "//...", "--nobuild_tests_only", "--test_output=errors")
try check("bazel-bin/Benchmarks", "--driver", "bazel-bin/swiftc", "--functions", "200", "--runs", "1")

#if arch(arm64) && (os(Linux) || os(macOS))
// Compare only declared outputs. The action's parameter file necessarily
// changes, and the worker's phase metrics vary between invocations.
// A remote cache hit can leave intermediate outputs unmaterialized.
let workerOutputsFlag = "--remote_download_regex=.*Tests/Toolchain/(Measurements|Report)_native/.*"
struct WorkerManifest: Decodable {
    let compiler: String
    let module: String
    let profile: String
    let interfaces: [String]
}

func workerOutputs() -> [String: Data] {
    var outputs: [String: Data] = [:]
    for module in ["Measurements", "Report"] {
        let base = "bazel-bin/Tests/Toolchain/\(module)_native/\(module)"
        for suffix in ["o", "ftlsmodule", "swiftinterface", "json"] {
            let path = base + "." + suffix
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                if suffix == "json" {
                    let manifest = try JSONDecoder().decode(WorkerManifest.self, from: data)
                    let expected = module == "Measurements" ? "HostUnits.swiftinterface" : "Measurements.ftlsmodule"
                    let profile = module == "Measurements" ? "explicit" : "compatible"
                    guard manifest.profile == profile, manifest.compiler == "FTLS", manifest.module == module,
                          manifest.interfaces.map({ URL(fileURLWithPath: $0).lastPathComponent }) == [expected] else {
                        print("Expected \(module) to import only \(expected) in \(profile), found \(manifest.profile) with \(manifest.interfaces)")
                        exit(1)
                    }
                }
                outputs[path] = data
            } catch {
                print("Cannot read worker output \(path) for comparison. \(error)")
                exit(1)
            }
        }
    }
    return outputs
}

try check("bazel", "--batch", "test", "//Tests/Toolchain:ToolchainTests", "--//Toolchain:enabled", workerOutputsFlag,
          "--strategy=FTLSCompile=worker", "--nocache_test_results", "--test_output=errors")
let untimed = workerOutputs()
try check("bazel", "--batch", "test", "//Tests/Toolchain:ToolchainTests", "--//Toolchain:enabled", workerOutputsFlag,
          "--//Toolchain:timings", "--strategy=FTLSCompile=worker", "--nocache_test_results", "--test_output=errors")
for (path, bytes) in workerOutputs() where untimed[path] != bytes {
    print("Worker timing flag changed \(path)")
    exit(1)
}
print("Worker outputs match with timing disabled and enabled.")
#endif

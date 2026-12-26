// Run from the repository root, with Swift, Bazel and Node on PATH.
import Foundation

func check(_ args: String...) throws {
    print("+ " + args.joined(separator: " "))
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = args
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 { exit(process.terminationStatus) }
}

try check("swift", "test")
try check("swift", "build")
try check(".build/debug/Benchmarks", "--driver", ".build/debug/swiftc", "--functions", "200", "--runs", "1")
try check("bazel", "build", "//:FTLS", "//:swiftc", "//:Benchmarks")
try check("bazel", "test", "//...", "--test_output=errors")
try check("bazel-bin/Benchmarks", "--driver", "bazel-bin/swiftc", "--functions", "200", "--runs", "1")

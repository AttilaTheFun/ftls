// Run from the repository root. Build only stock controls in a new directory.
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3 else { fatalError("expected wasm32-unknown-wasip1 SDK directory and new output directory") }
let manager = FileManager.default
let root = manager.currentDirectoryPath
let tools = root + "/Tools/SDKProfile/"
let sdk = URL(fileURLWithPath: arguments[1]).path
let lib = sdk + "/swift.xctoolchain/usr/lib"
try manager.createDirectory(atPath: arguments[2], withIntermediateDirectories: false)
guard manager.changeCurrentDirectoryPath(arguments[2]) else { fatalError("cannot enter output directory") }

func run(_ args: [String]) throws {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    task.arguments = args
    try task.run()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { exit(1) }
}

let target = "wasm32-unknown-wasip1"
let swift = ["swiftc", "-j1", "-swift-version", "6", "-target", target, "-sdk", sdk + "/WASI.sdk",
             "-resource-dir", lib + "/swift_static", "-static-stdlib", "-Xcc", "-D_WASI_EMULATED_SIGNAL",
             "-module-cache-path", "modules", "-Osize", "-whole-module-optimization", "-parse-as-library"]
try run(swift + ["-emit-object", "-module-name", "Owner", root + "/Tests/FTLSTests/RetainedOwnerTests.swift",
                 "-o", "Owner.o"])
for file in ["Runtime", "Allocations"] {
    try run(["clang", "--target=" + target, "-std=c23", "-Oz", "-nostdlib", "-fno-builtin",
             "-DLEDGER_CAPACITY=1024", "-c", tools + file + ".c", "-o", file + ".o"])
}
let link = swift + ["-Xclang-linker", "-resource-dir=" + lib + "/clang", "-Xclang-linker", "-mexec-model=reactor",
                    "Runtime.o", "Owner.o"]
let common = ["-lwasi-emulated-signal", "--strip-all", "--no-export-dynamic", "--max-memory=33554432",
              "--wrap=getenv", "--export=seal", "--export=refusal", "--export=check"]
let hooks = ["malloc", "free", "calloc", "realloc", "aligned_alloc", "posix_memalign",
             "__libc_malloc", "__libc_free", "__libc_calloc", "swift_allocObject", "swift_bufferAllocate"]
let counters = ["liveBlocks", "liveObjects", "allocatedBlocks", "allocatedObjects", "markBaseline"]
let ledger = common + hooks.map { "--wrap=" + $0 } + counters.map { "--export=" + $0 }
try run(link + common.flatMap { ["-Xlinker", $0] } + ["-o", "Owner.wasm"])
try run(link + ledger.flatMap { ["-Xlinker", $0] } + ["Allocations.o", "-o", "Ledger.wasm"])
try run(["node", tools + "Retained.cjs"])

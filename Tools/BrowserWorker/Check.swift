// Run from the FTLS root with the matching Swift toolchain on PATH.
// Pass the directory containing swift-sdk.json in the wasm32 WASI SDK.
import Foundation

func run(_ arguments: [String], in directory: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.currentDirectoryURL = directory
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw Failure("\(arguments[0]) exited with status \(process.terminationStatus)")
    }
}

struct Failure: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

func checkWorker() throws {
    let files = FileManager.default
    let root = URL(fileURLWithPath: files.currentDirectoryPath, isDirectory: true)
    guard CommandLine.arguments.count == 2 else {
        throw Failure("usage: swift Tools/BrowserWorker/Check.swift /path/to/wasm32-unknown-wasip1")
    }
    let sdk = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let lib = sdk.appendingPathComponent("swift.xctoolchain/usr/lib")
    let test = root.appendingPathComponent("Tools/BrowserWorker")
    let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: work, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: work) }
    for file in ["worker.js", "test.cjs"] {
        try files.copyItem(at: test.appendingPathComponent(file), to: work.appendingPathComponent(file))
    }

    let swift = ["swiftc", "-j", "1", "-target", "wasm32-unknown-wasip1",
                 "-sdk", sdk.appendingPathComponent("WASI.sdk").path,
                 "-resource-dir", lib.appendingPathComponent("swift_static").path,
                 "-static-stdlib", "-Xcc", "-D_WASI_EMULATED_SIGNAL",
                 "-module-cache-path", work.appendingPathComponent("modules").path,
                 "-I", ".", "-parse-as-library", "-Onone"]
    for module in ["FTLSCore", "FTLS"] {
        let directory = root.appendingPathComponent("Sources/" + module)
        let sources = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }.map(\.path).sorted()
        let options = ["-whole-module-optimization", "-emit-module", "-module-name", module,
                       "-c", "-o", module + ".o"]
        try run(swift + options + sources, in: work)
    }
    let reactor = [
        "-enable-experimental-feature", "Extern",
        "-Xclang-linker", "-resource-dir=" + lib.appendingPathComponent("clang").path,
        "-Xclang-linker", "-mexec-model=reactor", "-Xlinker", "-lwasi-emulated-signal",
        "-Xlinker", "--export=ftls_alloc", "-Xlinker", "--export=ftls_compile",
        "-Xlinker", "-z", "-Xlinker", "stack-size=8388608",
        test.appendingPathComponent("Bridge.swift").path, "FTLSCore.o", "FTLS.o", "-o", "ftls.wasm",
    ]
    try run(swift + reactor, in: work)
    try run(["node", "test.cjs"], in: work)
}

do { try checkWorker() }
catch {
    FileHandle.standardError.write(Data("Worker check failed. \(error)\n".utf8))
    exit(1)
}

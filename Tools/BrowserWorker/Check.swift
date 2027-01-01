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
    let args = CommandLine.arguments
    let stage = args.count == 4 && args[2] == "--stage"
    guard args.count == 2 || stage else {
        throw Failure("usage: swift Tools/BrowserWorker/Check.swift /path/to/wasm32-unknown-wasip1 [--stage NEW_DIRECTORY]")
    }
    let destination = stage ? URL(fileURLWithPath: args[3], isDirectory: true) : nil
    if let destination, files.fileExists(atPath: destination.path) {
        throw Failure("choose a new staging directory")
    }
    let sdk = URL(fileURLWithPath: args[1], isDirectory: true)
    let lib = sdk.appendingPathComponent("swift.xctoolchain/usr/lib")
    let test = root.appendingPathComponent("Tools/BrowserWorker")
    let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: work, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: work) }
    for file in ["compiler.js", "worker.js", "live-view.js", "test.cjs", "Radius.swift", "Finish.swift", "FinishInputs.swift", "FinishChoice.swift", "verify-radius.cjs", "swatches.cjs"] {
        try files.copyItem(at: test.appendingPathComponent(file), to: work.appendingPathComponent(file))
    }
    // The example can also be built by SwiftPM. Leave its native build
    // products and any other local files out of the browser test.
    for path in ["Package.swift", "Sources/Paint/Count.swift", "Sources/PrintCount/main.swift",
                 "Sources/Paint/Resources/Palette/Dark/Ink.txt", "Sources/Paint/Resources/Palette/Light/Ink.txt",
                 "Sources/PrintCount/Resources/Caption.txt"] {
        let from = test.appendingPathComponent("Swatches/" + path)
        let to = work.appendingPathComponent("Swatches/" + path)
        try files.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: from, to: to)
    }

    let swift = ["swiftc", "-j", "1", "-target", "wasm32-unknown-wasip1",
                 "-sdk", sdk.appendingPathComponent("WASI.sdk").path,
                 "-resource-dir", lib.appendingPathComponent("swift_static").path,
                 "-static-stdlib", "-Xcc", "-D_WASI_EMULATED_SIGNAL",
                 "-module-cache-path", work.appendingPathComponent("modules").path,
                 "-I", ".", "-parse-as-library", stage ? "-Osize" : "-Onone"]
    func buildCompiler(_ options: [String], in output: URL) throws {
        for module in ["FTLSCore", "FTLS"] {
            let directory = root.appendingPathComponent("Sources/" + module)
            let sources = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }.map(\.path).sorted()
            let flags = ["-whole-module-optimization", "-emit-module", "-module-name", module,
                         "-c", "-o", module + ".o"]
            try run(options + flags + sources, in: output)
        }
    }
    try buildCompiler(swift, in: work)
    // A combined compile and link gives Bridge a randomly located
    // temporary object. Its path affects .swift_modhash even after stripping.
    try run(swift + ["-enable-experimental-feature", "Extern", "-module-name", "ftls",
                     "-c", test.appendingPathComponent("Bridge.swift").path, "-o", "Bridge.o"], in: work)
    let reactor = [
        "-Xclang-linker", "-resource-dir=" + lib.appendingPathComponent("clang").path,
        "-Xclang-linker", "-mexec-model=reactor", "-Xlinker", "-lwasi-emulated-signal",
        "-Xlinker", "--export=ftls_alloc", "-Xlinker", "--export=ftls_compile",
        "-Xlinker", "-z", "-Xlinker", "stack-size=8388608",
        "-Xlinker", "--max-memory=134217728",
        "Bridge.o", "FTLSCore.o", "FTLS.o", "-o", "ftls.wasm",
    ]
    let extra = stage ? ["-Xlinker", "--strip-all"] : []
    try run(swift + extra + reactor, in: work)
    #if os(Linux)
    let hostLink = ["-use-ld=bfd", "-Xlinker", "-z", "-Xlinker", "separate-code"]
    #else
    let hostLink: [String] = []
    #endif
    // Compile the same unmodified function with official Swift as an oracle.
    try run(["swiftc", "-j", "1", "Radius.swift", test.appendingPathComponent("Reference.swift").path,
             "-o", "reference"] + hostLink, in: work)
    // Keep the native FTLS objects separate from the WASI compiler. The
    // optional Shaker SDK comparison below reuses the native objects.
    let native = ["swiftc", "-parse-as-library", "-swift-version", "6", "-j", "1", "-I", "."]
    let host = work.appendingPathComponent("host")
    try files.createDirectory(at: host, withIntermediateDirectories: false)
    try buildCompiler(native, in: host)
    try run(native + [test.appendingPathComponent("NotebookReference.swift").path,
                      "FTLSCore.o", "FTLS.o", "-o", "notebook-reference"] + hostLink, in: host)
    try run(["host/notebook-reference", test.appendingPathComponent("Notebook").path], in: work)
    try files.copyItem(at: test.appendingPathComponent("notebook.cjs"), to: work.appendingPathComponent("notebook.cjs"))
    try run(["node", "test.cjs"], in: work)
    if let shaker = ProcessInfo.processInfo.environment["FTLS_SHAKER_ROOT"] {
        let source = URL(fileURLWithPath: shaker, isDirectory: true)
        let isomer = ProcessInfo.processInfo.environment["FTLS_ISOMER_ROOT"]
            ?? source.deletingLastPathComponent().appendingPathComponent("isomer").path
        try run(native + [test.appendingPathComponent("CheckSDK.swift").path,
                          "FTLSCore.o", "FTLS.o", "-o", "check-sdk"] + hostLink, in: host)
        try run(["host/check-sdk", source.path, URL(fileURLWithPath: isomer).path], in: work)
        // Optional oracle against the host's actual Swift modules. Nothing
        // from these modules is linked into the compiler or staged site.
        let sources = URL(fileURLWithPath: shaker, isDirectory: true).appendingPathComponent("Sources")
        var objects: [String] = []
        for module in ["ShakerGeometry", "ShakerMaterials", "ShakerScene", "Physics", "Destruction"] {
            let inputs = try files.contentsOfDirectory(at: sources.appendingPathComponent(module),
                                                       includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }.map(\.path).sorted()
            let output = module + ".o"
            try run(native + ["-whole-module-optimization", "-emit-module", "-module-name", module,
                              "-c", "-o", output] + inputs, in: work)
            objects.append(output)
        }
        try run(native + ["Finish.swift", "FinishInputs.swift", "FinishChoice.swift", test.appendingPathComponent("ModifierReference.swift").path,
                          "-o", "modifier-reference"] + objects + hostLink, in: work)
        try run(["./modifier-reference"], in: work)

        try run(native + [test.appendingPathComponent("NativeReference.swift").path,
                          "FTLSCore.o", "FTLS.o", "-o", "native-reference"] + hostLink, in: host)
        try run(["host/native-reference"], in: work)
    }
    if let destination {
        try files.createDirectory(at: destination, withIntermediateDirectories: false)
        for file in ["ftls.wasm", "worker.js", "compiler.js", "live-view.js"] {
            try files.copyItem(at: work.appendingPathComponent(file), to: destination.appendingPathComponent(file))
        }
    }
}

do { try checkWorker() }
catch {
    FileHandle.standardError.write(Data("Worker check failed. \(error)\n".utf8))
    exit(1)
}

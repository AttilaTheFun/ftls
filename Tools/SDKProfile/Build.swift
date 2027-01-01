// Run from the FTLS root. This is an offline stock control, never a
// compiler dependency. All input archives are local and selected by the host.
import Foundation

func stop(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(1)
}

let revision = "ddacb46de1261663fd4035785cbccd81aa079086"
let sdkHash = "889b89e160f46481feb08c51e62d373bd8610fded4ea6798c514edfb9f64cb3b"
let modules = ["ShakerGeometry", "ShakerMaterials", "ShakerScene", "Furniture"]
let fm = FileManager.default
let root = fm.currentDirectoryPath + "/Tools/SDKProfile"
let scene = CommandLine.arguments.last == "--scene"
let families = scene || CommandLine.arguments.last == "--families"
let callbacks = families || CommandLine.arguments.last == "--callbacks"
let owned = CommandLine.arguments.count == 5 && (callbacks || CommandLine.arguments.last == "--static")
guard CommandLine.arguments.count == 4 || owned else {
    stop("usage: swift Build.swift SHAKER_CHECKOUT SDK_ARCHIVE NEW_DIRECTORY [--static|--callbacks|--families|--scene]")
}
let paths = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0).standardizedFileURL.path }
let checkout = paths[0], archive = paths[1], work = paths[2]

@discardableResult
func run(_ args: [String], output: Bool = false) throws -> String {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    task.arguments = args
    let pipe = Pipe()
    if output { task.standardOutput = pipe }
    try task.run()
    let data = output ? pipe.fileHandleForReading.readDataToEndOfFile() : Data()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { stop("failed to run \(args[0])") }
    return String(decoding: data, as: UTF8.self)
}

guard try run(["sha256sum", archive], output: true).hasPrefix(sdkHash + " "),
      try run(["swiftc", "--version"], output: true).contains("swift-6.4.2-RELEASE"),
      try run(["wasm-ld", "--version"], output: true).contains("fb5f84d903a3b4e7aea15cd5666598a46f56c833")
else { stop("requires the pinned Swift 6.4.2, wasm-ld and Isomer SDK") }

try fm.createDirectory(atPath: work, withIntermediateDirectories: false)
guard fm.changeCurrentDirectoryPath(work) else { stop("cannot enter output directory") }
try run(["git", "-C", checkout, "archive", "--format=tar", "--output=\(work)/input.tar", revision]
        + modules.map { "Sources/" + $0 } + (scene ? ["studio/App/SceneScript.swift"] : []))
try run(["tar", "-xf", "input.tar"])
try run(["tar", "-xzf", archive, "--no-same-owner"])
let sdk = work + "/swift-6.4.2-RELEASE_wasm.artifactbundle/swift-6.4.2-RELEASE_wasm/wasm32-unknown-wasip1"
let lib = sdk + "/swift.xctoolchain/usr/lib"
let target = "wasm32-unknown-wasip1"
let compile = ["swiftc", "-j1", "-swift-version", "6", "-target", target, "-sdk", sdk + "/WASI.sdk",
               "-resource-dir", lib + "/swift_static", "-static-stdlib", "-Xcc", "-D_WASI_EMULATED_SIGNAL",
               "-module-cache-path", "cache", "-Osize", "-whole-module-optimization", "-I", "modules",
               "-parse-as-library"]
try fm.createDirectory(atPath: "modules", withIntermediateDirectories: false)
for name in modules {
    let dir = "Sources/\(name)/"
    let sources = try fm.contentsOfDirectory(atPath: dir).filter { $0.hasSuffix(".swift") }.sorted()
    try run(compile + ["-package-name", "Shaker", "-emit-module", "-emit-module-path",
                       "modules/\(name).swiftmodule", "-emit-object", "-module-name", name]
            + sources.map { dir + $0 } + ["-o", "modules/\(name).o"])
}
// Index the actual module visible to this one-import client. Retain the
// whole public graph even though only two declarations have ABI recipes.
try fm.createDirectory(atPath: "graphs", withIntermediateDirectories: false)
let inventory = families ? modules : (owned ? ["ShakerMaterials", "Furniture"] : [modules[0]])
for name in inventory {
    try run(["swift-symbolgraph-extract", "-target", target, "-sdk", sdk + "/WASI.sdk",
             "-resource-dir", lib + "/swift_static", "-Xcc", "-D_WASI_EMULATED_SIGNAL",
             "-module-cache-path", work + "/cache", "-I", work + "/modules",
             "-module-name", name, "-minimum-access-level", "public", "-output-dir", "graphs"])
}
try run(["clang", "--target=" + target, "-std=c23", "-Oz", "-nostdlib", "-ffunction-sections",
         "-fdata-sections", "-c", root + "/Runtime.c", "-o", "Runtime.o"])
let objects = modules.map { "modules/" + $0 + ".o" }
// Preserve the profile's public definitions, including exported metadata,
// witness tables and accessors. Exclude undefined and hidden symbols.
let listing = try run(["llvm-objdump", "-t"] + objects, output: true)
var names = Set<String>()
for line in listing.split(separator: "\n") {
    let words = line.split(whereSeparator: \.isWhitespace)
    guard words.count >= 6, words[1] == "g" || words[1] == "w",
          words[3] == "CODE" || words[3] == "DATA", words[5] != ".hidden" else { continue }
    guard words.count == 6 else { stop("ambiguous public symbol \(line)") }
    names.insert(String(words[5]))
}
guard !names.isEmpty else { stop("no SDK definitions") }
let common = ["-Xclang-linker", "-resource-dir=" + lib + "/clang", "-Xclang-linker", "-mexec-model=reactor"]
let options = ["-lwasi-emulated-signal", "--strip-all", "--no-export-dynamic", "--fatal-warnings",
               "--max-memory=33554432", "--wrap=getenv", "--export=seal", "--export=refusal"]
func link(_ inputs: [String], _ flags: [String], _ name: String, keepNames: Bool = false) throws {
    let strip = options.map { keepNames && $0 == "--strip-all" ? "--strip-debug" : $0 }
    let args = (strip + flags).flatMap { ["-Xlinker", $0] }
    try run(compile + common + args + ["Runtime.o"] + inputs + ["-o", name])
}
let exports = ["--export-memory", "--export-table", "--growable-table", "--export=malloc", "--export=free"]
    + names.sorted().map { "--export=" + $0 }
if owned {
    // Only this reviewed local document supplies identifiers for generation.
    struct Recipe: Decodable {
        struct Value: Decodable { let type, copy, take, destroy: String }
        let module: String
        let owned: Value
    }
    let recipe = try JSONDecoder().decode(Recipe.self, from: Data(contentsOf: URL(fileURLWithPath: root + "/Static.json")))
    let value = recipe.owned
    let operations = [value.copy, value.take, value.destroy]
    for name in operations + [recipe.module, value.type] {
        guard name.wholeMatch(of: #/[A-Za-z_][A-Za-z_0-9]*/#) != nil else { stop("invalid identifier") }
    }
    let source = """
        import \(recipe.module)
        private typealias T = \(recipe.module).\(value.type)

        @_cdecl("\(value.copy)")
        public func initializeCopy(_ dst: UnsafeMutableRawPointer, _ src: UnsafeRawPointer) {
            dst.initializeMemory(as: T.self, repeating: src.assumingMemoryBound(to: T.self).pointee, count: 1)
        }
        @_cdecl("\(value.take)")
        public func initializeTake(_ dst: UnsafeMutableRawPointer, _ src: UnsafeMutableRawPointer) {
            dst.moveInitializeMemory(as: T.self, from: src.assumingMemoryBound(to: T.self), count: 1)
        }
        @_cdecl("\(value.destroy)")
        public func destroy(_ address: UnsafeMutableRawPointer) {
            address.assumingMemoryBound(to: T.self).deinitialize(count: 1)
        }
        @_cdecl("valueInfo")
        public func valueInfo(_ i: Int32) -> Int {
            switch i {
            case 0: return MemoryLayout<T>.size
            case 1: return MemoryLayout<T>.stride
            case 2: return MemoryLayout<T>.alignment
            default: return unsafeBitCast(T.self, to: Int.self)
            }
        }
        """
    try source.write(toFile: "Operations.swift", atomically: true, encoding: .utf8)
    let observer = root + "/Samples/Inspect.swift"
    var provider = objects + ["Operations.o"]
    var sources = ["Operations.swift", observer]
    var helpers = ["valueInfo", "inspect", "prepareInput"]
    if families {
        let generator = root + "/Generate/"
        try run(["swiftc", "-swift-version", "6", "-j1", "-use-ld=lld",
                 root + "/../../Sources/FTLS/SDKProfileFamilies.swift",
                 generator + "main.swift", "-o", "generate"])
        try run(["./generate", generator + "Graph.sha256"])
        struct Exports: Decodable {
            struct Entry: Decodable { let symbol: String }
            let entries: [Entry]
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: "families.json"))
        let generated = try JSONDecoder().decode(Exports.self, from: data)
        try run(compile + ["-D", "STOCK", "-emit-object", "-module-name", "Oracle",
            root + "/Samples/ImportedSpruce.swift", observer, "-o", "ImportedSpruce.o"])
        try link(["ImportedSpruce.o"] + objects, ["--export=control"], "ImportedSpruce.stock.wasm")
        helpers.append("family_value")
        helpers += generated.entries.map(\.symbol)
        for module in modules + ["Value"] {
            let name = module + "Bindings"
            try run(compile + ["-emit-object", "-module-name", name, name + ".swift", "-o", name + ".o"])
            provider.append(name + ".o")
        }
    }
    if scene {
        // Evaluate just the pinned Swift literal. Keep the app's exact bytes
        // in this temporary directory for both compilers.
        let lines = try String(contentsOfFile: "studio/App/SceneScript.swift", encoding: .utf8)
            .components(separatedBy: "\n")
        guard lines.count >= 22, lines[7] == "enum ScriptExample {",
              lines[20] == "        \"\"\"" else { stop("review Studio source") }
        let extractor = lines[7...20].joined(separator: "\n") + "\n}\nprint(ScriptExample.source, terminator: \"\")"
        try extractor.write(toFile: "Extract.swift", atomically: true, encoding: .utf8)
        let source = try run(["swift", "Extract.swift"], output: true)
        let edit = source.replacingOccurrences(of: "0.42", with: "0.74")
        guard source != edit else { stop("missing position edit") }
        let observer = root + "/Samples/SceneProbe.swift"
        sources.append(observer)
        helpers += ["family_string", "sceneJSON"]
        for (name, text) in [("Original", source), ("Moved", edit)] {
            let file = name + ".swift"
            try text.write(toFile: file, atomically: true, encoding: .utf8)
            if name == "Original" {
                let hash = try run(["sha256sum", file], output: true)
                guard hash.hasPrefix("7c13c20518fa8b82b68c0e87af22268502b84462a9ab59883a5f3425f6fdcba4 ")
                else { stop("unexpected Studio source") }
            }
            try run(compile + ["-D", "SCENE_CONTROL", "-emit-object", "-module-name", "SceneOracle",
                file, observer, "-o", name + ".o"])
            try link([name + ".o"] + objects, ["--export=sceneJSON", "--export=malloc"], name + ".stock.wasm")
        }
    }
    if callbacks {
        let probe = root + "/Samples/CallbackProbe.swift"
        let adapter = root + "/Samples/CallbackAdapter.swift"
        try run(compile + ["-emit-module", "-emit-module-path", "modules/CallbackProbe.swiftmodule",
            "-emit-object", "-module-name", "CallbackProbe", probe, "-o", "CallbackProbe.o"])
        try run(["swift-symbolgraph-extract", "-target", target, "-sdk", sdk + "/WASI.sdk",
                 "-resource-dir", lib + "/swift_static", "-Xcc", "-D_WASI_EMULATED_SIGNAL",
                 "-module-cache-path", work + "/cache", "-I", work + "/modules",
                 "-module-name", "CallbackProbe", "-minimum-access-level", "public", "-output-dir", "graphs"])
        let audit = compile + ["-module-name", "ValueOperations", adapter, observer]
        try run(audit + ["-emit-silgen", "-o", "Callbacks.sil"])
        try run(audit + ["-S", "-o", "Callbacks.s"])
        guard try String(contentsOfFile: "Callbacks.sil", encoding: .utf8)
                .contains("@noescape @callee_guaranteed () -> @owned Array<Node>"),
              try String(contentsOfFile: "Callbacks.s", encoding: .utf8)
                .contains("call_indirect\t __indirect_function_table, (i32, i32) -> ()")
        else { stop("review callback lowering") }
        sources.append(adapter)
        provider.append("CallbackProbe.o")
        helpers += ["probe_zero", "probe_once", "probe_twice", "probe_leaf", "probe_read",
                    "probe_drop", "probe_stride"]
        try run(compile + ["-D", "CALLBACK_CONTROL", "-emit-object", "-module-name", "CallbackOracle",
            root + "/Samples/CallbackStock.swift", observer, "-o", "CallbackStock.o"])
        try link(["CallbackStock.o", "CallbackProbe.o"] + objects.prefix(3),
                 ["--export=control"], "Callbacks.stock.wasm")
    }
    try run(compile + ["-emit-object", "-module-name", "ValueOperations"] + sources + ["-o", "Operations.o"])
    let flags = exports + (operations + helpers).map { "--export=" + $0 }
    try link(provider, flags, "build.wasm")
    try run(["clang", "--target=" + target, "-std=c23", "-Oz", "-nostdlib",
             "-c", root + "/Once.c", "-o", "Once.o"])
    try link(provider + ["Once.o"], flags + ["--wrap=swift_once", "--export=watch",
             "--export=observed", "--export=initialized"], "counted.wasm")

    // Keep the symbol names only on the test image for the final call audit.
    try run(["clang", "--target=" + target, "-std=c23", "-Oz", "-nostdlib", "-fno-builtin",
             "-c", root + "/Allocations.c", "-o", "Allocations.o"])
    let hooks = ["malloc", "free", "calloc", "realloc", "aligned_alloc", "posix_memalign",
                 "__libc_malloc", "__libc_free", "__libc_calloc", "swift_allocObject", "swift_bufferAllocate"]
    let counters = ["liveBlocks", "liveObjects", "allocatedBlocks", "allocatedObjects", "markBaseline"]
    let ledger = flags.filter { $0 != "--export=malloc" && $0 != "--export=free" }
        + hooks.flatMap { ["--wrap=" + $0, "--export=__wrap_" + $0] }
        + counters.map { "--export=" + $0 }
    try link(provider + ["Allocations.o"], ledger, "ledger.wasm", keepNames: true)
    for name in ["Walnut", "Oak", "Layer", "EditedLayer", "Coat"] {
        let object = name + ".o"
        let selection = name == "Coat" ? ["-D", "COAT"] :
            name.hasSuffix("Layer") ? ["-D", "LITERAL"] : []
        try run(compile + selection + ["-D", "STOCK", "-emit-object", "-module-name", "Oracle",
            root + "/Samples/\(name).swift", observer, "-o", object])
        try link([object] + objects.prefix(2), ["--export=control"], name + ".stock.wasm")
    }
} else {
    try link(objects, exports, "build.wasm")
    for name in ["Initial", "Edited", "Raw"] {
        // A single compile-and-link command uses a random temporary object
        // path, which changes Swift's 16-byte module hash.
        let object = name + ".o"
        let defines = name == "Raw" ? ["-D", "RAW"] : []
        let files = [root + "/Samples/\(name).swift", root + "/Samples/Oracle.swift"]
        try run(compile + defines + ["-emit-object", "-module-name", "Oracle"] + files + ["-o", object])
        try link([object, objects[0]], ["--export=control"], name + ".stock.wasm")
    }
}
try run(["sha256sum", "build.wasm"])

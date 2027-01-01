import Foundation
import FTLS

/// Check one ordinary two-product directory. The host owns the inventory,
/// reads each authorized file and keeps copies beside the Wasm image.
func verifyCopiedProducts(_ root: URL, _ temporary: URL) throws {
    typealias Session = WasmPackageSession
    let directory = root.appendingPathComponent("Tools/BrowserWorker/Swatches")
    func read(_ path: String) throws -> [UInt8] {
        Array(try Data(contentsOf: directory.appendingPathComponent(path)))
    }
    func source(_ path: String) throws -> SourceFile {
        guard let text = try String(validating: read(path), as: UTF8.self) else { throw Failure("invalid UTF-8") }
        return .init(name: path, source: text)
    }
    let paths = ["Sources/Paint/Count.swift", "Sources/PrintCount/main.swift"]
    let assets = ["Sources/PrintCount/Resources/Caption.txt",
                  "Sources/Paint/Resources/Palette/Light/Ink.txt",
                  "Sources/Paint/Resources/Palette/Dark/Ink.txt"]
    let package = try Session.Manifest(source("Package.swift"), paths: paths, resourcePaths: assets)
    let toolchain = try Session.ToolchainDigests(compiler: .init(repeating: 1, count: 32),
                                                 runtime: .init(repeating: 2, count: 32))
    func build(_ name: String, _ kind: Session.Product.Kind,
               cache: Session.DependencyCache? = nil, edit: String? = nil) throws -> Session.Build {
        let selection = try package.selection(package: "swatches", product: name, kind: kind)
        let files = try selection.targets.flatMap(\.paths).map(source)
        let inputs = try selection.resources.map { copy in
            var bytes = try read(copy.path)
            if edit == copy.destination { bytes.append(0) }
            return Session.ResourceInput(target: copy.target, path: copy.path, bytes: bytes)
        }
        let flags = Configuration(typeChecking: .explicit, wasmFuel: 1_000_000, wasmFuelPerCall: kind == .library)
        var warm = try selection.makeSession(sources: files, resources: inputs.reversed(), configuration: flags,
                                             toolchain: toolchain, reusing: cache)
        var cold = try selection.makeSession(sources: files, resources: inputs, configuration: flags)
        let result = try warm.compile()
        let fresh = try cold.compile()
        guard result.bytes == fresh.bytes, result.resources == fresh.resources,
              result.resources.map(\.copy) == selection.resources,
              result.resources.map(\.bytes) == inputs.map(\.bytes) else {
            throw Failure("stale bundle or Wasm image")
        }
        return result
    }
    // The library and command have different fuel and link settings.
    let library = try build("SwatchKit", .library)
    let command = try build("Report", .command, cache: library.dependencies)
    let caption = try build("Report", .command, cache: command.dependencies, edit: "Caption.txt")
    let ink = try build("Report", .command, cache: command.dependencies, edit: "Palette/Dark/Ink.txt")
    let restored = try build("Report", .command, cache: ink.dependencies)
    guard library.resources.map(\.copy.destination) == ["Palette/Dark/Ink.txt", "Palette/Light/Ink.txt"],
          command.resources.map(\.copy.destination) == ["Palette/Dark/Ink.txt", "Palette/Light/Ink.txt", "Caption.txt"],
          command.reusedDependencies.isEmpty, caption.reusedDependencies == ["Paint"], ink.reusedDependencies.isEmpty,
          restored.reusedDependencies.isEmpty, restored.resources == command.resources,
          command.resources != ink.resources, command.resources != caption.resources,
          [caption, ink, restored].allSatisfy({ $0.bytes == command.bytes }) else {
        throw Failure("wrong product closure, copies or library reuse")
    }
    let commandPath = temporary.appendingPathComponent("Report.wasm")
    let libraryPath = temporary.appendingPathComponent("SwatchKit.wasm")
    try Data(library.bytes).write(to: libraryPath)
    try Data(command.bytes).write(to: commandPath)
    let check = """
    const fs = require("node:fs"), assert = require("node:assert/strict");
    const load = i => new WebAssembly.Module(fs.readFileSync(process.argv[i]));
    const lib = load(1), app = load(2);
    assert.deepEqual(WebAssembly.Module.imports(lib), []);
    assert.deepEqual(WebAssembly.Module.imports(app).map(x=>x.name), ["fd_write"]);
    const {count} = new WebAssembly.Instance(lib).exports;
    assert.equal(count(7),29); assert.equal(count(0),1);
    const stdout = [];
    const write = (fd,ptr,n,result) => {
        assert.equal(fd,1); assert.equal(n,1);
        const v = new DataView(memory.buffer);
        const start = v.getUint32(ptr,true), size = v.getUint32(ptr+4,true);
        stdout.push(...new Uint8Array(memory.buffer,start,size));
        v.setUint32(result,size,true);
        return 0;
    };
    const {memory,_start} = new WebAssembly.Instance(app,{wasi_snapshot_preview1:{fd_write:write}}).exports;
    _start();
    assert.deepEqual(Buffer.from(stdout),Buffer.from("Swatches\\n29\\n1\\n"));
    """
    try run(["node", "-e", check, libraryPath.path, commandPath.path])
    print("SwatchKit and Report ran with target-scoped copies, edits and restoration")
}

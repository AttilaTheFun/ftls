import ArgumentParser
import Foundation
@_spi(Driver) import FTLS

// The build system supplies the selected actions. Paths in this document
// never authorize a read. Read only explicit command-line inputs, comparing
// all source bytes again on each request, even across worker sandboxes.
private struct StockInput: Equatable {
    struct Projection: Decodable, Equatable {
        let consumer: StockModuleGraph.Action
        let producers: [StockModuleGraph.Action]
    }
    let projection: Projection
    let files: [SourceFile]

    static func == (a: Self, b: Self) -> Bool {
        a.projection == b.projection && a.files.count == b.files.count &&
            zip(a.files, b.files).allSatisfy {
                $0.name.utf8.elementsEqual($1.name.utf8) && $0.source.utf8.elementsEqual($1.source.utf8)
            }
    }

    var graph: StockModuleGraph {
        StockModuleGraph(consumer: projection.consumer, producers: projection.producers, files: files)
    }

    init?(_ action: NativeAction, _ plan: OutputPlan, sources: [String], bytes: inout Int) throws {
        guard let path = action.stockGraph else {
            guard action.stockInputs.isEmpty else { throw ValidationError("stock inputs require a graph") }
            return nil
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        bytes += data.count
        let shape = try JSONDecoder().decode(Projection.self, from: data)
        let required = shape.producers.flatMap { $0.inputs + [$0.artifact] }
        guard action.runtime, !action.views, !action.enumBodies, action.mixedImports.isEmpty,
              shape.consumer.artifact == plan.interface, shape.consumer.module == plan.module,
              shape.consumer.inputs == sources, action.stockInputs.count == required.count,
              Set(action.stockInputs) == Set(required),
              Set((action.stockInputs + sources).map(canonical)).count == required.count + sources.count else {
            throw ValidationError("stock graph must describe exactly the selected action and its explicit inputs")
        }
        projection = shape
        var loaded = [SourceFile]()
        for input in sources + action.stockInputs {
            if input.hasSuffix(".swiftmodule") {
                guard FileManager.default.isReadableFile(atPath: input) else {
                    throw ValidationError("missing stock module output \(input)")
                }
                continue
            }
            guard input.hasSuffix(".swift") else { throw ValidationError("unexpected stock input \(input)") }
            let source = try String(contentsOfFile: input, encoding: .utf8)
            bytes += source.utf8.count
            loaded.append(.init(name: input, source: source))
        }
        files = loaded
    }
}

private struct ModuleKey: Equatable {
    let name: String
    let swiftVersion: String
    let platform: ARM64Platform
    let sources: [String]
    let imports: [ModuleInterface]
    let stock: StockInput?
    let optimize: Bool
    let profile: FTLS.Configuration.TypeChecking
    let inferenceLimit: Int
    let views: Bool
    let runtime: Bool
    let enumBodies: Bool
    let defines: Set<String>
}

private final class Build {
    let key: ModuleKey
    var session: CompilationSession

    init(_ key: ModuleKey) {
        self.key = key
        let config = FTLS.Configuration(typeChecking: key.profile, optimize: key.optimize,
                                        inferenceLimit: key.inferenceLimit)
        let module = NativeModule(key.name, dependencies: key.imports, runtime: key.runtime, enumBodies: key.enumBodies,
                                  swiftVersion: Int(key.swiftVersion) ?? 0, stockGraph: key.stock?.graph)
        let compiler = key.views ? Compiler.staticViews(module: key.name, platform: key.platform, configuration: config)
                                 : Compiler(configuration: config, module: module)
        var modules = Set(key.imports.map(\.name))
        if let stock = key.stock { modules.formUnion(stock.projection.producers.map(\.module)) }
        modules.insert("Foundation")
        if key.platform == .linux { modules.insert("Synchronization") }
        if key.views { modules.insert("SwiftUI") }
        let parser = ConditionalParser(compiler.parser, os: key.platform == .linux ? "Linux" : "macOS",
                                       architecture: "arm64", modules: modules, defines: key.defines)
        session = Compiler(configuration: config, parser: parser, module: compiler.module).makeSession()
    }
}

private struct Manifest: Encodable {
    struct Input: Encodable {
        let path: String
        let lines: Int
        let symbols: [String]
        let declarations: [String]
        let object: String?
    }
    let compiler = "FTLS"
    let module: String
    let platform: ARM64Platform
    let profile: String
    let optimized: Bool
    let defines: [String]
    let interfaces: [String]
    let mixedImports: [String]?
    let sources: [Input]
}

/// A singleplex worker can receive interleaved modules. The key includes ordered source names
/// and decoded interface contents. Always reload the sandbox's files, even
/// when Bazel supplies no digest or gives two inputs identical timestamps.
final class NativeWorker {
    // Most recently used last. Cap raw input bytes as a proxy for tree
    // size. A large module retains the original single-session behavior.
    private var recent: [(build: Build, bytes: Int)] = []

    private func remember(_ build: Build, bytes: Int) {
        let limit = 2 * 1024 * 1024
        var total = recent.reduce(bytes) { $0 + $1.bytes }
        while !recent.isEmpty && (recent.count >= 8 || total > limit) {
            total -= recent.removeFirst().bytes
        }
        recent.append((build, bytes))
    }

    func compile(_ action: NativeAction) throws -> String {
        let paths = try action.sources()
        let interfaces = try action.interfaces()
        let plan = try OutputPlan(action, sources: paths, interfaces: interfaces)
        let target = try action.platform()
        var inputBytes = 0
        var dependencies = try interfaces.map { path -> ModuleInterface in
            if path.hasSuffix(".swiftinterface") {
                let input = SourceFile(name: path, source: try String(contentsOfFile: path, encoding: .utf8))
                inputBytes += input.source.utf8.count
                return try ModuleInterface(swiftInterface: input, platform: target)
            }
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            inputBytes += data.count
            return try JSONDecoder().decode(ModuleInterface.self, from: data)
        }
        if !action.mixedImports.isEmpty {
            // Mixed builds also type-check all originals in the official
            // module action. No declarations are inferred from a name.
            guard target == .linux, action.runtime, action.manifest != nil,
                  action.object, !action.enumBodies, !action.views else {
                throw ValidationError("mixed imports require a Linux runtime object and manifest")
            }
            var names = Set(dependencies.map(\.name))
            for name in action.mixedImports {
                guard name != plan.module, names.insert(name).inserted else {
                    throw ValidationError("conflicting mixed import '\(name)'")
                }
                let dependency = ModuleInterface(name: name, platform: target, exports: [])
                dependencies.append(dependency)
            }
        }
        guard !action.views || (dependencies.isEmpty && !action.runtime && !action.enumBodies) else {
            throw ValidationError("view body builds accept only the built-in view runtime interface")
        }
        let stock = try StockInput(action, plan, sources: paths, bytes: &inputBytes)
        let key = ModuleKey(name: plan.module, swiftVersion: action.swiftVersion ?? "6", platform: target, sources: paths,
                            imports: dependencies, stock: stock, optimize: !action.unoptimized, profile: action.checking.profile,
                            inferenceLimit: action.checking.inferenceLimit ?? 256, views: action.views, runtime: action.runtime, enumBodies: action.enumBodies,
                            defines: Set(action.defines))
        let build: Build
        // Check out before mutating. A failed request must never leave
        // a partially updated session available to a subsequent request.
        if action.incremental, let slot = recent.lastIndex(where: { $0.build.key == key }) {
            build = recent.remove(at: slot).build
        } else {
            build = Build(key)
        }
        var counts: [Int] = []
        for (index, path) in paths.enumerated() {
            let source: String
            if let stock { source = stock.files[index].source }
            else {
                source = try String(contentsOfFile: path, encoding: .utf8)
                inputBytes += source.utf8.count
            }
            if action.manifest != nil {
                let lf = source.utf8.count(where: { $0 == 10 })
                counts.append(lf + (source.isEmpty || source.utf8.last == 10 ? 0 : 1))
            }
            build.session.update(SourceFile(name: path, source: source))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func write(_ data: Data, _ path: String) throws {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        let check: TypeCheckResult?
        let metrics: Metrics
        if action.typecheck {
            let result = try build.session.typeCheck(for: .arm64(key.platform))
            metrics = result.metrics
            check = result
        } else {
            check = nil
            let product = try build.session.compile(to: .arm64(key.platform))
            guard let api = build.session.moduleInterface else { throw ValidationError("no native interface") }
            if let path = plan.object { try write(Data(product.bytes), path) }
            if !plan.objects.isEmpty {
                try build.session.emitObjects { name, bytes in
                    guard let path = plan.objects[name] else { throw ValidationError("missing output for \(name)") }
                    try write(Data(bytes), path)
                }
            }
            if let path = plan.interface { try write(encoder.encode(api), path) }
            if let path = action.declarations { try write(Data(api.swiftDeclarations().utf8), path) }
            if let path = action.textual {
                let triple = key.platform == .linux ? "aarch64-unknown-linux-gnu" : "arm64-apple-macosx14.0"
                let header = """
                    // swift-interface-format-version: 1.0
                    // swift-compiler-version: FTLS
                    // swift-module-flags: -target \(triple) -swift-version \(key.swiftVersion) -module-name \(key.name)
                    import Swift

                    """
                try write(Data((header + api.swiftDeclarations()).utf8), path)
            }
            metrics = product.metrics
        }
        if let path = action.manifest {
            let definitions = try check?.symbols ?? build.session.definitions()
            let names = try check?.declarationNames ?? build.session.declarationNames()
            let inputs = paths.indices.map { i in
                Manifest.Input(path: paths[i], lines: counts[i], symbols: definitions[i], declarations: names[i],
                               object: plan.objects[paths[i]] ?? plan.object)
            }
            let report = Manifest(module: key.name, platform: key.platform, profile: key.views ? "staticViews" : key.profile.rawValue,
                                  optimized: key.optimize, defines: key.defines.sorted(), interfaces: interfaces,
                                  mixedImports: action.mixedImports.isEmpty ? nil : action.mixedImports, sources: inputs)
            try write(encoder.encode(report), path)
        }
        if !plan.dependencies.isEmpty {
            let stockInputs = action.stockInputs + [action.stockGraph].compactMap { $0 }
            let inputs = try (paths + interfaces + action.fileLists + stockInputs).map(makePath).joined(separator: " ")
            for (primary, path) in plan.dependencies {
                let outputs = primary.isEmpty ? [plan.object, plan.interface].compactMap { $0 } +
                    paths.compactMap { plan.objects[$0] } : [plan.objects[primary]!]
                let targets = try outputs.map(makePath).joined(separator: " ")
                try write(Data("\(targets): \(inputs)\n".utf8), path)
            }
        }
        // Keep the metrics stream valid JSON and skip notes on typecheck-only requests.
        let notes = action.typecheck || action.timings ? "" : build.session.entryPointNotes.map {
            "\($0.file):\($0.line):\($0.column): note: \($0.message)\n"
        }.joined()
        if action.incremental { remember(build, bytes: inputBytes) }
        guard action.timings else { return notes }
        return String(decoding: try encoder.encode(metrics), as: UTF8.self) + "\n"
    }

    private func makePath(_ path: String) throws -> String {
        guard !path.contains(where: \.isNewline) else {
            throw ValidationError("newline in make dependency path")
        }
        var result = ""
        for character in path {
            if " \t#:\\".contains(character) { result.append("\\") }
            if character == "$" { result.append("$") }
            result.append(character)
        }
        return result
    }

    private struct Request: Decodable {
        let requestId: Int?
        let arguments: [String]?
        let cancel: Bool?
    }

    private struct Reply: Encodable {
        let requestId: Int
        let exitCode: Int
        let output: String
    }

    // Only cache the pure parse step. Expand response files before
    // lookup, then rebuild the output plan and reload all inputs. Compare
    // path spellings byte-for-byte even on normalizing file systems.
    private var actions: [(args: [String], action: NativeAction)] = []

    private func parse(_ args: [String]) throws -> NativeAction {
        guard args.count <= 1024, args.reduce(0, { $0 + $1.utf8.count }) <= 65536 else {
            return try NativeAction.parse(args)
        }
        if let index = actions.lastIndex(where: { entry in
            entry.args.elementsEqual(args) { $0.utf8.elementsEqual($1.utf8) }
        }) {
            let hit = actions.remove(at: index)
            actions.append(hit)
            return hit.action
        }
        let action = try NativeAction.parse(args)
        if actions.count == 16 { actions.removeFirst() }
        actions.append((args, action))
        return action
    }

    func serve() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        while let line = readLine() {
            var id = 0
            let reply: Reply
            do {
                let request = try decoder.decode(Request.self, from: Data(line.utf8))
                if request.cancel == true { continue }  // Only completed requests can be cancelled.
                id = request.requestId ?? 0
                let args = try ResponseFiles.expand(request.arguments ?? [])
                let action = try parse(args)
                let output = try compile(action)
                reply = Reply(requestId: id, exitCode: 0, output: output)
            } catch {
                reply = Reply(requestId: id, exitCode: 1, output: Self.diagnostic(error))
            }
            FileHandle.standardOutput.write(try encoder.encode(reply) + Data([10]))
        }
    }

    static func diagnostic(_ error: Error) -> String {
        if let issue = error as? CompilerDiagnostic { return issue.description + "\n" }
        return NativeAction.message(for: error) + "\n"
    }
}

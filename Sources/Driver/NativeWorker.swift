import ArgumentParser
import Foundation
import FTLS

private struct ModuleKey: Equatable {
    let name: String
    let platform: ARM64Platform
    let sources: [String]
    let imports: [ModuleInterface]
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
        let module = NativeModule(key.name, dependencies: key.imports, runtime: key.runtime, enumBodies: key.enumBodies)
        let compiler = key.views ? Compiler.staticViews(module: key.name, platform: key.platform, configuration: config)
                                 : Compiler(configuration: config, module: module)
        var modules = Set(key.imports.map(\.name))
        modules.insert("Foundation")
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
        let object: String?
    }
    let compiler = "FTLS"
    let module: String
    let platform: ARM64Platform
    let profile: String
    let optimized: Bool
    let defines: [String]
    let interfaces: [String]
    let sources: [Input]
}

/// One module per singleplex worker. The key includes ordered source names
/// and decoded interface contents. Always reload the sandbox's files, even
/// when Bazel supplies no digest or gives two inputs identical timestamps.
final class NativeWorker {
    private var active: Build?

    func compile(_ action: NativeAction) throws -> String {
        let paths = try action.sources()
        let interfaces = try action.interfaces()
        let plan = try OutputPlan(action, sources: paths, interfaces: interfaces)
        let target = try action.platform()
        let dependencies = try interfaces.map { path -> ModuleInterface in
            if path.hasSuffix(".swiftinterface") {
                let input = SourceFile(name: path, source: try String(contentsOfFile: path, encoding: .utf8))
                return try ModuleInterface(swiftInterface: input, platform: target)
            }
            return try JSONDecoder().decode(ModuleInterface.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        }
        guard !action.views || (dependencies.isEmpty && !action.runtime && !action.enumBodies) else {
            throw ValidationError("view body builds accept only the built-in view runtime interface")
        }
        let key = ModuleKey(name: plan.module, platform: target, sources: paths,
                            imports: dependencies, optimize: !action.unoptimized, profile: action.checking.profile,
                            inferenceLimit: action.checking.inferenceLimit ?? 256, views: action.views, runtime: action.runtime, enumBodies: action.enumBodies,
                            defines: Set(action.defines))
        let build: Build
        if action.incremental, let previous = active, previous.key == key { build = previous }
        else { build = Build(key) }
        active = action.incremental ? build : nil
        var counts: [Int] = []
        for path in paths {
            let source = try String(contentsOfFile: path, encoding: .utf8)
            if action.manifest != nil {
                let lf = source.utf8.count(where: { $0 == 10 })
                counts.append(lf + (source.isEmpty || source.utf8.last == 10 ? 0 : 1))
            }
            build.session.update(SourceFile(name: path, source: source))
        }
        let product = try build.session.compile(to: .arm64(key.platform))
        guard let api = build.session.moduleInterface else { throw ValidationError("no native interface") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        func write(_ data: Data, _ path: String) throws {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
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
                // swift-module-flags: -target \(triple) -swift-version 6 -module-name \(key.name)
                import Swift

                """
            try write(Data((header + api.swiftDeclarations()).utf8), path)
        }
        if let path = action.manifest {
            let definitions = try build.session.definitions()
            let inputs = paths.indices.map { i in
                Manifest.Input(path: paths[i], lines: counts[i], symbols: definitions[i],
                               object: plan.objects[paths[i]] ?? plan.object)
            }
            let report = Manifest(module: key.name, platform: key.platform, profile: key.views ? "staticViews" : key.profile.rawValue,
                                  optimized: key.optimize, defines: key.defines.sorted(), interfaces: interfaces, sources: inputs)
            try write(encoder.encode(report), path)
        }
        if !plan.dependencies.isEmpty {
            let inputs = try (paths + interfaces + action.fileLists).map(makePath).joined(separator: " ")
            for (primary, path) in plan.dependencies {
                let outputs = primary.isEmpty ? [plan.object, plan.interface].compactMap { $0 } +
                    paths.compactMap { plan.objects[$0] } : [plan.objects[primary]!]
                let targets = try outputs.map(makePath).joined(separator: " ")
                try write(Data("\(targets): \(inputs)\n".utf8), path)
            }
        }
        guard action.timings else { return "" }
        return String(decoding: try encoder.encode(product.metrics), as: UTF8.self) + "\n"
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
                let action = try NativeAction.parse(args)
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

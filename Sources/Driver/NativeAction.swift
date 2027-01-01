import ArgumentParser
import Foundation
import FTLS

/// The Swift driver surface for a native module. Unsupported outputs
/// (including binary swiftmodules and swiftdeps) are diagnosed.
struct NativeAction: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "swiftc",
        abstract: "Emit ARM64 objects and a scalar module interface from Swift sources.")

    @Option(name: .customLong("module-name", withSingleDash: true)) var module: String?
    @Option(name: .customLong("target", withSingleDash: true)) var triple: String?
    @Option(name: .customShort("o")) var output: String?
    @Option(name: .customLong("output-file-map", withSingleDash: true)) var outputMap: String?
    @Option(name: .customLong("filelist", withSingleDash: true)) var fileLists: [String] = []
    @Option(name: .customShort("D", allowingJoined: true)) var defines: [String] = []
    @Option(name: .customShort("I", allowingJoined: true)) var searchPaths: [String] = []
    @Option(name: .customLong("ftls-mixed-import")) var mixedImports: [String] = []
    @Option(name: .customLong("ftls-import")) var imports: [String] = []
    @Option(name: .customLong("ftls-stock-graph")) var stockGraph: String?
    @Option(name: .customLong("ftls-stock-input")) var stockInputs: [String] = []
    @Option(name: .customLong("emit-module-path", withSingleDash: true)) var interface: String?
    @Option(name: .customLong("emit-module-interface-path", withSingleDash: true)) var textual: String?
    @Option(name: .customLong("ftls-declarations")) var declarations: String?
    @Option(name: .customLong("ftls-manifest")) var manifest: String?
    @Option(name: .customLong("emit-dependencies-path", withSingleDash: true)) var dependencies: String?
    @Option(name: .customLong("swift-version", withSingleDash: true)) var swiftVersion: String?
    @Flag(name: [.customShort("c"), .customLong("emit-object", withSingleDash: true)]) var object = false
    @Flag(name: .customLong("emit-module", withSingleDash: true)) var emitModule = false
    @Flag(name: .customLong("emit-dependencies", withSingleDash: true)) var emitDependencies = false
    @Flag(name: .customLong("typecheck", withSingleDash: true)) var typecheck = false
    // Compatibility flags. Native actions already parse library sources
    // and compile one whole module. The output map selects object splitting.
    @Flag(name: .customLong("parse-as-library", withSingleDash: true)) var library = false
    @Flag(name: [.customLong("whole-module-optimization", withSingleDash: true),
                 .customLong("wmo", withSingleDash: true)]) var wholeModule = false
    @Flag(name: .customLong("incremental", withSingleDash: true)) var incremental = false
    // No effect while every FTLS diagnostic is an error.
    @Flag(name: .customLong("warnings-as-errors", withSingleDash: true)) var strict = false
    @Flag(name: .customLong("Onone", withSingleDash: true)) var unoptimized = false
    @Flag(name: .customShort("O")) var optimized = false
    @Flag(name: .customLong("ftls-enum-bodies")) var enumBodies = false
    @Flag(name: .customLong("ftls-runtime")) var runtime = false
    @Flag(name: .customLong("ftls-view-bodies")) var views = false
    @OptionGroup var checking: TypeCheckingOptions
    @Flag var timings = false
    @Argument var files: [String] = []

    static func matches(_ arguments: [String]) -> Bool {
        arguments.contains {
            ["-c", "-emit-object", "-typecheck", "-target", "-module-name", "-output-file-map",
             "-emit-module", "-emit-module-path", "-emit-module-interface-path", "-parse-as-library",
             "-filelist", "-whole-module-optimization", "-wmo", "-incremental"].contains($0)
        }
    }

    func run() throws {
        let diagnostics = try NativeWorker().compile(self)
        if !diagnostics.isEmpty { FileHandle.standardError.write(Data(diagnostics.utf8)) }
    }

    func platform() throws -> ARM64Platform {
        guard let triple else {
            #if arch(arm64) && os(macOS)
            return .macOS
            #elseif arch(arm64) && os(Linux)
            return .linux
            #else
            throw ValidationError("specify an ARM64 -target")
            #endif
        }
        switch triple {
        case "aarch64-unknown-linux-gnu", "arm64-unknown-linux-gnu": return .linux
        case "arm64-apple-macosx", "arm64-apple-macosx14.0", "arm64-apple-macos14.0": return .macOS
        default: throw ValidationError("unsupported -target \(triple)")
        }
    }

    func sources() throws -> [String] {
        var paths = files
        for list in fileLists {
            let contents = try String(contentsOfFile: list, encoding: .utf8)
            paths += contents.split(whereSeparator: \.isNewline).map(String.init)
        }
        guard !paths.isEmpty && Set(paths.map(canonical)).count == paths.count else {
            throw ValidationError("expected one or more distinct source files")
        }
        return paths
    }

    func interfaces() throws -> [String] {
        var paths = imports
        var names = Set(paths.map { URL(fileURLWithPath: $0).lastPathComponent })
        for dir in searchPaths {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            let children = try FileManager.default.contentsOfDirectory(atPath: dir)
            for file in children.sorted() where file.hasSuffix(".ftlsmodule") && names.insert(file).inserted {
                paths.append(url.appendingPathComponent(file).path)
            }
        }
        return paths
    }
}

func canonical(_ path: String) -> String {
    URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
}

struct OutputPlan {
    let module: String
    var object: String?
    var objects: [String: String] = [:]
    var dependencies: [String: String] = [:]
    var interface: String?

    init(_ action: NativeAction, sources: [String], interfaces: [String]) throws {
        guard action.swiftVersion == nil || action.swiftVersion == "6" || action.swiftVersion == "5" else {
            throw ValidationError("expected -swift-version 5 or 6")
        }
        guard !(action.unoptimized && action.optimized) else { throw ValidationError("conflicting optimization flags") }
        let stem = URL(fileURLWithPath: sources[0]).deletingPathExtension().lastPathComponent
        module = action.module ?? stem
        interface = action.interface ?? (action.emitModule ? module + ".ftlsmodule" : nil)
        if let interface, !interface.hasSuffix(".ftlsmodule") {
            throw ValidationError("use .ftlsmodule for FTLS metadata or --ftls-declarations for a stock Swift consumer")
        }
        if let path = action.outputMap {
            guard action.output == nil else { throw ValidationError("choose -o or -output-file-map") }
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let map = try JSONDecoder().decode([String: [String: String]].self, from: data)
            for (key, values) in map {
                guard key == "" || sources.contains(key) else { throw ValidationError("unknown output map input \(key)") }
                for (kind, path) in values {
                    switch kind {
                    case "object":
                        if key.isEmpty { object = path }
                        else { objects[key] = path }
                    case "dependencies": dependencies[key] = path
                    default: throw ValidationError("unsupported output map key '\(kind)'")
                    }
                }
            }
            guard objects.isEmpty || (object == nil && objects.count == sources.count) else {
                throw ValidationError("provide one whole-module object or exactly one object per source")
            }
        } else {
            object = action.output
        }
        if let path = action.dependencies {
            guard dependencies[""] == nil else { throw ValidationError("duplicate dependencies output") }
            dependencies[""] = path
        }
        if action.typecheck {
            guard object == nil && objects.isEmpty && interface == nil && !action.object && !action.emitDependencies &&
                  dependencies.isEmpty && action.textual == nil && action.declarations == nil else {
                throw ValidationError("-typecheck cannot be combined with compilation outputs")
            }
        } else if object == nil && objects.isEmpty {
            if action.object { object = module + ".o" }
            else if interface == nil && action.textual == nil && action.declarations == nil {
                throw ValidationError("select -c, -typecheck or a module output")
            }
        }
        if action.emitDependencies && dependencies.isEmpty { dependencies[""] = module + ".d" }
        for key in dependencies.keys where !key.isEmpty && objects[key] == nil {
            throw ValidationError("per-source dependencies require per-source objects")
        }
        if dependencies[""] != nil && object == nil && objects.isEmpty && interface == nil {
            throw ValidationError("dependency file requires an object or module")
        }
        let paths = [object, interface, action.textual, action.declarations, action.manifest].compactMap { $0 }
            + Array(objects.values) + Array(dependencies.values)
        let inputs = sources + interfaces + action.fileLists + action.stockInputs
            + [action.outputMap, action.stockGraph].compactMap { $0 }
        var seen = Set(inputs.map(canonical))
        for path in paths {
            guard !path.isEmpty, path != "-", seen.insert(canonical(path)).inserted else {
                throw ValidationError("invalid, duplicate or input-overwriting output path '\(path)'")
            }
        }
    }
}

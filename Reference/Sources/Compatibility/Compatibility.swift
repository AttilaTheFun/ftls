import ArgumentParser
import Foundation
import FTLS
import Inventory

@main
struct Compatibility: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Inventory Swift syntax and probe a module with FTLS Fast.")

    enum Backend: String, ExpressibleByArgument {
        case linux = "arm64-linux", macOS = "arm64-macos", wasm
        var target: FTLS.Target {
            switch self {
            case .linux: .arm64(.linux)
            case .macOS: .arm64(.macOS)
            case .wasm: .wasm
            }
        }
    }

    @Option(help: "Module name.") var module: String
    @Option(help: "Bazel aquery JSON with command lines and parameter files.") var actions: String?
    @Option(help: "Execution root for Bazel inputs.") var executionRoot: String?
    @Option(help: "Compile action mnemonic.") var mnemonic = "SwiftCompile"
    @Option var target = Backend.linux
    @Flag(help: "Probe isolated functions, enum members and stateless views on ARM64.") var declarations = false
    @Flag(help: "Print the machine-readable report including every file.") var json = false
    @Flag(help: "Exit unsuccessfully if the complete module fails to compile.") var requireBuild = false
    @Argument(help: "Swift sources in module order.") var paths: [String] = []

    struct Report: Encodable {
        let target: String
        let profile = "fast"
        let inventory: ModuleInventory
    }

    func run() throws {
        if declarations, target == .wasm { throw ValidationError("declaration probes require an ARM64 target") }
        let inputs: [String], base: URL
        if let actions, let executionRoot, paths.isEmpty {
            let data = try Data(contentsOf: URL(fileURLWithPath: actions), options: .mappedIfSafe)
            let graph = try JSONDecoder().decode(ActionGraph.self, from: data)
            inputs = try graph.inputs(module: module, mnemonic: mnemonic)
            base = URL(fileURLWithPath: executionRoot, isDirectory: true)
        } else {
            guard actions == nil, executionRoot == nil, !paths.isEmpty && Set(paths).count == paths.count else {
                throw ValidationError("supply distinct Swift files or both --actions and --execution-root")
            }
            inputs = paths
            base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        }
        let sources = try inputs.map { path in
            let input = URL(fileURLWithPath: path, relativeTo: base)
            return SourceFile(name: path, source: try String(contentsOf: input, encoding: .utf8))
        }
        let result = try ModuleInventory(module: module, sources: sources, target: target.target, declarations: declarations)
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(Report(target: target.rawValue, inventory: result))
            FileHandle.standardOutput.write(data + Data([10]))
        } else {
            print("\(module)  \(target.rawValue)  Fast")
            print("\(inputs.count) files, \(result.counts.lines) lines, \(result.counts.functions) function declarations")
            if let diagnostic = result.combined.diagnostic { print("Module failed  \(diagnostic)") }
            if let bytes = result.combined.emittedBytes { print("Module emitted \(bytes) bytes") }
            print("Files compiling in isolation  \(result.files.count { $0.standalone.emittedBytes != nil })")
            if declarations {
                let candidates = result.files.flatMap { $0.declarations ?? [] }
                print("Isolated declaration probes  \(candidates.count)")
                for file in result.files {
                    for decl in file.declarations ?? [] where !decl.exports.isEmpty {
                        print("  \(file.path):\(decl.firstLine)  \(decl.kind) \(decl.name)  \(decl.exports.count) exports")
                    }
                }
                let errors = candidates.compactMap(\.diagnostic)
                let groups = Dictionary(grouping: errors, by: \.message).mapValues(\.count)
                print("First errors in isolated declarations")
                for key in groups.keys.sorted() { print("  \(groups[key]!)\t\(key)") }
            }
            if result.counts.syntaxErrors { print("Warning: SwiftSyntax recovered from syntax errors") }
            for (name, table) in [("Imports", result.counts.imports), ("Syntax occurrences", result.counts.features),
                                  ("First errors in isolation", result.firstErrors)] {
                print(name)
                for (label, count) in table.sorted(by: { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }) {
                    print("  \(count)\t\(label)")
                }
            }
        }
        if requireBuild && result.combined.diagnostic != nil { throw ExitCode.failure }
    }
}

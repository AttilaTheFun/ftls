import ArgumentParser
import Foundation
import FTLS
import Inventory

@main
struct Compatibility: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Inventory Swift syntax and probe a module with FTLS.")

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
    @Option(name: .customLong("audit-ftls"), help: "Trace the FTLS interface into this Swift consumer module and verify original source paths.") var auditFTLS: String?
    @Option(help: "Also compare the FTLS worker manifest during --audit-ftls.") var manifest: String?
    @Option(help: "Expected official Swift primary file in a mixed module audit. Repeat for each file.")
    var stockPrimary: [String] = []
    @Option(help: "Execution root for Bazel inputs.") var executionRoot: String?
    @Option(help: "Compile action mnemonic.") var mnemonic = "SwiftCompile"
    @Option var target = Backend.linux
    @Option(help: "Type checking profile (explicit, fast, compatible).") var typeChecking = "fast"
    @Option(help: "Overload alternatives per function with compatible (default 256).") var inferenceLimit: Int?
    @Flag(help: "Probe isolated functions, enum members and stateless views on ARM64.") var declarations = false
    @Flag(help: "Print the machine-readable report including every file.") var json = false
    @Flag(help: "Exit unsuccessfully if the complete module fails to compile.") var requireBuild = false
    @Argument(help: "Swift sources in module order.") var paths: [String] = []

    struct Report: Encodable {
        let target: String
        let profile: String
        let inferenceLimit: Int?
        let firstDeclarationErrors: [String: Int]?
        let inventory: ModuleInventory
    }

    private static func byFrequency(_ lhs: (key: String, value: Int), _ rhs: (key: String, value: Int)) -> Bool {
        lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value
    }

    func run() throws {
        if let consumer = auditFTLS {
            guard let actions, !paths.isEmpty, executionRoot == nil, !requireBuild, !declarations, !json else {
                throw ValidationError("--audit-ftls requires --actions and original paths, without inventory or build options")
            }
            let data = try Data(contentsOf: URL(fileURLWithPath: actions), options: .mappedIfSafe)
            let graph = try JSONDecoder().decode(ActionGraph.self, from: data)
            let report = try manifest.map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
            try graph.auditFTLS(module: module, consumer: consumer, originals: paths, manifest: report, stockPrimaries: stockPrimary)
            let scope = report == nil ? "action graph" : "action graph and worker manifest"
            print("\(module) matched \(paths.count) FTLS and \(stockPrimary.count) stock inputs in the \(scope), interface reaches \(consumer)")
            return
        }
        guard manifest == nil, stockPrimary.isEmpty else { throw ValidationError("--manifest and --stock-primary require --audit-ftls") }
        if declarations, target == .wasm { throw ValidationError("declaration probes require an ARM64 target") }
        guard let profile = FTLS.Configuration.TypeChecking(rawValue: typeChecking) else {
            throw ValidationError("--type-checking requires explicit, fast or compatible")
        }
        if let inferenceLimit {
            guard profile == .compatible, (1...100_000).contains(inferenceLimit) else {
                throw ValidationError("--inference-limit requires compatible and a value in 1...100000")
            }
        }
        let options = FTLS.Configuration(typeChecking: profile, inferenceLimit: inferenceLimit ?? 256)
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
        let result = try ModuleInventory(module: module, sources: sources, target: target.target,
                                         declarations: declarations, configuration: options)
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let report = Report(target: target.rawValue, profile: profile.rawValue,
                                inferenceLimit: profile == .compatible ? options.inferenceLimit : nil,
                                firstDeclarationErrors: declarations ? result.declarationErrors : nil, inventory: result)
            let data = try encoder.encode(report)
            FileHandle.standardOutput.write(data + Data([10]))
        } else {
            print("\(module)  \(target.rawValue)  \(profile.rawValue.capitalized)")
            if profile == .compatible { print("Alternatives per function  \(options.inferenceLimit)") }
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
                print("First errors in isolated declarations")
                for (error, count) in result.declarationErrors.sorted(by: Self.byFrequency) {
                    print("  \(count)\t\(error)")
                }
            }
            if result.counts.syntaxErrors { print("Warning: SwiftSyntax recovered from syntax errors") }
            for (name, table) in [("Imports", result.counts.imports), ("Syntax occurrences", result.counts.features),
                                  ("First errors in isolation", result.firstErrors)] {
                print(name)
                for (label, count) in table.sorted(by: Self.byFrequency) {
                    print("  \(count)\t\(label)")
                }
            }
        }
        if requireBuild && result.combined.diagnostic != nil { throw ExitCode.failure }
    }
}

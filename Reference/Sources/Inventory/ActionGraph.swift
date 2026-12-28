import Foundation

/// Minimal projection of Bazel analysis_v2.ActionGraphContainer in
/// --output=jsonproto form. Keep declared parameter file order.
public struct ActionGraph: Decodable {
    // Bazel versions serialize graph identifiers as either numbers or strings.
    private struct ID: Hashable, Decodable {
        let value: String

        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            if let text = try? field.decode(String.self) { value = text }
            else { value = String(try field.decode(UInt64.self)) }
        }
    }

    private struct Artifact: Decodable {
        let id: ID
        let pathFragmentId: ID
    }

    private struct Fragment: Decodable {
        let id: ID
        let label: String
    }

    private struct Inputs: Decodable {
        let id: ID
        let directArtifactIds: [ID]?
        let transitiveDepSetIds: [ID]?
    }

    private let depSetOfFiles: [Inputs]?
    private let artifacts: [Artifact]?
    private let pathFragments: [Fragment]?

    private struct Action: Decodable {
        let inputDepSetIds: [ID]?
        let outputIds: [ID]?
        struct Parameters: Decodable {
            let execPath: String
            let arguments: [String]?
        }
        let mnemonic: String
        let arguments: [String]?
        let paramFiles: [Parameters]?

        var expanded: [String] {
            let params = paramFiles ?? []
            return (arguments ?? []).flatMap { argument -> [String] in
                if argument.hasPrefix("@"), let file = params.first(where: { "@" + $0.execPath == argument }),
                   let values = file.arguments { return values }
                return [argument]
            }
        }
    }

    private let actions: [Action]

    public struct Problem: Error, CustomStringConvertible {
        public let description: String
    }

    public func inputs(module: String, mnemonic: String = "SwiftCompile") throws -> [String] {
        var matches: [[String]] = []
        for action in actions where action.mnemonic == mnemonic {
            let arguments = action.expanded
            guard let index = arguments.firstIndex(of: "-module-name"), index + 1 < arguments.count,
                  arguments[index + 1] == module else { continue }
            guard !arguments.contains("-filelist"), !arguments.contains(where: { $0.hasPrefix("@") }) else {
                throw Problem(description: "unexpanded Swift inputs for \(module). Include param files in aquery")
            }
            let sources = arguments.filter { !$0.hasPrefix("-") && $0.hasSuffix(".swift") }
            guard !sources.isEmpty, sources.count == Set(sources).count else {
                throw Problem(description: "expected distinct Swift inputs for \(module)")
            }
            matches.append(sources)
        }
        guard matches.count == 1 else {
            throw Problem(description: "expected one \(mnemonic) action for \(module), found \(matches.count)")
        }
        return matches[0]
    }
}

extension ActionGraph {
    private struct Manifest: Decodable {
        struct Input: Decodable {
            let path: String
            let object: String?
        }
        let compiler: String
        let module: String
        let profile: String
        let sources: [Input]
    }

    /// Trace the exact interface artifact through any intermediate Swift
    /// module compilation. An unrelated SwiftCompile action proves nothing.
    private func imports(_ module: String, producer: Action, consumer: Action) throws -> Bool {
        let fragments = Set((pathFragments ?? []).filter { $0.label == module + ".swiftinterface" }.map(\.id))
        let outputs = Set(producer.outputIds ?? [])
        let interfaces = (artifacts ?? []).filter { outputs.contains($0.id) && fragments.contains($0.pathFragmentId) }
        guard interfaces.count == 1, let source = interfaces.first else {
            throw Problem(description: "expected the FTLS interface artifact, use --include_artifacts")
        }
        var inputs: [ID: Inputs] = [:]
        for dep in depSetOfFiles ?? [] { inputs[dep.id] = dep }
        var producers: [ID: Action] = [:]
        for action in actions where action.mnemonic.hasPrefix("SwiftCompile") {
            for output in action.outputIds ?? [] { producers[output] = action }
        }
        var pending = consumer.inputDepSetIds ?? []
        var seen = Set<ID>()
        while let id = pending.popLast() {
            guard seen.insert(id).inserted, let dep = inputs[id] else { continue }
            pending += dep.transitiveDepSetIds ?? []
            for artifact in dep.directArtifactIds ?? [] {
                if artifact == source.id { return true }
                if let action = producers[artifact] { pending += action.inputDepSetIds ?? [] }
            }
        }
        return false
    }

    /// Check the planned implementation independently of compilation. If a
    /// manifest is supplied, also check the worker's recorded source order,
    /// profile and output. Neither check implies that a client linked or ran.
    public func auditFTLS(module: String, consumer: String, originals: [String], manifest: Data? = nil) throws {
        let planned = try inputs(module: module, mnemonic: "FTLSCompile")
        let expected = Set(originals)
        guard originals.count == expected.count, Set(planned) == expected else {
            let missing = expected.subtracting(planned).sorted()
            let extra = Set(planned).subtracting(expected).sorted()
            throw Problem(description: "source mismatch for \(module), duplicates \(originals.count - expected.count), missing \(missing), unexpected \(extra)")
        }
        var implementation: Action?
        var consumers: [Action] = []
        for action in actions where action.mnemonic == "FTLSCompile" || action.mnemonic.hasPrefix("SwiftCompile") {
            let args = action.expanded
            guard !args.isEmpty, !args.contains("-filelist"), !args.contains(where: { $0.hasPrefix("@") }) else {
                throw Problem(description: "cannot audit hidden inputs in \(action.mnemonic), include command lines and parameter files")
            }
            let names = args.indices.compactMap { i in
                args[i] == "-module-name" && i + 1 < args.count ? args[i + 1] : nil
            }
            if action.mnemonic == "FTLSCompile" && names == [module] {
                implementation = action
                continue
            }
            if let source = args.first(where: { expected.contains($0) }) {
                throw Problem(description: "\(source) is also an input of \(action.mnemonic) for \(names)")
            }
            // A Swift interface compilation for this name is expected.
            // A second implementation, including generated sources, is not.
            if names.contains(module), args.contains(where: { $0.hasSuffix(".swift") }) {
                throw Problem(description: "unexpected implementation of \(module) in \(action.mnemonic)")
            }
            if action.mnemonic == "SwiftCompile" && names == [consumer] { consumers.append(action) }
        }
        guard let implementation, consumers.count == 1,
              try imports(module, producer: implementation, consumer: consumers[0]) else {
            throw Problem(description: "cannot trace \(module).swiftinterface to one SwiftCompile action for \(consumer)")
        }
        let args = implementation.expanded
        guard args.contains("-c"), args.contains("--compatible"),
              args.contains("--ftls-runtime"), !args.contains("--ftls-enum-bodies"), !args.contains("--ftls-view-bodies"),
              let output = args.firstIndex(of: "-o"), output + 1 < args.count,
              args[output + 1].hasSuffix("/\(module).o"), args.contains("-emit-module-interface-path"),
              args.contains("--ftls-manifest") else {
            throw Problem(description: "expected one whole-module Compatible FTLS compilation with runtime, interface and manifest")
        }
        if let manifest {
            let report = try JSONDecoder().decode(Manifest.self, from: manifest)
            guard report.compiler == "FTLS", report.module == module, report.profile == "compatible",
                  report.sources.map(\.path) == planned,
                  report.sources.allSatisfy({ $0.object == args[output + 1] }) else {
                throw Problem(description: "worker manifest does not match the \(module) action")
            }
        }
    }
}

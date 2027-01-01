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
            // A selected stock producer contributes declarations to the action.
            // Its sources must never count as FTLS implementations.
            let sources = arguments.indices.compactMap { index -> String? in
                let value = arguments[index]
                guard !value.hasPrefix("-"), value.hasSuffix(".swift") else { return nil }
                if mnemonic == "FTLSCompile", index > 0, arguments[index - 1] == "--ftls-stock-input" { return nil }
                return value
            }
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
        let interfaces: [String]?
        let mixedImports: [String]?
        let sources: [Input]
    }

    /// Trace the exact interface artifact through any intermediate Swift
    /// module compilation. An unrelated SwiftCompile action proves nothing.
    private func imports(_ module: String, producer: Action, consumer: Action) throws -> Bool {
        let suffix = producer.mnemonic == "SwiftMixedModule" ? ".swiftmodule" : ".swiftinterface"
        let fragments = Set((pathFragments ?? []).filter { $0.label == module + suffix }.map(\.id))
        let outputs = Set(producer.outputIds ?? [])
        let interfaces = (artifacts ?? []).filter { outputs.contains($0.id) && fragments.contains($0.pathFragmentId) }
        guard interfaces.count == 1, let source = interfaces.first else {
            throw Problem(description: "expected the module interface artifact, use --include_artifacts")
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
    public func auditFTLS(module: String, consumer: String, originals: [String], manifest: Data? = nil,
                          stockPrimaries: [String] = []) throws {
        let planned = try inputs(module: module, mnemonic: "FTLSCompile")
        let expected = Set(originals)
        guard originals.count == expected.count, Set(planned) == expected else {
            let missing = expected.subtracting(planned).sorted()
            let extra = Set(planned).subtracting(expected).sorted()
            throw Problem(description: "source mismatch for \(module), duplicates \(originals.count - expected.count), missing \(missing), unexpected \(extra)")
        }
        let stock = Set(stockPrimaries)
        guard stock.count == stockPrimaries.count, expected.isDisjoint(with: stock) else {
            throw Problem(description: "duplicate or overlapping primary files")
        }
        let all = expected.union(stock)
        var binary: Action?
        var sawPrimaries = false
        var implementation: Action?
        var consumers: [Action] = []
        for action in actions where action.mnemonic == "FTLSCompile" ||
            action.mnemonic.hasPrefix("SwiftCompile") || action.mnemonic.hasPrefix("SwiftMixed") {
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
            if action.mnemonic.hasPrefix("SwiftMixed"), names == [module] {
                let files = args.filter { $0.hasSuffix(".swift") }
                guard !stock.isEmpty, files.count == all.count, Set(files) == all,
                      !args.contains("-primary-filelist") else {
                    throw Problem(description: "unexpected mixed inputs for \(module)")
                }
                let flags = args.indices.filter { args[$0] == "-primary-file" }
                if action.mnemonic == "SwiftMixedModule" {
                    guard binary == nil, flags.isEmpty, args.contains("-emit-module"), !args.contains("-c") else {
                        throw Problem(description: "expected a single metadata action for \(module)")
                    }
                    binary = action
                } else {
                    let primaries = flags.compactMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
                    guard action.mnemonic == "SwiftMixedPrimaries", !sawPrimaries, args.contains("-c"),
                          flags.count == stock.count, Set(primaries) == stock else {
                        throw Problem(description: "wrong primary file selection for \(module)")
                    }
                    sawPrimaries = true
                }
                continue
            }
            if let source = args.first(where: { all.contains($0) }) {
                throw Problem(description: "\(source) is also an input of \(action.mnemonic) for \(names)")
            }
            // A Swift interface compilation for this name is expected.
            // A second implementation, including generated sources, is not.
            if names.contains(module), args.contains(where: { $0.hasSuffix(".swift") }) {
                throw Problem(description: "unexpected implementation of \(module) in \(action.mnemonic)")
            }
            if names == [consumer], ["SwiftCompile", "SwiftMixedPrimaries", "SwiftMixedModule"].contains(action.mnemonic) {
                consumers.append(action)
            }
        }
        // A mixed consumer must see the same dependency in both the
        // implementation compile and the separate full module action.
        let kinds = consumers.map(\.mnemonic).sorted()
        guard let implementation, kinds == ["SwiftCompile"] || kinds == ["SwiftMixedModule", "SwiftMixedPrimaries"],
              stock.isEmpty || (sawPrimaries && binary != nil),
              try consumers.allSatisfy({ try imports(module, producer: binary ?? implementation, consumer: $0) }) else {
            throw Problem(description: "cannot trace \(module) to the Swift actions for \(consumer)")
        }
        let args = implementation.expanded
        guard args.contains("-c"), args.contains("--compatible"),
              args.contains("--ftls-runtime"), !args.contains("--ftls-enum-bodies"), !args.contains("--ftls-view-bodies"),
              let output = args.firstIndex(of: "-o"), output + 1 < args.count,
              args[output + 1].hasSuffix("/\(module).o"), args.contains("-emit-module-interface-path"),
              args.contains("--ftls-manifest") else {
            throw Problem(description: "expected one Compatible FTLS compilation with runtime, interface and manifest")
        }
        func values(_ flag: String) throws -> [String] {
            try args.indices.filter { args[$0] == flag }.map { i in
                guard args.indices.contains(i + 1), !args[i + 1].hasPrefix("-") else {
                    throw Problem(description: "missing FTLS argument after \(flag)")
                }
                return args[i + 1]
            }
        }
        let interfaces = try values("--ftls-import")
        let mixed = try values("--ftls-mixed-import")
        guard mixed.isEmpty || (binary != nil && Set(mixed).count == mixed.count) else {
            throw Problem(description: "expected distinct mixed imports checked by a stock module action")
        }
        if let manifest {
            let report = try JSONDecoder().decode(Manifest.self, from: manifest)
            guard report.interfaces ?? [] == interfaces, report.mixedImports ?? [] == mixed,
                  report.compiler == "FTLS", report.module == module, report.profile == "compatible",
                  report.sources.map(\.path) == planned,
                  report.sources.allSatisfy({ $0.object == args[output + 1] }) else {
                throw Problem(description: "worker manifest does not match the \(module) action")
            }
        }
    }
}

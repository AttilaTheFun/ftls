/// Minimal projection of Bazel analysis_v2.ActionGraphContainer in
/// --output=jsonproto form. Keep declared parameter file order.
public struct ActionGraph: Decodable {
    private struct Action: Decodable {
        struct Parameters: Decodable {
            let execPath: String
            let arguments: [String]?
        }
        let mnemonic: String
        let arguments: [String]?
        let paramFiles: [Parameters]?
    }

    private let actions: [Action]

    public struct Problem: Error, CustomStringConvertible {
        public let description: String
    }

    public func inputs(module: String, mnemonic: String = "SwiftCompile") throws -> [String] {
        var matches: [[String]] = []
        for action in actions where action.mnemonic == mnemonic {
            var arguments: [String] = []
            let params = action.paramFiles ?? []
            for argument in action.arguments ?? [] {
                if argument.hasPrefix("@"), let file = params.first(where: { "@" + $0.execPath == argument }) {
                    arguments += file.arguments ?? []
                } else { arguments.append(argument) }
            }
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

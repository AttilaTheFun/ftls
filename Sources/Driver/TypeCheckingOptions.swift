import ArgumentParser
import FTLS

struct TypeCheckingOptions: ParsableArguments {
    @Flag(help: "Infer local binding types from their initializers.") var fast = false
    @Flag(help: "Use bounded contextual overload resolution.") var compatible = false
    @Option(help: "Maximum overload alternatives per function with --compatible.") var inferenceLimit: Int?

    func validate() throws {
        guard !(fast && compatible) else { throw ValidationError("choose --fast or --compatible") }
        if let inferenceLimit {
            guard compatible, (1...100_000).contains(inferenceLimit) else {
                throw ValidationError("--inference-limit requires --compatible and a value in 1...100000")
            }
        }
    }

    var profile: FTLS.Configuration.TypeChecking {
        compatible ? .compatible : fast ? .fast : .explicit
    }
}

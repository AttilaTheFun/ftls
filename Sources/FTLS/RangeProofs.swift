import FTLSCore

/// Check conditional range and arithmetic-safety claims over unoptimized
/// typed scalar IR. Dependencies must have an earlier verified contract.
public struct RangeProofs: CompilerPlugin {
    public init() {}

    public func validate(_ context: PluginContext) throws -> Int {
        var verified: [Int: RangeContract] = [:]
        for tree in context.trees {
            for directive in tree.directives {
                guard directive.validPrefix else {
                    throw tree.file.error(directive.offset, "range proof: expected // ftls:prove")
                }
                try Task.checkCancellation()
                let location = ProofLocation(file: tree.file, offset: directive.offset)
                guard context.index.values == nil else {
                    throw location.error("range proofs require a scalar module")
                }
                let parser = ContractParser(text: directive.text, location: location)
                let (slot, contract) = try parser.parse(tree, context.index)
                guard verified[slot] == nil else { throw location.error("duplicate contract") }
                let declaration = context.index.declarations[slot]
                var configuration = context.configuration
                configuration.optimize = false
                let body = try Checker(tree: tree, index: context.index, declaration: declaration,
                                       configuration: configuration).check()
                var prover = IntervalProver(location: location, contract: contract, verified: verified)
                try prover.verify(body)
                verified[slot] = contract
            }
        }
        guard !verified.isEmpty else {
            let file = context.trees.first?.file ?? SourceFile(name: "<module>", source: "")
            throw file.error(0, "proof mode requires at least one // ftls:prove contract")
        }
        return verified.count
    }
}

struct ProofLocation {
    let file: SourceFile
    let offset: Int

    func error(_ message: String) -> CompilerDiagnostic {
        file.error(offset, "range proof: " + message)
    }
}

typealias Interval = ClosedRange<Int64>

extension Scalar {
    var domain: Interval? {
        guard integer else { return nil }
        if bits == 64 { return signed ? Int64.min...Int64.max : nil }
        let limit = Int64(1) << (bits - (signed ? 1 : 0))
        return (signed ? -limit : 0)...(limit - 1)
    }
}

struct RangeContract {
    let name: String
    let inputs: [Interval]
    let output: Interval
}

private struct ContractParser {
    let text: String
    let location: ProofLocation

    private func trim(_ s: Substring) -> Substring {
        var part = s
        while part.first?.isWhitespace == true { part.removeFirst() }
        while part.last?.isWhitespace == true { part.removeLast() }
        return part
    }

    private func bounds(_ text: Substring, _ type: Scalar) throws -> Interval {
        guard let domain = type.domain else {
            throw location.error("unsupported type \(type.spelling)")
        }
        if text == "*" { return domain }
        let parts = text.split(separator: "...", omittingEmptySubsequences: false)
        guard parts.count == 2, let lo = Int64(trim(parts[0])), let hi = Int64(trim(parts[1])),
              lo <= hi, domain.contains(lo), domain.contains(hi) else {
            throw location.error("expected a nonempty range inside \(type.spelling)")
        }
        return lo...hi
    }

    func parse(_ tree: FileTree, _ index: Index) throws -> (Int, RangeContract) {
        let line = trim(text[...])
        guard line.hasPrefix("prove "), let open = line.firstIndex(of: "("),
              let close = line.firstIndex(of: ")"), open < close else {
            throw location.error("expected // ftls:prove name(x: low...high) -> low...high")
        }
        let name = String(trim(line[..<open].dropFirst(6)))
        let tail = trim(line[line.index(after: close)...])
        guard tail.hasPrefix("->"), let slot = index.names[name],
              let fn = tree.functions.first(where: { $0.name == name }) else {
            throw location.error("expected a function in this file and an output range")
        }
        let signature = index.declarations[slot].signature
        let input = trim(line[line.index(after: open)..<close])
        let fields = input.isEmpty ? [] : input.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == fn.parameters.count else {
            throw location.error("specify a range for every parameter of \(name)")
        }
        var inputs: [Interval] = []
        for (i, field) in fields.enumerated() {
            let pair = field.split(separator: ":", omittingEmptySubsequences: false)
            let parameter = tree.text(fn.parameters[i])
            guard pair.count == 2, trim(pair[0]) == parameter else {
                throw location.error("expected parameter '\(parameter)' in declaration order")
            }
            inputs.append(try bounds(trim(pair[1]), signature.parameters[i]))
        }
        let output = try bounds(trim(tail.dropFirst(2)), signature.result)
        return (slot, RangeContract(name: name, inputs: inputs, output: output))
    }
}

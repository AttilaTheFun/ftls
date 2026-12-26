import FTLSCore

/// Check conditional range and arithmetic-safety claims over unoptimized
/// typed scalar IR. Dependencies must have an earlier verified contract.
public struct RangeProofs: CompilerPlugin {
    private let policy: SourceFile?

    /// A host-provided policy is checked before any inline annotations.
    /// It pins function and parameter names, types and ranges.
    public init(policy: SourceFile? = nil) { self.policy = policy }

    public func validate(_ context: PluginContext) throws -> Int {
        var checked = 0
        var verified: [Int: RangeContract] = [:]
        var owners: [Int] = []
        owners.reserveCapacity(context.index.declarations.count)
        for (i, tree) in context.trees.enumerated() {
            owners.append(contentsOf: repeatElement(i, count: tree.functions.count))
        }
        var configuration = context.configuration
        configuration.optimize = false

        func check(_ text: String, _ location: ProofLocation, owner: Int?) throws {
            try Task.checkCancellation()
            guard context.index.values == nil else {
                throw location.error("range proofs require a scalar module")
            }
            let parser = ContractParser(text: text, location: location, typed: owner == nil)
            let (slot, contract, isCase) = try parser.parse(context, owners, owner)
            if isCase {
                guard let base = verified[slot] else {
                    throw location.error("case requires a preceding policy contract for \(contract.name)")
                }
                for (input, domain) in zip(contract.inputs, base.inputs) {
                    guard domain.contains(input.lowerBound), domain.contains(input.upperBound) else {
                        throw location.error("case inputs must be inside the declared contract")
                    }
                }
            } else if verified[slot] != nil {
                throw location.error("duplicate contract")
            }
            let declaration = context.index.declarations[slot]
            let body = try Checker(tree: context.trees[owners[slot]], index: context.index, declaration: declaration,
                                   configuration: configuration).check()
            // Release the prover's snapshot before mutating verified.
            do {
                var prover = IntervalProver(location: location, contract: contract, verified: verified)
                try prover.verify(body)
            }
            // A fact specific to one case must never become a call summary.
            if !isCase { verified[slot] = contract }
            checked += 1
        }

        if let policy {
            let lines = policy.source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            for line in lines where !line.allSatisfy(\.isWhitespace) {
                let bytes = policy.source.utf8
                let offset = bytes.distance(from: bytes.startIndex, to: line.startIndex)
                try check(String(line), ProofLocation(file: policy, offset: offset), owner: nil)
            }
            guard !verified.isEmpty else { throw policy.error(0, "empty proof policy") }
        }
        for (i, tree) in context.trees.enumerated() {
            for directive in tree.directives {
                guard directive.validPrefix else {
                    throw tree.file.error(directive.offset, "range proof: expected // ftls:prove")
                }
                try check(directive.text, ProofLocation(file: tree.file, offset: directive.offset), owner: i)
            }
        }
        guard !verified.isEmpty else {
            let file = context.trees.first?.file ?? SourceFile(name: "<module>", source: "")
            throw file.error(0, "proof mode requires at least one // ftls:prove contract")
        }
        return checked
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
    var equalToInput: Int?
}

private struct ContractParser {
    let text: String
    let location: ProofLocation

    let typed: Bool

    private func trim(_ s: Substring) -> Substring {
        var part = s
        while part.first?.isWhitespace == true { part.removeFirst() }
        while part.last?.isWhitespace == true { part.removeLast() }
        return part
    }

    private func bounds(_ input: Substring, _ type: Scalar) throws -> Interval {
        guard let domain = type.domain else {
            throw location.error("unsupported type \(type.spelling)")
        }
        var text = input
        if typed {
            let parts = input.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2, parts[0] == type.spelling else {
                throw location.error("expected \(type.spelling) and a range")
            }
            text = trim(parts[1])
        }
        if text == "*" { return domain }
        let parts = text.split(separator: "...", omittingEmptySubsequences: false)
        guard parts.count == 2, let lo = Int64(trim(parts[0])), let hi = Int64(trim(parts[1])),
              lo <= hi, domain.contains(lo), domain.contains(hi) else {
            throw location.error("expected a nonempty range inside \(type.spelling)")
        }
        return lo...hi
    }

    func parse(_ context: PluginContext, _ owners: [Int], _ owner: Int?) throws -> (Int, RangeContract, isCase: Bool) {
        let line = trim(text[...])
        let isCase = typed && line.hasPrefix("case ")
        guard isCase || line.hasPrefix("prove "), let open = line.firstIndex(of: "("),
              let close = line.firstIndex(of: ")"), open < close else {
            throw location.error(typed ? "expected prove name(x: Type range) -> Type range"
                                       : "expected // ftls:prove name(x: low...high) -> low...high")
        }
        let name = String(trim(line[..<open].dropFirst(isCase ? 5 : 6)))
        let tail = trim(line[line.index(after: close)...])
        guard tail.hasPrefix("->"), let slot = context.index.names[name] else {
            throw location.error("expected a declared function and an output range for '\(name)'")
        }
        if let owner, owner != owners[slot] {
            throw location.error("expected a function in this source file")
        }
        let tree = context.trees[owners[slot]]
        let fn = context.index.declarations[slot].function
        let signature = context.index.declarations[slot].signature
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
        let result = trim(tail.dropFirst(2))
        if isCase {
            let parts = result.split(whereSeparator: \.isWhitespace)
            if parts.count == 3, parts[1] == "==" {
                guard parts[0] == signature.result.spelling,
                      let input = fn.parameters.firstIndex(where: { tree.text($0) == parts[2] }),
                      signature.parameters[input] == signature.result else {
                    throw location.error("expected a parameter with the same type as the result")
                }
                let claim = RangeContract(name: name, inputs: inputs, output: inputs[input], equalToInput: input)
                return (slot, claim, true)
            }
        }
        let output = try bounds(result, signature.result)
        return (slot, RangeContract(name: name, inputs: inputs, output: output), isCase)
    }
}

import FTLSCore

extension ValueType {
    // This type is available only as Self inside a generic initializer.
    static let fixedInteger = ValueType.record("$fixedInteger")
}

enum IntegerOperation: String, CaseIterable {
    case copy, release, exact, constant, type, word

    var signature: Signature {
        let ref = Scalar.nativeUInt
        switch self {
        case .copy: return Signature(parameters: [ref], result: ref)
        case .release: return Signature(parameters: [ref], result: .void)
        case .exact: return Signature(parameters: [ref, ref, .f64], result: ref)
        case .constant: return Signature(parameters: [ref, ref, .nativeInt], result: ref)
        case .type: return Signature(parameters: [.bool], result: ref, moreResults: [ref], swiftTuple: true)
        case .word: return Signature(parameters: [ref], result: .i64)
        }
    }
}

extension ImportedFunction {
    init(integer op: IntegerOperation) {
        module = "<runtime>"
        name = "ftls1_integer_" + op.rawValue
        symbol = name
        labels = []
        stringParameters = []
        signature = op.signature
    }
}

extension ValueChecker {
    func integerCall(_ op: IntegerOperation) {
        let offset = StringOperation.allCases.count + ArrayOperation.entries.count + CellOperation.allCases.count
        body.code.append(.call(index.functions.count + offset + IntegerOperation.allCases.firstIndex(of: op)!))
    }

    // The source Double occupies slot zero. The Swift metadata and
    // FixedWidthInteger witness follow in the private calling convention.
    func integerConstant(_ code: UInt64, at id: NodeID) throws -> Value {
        guard info.owner == .fixedInteger else { throw error(id, "missing integer metatype") }
        body.code += [.get(1), .get(2), .literal(.nativeInt, code)]
        integerCall(.constant)
        let result = allocate(.fixedInteger)
        pop(result)
        return try acceptOwned(result, at: id)
    }

    func exactInteger(_ input: NodeID, at id: NodeID) throws -> Value {
        let number = try require(input, .scalar(.f64))
        body.code += [.get(1), .get(2), .get(number.first)]
        integerCall(.exact)
        let result = allocate(.optional(.fixedInteger))
        body.code += [.set(result.first + 1), .get(result.first + 1), .literal(.nativeUInt, 0),
                      .binary(.ne, .nativeUInt), .set(result.first)]
        return try acceptOwned(result, at: id)
    }

    func integerInitializer(_ slot: Int, type: Scalar, input: NodeID) throws -> Value {
        let value = try require(input, .scalar(.f64))
        push(value)
        body.code.append(.literal(.bool, type == .i64 ? 1 : 0))
        integerCall(.type)
        body.code.append(.call(slot))
        integerCall(.word)
        if type == .nativeInt { body.code.append(.convert(.i64, type)) }
        return scalar(type)
    }
}

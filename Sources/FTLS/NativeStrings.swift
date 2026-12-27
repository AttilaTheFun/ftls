import FTLSCore

/// Strings in an FTLS frame are borrowed inputs or inline literals. No
/// instruction currently creates a dynamic, independently owned local.
/// At an exported return only, a Swift helper produces an owned result.
enum StringOperation: String, CaseIterable {
    case copy, equal, less, hasPrefix, hasSuffix, contains, count, isEmpty

    var symbol: String { "ftls1_string_" + rawValue }

    var signature: Signature {
        let string: [Scalar] = [.u64, .u64]
        switch self {
        case .copy: return Signature(parameters: string, result: .u64, moreResults: [.u64], swiftString: true)
        case .count: return Signature(parameters: string, result: .nativeInt)
        case .isEmpty: return Signature(parameters: string, result: .bool)
        default: return Signature(parameters: string + string, result: .bool)
        }
    }
}

extension ImportedFunction {
    init(string op: StringOperation) {
        module = "<runtime>"
        name = op.symbol
        symbol = op.symbol
        labels = []
        stringParameters = []
        signature = op.signature
    }
}

extension ValueChecker {
    /// Swift's little-endian 64-bit inline String layout on Linux and macOS.
    /// Bytes 0...14 are UTF-8, followed by flags and the count. Never form
    /// a large or bridged String by synthesizing a pointer.
    func inlineString(_ id: NodeID) throws -> Value {
        try inlineString(tree.text(id).utf8.dropFirst().dropLast(), at: id)
    }

    private func inlineString(_ bytes: some Collection<UInt8>, at id: NodeID) throws -> Value {
        guard bytes.count <= 15, !bytes.contains(92), !bytes.contains(0) else {
            throw error(id, "expected an unescaped String literal of at most 15 UTF-8 bytes")
        }
        var low: UInt64 = 0, high: UInt64 = 0
        for (i, byte) in bytes.enumerated() {
            if i < 8 { low |= UInt64(byte) << (8 * i) }
            else { high |= UInt64(byte) << (8 * (i - 8)) }
        }
        let flags: UInt64 = (low | high) & 0x8080808080808080 == 0 ? 0xe0 : 0xa0
        high |= (flags | UInt64(bytes.count)) << 56
        body.code += [.literal(.u64, low), .literal(.u64, high)]
        let string = allocate(.string)
        pop(string)
        return string
    }

    func rawValue(_ subject: Value, at id: NodeID) throws -> Value {
        guard index.runtime, let names = index.stringRawValues[subject.type], names.count <= 64 else {
            throw error(id, "rawValue requires FTLSRuntime and up to 64 String cases")
        }
        let output = allocate(.string)
        for (tag, text) in names.enumerated() {
            body.code += [.get(subject.first), .literal(.i32, UInt64(tag)), .binary(.eq, .i32), .branch]
            copy(try inlineString(text.utf8, at: id), to: output.first)
            body.code.append(.alternate)
        }
        body.code.append(.unreachable)
        for _ in names { body.code.append(.end) }
        return output
    }

    func stringCall(_ operation: StringOperation, _ values: Value...) {
        // Runtime entries precede math and module imports in declaration order.
        let slot = StringOperation.allCases.firstIndex(of: operation)!
        for v in values { push(v) }
        body.code.append(.call(index.functions.count + slot))
    }
}

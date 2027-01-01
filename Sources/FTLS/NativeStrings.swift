import FTLSCore

/// Swift helpers take borrowed arguments except for release, which
/// consumes a +1. String results are returned in two integer registers.
enum StringOperation: String, CaseIterable {
    case copy, release, concat, append, removeLast, uppercase, lowercase, utf8, decode
    case signed, unsigned, boolean, splitCount, splitContains, dropFirst
    case splitSlices, splitStrings, splitHead, allNumbers, uppercasePrefix
    case equal, less, hasPrefix, hasSuffix, contains, count, isEmpty, splitFirst, join

    case lastIndex, parseInt, firstIndex, indexAfter, before, through, from
    case unicodeScalars, appendScalar, appendScalars, repeating, signedRadix, unsignedRadix
    case doubleText, parseDouble, roundDouble, truncateDouble, integerDouble

    case firstCharacter, lastCharacter, whitespace, newline, dropLast, range, sliceTail, removeFirstSlice, splitParts, dropping, lastRange, joinSuffix, arrayContains, joinDroppingLast
    case dropWhitespace, splitSlice, splitWhitespace, replacing, prefix, subset
    case characterAt, nextCharacter, isASCII, isLetter, isNumber, trimWhitespace
    case percentEncode, percentDecode, replaceOccurrences, limitedSplit, utf8Count
    case components, previousCharacter, sliceBounds, splitOmitting
    case characterBounds, dropCharacters
    case describeError
    case setFromArray, setCopy, setRelease, setCount, setContains, setEqual
    var symbol: String { "ftls1_string_" + rawValue }

    var signature: Signature {
        let string: [Scalar] = [.u64, .u64]
        switch self {
        case .describeError: return Signature(parameters: [.nativeUInt], result: .u64, moreResults: [.u64], swiftString: true)
        case .sliceTail, .removeFirstSlice: return Signature(parameters: string, result: .u64, moreResults: [.u64, .nativeInt], swiftTuple: true)
        case .limitedSplit: return Signature(parameters: string + string + [.nativeInt], result: .nativeUInt)
        case .splitOmitting: return Signature(parameters: string + string + [.bool], result: .nativeUInt)
        case .percentEncode, .percentDecode:
            return Signature(parameters: self == .percentEncode ? string + string : string,
                             result: .bool, moreResults: string, nullableResult: true)
        case .components: return Signature(parameters: string + string, result: .nativeUInt)
        case .sliceBounds, .characterBounds: return Signature(parameters: string + [.nativeInt, .nativeInt, .bool], result: .u64, moreResults: [.u64], swiftString: true)
        case .nextCharacter, .previousCharacter: return Signature(parameters: string + [.nativeInt], result: .u64, moreResults: [.u64, .nativeInt], swiftTuple: true)
        case .isASCII, .isLetter, .isNumber: return Signature(parameters: string, result: .bool)
        case .subset, .setEqual: return Signature(parameters: [.nativeUInt, .nativeUInt], result: .bool)
        case .setFromArray, .setCopy: return Signature(parameters: [.nativeUInt], result: .nativeUInt)
        case .setRelease: return Signature(parameters: [.nativeUInt], result: .void)
        case .setCount: return Signature(parameters: [.nativeUInt], result: .nativeInt)
        case .setContains: return Signature(parameters: [.nativeUInt] + string, result: .bool)
        case .splitSlice: return Signature(parameters: string + string, result: .bool, moreResults: [.u64, .u64, .nativeInt], swiftTuple: true)
        case .splitWhitespace: return Signature(parameters: string, result: .nativeUInt)
        case .replaceOccurrences, .replacing: return Signature(parameters: string + string + string, result: .u64, moreResults: [.u64], swiftString: true)
        case .splitParts:
            return Signature(parameters: string + string + [.bool, .nativeInt], result: .nativeUInt,
                             moreResults: [.nativeUInt], swiftTuple: true)
        case .dropWhitespace: return Signature(parameters: string, result: .u64, moreResults: [.u64, .nativeInt], swiftTuple: true)
        case .dropping, .dropCharacters: return Signature(parameters: string + [.nativeInt], result: .u64, moreResults: [.u64, .nativeInt], swiftTuple: true)
        case .joinSuffix, .joinDroppingLast: return Signature(parameters: [.nativeUInt, .nativeInt] + string, result: .u64, moreResults: [.u64], swiftString: true)
        case .range, .lastRange: return Signature(parameters: string + string, result: .bool, moreResults: [.nativeInt, .nativeInt], swiftTuple: true)
        case .firstCharacter, .lastCharacter:
            return Signature(parameters: string, result: .bool, moreResults: string, nullableResult: true)
        case .whitespace, .newline: return Signature(parameters: string, result: .bool)
        case .trimWhitespace, .copy, .dropLast, .removeLast, .uppercase, .lowercase: return Signature(parameters: string, result: .u64, moreResults: [.u64], swiftString: true)
        case .roundDouble, .truncateDouble: return Signature(parameters: [.f64], result: .f64)
        case .integerDouble: return Signature(parameters: [.f64], result: .i64)
        case .doubleText:
            return Signature(parameters: [.f64], result: .u64, moreResults: [.u64], swiftString: true)
        case .parseDouble:
            return Signature(parameters: string, result: .bool, moreResults: [.f64], swiftTuple: true)
        case .appendScalars:
            return Signature(parameters: string + [.nativeUInt, .nativeInt, .nativeInt],
                             result: .u64, moreResults: [.u64], swiftString: true)
        case .appendScalar:
            return Signature(parameters: string + [.unicode], result: .u64, moreResults: [.u64], swiftString: true)
        case .signedRadix, .unsignedRadix:
            return Signature(parameters: [self == .signedRadix ? .i64 : .u64, .nativeInt, .bool],
                             result: .u64, moreResults: [.u64], swiftString: true)
        case .signed, .unsigned, .boolean:
            let input: Scalar = self == .boolean ? .bool : (self == .signed ? .i64 : .u64)
            return Signature(parameters: [input], result: .u64, moreResults: [.u64], swiftString: true)
        case .splitHead:
            return Signature(parameters: string + string, result: .bool, moreResults: string, nullableResult: true)
        case .splitFirst:
            return Signature(parameters: string + string + [.bool] + string, result: .u64,
                             moreResults: [.u64], swiftString: true)
        case .indexAfter: return Signature(parameters: string + [.nativeInt], result: .nativeInt)
        case .parseInt: return Signature(parameters: string, result: .bool, moreResults: [.nativeInt], swiftTuple: true)
        case .lastIndex, .firstIndex, .splitCount: return Signature(parameters: string + string, result: .nativeInt)
        case .splitSlices: return Signature(parameters: string + string, result: .nativeUInt, moreResults: [.nativeUInt], swiftTuple: true)
        case .splitStrings: return Signature(parameters: string + string, result: .nativeUInt)
        case .allNumbers: return Signature(parameters: string, result: .bool)
        case .arrayContains: return Signature(parameters: [.nativeUInt] + string, result: .bool)
        case .splitContains: return Signature(parameters: string + string + string, result: .bool)
        case .characterAt, .from, .through, .before, .dropFirst, .repeating, .uppercasePrefix, .prefix: return Signature(parameters: string + [.nativeInt], result: .u64, moreResults: [.u64], swiftString: true)
        case .release: return Signature(parameters: string, result: .void)
        case .utf8, .unicodeScalars: return Signature(parameters: string, result: .nativeUInt)
        case .join: return Signature(parameters: [.nativeUInt] + string, result: .u64, moreResults: [.u64], swiftString: true)
        case .decode: return Signature(parameters: [.nativeUInt], result: .u64, moreResults: [.u64], swiftString: true)
        case .concat, .append: return Signature(parameters: string + string, result: .u64, moreResults: [.u64], swiftString: true)
        case .count, .utf8Count: return Signature(parameters: string, result: .nativeInt)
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

extension FileTree {
    /// Decode Swift escapes before selecting a storage layout.
    func stringLiteralValue(_ id: NodeID) throws -> String {
        func error(_ id: NodeID, _ message: String) -> CompilerDiagnostic {
            file.error(Int(self[id].offset), message)
        }
        let spelling = self.text(id).unicodeScalars
        guard spelling.first == "\"", spelling.last == "\"" else { throw error(id, "expected a quoted String") }
        var remaining = spelling.dropFirst().dropLast()
        var text = ""
        while let scalar = remaining.popFirst() {
            if scalar != "\\" {
                guard scalar != "\"", scalar != "\n", scalar != "\r", scalar != "\0" else {
                    throw error(id, "unexpected character in String literal")
                }
                text.unicodeScalars.append(scalar)
                continue
            }
            guard let next = remaining.popFirst() else { throw error(id, "incomplete escape") }
            var escape = "\"\\"
            escape.unicodeScalars.append(next)
            if next == "u" {
                while let part = remaining.popFirst() {
                    guard escape.utf8.count < 13 else { throw error(id, "invalid Unicode escape") }
                    escape.unicodeScalars.append(part)
                    if part == "}" { break }
                }
            }
            guard let value = ValueChecker.scalarLiteral(escape + "\"") else { throw error(id, "invalid String escape") }
            text.unicodeScalars.append(value)
        }
        return text
    }
}

extension ValueChecker {
    /// Swift's little-endian 64-bit inline String layout on Linux and macOS.
    /// Bytes 0...14 are UTF-8, followed by flags and the count. Never form
    /// a large or bridged String by synthesizing a pointer.
    func inlineString(_ id: NodeID) throws -> Value {
        try stringValue(tree.stringLiteralValue(id), at: id)
    }

    /// Split only at scalar boundaries. The first chunk is always inline.
    /// Each consuming append transfers its owned result into the next call.
    func stringValue(_ text: String, at id: NodeID) throws -> Value {
        let bytes = text.utf8
        guard bytes.count <= 4096 else { throw error(id, "String literal exceeds 4096 UTF-8 bytes") }
        if bytes.count <= 15 { return smallString(bytes) }
        var start = bytes.startIndex
        var result: Value?
        while start < bytes.endIndex {
            var end = bytes.index(start, offsetBy: 15, limitedBy: bytes.endIndex) ?? bytes.endIndex
            while end != bytes.endIndex && bytes[end] & 0xc0 == 0x80 { bytes.formIndex(before: &end) }
            let next = smallString(bytes[start..<end])
            if let previous = result {
                stringCall(.append, previous, next)
                pop(previous)
            } else { result = next }
            start = end
        }
        return try acceptOwned(result!, at: id)
    }

    func smallString(_ bytes: some Collection<UInt8>) -> Value {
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
            initializeResult(output, from: try stringValue(text, at: id))
            body.code.append(.alternate)
        }
        body.code.append(.unreachable)
        for _ in names { body.code.append(.end) }
        return try acceptOwned(output, at: id)
    }

    /// Fuse immediate consumers of split. No Substring or array of
    /// Substring crosses the compiler's runtime boundary.
    func splitOperands(_ id: NodeID, allowOmitFlag: Bool = false) throws -> (Value, Value)? {
        guard index.runtime, tree[id].kind == .invoke else { return nil }
        let parts = tree.children(id)
        guard parts.count == 2 || (allowOmitFlag && parts.count == 3),
              let member = parts.first, tree[member].kind == .member,
              tree.text(member) == "split", let base = tree.children(member).first,
              let label = parts.dropFirst().first, tree[label].kind == .argument, tree.text(label) == "separator",
              let separator = tree.children(label).first, tree[separator].kind == .string else { return nil }
        let literal = tree.text(separator)
        guard Self.scalarLiteral(literal) != nil else { throw error(separator, "expected one scalar separator") }
        let text = try expr(base)
        guard text.type == .string || text.type == .substring else { throw error(base, "expected String or Substring") }
        return (text, try require(separator, .string))
    }

    func splitOmission(_ split: NodeID) throws -> Value? {
        let args = tree.children(split)
        guard args.count == 3, let flag = args.last else { return nil }
        guard tree[flag].kind == .argument, tree.text(flag) == "omittingEmptySubsequences",
              let value = tree.children(flag).first else {
            throw error(flag, "expected omittingEmptySubsequences")
        }
        return try require(value, .bool)
    }

    func stringConversion(_ node: NodeID, at id: NodeID) throws -> Value {
        let parts = tree.children(node)
        // Materialize the first component as a String. Restrict the
        // fallback to a plain literal so evaluating it cannot run effects.
        if tree[node].kind == .binary, tree.text(node) == "??", let lhs = parts.first,
           tree[lhs].kind == .member, tree.text(lhs) == "first", let split = tree.children(lhs).first,
           tree[split].kind == .invoke, let fallback = parts.last, tree[fallback].kind == .string {
            guard let (text, delimiter) = try splitOperands(split, allowOmitFlag: true) else {
                throw error(split, "expected String split with a separator")
            }
            let omit: Value
            if let flag = try splitOmission(split) { omit = flag }
            else {
                body.code.append(.literal(.bool, 1))
                omit = scalar(.bool)
            }
            stringCall(.splitFirst, text, delimiter, omit, try require(fallback, .string))
            let result = allocate(.string)
            pop(result)
            return try acceptOwned(result, at: id)
        }
        guard tree[node].kind == .invoke, let method = parts.first, tree[method].kind == .member,
              tree.text(method) == "dropFirst", let base = tree.children(method).first,
              parts.count <= 2 else { return try formattedString(node, convertingCharacters: true) }
        let text = try expr(base)
        guard text.type == .string || text.type == .substring || text.type.characters else { throw error(base, "expected string slice") }
        let distance: Value
        if parts.count == 2 { distance = try require(parts.last!, .scalar(.nativeInt)) }
        else {
            body.code.append(.literal(.nativeInt, 1))
            distance = scalar(.nativeInt)
        }
        stringCall(.dropFirst, text, distance)
        let result = allocate(.string)
        pop(result)
        return try acceptOwned(result, at: id)
    }

    func integerText(_ input: NodeID, radix: NodeID, uppercase: NodeID?) throws -> Value {
        let value = try expr(input)
        guard case .scalar(let source) = value.type, source.integer else {
            throw error(input, "radix formatting requires an integer")
        }
        let wide: Scalar = source.signed ? .i64 : .u64
        push(value)
        body.code.append(.convert(source, wide))
        let number = scalar(wide)
        let base = try require(radix, .scalar(.nativeInt))
        let caps = try uppercase.map { try require($0, .bool) } ?? zero(.bool)
        stringCall(source.signed ? .signedRadix : .unsignedRadix, number, base, caps)
        let text = allocate(.string)
        pop(text)
        return try acceptOwned(text, at: input)
    }

    private func formattedString(_ input: NodeID, convertingCharacters: Bool = false) throws -> Value {
        let value = try expr(input)
        if value.type == .substring || value.type == .character || (convertingCharacters && value.type.characters) {
            return Value(type: .string, first: value.first, count: 2)
        }
        if value.type == .string { return value }
        if value.type == .borrowedError && !convertingCharacters {
            stringCall(.describeError, value)
            let text = allocate(.string)
            pop(text)
            return try acceptOwned(text, at: input)
        }
        guard case .scalar(let source) = value.type, source.integer || source == .bool || source == .f64 else {
            throw error(input, "expected String, integer, Double or Bool")
        }
        if source == .f64 { stringCall(.doubleText, value) }
        else if source == .bool { stringCall(.boolean, value) }
        else {
            let wide: Scalar = source.signed ? .i64 : .u64
            push(value)
            body.code.append(.convert(source, wide))
            stringCall(source.signed ? .signed : .unsigned, scalar(wide))
        }
        let text = allocate(.string)
        pop(text)
        return try acceptOwned(text, at: input)
    }

    func interpolate(_ id: NodeID) throws -> Value {
        guard index.runtime else { throw error(id, "interpolation requires FTLSRuntime") }
        let result = smallString("".utf8)
        for part in tree.children(id) {
            let mark = temporaries.count
            let input = tree[part].kind == .argument ? tree.children(part).first! : part
            let text = try formattedString(input)
            stringCall(.append, result, text)
            pop(result)
            _ = endOperands(mark, preserving: .void)
        }
        return try acceptOwned(result, at: id)
    }

    func splitStrings(_ parts: Value) -> Value {
        Value(type: .array(.string), first: parts.first, count: 1)
    }

    // The caller owns the +1 string returned by the array subscript.
    func splitItem(_ parts: Value, _ position: Value) -> Value {
        let result = allocate(.substring)
        arrayCall(.string, .get, splitStrings(parts), position)
        pop(Value(type: .string, first: result.first, count: 2))
        let offsets = Value(type: .array(.int), first: parts.first + 1, count: 1)
        arrayCall(.int, .get, offsets, position)
        body.code.append(.set(result.first + 2))
        return result
    }

    func droppingCharacters(_ source: Value, count: Value, at id: NodeID) throws -> Value {
        stringCall(source.type.characters ? .dropCharacters : .dropping, source, count)
        if source.type == .substring || source.type == .characterSlice {
            body.code += [.get(source.first + 2), .binary(.add, .nativeInt)]
        }
        let result = allocate(source.type.characters ? .characterSlice : .substring)
        pop(result)
        return try acceptOwned(result, at: id)
    }

    func stringCall(_ operation: StringOperation, _ values: Value...) {
        // Runtime entries precede math and module imports in declaration order.
        let slot = StringOperation.allCases.firstIndex(of: operation)!
        for v in values {
            if v.type == .substring || v.type == .characterSlice { push(Value(type: .string, first: v.first, count: 2)) }
            else { push(v) }
        }
        body.code.append(.call(index.functions.count + slot))
    }
}

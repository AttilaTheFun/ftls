extension WasmModifierInterface {
    public enum Argument: Equatable, Sendable {
        case float(Float)
        case int(Int32)
    }

    /// A checked operation owns its arguments independently of guest memory.
    public struct Command: Sendable {
        public let method: Method
        fileprivate var arguments: InlineArray<6, Argument?> = .init(repeating: nil)

        /// A missing argument means the host should use its Swift default.
        public subscript(label: String) -> Argument? {
            guard let index = method.parameters.firstIndex(where: { $0.label == label }) else { return nil }
            return arguments[index]
        }
    }

    public enum DecodeError: Error, Equatable {
        case invalidInterface
        case wrongVersion(UInt32)
        case invalidCount(UInt32)
        case truncated
        case unknownMethod(operation: Int)
        case invalidMask(operation: Int)
        case missingArgument(operation: Int, label: String)
        case nonfinite(operation: Int, label: String)
    }

    /// Decode the header returned by ftls_apply1 or ftls_apply2 and the
    /// command prefix at byte zero of ftls_ops1. Hold guest memory stable
    /// for the call. Only the active records are read, even on page reuse.
    public func decode(header: UInt64, memory: UnsafeRawBufferPointer) throws -> [Command] {
        guard valid else { throw DecodeError.invalidInterface }
        let actual = UInt32(header >> 32)
        guard version == actual else { throw DecodeError.wrongVersion(actual) }
        let count = UInt32(truncatingIfNeeded: header)
        guard count <= 64 else { throw DecodeError.invalidCount(count) }
        guard memory.count >= Int(count) * 32 else { throw DecodeError.truncated }
        func word(_ offset: Int) -> UInt32 {
            UInt32(littleEndian: memory.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
        var commands: [Command] = []
        commands.reserveCapacity(Int(count))
        for index in 0..<Int(count) {
            let base = index * 32
            let slot = word(base)
            guard slot > 0, slot <= UInt32(methods.count) else {
                throw DecodeError.unknownMethod(operation: index)
            }
            let method = methods[Int(slot) - 1]
            let mask = word(base + 4)
            guard mask >> method.parameters.count == 0 else {
                throw DecodeError.invalidMask(operation: index)
            }
            var command = Command(method: method)
            for (i, parameter) in method.parameters.enumerated() {
                guard mask & (1 << i) != 0 else {
                    guard parameter.hasDefault else {
                        throw DecodeError.missingArgument(operation: index, label: parameter.label)
                    }
                    continue
                }
                let bits = word(base + 8 + i * 4)
                switch parameter.kind {
                case .float:
                    let value = Float(bitPattern: bits)
                    guard value.isFinite else {
                        throw DecodeError.nonfinite(operation: index, label: parameter.label)
                    }
                    command.arguments[i] = .float(value)
                case .int:
                    command.arguments[i] = .int(Int32(bitPattern: bits))
                }
            }
            commands.append(command)
        }
        return commands
    }
}

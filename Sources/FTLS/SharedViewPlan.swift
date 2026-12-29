// The Wasm guest exposes this immutable plan as data. Each record
// describes one operation, its immediate arguments and any UTF-8 text.
// State values and the interpretation of operations belong to the host.
struct SharedViewPlan {
    // Stable v2 wire order. Adding operations requires a new version.
    enum Operation: String, CaseIterable {
        case screen, stateInt, stateBool, stack, end, text, beginKey, keyLiteral, keyInt
        case endKey, font, color, button, buttonStyle, expandBoth, inset, navigationTitle

        var arity: Int {
            switch self {
            case .screen, .stateInt, .stateBool, .text, .keyInt, .font, .color, .buttonStyle: 1
            case .stack: 4
            case .button: 2
            default: 0
            }
        }
    }

    private(set) var bytes: [UInt8] = [70, 84, 86, 50, 0, 0] // FTV2, record count
    private var count = 0
    var text: [UInt8] = []

    mutating func append(_ op: Operation, _ arguments: [UInt64], file: SourceFile) throws {
        guard arguments.count == op.arity, let opcode = Operation.allCases.firstIndex(of: op) else {
            throw file.error(0, "invalid shared view operation")
        }
        let limit = op == .screen || op == .stateInt || op == .stateBool ? 128 : 32_768
        guard text.count <= limit, count < 1024,
              bytes.count + 4 + arguments.count * 8 + text.count <= 65_536 else {
            throw file.error(0, "shared view exceeds its identity, operation or memory limit")
        }
        count += 1
        bytes[4] = UInt8(truncatingIfNeeded: count)
        bytes[5] = UInt8(count >> 8)
        bytes.append(UInt8(opcode))
        bytes.append(UInt8(arguments.count))
        bytes.append(UInt8(truncatingIfNeeded: text.count))
        bytes.append(UInt8(text.count >> 8))
        for value in arguments {
            var word = value.littleEndian
            withUnsafeBytes(of: &word) { bytes.append(contentsOf: $0) }
        }
        bytes.append(contentsOf: text)
        text = []
    }
}

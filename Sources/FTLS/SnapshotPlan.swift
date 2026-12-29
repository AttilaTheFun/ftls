import FTLSCore

/// FTV3 structural sites are assigned while checking both arms. No
/// runtime counter, source offset or displayed value participates in an ID.
struct SnapshotPlan: Sendable {
    struct Record: Sendable {
        let opcode: UInt8
        let bytes: [UInt8]
        let slot: Int?
        let inverted: Bool
    }

    private struct Scope: Sendable {
        let id: UInt64
        var child: UInt64 = 0
    }

    private var scopes = [Scope(id: 1)]
    private var last: UInt64 = 1
    private var used: Set<UInt64> = [1]
    private var size = 16
    var text: [UInt8] = []
    private(set) var minor: UInt8 = 0
    private(set) var schema: [UInt8] = []
    private(set) var records: [Record] = []
    private(set) var actions: [UInt32] = []
    let targets: [Int]
    let updates: [Range<Int>]
    let file: SourceFile

    init(_ view: FileTree.LiveView, file: SourceFile) {
        targets = view.targets
        updates = view.updates
        self.file = file
    }

    private func validName(_ name: String) -> Bool {
        name.utf8.count <= 128 && !name.isEmpty && name.utf8.enumerated().allSatisfy { i, c in
            c == 95 || (65...90).contains(c) || (97...122).contains(c) || (i > 0 && (48...57).contains(c))
        }
    }

    mutating func finish(_ live: FileTree.LiveView, tree: FileTree) throws {
        guard scopes.count == 1, actions.count == updates.count, text.isEmpty, validName(live.name) else {
            throw file.error(0, "invalid snapshot screen or bindings")
        }
        schema = [70,84,83,51, minor,0,0,0, UInt8(live.slots.count),0,UInt8(actions.count),
                  UInt8(live.name.utf8.count), 0,0,0,0]
        schema += live.name.utf8
        for slot in live.slots {
            guard validName(slot.name) else { throw file.error(0, "invalid snapshot property name") }
            schema += [slot.isBool ? 2 : 1, UInt8(slot.name.utf8.count), 0, 0]
            let value: UInt64 = slot.isBool ? (tree.text(slot.initial) == "true" ? 1 : 0)
                : try tree.literal(slot.initial, .int, negative: false, target: .wasm).1
            withUnsafeBytes(of: value.littleEndian) { schema.append(contentsOf: $0) }
            schema += slot.name.utf8
        }
        for (index, id) in actions.enumerated() {
            let mask = updates[index].reduce(UInt32(0)) { $0 | (1 << targets[$1]) }
            withUnsafeBytes(of: id.littleEndian) { schema.append(contentsOf: $0) }
            withUnsafeBytes(of: mask.littleEndian) { schema.append(contentsOf: $0) }
            schema += [1,0,0,0,0,0,0,0]
        }
        guard schema.count <= 8192 else { throw file.error(0, "snapshot schema exceeds 8 KiB") }
        schema[6] = UInt8(truncatingIfNeeded: schema.count)
        schema[7] = UInt8(schema.count >> 8)
    }

    mutating func viewOperation(_ op: ViewOperation, _ args: [UInt64]) throws {
        switch op {
        case .screen: try append(0, args)
        case .stack:
            guard abs(Double(bitPattern: args[3])) <= 65_536 else { throw file.error(0, "invalid stack spacing") }
            try append(3, args)
        case .end: try append(4)
        case .text: try append(5, args)
        case .beginKey: try append(6)
        case .keyLiteral: try append(7)
        case .keyInt: try append(8, [0], slot: Int(args[0]))
        case .endKey: try append(9)
        case .font: try append(10, args)
        case .color: try append(11, args)
        case .button: try append(12, args)
        case .buttonStyle: try append(13, args)
        case .expandBoth: try append(14)
        case .inset: try append(15)
        case .navigationTitle: try append(16)
        case .depthStack: try append(25, args)
        default: throw file.error(0, "unsupported snapshot operation '\(op.rawValue)'")
        }
    }

    mutating func append(_ op: UInt8, _ args: [UInt64] = [], slot: Int? = nil, inverted: Bool = false) throws {
        if op >= 26 { minor = 1 }
        var values = args
        switch op {
        case 3, 5, 6, 12, 18, 25, 28:
            let parent = scopes.count - 1
            scopes[parent].child += 1
            last = scopes[parent].id &* 1_099_511_628_211 ^ (scopes[parent].child << 8) ^ UInt64(op)
            guard last != 0, used.insert(last).inserted else { throw file.error(0, "snapshot node ID collision") }
            if op == 12 {
                let id = UInt32(truncatingIfNeeded: last ^ (last >> 32))
                guard id != 0, !actions.contains(id), args.first == UInt64(actions.count) else {
                    throw file.error(0, "ambiguous snapshot action")
                }
                actions.append(id)
                values = [UInt64(id)]
            }
            if op != 5 && op != 12 && op != 28 {
                guard scopes.count <= 32 else { throw file.error(0, "snapshot nesting exceeds 32") }
                scopes.append(Scope(id: last))
            }
        case 4, 9, 20:
            guard scopes.count > 1 else { throw file.error(0, "unbalanced snapshot") }
            last = scopes.removeLast().id
        case 19:
            last = scopes[scopes.count - 1].id
            // The second arm owns a disjoint sibling range.
            scopes[scopes.count - 1].child = 1 << 20
        default: break
        }
        size += 12 + values.count * 8 + text.count
        // Bound even the sum of mutually exclusive branches. A successful
        // compile can never run out of output space after a state change.
        guard records.count < 1024, size <= 49_152, text.count <= 32_768 else {
            throw file.error(0, "snapshot exceeds its operation or byte limit")
        }
        var bytes: [UInt8] = [op, UInt8(values.count), UInt8(truncatingIfNeeded: text.count), UInt8(text.count >> 8)]
        withUnsafeBytes(of: last.littleEndian) { bytes.append(contentsOf: $0) }
        for value in values { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
        bytes += text
        text = []
        records.append(Record(opcode: op, bytes: bytes, slot: slot, inverted: inverted))
    }
}

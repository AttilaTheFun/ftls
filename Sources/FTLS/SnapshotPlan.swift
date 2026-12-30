import FTLSCore

/// FTV3 structural sites are assigned while checking both arms. No
/// runtime counter, source offset or displayed value participates in an ID.
struct SnapshotPlan: Sendable {
    enum Source: Sendable {
        case computed(Int)
        case state(Int), field(Int), constant(UInt64), contains(slot: Int, key: UInt64), equalsTag(slot: Int, tag: UInt64)
    }
    // The renderer uses up to seven i32 locals for cursors and bounds.
    // Layout temporaries follow them and never occupy host memory.
    static let rendererLocals = 7
    struct Search: Sendable {
        let match: Int
        let result: Int
        let field: Int?
        let fallback: UInt64
    }
    struct RowLayout: Sendable {
        let record: Int
        let code: Range<Int>
        let fields: [(field: Int, set: Int?, slot: Int)]
        var search: Search?
    }

    struct Layout: Sendable {
        struct Row: Sendable {
            let fields: [(field: Int, set: Int?, slot: Int)]
            let instructions: [UInt8]
            let search: Search?
        }
        let declarations: [UInt8]
        let instructions: [UInt8]
        let rows: [Int: Row]
    }
    var layout: Layout?

    struct Component: Sendable {
        enum Source: Sendable { case memory(Int), computed(Int) }
        let argument: Int
        let source: Source
    }
    struct Record: Sendable {
        let opcode: UInt8
        let bytes: [UInt8]
        let source: Source?
        let inverted: Bool
        let components: [Component]
    }

    private struct Scope: Sendable {
        let id: UInt64
        var child: UInt64 = 0
    }

    private var scopes = [Scope(id: 1)]
    private var last: UInt64 = 1
    private var used: Set<UInt64> = [1]
    private var size = 16
    private var rowStart: Int?
    private var staticPrefixes: Set<UInt32> = [0]
    private var dynamicPrefixes: Set<UInt32> = []
    private(set) var loops: [Range<Int>] = []
    struct Partition: Sendable {
        let field: Int
        let inverted: Bool
    }
    private(set) var partitions: [Int: Partition] = [:]
    private(set) var maximumRows = 32
    private(set) var fieldLimits: [UInt64] = []
    let sizes: Set<Int>
    let vector: (slot: Int, key: Int)?
    var text: [UInt8] = []
    private(set) var viewport = false
    private(set) var minor: UInt8 = 0
    private(set) var schema: [UInt8] = []
    private(set) var records: [Record] = []
    private(set) var actions: [UInt32] = []
    private(set) var rowEdits: [Int: RowEdit] = [:]
    private(set) var replacements: [Int: [UInt64]] = [:]
    private(set) var optionalSlots: [(slot: Int, limit: UInt64)] = []
    private(set) var setSlot: Int?
    private(set) var writes: [Int: Write] = [:]
    let targets: [Int]
    let updates: [Range<Int>]
    let file: SourceFile

    init(_ view: FileTree.LiveView, file: SourceFile) {
        sizes = Set(view.slots.indices.filter { index in
            if case .size = view.slots[index].kind { return true }
            return false
        })
        vector = view.slots.enumerated().compactMap { index, slot in
            slot.record.map { (index, $0.key) }
        }.first
        if vector != nil { minor = 2 }
        if !sizes.isEmpty { minor = 3 }
        targets = view.targets
        updates = view.updates
        self.file = file
    }

    private func validName(_ name: String) -> Bool {
        name.utf8.count <= 128 && !name.isEmpty && name.utf8.enumerated().allSatisfy { i, c in
            c == 95 || (65...90).contains(c) || (97...122).contains(c) || (i > 0 && (48...57).contains(c))
        }
    }

    private mutating func describeCases(_ name: String, _ cases: [String]) {
        schema += name.utf8
        for item in cases {
            schema.append(UInt8(item.utf8.count))
            schema += item.utf8
        }
    }

    private mutating func describe(_ record: FileTree.LiveView.Record) throws {
        guard validName(record.name) else { throw file.error(0, "invalid record type name") }
        schema += [UInt8(record.name.utf8.count), UInt8(record.fields.count), UInt8(record.key), 32]
        schema += record.name.utf8
        for field in record.fields {
            guard validName(field.name) else { throw file.error(0, "invalid record field name") }
            let length = UInt8(field.name.utf8.count)
            switch field.type {
            case .int, .bool:
                let type: UInt8
                if case .int = field.type { type = 1 } else { type = 2 }
                fieldLimits.append(type == 1 ? UInt64(UInt32.max) : 1)
                schema += [type, length, 0, 0]
                schema += field.name.utf8
            case .optionalEnum(let name, let cases):
                guard validName(name), cases.allSatisfy(validName) else { throw file.error(0, "invalid enum name") }
                fieldLimits.append(UInt64(cases.count))
                schema += [9, length, UInt8(name.utf8.count), UInt8(cases.count)]
                schema += field.name.utf8
                describeCases(name, cases)
            }
        }
    }

    mutating func useViewport() {
        viewport = true
        minor = max(minor, 4)
    }

    private var inRange = false
    var insideRows: Bool { inRange || rowStart != nil }

    mutating func beginRange() throws {
        guard !inRange, rowStart == nil else { throw file.error(0, "unexpected nested ForEach") }
        let site = try nextSite(32)
        scopes.append(Scope(id: site))
        inRange = true
    }

    mutating func beginElement(_ key: Int32) {
        // Leave room for all 1024 siblings below each signed range key.
        scopes[scopes.count - 1].child = UInt64(UInt32(bitPattern: key)) << 16
    }

    mutating func endRange() {
        scopes.removeLast()
        inRange = false
    }

    mutating func beginRows(partition: Partition?) throws {
        guard !inRange, rowStart == nil, vector != nil else { throw file.error(0, "unexpected nested ForEach") }
        if let partition { partitions[records.count] = partition }
        rowStart = records.count
        let site = try nextSite(31)
        scopes.append(Scope(id: site))
    }

    mutating func endRows() throws {
        guard let start = rowStart, records.count > start else { throw file.error(0, "empty ForEach body") }
        loops.append(start..<records.count)
        scopes.removeLast()
        rowStart = nil
    }

    private mutating func nextSite(_ op: UInt8) throws -> UInt64 {
        let parent = scopes.count - 1
        scopes[parent].child += 1
        let id = scopes[parent].id &* 1_099_511_628_211 ^ (scopes[parent].child << 8) ^ UInt64(op)
        guard id != 0, used.insert(id).inserted else { throw file.error(0, "snapshot node ID collision") }
        if rowStart != nil {
            // Reserve the entire low half for the signed Int key. Check
            // namespace collisions across all sites and both branch arms.
            let prefix = UInt32(truncatingIfNeeded: id ^ (id >> 32))
            guard prefix != 0, dynamicPrefixes.insert(prefix).inserted else {
                throw file.error(0, "snapshot row ID collision")
            }
        } else {
            staticPrefixes.insert(UInt32(id >> 32))
        }
        return id
    }

    enum Write: Sendable {
        case tag(UInt64)
        case size(width: UInt64, height: UInt64)
        case members([UInt64])
        case insert(UInt64)
    }

    static func enumTag(_ value: NodeID, cases: [String], tree: FileTree) throws -> UInt64 {
        if tree[value].kind == .reference, tree.text(value) == "nil" { return 0 }
        guard tree[value].kind == .member, tree.children(value).isEmpty,
              tree.text(value) != "none", let tag = cases.firstIndex(of: tree.text(value)) else {
            throw tree.file.error(Int(tree[value].offset), "expected nil or an enum case")
        }
        return UInt64(tag + 1)
    }

    static func intCell(_ value: NodeID, tree: FileTree) throws -> UInt64 {
        let negative = tree[value].kind == .prefix && tree.text(value) == "-"
        let literal = negative ? tree.children(value).first! : value
        guard tree[literal].kind == .integer else {
            throw tree.file.error(Int(tree[value].offset), "expected Int literal")
        }
        let bits = try tree.literal(literal, .int, negative: negative, target: .wasm).1
        return UInt64(UInt32(truncatingIfNeeded: bits))
    }

    private func sizeValue(_ value: NodeID, tree: FileTree) throws -> Write {
        let args = tree.children(value)
        if tree[value].kind == .member, tree.text(value) == "zero",
           args.isEmpty || (tree[args.first!].kind == .reference && tree.text(args.first!) == "CGSize") {
            return .size(width: 0, height: 0)
        }
        guard tree[value].kind == .call, tree.text(value) == "CGSize", args.count == 2 else {
            throw file.error(Int(tree[value].offset), "expected .zero or CGSize(width:height:)")
        }
        func component(_ arg: NodeID, _ label: String) throws -> UInt64 {
            let offset = Int(tree[arg].offset)
            guard tree[arg].kind == .argument, tree.text(arg) == label, let id = tree.children(arg).first else {
                throw file.error(offset, "expected '\(label)' in CGSize")
            }
            let negative = tree[id].kind == .prefix && tree.text(id) == "-"
            let literal = negative ? tree.children(id).first! : id
            guard tree[literal].kind == .integer || tree[literal].kind == .floating else {
                throw file.error(offset, "expected a literal size")
            }
            let bits = try tree.literal(literal, .f64, negative: negative, target: .wasm).1
            guard abs(Double(bitPattern: bits)) <= 65_536 else { throw file.error(offset, "invalid size") }
            return bits
        }
        return try .size(width: component(args.first!, "width"), height: component(args.last!, "height"))
    }

    struct RowEdit: Sendable {
        // An absent index appends at the checked end of the current bank.
        let index: Source?
        let fields: [Source]
        // Five cursor and bounds locals precede scalar results in an action.
        static let scratchCount = 5
        let firstLocal: Int
        let forwarded: [Int]
    }

    private func rowEdit(_ mutation: NodeID, record: FileTree.LiveView.Record, live: FileTree.LiveView,
                         earlier: ArraySlice<Int>, tree: FileTree) throws -> RowEdit {
        // Each edit keeps its own scalar snapshots until the final commit.
        let firstLocal = earlier.indices.reduce(RowEdit.scratchCount) {
            $0 + (rowEdits[$1]?.forwarded.count ?? 0)
        }
        var forwarded: [Int] = []
        func input(_ id: NodeID, as expected: FileTree.LiveView.Record.Field) throws -> Source {
            let offset = Int(tree[id].offset)
            if tree[id].kind == .reference, tree.text(id) != "nil" {
                guard let slot = live.slots.firstIndex(where: { $0.name == tree.text(id) }) else {
                    throw file.error(offset, "expected a literal or a stored state value")
                }
                switch (expected, live.slots[slot].kind) {
                case (.int, .int), (.bool, .bool): break
                case (.optionalEnum(let a, let x), .optionalEnum(let b, let y)) where a == b && x == y: break
                default: throw file.error(offset, "state type does not match the record input")
                }
                if earlier.contains(slot) {
                    let position = forwarded.firstIndex(of: slot) ?? forwarded.count
                    if position == forwarded.count { forwarded.append(slot) }
                    return .computed(firstLocal + position)
                }
                return .state(slot)
            }
            return .constant(try literalField(id, as: expected, tree: tree))
        }
        let lhs = tree.children(mutation).first!
        let index = tree[mutation].kind == .assign ? try input(tree.children(lhs).last!, as: .int) : nil
        let element = tree.children(mutation).last!
        var fields = Array(repeating: Source.constant(0), count: record.fields.count)
        try memberwise(element, record: record, tree: tree) { field, value in
            fields[field] = try input(value, as: record.fields[field].type)
        }
        return RowEdit(index: index, fields: fields, firstLocal: firstLocal, forwarded: forwarded)
    }

    private func memberwise(_ element: NodeID, record: FileTree.LiveView.Record, tree: FileTree,
                            assign: (Int, NodeID) throws -> Void) throws {
        let offset = Int(tree[element].offset)
        guard tree[element].kind == .call, tree.text(element) == record.name else {
            throw file.error(offset, "expected a memberwise \(record.name) initializer")
        }
        var args = tree.children(element)[...]
        for (index, field) in record.fields.enumerated() {
            if case .fixedZero = record.initialization[index] { continue }
            guard let arg = args.first, tree[arg].kind == .argument, tree.text(arg) == field.name,
                  let value = tree.children(arg).first else {
                if case .defaultZero = record.initialization[index] { continue }
                throw file.error(offset, "expected argument '\(field.name)' in declaration order")
            }
            args = args.dropFirst()
            try assign(index, value)
        }
        guard args.isEmpty else { throw file.error(offset, "unexpected record argument") }
    }

    private func literalField(_ id: NodeID, as field: FileTree.LiveView.Record.Field, tree: FileTree) throws -> UInt64 {
        switch field {
        case .int: return try Self.intCell(id, tree: tree)
        case .bool:
            guard tree[id].kind == .boolean else { throw file.error(Int(tree[id].offset), "expected Bool literal") }
            return tree.text(id) == "true" ? 1 : 0
        case .optionalEnum(_, let cases): return try Self.enumTag(id, cases: cases, tree: tree)
        }
    }

    private func replacement(_ array: NodeID, record: FileTree.LiveView.Record,
                             tree: FileTree) throws -> [UInt64] {
        let elements = tree.children(array)
        guard elements.count <= maximumRows else {
            throw file.error(Int(tree[array].offset), "replacement exceeds the safe row count of \(maximumRows)")
        }
        var keys = Set<UInt64>()
        var result: [UInt64] = []
        for element in elements {
            var row = Array(repeating: UInt64(0), count: 8)
            try memberwise(element, record: record, tree: tree) { index, value in
                let position = Int(tree[value].offset)
                if tree[value].kind == .reference, tree.text(value) != "nil" {
                    throw file.error(position, "record fields require literals, cannot read '\(tree.text(value))'")
                }
                row[index] = try literalField(value, as: record.fields[index].type, tree: tree)
                if index == record.key, !keys.insert(row[index]).inserted {
                    throw file.error(position, "duplicate record id")
                }
            }
            result += row
        }
        return result
    }

    mutating func finish(_ live: FileTree.LiveView, tree: FileTree) throws {
        guard scopes.count == 1, actions.count == updates.count, text.isEmpty, validName(live.name) else {
            throw file.error(0, "invalid snapshot screen or bindings")
        }
        guard dynamicPrefixes.isDisjoint(with: staticPrefixes) else {
            throw file.error(0, "ambiguous snapshot row ID")
        }
        // Size already includes one copy of every loop, including both
        // conditional arms. Precompute the largest safe runtime count.
        if !loops.isEmpty {
            let perRow = loops.reduce(0) { $0 + $1.count }
            var bytes = 0
            for loop in loops { for record in records[loop] { bytes += record.bytes.count } }
            maximumRows = min(32, 1 + (1024 - records.count) / perRow, 1 + (49_152 - size) / bytes)
        }
        if let vector, let record = live.slots[vector.slot].record, !live.replacements.isEmpty {
            minor = max(minor, 5)
            for update in targets.indices {
                if let array = live.replacements[update] {
                    replacements[update] = try replacement(array, record: record, tree: tree)
                }
            }
        }
        func optionalTag(_ id: NodeID) throws -> UInt64 {
            switch tree.text(id) {
            case "nil": return 0
            case "false": return 1
            case "true": return 2
            default: throw file.error(Int(tree[id].offset), "invalid Bool? literal")
            }
        }
        for (index, slot) in live.slots.enumerated() {
            switch slot.kind {
            case .optionalBool: optionalSlots.append((index, 2))
            case .optionalEnum(_, let cases): optionalSlots.append((index, UInt64(cases.count)))
            case .intSet: setSlot = index
            default: break
            }
        }
        if !optionalSlots.isEmpty || setSlot != nil || !live.snapshotWrites.isEmpty { minor = 6 }
        for index in targets.indices {
            guard let mutation = live.snapshotWrites[index], let value = tree.children(mutation).last else { continue }
            let offset = Int(tree[value].offset)
            switch live.slots[targets[index]].kind {
            case .records(let record):
                guard let range = updates.first(where: { $0.contains(index) }) else {
                    throw file.error(offset, "missing record action")
                }
                rowEdits[index] = try rowEdit(mutation, record: record, live: live,
                                              earlier: targets[range.lowerBound..<index], tree: tree)
            case .optionalBool: writes[index] = .tag(try optionalTag(value))
            case .optionalEnum(_, let cases): writes[index] = .tag(try Self.enumTag(value, cases: cases, tree: tree))
            case .size: writes[index] = try sizeValue(value, tree: tree)
            case .intSet where tree[mutation].kind == .invoke:
                writes[index] = .insert(try Self.intCell(value, tree: tree))
            case .intSet:
                guard tree[value].kind == .array, tree.children(value).count <= 32 else {
                    throw file.error(offset, "expected up to 32 Int literals")
                }
                let members = try tree.children(value).map { try Self.intCell($0, tree: tree) }
                writes[index] = .members(Set(members).sorted { Int32(truncatingIfNeeded: $0) < Int32(truncatingIfNeeded: $1) })
            default: throw file.error(offset, "unexpected snapshot write")
            }
        }
        schema = [70,84,83,51, minor,0,0,0, UInt8(live.slots.count),viewport ? 2 : 0,UInt8(actions.count),
                  UInt8(live.name.utf8.count), 0,0,0,0]
        schema += live.name.utf8
        for slot in live.slots {
            guard validName(slot.name) else { throw file.error(0, "invalid snapshot property name") }
            let type: UInt8, value: UInt64
            switch slot.kind {
            case .int:
                type = 1
                value = try tree.literal(slot.initial, .int, negative: false, target: .wasm).1
            case .bool:
                type = 2
                value = tree.text(slot.initial) == "true" ? 1 : 0
            case .optionalBool:
                type = 5
                value = try optionalTag(slot.initial)
            case .optionalEnum(_, let cases):
                type = 9
                value = try Self.enumTag(slot.initial, cases: cases, tree: tree)
            case .intSet:
                type = 8
                value = 0
            case .records:
                type = 7
                value = 0
            case .size:
                type = 10
                value = 0
            }
            schema += [type, UInt8(slot.name.utf8.count), 0, 0]
            withUnsafeBytes(of: value.littleEndian) { schema.append(contentsOf: $0) }
            schema += slot.name.utf8
            if let record = slot.record { try describe(record) }
            if case .optionalEnum(let name, let cases) = slot.kind {
                guard validName(name), cases.allSatisfy(validName) else { throw file.error(0, "invalid enum name") }
                schema += [UInt8(name.utf8.count), UInt8(cases.count), 0, 0]
                describeCases(name, cases)
            }
        }
        if viewport {
            schema += [1,0,0,0,3,0,0,0, 2,0,0,0,3,0,0,0]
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
        case .keyInt: try append(8, [0], source: .state(Int(args[0])))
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

    mutating func append(_ op: UInt8, _ args: [UInt64] = [], source: Source? = nil,
                         inverted: Bool = false, components: [Component] = []) throws {
        if (35...37).contains(op) || (39...42).contains(op) || op == 48 { minor = max(minor, 6) }
        if op == 38 { minor = max(minor, 3) }
        if op >= 26 { minor = max(minor, 1) }
        var values = args
        switch op {
        case 3, 5, 6, 12, 18, 25, 28:
            last = try nextSite(op)
            if op == 12 {
                guard !inRange, rowStart == nil else { throw file.error(0, "buttons in ForEach are unsupported") }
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
        let wireID = rowStart == nil ? last : (last ^ (last >> 32)) << 32
        withUnsafeBytes(of: wireID.littleEndian) { bytes.append(contentsOf: $0) }
        for value in values { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
        bytes += text
        text = []
        records.append(Record(opcode: op, bytes: bytes, source: source, inverted: inverted,
                              components: components))
    }
}

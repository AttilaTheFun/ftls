extension Scalar {
    var wasm: UInt8 {
        switch self {
        case .f32: 0x7d
        case .f64: 0x7c
        case .i64, .u64: 0x7e
        case .void: 0x40
        default: 0x7f
        }
    }
}

private typealias Buffer = WasmBuffer

struct WasmBuffer: ~Copyable {
    var bytes: [UInt8] = []

    mutating func byte(_ byte: UInt8) { bytes.append(byte) }

    mutating func unsigned(_ value: Int) {
        var n = value
        while n >= 128 {
            byte(UInt8(truncatingIfNeeded: n) | 0x80)
            n >>= 7
        }
        byte(UInt8(n))
    }

    mutating func signed(_ value: Int64) {
        var n = value
        while n < -64 || n > 63 {
            byte(UInt8(truncatingIfNeeded: n) | 0x80)
            n >>= 7
        }
        byte(UInt8(truncatingIfNeeded: n) & 0x7f)
    }

    mutating func chunk(_ buffer: borrowing WasmBuffer) {
        unsigned(buffer.bytes.count)
        bytes.append(contentsOf: buffer.bytes)
    }

    mutating func section(_ tag: UInt8, _ buffer: borrowing WasmBuffer) {
        byte(tag)
        chunk(buffer)
    }

    mutating func literal(_ type: Scalar, _ bits: UInt64) {
        switch type {
        case .f32, .f64:
            byte(type == .f32 ? 0x43 : 0x44)
            var value = bits.littleEndian
            withUnsafeBytes(of: &value) { bytes.append(contentsOf: $0.prefix(type.bits / 8)) }
        case .i64, .u64:
            byte(0x42)
            signed(Int64(bitPattern: bits))
        default:
            byte(0x41)
            signed(Int64(Int32(truncatingIfNeeded: bits)))
        }
    }

    mutating func local(_ opcode: UInt8, _ index: Int) {
        byte(opcode)
        unsigned(index)
    }

    mutating func load(_ slot: Int, _ body: borrowing Body) {
        if body.packedCount > 0, let p = body.packed[slot] {
            local(0x20, body.locals.count + p.group)
            bytes += [0xfd, 0x1f, UInt8(p.lane)] // f32x4.extract_lane
        } else { local(0x20, slot) }
    }

    mutating func vector(_ first: Int, broadcast: Bool, body: borrowing Body) {
        if !broadcast, let p = body.packed[first], p.lane == 0 {
            local(0x20, body.locals.count + p.group)
            return
        }
        load(first, body)
        bytes += [0xfd, 0x13] // f32x4.splat
        if !broadcast {
            for i in 1..<4 {
                load(first + i, body)
                bytes += [0xfd, 0x20, UInt8(i)] // f32x4.replace_lane
            }
        }
    }

    mutating func packed(_ op: PackedOperation, _ body: borrowing Body) {
        vector(Int(op.left), broadcast: op.broadcastLeft, body: body)
        vector(Int(op.right), broadcast: op.broadcastRight, body: body)
        byte(0xfd)
        switch op.op {
        case .add: unsigned(0xe4)
        case .sub: unsigned(0xe5)
        case .mul: unsigned(0xe6)
        case .div: unsigned(0xe7)
        default: preconditionFailure("invalid packed operation")
        }
        local(0x21, body.locals.count + Int(op.group))
    }

    mutating func register(_ s: Signature, in signatures: inout [Signature: Int]) -> Int {
        if let slot = signatures[s] { return slot }
        let slot = signatures.count
        signatures[s] = slot
        byte(0x60)
        unsigned(s.parameters.count)
        for type in s.parameters { byte(type.wasm) }
        unsigned(s.resultCount)
        for i in 0..<s.resultCount { byte(s.resultType(i).wasm) }
        return slot
    }

    // Private mutable i32 global 0. Check before subtracting so a
    // trapped instance remains exhausted, even when called again.
    mutating func consumeFuel() {
        bytes += [0x23, 0, 0x45] // global.get 0, i32.eqz
        trapIf()
        bytes += [0x23, 0, 0x41, 1, 0x6b, 0x24, 0] // fuel -= 1
    }

    mutating func trapIf() {
        // if { unreachable }
        bytes.append(contentsOf: [0x04, 0x40, 0x00, 0x0b])
    }
}

// One fixed, unshared memory for the host and the adapter. Scalar Swift
// functions have no access to memory. Each row yields one f32.
private struct FloatBatch {
    static let pages: UInt8 = 2
    let slot: Int
    let arity: Int

    func body(metered: Bool) -> Buffer {
        var b = Buffer()
        let stride = 4 * arity
        let capacity = Int(Self.pages) * 65536 / (stride + 4)
        // Local 0 is the count. Locals 1 and 2 hold the row and output base.
        b.bytes = [1, 2, 0x7f]
        if metered { b.consumeFuel() }
        b.local(0x20, 0)
        b.literal(.i32, UInt64(capacity))
        b.byte(0x4b) // i32.gt_u rejects negative counts before address math
        b.trapIf()
        b.local(0x20, 0)
        b.literal(.i32, UInt64(stride))
        b.byte(0x6c) // count * stride
        b.local(0x21, 2)
        b.bytes += [0x02, 0x40, 0x03, 0x40] // block, loop
        if metered { b.consumeFuel() }
        b.local(0x20, 1)
        b.local(0x20, 0)
        b.bytes += [0x4f, 0x0d, 1] // break when row >= count
        b.local(0x20, 2)
        b.local(0x20, 1)
        b.bytes += [0x41, 4, 0x6c, 0x6a] // output base + row * 4
        for column in 0..<arity {
            b.local(0x20, 1)
            b.literal(.i32, UInt64(stride))
            b.bytes += [0x6c, 0x2a, 2] // f32.load at row * stride + offset
            b.unsigned(column * 4)
        }
        b.local(0x10, slot)
        b.bytes += [0x38, 2, 0] // f32.store
        b.local(0x20, 1)
        b.bytes += [0x41, 1, 0x6a] // row += 1
        b.local(0x21, 1)
        b.bytes += [0x0c, 0, 0x0b, 0x0b] // continue, end loop, end block
        b.local(0x20, 2)
        b.byte(0x0b)
        return b
    }
}

struct WebAssembly: ~Copyable {
    private var module = Buffer()
    private var code = Buffer()
    private let definitionCount: Int
    private let importCount: Int
    private let metered: Bool
    private let batch: FloatBatch?
    private let sharedPlan: [UInt8]?
    private let invocationFuel: UInt32?
    private var arities: [Int] = []

    var header: [UInt8] { module.bytes }

    init(_ index: Index, configuration: Configuration, includeHeader: Bool, cachedHeader: [UInt8]?) {
        sharedPlan = index.values?.sharedPlan
        let fuel = configuration.wasmFuel
        metered = fuel != nil
        definitionCount = index.declarations.count
        importCount = index.values?.imports.count ?? 0
        guard index.target == .wasm, includeHeader else {
            batch = nil
            invocationFuel = nil
            return
        }
        // validateBatch has verified the export, its arity and absence of imports.
        batch = configuration.wasmFloatBatch.map { entry in
            let slot = index.declarations.firstIndex { $0.symbol.utf8.elementsEqual(entry.name.utf8) }!
            return FloatBatch(slot: slot, arity: entry.parameters.count)
        }
        // Only host calls enter a refill wrapper. Guest calls, including
        // recursive calls, still target the original metered definitions.
        invocationFuel = configuration.wasmFuelPerCall ? fuel : nil
        if invocationFuel != nil { arities = index.declarations.map { $0.signature.parameters.count } }
        let count = definitionCount + arities.count + (batch == nil ? 0 : 1)
        code.unsigned(count)
        if let cachedHeader {
            module.bytes = cachedHeader
            return
        }
        module.bytes = [0, 0x61, 0x73, 0x6d, 1, 0, 0, 0]
        var types = Buffer(), functions = Buffer(), exports = Buffer()
        var signatures: [Signature: Int] = [:]
        var imports = Buffer()
        imports.unsigned(importCount)
        for item in index.values?.imports ?? [] {
            imports.bytes += [3, 101, 110, 118] // "env"
            imports.unsigned(item.symbol.utf8.count)
            imports.bytes += item.symbol.utf8
            imports.byte(0)
            imports.unsigned(types.register(item.signature, in: &signatures))
        }
        functions.unsigned(count)
        let visible = index.declarations.count { !$0.hidden }
        exports.unsigned(visible + (batch == nil ? 0 : 2) + (sharedPlan == nil ? 0 : 1))
        for (slot, decl) in index.declarations.enumerated() {
            functions.unsigned(types.register(decl.signature, in: &signatures))
            if decl.hidden { continue }
            let name = decl.symbol.utf8
            exports.unsigned(name.count)
            exports.bytes.append(contentsOf: name)
            exports.byte(0)
            exports.unsigned(slot + importCount + arities.count)
        }
        if invocationFuel != nil {
            for decl in index.declarations {
                functions.unsigned(types.register(decl.signature, in: &signatures))
            }
        }
        if batch != nil {
            let signature = Signature(parameters: [.i32], result: .i32)
            functions.unsigned(types.register(signature, in: &signatures))
            let map = WasmEntryPoint.mapExport.utf8
            exports.unsigned(map.count)
            exports.bytes += map
            exports.byte(0)
            exports.unsigned(definitionCount)
        }
        if sharedPlan != nil {
            exports.bytes += [6] + Array("memory".utf8) + [2, 0]
        }
        if batch != nil {
            let memory = WasmEntryPoint.memoryExport.utf8
            exports.unsigned(memory.count)
            exports.bytes += memory
            exports.bytes += [2, 0] // memory 0
        }
        var table = Buffer()
        table.unsigned(signatures.count)
        table.bytes.append(contentsOf: types.bytes)
        module.section(1, table)
        if importCount > 0 { module.section(2, imports) }
        module.section(3, functions)
        if batch != nil || sharedPlan != nil {
            let pages: UInt8 = batch == nil ? 1 : FloatBatch.pages
            var memory = Buffer()
            memory.bytes = [1, 1, pages, pages]
            module.section(5, memory)
        }
        if let fuel {
            var globals = Buffer()
            globals.bytes = [1, 0x7f, 1, 0x41] // one mutable i32, i32.const
            globals.signed(Int64(Int32(bitPattern: fuel)))
            globals.byte(0x0b)
            module.section(6, globals)
        }
        module.section(7, exports)
    }

    var codeOffset: Int { code.bytes.count }

    func copyBodies(from offset: Int) -> [UInt8] {
        Array(code.bytes[offset...])
    }

    mutating func reuse(_ bytes: ArraySlice<UInt8>) {
        code.bytes.append(contentsOf: bytes)
    }

    mutating func append(_ body: borrowing Body, parameters: Int, callSlots: [Int]? = nil) {
        code.chunk(Self.function(body, parameters: parameters, metered: metered,
                                 definitionCount: definitionCount, importCount: importCount, callSlots: callSlots))
    }

    static func function(_ body: borrowing Body, parameters: Int, metered: Bool,
                         definitionCount: Int, importCount: Int, callSlots: [Int]? = nil) -> WasmBuffer {
        var instructions = Buffer()
        if metered { instructions.consumeFuel() }
        // Lazily allocate three reusable scratch slots per integer width.
        var slots = ScratchSlots(next: body.locals.count + body.packedCount)
        Self.encode(body, into: &instructions, slots: &slots, metered: metered,
                    definitionCount: definitionCount, importCount: importCount, callSlots: callSlots)
        var function = declarations(body, parameters: parameters, slots: slots)
        function.bytes.append(contentsOf: instructions.bytes)
        function.byte(0x0b)
        return function
    }

    // Embed a bounded straight-line computation in the snapshot renderer.
    // Inputs are read after validation and results stay in Wasm locals.
    static func snapshotLayout(_ body: borrowing Body, inputs: [(address: Int, slot: Int)],
                               rows: [SnapshotPlan.RowLayout]) -> SnapshotPlan.Layout {
        var instructions = Buffer()
        for input in inputs {
            instructions.literal(.i32, UInt64(input.address))
            if body.locals[input.slot] == .f64 { instructions.bytes += [0x2b,3,0] }
            else { instructions.bytes += [0x28,2,0] }
            instructions.local(0x21, input.slot)
        }
        var slots = ScratchSlots(next: body.locals.count)
        // A row can depend on outer dimensions, never the reverse. Keep
        // one local namespace and run only the row's slice inside its loop.
        var start = 0
        var programs: [Int: SnapshotPlan.Layout.Row] = [:]
        for row in rows {
            encode(body, into: &instructions, slots: &slots, metered: false, definitionCount: 0,
                   importCount: 0, range: start..<row.code.lowerBound)
            var loop = Buffer()
            encode(body, into: &loop, slots: &slots, metered: false, definitionCount: 0,
                   importCount: 0, range: row.code)
            programs[row.record] = .init(fields: row.fields, instructions: loop.bytes, search: row.search)
            start = row.code.upperBound
        }
        encode(body, into: &instructions, slots: &slots, metered: false, definitionCount: 0,
               importCount: 0, range: start..<body.code.count)
        let locals = declarations(body, parameters: 0, slots: slots)
        return .init(declarations: locals.bytes, instructions: instructions.bytes, rows: programs)
    }

    private static func declarations(_ body: borrowing Body, parameters: Int, slots: ScratchSlots) -> Buffer {
        var function = Buffer()
        let locals = body.locals.dropFirst(parameters)
        var groups = (slots.i32 == nil ? 0 : 1) + (slots.i64 == nil ? 0 : 1) + (body.packedCount == 0 ? 0 : 1)
        var last: UInt8 = 0
        for local in locals where local.wasm != last {
            last = local.wasm
            groups += 1
        }
        function.unsigned(groups)
        var start = locals.startIndex
        while start < locals.endIndex {
            let type = locals[start].wasm
            var end = start + 1
            while end < locals.endIndex && locals[end].wasm == type { end += 1 }
            function.unsigned(end - start)
            function.byte(type)
            start = end
        }
        if body.packedCount > 0 {
            function.unsigned(body.packedCount)
            function.byte(0x7b) // v128
        }
        slots.declare(in: &function)
        return function
    }

    private static func encode(_ body: borrowing Body, into instructions: inout Buffer,
                               slots: inout ScratchSlots, metered: Bool, definitionCount: Int, importCount: Int,
                               range: Range<Int>? = nil, callSlots: [Int]? = nil) {
        var conditionals = 0
        var loops: [Int] = []
        for position in range ?? body.code.indices {
            let op = body.code[position]
            switch op {
            case .literal(let type, let value): instructions.literal(type, value)
            case .get(let i): instructions.load(i, body)
            case .packed(let op): instructions.packed(op, body)
            case .set(let i): instructions.local(0x21, i)
            case .optionalCallback, .callRecordCallback: preconditionFailure("class callbacks require Linux ARM64")
            case .witnessBool, .witnessString, .borrowedLoad: preconditionFailure("Swift native ABI requires Linux ARM64")
            case .call(let i):
                let slot = callSlots?[i] ?? (i < definitionCount ? i + importCount : i - definitionCount)
                instructions.local(0x10, slot)
            case .exit: instructions.byte(0x0f)
            case .select: instructions.byte(0x1b)
            case .drop: instructions.byte(0x1a)
            case .unreachable: instructions.byte(0)
            case .not: instructions.byte(0x45)
            case .branch:
                conditionals += 1
                instructions.bytes += [0x04, 0x40]
            case .booleanBranch:
                conditionals += 1
                instructions.bytes += [0x04, 0x7f]
            case .alternate: instructions.byte(0x05)
            case .end:
                conditionals -= 1
                instructions.byte(0x0b)
            case .loop:
                loops.append(conditionals)
                instructions.bytes += [0x02, 0x40, 0x03, 0x40]
                if metered { instructions.consumeFuel() }
            case .test: instructions.bytes += [0x45, 0x0d, 1]
            case .breakLoop, .continueLoop:
                // The inner loop label continues. Its enclosing block exits.
                var depth = conditionals - loops.last!
                if case .breakLoop = op { depth += 1 }
                instructions.local(0x0c, depth)
            case .repeatLoop:
                loops.removeLast()
                instructions.bytes += [0x0c, 0, 0x0b, 0x0b]
            case .convert(let from, let to):
                if from.integer && to.integer {
                    if from.bits == 64 && to.bits < 64 { instructions.byte(0xa7) }
                    if from.bits < 64 && to.bits == 64 { instructions.byte(from.signed ? 0xac : 0xad) }
                    instructions.narrow(to)
                } else if from.floating && to.integer {
                    // Wasm truncates toward zero, then traps on overflow or NaN.
                    var opcode: UInt8 = to.bits == 64 ? 0xae : 0xa8
                    if from == .f64 { opcode += 2 }
                    if !to.signed { opcode += 1 }
                    instructions.byte(opcode)
                } else if from.floating {
                    instructions.byte(to == .f32 ? 0xb6 : 0xbb)
                } else {
                    var opcode: UInt8 = to == .f32 ? 0xb2 : 0xb7
                    if from.bits == 64 { opcode += 2 }
                    if !from.signed { opcode += 1 }
                    instructions.byte(opcode)
                }
            case .absolute(let type): instructions.byte(type == .f32 ? 0x8b : 0x99)
            case .squareRoot(let type): instructions.byte(type == .f32 ? 0x91 : 0x9f)
            case .negate(let type):
                if type.floating {
                    instructions.byte(type == .f32 ? 0x8c : 0x9a)
                } else {
                    instructions.literal(type, UInt64.max)
                    instructions.checked(.mul, type, slots.reserve(type))
                }
            case .binary(let op, let type):
                if type.floating || op.comparison {
                    instructions.byte(op.opcode(type))
                } else if op.bitwise || [.wrapAdd, .wrapSub, .wrapMul].contains(op) {
                    instructions.byte(op.opcode(type))
                    instructions.narrow(type)
                } else if op == .div && type.bits >= 32 || op == .rem && !type.signed {
                    instructions.byte(op.opcode(type))
                } else {
                    instructions.checked(op, type, slots.reserve(type))
                }
            }
        }
    }

    // Keep both widths inline on systems predating the Swift 6.2 standard library.
    private struct ScratchSlots {
        var next: Int
        var i32: Int?
        var i64: Int?

        mutating func reserve(_ type: Scalar) -> Int {
            let wide = type.bits == 64
            if let slot = wide ? i64 : i32 { return slot }
            let slot = next
            if wide { i64 = slot } else { i32 = slot }
            next += 3
            return slot
        }

        func declare(in function: inout Buffer) {
            if let i32, i32 < (i64 ?? Int.max) { function.bytes += [3, 0x7f] }
            if i64 != nil { function.bytes += [3, 0x7e] }
            if let i32, let i64, i32 > i64 { function.bytes += [3, 0x7f] }
        }
    }

    consuming func finishChunk() -> [UInt8] { code.bytes }

    consuming func finish() -> [UInt8] {
        // The adapter belongs to the final module, never a cached file or worker chunk.
        if let invocationFuel {
            for (slot, arity) in arities.enumerated() {
                var wrapper = Buffer()
                wrapper.byte(0) // no locals
                wrapper.literal(.i32, UInt64(invocationFuel))
                wrapper.bytes += [0x24, 0] // global.set 0
                for i in 0..<arity {
                    wrapper.byte(0x20) // local.get
                    wrapper.unsigned(i)
                }
                wrapper.byte(0x10) // call
                wrapper.unsigned(slot)
                wrapper.byte(0x0b)
                code.chunk(wrapper)
            }
        }
        if let batch { code.chunk(batch.body(metered: metered)) }
        module.section(10, code)
        if let sharedPlan {
            var data = Buffer()
            data.bytes = [1, 0, 0x41, 0, 0x0b] // one active segment at address zero
            data.unsigned(sharedPlan.count)
            data.bytes += sharedPlan
            module.section(11, data)
        }
        return module.bytes
    }
}

private extension Binary {
    func opcode(_ type: Scalar) -> UInt8 {
        if type.floating {
            let base: UInt8 = type == .f32 ? 0x5b : 0x61
            switch self {
            case .eq: return base
            case .ne: return base + 1
            case .lt: return base + 2
            case .gt: return base + 3
            case .le: return base + 4
            case .ge: return base + 5
            case .add: return type == .f32 ? 0x92 : 0xa0
            case .sub: return type == .f32 ? 0x93 : 0xa1
            case .mul: return type == .f32 ? 0x94 : 0xa2
            case .div: return type == .f32 ? 0x95 : 0xa3
            default: preconditionFailure("invalid floating operation")
            }
        }
        let comparison: UInt8 = type.bits == 64 ? 0x51 : 0x46
        let ordered = comparison + (type.signed ? 2 : 3)
        let arithmetic: UInt8 = type.bits == 64 ? 0x7c : 0x6a
        switch self {
        case .eq: return comparison
        case .ne: return comparison + 1
        case .lt: return ordered
        case .gt: return ordered + 2
        case .le: return ordered + 4
        case .ge: return ordered + 6
        case .add, .wrapAdd: return arithmetic
        case .sub, .wrapSub: return arithmetic + 1
        case .mul, .wrapMul: return arithmetic + 2
        case .div: return arithmetic + (type.signed ? 3 : 4)
        case .rem: return arithmetic + (type.signed ? 5 : 6)
        case .bitAnd: return arithmetic + 7
        case .bitOr: return arithmetic + 8
        case .bitXor: return arithmetic + 9
        case .shl: return arithmetic + 10
        case .shr: return arithmetic + (type.signed ? 11 : 12)
        default: preconditionFailure("logical operators must be lowered to control flow")
        }
    }
}

private extension Buffer {
    mutating func narrow(_ type: Scalar) {
        guard type.bits < 32 else { return }
        if type.signed { byte(type.bits == 8 ? 0xc0 : 0xc1) }
        else {
            literal(type, (1 << type.bits) - 1)
            byte(0x71)
        }
    }

    /// Stack input [a, b], output [r]. Preserve left-to-right evaluation,
    /// including trapping expressions and nested calls.
    mutating func checked(_ op: Binary, _ t: Scalar, _ a: Int) {
        let b = a + 1, r = a + 2
        local(0x21, b)
        local(0x22, a)
        local(0x20, b)
        byte(op.opcode(t))
        local(0x21, r)
        if op == .rem {
            // Wasm rem_s returns zero on min % -1. Swift traps.
            local(0x20, a)
            literal(t, UInt64.max << (t.bits - 1))
            byte(Binary.eq.opcode(t))
            local(0x20, b)
            literal(t, UInt64.max)
            byte(Binary.eq.opcode(t))
            byte(0x71)
            trapIf()
        } else if t.bits < 32 {
            // The full product of two narrow values fits the i32 bit pattern.
            local(0x20, r)
            narrow(t)
            local(0x20, r)
            byte(Binary.ne.opcode(t))
            trapIf()
        } else if op == .mul {
            // For nonzero b, division must recover a. Signed min / -1
            // traps directly, covering the one overflowing inverse.
            local(0x20, b)
            byte(t.bits == 64 ? 0x50 : 0x45)
            bytes += [0x04, 0x40, 0x05]
            local(0x20, r)
            local(0x20, b)
            byte(Binary.div.opcode(t))
            local(0x20, a)
            byte(Binary.ne.opcode(t))
            trapIf()
            byte(0x0b)
        } else if t.signed {
            // Overflow when the sign bit of (a ^ r) & (b ^ r) is set
            // for addition, or (a ^ r) & (a ^ b) for subtraction.
            let xor: UInt8 = t.bits == 64 ? 0x85 : 0x73
            local(0x20, a)
            local(0x20, r)
            byte(xor)
            local(0x20, b)
            local(0x20, op == .add ? r : a)
            byte(xor)
            byte(t.bits == 64 ? 0x83 : 0x71)
            literal(t, 0)
            byte(Binary.lt.opcode(t))
            trapIf()
        } else {
            local(0x20, op == .add ? r : a)
            local(0x20, op == .add ? a : b)
            byte(Binary.lt.opcode(t))
            trapIf()
        }
        local(0x20, r)
    }
}

extension WebAssembly {
    // Restore literal arguments first, then evaluate any dynamic fields
    // against the same read-only snapshot in the generated function.
    static func modifiers(version: UInt32, table: ModifierTable, fuel: UInt32, inputs: Int,
                          choice: (condition: Body, alternate: ModifierTable)? = nil) -> [UInt8] {
        var module = Buffer()
        module.bytes = [0, 0x61, 0x73, 0x6d, 1, 0, 0, 0]
        var types = Buffer(), functions = Buffer(), memory = Buffer()
        types.bytes = [1, 0x60, UInt8(inputs)]
        types.bytes += Array(repeating: Scalar.f32.wasm, count: inputs)
        types.bytes += [1, 0x7e] // (...) -> i64
        functions.bytes = [1, 0]
        memory.bytes = [1, 1, 1, 1] // one fixed page
        module.section(1, types)
        module.section(3, functions)
        module.section(5, memory)
        var globals = Buffer()
        globals.bytes = [1, 0x7f, 1]
        globals.literal(.i32, UInt64(fuel))
        globals.byte(0x0b)
        module.section(6, globals)
        var exports = Buffer()
        exports.unsigned(2)
        let apply = inputs == 0 ? "ftls_apply1" : "ftls_apply2"
        for (name, kind) in [("ftls_ops1", UInt8(2)), (apply, UInt8(0))] {
            exports.unsigned(name.utf8.count)
            exports.bytes += name.utf8
            exports.bytes += [kind, 0]
        }
        module.section(7, exports)
        var count = Buffer()
        count.unsigned(1)
        module.section(12, count)
        var body = Buffer(), code = Buffer()
        var slots = ScratchSlots(next: inputs)
        body.consumeFuel()
        func emit(_ selected: ModifierTable, offset: Int) {
            body.literal(.i32, 0)
            body.literal(.i32, UInt64(offset))
            body.literal(.i32, UInt64(selected.words.count * 4))
            body.bytes += [0xfc, 8, 0, 0] // memory.init 0
            for field in selected.computed {
                body.literal(.i32, UInt64(field.word * 4))
                encode(field.expression, into: &body, slots: &slots, metered: true, definitionCount: 0, importCount: 0)
                body.bytes += [0x38, 2, 0] // f32.store
            }
            body.literal(.i64, UInt64(version) << 32 | UInt64(selected.words.count / 8))
        }
        // The predicate selects one passive data range. Only its fields
        // are evaluated. Both alternatives use the existing output ABI.
        var words = table.words
        if let choice {
            encode(choice.condition, into: &body, slots: &slots, metered: true, definitionCount: 0, importCount: 0)
            body.bytes += [0x04, 0x7e] // if (result i64)
            emit(table, offset: 0)
            body.byte(0x05)
            emit(choice.alternate, offset: words.count * 4)
            body.byte(0x0b)
            words += choice.alternate.words
        } else {
            emit(table, offset: 0)
        }
        body.byte(0x0b)
        var function = Buffer()
        function.unsigned((slots.i32 == nil ? 0 : 1) + (slots.i64 == nil ? 0 : 1))
        slots.declare(in: &function)
        function.bytes += body.bytes
        code.unsigned(1)
        code.chunk(function)
        module.section(10, code)
        var data = Buffer()
        data.bytes = [1, 1] // one passive segment
        data.unsigned(words.count * 4)
        for word in words {
            var little = word.littleEndian
            withUnsafeBytes(of: &little) { data.bytes.append(contentsOf: $0) }
        }
        module.section(11, data)
        return module.bytes
    }
}

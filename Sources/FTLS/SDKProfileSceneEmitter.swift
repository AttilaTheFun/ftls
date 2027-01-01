#if !os(WASI)
/// One capture-free callback. Its temporaries are disjoint from the
/// initializer's, and can be reused only after the previous invocation.
struct SceneEmitter {
    struct Slot {
        let tag, address: Int
    }
    let profile: SDKProfile
    let families: SDKProfileFamilies
    var next: Int
    var bindings = [SDKProfile.Binding]()

    mutating func reserve(_ count: Int, alignment: Int = 4) throws -> Int {
        let start = (next + alignment - 1) / alignment * alignment
        guard start + count <= profile.index.dataStart + profile.index.dataBytes else {
            throw SDKProfile.Failure.range("scene temporary storage")
        }
        next = start + count
        return start
    }

    mutating func call(_ symbol: String, _ b: inout WasmBuffer) throws {
        guard let signature = profile.base.functions[symbol] else { throw SDKProfile.Failure.invalid(symbol) }
        b.byte(0x10)
        if let slot = bindings.firstIndex(where: { $0.symbol == symbol }) {
            b.unsigned(slot)
        } else {
            b.unsigned(bindings.count)
            bindings.append(.init(symbol: symbol, signature: signature))
        }
    }

    mutating func destroy(_ slot: Slot, _ b: inout WasmBuffer) throws {
        b.constant32(slot.tag)
        b.constant32(5)
        b.constant32(slot.address)
        b.constant32(slot.address)
        try call("family_value", &b)
        b.byte(0x1a)
    }

    mutating func emit(_ expression: SceneProgram.Expression, _ b: inout WasmBuffer,
                       builder: Bool = false) throws -> Slot {
        guard let tag = families.values.firstIndex(where: { $0.name == expression.type }),
              let layout = families.values[tag].layout else { throw SDKProfile.Failure.invalid(expression.type) }
        let address = try reserve(layout.stride, alignment: layout.alignment)
        switch expression {
        case .text(let utf8):
            let bytes = try reserve(max(1, utf8.count))
            for (i, byte) in utf8.enumerated() {
                b.constant32(bytes + i)
                b.constant32(Int(byte))
                b.bytes += [0x3a, 0, 0] // store8
            }
            b.constant32(address)
            b.constant32(bytes)
            b.constant32(utf8.count)
            try call("family_string", &b)
        case .lanes(_, let lanes):
            guard layout.stride == lanes.count * 4, layout.alignment >= 4 else {
                throw SDKProfile.Failure.invalid(expression.type)
            }
            for (i, lane) in lanes.enumerated() {
                b.store32(address + i * 4, Int(Int32(bitPattern: lane.bitPattern)))
            }
        case .call(let entry, let operands):
            let pointers = try reserve(max(1, operands.count) * 4)
            var live = [Slot]()
            let skip = entry.receiver == nil ? 0 : 1
            var mask = builder ? 1 << (entry.parameters.count - 1) : 0
            for (i, operand) in operands.enumerated() {
                if let operand {
                    let value = try emit(operand, &b)
                    live.append(value)
                    b.store32(pointers + 4 * i, value.address)
                    if i >= skip { mask |= 1 << (i - skip) }
                } else {
                    b.store32(pointers + 4 * i, 0)
                }
            }
            b.constant32(address)
            b.constant32(pointers)
            b.constant32(mask)
            if builder {
                b.bytes += [0x41, 1, 0x24, 1] // active only across this SDK call
                b.constant32(profile.index.tableStart)
                b.bytes += [0x23, 2]
            } else {
                b.bytes += [0x41, 0, 0x41, 0]
            }
            try call(entry.symbol, &b)
            if builder { b.bytes += [0x41, 0, 0x24, 1] }
            for slot in live.reversed() { try destroy(slot, &b) }
        }
        return Slot(tag: tag, address: address)
    }

    mutating func emit(_ program: SceneProgram) throws -> SDKProfile.Candidate {
        var body = WasmBuffer()
        body.byte(0)
        body.requireState(0, 0)
        body.bytes += [0x41, 1, 0x24, 0, // busy
                       0x23, 2, 0x41, 1, 0x6a, 0x24, 2, // next ticket
                       0x23, 2, 0x45]
        body.sceneTrapIf()
        body.constant32(64)
        body.bytes += [0x24, 3]
        let scene = try emit(program.root, &body, builder: true)
        body.bytes += [0x41, 2, 0x24, 0] // owned result
        body.constant32(scene.address)
        body.byte(0x0b)

        var callback = WasmBuffer()
        callback.byte(0)
        callback.requireState(1, 1)
        callback.bytes += [0x20, 1, 0x23, 2, 0x47] // reject stale ticket
        callback.sceneTrapIf()
        callback.bytes += [0x23, 3, 0x45]
        callback.sceneTrapIf()
        callback.bytes += [0x23, 3, 0x41, 1, 0x6b, 0x24, 3,
                           0x41, 2, 0x24, 1] // no reentry
        let nodes = try emit(program.block, &callback)
        callback.constant32(nodes.tag)
        callback.constant32(4) // take the owned [Node] into SDK storage
        callback.bytes += [0x20, 0]
        callback.constant32(nodes.address)
        try call("family_value", &callback)
        callback.bytes += [0x1a, 0x41, 1, 0x24, 1, 0x0b]

        var dispose = WasmBuffer()
        dispose.byte(0)
        dispose.requireState(0, 2)
        dispose.bytes += [0x41, 1, 0x24, 0]
        try destroy(scene, &dispose)
        dispose.bytes += [0x41, 0, 0x24, 0, 0x0b]
        return profile.image(entry: program.name, end: next, bindings: bindings, inputs: 0, outputs: 1,
                             body: body, dispose: dispose.bytes, callbacks: [callback.bytes])
    }
}

private extension WasmBuffer {
    mutating func constant32(_ value: Int) {
        byte(0x41)
        signed(Int64(value))
    }
    mutating func store32(_ address: Int, _ value: Int) {
        constant32(address)
        constant32(value)
        bytes += [0x36, 2, 0]
    }
    mutating func sceneTrapIf() { bytes += [0x04, 0x40, 0, 0x0b] }
    mutating func requireState(_ global: UInt8, _ value: UInt8) {
        bytes += [0x23, global, 0x41, value, 0x47]
        sceneTrapIf()
    }
}
#endif

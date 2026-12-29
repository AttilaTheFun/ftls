// Encode the bounded plan directly. The guest never calls a host function.
// Helper functions use the normal Swift expression checker and scalar ABI.
extension WebAssembly {
    static func snapshot(_ plan: SnapshotPlan, values: ValueIndex, configuration: Configuration) throws -> [UInt8] {
        guard values.imports.isEmpty, values.functions.count == plan.targets.count + 1,
              configuration.wasmFloatBatch == nil else {
            throw plan.file.error(0, "expected a standalone snapshot")
        }
        let fuel = configuration.wasmFuel ?? 1_000_000
        let count = values.functions.count + plan.actions.count
        var module = WasmBuffer()
        module.bytes = [0,97,115,109,1,0,0,0]
        var types = WasmBuffer(), functions = WasmBuffer(), exports = WasmBuffer()
        // () -> i32 for the plan and action exports, (i32) -> i32 for
        // private typed slot mutations.
        types.bytes = [2, 0x60,0,1,0x7f, 0x60,1,0x7f,1,0x7f]
        module.section(1, types)
        functions.unsigned(count)
        functions.byte(0)
        functions.bytes += Array(repeating: 1, count: plan.targets.count)
        functions.bytes += Array(repeating: 0, count: plan.actions.count)
        module.section(3, functions)
        var memory = WasmBuffer(), globals = WasmBuffer()
        memory.bytes = [1,1,1,1]
        module.section(5, memory)
        globals.bytes = [1,0x7f,1,0x41,0,0x0b]
        module.section(6, globals)
        exports.unsigned(plan.actions.count + 2)
        exports.snapshotExport("memory", 2, 0)
        exports.snapshotExport("ftls_plan3", 0, 0)
        for index in plan.actions.indices {
            exports.snapshotExport("ftls_action3_\(index)", 0, values.functions.count + index)
        }
        module.section(7, exports)

        var code = WasmBuffer(), render = WasmBuffer()
        code.unsigned(count)
        render.render(plan, fuel: fuel)
        code.chunk(render)
        for slot in values.functions.indices.dropFirst() {
            try Task.checkCancellation()
            let body = try ValueChecker(values, slot, configuration).check()
            code.chunk(function(body, parameters: 1, metered: true, definitionCount: count, importCount: 0))
        }
        for range in plan.updates {
            var action = WasmBuffer()
            action.byte(0)
            action.startSnapshot(fuel)
            var mask: UInt32 = 0
            for update in range {
                let target = plan.targets[update]
                mask |= 1 << target
                action.literal(.i32, UInt64(8448 + 8 * target))
                action.readState(target)
                action.local(0x10, update + 1) // private mutation
                action.bytes += [0x36,2,0] // i32.store, high half stays zero
            }
            action.literal(.i32, UInt64(mask))
            action.byte(0x0b)
            code.chunk(action)
        }
        module.section(10, code)
        var data = WasmBuffer()
        data.bytes = [1,0,0x41,0,0x0b]
        data.unsigned(plan.schema.count)
        data.bytes += plan.schema
        module.section(11, data)
        guard module.bytes.count <= 1_048_576 else { throw plan.file.error(0, "snapshot guest exceeds 1 MiB") }
        return module.bytes
    }
}

private extension WasmBuffer {
    mutating func snapshotExport(_ name: String, _ kind: UInt8, _ index: Int) {
        unsigned(name.utf8.count)
        bytes += name.utf8
        byte(kind)
        unsigned(index)
    }

    mutating func readState(_ slot: Int, inverted: Bool = false) {
        literal(.i32, UInt64(8192 + 8 * slot))
        bytes += [0x28,2,0]
        if inverted { byte(0x45) }
    }

    mutating func startSnapshot(_ fuel: UInt32) {
        literal(.i32, UInt64(fuel))
        bytes += [0x24,0]
        consumeFuel()
    }

    // Local zero is the destination cursor. All record sizes were bounded
    // when checking the builder, including both arms of every conditional.
    mutating func writeRecord(_ record: SnapshotPlan.Record) {
        var offset = 0
        while offset < record.bytes.count {
            let remaining = record.bytes.count - offset
            let width = remaining >= 8 ? 8 : remaining >= 4 ? 4 : 1
            var bits: UInt64 = 0
            for i in 0..<width { bits |= UInt64(record.bytes[offset + i]) << (i * 8) }
            local(0x20, 0)
            literal(width == 8 ? .i64 : .i32, bits)
            byte(width == 8 ? 0x37 : width == 4 ? 0x36 : 0x3a)
            byte(0)
            unsigned(offset)
            offset += width
        }
        if let slot = record.slot {
            local(0x20, 0)
            readState(slot, inverted: record.inverted)
            bytes += [0x36,0,12] // patch the first cell after the record header
        }
        for (index, delta) in [record.bytes.count, 1].enumerated() {
            local(0x20, index)
            literal(.i32, UInt64(delta))
            byte(0x6a)
            local(0x21, index)
        }
    }

    mutating func render(_ plan: SnapshotPlan, fuel: UInt32) {
        bytes = [1,2,0x7f] // cursor and record count
        startSnapshot(fuel)
        literal(.i32, 16_400)
        local(0x21, 0)
        var conditions: [(Int, Bool)] = []
        for record in plan.records {
            // Both branch markers are unconditional. Only the selected
            // region may advance the cursor or contribute to the count.
            if record.opcode == 19 || record.opcode == 20 { byte(0x0b) }
            writeRecord(record)
            if record.opcode == 18, let slot = record.slot {
                conditions.append((slot, record.inverted))
                readState(slot, inverted: record.inverted)
                bytes += [4,0x40]
            } else if record.opcode == 19, let (slot, inverted) = conditions.last {
                readState(slot, inverted: !inverted)
                bytes += [4,0x40]
            } else if record.opcode == 20 {
                conditions.removeLast()
            }
        }
        literal(.i32, 16_384)
        literal(.i32, 0x33565446) // FTV3
        bytes += [0x36,2,0]
        literal(.i32, 16_384)
        local(0x20, 1)
        literal(.i32, 16)
        byte(0x74) // count in the high half
        if plan.minor != 0 {
            literal(.i32, UInt64(plan.minor))
            byte(0x72) // i32.or
        }
        bytes += [0x36,2,4]
        literal(.i32, 16_384)
        local(0x20, 0)
        literal(.i32, 16_384)
        byte(0x6b)
        local(0x22, 0)
        bytes += [0x36,2,8]
        literal(.i32, 16_384)
        literal(.i32, 0)
        bytes += [0x36,2,12]
        local(0x20, 0)
        byte(0x0b)
    }
}

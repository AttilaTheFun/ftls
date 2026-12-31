// Encode the bounded plan directly. The guest never calls a host function.
// Helper functions use the normal Swift expression checker and scalar ABI.
extension WebAssembly {
    static func snapshot(_ plan: SnapshotPlan, values: ValueIndex, configuration: Configuration,
                         definitions: [Declaration] = [], chunks: [[UInt8]] = []) throws -> [UInt8] {
        let mutations = plan.targets.count - plan.replacements.count - plan.writes.count - plan.rowEdits.count
        guard values.imports.count == values.wasmImportSlots.count,
              zip(values.imports, values.wasmImportSlots).allSatisfy({ item, slot in
                  definitions.indices.contains(slot) && definitions[slot].signature == item.signature
              }), values.functions.count == mutations + 1,
              configuration.wasmFloatBatch == nil else {
            throw plan.file.error(0, "expected a standalone snapshot")
        }
        let fuel = configuration.wasmFuel ?? 1_000_000
        let first = definitions.count
        let exportsAndMutations = first + values.functions.count + plan.actions.count
        let validator = plan.minor >= 3 ? exportsAndMutations : nil
        let count = exportsAndMutations + (validator == nil ? 0 : 1)
        guard count <= 256 else { throw plan.file.error(0, "snapshot exceeds 256 functions") }
        var module = WasmBuffer()
        module.bytes = [0,97,115,109,1,0,0,0]
        var types = WasmBuffer(), functions = WasmBuffer(), exports = WasmBuffer()
        // () -> i32 for the plan and action exports, (i32) -> i32 for
        // private typed slot mutations.
        types.bytes = [2, 0x60,0,1,0x7f, 0x60,1,0x7f,1,0x7f]
        if validator != nil {
            types.bytes[0] = 3
            types.bytes += [0x60,0,0] // () -> () for size validation
        }
        module.section(1, types)
        functions.unsigned(count)
        for definition in definitions {
            functions.unsigned(definition.signature.parameters.count)
        }
        functions.byte(0)
        functions.bytes += Array(repeating: 1, count: mutations)
        functions.bytes += Array(repeating: 0, count: plan.actions.count)
        if validator != nil { functions.byte(2) }
        module.section(3, functions)
        var memory = WasmBuffer(), globals = WasmBuffer()
        memory.bytes = [1,1,1,1]
        module.section(5, memory)
        globals.bytes = [1,0x7f,1,0x41,0,0x0b]
        module.section(6, globals)
        exports.unsigned(plan.actions.count + 2)
        exports.snapshotExport("memory", 2, 0)
        exports.snapshotExport("ftls_plan3", 0, first)
        for index in plan.actions.indices {
            exports.snapshotExport("ftls_action3_\(index)", 0, first + values.functions.count + index)
        }
        module.section(7, exports)

        var code = WasmBuffer(), render = WasmBuffer()
        code.unsigned(count)
        for chunk in chunks { code.bytes += chunk }
        render.render(plan, fuel: fuel, validator: validator)
        code.chunk(render)
        let calls = Array(first..<(first + values.functions.count)) + values.wasmImportSlots
        for slot in values.functions.indices.dropFirst() {
            try Task.checkCancellation()
            let body = try ValueChecker(values, slot, configuration).check()
            code.chunk(function(body, parameters: 1, metered: true, definitionCount: count, importCount: 0,
                                callSlots: calls))
        }
        var scalarFunction = first + 1
        for range in plan.updates {
            var action = WasmBuffer()
            let replacement = range.last { plan.replacements[$0] != nil }
            let edits = range.filter { plan.rowEdits[$0] != nil }
            let targets = plan.targets[range]
            let batch = edits.count > 1 || (!edits.isEmpty && replacement != nil)
            var locals = 0
            if let index = edits.last, let edit = plan.rowEdits[index] {
                locals = edit.firstLocal + edit.forwarded.count
            } else if let set = plan.setSlot, targets.contains(set) {
                locals = 3 // replacement cursor, insertion index, membership
            } else if replacement != nil { locals = 1 }

            // Only a multi-edit action needs a temporary key table and
            // frozen destinations. No host scratch memory is available.
            let keys = locals
            let addresses = keys + plan.maximumRows
            if batch { locals = addresses + range.count }

            // Repeated targets need a working value (count for vectors).
            var working: [Int: Int] = [:]
            var last: [Int: Int] = [:]
            for update in range {
                let slot = targets[update]
                if last.updateValue(update, forKey: slot) != nil, working[slot] == nil {
                    working[slot] = locals
                    locals += 1
                }
            }
            if locals == 0 { action.byte(0) }
            else {
                action.byte(1)
                action.unsigned(locals)
                action.byte(0x7f)
            }
            let staged = plan.minor >= 3 || !working.isEmpty
            action.startSnapshot(fuel)
            if let validator { action.local(0x10, validator) }
            if batch, let vector = plan.vector {
                action.validateRows(plan, slot: vector.slot, key: vector.key)
                action.readState(vector.slot)
                action.local(0x21, working[vector.slot]!)
                for i in 0..<plan.maximumRows {
                    action.literal(.i32, UInt64(9216 + 64 * i + 8 * vector.key))
                    action.bytes += [0x28,2,0]
                    action.local(0x21, keys + i)
                }
            } else if let index = edits.first, let edit = plan.rowEdits[index],
                      edit.forwarded.isEmpty, let vector = plan.vector {
                action.prepareRow(edit, plan: plan, slot: vector.slot, key: vector.key)
            }
            var mask: UInt32 = 0
            for update in range {
                let target = targets[update]
                let previous = mask & (1 << target) != 0
                mask |= 1 << target
                let final = last[target] == update
                if final { action.literal(.i32, UInt64(8448 + 8 * target)) }
                if let write = plan.writes[update] {
                    action.consumeFuel()
                    switch write {
                    case .tag(let tag): action.literal(.i32, tag)
                    case .size(let width, let height):
                        action.literal(.i64, width)
                        action.literal(.i32, UInt64(14_848 + target * 8))
                        action.literal(.i64, height)
                    case .members(let members): action.literal(.i32, UInt64(members.count))
                    case .insert(let key):
                        action.findMember(slot: target, key: .constant(key), cursor: 1)
                        action.readState(target)
                        action.literal(.i32, 32)
                        action.byte(0x46)
                        action.local(0x20, 2)
                        action.bytes += [0x45,0x71] // full and absent
                        action.trapIf()
                        action.readState(target)
                        action.local(0x20, 2)
                        action.bytes += [0x45,0x6a] // count + !found
                    }
                } else if let row = plan.rowEdits[update] {
                    // Wait for earlier scalar results. No candidate writes
                    // can occur before the last trapping instruction.
                    if batch, let vector = plan.vector {
                        let count = working[target]!
                        action.prepareNextRow(row, plan: plan, key: vector.key, count: count,
                                              keys: keys, address: addresses + update - range.lowerBound)
                        action.consumeFuel()
                        action.local(0x20, count)
                    } else {
                        if !row.forwarded.isEmpty, let vector = plan.vector {
                            action.prepareRow(row, plan: plan, slot: vector.slot, key: vector.key)
                        }
                        action.consumeFuel()
                        action.readState(target)
                    }
                    if row.index == nil {
                        action.literal(.i32, 1)
                        action.byte(0x6a)
                    }
                } else if let rows = plan.replacements[update] {
                    action.consumeFuel()
                    if batch, let vector = plan.vector {
                        for i in 0..<(rows.count / 8) {
                            action.literal(.i32, rows[i * 8 + vector.key])
                            action.local(0x21, keys + i)
                        }
                    }
                    action.literal(.i32, UInt64(rows.count / 8))
                } else {
                    if previous { action.local(0x20, working[target]!) }
                    else { action.readState(target) }
                    action.local(0x10, scalarFunction)
                    scalarFunction += 1
                }
                for index in edits where update < index {
                    if let edit = plan.rowEdits[index], let position = edit.forwarded.firstIndex(of: target) {
                        action.local(0x22, edit.firstLocal + position)
                    }
                }
                if !final { action.local(0x21, working[target]!) }
                else if !staged { action.bytes += [0x36,2,0] }
            }
            // Keep address/value pairs on the Wasm stack until all
            // checked mutations succeed. Targets are distinct, so reverse
            // store order is unobservable. Older guests retain their bytes.
            if let replacement, let rows = plan.replacements[replacement] {
                action.replaceCells(rows, start: 12_800, end: 14_848)
            } else if !edits.isEmpty {
                action.copyRows(fieldCount: plan.fieldLimits.count)
            }
            for index in edits where index > (replacement ?? -1) {
                if batch {
                    action.local(0x20, addresses + index - range.lowerBound)
                    action.local(0x21, 4)
                }
                action.stageFields(plan.rowEdits[index]!)
            }
            if staged {
                for index in range.reversed() where last[targets[index]] == index {
                    switch plan.writes[index] {
                    case .size:
                        action.bytes += [0x37,3,0,0x37,3,0]
                        continue
                    case .members(let cells): action.replaceCells(cells, start: 15_104, end: 15_360)
                    case .insert(let key): action.insertMember(slot: plan.targets[index], key: key)
                    default: break
                    }
                    action.bytes += [0x36,2,0]
                }
            }
            action.literal(.i32, UInt64(mask))
            action.byte(0x0b)
            code.chunk(action)
        }
        if validator != nil {
            var check = WasmBuffer()
            check.validateInputs(plan)
            code.chunk(check)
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

    mutating func readSource(_ source: SnapshotPlan.Source, inverted: Bool = false) {
        switch source {
        case .computed(let slot):
            local(0x20, slot)
            if inverted { byte(0x45) }
        case .state(let slot): readState(slot, inverted: inverted)
        case .constant(let value):
            literal(.i32, value)
            if inverted { byte(0x45) }
        case .contains(let slot, let key):
            findMember(slot: slot, key: .constant(key), cursor: 5)
            local(0x20, 6)
            if inverted { byte(0x45) }
        case .equalsTag(let slot, let tag):
            readState(slot)
            literal(.i32, tag)
            byte(inverted ? 0x47 : 0x46) // i32.ne / i32.eq
        case .field(let field):
            local(0x20, 2)
            bytes += [0x28,2,UInt8(field * 8)]
            if inverted { byte(0x45) }
        }
    }

    // Local 2 is the current row, 3 the exclusive end, 4 the earlier
    // row being compared. Each fixed-stride loop visits at most 32 rows.
    mutating func beginScan(_ cursor: Int, until end: Int) {
        literal(.i32, 9216)
        local(0x21, cursor)
        bytes += [0x02,0x40, 0x03,0x40] // block, loop
        local(0x20, cursor)
        local(0x20, end)
        bytes += [0x4f,0x0d,1] // br_if cursor >= end
    }

    mutating func endScan(_ cursor: Int) {
        local(0x20, cursor)
        literal(.i32, 64)
        byte(0x6a)
        local(0x21, cursor)
        bytes += [0x0c,0,0x0b,0x0b]
    }

    // Both render and actions use the same lower bound search. The
    // validator has already checked count, signed ordering and padding.
    // cursor holds the insertion index, cursor+1 is the membership bit.
    mutating func findMember(slot: Int, key: SnapshotPlan.Source, cursor: Int) {
        literal(.i32, 0)
        local(0x21, cursor)
        literal(.i32, 0)
        local(0x21, cursor + 1)
        bytes += [0x02,0x40,0x03,0x40] // block, loop
        local(0x20, cursor)
        readState(slot)
        bytes += [0x4f,0x0d,1] // reached count
        memberAddress(cursor)
        bytes += [0x28,2,0]
        readSource(key)
        bytes += [0x4e,0x04,0x40] // member >= key (signed)
        memberAddress(cursor)
        bytes += [0x28,2,0]
        readSource(key)
        byte(0x46)
        local(0x21, cursor + 1)
        bytes += [0x0c,2,0x0b] // exit search
        advanceMember(cursor)
        bytes += [0x0c,0,0x0b,0x0b]
    }

    mutating func memberAddress(_ index: Int, base: UInt64 = 11_520) {
        local(0x20, index)
        literal(.i32, 3)
        byte(0x74)
        literal(.i32, base)
        byte(0x6a)
    }

    mutating func advanceMember(_ index: Int) {
        local(0x20, index)
        literal(.i32, 1)
        byte(0x6a)
        local(0x21, index)
    }

    mutating func validateSet(_ slot: Int) {
        loadCell(8192 + slot * 8)
        literal(.i64, 32)
        byte(0x56)
        trapIf()
        loadCell(8192 + slot * 8)
        loadCell(8448 + slot * 8)
        byte(0x52)
        trapIf()
        // Local zero starts at zero. Scan exactly 32 cells in each bank.
        bytes += [0x03,0x40]
        memberAddress(0)
        bytes += [0x29,3,0]
        memberAddress(0, base: 15_104)
        bytes += [0x29,3,0,0x52]
        trapIf()
        local(0x20, 0)
        readState(slot)
        bytes += [0x49,0x04,0x40] // active
        memberAddress(0)
        bytes += [0x28,2,4] // high half
        trapIf()
        local(0x20, 0)
        bytes += [0x04,0x40] // predecessor exists
        memberAddress(0, base: 11_512)
        bytes += [0x28,2,0]
        memberAddress(0)
        bytes += [0x28,2,0,0x4e]
        trapIf()
        bytes += [0x0b,0x05] // unused
        memberAddress(0)
        bytes += [0x29,3,0,0x50,0x45]
        trapIf()
        byte(0x0b)
        advanceMember(0)
        local(0x20, 0)
        literal(.i32, 32)
        bytes += [0x49,0x0d,0,0x0b]
    }

    // The source bank is immutable. After capacity and all scalar
    // checks succeed, shift the suffix directly into the candidate.
    mutating func insertMember(slot: Int, key: UInt64) {
        local(0x20, 2)
        bytes += [0x45,0x04,0x40] // absent
        memberAddress(1, base: 15_104)
        literal(.i64, key)
        bytes += [0x37,3,0]
        bytes += [0x02,0x40,0x03,0x40]
        local(0x20, 1)
        readState(slot)
        bytes += [0x4f,0x0d,1]
        memberAddress(1, base: 15_112)
        memberAddress(1)
        bytes += [0x29,3,0,0x37,3,0]
        advanceMember(1)
        bytes += [0x0c,0,0x0b,0x0b,0x0b]
    }

    // One private function shared by all 3.3 exports. Compare the
    // binary64 magnitude bits as unsigned so every NaN encoding and
    // both infinities fail the same bound before any state is written.
    mutating func validateInputs(_ plan: SnapshotPlan) {
        if let slot = plan.setSlot {
            bytes += [1,1,0x7f]
            validateSet(slot)
        } else { byte(0) }
        for (slot, limit) in plan.optionalSlots {
            let current = 8192 + slot * 8
            loadCell(current)
            literal(.i64, limit)
            byte(0x56) // i64.gt_u, including any nonzero high half
            trapIf()
            loadCell(current)
            loadCell(current + 256)
            byte(0x52) // i64.ne
            trapIf()
        }
        if plan.viewport {
            // Ordered comparisons reject NaN. Both signs of zero are valid.
            for address in [8704, 8712] {
                literal(.i32, UInt64(address))
                bytes += [0x2b,3,0] // f64.load
                literal(.f64, 0)
                bytes += [0x66,0x45] // !(x >= 0)
                trapIf()
                literal(.i32, UInt64(address))
                bytes += [0x2b,3,0]
                literal(.f64, Double(65_536).bitPattern)
                byte(0x64) // x > 65536
                trapIf()
            }
        }
        for index in 0..<32 {
            let height = 11_264 + 8 * index
            if plan.sizes.contains(index) {
                for (current, candidate) in [(8192 + 8 * index, 8448 + 8 * index), (height, height + 3584)] {
                    loadCell(current)
                    literal(.i64, UInt64.max >> 1)
                    byte(0x83) // i64.and
                    literal(.i64, Double(65_536).bitPattern)
                    byte(0x56) // i64.gt_u
                    trapIf()
                    loadCell(current)
                    loadCell(candidate)
                    byte(0x52) // i64.ne
                    trapIf()
                }
            } else {
                // Includes every cell beyond the declared state count.
                loadCell(height)
                loadCell(height + 3584)
                bytes += [0x84,0x50,0x45] // i64.or, i64.eqz, i32.eqz
                trapIf()
            }
        }
        byte(0x0b)
    }

    // Every address is constant or bounded by this fixed 32- or 256-cell
    // sweep. No user code or fuel check runs once staging has begun.
    mutating func replaceCells(_ cells: [UInt64], start: Int, end: Int) {
        literal(.i32, UInt64(start))
        local(0x21, 0)
        bytes += [0x03,0x40] // loop
        local(0x20, 0)
        literal(.i64, 0)
        bytes += [0x37,3,0]
        local(0x20, 0)
        literal(.i32, 8)
        byte(0x6a)
        local(0x22, 0)
        literal(.i32, UInt64(end))
        bytes += [0x49,0x0d,0,0x0b]
        for (index, value) in cells.enumerated() where value != 0 {
            literal(.i32, UInt64(start + index * 8))
            literal(.i64, value)
            bytes += [0x37,3,0]
        }
    }

    mutating func loadCell(_ address: Int) {
        literal(.i32, UInt64(address))
        bytes += [0x29,3,0]
    }

    // Prepare one complete row before any candidate stores. The input
    // bank is immutable for this call. Local 3 holds its end, local 4
    // the row to replace (or the end for an append).
    mutating func prepareRow(_ edit: SnapshotPlan.RowEdit, plan: SnapshotPlan, slot: Int, key: Int) {
        // A set insertion keeps its membership bit in local 2 until
        // commit. A row depending on a prior scalar write can scan
        // after that insertion. Preserve the bit beneath the scan.
        let preserveMembership = plan.setSlot != nil && !edit.forwarded.isEmpty
        if preserveMembership { local(0x20, 2) }
        defer { if preserveMembership { local(0x21, 2) } }
        validateRows(plan, slot: slot, key: key)
        validateInputs(edit, plan: plan)
        locateRow(edit, plan: plan, slot: slot, key: key)
    }

    mutating func validateInputs(_ edit: SnapshotPlan.RowEdit, plan: SnapshotPlan) {
        func checkInput(_ input: SnapshotPlan.Source, limit: UInt64, code: inout WasmBuffer) {
            let source: Int
            switch input {
            case .state(let slot): source = slot
            case .computed(let local): source = edit.forwarded[local - edit.firstLocal]
            default: return
            }
            // Validate the full original cell even when an earlier
            // checked expression produced the i32 used by the edit.
            code.loadCell(8192 + 8 * source)
            code.literal(.i64, limit)
            code.byte(0x56) // i64.gt_u
            code.trapIf()
        }
        for (field, input) in edit.fields.enumerated() {
            checkInput(input, limit: plan.fieldLimits[field], code: &self)
        }
        if let index = edit.index {
            checkInput(index, limit: UInt64(UInt32.max), code: &self)
        }
    }

    mutating func locateRow(_ edit: SnapshotPlan.RowEdit, plan: SnapshotPlan, slot: Int, key: Int) {
        if let index = edit.index {
            readSource(index)
            readState(slot)
            byte(0x4f) // i32.ge_u also rejects negative indices
            trapIf()
            readSource(index)
            literal(.i32, 6)
            byte(0x74)
            literal(.i32, 9216)
            byte(0x6a)
        } else {
            readState(slot)
            literal(.i32, UInt64(plan.maximumRows))
            byte(0x4f)
            trapIf()
            local(0x20, 3)
        }
        local(0x21, 4)
        beginScan(2, until: 3)
        consumeFuel()
        local(0x20, 2)
        local(0x20, 4)
        byte(0x47) // different row
        readSource(.field(key))
        readSource(edit.fields[key])
        bytes += [0x46,0x71] // same key
        trapIf()
        endScan(2)
    }

    // Keep just the current keys and each checked destination in locals.
    // The fields are immutable inputs or scalar snapshots. Replaying their
    // stores in source order after the final check needs no further scans.
    mutating func prepareNextRow(_ edit: SnapshotPlan.RowEdit, plan: SnapshotPlan,
                                 key: Int, count: Int, keys: Int, address: Int) {
        validateInputs(edit, plan: plan)
        if let index = edit.index {
            readSource(index)
            local(0x22, 4)
            local(0x20, count)
        } else {
            local(0x20, count)
            local(0x22, 4)
            literal(.i32, UInt64(plan.maximumRows))
        }
        byte(0x4f) // unsigned index >= count, or count >= capacity
        trapIf()
        // Local indices in Wasm are static. Only active rows participate
        // in uniqueness checks. A replacement may retain its own key.
        for i in 0..<plan.maximumRows {
            literal(.i32, UInt64(i))
            local(0x20, count)
            bytes += [0x49,0x04,0x40] // if i < count
            consumeFuel()
            local(0x20, 4)
            literal(.i32, UInt64(i))
            byte(0x47)
            local(0x20, keys + i)
            readSource(edit.fields[key])
            bytes += [0x46,0x71]
            trapIf()
            byte(0x0b)
            local(0x20, 4)
            literal(.i32, UInt64(i))
            bytes += [0x46,0x04,0x40]
            readSource(edit.fields[key])
            local(0x21, keys + i)
            byte(0x0b)
        }
        local(0x20, 4)
        literal(.i32, 6)
        byte(0x74)
        literal(.i32, 9216)
        byte(0x6a)
        local(0x21, address)
    }

    // The count, key and every scalar were checked above. Copy only
    // described fields, keeping padding and the rest of the bank zero.
    mutating func copyRows(fieldCount: Int) {
        replaceCells([], start: 12_800, end: 14_848)
        beginScan(0, until: 3)
        for field in 0..<fieldCount {
            local(0x20, 0)
            local(0x20, 0)
            bytes += [0x29,3,UInt8(field * 8),0x37,3]
            unsigned(3584 + field * 8)
        }
        endScan(0)
    }

    mutating func stageFields(_ edit: SnapshotPlan.RowEdit) {
        for (field, input) in edit.fields.enumerated() {
            local(0x20, 4)
            readSource(input)
            bytes += [0xad,0x37,3] // i64.extend_i32_u, i64.store
            unsigned(3584 + field * 8)
        }
    }

    mutating func validateRows(_ plan: SnapshotPlan, slot: Int, key: Int) {
        // Compare the entire count cell before any stores or address math.
        literal(.i32, UInt64(8192 + slot * 8))
        bytes += [0x29,3,0] // i64.load
        literal(.i64, UInt64(plan.maximumRows))
        byte(0x56) // i64.gt_u
        trapIf()
        readState(slot)
        literal(.i32, 6)
        byte(0x74)
        literal(.i32, 9216)
        byte(0x6a)
        local(0x21, 3)
        beginScan(2, until: 3)
        consumeFuel()
        for (field, limit) in plan.fieldLimits.enumerated() {
            local(0x20, 2)
            bytes += [0x29,3,UInt8(field * 8)]
            literal(.i64, limit)
            byte(0x56)
            trapIf()
        }
        beginScan(4, until: 2)
        readSource(.field(key))
        local(0x20, 4)
        bytes += [0x28,2,UInt8(key * 8),0x46] // i32.eq
        trapIf()
        endScan(4)
        endScan(2)
    }

    mutating func startSnapshot(_ fuel: UInt32) {
        literal(.i32, UInt64(fuel))
        bytes += [0x24,0]
        consumeFuel()
    }

    // Local zero is the destination cursor. All record sizes were bounded
    // when checking the builder, including both arms of every conditional.
    mutating func writeRecord(_ record: SnapshotPlan.Record, key: Int?) {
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
        if let key {
            local(0x20, 0)
            readSource(.field(key))
            bytes += [0x36,0,4] // replace only the low half of the node ID
        }
        if let source = record.source {
            local(0x20, 0)
            readSource(source, inverted: record.inverted)
            bytes += [0x36,0,12] // patch the first cell after the record header
        }
        for component in record.components {
            local(0x20, 0)
            switch component.source {
            case .memory(let address):
                loadCell(address)
                bytes += [0x37,0,UInt8(12 + 8 * component.argument)]
            case .computed(let slot):
                // Check only displayed values. Intermediate offsets may be
                // negative and an inactive arm must not invalidate a frame.
                local(0x20, slot)
                if record.opcode == 38 { byte(0x99) } // f64.abs
                literal(.f64, Double(65_536).bitPattern)
                bytes += [0x65,0x45] // !(abs(x) <= limit), also rejects NaN
                trapIf()
                if record.opcode == 23 {
                    local(0x20, slot)
                    literal(.f64, 0)
                    byte(0x63) // f64.lt
                    trapIf()
                }
                local(0x20, slot)
                bytes += [0x39,0,UInt8(12 + 8 * component.argument)]
            }
        }
        for (index, delta) in [record.bytes.count, 1].enumerated() {
            local(0x20, index)
            literal(.i32, UInt64(delta))
            byte(0x6a)
            local(0x21, index)
        }
    }

    mutating func render(_ plan: SnapshotPlan, fuel: UInt32, validator: Int?) {
        bytes = plan.layout?.declarations ?? [1,plan.setSlot != nil ? 7 : (plan.vector == nil ? 2 : 5),0x7f]
        startSnapshot(fuel)
        if let validator { local(0x10, validator) }
        if let vector = plan.vector { validateRows(plan, slot: vector.slot, key: vector.key) }
        if let layout = plan.layout { bytes += layout.instructions }
        literal(.i32, 16_400)
        local(0x21, 0)
        var conditions: [(SnapshotPlan.Source, Bool)] = []
        var loops = plan.loops[...]
        var key: Int?
        for (index, record) in plan.records.enumerated() {
            if loops.first?.lowerBound == index {
                key = plan.vector?.key
                let partition = plan.partitions[index]
                if partition != nil {
                    // Validation is complete. Reuse the duplicate-check cursor
                    // as a pass bit. Both scans share the row code and IDs.
                    literal(.i32, 0)
                    local(0x21, 4)
                    bytes += [0x03,0x40] // loop
                }
                beginScan(2, until: 3)
                consumeFuel()
                if let partition {
                    readSource(.field(partition.field), inverted: partition.inverted)
                    local(0x20, 4)
                    bytes += [0x73,0x04,0x40] // if predicate xor pass
                }
            }
            if let row = plan.layout?.rows[index] {
                // A search runs only at its use site in the selected arm.
                // It owns cursor 2 outside ForEach and saves the result
                // in a fresh local for both branch markers.
                if let search = row.search {
                    literal(.i32, search.fallback)
                    local(0x21, search.result)
                    beginScan(2, until: 3)
                    consumeFuel()
                }
                for input in row.fields {
                    if let set = input.set {
                        findMember(slot: set, key: .field(input.field), cursor: 5)
                        local(0x20, 6)
                    } else {
                        readSource(.field(input.field))
                    }
                    local(0x21, input.slot)
                }
                bytes += row.instructions
                if let search = row.search {
                    local(0x20, search.match)
                    bytes += [0x04,0x40] // if match
                    if let field = search.field { readSource(.field(field)) }
                    else { literal(.i32, 1) }
                    local(0x21, search.result)
                    bytes += [0x0c,2,0x0b] // leave if, loop and block
                    endScan(2)
                }
            }
            // Both branch markers are unconditional. Only the selected
            // region may advance the cursor or contribute to the count.
            if record.opcode == 19 || record.opcode == 20 { byte(0x0b) }
            writeRecord(record, key: key)
            if record.opcode == 18, let slot = record.source {
                conditions.append((slot, record.inverted))
                readSource(slot, inverted: record.inverted)
                bytes += [4,0x40]
            } else if record.opcode == 19, let (slot, inverted) = conditions.last {
                readSource(slot, inverted: !inverted)
                bytes += [4,0x40]
            } else if record.opcode == 20 {
                conditions.removeLast()
            }
            if let loop = loops.first, loop.upperBound == index + 1 {
                let partitioned = plan.partitions[loop.lowerBound] != nil
                if partitioned { byte(0x0b) }
                endScan(2)
                if partitioned {
                    local(0x20, 4)
                    byte(0x45) // i32.eqz
                    local(0x22, 4)
                    bytes += [0x0d,0,0x0b] // repeat only after the first pass
                }
                loops = loops.dropFirst()
                key = nil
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

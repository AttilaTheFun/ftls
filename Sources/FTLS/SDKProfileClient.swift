#if !os(WASI)
import FTLSCore

extension SDKProfile {
    /// A host may persist these fields. They are untrusted on the way back.
    struct Client: Equatable, Sendable {
        var profile: String
        var entry: String
        var memory: String
        var functions: [Binding]
        var data, table: Range<Int>
        var bytes: [UInt8]
    }

    struct Binding: Equatable, Sendable {
        var symbol: String
        var signature: SDKBaseExports.Signature
    }

    /// Only this transaction can approve a candidate for the source it checked.
    /// Equality to the canonical image also rules out hidden imports, start
    /// functions, metadata definitions, extra exports and new data segments.
    struct Candidate {
        let client: Client
        fileprivate let reservation: Range<Int>

        func validate(_ supplied: Client, reserved: Range<Int>, tableStart: Int) throws {
            guard supplied.profile == client.profile else { throw Failure.mismatch("profile") }
            guard supplied.memory == client.memory else { throw Failure.mismatch("memory binding") }
            guard supplied.functions == client.functions else { throw Failure.mismatch("function bindings") }
            guard supplied.entry == client.entry else { throw Failure.mismatch("entry point") }
            guard reserved.lowerBound >= 0, reserved.lowerBound <= reservation.lowerBound,
                  reserved.upperBound >= reservation.upperBound, supplied.data == client.data else {
                throw Failure.range("data")
            }
            guard tableStart == client.table.lowerBound, supplied.table == client.table else {
                throw Failure.range("table")
            }
            guard supplied.bytes == client.bytes else { throw Failure.invalid("client image") }
        }
    }

    func compile(_ file: SourceFile) throws -> Candidate {
        let program = try resolve(file)
        var slots: [String: Int] = [:], bindings: [Binding] = []
        for call in program.calls where slots[call.symbol] == nil {
            guard let signature = base.functions[call.symbol] else { throw Failure.invalid(call.symbol) }
            slots[call.symbol] = bindings.count
            bindings.append(Binding(symbol: call.symbol, signature: signature))
        }

        var image = WasmBuffer(), types = WasmBuffer(), imports = WasmBuffer()
        var functions = WasmBuffer(), exports = WasmBuffer(), code = WasmBuffer()
        image.bytes = [0, 97, 115, 109, 1, 0, 0, 0]
        types.unsigned(bindings.count + 1)
        imports.unsigned(bindings.count + 1)
        imports.profileName("env")
        imports.profileName(index.memory)
        imports.bytes += [2, 1] // Memory with an explicit maximum.
        imports.unsigned(index.pages)
        imports.unsigned(index.maximumPages)
        for (slot, binding) in bindings.enumerated() {
            types.byte(0x60)
            types.unsigned(binding.signature.parameters.count)
            types.bytes += binding.signature.parameters
            types.byte(0)
            imports.profileName("env")
            imports.profileName(binding.symbol)
            imports.byte(0)
            imports.unsigned(slot)
        }

        // At the host boundary send raw i32 bits to avoid JS conversions
        // of a NaN payload. The Swift SDK receives the actual f32 lanes.
        types.byte(0x60)
        types.unsigned(program.inputs)
        types.bytes += repeatElement(0x7f, count: program.inputs)
        types.unsigned(program.outputs.count)
        types.bytes += repeatElement(0x7f, count: program.outputs.count)
        functions.byte(1)
        functions.unsigned(bindings.count)
        exports.byte(1)
        exports.profileName(program.name)
        exports.byte(0)
        exports.unsigned(bindings.count)
        var body = WasmBuffer()
        body.byte(0)
        for call in program.calls {
            guard let slot = slots[call.symbol] else { throw Failure.invalid(call.symbol) }
            body.byte(0x41)
            body.signed(Int64(call.destination))
            for operand in call.operands { body.profileLane(operand) }
            body.bytes += [0x41, 0, 0x41, 0] // Unused context and error lanes.
            body.byte(0x10)
            body.unsigned(slot)
        }
        for lane in program.outputs {
            body.profileLane(lane)
            body.byte(0xbc)
        }
        body.byte(0x0b)
        code.byte(1)
        code.chunk(body)
        image.section(1, types)
        image.section(2, imports)
        image.section(3, functions)
        image.section(7, exports)
        image.section(10, code)
        let client = Client(profile: identity, entry: program.name, memory: index.memory,
                            functions: bindings, data: index.dataStart..<program.end,
                            table: index.tableStart..<index.tableStart, bytes: image.bytes)
        return Candidate(client: client, reservation: index.dataStart..<(index.dataStart + index.dataBytes))
    }
}

private extension WasmBuffer {
    mutating func profileName(_ name: String) {
        unsigned(name.utf8.count)
        bytes += name.utf8
    }

    mutating func profileLane(_ operand: SDKProfile.Operand) {
        switch operand {
        case let .input(i), let .negated(i):
            byte(0x20)
            unsigned(i)
            byte(0xbe)
            if case .negated = operand { byte(0x8c) }
        case .padding:
            bytes += [0x43, 0, 0, 0, 0]
        case let .load(address):
            byte(0x41)
            signed(Int64(address))
            bytes += [0x2a, 2, 0]
        }
    }
}
#endif

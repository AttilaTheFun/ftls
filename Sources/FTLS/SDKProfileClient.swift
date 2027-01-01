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
        /// If present the trusted caller initializes this slot with a typed
        /// copy before entry and remains responsible for its destruction.
        var borrowedInput: Int?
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
            guard supplied.borrowedInput == client.borrowedInput else { throw Failure.mismatch("input slot") }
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
        if let owned = index.owned {
            return staticImage(try resolveStatic(file, owned), owned)
        }
        let program = try resolve(file)
        var slots: [String: Int] = [:], bindings: [Binding] = []
        for call in program.calls where slots[call.symbol] == nil {
            guard let signature = base.functions[call.symbol] else { throw Failure.invalid(call.symbol) }
            slots[call.symbol] = bindings.count
            bindings.append(Binding(symbol: call.symbol, signature: signature))
        }

        // At the host boundary send raw i32 bits to avoid JS conversions
        // of a NaN payload. The Swift SDK receives the actual f32 lanes.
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
        return image(entry: program.name, end: program.end, bindings: bindings, inputs: program.inputs,
                     outputs: program.outputs.count, body: body)
    }

    private func staticImage(_ call: OwnedCall, _ value: Index.Owned) -> Candidate {
        let temporary = index.dataStart, receiver = temporary + value.stride
        let result = call.amount == nil ? receiver : receiver + value.stride
        let input = call.borrowsInput ? result + value.stride : nil
        let copy: UInt8 = call.borrowsInput ? 0 : 1
        let take = copy + 1, destroy = copy + 2
        // The host installs one client per instance. Prevent reentry while
        // constructing or disposing, and never overwrite a live result.
        func begin(expected: UInt8) -> WasmBuffer {
            var body = WasmBuffer()
            body.bytes = [0, 0x23, 0, 0x41, expected, 0x47, 0x04, 0x40, 0, 0x0b,
                          0x41, 1, 0x24, 0] // require old state, then busy
            return body
        }
        var body = begin(expected: 0)
        body.staticAddress(temporary)
        if let input { body.staticAddress(input) }
        else { body.bytes += [0x41, 0, 0x41, 0, 0x10, 0] }
        body.bytes += [0x10, copy]
        body.staticAddress(receiver)
        body.staticAddress(temporary)
        body.bytes += [0x10, take]
        var inputs = 0
        if let amount = call.amount, let method = value.method {
            body.staticAddress(result)
            body.byte(0x41)
            body.signed(Int64(method.tag))
            switch amount {
            case .input:
                inputs = 1
                body.bytes += [0x20, 0, 0xbe] // i32 bits to Float
            case .literal(let bits):
                body.byte(0x43)
                withUnsafeBytes(of: bits.littleEndian) { body.bytes += $0 }
            }
            body.staticAddress(receiver) // guaranteed swiftself
            body.bytes += [0x41, 0, 0x10, copy + 3] // unused error lane, method
            body.staticAddress(receiver)
            body.bytes += [0x10, destroy]
        }
        body.bytes += [0x41, 2, 0x24, 0] // result now live
        body.staticAddress(result)
        body.byte(0x0b)

        var dispose = begin(expected: 2)
        dispose.staticAddress(result)
        dispose.bytes += [0x10, destroy, 0x41, 0, 0x24, 0, 0x0b] // destroy(result), empty
        return image(entry: call.name, end: (input ?? result) + value.stride, bindings: call.bindings,
                     inputs: inputs, outputs: 1, body: body, dispose: dispose.bytes, borrowedInput: input)
    }

    func image(entry: String, end: Int, bindings: [Binding], inputs: Int, outputs: Int,
               body: borrowing WasmBuffer, dispose: [UInt8]? = nil, borrowedInput: Int? = nil,
               callbacks: [[UInt8]] = []) -> Candidate {
        var image = WasmBuffer(), types = WasmBuffer(), imports = WasmBuffer()
        var functions = WasmBuffer(), exports = WasmBuffer(), code = WasmBuffer()
        image.bytes = [0, 97, 115, 109, 1, 0, 0, 0]
        let visible = dispose == nil ? 1 : 2
        let count = visible + callbacks.count
        types.unsigned(bindings.count + count)
        imports.unsigned(bindings.count + (callbacks.isEmpty ? 1 : 2))
        imports.profileName("env")
        imports.profileName(index.memory)
        imports.bytes += [2, 1] // Memory with an explicit maximum.
        imports.unsigned(index.pages)
        imports.unsigned(index.maximumPages)
        if !callbacks.isEmpty {
            imports.profileName("env")
            imports.profileName(index.table)
            imports.bytes += [1, 0x70, 0] // funcref table, already grown by the host.
            imports.unsigned(index.tableStart + callbacks.count)
        }
        for (slot, binding) in bindings.enumerated() {
            types.byte(0x60)
            types.unsigned(binding.signature.parameters.count)
            types.bytes += binding.signature.parameters
            types.unsigned(binding.signature.results.count)
            types.bytes += binding.signature.results
            imports.profileName("env")
            imports.profileName(binding.symbol)
            imports.byte(0)
            imports.unsigned(slot)
        }
        functions.unsigned(count)
        exports.unsigned(visible)
        code.unsigned(count)
        func define(_ name: String, _ slot: Int, _ parameters: Int, _ results: Int, _ body: borrowing WasmBuffer) {
            types.byte(0x60)
            types.unsigned(parameters)
            types.bytes += repeatElement(0x7f, count: parameters)
            types.unsigned(results)
            types.bytes += repeatElement(0x7f, count: results)
            functions.unsigned(slot)
            exports.profileName(name)
            exports.byte(0)
            exports.unsigned(slot)
            code.chunk(body)
        }
        define(entry, bindings.count, inputs, outputs, body)
        if let dispose { define("ftls.dispose", bindings.count + 1, 0, 0, WasmBuffer(bytes: dispose)) }
        var elements = WasmBuffer()
        if !callbacks.isEmpty {
            elements.bytes = [1, 0] // One active segment in the shared table.
            elements.staticAddress(index.tableStart)
            elements.byte(0x0b)
            elements.unsigned(callbacks.count)
            for (i, bytes) in callbacks.enumerated() {
                let slot = bindings.count + visible + i
                types.bytes += [0x60, 2, 0x7f, 0x7f, 0]
                functions.unsigned(slot)
                elements.unsigned(slot)
                code.chunk(WasmBuffer(bytes: bytes))
            }
        }
        image.section(1, types)
        image.section(2, imports)
        image.section(3, functions)
        if dispose != nil {
            // Private i32 globals initialized to zero. Callback clients also
            // keep depth, generation and remaining invocations here.
            var globals = WasmBuffer()
            let n = callbacks.isEmpty ? 1 : 4
            globals.unsigned(n)
            for _ in 0..<n { globals.bytes += [0x7f, 1, 0x41, 0, 0x0b] }
            image.section(6, globals)
        }
        image.section(7, exports)
        if !callbacks.isEmpty { image.section(9, elements) }
        image.section(10, code)
        let client = Client(profile: identity, entry: entry, memory: index.memory,
                            functions: bindings, data: index.dataStart..<end,
                            table: index.tableStart..<(index.tableStart + callbacks.count),
                            bytes: image.bytes, borrowedInput: borrowedInput)
        return Candidate(client: client, reservation: index.dataStart..<(index.dataStart + index.dataBytes))
    }
}

private extension WasmBuffer {
    mutating func staticAddress(_ address: Int) {
        byte(0x41)
        signed(Int64(address))
    }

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

extension SDKProfile {
    /// Typed consumer of the generated index, before source-level overload
    /// resolution. A physical binding alone does not grant an extension.
    func generatedProperty(owner: String, name: String, imports: Set<String>) throws -> Candidate {
        guard let sdk = index.generated else { throw Failure.invalid("missing families") }
        let entries = sdk.entries.filter { $0.owner == owner && $0.name == name &&
            $0.kind == "swift.type.property" && imports.contains($0.module) }
        guard entries.count == 1, let entry = entries.first, entry.parameters.isEmpty,
              entry.receiver == nil, let tag = sdk.values.firstIndex(where: { $0.name == entry.result }),
              let layout = sdk.values[tag].layout, layout.stride <= index.dataBytes else {
            throw Failure.invalid("\(owner).\(name)")
        }
        let functions = try [entry.symbol, "family_value"].map { symbol in
            guard let signature = base.functions[symbol] else { throw Failure.invalid(symbol) }
            return Binding(symbol: symbol, signature: signature)
        }
        // No arguments. The adapter receives a nonnull unused slot pointer,
        // zero presence mask, null callback and zero ticket.
        let out = index.dataStart
        var body = WasmBuffer(bytes: [0, 0x23, 0, 0x04, 0x40, 0, 0x0b, 0x41, 1, 0x24, 0])
        body.staticAddress(out)
        body.staticAddress(out)
        body.bytes += [0x41, 0, 0x41, 0, 0x41, 0, 0x10, 0, 0x41, 2, 0x24, 0]
        body.staticAddress(out)
        body.byte(0x0b)

        var dispose = WasmBuffer(bytes: [0, 0x23, 0, 0x41, 2, 0x47, 0x04, 0x40, 0, 0x0b, 0x41, 1, 0x24, 0])
        dispose.staticAddress(tag)
        dispose.bytes += [0x41, 5] // typed destroy
        dispose.staticAddress(out)
        dispose.staticAddress(out)
        dispose.bytes += [0x10, 1, 0x1a, 0x41, 0, 0x24, 0, 0x0b]
        return image(entry: "read", end: out + layout.stride, bindings: functions, inputs: 0, outputs: 1,
                     body: body, dispose: dispose.bytes)
    }
}
#endif

#if !os(WASI)
extension SDKProfileIndex {
    /// The graph's full declaration preserves @escaping and @autoclosure.
    /// Its abbreviated functionSignature omits both on Swift 6.4.2.
    struct Callbacks: Codable, Equatable, Sendable {
        struct Call: Codable, Equatable, Sendable {
            let name, id, declaration: String
            let adapter: String?

            var refusal: String? {
                for effect in ["@escaping", "@autoclosure", "@Sendable", "async", "throws"]
                    where declaration.contains(effect) { return effect }
                return declaration == "func \(name)(_ body: () -> [Node]) -> [Node]" ? nil : "closure type"
            }
        }

        let module: String
        let calls: [Call]
        let leaf, drop: String
        let resultStride: Int

        func validate(_ index: SDKProfileIndex, _ base: SDKBaseExports) throws {
            typealias Failure = SDKProfile.Failure
            guard let value = index.owned, value.method != nil,
                  !module.isEmpty, (1...64).contains(calls.count), resultStride == 4,
                  index.tableStart > 0, index.tableStart <= Int(Int32.max) - 8,
                  base.functions[leaf] == .init(parameters: [0x7f, 0x7f], results: []),
                  base.functions[drop] == .init(parameters: [0x7f], results: []),
                  leaf != value.copy, leaf != value.take, drop != value.destroy
            else { throw Failure.invalid("callback layout") }
            var names = Set<String>(), ids = Set<String>(), symbols = Set<String>()
            for call in calls {
                guard !call.name.isEmpty, !call.id.isEmpty, names.insert(call.name).inserted,
                      ids.insert(call.id).inserted else { throw Failure.duplicate(call.name) }
                if call.refusal != nil {
                    guard call.adapter == nil else { throw Failure.invalid(call.name) }
                    continue
                }
                guard let adapter = call.adapter, symbols.insert(adapter).inserted,
                      base.functions[adapter] == .init(parameters: [0x7f, 0x7f, 0x7f], results: [])
                else { throw Failure.invalid(call.name) }
            }
        }
    }
}

extension SDKProfile {
    /// Typed lowering probe. Each call takes one nonescaping () -> [Node].
    /// The innermost body converts the owned capture to nodes in the SDK.
    /// Swift expression resolution and SceneBuilder lowering come separately.
    func scopedCalls(_ names: [String]) throws -> Candidate {
        guard let sdk = index.callbacks, let value = index.owned else { throw Failure.invalid("callbacks") }
        guard (1...8).contains(names.count) else { throw Failure.range("callback depth") }
        // Per-frame header holds an invocation ticket and callback ordinal.
        // Material follows at +16, aligned for the provider's typed copy.
        let stride = 16 + value.stride
        let input = index.dataStart, result = input + value.stride
        let frames = result + 16, end = frames + 8 * stride
        guard stride <= 256, end <= index.dataStart + index.dataBytes else {
            throw Failure.range("callback frame")
        }
        var symbols = [value.copy, value.destroy, sdk.leaf, sdk.drop]
        let adapters = try names.map { name in
            guard let call = sdk.calls.first(where: { $0.name == name }) else { throw Failure.invalid(name) }
            if let reason = call.refusal { throw Failure.invalid("\(name): \(reason)") }
            guard let adapter = call.adapter else { throw Failure.invalid(name) }
            if let existing = symbols.firstIndex(of: adapter) { return existing }
            symbols.append(adapter)
            return symbols.count - 1
        }
        let bindings = try symbols.map { name in
            guard let signature = base.functions[name] else { throw Failure.invalid(name) }
            return Binding(symbol: name, signature: signature)
        }

        // Globals: client state, current depth, monotonic ticket counter,
        // remaining callbacks. A ticket's low three bits select a frame.
        func invoke(_ i: Int, _ b: inout WasmBuffer) {
            // Locals 0 and 1 are output and source capture. Local 2 is the
            // frame for this call. Reentry through a callback gets fresh locals.
            b.bytes += [0x23, 1, 0x41, 8, 0x4f] // depth >= 8
            b.callbackTrap()
            b.bytes += [0x23, 2]
            b.callbackConst(0x1fff_ffff)
            b.byte(0x4f) // refuse before a ticket could wrap
            b.callbackTrap()
            b.bytes += [0x23, 1]
            b.callbackFrame(frames, stride)
            b.bytes += [0x22, 2, 0x23, 2, 0x41, 1, 0x6a, 0x24, 2]
            b.bytes += [0x23, 2, 0x41, 3, 0x74, 0x23, 1, 0x72, 0x36, 2, 0] // ticket
            b.bytes += [0x20, 2, 0x41, UInt8(i), 0x36, 2, 4] // callback ordinal
            b.bytes += [0x20, 2, 0x41, 16, 0x6a, 0x20, 1, 0x10, 0] // copy
            b.bytes += [0x23, 1, 0x41, 1, 0x6a, 0x24, 1]
            b.bytes += [0x20, 0]
            b.callbackConst(index.tableStart + i)
            b.bytes += [0x20, 2, 0x28, 2, 0, 0x10, UInt8(adapters[i])]
            // Invalidate before destruction. No further callback can borrow it.
            b.bytes += [0x20, 2, 0x41, 0, 0x36, 2, 0]
            b.bytes += [0x20, 2, 0x41, 16, 0x6a, 0x10, 1]
            b.bytes += [0x23, 1, 0x41, 1, 0x6b, 0x24, 1]
        }

        var body = WasmBuffer(bytes: [1, 3, 0x7f, 0x23, 0])
        body.callbackTrap() // busy or still owns an earlier result
        body.bytes += [0x41, 1, 0x24, 0]
        body.callbackConst(64)
        body.bytes += [0x24, 3]
        body.callbackConst(result)
        body.bytes += [0x21, 0]
        body.callbackConst(input)
        body.bytes += [0x21, 1]
        invoke(0, &body)
        body.bytes += [0x41, 2, 0x24, 0, 0x20, 0, 0x0b]

        var callbacks: [[UInt8]] = []
        for i in names.indices {
            var b = WasmBuffer(bytes: [1, 1, 0x7f])
            b.bytes += [0x20, 1, 0x45] // inactive ticket
            b.callbackTrap()
            b.bytes += [0x20, 1, 0x41, 7, 0x71, 0x23, 1, 0x4f] // frame outside the live stack
            b.callbackTrap()
            b.bytes += [0x20, 1, 0x41, 7, 0x71]
            b.callbackFrame(frames, stride)
            b.bytes += [0x22, 2, 0x28, 2, 0, 0x20, 1, 0x47] // ticket mismatch
            b.callbackTrap()
            b.bytes += [0x20, 2, 0x28, 2, 4, 0x41, UInt8(i), 0x47]
            b.callbackTrap()
            b.bytes += [0x23, 3, 0x45]
            b.callbackTrap()
            b.bytes += [0x23, 3, 0x41, 1, 0x6b, 0x24, 3]
            b.bytes += [0x20, 2, 0x41, 16, 0x6a, 0x21, 1] // borrow capture
            if i + 1 < names.count { invoke(i + 1, &b) }
            else { b.bytes += [0x20, 0, 0x20, 1, 0x10, 2] }
            b.byte(0x0b)
            callbacks.append(b.bytes)
        }
        var dispose = WasmBuffer(bytes: [0, 0x23, 0, 0x41, 2, 0x47])
        dispose.callbackTrap()
        dispose.bytes += [0x41, 1, 0x24, 0]
        dispose.callbackConst(result)
        dispose.bytes += [0x10, 3, 0x41, 0, 0x24, 0, 0x0b]
        return image(entry: "evaluate", end: end, bindings: bindings, inputs: 0, outputs: 1,
                     body: body, dispose: dispose.bytes, borrowedInput: input, callbacks: callbacks)
    }
}

private extension WasmBuffer {
    mutating func callbackTrap() { bytes += [0x04, 0x40, 0x00, 0x0b] }
    mutating func callbackConst(_ value: Int) {
        byte(0x41)
        signed(Int64(value))
    }
    mutating func callbackFrame(_ start: Int, _ stride: Int) {
        callbackConst(stride)
        byte(0x6c) // mul
        callbackConst(start)
        byte(0x6a) // add
    }
}
#endif

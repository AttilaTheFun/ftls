#if !os(WASI)
/// Numeric Wasm leaves only. A lowered result may write a contiguous
/// aggregate of doubles through the first parameter, never a Swift sret.
/// The caller supplies aligned storage and ignores it if the guest traps.
enum SDKLeafCheck {
    enum Failure: Error {
        case signature, truncated, locals, context, base, stack, branch
        case missingStore, invalidStore, storeSuffix, instruction(UInt8)
    }

    private static let i32: UInt8 = 0x7f
    private static let f64: UInt8 = 0x7c

    /// Use zero result fields for a direct Bool. The two trailing lanes
    /// must be unused. Permit no memory access before the store suffix.
    static func check(_ body: ArraySlice<UInt8>, inputs: Int, resultFields: Int) throws {
        guard (1...16).contains(inputs), (0...8).contains(resultFields),
              body.count <= 4096 else { throw Failure.signature }
        let indirect = resultFields != 0
        let context = inputs + (indirect ? 1 : 0)
        var types = [UInt8](repeating: f64, count: context + 2)
        if indirect { types[0] = i32 }
        types[context] = i32
        types[context + 1] = i32
        var bytes = body
        func byte() throws -> UInt8 {
            guard let b = bytes.popFirst() else { throw Failure.truncated }
            return b
        }
        // All v1 indices and offsets are canonical single-byte ULEBs.
        func index() throws -> Int {
            let b = try byte()
            guard b < 128 else { throw Failure.instruction(b) }
            return Int(b)
        }
        for _ in 0..<(try index()) {
            let n = try index(), t = try byte()
            guard n > 0, types.count + n <= 64, t == i32 || t == f64 else { throw Failure.locals }
            types += repeatElement(t, count: n)
        }
        func local(_ id: Int) throws -> UInt8 {
            guard types.indices.contains(id) else { throw Failure.locals }
            guard id != context && id != context + 1 else { throw Failure.context }
            guard !indirect || id != 0 else { throw Failure.base }
            return types[id]
        }
        var stack: [UInt8] = []
        func pop(_ type: UInt8) throws {
            guard stack.popLast() == type else { throw Failure.stack }
        }

        var depth = 0
        var terminated = false
        while true {
            let op = try byte()
            if terminated && op != 0x0b { throw Failure.branch }
            switch op {
            case 0x00: // unreachable
                guard !indirect, stack.isEmpty else { throw Failure.branch }
                terminated = true
            case 0x02: // empty block, no parameters or results
                guard try byte() == 0x40, depth < 16, stack.isEmpty else { throw Failure.branch }
                depth += 1
            case 0x0b:
                if depth == 0 {
                    guard !indirect else { throw Failure.missingStore }
                    if !terminated { try pop(i32) }
                    guard stack.isEmpty, bytes.isEmpty else { throw Failure.stack }
                    return
                }
                guard stack.isEmpty else { throw Failure.stack }
                depth -= 1
                terminated = false
            case 0x0d: // br_if to a block in this body, never to the function
                try pop(i32)
                guard try index() < depth, stack.isEmpty else { throw Failure.branch }
            case 0x0f:
                guard !indirect else { throw Failure.missingStore }
                try pop(i32)
                guard stack.isEmpty else { throw Failure.stack }
                terminated = true
            case 0x1b:
                try pop(i32)
                try pop(f64)
                try pop(f64)
                stack.append(f64)
            case 0x20:
                let id = try index()
                if indirect && id == 0 {
                    // The first read of the base starts the only legal suffix.
                    // No block spans it. Every nontrapping path writes all
                    // fields once, with a constant offset from the same base.
                    guard depth == 0, stack.isEmpty else { throw Failure.storeSuffix }
                    var written = Set<Int>()
                    for i in 0..<resultFields {
                        if i > 0 {
                            guard try byte() == 0x20, try index() == 0 else { throw Failure.storeSuffix }
                        }
                        guard try byte() == 0x20, try local(index()) == f64,
                              try byte() == 0x39, try index() == 3 else { throw Failure.invalidStore }
                        let offset = try index()
                        guard offset % 8 == 0, offset < 8 * resultFields,
                              written.insert(offset).inserted else { throw Failure.invalidStore }
                    }
                    guard try byte() == 0x0b, bytes.isEmpty else { throw Failure.storeSuffix }
                    return
                }
                stack.append(try local(id))
            case 0x21, 0x22:
                let type = try local(index())
                try pop(type)
                if op == 0x22 { stack.append(type) }
            case 0x41:
                guard try byte() == 0 else { throw Failure.instruction(op) }
                stack.append(i32)
            case 0x44:
                guard bytes.count >= 8 else { throw Failure.truncated }
                bytes.removeFirst(8)
                stack.append(f64)
            case 0x45:
                try pop(i32)
                stack.append(i32)
            case 0x61...0x66:
                try pop(f64)
                try pop(f64)
                stack.append(i32)
            case 0x71:
                try pop(i32)
                try pop(i32)
                stack.append(i32)
            case 0x99:
                try pop(f64)
                stack.append(f64)
            case 0xa0:
                try pop(f64)
                try pop(f64)
                stack.append(f64)
            default: throw Failure.instruction(op)
            }
            guard stack.count <= 64 else { throw Failure.stack }
        }
    }
}
#endif

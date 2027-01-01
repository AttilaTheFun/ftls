import FTLSCore

/// Scalar C ABI for AAPCS64 and Apple's arm64 variant. Integer and floating
/// arguments have separate banks. Apple packs stack arguments by alignment.
private struct Arguments {
    enum Location { case register(Reg), stack(Int), presence(Reg) }
    var locations: [Location] = []
    var stackBytes = 0

    init(_ signature: Signature, _ platform: ARM64Platform) {
        var gp: Reg = 0, fp: Reg = 0
        locations.reserveCapacity(signature.parameters.count)
        for (i, type) in signature.parameters.enumerated() {
            if signature.context == .method && i == 0 {
                locations.append(.register(20))
            } else if signature.nullableTags & (1 << i) != 0 {
                // NativeModule checks that the payload is passed entirely
                // in registers. The string's object word follows the count.
                let object = gp + (signature.parameters[i + 1] == .u64 ? 1 : 0)
                locations.append(.presence(object))
            } else if type.floating && fp < 8 {
                locations.append(.register(fp))
                fp += 1
            } else if !type.floating && gp < 8 {
                locations.append(.register(gp))
                gp += 1
            } else {
                let size = platform == .linux ? 8 : type.storageBytes
                stackBytes = (stackBytes + size - 1) & ~(size - 1)
                locations.append(.stack(stackBytes))
                stackBytes += size
            }
        }
        stackBytes = (stackBytes + 15) & ~15
    }
}

private extension Scalar {
    var storageBytes: Int { self == .bool ? 1 : bits / 8 }
}

/// Allocates parameters and locals to registers for leaf functions. Other
/// functions keep locals in stack slots across calls. Evaluation stack depth
/// maps directly to volatile registers, spilling just the excess and values
/// live across BL. x16/x17 are scratch, x18 and callee-saved registers untouched.
private struct Frame {
    static let registers = 5
    var homes: [Reg?] = []
    var stackSlots: [Int] = []
    var localCount = 0
    var outgoing = 0
    var frameBytes = 0
    var savesLink = false
    var incoming: Arguments
    var savedResultPointer: Int?
    var savedSelf: Int?

    init(_ body: borrowing Body, signature: Signature, index: Index, platform: ARM64Platform) {
        incoming = Arguments(signature, platform)
        localCount = body.locals.count
        var depth = 0, peak = 0
        var callsMethod = false
        var controls: [Bool] = []
        for op in body.code {
            switch op {
            case .literal, .get: depth += 1
            case .select: depth -= 2
            case .drop, .set, .binary, .test: depth -= 1
            case .branch, .booleanBranch:
                depth -= 1
                if case .booleanBranch = op { controls.append(true) }
                else { controls.append(false) }
            case .alternate: if controls.last == true { depth -= 1 }
            case .end: controls.removeLast()
            case .exit: depth -= signature.resultCount
            case .callRecordCallback:
                savesLink = true
                depth -= 6
            case .optionalCallback:
                savesLink = true
                depth -= 2
            case .witnessBool(_, let layout):
                savesLink = true
                depth += 1 - layout.parameters.count
            case .witnessString(let witness):
                savesLink = true
                depth += (witness.returnsString ? 2 : 0) - witness.parameterWords
            case .call(let slot):
                savesLink = true
                let callee = index.signature(slot)
                if callee.context == .method { callsMethod = true }
                outgoing = max(outgoing, Arguments(callee, platform).stackBytes)
                depth -= callee.parameters.count
                depth += callee.resultCount
            default: break
            }
            peak = max(peak, depth)
        }
        var gp: Reg = 0, fp: Reg = 0
        var stacked = false
        for (i, type) in body.locals.enumerated() {
            if body.packedCount != 0, body.packed[i] != nil {
                homes.append(nil)
                continue
            }
            if signature.context == .method && i == 0 {
                // Keep x0 available for the first explicit parameter.
                homes.append(nil)
                stacked = true
            } else if !savesLink && type.floating && fp < 8 {
                homes.append(fp)
                fp += 1
            } else if !savesLink && signature.nullableTags == 0 && !type.floating && gp < 8 {
                homes.append(gp)
                gp += 1
            } else {
                homes.append(nil)
                stacked = true
            }
        }
        if stacked && !savesLink && !signature.indirectResult && body.optimizeSelection && signature.nullableTags == 0 &&
           signature.context != .method && body.packedCount == 0 && body.locals.allSatisfy({ !$0.floating }) {
            if let reused = Self.reuseRegisters(body, parameters: signature.parameters.count) {
                homes = reused
                stacked = false
            }
        }
        if savesLink && body.packedCount == 0 && outgoing + 8 * (localCount + peak + 1) > 32768 {
            stackSlots = Self.shareStackSlots(body, parameters: signature.parameters.count)
            localCount = (stackSlots.max() ?? -1) + 1
        }
        if savesLink && signature.indirectResult {
            savedResultPointer = outgoing + localCount * 8
            localCount += 1
        }
        if callsMethod {
            savedSelf = outgoing + localCount * 8
            localCount += 1
        }
        let spill = savesLink || peak > Frame.registers
        if stacked || spill {
            frameBytes = (outgoing + 8 * (localCount + (spill ? peak : 0)) + 15) & ~15
        }
        savesLink = savesLink || incoming.stackBytes > 0
    }

    // Reserve permanent homes for arguments and values live across a
    // control edge. Share the rest only within a straight-line region,
    // from the first store through the final access. If any slot spills,
    // keep the original allocation instead of evicting a long-lived value.
    private static func reuseRegisters(_ body: borrowing Body, parameters: Int) -> [Reg?]? {
        // x8 is available because this leaf returns directly.
        let limit = 9
        guard parameters < limit else { return nil }
        var first = [Int](repeating: -1, count: body.locals.count)
        var last = first
        var boundary = -1
        for (pc, op) in body.code.enumerated() {
            switch op {
            case .set(let slot):
                if last[slot] == -1 { first[slot] = pc }
                if first[slot] <= boundary { first[slot] = -1 }
                last[slot] = pc
            case .get(let slot):
                if first[slot] <= boundary { first[slot] = -1 }
                last[slot] = pc
            case .literal, .binary, .convert, .negate, .not, .absolute, .squareRoot, .drop, .select: break
            default: boundary = pc
            }
        }
        var result = [Reg?](repeating: nil, count: first.count)
        var reserved = 0
        for i in first.indices where i < parameters || first[i] < 0 {
            guard reserved < limit else { return nil }
            result[i] = Reg(reserved)
            reserved += 1
        }
        var occupiedUntil = [Int](repeating: -1, count: limit)
        for (pc, op) in body.code.enumerated() {
            guard case .set(let slot) = op, slot >= parameters, first[slot] == pc else { continue }
            guard let r = (reserved..<limit).first(where: { occupiedUntil[$0] < pc }) else { return nil }
            result[slot] = Reg(r)
            occupiedUntil[r] = last[slot]
        }
        return result
    }

    // Only loop backedges can revisit earlier instructions. Keep every slot
    // touched in a loop for the whole function, as well as all incoming
    // arguments. Other lifetimes are bounded by first and last access.
    private static func shareStackSlots(_ body: borrowing Body, parameters: Int) -> [Int] {
        var last = [Int](repeating: -1, count: body.locals.count)
        var result = last
        var count = parameters
        for i in 0..<parameters { result[i] = i }
        var nesting = 0
        for (pc, op) in body.code.enumerated() {
            switch op {
            case .loop: nesting += 1
            case .repeatLoop: nesting -= 1
            case .get(let i), .set(let i):
                if nesting > 0 && result[i] < 0 {
                    result[i] = count
                    count += 1
                }
                last[i] = pc
            default: break
            }
        }
        let reserved = count
        var free: [Int] = []
        for (pc, op) in body.code.enumerated() {
            switch op {
            case .get(let i), .set(let i):
                if result[i] < 0 {
                    if let slot = free.popLast() { result[i] = slot }
                    else {
                        result[i] = count
                        count += 1
                    }
                }
                if last[i] == pc && result[i] >= reserved { free.append(result[i]) }
            default: break
            }
        }
        return result
    }

    func local(_ slot: Int) -> Int { outgoing + (stackSlots.isEmpty ? slot : stackSlots[slot]) * 8 }
    func spill(_ position: Int) -> Int { outgoing + (localCount + position) * 8 }
}

private extension MachineFunction {
    mutating func adjustStack(_ amount: Int, allocate: Bool) {
        let opcode: UInt32 = allocate ? 0xd10003ff : 0x910003ff
        if amount >= 4096 { emit(opcode | 0x00400000 | UInt32(amount >> 12) << 10) }
        if amount & 4095 != 0 { emit(opcode | UInt32(amount & 4095) << 10) }
    }

    /// Local and spill slots always use 8 bytes. Only ABI arguments have
    /// narrower loads and stores. They are extended after loading.
    mutating func access(_ reg: Reg, _ type: Scalar, _ byteOffset: Int, load: Bool,
                         base: Reg = 31, argument: Bool = false) {
        let width = argument ? type.storageBytes : 8
        let opcode: UInt32
        switch width {
        case 1: opcode = 0x39000000
        case 2: opcode = 0x79000000
        case 4: opcode = type.floating ? 0xbd000000 : 0xb9000000
        default: opcode = type.floating ? 0xfd000000 : 0xf9000000
        }
        let imm = UInt32(byteOffset / width) << 10
        rr(opcode | imm | (load ? 0x00400000 : 0), reg, base)
    }
}

struct ARM64: ~Copyable {
    private struct Control {
        enum Kind { case branch, boolean, loop }
        var kind: Kind
        var jump: Int
        var start = 0
        var breaks: [Int] = []
    }

    private let platform: ARM64Platform
    private let index: Index
    private let signature: Signature
    private let file: SourceFile
    private let offset: Int
    private let frame: Frame
    private var code = MachineFunction()
    private var stack: [Scalar] = []
    private var controls: [Control] = []
    private var loopInputs: [Int: Reg] = [:]

    init(platform: ARM64Platform, index: Index, declaration: Declaration, file: SourceFile,
         body: borrowing Body) throws {
        self.platform = platform
        self.index = index
        self.signature = declaration.signature
        self.file = file
        self.offset = declaration.function.offset
        frame = Frame(body, signature: signature, index: index, platform: platform)
        guard frame.frameBytes <= 32768, frame.incoming.stackBytes <= 4080, frame.outgoing <= 4080 else {
            throw file.error(offset, "function exceeds ARM64 frame or stack-argument limit")
        }
    }

    /// Slots beyond the fast register window alternate scratch registers so
    /// two consecutive spilled operands can be read together.
    private func register(_ position: Int, _ type: Scalar) -> Reg {
        let i = position < Frame.registers ? position : Frame.registers + (position & 1)
        return Reg(i + (type.floating ? 16 : 9))
    }

    private mutating func push(_ type: Scalar) {
        if stack.count >= Frame.registers {
            code.access(register(stack.count, type), type, frame.spill(stack.count), load: false)
        }
        stack.append(type)
    }

    private mutating func read(_ position: Int) -> Reg {
        let type = stack[position]
        let reg = register(position, type)
        if position >= Frame.registers { code.access(reg, type, frame.spill(position), load: true) }
        return reg
    }

    private mutating func pop() -> Reg {
        let reg = read(stack.count - 1)
        stack.removeLast()
        return reg
    }

    private mutating func prologue() {
        if frame.savesLink {
            code.emit(0xa9bf7bfd) // stp x29,x30,[sp,#-16]!
            code.emit(0x910003fd) // mov x29,sp
        }
        code.adjustStack(frame.frameBytes, allocate: true)
        if let saved = frame.savedResultPointer { code.access(8, .u64, saved, load: false) }
        for (i, location) in frame.incoming.locations.enumerated() {
            let type = signature.parameters[i]
            let reg: Reg
            switch location {
            case .register(let source): reg = source
            case .presence(let source):
                reg = 16
                let flag = code.compare(.ne, .u64, source, 31)
                code.set(reg, if: flag)
            case .stack(let offset):
                reg = 16
                code.access(reg, type, 16 + offset, load: true, base: 29, argument: true)
            }
            // Linux AAPCS64 leaves bits above the argument width unspecified.
            if type == .bool { code.rr(0x12000000, reg, reg) } // and wN,wN,#1
            else { code.normalize(reg, type, checked: false) }
            if let home = frame.homes[i] { code.move(home, reg, type) }
            else { code.access(reg, type, frame.local(i), load: false) }
        }
    }

    private mutating func epilogue() {
        code.adjustStack(frame.frameBytes, allocate: false)
        if frame.savesLink { code.emit(0xa8c17bfd) } // ldp x29,x30,[sp],#16
        code.emit(0xd65f03c0) // ret
    }

    /// Swift opaque existential with one witness table, borrowed in x0.
    /// The metadata's value witnesses determine storage even for values
    /// whose size fits the three-word buffer but whose alignment does not.
    private mutating func projectOpaqueSelf() {
        code.access(0, .nativeUInt, 24, load: true, base: 20) // type metadata
        code.access(1, .nativeUInt, 32, load: true, base: 20) // witness table
        code.emit(0xf85f8008) // ldur x8,[x0,#-8]  value witness table
        code.emit(0xb9405108) // ldr w8,[x8,#80]   flags
        code.emit(0x368800c8) // tbz w8,#17,+24    inline unless IsNonInline
        // Project past the two-word heap header, rounded up using the
        // alignment mask. Reading the box does not consume its reference.
        code.emit(0xf9400294) // ldr x20,[x20]
        code.emit(0x92401d08) // and x8,x8,#255
        code.emit(0x91004109) // add x9,x8,#16
        code.emit(0x8a280129) // bic x9,x9,x8
        code.emit(0x8b090294) // add x20,x20,x9
    }

    private mutating func witnessBool(_ slot: Int, layout: BorrowedLayout) {
        code.adjustStack(16, allocate: true)
        code.access(20, .nativeUInt, 0, load: false)
        code.move(20, 0, .nativeUInt)
        switch layout {
        case .opaque:
            projectOpaqueSelf()
        case .classBound:
            // x20 already holds the object, x1 its witness table.
            // The first word of the heap object is its dynamic metadata.
            code.access(0, .nativeUInt, 0, load: true, base: 20)
        }
        code.access(8, .nativeUInt, slot * 8, load: true, base: 1)
        code.emit(0xd63f0100) // blr x8
        code.access(20, .nativeUInt, 0, load: true)
        code.adjustStack(16, allocate: false)
    }

    // A conditional binding owns the closure. Borrow its context and
    // both Strings for this call. Preserve the enclosing method's self.
    private mutating func callRecordCallback() {
        for i in (0..<4).reversed() {
            let word = pop()
            code.move(Reg(i), word, .u64)
        }
        let context = pop()
        let function = pop()
        let live = min(stack.count, Frame.registers)
        for i in 0..<live {
            code.access(register(i, stack[i]), stack[i], frame.spill(i), load: false)
        }
        code.emit(0xa9bf7bf4) // stp x20, x30, [sp, #-16]!
        code.move(20, context, .nativeUInt)
        code.move(8, function, .nativeUInt)
        code.emit(0xd63f0100) // blr x8
        code.emit(0xa8c17bf4) // ldp x20, x30, [sp], #16
        for i in 0..<live {
            code.access(register(i, stack[i]), stack[i], frame.spill(i), load: true)
        }
    }

    // The getter owns the context until the callback returns, even if
    // user code clears or replaces the property during this invocation.
    private mutating func optionalCallback(release: Int) {
        let context = pop()
        let function = pop()
        let live = min(stack.count, Frame.registers)
        for i in 0..<live {
            code.access(register(i, stack[i]), stack[i], frame.spill(i), load: false)
        }
        code.move(0, function, .nativeUInt)
        code.move(1, context, .nativeUInt)
        code.emit(0xb40000e0) // cbz x0, +28
        code.emit(0xa9bf7bf4) // stp x20, x30, [sp, #-16]!
        code.emit(0xaa0103f4) // mov x20, x1
        code.emit(0xd63f0000) // blr x0
        code.emit(0xaa1403e0) // mov x0, x20
        code.calls.append(.init(offset: code.words.count * 4, symbol: release))
        code.emit(0x94000000)
        code.emit(0xa8c17bf4) // ldp x20, x30, [sp], #16
        for i in 0..<live {
            code.access(register(i, stack[i]), stack[i], frame.spill(i), load: true)
        }
    }

    private mutating func call(_ slot: Int, witness: BorrowedLayout? = nil, stringWitness: Signature? = nil) {
        let callee = stringWitness ?? witness?.getterSignature ?? index.signature(slot)
        let arguments = Arguments(callee, platform)
        let first = stack.count - callee.parameters.count
        let live = min(first, Frame.registers)
        for i in 0..<live {
            code.access(register(i, stack[i]), stack[i], frame.spill(i), load: false)
        }
        if let buffer = callee.recordBuffer {
            // x0 is the array, followed by an index for reads, then
            // layout, spare tag, lane pointer and element metadata.
            let pointer = buffer == .read ? 4 : 3
            for i in 0...pointer {
                let reg = read(first + i)
                code.move(Reg(i == pointer ? i + 1 : i), reg, callee.parameters[i])
            }
            let start = buffer == .read ? first : first + pointer + 1
            if buffer == .append && start < Frame.registers {
                // Beyond the register window push() has already spilled
                // each lane. Materialize just the register prefix here.
                for i in start..<min(stack.count, Frame.registers) {
                    code.access(register(i, stack[i]), stack[i], frame.spill(i), load: false)
                }
            }
            let offset = frame.spill(start)
            code.emit(0x910003e0 | UInt32(pointer) | UInt32(offset & 4095) << 10)
            if offset >= 4096 {
                code.emit(0x91400000 | UInt32(pointer * 33) | UInt32(offset >> 12) << 10)
            }
        }
        if callee.context == .method { code.access(20, .nativeUInt, frame.savedSelf!, load: false) }
        for (i, location) in arguments.locations.enumerated() where callee.recordBuffer == nil {
            let type = callee.parameters[i]
            let reg = read(first + i)
            switch location {
            case .presence: break // tag is implicit in the native payload
            case .register(let dest): code.move(dest, reg, type)
            case .stack(let offset): code.access(reg, type, offset, load: false, argument: true)
            }
        }
        stack.removeLast(callee.parameters.count)
        // Private aggregate convention. x8 points to the caller's spill slots
        // for the results. They are disjoint from arguments and live values.
        if callee.indirectResult && callee.recordBuffer == nil {
            let offset = frame.spill(first)
            code.emit(0x910003e8 | UInt32(offset & 4095) << 10) // add x8,sp,#lo
            if offset >= 4096 { code.emit(0x91400108 | UInt32(offset >> 12) << 10) }
            if callee.swiftRecord {
                // Bool and nested enum tags only write one byte. Clear
                // the spill slot so later word loads see a zero extension.
                for i in 0..<callee.resultCount where callee.resultType(i) == .bool || callee.resultType(i) == .i32 {
                    code.access(31, .u64, i * 8, load: false, base: 8)
                }
            }
        }
        if stringWitness != nil {
            // A generic extension already borrows Self in callee-saved x20.
            // Its witness table follows the String arguments and metadata.
            code.access(8, .nativeUInt, 8 * slot, load: true, base: Reg(callee.parameters.count - 1))
            code.emit(0xd63f0100) // blr x8
        } else if let witness {
            witnessBool(slot, layout: witness)
        } else {
            if callee.context == .instance {
                // Only a getter or single-argument allocator. No stack arguments.
                code.adjustStack(16, allocate: true)
                code.access(20, .nativeUInt, 0, load: false)
                code.move(20, Reg(callee.parameters.count - 1), .nativeUInt)
            }
            if callee.context == .willThrow { code.move(21, 0, .nativeUInt) }
            if callee.swiftError { code.emit(0xaa1f03f5) } // mov x21, xzr
            code.calls.append(.init(offset: code.words.count * 4, symbol: slot))
            code.emit(0x94000000)
            if callee.context == .willThrow { code.emit(0xaa1f03f5) }
            if callee.context == .method { code.access(20, .nativeUInt, frame.savedSelf!, load: true) }
            if callee.context == .instance {
                code.access(20, .nativeUInt, 0, load: true)
                code.adjustStack(16, allocate: false)
            }
        }
        for i in 0..<live {
            code.access(register(i, stack[i]), stack[i], frame.spill(i), load: true)
        }
        if callee.swiftError {
            code.move(register(first, callee.result), 0, callee.result)
            push(callee.result)
            code.move(register(first + 1, .nativeUInt), 21, .nativeUInt)
            push(.nativeUInt)
            code.emit(0xaa1f03f5)
        } else if callee.nullableResult {
            // A pair of Strings uses the first object word for Optional.none.
            let object = Reg(min(1, callee.moreResults.count - 1))
            let flag = code.compare(.ne, .u64, object, 31)
            code.set(register(first, .bool), if: flag)
            push(.bool)
            for (i, type) in callee.moreResults.enumerated() {
                code.move(register(first + i + 1, type), Reg(i), type)
                push(type)
            }
        } else if callee.swiftString || callee.swiftTuple {
            for i in 0..<callee.resultCount {
                let type = callee.resultType(i)
                let dest = register(first + i, type)
                // Runtime tuples use integer registers exclusively. Floating
                // elements are returned as their UInt64 bit patterns.
                if type == .f64 { code.rr(0x9e670000, dest, Reg(i)) } // fmov Dd, Xn
                else { code.move(dest, Reg(i), type) }
                if type == .bool { code.rr(0x12000000, dest, dest) }
                else { code.normalize(dest, type, checked: false) }
                push(type)
            }
        } else if callee.swiftOptional {
            // Swift returns a discriminator byte after the payload. For
            // a full-width Int that byte occupies a second register.
            // FTLS uses a separate true-for-some lane before the payload.
            let payload = callee.moreResults[0]
            let tag = register(first, .bool)
            let shift = UInt32(payload.bits)
            if shift == 64 { code.rr(0x12000000, tag, 1) } // and wTag,w1,#1
            else { code.rr(0xd3400000 | shift << 16 | shift << 10, tag, 0) } // ubfx #shift,#1
            code.rr(0x52000000, tag, tag) // eor wTag,wTag,#1
            push(.bool)
            let value = register(first + 1, payload)
            code.move(value, 0, payload)
            code.normalize(value, payload, checked: false)
            push(payload)
        } else if callee.resultCount > 1 || callee.recordBuffer == .read {
            for i in 0..<callee.resultCount {
                let type = callee.resultType(i)
                if first + i < Frame.registers {
                    code.access(register(first + i, type), type, frame.spill(first + i), load: true)
                }
                stack.append(type)
            }
        } else if callee.result != .void {
            let dest = register(first, callee.result)
            code.move(dest, 0, callee.result)
            if callee.result == .bool { code.rr(0x12000000, dest, dest) }
            else { code.normalize(dest, callee.result, checked: false) }
            push(callee.result)
        }
    }

    private mutating func backEdge(to start: Int) throws {
        let delta = start - code.words.count
        guard delta >= -(1 << 25) else { throw file.error(offset, "loop branch out of range") }
        code.emit(0x14000000 | (UInt32(truncatingIfNeeded: delta) & 0x03ffffff))
    }

    private mutating func patch(_ site: Int) throws {
        let delta = code.words.count - site
        if code.words[site] == 0x14000000 {
            guard delta < 1 << 25 else { throw file.error(offset, "branch out of range") }
            code.words[site] |= UInt32(delta)
        } else {
            guard delta < 1 << 18 else { throw file.error(offset, "conditional branch out of range") }
            code.words[site] |= UInt32(delta) << 5
        }
    }

    /// Make a vector operand from an existing packed value, a broadcast,
    /// or four scalar locations. The result register is still dead here
    /// and can be used to load scalar spills without clobbering either input.
    private mutating func vector(_ first: Int, broadcast: Bool, temp: Reg, scratch: Reg,
                                 body: borrowing Body) -> Reg {
        if !broadcast, let cached = loopInputs[first] { return cached }
        if !broadcast, let p = body.packed[first], p.lane == 0 { return 25 + Reg(p.group) }
        for i in 0..<(broadcast ? 1 : 4) {
            let slot = first + i
            let reg: Reg
            let lane: Reg
            if let p = body.packed[slot] {
                reg = 25 + Reg(p.group)
                lane = Reg(p.lane)
            } else if let home = frame.homes[slot] {
                reg = home
                lane = 0
            } else {
                code.access(scratch, .f32, frame.local(slot), load: true)
                reg = scratch
                lane = 0
            }
            if broadcast {
                code.rr(0x4e040400 | (lane << 19), temp, reg) // dup Vd.4s,Vn.s[lane]
            } else {
                let op: UInt32 = 0x6e040400 | (Reg(i) << 19) | (lane << 13)
                code.rr(op, temp, reg) // ins Vd.s[i],Vn.s[lane]
            }
        }
        return temp
    }

    private mutating func packed(_ op: PackedOperation, _ body: borrowing Body) {
        let dest = 25 + Reg(op.group)
        let a = vector(Int(op.left), broadcast: op.broadcastLeft, temp: 23, scratch: dest, body: body)
        let b = vector(Int(op.right), broadcast: op.broadcastRight, temp: 24, scratch: dest, body: body)
        let instruction: UInt32
        switch op.op {
        case .add: instruction = 0x4e20d400 // fadd Vd.4s,Vn.4s,Vm.4s
        case .sub: instruction = 0x4ea0d400
        case .mul: instruction = 0x6e20dc00
        case .div: instruction = 0x6e20fc00
        default: preconditionFailure("invalid packed operation")
        }
        code.rrr(instruction, dest, a, b)
    }

    /// A non-leaf function keeps scalar locals in memory. In a call-free
    /// loop its argument registers are free to hold invariant vector inputs.
    /// Never hoist a temporary produced by the loop, even conditionally.
    private mutating func prepareLoop(at start: Int, body: borrowing Body) {
        guard body.packedCount > 0, frame.homes.allSatisfy({ $0 == nil }),
              !controls.contains(where: { $0.kind == .loop }) else { return }
        var writes: Set<Int> = []
        var candidates: [Int] = []
        scan: for op in body.code[start...] {
            switch op {
            case .call, .optionalCallback, .callRecordCallback, .witnessBool, .witnessString, .loop: return
            case .repeatLoop: break scan
            case .set(let i): writes.insert(i)
            case .packed(let p):
                if !p.broadcastLeft { candidates.append(Int(p.left)) }
                if !p.broadcastRight { candidates.append(Int(p.right)) }
            default: break
            }
        }
        for first in candidates where loopInputs.count < 8 && loopInputs[first] == nil {
            let slots = first..<(first + 4)
            guard writes.isDisjoint(with: slots), slots.allSatisfy({ body.packed[$0] == nil }) else { continue }
            let reg = vector(first, broadcast: false, temp: Reg(loopInputs.count), scratch: 23, body: body)
            loopInputs[first] = reg
        }
    }

    // Wrapping arithmetic can use the native shift-and-add and immediate
    // forms without changing overflow behavior. Keep checked operations
    // on the flag- and width-checking path, even for constant operands.
    private mutating func immediate(_ type: Scalar, _ bits: UInt64, _ next: Instruction) -> Bool {
        guard case .binary(let op, let operand) = next, operand == type else { return false }
        let sf: Reg = type.bits == 64 ? 0x80000000 : 0
        let value: Reg
        switch op {
        case .wrapAdd, .wrapSub:
            guard bits <= 4095 else { return false }
            value = pop()
            let opcode: Reg = op == .wrapAdd ? 0x11000000 : 0x51000000
            code.rr(sf | opcode | (Reg(bits) << 10), value, value)
        case .wrapMul:
            let delta = bits &- 1
            guard delta.nonzeroBitCount == 1, delta.trailingZeroBitCount < type.bits else { return false }
            value = pop()
            code.rrr(sf | 0x0b000000 | (Reg(delta.trailingZeroBitCount) << 10), value, value, value)
        default: return false
        }
        code.normalize(value, type, checked: false)
        push(type)
        return true
    }

    mutating func generate(_ body: borrowing Body) throws -> MachineFunction {
        if let forward = body.forward {
            guard platform == .linux, (1...6).contains(forward.incoming),
                  (0..<forward.incoming).contains(forward.outgoing),
                  (1...4095).contains(forward.slot), body.code.isEmpty else {
                throw file.error(offset, "unsupported witness forwarding layout")
            }
            // Both calls borrow Self in x20. Move its metadata and witness
            // table down over the unused arguments without clobbering
            // either source. The witness returns to our original caller.
            let from = Reg(forward.incoming), to = Reg(forward.outgoing)
            code.move(to, from, .nativeUInt)
            code.move(to + 1, from + 1, .nativeUInt)
            code.access(16, .nativeUInt, 8 * forward.slot, load: true, base: to + 1)
            code.emit(0xd61f0200) // br x16
            return code
        }
        code.words.reserveCapacity(body.code.count * 2)
        prologue()
        var selection: Condition?
        var pc = 0
        while pc < body.code.count {
            defer { pc += 1 }
            let op = body.code[pc]
            switch op {
            case .literal(let type, let bits):
                if body.optimizeSelection, pc + 1 < body.code.count, case .set(let dst) = body.code[pc + 1],
                   let target = frame.homes[dst] {
                    code.literal(type, bits, target)
                    pc += 1
                    continue
                }
                if body.optimizeSelection, pc + 1 < body.code.count, immediate(type, bits, body.code[pc + 1]) {
                    pc += 1
                    continue
                }
                code.literal(type, bits, register(stack.count, type))
                push(type)
            case .get(let i):
                // Keep complete, balanced expressions in their register homes.
                // Compute before overwriting either input, including when
                // allocation has given the last use and result the same home.
                if body.optimizeSelection, let a = frame.homes[i], pc + 2 < body.code.count {
                    if case .convert(let from, let to) = body.code[pc + 1],
                       case .set(let dst) = body.code[pc + 2], let target = frame.homes[dst] {
                        code.convert(target, a, from, to)
                        pc += 2
                        continue
                    }
                    if pc + 3 < body.code.count, case .get(let j) = body.code[pc + 1], let b = frame.homes[j],
                       case .binary(let op, let t) = body.code[pc + 2], op.comparison {
                        switch body.code[pc + 3] {
                        case .branch, .test:
                            let condition = code.compare(op, t, a, b)
                            if case .test = body.code[pc + 3] {
                                controls[controls.count - 1].jump = code.words.count
                            } else {
                                controls.append(Control(kind: .branch, jump: code.words.count))
                            }
                            // Invert the low condition bit to branch on false.
                            code.emit(0x54000000 | (condition.rawValue ^ 1))
                            pc += 3
                            continue
                        default: break
                        }
                    }
                    if pc + 3 < body.code.count, case .binary(let op, let t) = body.code[pc + 2],
                       case .set(let dst) = body.code[pc + 3], let target = frame.homes[dst] {
                        if case .get(let j) = body.code[pc + 1], let b = frame.homes[j] {
                            code.binary(op, t, a, b, target)
                            pc += 3
                            continue
                        }
                        if case .literal(_, let amount) = body.code[pc + 1], op == .shl || op == .shr,
                           amount < t.bits {
                            let mask: Reg = t.bits == 64 ? 63 : 31
                            let width: Reg = t.bits == 64 ? 0x80400000 : 0
                            let shift = Reg(amount)
                            let base: Reg = op == .shr && t.signed ? 0x13000000 : 0x53000000
                            let rotate = op == .shr ? shift : (0 &- shift) & mask
                            let last = op == .shr ? mask : mask - shift
                            code.rr(base | width | rotate << 16 | last << 10, target, a)
                            if op == .shl { code.normalize(target, t, checked: false) }
                            pc += 3
                            continue
                        }
                    }
                }
                let type = body.locals[i]
                let reg = register(stack.count, type)
                if body.packedCount != 0, let lane = body.packed[i] {
                    code.rr(0x5e040400 | Reg(lane.lane) << 19, reg, 25 + Reg(lane.group)) // dup Sd,Vn.s[lane]
                } else if let home = frame.homes[i] { code.move(reg, home, type) }
                else { code.access(reg, type, frame.local(i), load: true) }
                push(type)
            case .set(let i):
                let type = body.locals[i]
                let reg = pop()
                if let home = frame.homes[i] { code.move(home, reg, type) }
                else { code.access(reg, type, frame.local(i), load: false) }
            case .packed(let op): packed(op, body)
            case .call(let slot): call(slot)
            case .borrowedLoad(let type, let offset):
                let pointer = pop()
                let byte = type == .u8 || type == .bool
                let displacement = byte ? offset : offset / 8
                let opcode: UInt32 = byte ? 0x39400000 : 0xf9400000
                code.rr(opcode | UInt32(displacement) << 10, register(stack.count, type), pointer)
                push(type)
            case .optionalCallback(let release): optionalCallback(release: release)
            case .callRecordCallback: callRecordCallback()
            case .witnessBool(let slot, let layout): call(slot, witness: layout)
            case .witnessString(let witness): call(Int(witness.slot), stringWitness: witness.signature)
            case .exit:
                if signature.swiftError {
                    let error = pop()
                    code.move(21, error, .nativeUInt)
                    let result = pop()
                    code.move(0, result, signature.result)
                } else if signature.nullableResult {
                    // Nil is created with a zero payload. An incoming nil
                    // may have unspecified count bits, but its object word
                    // remains null through copies and forwarding.
                    for i in signature.moreResults.indices.reversed() {
                        let payload = pop()
                        code.move(Reg(i), payload, signature.moreResults[i])
                    }
                    _ = pop()
                } else if signature.swiftTuple {
                    // Mixed floating tuples need a shared register assignment
                    // on both sides. Only imported helpers return them today.
                    assert((0..<signature.resultCount).allSatisfy { !signature.resultType($0).floating })
                    for i in (0..<signature.resultCount).reversed() {
                        let word = pop()
                        code.move(Reg(i), word, signature.resultType(i))
                    }
                } else if signature.swiftString {
                    let high = pop()
                    let low = pop()
                    code.move(0, low, .u64)
                    code.move(1, high, .u64)
                } else if signature.swiftOptional {
                    let payload = pop()
                    let some = pop()
                    let shift = UInt32(signature.moreResults[0].bits)
                    code.rr(0x52000000, 16, some) // eor w16,wSome,#1
                    if shift == 64 {
                        code.move(0, payload, .u64)
                        code.move(1, 16, .u32)
                    } else {
                        code.move(0, payload, .u32)
                        code.rrr(0xaa000000 | shift << 10, 0, 0, 16) // orr x0,x0,x16,lsl #shift
                    }
                } else if signature.resultCount > 1 {
                    if let saved = frame.savedResultPointer { code.access(8, .u64, saved, load: true) }
                    for i in (0..<signature.resultCount).reversed() {
                        let value = pop()
                        let type = signature.resultType(i)
                        let byte = signature.swiftRecord && (type == .bool || type == .i32)
                        code.access(value, byte ? .u8 : type, i * 8, load: false, base: 8, argument: byte)
                    }
                } else if signature.result != .void {
                    let result = pop()
                    code.move(0, result, signature.result)
                }
                epilogue()
            case .drop: stack.removeLast()
            case .unreachable: code.trap()
            case .not:
                let reg = pop()
                code.rr(0x71000000, 31, reg)
                code.set(reg, if: .equal)
                push(.bool)
            case .absolute(let type):
                let reg = pop()
                code.rr(type == .f32 ? 0x1e20c000 : 0x1e60c000, reg, reg)
                push(type)
            case .squareRoot(let type):
                let reg = pop()
                code.rr(type == .f32 ? 0x1e21c000 : 0x1e61c000, reg, reg)
                push(type)
            case .negate(let type):
                let reg = pop()
                code.negate(reg, type)
                push(type)
            case .convert(let from, let to):
                let reg = pop()
                code.convert(register(stack.count, to), reg, from, to)
                push(to)
            case .binary(let op, let type):
                let rhs = pop()
                let lhs = pop()
                if op.comparison, pc + 1 < body.code.count, case .select = body.code[pc + 1] {
                    selection = code.compare(op, type, lhs, rhs)
                    continue
                }
                let result = op.comparison ? Scalar.bool : type
                code.binary(op, type, lhs, rhs, register(stack.count, result))
                push(result)
            case .select(let type):
                let condition: Condition
                if let flags = selection {
                    condition = flags
                    selection = nil
                } else {
                    let flag = pop()
                    code.rr(0x71000000, 31, flag) // cmp Wflag, #0
                    condition = .unequal
                }
                let otherwise = pop()
                let value = pop()
                let opcode: UInt32 = type.bits == 64 ? 0x9a800000 : 0x1a800000
                code.rrr(opcode | (condition.rawValue << 12), value, value, otherwise) // csel
                push(type)
            case .branch, .booleanBranch:
                let cond = pop()
                let kind: Control.Kind
                if case .booleanBranch = op { kind = .boolean } else { kind = .branch }
                controls.append(Control(kind: kind, jump: code.words.count))
                code.emit(0x34000000 | cond)
            case .alternate:
                var control = controls.removeLast()
                if control.kind == .boolean { stack.removeLast() }
                let jump = code.words.count
                code.emit(0x14000000)
                try patch(control.jump)
                control.jump = jump
                controls.append(control)
            case .end:
                try patch(controls.removeLast().jump)
            case .loop:
                prepareLoop(at: pc + 1, body: body)
                controls.append(Control(kind: .loop, jump: 0, start: code.words.count))
            case .test:
                let cond = pop()
                controls[controls.count - 1].jump = code.words.count
                code.emit(0x34000000 | cond)
            case .breakLoop:
                let index = controls.lastIndex { $0.kind == .loop }!
                controls[index].breaks.append(code.words.count)
                code.emit(0x14000000)
            case .continueLoop:
                try backEdge(to: controls.last { $0.kind == .loop }!.start)
            case .repeatLoop:
                loopInputs.removeAll(keepingCapacity: true)
                let loop = controls.removeLast()
                try backEdge(to: loop.start)
                try patch(loop.jump)
                for site in loop.breaks { try patch(site) }
            }
        }
        if signature.result == .void { epilogue() }
        return code
    }
}

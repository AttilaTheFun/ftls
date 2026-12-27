/// Register numbers are the low five bits of Rd, Rn or Rm. The opcode
/// determines whether a field selects a general or floating-point register.
typealias Reg = UInt32

enum Condition: UInt32 {
    case equal = 0, unequal, carry, borrow, negative, positive, overflow, noOverflow
    case higher, lowerOrSame, greaterEqual, less, greater, lessEqual
}

extension MachineFunction {
    mutating func emit(_ word: UInt32) { words.append(word) }

    mutating func rr(_ opcode: UInt32, _ dest: Reg, _ src: Reg) {
        emit(opcode | (src << 5) | dest)
    }

    mutating func rrr(_ opcode: UInt32, _ dest: Reg, _ lhs: Reg, _ rhs: Reg) {
        rr(opcode | (rhs << 16), dest, lhs)
    }

    mutating func move(_ dest: Reg, _ src: Reg, _ type: Scalar) {
        if dest == src { return }
        if type.floating {
            rr(type == .f64 ? 0x1e604000 : 0x1e204000, dest, src) // fmov
        } else {
            rrr(type.bits == 64 ? 0xaa000000 : 0x2a000000, dest, 31, src) // orr with zr
        }
    }

    /// At most four instructions. MOVN avoids filling sign bits for small
    /// negative constants. MOVK replaces only the remaining non-default lanes.
    mutating func constant(_ dest: Reg, _ bits: UInt64, wide: Bool) {
        let sf: UInt32 = wide ? 0x80000000 : 0
        let count = wide ? 4 : 2
        let invert = UInt16(truncatingIfNeeded: bits >> ((count - 1) * 16)) == .max
        var first = true
        for i in 0..<count {
            let half = UInt16(truncatingIfNeeded: bits >> (16 * i))
            if half == (invert ? .max : 0) && (!first || i < count - 1) { continue }
            let op: UInt32 = first ? (invert ? 0x12800000 : 0x52800000) : 0x72800000
            let immediate = UInt32(first && invert ? ~half : half)
            emit(sf | op | (UInt32(i) << 21) | (immediate << 5) | dest)
            first = false
        }
    }

    mutating func literal(_ type: Scalar, _ bits: UInt64, _ dest: Reg) {
        constant(type.floating ? 16 : dest, bits, wide: type.bits == 64)
        if type.floating { rr(type == .f64 ? 0x9e670000 : 0x1e270000, dest, 16) }
    }

    mutating func convert(_ dest: Reg, _ src: Reg, _ from: Scalar, _ to: Scalar) {
        if from.integer && to.integer {
            if from.bits < 64 && to.bits == 64 && from.signed {
                rr(0x93407c00, dest, src) // sxtw
            } else if from.bits != to.bits && (from.bits == 64 || to.bits == 64) {
                rrr(0x2a000000, dest, 31, src) // mov Wd, Ws also clears the top half
            } else { move(dest, src, to) }
            normalize(dest, to, checked: false)
        } else if from.floating {
            rr(from == .f32 ? 0x1e22c000 : 0x1e624000, dest, src) // fcvt
        } else {
            var op: UInt32 = from.signed ? 0x1e220000 : 0x1e230000 // scvtf / ucvtf
            if to == .f64 { op |= 0x00400000 }
            if from.bits == 64 { op |= 0x80000000 }
            rr(op, dest, src)
        }
    }

    mutating func trap() { emit(0xd4200020) } // brk #1

    mutating func require(_ condition: Condition) {
        emit(0x54000040 | condition.rawValue) // b.cond .+8
        trap()
    }

    mutating func set(_ dest: Reg, if condition: Condition) {
        emit(0x1a9f07e0 | ((condition.rawValue ^ 1) << 12) | dest) // cset
    }

    mutating func normalize(_ reg: Reg, _ type: Scalar, checked: Bool) {
        guard type.bits < 32 else { return }
        let base: UInt32 = type.signed ? 0x13000000 : 0x53000000
        let op = base | UInt32(type.bits - 1) << 10 // sxtb, sxth, uxtb, uxth
        if checked {
            rr(op, 16, reg)
            rrr(0x6b000000, 31, 16, reg)
            require(.equal)
        } else {
            rr(op, reg, reg)
        }
    }

    mutating func negate(_ reg: Reg, _ type: Scalar) {
        if type.floating {
            rr(type == .f32 ? 0x1e214000 : 0x1e614000, reg, reg)
        } else {
            rrr(type.bits == 64 ? 0xeb000000 : 0x6b000000, reg, 31, reg)
            if type.bits >= 32 { require(.noOverflow) }
            else { normalize(reg, type, checked: true) }
        }
    }

    mutating func compare(_ op: Binary, _ type: Scalar, _ a: Reg, _ b: Reg) -> Condition {
        let wide = type.bits == 64
        let sf: UInt32 = wide ? 0x80000000 : 0
        if type.floating {
            rrr(wide ? 0x1e602000 : 0x1e202000, 0, a, b) // fcmp
        } else {
            rrr(sf | 0x6b000000, 31, a, b)
        }
        // For unordered FCMP the flags are NZCV=0011. LO/LS and GT/GE
        // all evaluate false, unlike the signed integer LT/LE conditions.
        switch op {
        case .eq: return .equal
        case .ne: return .unequal
        case .lt: return type.signed ? .less : .borrow
        case .le: return type.signed ? .lessEqual : .lowerOrSame
        case .gt: return type.signed || type.floating ? .greater : .higher
        case .ge: return type.signed || type.floating ? .greaterEqual : .carry
        default: preconditionFailure("invalid comparison")
        }
    }

    mutating func binary(_ op: Binary, _ type: Scalar, _ a: Reg, _ b: Reg, _ dest: Reg) {
        let wide = type.bits == 64
        let sf: UInt32 = wide ? 0x80000000 : 0
        if op.comparison {
            let condition = compare(op, type, a, b)
            set(dest, if: condition)
            return
        }
        if type.floating {
            let base: UInt32 = wide ? 0x1e600000 : 0x1e200000
            switch op {
            case .add: rrr(base | 0x2800, dest, a, b)
            case .sub: rrr(base | 0x3800, dest, a, b)
            case .mul: rrr(base | 0x0800, dest, a, b)
            case .div: rrr(base | 0x1800, dest, a, b)
            default: preconditionFailure("invalid floating operation")
            }
            return
        }

        switch op {
        case .bitAnd, .bitOr, .bitXor:
            let code: UInt32 = op == .bitAnd ? 0x0a000000 : (op == .bitOr ? 0x2a000000 : 0x4a000000)
            rrr(code | sf, dest, a, b)
        case .shl, .shr:
            // The frontend handles negative counts and overshifts first.
            let code: UInt32 = op == .shl ? 0x1ac02000 : (type.signed ? 0x1ac02800 : 0x1ac02400)
            rrr(code | sf, dest, a, b)
            if op == .shl { normalize(dest, type, checked: false) }
        case .wrapAdd, .wrapSub, .wrapMul:
            let code: UInt32 = op == .wrapAdd ? 0x0b000000 : (op == .wrapSub ? 0x4b000000 : 0x1b007c00)
            rrr(code | sf, dest, a, b)
            normalize(dest, type, checked: false)
        case .add, .sub:
            rrr((op == .add ? 0x2b000000 : 0x6b000000) | sf, dest, a, b)
            if type.bits < 32 { normalize(dest, type, checked: true) }
            else if type.signed { require(.noOverflow) }
            else { require(op == .add ? .borrow : .carry) }
        case .mul:
            if wide {
                // Compare the high product with the sign extension of the low
                // product (or zero for unsigned). Compute high before replacing a.
                rrr(type.signed ? 0x9b407c00 : 0x9bc07c00, 16, a, b)
                rrr(0x9b007c00, dest, a, b)
                if type.signed { rrr(0xeb80fc00, 31, 16, dest) } // cmp x16, xd, asr #63
                else { rr(0xf1000000, 31, 16) }
                require(.equal)
            } else if type.bits == 32 {
                rrr(type.signed ? 0x9b207c00 : 0x9ba07c00, dest, a, b) // smull / umull
                rrr(type.signed ? 0xeb20c000 : 0xeb204000, 31, dest, dest)
                require(.equal)
            } else {
                rrr(0x1b007c00, dest, a, b)
                normalize(dest, type, checked: true)
            }
        case .div, .rem:
            // AArch64 division returns zero for divisor zero. Swift must trap.
            emit(sf | 0x35000040 | b) // cbnz .+8
            trap()
            if type.signed {
                constant(16, UInt64.max << (type.bits - 1), wide: wide)
                rrr(sf | 0x6b000000, 31, a, 16)
                emit(0x54000081) // b.ne .+16
                rr(sf | 0x31000400, 31, b) // cmn b,#1
                require(.unequal)
            }
            rrr(sf | (type.signed ? 0x1ac00c00 : 0x1ac00800), op == .div ? dest : 16, a, b)
            if op == .rem { rrr(sf | 0x1b008000 | a << 10, dest, 16, b) } // msub
        default: preconditionFailure("unlowered binary operator")
        }
    }
}

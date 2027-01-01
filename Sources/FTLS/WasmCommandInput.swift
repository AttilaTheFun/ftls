/// Guest-only WASI input. Explicit limits cover the terminal's 65,536
/// UTF-16 code units even if every unit needs three UTF-8 bytes. Page 0
/// belongs to print. Pages 1...3 hold one line, 4...12 hold the decoded
/// UTF-8 (at most one U+FFFD per byte), page 13 buffers short reads.
enum CommandInput {
    static let pages: UInt8 = 14
    private static let line: UInt64 = 65536
    static let text: UInt64 = 4 * 65536
    private static let buffer: UInt64 = 13 * 65536
    static let inputLimit: UInt64 = 3 * 65536
    private static let capacity: UInt64 = 4096
    static let status = buffer + capacity

    /// Return 0 on EOF with no pending bytes, or the exclusive end
    /// address of the decoded line. An empty line still enters the arm.
    static func read(decode: Int, importIndex: UInt8) -> WasmBuffer {
        var b = WasmBuffer()
        b.bytes = [1,5,0x7f] // 0 raw end, 1 cursor, 2 count (-1 at EOF), 3 byte, 4 offered
        b.i32(line)
        b.bytes += [0x21,0, 0x41,12, 0x28,2,0, 0x21,1, 0x41,16, 0x28,2,0, 0x21,2]
        b.bytes += [0x20,2, 0x41,0, 0x48, 0x04,0x40, 0x41,0, 0x0f, 0x0b]
        b.bytes += [0x02,0x40, 0x03,0x40] // done, next byte
        b.consumeFuel()
        b.bytes += [0x20,1, 0x20,2, 0x46, 0x04,0x40]
        b.i32(0)
        b.i32(buffer)
        b.bytes += [0x36,2,0, 0x41,4]
        // Offer min(4096, remaining). Only when the line actually needs
        // more bytes at the limit, probe one byte to distinguish EOF.
        b.i32(capacity)
        b.bytes += [0x23,3, 0x23,3]
        b.i32(capacity)
        b.bytes += [0x4b, 0x1b, 0x22,4] // select, local.tee offered
        b.bytes += [0x20,4, 0x45, 0x6a, 0x22,4] // zero becomes one
        b.bytes += [0x36,2,0, 0x41,8, 0x41,0x7f, 0x36,2,0] // count poisoned
        b.bytes += [0x41,0, 0x41,0, 0x41,1, 0x41,8, 0x10,importIndex] // fd_read(0,0,1,8)
        b.trapIf()
        b.bytes += [0x41,8, 0x28,2,0, 0x22,2, 0x20,4, 0x4b] // count > offered
        b.trapIf()
        b.bytes += [0x20,2, 0x23,3, 0x4b] // count > remaining
        b.commandLimit(1)
        b.bytes += [0x23,3, 0x20,2, 0x6b, 0x24,3]
        b.bytes += [0x41,0, 0x21,1, 0x20,2, 0x45, 0x04,0x40]
        b.bytes += [0x41,16, 0x41,0x7f, 0x36,2,0] // EOF is sticky
        b.bytes += [0x20,0]
        b.i32(line)
        b.bytes += [0x46, 0x04,0x40, 0x41,0, 0x0f, 0x0b]
        b.bytes += [0x20,0]
        b.local(0x10, decode)
        b.bytes += [0x0f, 0x0b, 0x0b] // unterminated final line
        b.i32(buffer)
        b.bytes += [0x20,1, 0x6a, 0x2d,0,0, 0x21,3]
        b.increment(1)
        b.bytes += [0x20,3, 0x41,10, 0x46, 0x0d,1] // break on LF
        b.bytes += [0x20,0]
        b.i32(text)
        b.byte(0x4f)
        b.trapIf()
        b.bytes += [0x20,0, 0x20,3, 0x3a,0,0]
        b.increment(0)
        b.bytes += [0x0c,0, 0x0b, 0x0b]
        b.bytes += [0x41,12, 0x20,1, 0x36,2,0, 0x41,16, 0x20,2, 0x36,2,0]
        // Strip CR only immediately before LF.
        b.bytes += [0x20,0]
        b.i32(line)
        b.bytes += [0x4b, 0x04,0x40, 0x20,0, 0x41,1, 0x6b, 0x2d,0,0, 0x41,13, 0x46, 0x04,0x40]
        b.bytes += [0x20,0, 0x41,1, 0x6b, 0x21,0, 0x0b, 0x0b, 0x20,0]
        b.local(0x10, decode)
        b.byte(0x0b)
        return b
    }

    /// Swift replaces each maximal ill-formed UTF-8 subpart with one
    /// replacement character. A rejected continuation starts a new scalar.
    static func decode() -> WasmBuffer {
        var b = WasmBuffer()
        // 0 raw end, 1 cursor, 2 destination, 3 lead offset, 4 byte,
        // 5 missing continuations, 6 low and 7 high for the next byte.
        b.bytes = [1,7,0x7f]
        b.i32(line)
        b.bytes += [0x21,1]
        b.i32(text)
        b.bytes += [0x21,2]
        b.bytes += [0x02,0x40, 0x03,0x40]
        b.bytes += [0x20,1, 0x20,0, 0x46, 0x0d,1]
        b.consumeFuel() // one scalar or maximal ill-formed subpart
        b.bytes += [0x20,1, 0x22,3, 0x2d,0,0, 0x21,4]
        b.increment(1)
        b.bytes += [0x20,4]
        b.i32(128)
        b.bytes += [0x49, 0x04,0x40, 0x20,2, 0x20,4, 0x3a,0,0]
        b.increment(2)
        b.bytes += [0x0c,1, 0x0b] // ASCII
        b.bytes += [0x02,0x40] // break here to replace malformed input
        b.bytes += [0x20,4]
        b.i32(0xc2)
        b.bytes += [0x49, 0x0d,0, 0x20,4]
        b.i32(0xf4)
        b.bytes += [0x4b, 0x0d,0]
        b.bytes += [0x41,1, 0x20,4]
        b.i32(0xe0)
        b.bytes += [0x4f, 0x6a, 0x20,4]
        b.i32(0xf0)
        b.bytes += [0x4f, 0x6a, 0x21,5]
        b.continuationRange()
        // Disallow overlong encodings, surrogates and values above U+10FFFF.
        for (lead, bound, slot): (UInt64, UInt64, UInt8) in
            [(0xe0,0xa0,6),(0xed,0x9f,7),(0xf0,0x90,6),(0xf4,0x8f,7)] {
            b.bytes += [0x20,4]
            b.i32(lead)
            b.bytes += [0x46, 0x04,0x40]
            b.i32(bound)
            b.bytes += [0x21,slot, 0x0b]
        }
        b.bytes += [0x03,0x40, 0x20,1, 0x20,0, 0x46, 0x0d,1]
        b.bytes += [0x20,1, 0x2d,0,0, 0x22,4, 0x20,6, 0x49, 0x0d,1]
        b.bytes += [0x20,4, 0x20,7, 0x4b, 0x0d,1]
        b.increment(1)
        b.continuationRange()
        b.bytes += [0x20,5, 0x41,1, 0x6b, 0x22,5, 0x0d,0, 0x0b]
        b.bytes += [0x20,2, 0x20,3, 0x20,1, 0x20,3, 0x6b, 0xfc,10,0,0] // memory.copy
        b.bytes += [0x20,2, 0x20,1, 0x20,3, 0x6b, 0x6a, 0x21,2, 0x0c,1, 0x0b]
        for byte: UInt64 in [0xef,0xbf,0xbd] {
            b.bytes += [0x20,2]
            b.i32(byte)
            b.bytes += [0x3a,0,0]
            b.increment(2)
        }
        b.bytes += [0x0c,0, 0x0b, 0x0b, 0x20,2, 0x0b]
        return b
    }
}

extension WasmBuffer {
    mutating func commandLimit(_ reason: UInt8) {
        bytes += [0x04,0x40] // if
        literal(.i32, CommandInput.status)
        bytes += [0x41,reason, 0x3a,0,0, 0x00, 0x0b] // store one byte, trap
    }

    // Check the entire string including all uses of the input and LF
    // before writing any part of it. Divide to avoid multiplication overflow.
    mutating func checkLine(fixed: Int, copies: Int) {
        literal(.i32, UInt64(fixed))
        bytes += [0x23,2, 0x4b] // fixed > remaining
        commandLimit(2)
        bytes += [0x20,0]
        literal(.i32, CommandInput.text)
        bytes += [0x6b, 0x23,2]
        literal(.i32, UInt64(fixed))
        bytes.append(0x6b)
        literal(.i32, UInt64(copies))
        bytes += [0x6e, 0x4b] // input length > (remaining - fixed) / copies
        commandLimit(2)
    }
}

private extension WasmBuffer {
    mutating func i32(_ value: UInt64) { literal(.i32, value) }

    mutating func increment(_ slot: UInt8) {
        bytes += [0x20,slot, 0x41,1, 0x6a, 0x21,slot]
    }

    mutating func continuationRange() {
        i32(0x80)
        bytes += [0x21,6]
        i32(0xbf)
        bytes += [0x21,7]
    }
}

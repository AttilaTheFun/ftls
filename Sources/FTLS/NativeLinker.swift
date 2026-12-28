/// A freestanding Linux ARM64 link. Calls remain unresolved in each
/// MachineFunction until the complete layout is known. No object files
/// or temporary files are involved.
struct NativeLinker {
    static let headerSize = 64 + 2 * 56
    static let startSize = 16
    private static let base = 0x400000

    private(set) var image: [UInt8] = []
    private(set) var currentEntry: String?
    private var previous: [MachineFunction] = []
    private var offsets: [Int] = []

    func error(_ message: String) -> CompilerDiagnostic {
        SourceFile(name: "<link>", source: "").error(0, message)
    }

    mutating func link(_ index: Index, _ bodies: [MachineFunction], entry: String,
                       metrics: inout Metrics) throws -> [UInt8] {
        guard index.values?.imports.isEmpty != false else {
            throw error("freestanding images cannot import system math functions")
        }
        guard let slot = index.declarations.indices.first(where: { entryName(index, $0) == entry }) else { throw error("expected a unique top-level func \(entry)() -> Int32") }
        let bytes = try link(bodies, entry: slot, metrics: &metrics)
        currentEntry = entry
        return bytes
    }

    func entryName(_ index: Index, _ slot: Int) -> String? {
        let decl = index.declarations[slot]
        guard decl.function.kind == .free, decl.function.name == decl.symbol,
              decl.signature == Signature(parameters: [], result: .i32) else { return nil }
        if let values = index.values, values.functions[slot].result != .scalar(.i32) { return nil }
        return decl.symbol
    }

    mutating func link(_ bodies: [MachineFunction], entry: Int, metrics: inout Metrics) throws -> [UInt8] {
        let start = ContinuousClock.now
        guard bodies.indices.contains(entry) else { throw error("invalid entry point") }
        var layout: [Int] = []
        layout.reserveCapacity(bodies.count + 1)
        var size = Self.headerSize + Self.startSize
        for body in bodies {
            layout.append(size)
            // Keep positions stable for small edits, but always match a
            // clean build. Include all padding in the byte comparison.
            size += (body.words.count * 4 + 15) & ~15
            guard size < 1 << 27 else { throw error("image exceeds ARM64 direct branch limit") }
        }
        layout.append(size)
        let rebuild = layout != offsets
        if rebuild {
            image = header(size: size)
            image.append(contentsOf: repeatElement(0, count: size - image.count))
        }
        let entryWord = branch(from: Self.headerSize, to: layout[entry])
        write(entryWord, at: Self.headerSize)
        for (i, body) in bodies.enumerated() {
            if !rebuild && previous[i] == body { continue }
            rewrite(body, slot: i, positions: layout, metrics: &metrics)
        }
        offsets = layout
        previous = bodies
        metrics.linkingNS += elapsed(start)
        return image
    }

    private mutating func rewrite(_ body: MachineFunction, slot i: Int, positions: [Int],
                                  metrics: inout Metrics) {
        let base = positions[i]
        var cursor = base
        for word in body.words {
            write(word, at: cursor)
            cursor += 4
        }
        while cursor < positions[i + 1] {
            write(0, at: cursor)
            cursor += 4
        }
        for site in body.calls {
            let pc = base + site.offset
            write(branch(from: pc, to: positions[site.symbol]), at: pc)
            metrics.relocationsApplied += 1
        }
        metrics.functionsLinked += 1
    }

    // A refreshed scalar index and matching entry guarantee that every
    // symbol still names the same slot. Check all changed files before
    // writing any bytes so a size change can fall back to a full layout.
    struct Edit {
        let first: Int
        let bodies: [MachineFunction]
    }

    mutating func update(_ edits: [Edit], metrics: inout Metrics) -> Bool {
        let start = ContinuousClock.now
        defer { metrics.linkingNS += elapsed(start) }
        for edit in edits {
            for (i, body) in edit.bodies.enumerated() {
                let slot = edit.first + i
                let padded = (body.words.count * 4 + 15) & ~15
                guard offsets[slot + 1] - offsets[slot] == padded else { return false }
            }
        }
        for edit in edits {
            for (i, body) in edit.bodies.enumerated() {
                let slot = edit.first + i
                if previous[slot] == body { continue }
                rewrite(body, slot: slot, positions: offsets, metrics: &metrics)
                previous[slot] = body
            }
        }
        metrics.linkLayoutReused = true
        return true
    }

    mutating func load(_ text: UnsafeRawBufferPointer, entryOffset: Int) {
        image = header(size: text.count + Self.headerSize + Self.startSize)
        image.append(contentsOf: text)
        write(branch(from: Self.headerSize, to: entryOffset), at: Self.headerSize)
    }

    mutating func patch(_ from: Int, to destination: Int) {
        write(branch(from: from, to: destination), at: from)
    }

    private func branch(from pc: Int, to destination: Int) -> UInt32 {
        0x94000000 | (UInt32(truncatingIfNeeded: (destination - pc) / 4) & 0x03ffffff)
    }

    private mutating func write(_ word: UInt32, at i: Int) {
        image[i] = UInt8(truncatingIfNeeded: word)
        image[i + 1] = UInt8(truncatingIfNeeded: word >> 8)
        image[i + 2] = UInt8(truncatingIfNeeded: word >> 16)
        image[i + 3] = UInt8(truncatingIfNeeded: word >> 24)
    }

    private func header(size: Int) -> [UInt8] {
        var out = Bytes()
        out.words(0x464c457f, 0x00010102, 0, 0) // ELF64, little-endian, System V
        out.words(2 | (183 << 16), 1) // ET_EXEC, EM_AARCH64
        out.quads(Self.base + Self.headerSize, 64, 0) // entry, phoff, shoff
        out.words(0, 64 | (56 << 16), 2, 0)
        out.words(1, 5) // PT_LOAD, read and execute
        out.quads(0, Self.base, Self.base, size, size, 65536)
        out.words(0x6474e551, 6) // PT_GNU_STACK, read and write
        out.quads(0, 0, 0, 0, 0, 16)
        // bl entry, mov x8, #__NR_exit, svc #0, brk #0
        for word: UInt32 in [0x94000000, 0xd2800ba8, 0xd4000001, 0xd4200000] { out.u32(word) }
        return out.data
    }
}

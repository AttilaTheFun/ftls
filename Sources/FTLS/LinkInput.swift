/// Version 1 stores Linux AArch64 instructions and unresolved call sites.
/// This is a private compiler artifact. Treat it like a native object file:
/// validating its structure cannot establish the trustworthiness of its code.
public enum LinkInput {
    private static let magic = 0x494c5446 // FTLI
    private static let version = 1
    private static let prefix = NativeLinker.headerSize + NativeLinker.startSize

    static func encode(_ index: Index, _ bodies: [MachineFunction]) throws -> [UInt8] {
        let linker = NativeLinker()
        guard index.values?.imports.isEmpty != false else {
            throw linker.error("freestanding inputs cannot import system math functions")
        }
        var out = Bytes()
        out.words(magic, version, bodies.count)
        var text = 0
        for (i, function) in bodies.enumerated() {
            let size = function.words.count * 4
            text += (size + 15) & ~15
            guard text + prefix < 1 << 27 else { throw linker.error("image exceeds ARM64 direct branch limit") }
            let name = linker.entryName(index, i) ?? ""
            out.words(size, name.utf8.count, function.calls.count)
            out.data.append(contentsOf: name.utf8)
            for site in function.calls { out.words(site.offset, site.symbol) }
        }
        out.align(16)
        out.data.reserveCapacity(out.count + text)
        for function in bodies {
            for word in function.words { out.u32(word) }
            out.align(16)
        }
        return out.data
    }

    /// Borrow a contiguous buffer for this call only. The caller can map an
    /// immutable file and unmap it as soon as this method returns.
    public static func link(_ bytes: UnsafeRawBufferPointer, entry: String = "main") throws -> Artifact {
        let start = ContinuousClock.now
        var linker = NativeLinker()
        let invalid = linker.error("invalid Linux ARM64 link input")
        var cursor = 0
        func read() throws -> Int {
            guard bytes.count - cursor >= 4 else { throw invalid }
            let word = bytes.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
            cursor += 4
            guard let number = Int(exactly: UInt32(littleEndian: word)) else { throw invalid }
            return number
        }
        guard try read() == magic, try read() == version else { throw invalid }
        let count = try read()
        guard count <= (bytes.count - cursor) / 12, count < (1 << 27) / 16 else { throw invalid }
        var offsets: [Int] = []
        var calls: [MachineFunction.Call] = []
        var size = prefix
        var entryOffset: Int?
        for i in 0..<count {
            if i & 1023 == 0 { try Task.checkCancellation() }
            let length = try read(), nameSize = try read(), callCount = try read()
            guard length > 0, length % 4 == 0, length < (1 << 27) - size,
                  nameSize <= bytes.count - cursor, callCount <= length / 4 else { throw invalid }
            offsets.append(size)
            if nameSize > 0 {
                let end = cursor + nameSize
                let encoded = bytes[cursor..<end]
                let name = String(decoding: encoded, as: UTF8.self)
                guard name.utf8.elementsEqual(encoded) else { throw invalid }
                if name == entry {
                    guard entryOffset == nil else { throw invalid }
                    entryOffset = size
                }
                cursor = end
            }
            var previous = -1
            for _ in 0..<callCount {
                let offset = try read(), target = try read()
                guard offset % 4 == 0, offset < length, offset > previous, target < count else { throw invalid }
                calls.append(.init(offset: size + offset, symbol: target))
                previous = offset
            }
            size += (length + 15) & ~15
            guard size < 1 << 27 else { throw invalid }
        }
        guard let entryOffset else { throw linker.error("missing Int32 entry '\(entry)'") }
        cursor += (-cursor) & 15
        guard bytes.count - cursor == size - prefix else { throw invalid }
        // The padded text is contiguous. Copy straight into the final image,
        // without deserializing per-function instruction arrays.
        let text = UnsafeRawBufferPointer(rebasing: bytes[cursor...])
        linker.load(text, entryOffset: entryOffset)
        for site in calls {
            let value = text.loadUnaligned(fromByteOffset: site.offset - prefix, as: UInt32.self)
            guard UInt32(littleEndian: value) == 0x94000000 else { throw invalid }
            linker.patch(site.offset, to: offsets[site.symbol])
        }
        var metrics = Metrics()
        metrics.functions = count
        metrics.functionsLinked = count
        metrics.relocationsApplied = calls.count
        metrics.linkingNS = elapsed(start)
        return Artifact(bytes: linker.image, metrics: metrics)
    }
}

import FTLSCore

/// Cases are in declaration order. An empty list denotes a namespace.
struct EnumDescriptor: Sendable {
    let name: String
    let cases: [String]
}

/// Swift ABI records for non-generic, payload-free enums on AArch64 ELF.
/// The object writer keeps its six original sections and appends each of these
/// sections and its relocation table. No target addresses are known here.
struct ELFMetadata {
    private enum Section: Int, CaseIterable {
        case descriptors, metadata, typeRefs, fields, registrations

        var name: String {
            switch self {
            case .descriptors: ".rodata"
            case .metadata: ".data.rel.ro"
            case .typeRefs: "swift5_typeref"
            case .fields: "swift5_fieldmd"
            case .registrations: "swift5_type_metadata"
            }
        }

        var alignment: Int {
            switch self {
            case .metadata: 8
            case .typeRefs: 2
            default: 4
            }
        }

        // Each local section symbol follows STN_UNDEF. The section numbers
        // skip the six fixed sections and the null section.
        var symbol: Int { 1 + rawValue }
        var index: Int { 7 + rawValue * 2 }
    }

    private struct Part {
        var data = Bytes()
        var relocations = Bytes()

        mutating func pointer(to symbol: Int, offset: Int = 0, absolute: Bool = false) {
            // R_AARCH64_ABS64 or R_AARCH64_PREL32, with an explicit addend.
            relocations.quads(data.count, (symbol << 32) | (absolute ? 257 : 261), offset)
            data.zeroes(absolute ? 8 : 4)
        }
    }

    private var parts = [Part]()
    private(set) var locals = Bytes()
    private(set) var globals = Bytes()
    private(set) var textRelocations = Bytes()
    var localCount: Int { locals.count / 24 }
    var sectionCount: Int { parts.count * 2 }

    var byteBound: Int {
        var count = locals.count + globals.count + textRelocations.count
        for part in parts {
            count += part.data.count + part.relocations.count + 256
        }
        return count
    }

    // Payload-free tags occupy a byte for 2...256 cases. Dynamic casts,
    // Optional and generic storage use the Swift value witness table, not
    // FTLS's internal i32 lanes. The runtime handles additional tag bytes.
    private mutating func byteWitnesses(count: Int, text: inout Bytes, code: Int,
                                        getTag: Int, storeTag: Int) -> Int {
        precondition((2...256).contains(count))
        let copy = text.count
        text.words(0x39400022, 0x39000002) // ldrb w2,[x1] ; strb w2,[x0]
        let noop = text.count
        text.words(0xd65f03c0) // ret, leaving the destination in x0

        // Tail-call the standard library, passing a case-count-specific
        // extra-inhabitant callback in the last argument register.
        let get = text.count
        text.words(0x10000043) // adr x3, .+8
        textRelocations.quads(text.count, (getTag << 32) | 282, 0) // R_AARCH64_JUMP26
        text.words(0x14000000)
        let delta = (count - 1) << 10
        // Values below count are valid. Unused bytes give 1-based tags.
        text.words(0x39400000, 0x71000000 | delta, 0x1a9f8000, 0xd65f03c0) // ldrb, subs, csel hi, ret

        let store = text.count
        text.words(0x10000044) // adr x4, .+8
        textRelocations.quads(text.count, (storeTag << 32) | 282, 0)
        text.words(0x14000000)
        text.words(0x11000021 | delta) // add w1,w1,#(count-1)
        let inject = text.count
        text.words(0x39000001, 0xd65f03c0) // strb w1,[x0] ; ret
        let tag = text.count
        text.words(0x39400000, 0xd65f03c0) // ldrb w0,[x0] ; ret

        let rw = Section.metadata.rawValue
        let start = parts[rw].data.count
        for address in [copy, noop, copy, copy, copy, copy, get, store] {
            parts[rw].pointer(to: code, offset: address, absolute: true)
        }
        parts[rw].data.quads(1, 1) // size, stride
        parts[rw].data.words(0x200000, 256 - count) // HasEnumWitnesses and extra inhabitants
        for address in [tag, noop, inject] {
            parts[rw].pointer(to: code, offset: address, absolute: true)
        }
        return start
    }

    mutating func emit(module: String, owners: [EnumDescriptor], text: inout Bytes,
                       strings: inout Bytes, functionCount: Int) throws {
        guard !owners.isEmpty else { return }
        for section in Section.allCases {
            parts.append(Part())
            locals.words(0, (section.index << 16) | 3) // STB_LOCAL, STT_SECTION
            locals.quads(0, 0)
        }

        let hasCases = owners.contains { !$0.cases.isEmpty }
        if hasCases {
            locals.words(0, (1 << 16) | 3) // .text section symbol
            locals.quads(0, 0)
        }
        let first = 1 + localCount + functionCount
        let empty = owners.contains { $0.cases.isEmpty }
        if empty {
            globals.words(strings.string("$sytWV"), 0x10)
            globals.quads(0, 0)
        }
        let getTag = first + globals.count / 24
        if hasCases {
            for symbol in ["swift_getEnumTagSinglePayloadGeneric", "swift_storeEnumTagSinglePayloadGeneric"] {
                globals.words(strings.string(symbol), 0x12)
                globals.quads(0, 0)
            }
        }
        var tables: [Int: Int] = [:]

        let ro = Section.descriptors.rawValue
        let rw = Section.metadata.rawValue
        let refs = Section.typeRefs.rawValue
        let fields = Section.fields.rawValue
        let registrations = Section.registrations.rawValue

        // Module context descriptor. All namespaces in this object share it.
        parts[ro].data.words(0, 0, 4)
        _ = parts[ro].data.string(module)
        for type in owners {
            let owner = type.name
            let count = type.cases.count
            if count != 0 && tables[count] == nil {
                tables[count] = byteWitnesses(count: count, text: &text, code: localCount,
                                              getTag: getTag, storeTag: getTag + 1)
            }
            guard let prefix = SwiftSymbol.enumContext(module: module, name: owner) else {
                throw SourceFile(name: module, source: "").error(0, "cannot encode Swift enum context")
            }

            let name = parts[ro].data.string(owner)
            parts[ro].data.align(4)
            let descriptor = parts[ro].data.count
            let value = parts[rw].data.count + 16
            let accessor = first + globals.count / 24
            // STV_HIDDEN for internal types, STV_PROTECTED for public namespaces.
            let visibility = count == 0 ? 0x300 : 0x200
            globals.words(strings.string(prefix + "Ma"), 0x00010012 | visibility)
            globals.quads(text.count, 16)
            globals.words(strings.string(prefix + "Mn"), (Section.descriptors.index << 16) | visibility | 0x11)
            globals.quads(descriptor, 28)
            globals.words(strings.string(prefix + "N"), (Section.metadata.index << 16) | visibility | 0x11)
            globals.quads(value, 16)

            // MetadataResponse { x0 = &metadata, x1 = complete }. ADRP and
            // ADD use the page and low 12 bits of the same address.
            let target = Section.metadata.symbol << 32
            textRelocations.quads(text.count, target | 275, value)
            textRelocations.quads(text.count + 4, target | 277, value)
            text.words(0x90000000, 0x91000000, 0xaa1f03e1, 0xd65f03c0)

            // Unique enum. Parent and name are local relative pointers.
            parts[ro].data.words(0x52)
            parts[ro].data.u32(UInt32(truncatingIfNeeded: -descriptor - 4))
            parts[ro].data.u32(UInt32(truncatingIfNeeded: name - descriptor - 8))
            parts[ro].pointer(to: accessor)
            let fieldOffset = parts[fields].data.count
            parts[ro].pointer(to: Section.fields.symbol, offset: fieldOffset)
            parts[ro].data.words(0, count)

            parts[rw].data.quads(0)
            if let table = tables[count] {
                parts[rw].pointer(to: Section.metadata.symbol, offset: table, absolute: true)
            } else {
                parts[rw].pointer(to: first, absolute: true)
            }
            parts[rw].data.quads(0x201) // MetadataKind::Enum
            parts[rw].pointer(to: Section.descriptors.symbol, offset: descriptor, absolute: true)

            // Symbolic reference to a context descriptor, then a field
            // descriptor with one empty-payload record per case.
            let typeRef = parts[refs].data.count
            parts[refs].data.data.append(1)
            parts[refs].pointer(to: Section.descriptors.symbol, offset: descriptor)
            parts[refs].data.zeroes(1)
            parts[fields].pointer(to: Section.typeRefs.symbol, offset: typeRef)
            parts[fields].data.words(0, (12 << 16) | 2, count)
            for item in type.cases {
                let fieldName = parts[ro].data.string(item)
                parts[fields].data.words(0, 0)
                parts[fields].pointer(to: Section.descriptors.symbol, offset: fieldName)
            }
            parts[registrations].pointer(to: Section.descriptors.symbol, offset: descriptor)
        }
    }

    /// Lay out the extra sections before the section-name table.
    func layout(at start: Int, names: inout Bytes, data: inout Bytes, headers: inout Bytes) {
        guard !parts.isEmpty else { return }
        for section in Section.allCases {
            let part = parts[section.rawValue]
            data.zeroes((-(start + data.count)) & (section.alignment - 1))
            let flags = section == .metadata ? 3 : 2
            headers.section(names.string(section.name), 1, start + data.count, part.data.count,
                            flags: flags, alignment: section.alignment)
            data.append(part.data)
            data.zeroes((-(start + data.count)) & 7)
            headers.section(names.string(".rela" + section.name), 4, start + data.count, part.relocations.count,
                            flags: 0x40, link: 3, info: section.index, alignment: 8, stride: 24)
            data.append(part.relocations)
        }
    }
}

import FTLSCore

/// Swift ABI records for non-generic, caseless enum namespaces on AArch64 ELF.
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
    var localCount: Int { parts.count }
    var sectionCount: Int { parts.count * 2 }

    var byteBound: Int {
        var count = locals.count + globals.count + textRelocations.count
        for part in parts {
            count += part.data.count + part.relocations.count + 256
        }
        return count
    }

    mutating func emit(module: String, owners: [String], text: inout Bytes,
                       strings: inout Bytes, functionCount: Int) throws {
        guard !owners.isEmpty else { return }
        for section in Section.allCases {
            parts.append(Part())
            locals.words(0, (section.index << 16) | 3) // STB_LOCAL, STT_SECTION
            locals.quads(0, 0)
        }

        // The Swift runtime's empty tuple value witnesses also describe an
        // empty enum. The metadata address point is two words into its record.
        let witnesses = 1 + localCount + functionCount
        globals.words(strings.string("$sytWV"), 0x10)
        globals.quads(0, 0)

        let ro = Section.descriptors.rawValue
        let rw = Section.metadata.rawValue
        let refs = Section.typeRefs.rawValue
        let fields = Section.fields.rawValue
        let registrations = Section.registrations.rawValue

        // Module context descriptor. All namespaces in this object share it.
        parts[ro].data.words(0, 0, 4)
        _ = parts[ro].data.string(module)
        for owner in owners {
            guard let prefix = SwiftSymbol.enumContext(module: module, name: owner) else {
                throw SourceFile(name: module, source: "").error(0, "cannot encode Swift enum context")
            }

            let name = parts[ro].data.string(owner)
            parts[ro].data.align(4)
            let descriptor = parts[ro].data.count
            let value = parts[rw].data.count + 16
            let accessor = witnesses + globals.count / 24
            // STB_GLOBAL, STV_PROTECTED. References inside a shared library
            // bind to the same records exported to official Swift clients.
            globals.words(strings.string(prefix + "Ma"), 0x00010312)
            globals.quads(text.count, 16)
            globals.words(strings.string(prefix + "Mn"), (Section.descriptors.index << 16) | 0x311)
            globals.quads(descriptor, 28)
            globals.words(strings.string(prefix + "N"), (Section.metadata.index << 16) | 0x311)
            globals.quads(value, 16)

            // MetadataResponse { x0 = &metadata, x1 = complete }. ADRP and
            // ADD use the page and low 12 bits of the same address.
            let target = Section.metadata.symbol << 32
            textRelocations.quads(text.count, target | 275, value)
            textRelocations.quads(text.count + 4, target | 277, value)
            text.words(0x90000000, 0x91000000, 0xaa1f03e1, 0xd65f03c0)

            // TypeContextDescriptorFlags for a unique enum with no payload
            // or empty cases. Parent and name are local relative pointers.
            parts[ro].data.words(0x52)
            parts[ro].data.u32(UInt32(truncatingIfNeeded: -descriptor - 4))
            parts[ro].data.u32(UInt32(truncatingIfNeeded: name - descriptor - 8))
            parts[ro].pointer(to: accessor)
            let fieldOffset = parts[fields].data.count
            parts[ro].pointer(to: Section.fields.symbol, offset: fieldOffset)
            parts[ro].data.words(0, 0)

            parts[rw].data.quads(0)
            parts[rw].pointer(to: witnesses, absolute: true)
            parts[rw].data.quads(0x201) // MetadataKind::Enum
            parts[rw].pointer(to: Section.descriptors.symbol, offset: descriptor, absolute: true)

            // Symbolic reference to a context descriptor, then a field
            // descriptor with zero records and an entry for type lookup.
            let typeRef = parts[refs].data.count
            parts[refs].data.data.append(1)
            parts[refs].pointer(to: Section.descriptors.symbol, offset: descriptor)
            parts[refs].data.zeroes(1)
            parts[fields].pointer(to: Section.typeRefs.symbol, offset: typeRef)
            parts[fields].data.words(0, (12 << 16) | 2, 0)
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

/// AArch64 relocatable objects. See Apple's mach-o/loader.h, mach-o/nlist.h,
/// mach-o/arm64/reloc.h and Arm AAELF64. All offsets are byte offsets.
struct MachineFunction: Sendable, Equatable {
    struct Call: Sendable, Equatable {
        let offset: Int
        let symbol: Int
    }
    var words: [UInt32] = []
    var calls: [Call] = []
}

struct ObjectFile {
    let index: Index
    let bodies: [MachineFunction]

    private struct Entry {
        var offset: Int
        var size: Int
        var name: Int
        var hidden = false
    }

    private struct Table {
        var definitions = 0
        var text = Bytes()
        var strings = Bytes()
        var entries: [Entry] = []
        var calls: [MachineFunction.Call] = []
    }

    private static let commands = 72 + 80 + 24 + 24 + 80
    private static let machText = 32 + commands
    private static let elfText = 64

    /// Only a session with a refreshed scalar index can use these offsets.
    /// The object contains no body-dependent metadata other than sizes
    /// and call relocations, so stable functions need only their text.
    struct Image {
        var bytes: [UInt8]
        let offsets: [Int]

        mutating func update(_ old: EncodedFile, _ new: EncodedFile, first: Int) -> Bool {
            guard case .arm64(let before) = old, case .arm64(let after) = new,
                  before.count == after.count else { return false }
            for i in after.indices {
                let body = after[i]
                guard body.words.count == before[i].words.count, body.calls == before[i].calls else { return false }
                if body.words == before[i].words { continue }
                var offset = offsets[first + i]
                for word in body.words {
                    bytes[offset] = UInt8(truncatingIfNeeded: word)
                    bytes[offset + 1] = UInt8(truncatingIfNeeded: word >> 8)
                    bytes[offset + 2] = UInt8(truncatingIfNeeded: word >> 16)
                    bytes[offset + 3] = UInt8(truncatingIfNeeded: word >> 24)
                    offset += 4
                }
            }
            return true
        }
    }

    #if arch(wasm32)
    func emit(_ platform: ARM64Platform, keepOffsets: Bool = false, range: Range<Int>? = nil, source: String? = nil) throws -> Image {
        throw SourceFile(name: source ?? "<object>", source: "").error(0, "native object output requires a 64-bit host")
    }
    #else
    func emit(_ platform: ARM64Platform, keepOffsets: Bool = false, range: Range<Int>? = nil, source: String? = nil) throws -> Image {
        let definitions = range ?? bodies.indices
        var table = Table()
        table.definitions = definitions.count
        table.strings.zeroes(1)
        for slot in definitions {
            let decl = index.declarations[slot]
            let body = bodies[slot]
            let start = table.text.count
            // Other primaries reference the public entry. Only the async
            // entry or swift_once callback calls its synchronous helper.
            let builder = decl.function.isAsync || decl.recordMember?.storedLiteral == true ||
                (decl.enumEntry != nil && decl.function.kind == .typeGetter)
            let name = builder ? decl.symbol + "_ftls" : decl.symbol
            let symbol = table.strings.string(platform == .macOS ? "_" + name : name)
            table.entries.append(Entry(offset: start, size: body.words.count * 4, name: symbol, hidden: builder || decl.hidden))
            for word in body.words { table.text.u32(word) }
            for site in body.calls {
                table.calls.append(.init(offset: start + site.offset, symbol: site.symbol))
            }
        }
        let imports = index.values?.imports ?? []
        let metadataOperations = index.values?.metadataOperations ?? 0..<0
        var classCalls: [(offset: Int, symbol: String)] = []
        if !metadataOperations.isEmpty {
            // The metadata writer also defines initializers and accessors.
            // Resolve these calls there so a whole object never imports its
            // own definitions or publishes unused operations.
            let count = bodies.count
            table.calls.removeAll { site in
                let slot = site.symbol - count
                guard metadataOperations.contains(slot) else { return false }
                classCalls.append((site.offset, imports[slot].symbol))
                return true
            }
        }
        if range != nil || !metadataOperations.isEmpty {
            // Calls use module-wide indices. A file defines only its own
            // range and has undefined entries for other symbols it uses.
            var external: [Int: Int] = [:]
            for i in table.calls.indices {
                let call = table.calls[i]
                let slot: Int
                if definitions.contains(call.symbol) {
                    slot = call.symbol - definitions.lowerBound
                } else if let known = external[call.symbol] {
                    slot = known
                } else {
                    slot = table.entries.count
                    external[call.symbol] = slot
                    let name = call.symbol < bodies.count ? index.declarations[call.symbol].symbol
                        : imports[call.symbol - bodies.count].symbol
                    let symbol = table.strings.string(platform == .macOS ? "_" + name : name)
                    let hidden = call.symbol < bodies.count && index.declarations[call.symbol].hidden
                    table.entries.append(Entry(offset: 0, size: 0, name: symbol, hidden: hidden))
                }
                table.calls[i] = .init(offset: call.offset, symbol: slot)
            }
        } else {
            for item in imports {
                let symbol = table.strings.string(platform == .macOS ? "_" + item.symbol : item.symbol)
                table.entries.append(Entry(offset: 0, size: 0, name: symbol))
            }
        }
        var metadata = ELFMetadata()
        if platform == .linux, let api = index.interface, api.version >= 2 || !index.byteEnums.isEmpty ||
            !classCalls.isEmpty || index.values?.describedRecords.isEmpty == false {
            // Emit one descriptor per namespace, including for split-object
            // builds. The file defining the first exported method owns it.
            let included = range.map { slots in Set(slots.map { index.declarations[$0].symbol }) }
            var seen: Set<String> = []
            // A file can consist entirely of enum declarations with no
            // function slots. Give each record to its defining source.
            var owners = index.byteEnums.filter { source == nil || $0.source == source }
            let forwards = index.values?.textForwards ?? []
            for item in api.exports {
                guard let owner = item.enumOwner, seen.insert(owner).inserted else { continue }
                if let defining = forwards.first(where: { $0.item.enumOwner == owner }) {
                    guard source == nil || defining.source == source else { continue }
                } else if included?.contains(item.symbol) == false { continue }
                owners.append(EnumDescriptor(name: owner, cases: []))
            }
            let records = (api.wordRecords ?? []).filter { record in
                guard let source else { return true }
                return index.values?.records[record.name]?.0.file.name == source
            }
            var described: [ELFMetadata.DescribedEntry] = []
            if let values = index.values {
                for shape in values.describedRecords.values.sorted(by: { $0.name < $1.name }) {
                    let owner = values.records[shape.name]?.0.file.name
                    if let source, owner != source { continue }
                    // An extension in an earlier primary can add a getter
                    // or an initializer with identical machine lanes.
                    let slots = definitions.filter {
                        index.declarations[$0].function.owner == shape.name && values.functions[$0].tree.file.name == owner
                    }
                    let lanes: [Scalar] = [.bool] + Array(repeating: .nativeInt, count: shape.words - 1)
                    guard let setup = slots.first(where: { index.declarations[$0].function.kind == .initializer }),
                          let getter = slots.first(where: {
                              let fn = index.declarations[$0].function
                              return fn.kind == .getter && fn.name == "description"
                          }),
                          index.declarations[setup].signature.parameters == shape.inputs,
                          index.declarations[setup].signature.indirectResult,
                          index.declarations[setup].signature.result == .bool,
                          index.declarations[setup].signature.moreResults == lanes,
                          index.declarations[getter].signature.parameters == lanes,
                          index.declarations[getter].signature.result == .u64,
                          index.declarations[getter].signature.moreResults == [.u64] else {
                        throw SourceFile(name: shape.name, source: "").error(0, "unsupported described record ABI")
                    }
                    described.append(.init(shape: shape, initializer: setup - definitions.lowerBound,
                                           getter: getter - definitions.lowerBound,
                                           indirectString: index.declarations[getter].signature.indirectResult))
                }
            }
            var initializers: [String: (Int, Signature)] = [:]
            var identityGetters: [String: ELFMetadata.IdentityGetter] = [:], descriptionGetters: [String: Int] = [:]
            if records.contains(where: { $0.needsWrapper }) {
                for slot in definitions {
                    let fn = index.declarations[slot].function
                    if fn.kind == .initializer, fn.result == "Self", index.declarations[slot].recordMember == nil, index.declarations[slot].projection == nil {
                        initializers[fn.owner] = (slot - definitions.lowerBound, index.declarations[slot].signature)
                    }
                    if fn.kind == .getter, fn.name == "description", fn.isPublic {
                        descriptionGetters[fn.owner] = table.entries[slot - definitions.lowerBound].offset
                    }
                    if fn.kind == .getter, fn.name == "id" {
                        let local = slot - definitions.lowerBound
                        identityGetters[fn.owner] = (table.entries[local].offset, local, index.declarations[slot].signature)
                    }
                }
            }
            // An extension can borrow a table-backed record or emit an
            // async descriptor without defining its own nominal type.
            let needsRecordTable = definitions.contains { slot in
                let decl = index.declarations[slot]
                return decl.function.isAsync || (decl.enumEntry != nil && decl.function.kind == .typeGetter) ||
                    decl.recordMember?.wrapsReceiver == true || decl.recordMember?.typeMember == true ||
                    (decl.projection != nil && index.values?.wordRecords[decl.function.owner]?.usesTable == true)
            }
            let protocols = (api.protocols ?? []).filter { source == nil || index.protocolSources[$0.name] == source }
            let classes = (api.rootClasses ?? []).filter { source == nil || index.classSources[$0.name] == source }
            var observers: [String: Int] = [:]
            for slot in definitions where index.declarations[slot].function.name == "didSet.body" {
                let owner = index.declarations[slot].function.owner
                observers[owner] = table.entries[slot - definitions.lowerBound].offset
            }
            var destructors: [String: Int] = [:]
            for slot in definitions where index.declarations[slot].function.kind == .deinitializer {
                let owner = index.declarations[slot].function.owner
                destructors[owner] = table.entries[slot - definitions.lowerBound].offset
            }
            try metadata.emit(module: api.name, owners: owners, records: records, described: described, protocols: protocols,
                              classes: classes, destructors: destructors, observers: observers,
                              initializers: initializers, identityGetters: identityGetters,
                              descriptionGetters: descriptionGetters, text: &table.text,
                              strings: &table.strings, functionCount: table.entries.count, needsRecordTable: needsRecordTable)
            for entry in forwards where source == nil || source == entry.source {
                metadata.textForward(entry.item.symbol, to: entry.target, text: &table.text, strings: &table.strings)
            }
            for item in api.actorNamespaces ?? [] where owners.contains(where: { $0.name == item.name }) {
                let setters = (api.actorInstallers ?? []).filter { $0.owner == item.name }
                    .flatMap { $0.inputs.map(\.property) }
                try metadata.actorStorage(item, module: api.name, protocols: api.protocols ?? [],
                                          borrowedSetters: Set(setters), text: &table.text, strings: &table.strings)
            }
            for label in api.integerLabels ?? [] {
                if let slot = index.values?.integerInitializers[label], definitions.contains(slot),
                   let symbol = SwiftSymbol.integerInitializer(module: api.name, label: label) {
                    metadata.integerInitializer(symbol, slot: slot - definitions.lowerBound,
                                                text: &table.text, strings: &table.strings)
                }
            }
            let declared = Set(owners.map(\.name))
            // Extension-only objects can have no descriptor sections.
            // Emit each property alongside the type it extends.
            for item in api.unions ?? [] where declared.contains(item.name) {
                for entry in item.entries ?? [] where entry.form == .getter {
                    if let getter = entry.symbol(module: api.name, owner: item.name) {
                        metadata.computedProperty(getter, strings: &table.strings)
                    }
                }
            }
            for record in records {
                for member in record.members ?? [] where member.isCollectionOrRecordGetter || member.form == .recordDouble || member.form == .recordInt || member.form == .recordBool || member.form == .recordText || member.form == .textGetter || member.form == .indirectText || member.form == .directText ||
                    member.form == .optionalSelf || member.form == .selfValue || member.form == .optionalText {
                    if let getter = SwiftSymbol.recordMember(module: api.name, owner: record.name, member: member) {
                        metadata.computedProperty(getter, strings: &table.strings)
                    }
                }
                for flag in record.flagGetters ?? [] {
                    if let base = SwiftSymbol.recordContext(module: api.name, name: record.name, member: flag) {
                        metadata.computedProperty(base + "Sbvg", strings: &table.strings)
                    }
                }
                for entry in record.projections ?? [] where !entry.initializer && entry.listLabel == nil {
                    if let getter = SwiftSymbol.projection(module: api.name, owner: record.name, entry: entry) {
                        metadata.computedProperty(getter, strings: &table.strings)
                    }
                }
            }
            for item in api.rawEnums ?? [] where declared.contains(item.name) {
                for member in item.members ?? [] where member.getter && member.typeProperty == nil {
                    if let getter = member.symbol(module: api.name, owner: item.name) {
                        metadata.computedProperty(getter, strings: &table.strings)
                    }
                }
            }
            for slot in definitions {
                let decl = index.declarations[slot]
                if decl.function.isAsync, let plan = index.values?.functions[slot].asyncForward {
                    metadata.asyncDefault(decl.symbol, plan: plan, input: decl.signature.parameters.count,
                                          slot: slot - definitions.lowerBound, text: &table.text, strings: &table.strings)
                    continue
                }
                if let entry = decl.namespaceFactory, let type = index.values?.wordRecords[entry.type] {
                    metadata.namespaceFactory(type, name: entry.symbol, slot: slot - definitions.lowerBound,
                                              text: &table.text, strings: &table.strings)
                }
                if let member = decl.recordMember,
                   let name = SwiftSymbol.recordMember(module: api.name, owner: decl.function.owner, member: member) {
                    if let args = member.factoryArguments, let records = index.values?.wordRecords,
                       let owner = records[decl.function.owner] {
                        try metadata.recordFactory(args, nullable: member.form == .maybeFactory(args), signature: decl.signature, owner: owner, records: records,
                                                   name: name, slot: slot - definitions.lowerBound,
                                                   text: &table.text, strings: &table.strings)
                    } else if member.wrapsReceiver, let records = index.values?.wordRecords,
                       let owner = records[decl.function.owner] {
                        metadata.managedMethod(member, signature: decl.signature, owner: owner, records: records, name: name,
                                               slot: slot - definitions.lowerBound, text: &table.text, strings: &table.strings)
                    } else {
                        metadata.recordMember(member, name: name, slot: slot - definitions.lowerBound,
                                              tagList: index.values?.wordRecords[decl.function.owner]?.directTagList == true,
                                              text: &table.text, strings: &table.strings)
                    }
                }
                if let name = decl.recordFlag, let record = index.values?.wordRecords[decl.function.owner] {
                    metadata.recordFlag(record, name: name, slot: slot - definitions.lowerBound,
                                        text: &table.text, strings: &table.strings)
                }
                if let entry = decl.projection, let values = index.values,
                   let record = values.wordRecords[decl.function.owner],
                   let symbol = SwiftSymbol.projection(module: api.name, owner: record.name, entry: entry),
                   let prefix = SwiftSymbol.enumContext(module: api.name, name: entry.type) {
                    try metadata.unionEntry(nil, symbol: symbol, slot: slot - definitions.lowerBound,
                                            layout: values.nativeUnions[entry.type]!.layout,
                                            fields: values.payloads[.record(entry.type)]!, record: entry.listLabel == nil ? record : nil,
                                            parameters: decl.signature.parameters, listResult: entry.listLabel != nil,
                                            consumes: entry.initializer, infallible: entry.infallible == true, accessor: prefix + "Ma",
                                            hidden: decl.hidden, text: &table.text, strings: &table.strings)
                }
                if let (owner, member) = decl.unionEntry, let index = index.values,
                   let symbol = member.symbol(module: api.name, owner: owner) {
                    let result = member.form == .getter ? member.element ?? owner : owner
                    var input: (UnionLayout, [Field?], String)?
                    if member.form == .payloadInitializer {
                        guard let type = member.element, let layout = index.nativeUnions[type]?.layout,
                              let fields = index.payloads[.record(type)],
                              let prefix = SwiftSymbol.enumContext(module: api.name, name: type) else {
                            throw SourceFile(name: api.name, source: "").error(0, "unsupported payload initializer argument")
                        }
                        input = (layout, fields, prefix + "Ma")
                    }
                    try metadata.unionEntry(member, symbol: symbol, slot: slot - definitions.lowerBound,
                                            layout: index.nativeUnions[result]!.layout, fields: index.payloads[.record(result)]!,
                                            input: input,
                                            text: &table.text, strings: &table.strings)
                }
                guard let entry = decl.enumEntry else { continue }
                if decl.function.kind == .typeGetter {
                    metadata.recordMember(.init(staticString: decl.function.name, array: decl.function.result == "[String]"),
                                          name: entry,
                                          slot: slot - definitions.lowerBound,
                                          text: &table.text, strings: &table.strings)
                    continue
                }
                metadata.enumMember(entry, slot: slot - definitions.lowerBound,
                                    arguments: decl.signature.parameters.count - 1,
                                    optional: decl.function.result == "Int?",
                                    text: &table.text, strings: &table.strings)
            }
        }
        for site in classCalls {
            metadata.classCall(site.symbol, at: site.offset, strings: &table.strings)
        }
        guard metadata.pendingFallbacks.isEmpty else {
            throw SourceFile(name: "<module>", source: "").error(0, "missing static decoding addressor")
        }
        // Mach-O's r_symbolnum is 24 bits and r_address is signed. Keep
        // every file offset representable, including tables and alignment.
        let bound = table.text.count + table.strings.count + table.calls.count * 24
            + table.entries.count * 24 + 1024 + metadata.byteBound
        guard bound < Int(Int32.max), table.entries.count < 1 << 24 else {
            throw SourceFile(name: "<module>", source: "").error(0, "object file exceeds format limits")
        }
        let start = platform == .macOS ? Self.machText : Self.elfText
        let offsets = keepOffsets ? table.entries.map { start + $0.offset } : []
        return Image(bytes: platform == .macOS ? machO(table) : elf(table, metadata), offsets: offsets)
    }

    private func machO(_ table: borrowing Table) -> [UInt8] {
        let segmentSize = 72 + 80
        let commands = Self.commands
        let text = Self.machText
        let relocations = (text + table.text.count + 7) & ~7
        let symbols = relocations + table.calls.count * 8
        let strings = symbols + table.entries.count * 16
        var out = Bytes()
        // MH_MAGIC_64, CPU_TYPE_ARM64, ARM64_ALL, MH_OBJECT
        out.words(0xfeedfacf, 0x0100000c, 0, 1, 4, commands, 0x2000, 0)
        out.words(0x19, segmentSize) // LC_SEGMENT_64
        out.zeroes(16)
        out.quads(0, table.text.count, text, table.text.count)
        out.words(7, 7, 1, 0)
        out.fixedName("__text")
        out.fixedName("__TEXT")
        out.quads(0, table.text.count)
        out.words(text, 2, table.calls.isEmpty ? 0 : relocations, table.calls.count, 0x80000400, 0, 0, 0)
        out.words(0x32, 24, 1, 14 << 16, 0, 0) // LC_BUILD_VERSION, macOS 14
        out.words(2, 24, symbols, table.entries.count, strings, table.strings.count) // LC_SYMTAB
        out.words(0xb, 80, 0, 0, 0, table.definitions, table.definitions, table.entries.count - table.definitions) // LC_DYSYMTAB
        out.zeroes(48)
        out.append(table.text)
        out.align(8)
        // ARM64_RELOC_BRANCH26 | extern | length=2 | pcrel, descending address.
        for call in table.calls.reversed() {
            out.words(call.offset, 0x2d000000 | call.symbol)
        }
        for (slot, entry) in table.entries.enumerated() {
            out.words(entry.name, slot < table.definitions ? 0x010f : 0x01) // N_SECT or N_UNDF, N_EXT
            out.quads(entry.offset)
        }
        out.append(table.strings)
        return out.data
    }

    private func elf(_ table: borrowing Table, _ metadata: borrowing ELFMetadata) -> [UInt8] {
        var names = Bytes()
        names.zeroes(1)
        let textName = names.string(".text")
        let relaName = names.string(".rela.text")
        let symName = names.string(".symtab")
        let strName = names.string(".strtab")
        let shstrName = names.string(".shstrtab")
        let stackName = names.string(".note.GNU-stack")
        let text = Self.elfText
        let relocations = (text + table.text.count + 7) & ~7
        let symbols = relocations + table.calls.count * 24 + metadata.textRelocations.count
        let firstGlobal = 1 + metadata.localCount
        let strings = symbols + (table.entries.count + firstGlobal) * 24 + metadata.globals.count
        let extra = strings + table.strings.count
        var contents = Bytes(), sections = Bytes()
        metadata.layout(at: extra, names: &names, data: &contents, headers: &sections)
        let sectionNames = extra + contents.count
        let headers = (sectionNames + names.count + 7) & ~7
        var out = Bytes()
        out.words(0x464c457f, 0x00010102, 0, 0) // ELF64, little endian
        out.words(0x00b70001, 1) // ET_REL, EM_AARCH64
        out.quads(0, 0, headers)
        out.words(0, 64, 64 << 16, (7 + metadata.sectionCount) | 5 << 16)
        out.append(table.text)
        out.align(8)
        for call in table.calls {
            let symbol = metadata.storedGetters[call.symbol] ?? (call.symbol + firstGlobal)
            out.quads(call.offset, (symbol << 32) | 283, 0) // R_AARCH64_CALL26
        }
        out.append(metadata.textRelocations)
        out.zeroes(24) // STN_UNDEF
        out.append(metadata.locals)
        for (slot, entry) in table.entries.enumerated() {
            // STB_GLOBAL and STT_FUNC allow linking across primaries. Use
            // STV_HIDDEN for module-internal symbols on both sides of a call.
            let info = slot < table.definitions ? 0x00010012 : 0x12
            out.words(entry.name, info | (entry.hidden ? 0x200 : 0))
            out.quads(entry.offset, entry.size)
        }
        out.append(metadata.globals)
        out.append(table.strings)
        out.append(contents)
        out.append(names)
        out.align(8)
        out.zeroes(64)
        out.section(textName, 1, text, table.text.count, flags: 6, alignment: 4)
        out.section(relaName, 4, relocations, symbols - relocations, flags: 0x40, link: 3,
                    info: 1, alignment: 8, stride: 24)
        out.section(symName, 2, symbols, strings - symbols, link: 4, info: firstGlobal, alignment: 8, stride: 24)
        out.section(strName, 3, strings, table.strings.count)
        out.section(shstrName, 3, sectionNames, names.count)
        out.section(stackName, 1, headers, 0)
        out.append(sections)
        return out.data
    }
    #endif
}

struct Bytes {
    var data: [UInt8] = []
    var count: Int { data.count }

    mutating func append(_ other: borrowing Bytes) { data.append(contentsOf: other.data) }
    mutating func zeroes(_ n: Int) { data.append(contentsOf: repeatElement(0, count: n)) }
    mutating func align(_ n: Int) { zeroes((-count) & (n - 1)) }

    mutating func string(_ text: String) -> Int {
        let offset = count
        data.append(contentsOf: text.utf8)
        data.append(0)
        return offset
    }

    mutating func fixedName(_ text: String) {
        data.append(contentsOf: text.utf8)
        zeroes(16 - text.utf8.count)
    }

    mutating func u32(_ word: UInt32) {
        var value = word.littleEndian
        withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
    }

    mutating func words(_ values: Int...) {
        for value in values { u32(UInt32(value)) }
    }

    mutating func quads(_ values: Int...) {
        for value in values {
            u32(UInt32(truncatingIfNeeded: value))
            u32(UInt32(truncatingIfNeeded: value >> 32))
        }
    }

    mutating func section(_ name: Int, _ type: Int, _ offset: Int, _ size: Int,
                          flags: Int = 0, link: Int = 0, info: Int = 0,
                          alignment: Int = 1, stride: Int = 0) {
        words(name, type)
        quads(flags, 0, offset, size)
        words(link, info)
        quads(alignment, stride)
    }
}

import FTLSCore

/// Cases are in declaration order. An empty list denotes a namespace.
struct EnumDescriptor: Sendable {
    struct Constant: Sendable {
        let stem: String
        let bits: UInt64
    }
    let name: String
    let cases: [String]
    var rawValues: [String]?
    var iterable = false
    var source: String?
    var exported = false
    var codable = false
    var union: UnionLayout?
    var customCases = false
    var customDecoder = false
    var constructors: [String] = []
    var constants: [Constant] = []
    struct PairCase: Sendable {
        let index: Int
        let type: String
    }
    var pair: PairCase?

    /// In a multi-payload enum of String and (String, String), the tag
    /// indexes both the reflection type and the arity bit in this mask.
    struct StringCases: Sendable {
        let references: [String]
        let pairs: Int

        init?(_ tree: FileTree, _ id: NodeID) {
            let items = tree.children(id)
            guard (2...32).contains(items.count) else { return nil }
            var entries = [String](), mask = 0
            func label(_ value: String?) -> String {
                guard let value else { return "" }
                return String(value.utf8.count) + value
            }
            for (i, item) in items.enumerated() {
                let types = tree.children(item)
                let first = tree.associatedLabels[item], second = tree.secondAssociatedLabels[item]
                guard (1...2).contains(types.count), types.allSatisfy({ tree.text($0) == "String" }),
                      [first, second].compactMap({ $0 }).allSatisfy(isIdentifier),
                      second == nil || second != first else { return nil }
                if types.count == 2 {
                    entries.append("SS" + label(first) + "_SS" + label(second) + "t")
                    mask |= 1 << i
                } else {
                    entries.append(first == nil ? "SS" : "SS" + label(first) + "_t")
                }
            }
            guard mask != 0 else { return nil }
            references = entries
            pairs = mask
        }
    }
    var strings: StringCases?
}

#if !arch(wasm32)
/// Swift ABI records for payload-free enums and frozen records on AArch64 ELF.
/// The object writer keeps its six original sections and appends each of these
/// sections and its relocation table. No target addresses are known here.
struct ELFMetadata {
    typealias IdentityGetter = (offset: Int, slot: Int, signature: Signature)
    private enum Section: Int, CaseIterable {
        case descriptors, metadata, typeRefs, fields, registrations, conformances, associations, caches, protocols

        var name: String {
            switch self {
            case .descriptors: ".rodata"
            case .metadata: ".data.rel.ro"
            case .typeRefs: "swift5_typeref"
            case .fields: "swift5_fieldmd"
            case .registrations: "swift5_type_metadata"
            case .conformances: "swift5_protocol_conformances"
            case .associations: "swift5_assocty"
            case .caches: ".data"
            case .protocols: "swift5_protocols"
            }
        }

        var alignment: Int {
            switch self {
            case .metadata, .caches: 8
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
    // Nested types are emitted after the record containing their field.
    private var nestedFields: [String: (parent: Int, references: [Int])] = [:]
    private var exported = false
    private var firstGlobal = 0
    private var recordTables: [String: Int] = [:]
    private var cells: [String: Int] = [:]
    private var helpers: [String: Int] = [:]
    private(set) var locals = Bytes()
    private(set) var globals = Bytes()
    private(set) var textRelocations = Bytes()
    // Local function slot to ELF symbol. Only the once callback calls
    // the literal builder directly. Regular callers share its storage.
    private(set) var storedGetters: [Int: Int] = [:]
    private var alignedConstants = false
    private var defaultAliases: [String: [String]] = [:]
    // Coding tables precede the once-initializing addressors in this object.
    private(set) var pendingFallbacks: [String: [Int]] = [:]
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

    private mutating func stringEnumWitnesses(emptyCount: Int, pair: Bool = false, getTag: Int, storeTag: Int,
                                              text: inout Bytes, strings: inout Bytes) -> Int {
        let bufferCopy = text.count
        if pair {
            // The pair cannot fit in Swift's inline three-word buffer.
            retainValueBuffer(text: &text, strings: &strings)
        }
        let take = text.count
        if pair { text.words(0xa9410c22, 0xa9010c02) }
        text.words(0xa9400c22, 0xa9000c02, 0xd65f03c0) // ldp / stp the two String words
        let destroy = text.count
        let runtime = pair ? "ftls1_pairEnum_" : "ftls1_stringEnum_"
        tailCall(runtime + "destroy", text: &text, strings: &strings)
        var entries: [Int] = []
        for op in ["copy", "assign", "takeAssign"] {
            entries.append(text.count)
            tailCall(runtime + op, text: &text, strings: &strings)
        }
        // Swift reserves object words 0..<4096. Empty cases occupy the
        // first emptyCount. The remaining extra inhabitants are numbered
        // from one. Let the generic runtime handle an outer tag byte.
        let bias = (emptyCount - 1) << 10
        let get = text.count
        text.words(0x10000043)
        textRelocations.quads(text.count, (getTag << 32) | 282, 0)
        text.words(0x14000000)
        // ldr x9,[x0,#8]; cmp x9,#4096; csel w9,w9,wzr,lo
        // subs w0,w9,#bias; csel w0,w0,wzr,hi
        text.words(0xf9400409, 0xf140053f, 0x1a9f3129, 0x71000120 | bias, 0x1a9f8000, 0xd65f03c0)
        let store = text.count
        text.words(0x10000044)
        textRelocations.quads(text.count, (storeTag << 32) | 282, 0)
        text.words(0x14000000, 0x11000021 | bias, 0xf9000401, 0xd65f03c0)
        // Case zero is a payload. Empty case k has object word k - 1.
        let tag = text.count
        text.words(0xf9400409, 0xf140053f, 0x11000529, 0x1a9f3120, 0xd65f03c0)
        let project = text.count
        text.words(0xd65f03c0)
        let inject = text.count
        text.words(0x34000061, 0x51000421, 0xf9000401, 0xd65f03c0)

        let rw = Section.metadata.rawValue
        let offset = parts[rw].data.count
        for address in [pair ? bufferCopy : entries[0], destroy, entries[0], entries[1], take, entries[2], get, store] {
            parts[rw].pointer(to: localCount, offset: address, absolute: true)
        }
        let size = pair ? 32 : 16
        parts[rw].data.quads(size, size)
        parts[rw].data.words(pair ? 0x2230007 : 0x2210007, 4096 - emptyCount)
        for address in [tag, project, inject] {
            parts[rw].pointer(to: localCount, offset: address, absolute: true)
        }
        return offset
    }

    // Runtime collection operations use the metadata immediately before
    // the shape argument as their element type. Recursive cases receive
    // Self from Swift. An Array of String needs String metadata instead.
    private mutating func payloadShape(_ layout: UnionLayout, register: Int, text: inout Bytes, strings: inout Bytes) {
        if layout.stringArrayError {
            let element = register - 1
            let offset = cell("$sSSN", strings: &strings)
            address(.metadata, offset, register: element, text: &text)
            text.words(0xf9400000 | (element << 5) | element)
        }
        loadImmediate(layout.shape, register: register, text: &text)
    }

    private mutating func stringCaseWitnesses(_ shape: EnumDescriptor.StringCases, getTag: Int, storeTag: Int,
                                              text: inout Bytes, strings: inout Bytes) -> Int {
        let buffer = text.count
        retainValueBuffer(text: &text, strings: &strings)
        let take = text.count
        // Copy exactly 33 bytes. A following field may occupy the tail padding.
        text.words(0xa9400c22, 0xa9000c02, 0xa9410c22, 0xa9010c02, 0x39408022, 0x39008002)
        let project = text.count
        text.words(0xd65f03c0)
        var entries = [Int]()
        for op in ["destroy", "copy", "assign", "takeAssign"] {
            entries.append(text.count)
            loadImmediate(shape.pairs, register: op == "destroy" ? 2 : 3, text: &text)
            tailCall("ftls1_stringCases_" + op, text: &text, strings: &strings)
        }
        // Normal tags are 0..<N. The extra inhabitants used by Optional
        // run from 255 down, indexed from one by the runtime callback.
        let count = shape.references.count
        let get = text.count
        text.words(0x10000043)
        textRelocations.quads(text.count, (getTag << 32) | 282, 0)
        text.words(0x14000000, 0x39408000, 0x7100001f | (count << 10), 0x52802009, 0x4b000120, 0x1a9f2000, 0xd65f03c0)
        let store = text.count
        text.words(0x10000044)
        textRelocations.quads(text.count, (storeTag << 32) | 282, 0)
        text.words(0x14000000, 0x4b0103e1)
        let inject = text.count
        text.words(0x39008001, 0xd65f03c0)
        let tag = text.count
        text.words(0x39408000, 0xd65f03c0)
        let rw = Section.metadata.rawValue
        let offset = parts[rw].data.count
        for addr in [buffer, entries[0], entries[1], entries[2], take, entries[3], get, store] {
            parts[rw].pointer(to: localCount, offset: addr, absolute: true)
        }
        parts[rw].data.quads(33, 40)
        parts[rw].data.words(0x2230007, 256 - count)
        for addr in [tag, project, inject] {
            parts[rw].pointer(to: localCount, offset: addr, absolute: true)
        }
        return offset
    }

    private mutating func unionWitnesses(_ layout: UnionLayout, getTag: Int, storeTag: Int,
                                         text: inout Bytes, strings: inout Bytes) -> Int {
        if layout.stringError == true && !layout.stringArrayError {
            return stringEnumWitnesses(emptyCount: layout.cases.count - 1, getTag: getTag, storeTag: storeTag,
                                       text: &text, strings: &strings)
        }
        let take = text.count
        // Copy exactly 17 bytes. Another field may start in the tail padding.
        text.words(0xa9400c22, 0xa9000c02, 0x39404022, 0x39004002)
        text.words(0xd65f03c0)
        let packed = layout.nestedType != nil
        let project = text.count
        if packed { text.words(0x39404009, 0x12001529, 0x39004009) }
        text.words(0xd65f03c0)
        let destroy = text.count
        if !packed { payloadShape(layout, register: 2, text: &text, strings: &strings) }
        tailCall(packed ? "ftls1_packed_destroy" : "ftls1_payload_destroy", text: &text, strings: &strings)
        var entries: [Int] = []
        for op in ["copy", "assign", "takeAssign"] {
            entries.append(text.count)
            if !packed { payloadShape(layout, register: 3, text: &text, strings: &strings) }
            tailCall((packed ? "ftls1_packed_" : "ftls1_payload_") + op, text: &text, strings: &strings)
        }
        // Byte-tagged enums assign extra inhabitants from 255 down.
        // The packed layout rotates the five unused bits instead.
        // Generic iteration writes Optional.none through this witness,
        // then the specialized caller compares its tag directly with 255.
        let tagCount = layout.sharedEmptyTag.map { $0 + 1 } ?? layout.cases.count
        let limit = tagCount << 10
        let get = text.count
        text.words(0x10000043)
        textRelocations.quads(text.count, (getTag << 32) | 282, 0)
        text.words(0x14000000)
        if packed { tailCall("ftls1_packed_getExtra", text: &text, strings: &strings) }
        else { text.words(0x39404000, 0x7100001f | limit, 0x52802009, 0x4b000120, 0x1a9f2000, 0xd65f03c0) }
        let store = text.count
        text.words(0x10000044)
        textRelocations.quads(text.count, (storeTag << 32) | 282, 0)
        text.words(0x14000000)
        if packed { tailCall("ftls1_packed_storeExtra", text: &text, strings: &strings) }
        else { text.words(0x4b0103e1) }
        // An extra inhabitant always stores the raw byte, bypassing
        // the ordinary case injection below.
        if layout.sharedEmptyTag != nil { text.words(0x39004001, 0xd65f03c0) }
        let inject = text.count
        if let tag = layout.sharedEmptyTag {
            // subs w9,w1,#tag; b.lo store; stp x9,xzr,[x0]; mov w1,#tag
            text.words(0x71000029 | (tag << 10), 0x54000063, 0xa9007c09, 0x52800001 | (tag << 5))
        }
        if packed { tailCall("ftls1_packed_inject", text: &text, strings: &strings) }
        else { text.words(0x39004001, 0xd65f03c0) }
        let tag = text.count
        if let base = layout.sharedEmptyTag {
            // Return the byte for a payload or base + the low word for
            // a shared empty case. Discard the unused word for payloads.
            text.words(0x39404009, 0xb940000a, 0x1100014a | (base << 10),
                       0x7100013f | (base << 10), 0x1a8a3120)
        } else {
            text.words(0x39404000)
            if packed { text.words(0x53061c00) }
        }
        text.words(0xd65f03c0)

        let rw = Section.metadata.rawValue
        let offset = parts[rw].data.count
        for address in [entries[0], destroy, entries[0], entries[1], take, entries[2], get, store] {
            parts[rw].pointer(to: localCount, offset: address, absolute: true)
        }
        parts[rw].data.quads(17, 24)
        parts[rw].data.words(0x2210007, packed ? 29 : 256 - tagCount)
        for address in [tag, project, inject] {
            parts[rw].pointer(to: localCount, offset: address, absolute: true)
        }
        return offset
    }

    private mutating func errorConformance(module: String, owner: String, prefix: String, descriptor: Int,
                                           text: inout Bytes, strings: inout Bytes) throws {
        guard let reference = SwiftSymbol.standardProtocol(module: module, owner: owner, name: "Error") else {
            throw SourceFile(name: module, source: "").error(0, "unsupported Error conformance symbol")
        }
        // Linux Swift uses these three Error witnesses. An Apple target
        // would also need the _getEmbeddedNSError witness. The defaults
        // accept the metadata, witness table and indirect self unchanged.
        var requirements: [Witness] = []
        for accessor in ["7_domainSSvg", "5_codeSivg", "9_userInfoyXlSgvg"] {
            let thunk = text.count
            tailCall("$ss5ErrorPsE" + accessor, text: &text, strings: &strings)
            requirements.append(Witness("s5ErrorP" + accessor + "Tq", function: thunk))
        }
        conformance("s5Error", prefix: prefix, descriptor: descriptor, requirements: requirements, strings: &strings,
                    reference: reference)
    }

    // A 32-byte value arrives in registers for concrete calls. At 33 bytes
    // it arrives indirectly, just like the generic callers' arguments.
    private mutating func stringConformances(_ shape: Int, indirect: Bool, prefix: String, descriptor: Int, value: Int,
                                             text: inout Bytes, strings: inout Bytes) {
        let runtime = indirect ? "ftls1_stringCases_" : "ftls1_pairEnum_"
        let equal = text.count
        if indirect { loadImmediate(shape, register: 2, text: &text) }
        tailCall(runtime + "equal", text: &text, strings: &strings)
        let equalEnd = text.count
        let equality = conformance("SQ", prefix: prefix, descriptor: descriptor, requirements: [
            Witness("SQ2eeoiySbx_xtFZTq", function: equal)
        ], strings: &strings)
        let base = accessorRef(text.count)
        address(.descriptors, equality, register: 0, text: &text)
        address(.metadata, value, register: 1, text: &text)
        text.words(0xaa1f03e2)
        tailCall("swift_getWitnessTable", text: &text, strings: &strings)
        let hash = text.count
        text.words(0xaa1403e0)
        loadImmediate(shape, register: 1, text: &text)
        tailCall(runtime + "hashValue", text: &text, strings: &strings)
        let combine = text.count
        text.words(0xaa1403e1)
        loadImmediate(shape, register: 2, text: &text)
        tailCall(runtime + "hash", text: &text, strings: &strings)
        let combineEnd = text.count
        emitHashWitnesses(prefix: prefix, descriptor: descriptor, base: base, hash: hash, combine: combine,
                          text: &text, strings: &strings)

        if indirect {
            recordMethod(prefix + "21__derived_enum_equalsySbAC_ACtFZ", equal, equalEnd, hidden: true, strings: &strings)
            recordMethod(prefix + "9hashValueSivg", hash, combine, hidden: true, strings: &strings)
            recordMethod(prefix + "4hash4intoys6HasherVz_tF", combine, combineEnd, hidden: true, strings: &strings)
            computedProperty(prefix + "9hashValueSivg", hidden: true, strings: &strings)
            return
        }
        // Materialize temporary, borrowed values for the indirect witnesses.
        // x0 is the hasher for hash(into:), otherwise the first value.
        for (suffix, first, arguments, entry) in [
            ("21__derived_enum_equalsySbAC_ACtFZ", 0, 8, equal),
            ("9hashValueSivg", 0, 4, hash),
            ("4hash4intoys6HasherVz_tF", 1, 4, combine),
        ] {
            let start = text.count
            let frame = (arguments + 2) * 8
            text.words(0xd10003ff | (frame << 10), 0xf90003fe | (arguments << 10))
            for i in 0..<arguments { text.words(0xf90003e0 | (i << 10) | (first+i)) }
            if arguments == 8 {
                text.words(0x910003e0, 0x910083e1) // x0 = sp, x1 = sp + 32
            } else {
                text.words(0xf90007f4 | (arguments << 10), 0x910003f4) // save x20, self = sp
            }
            let delta = UInt32(truncatingIfNeeded: (entry - text.count) / 4)
            text.u32(0x94000000 | (delta & 0x03ffffff))
            if arguments == 4 { text.words(0xf94007f4 | (arguments << 10)) }
            text.words(0xf94003fe | (arguments << 10), 0x910003ff | (frame << 10), 0xd65f03c0)
            recordMethod(prefix + suffix, start, text.count, hidden: true, strings: &strings)
        }
        computedProperty(prefix + "9hashValueSivg", hidden: true, strings: &strings)
    }

    private mutating func unionEquality(_ layout: UnionLayout, module: String, prefix: String, descriptor: Int,
                                       value: Int, text: inout Bytes, strings: inout Bytes) throws {
        let witness = text.count
        if layout.stringError == true && !layout.stringArrayError {
            // The indirect witness unpacks two pointers. Concrete equality
            // receives x0...x3 directly. Ignore the first word of empty cases.
            text.words(0xa9400c22, 0xa9400400)
            let start = text.count
            text.words(0xf140043f, 0x54000083, 0xf140047f, 0x54000043)
            tailCall("ftls1_string_equal", text: &text, strings: &strings)
            text.words(0xeb03003f, 0x1a9f17e0, 0xd65f03c0)
            recordMethod(prefix + "21__derived_enum_equalsySbAC_ACtFZ", start, text.count, strings: &strings)
            conformance("SQ", prefix: prefix, descriptor: descriptor, requirements: [
                Witness("SQ2eeoiySbx_xtFZTq", function: witness)
            ], strings: &strings)
            try errorConformance(module: module, owner: layout.name, prefix: prefix, descriptor: descriptor,
                                 text: &text, strings: &strings)
            return
        }
        // The indirect Equatable requirement already supplies Self in x2.
        if let type = layout.nestedType, let base = SwiftSymbol.enumContext(module: module, name: type) {
            let offset = cell(base + "N", strings: &strings)
            address(.metadata, offset, register: 2, text: &text)
            text.words(0xf9400042)
            tailCall("ftls1_packed_equal", text: &text, strings: &strings)
        } else {
            payloadShape(layout, register: 3, text: &text, strings: &strings)
            tailCall("ftls1_payload_equal", text: &text, strings: &strings)
        }
        conformance("SQ", prefix: prefix, descriptor: descriptor, requirements: [
            Witness("SQ2eeoiySbx_xtFZTq", function: witness)
        ], strings: &strings)
        let start = text.count
        // A concrete call supplies two triples in x0...x5. Spill both to
        // aligned scratch and borrow them for the duration of the call.
        text.words(0xd10103ff, 0xf9001ffe, 0xa90007e0, 0xf9000be2, 0xa90193e3, 0xf90017e5)
        text.words(0x910003e0, 0x910063e1)
        address(.metadata, value, register: 2, text: &text)
        let delta = UInt32(truncatingIfNeeded: (witness - text.count) / 4)
        text.u32(0x94000000 | (delta & 0x03ffffff))
        text.words(0xf9401ffe, 0x910103ff, 0xd65f03c0)
        let operands = layout.nestedType == nil ? "AC_ACtFZ" : "AE_AEtFZ"
        recordMethod(prefix + "21__derived_enum_equalsySb" + operands, start, text.count, strings: &strings)
        recordMethod(prefix + "2eeoiySb" + operands, start, text.count, strings: &strings)
        if layout.stringArrayError {
            try errorConformance(module: module, owner: layout.name, prefix: prefix, descriptor: descriptor,
                                 text: &text, strings: &strings)
        }
    }

    // Each stub supplies declaration-specific operands then tail calls
    // FTLSRuntime. These entry points are concrete, not protocol witnesses.
    private mutating func address(_ section: Section, _ offset: Int, register: Int, text: inout Bytes) {
        let target = section.symbol << 32
        textRelocations.quads(text.count, target | 275, offset)
        textRelocations.quads(text.count + 4, target | 277, offset)
        text.words(0x90000000 | register, 0x91000000 | (register << 5) | register)
    }

    private mutating func forward(_ symbol: String, start: Int, helper: Int,
                                  text: inout Bytes, strings: inout Bytes) {
        textRelocations.quads(text.count, (helper << 32) | 282, 0)
        text.words(0x14000000)
        globals.words(strings.string(symbol), exported ? 0x00010312 : 0x00010212)
        globals.quads(start, text.count - start)
    }

    private mutating func rawStrings(_ names: [String], module: String) throws -> Int {
        let ro = Section.descriptors.rawValue
        parts[ro].data.align(4)
        let table = parts[ro].data.count
        var offset = (names.count + 1) * 4
        parts[ro].data.words(offset)
        for name in names {
            offset += name.utf8.count
            guard offset <= Int(UInt32.max) else {
                throw SourceFile(name: module, source: "").error(0, "enum raw values exceed 4 GiB")
            }
            parts[ro].data.words(offset)
        }
        for name in names { parts[ro].data.data.append(contentsOf: name.utf8) }
        return table
    }

    private mutating func enumEntries(_ type: EnumDescriptor, module: String, value: Int,
                                      raw: Int, cases: Int, prefix: String, descriptor: Int, typeRef: Int,
                                      text: inout Bytes, strings: inout Bytes) throws {
        let count = type.cases.count
        let substitution = type.name.contains(".") ? "AE" : "AC"
        var rawGetter: Int?
        var rawInit: Int?
        var rawTable: Int?
        var allCases: Int?
        if let names = type.rawValues,
           let property = SwiftSymbol.enumProperty(module: module, name: type.name, property: "rawValue") {
            let table = try rawStrings(names, module: module)
            rawTable = table
            let getter = text.count
            address(.descriptors, table, register: 1, text: &text)
            forward(property + "SSvg", start: getter, helper: raw, text: &text, strings: &strings)
            computedProperty(property + "SSvg", strings: &strings)
            rawGetter = getter
            let initializer = text.count
            rawInit = initializer
            address(.descriptors, table, register: 2, text: &text)
            text.words(0xd2800003 | (count << 5)) // mov x3, #count
            forward(property + substitution + "SgSS_tcfC", start: initializer, helper: raw + 1, text: &text, strings: &strings)
        }
        if type.iterable,
           let property = SwiftSymbol.enumProperty(module: module, name: type.name, property: "allCases") {
            let getter = text.count
            allCases = getter
            let helper: Int
            if type.customCases {
                helper = external(prefix + "_ftls_cases", strings: &strings)
            } else {
                text.words(0xd2800000 | (count << 5)) // mov x0, #count
                address(.metadata, value, register: 1, text: &text)
                text.words(0xaa0103e2) // mov x2, x1
                helper = cases
            }
            forward(property + "SayACGvgZ", start: getter, helper: helper, text: &text, strings: &strings)
        }
        for label in type.constructors {
            guard let stem = SwiftSymbol.enumProperty(module: module, name: type.name, property: label) else {
                throw SourceFile(name: module, source: "").error(0, "unsupported enum initializer")
            }
            let symbol = stem + "ACSgSS_tcfC"
            let start = text.count
            stringConstructor(symbol + "_ftls", missing: count, text: &text, strings: &strings)
            recordMethod(symbol, start, text.count, strings: &strings)
        }
        guard count > 0 else { return }
        conformances(type, prefix: prefix, descriptor: descriptor, value: value, typeRef: typeRef,
                         rawTable: rawTable, rawGetter: rawGetter, rawInit: rawInit, allCases: allCases, text: &text, strings: &strings)
    }

    // A non-resilient protocol has one witness slot per method or accessor.
    // Its descriptor, registration and reflection records belong to the
    // defining source even when that source has no function bodies.
    private mutating func emitProtocol(_ decl: ProtocolDecl, module: String, strings: inout Bytes) throws {
        guard let prefix = SwiftSymbol.protocolContext(module: module, name: decl.name) else {
            throw SourceFile(name: module, source: "").error(0, "unsupported protocol symbol")
        }
        let ro = Section.descriptors.rawValue
        let refs = Section.typeRefs.rawValue
        let fields = Section.fields.rawValue
        let classOnly = decl.bases.contains("AnyObject")
        let name = parts[ro].data.string(decl.name)
        parts[ro].data.align(4)
        let descriptor = parts[ro].data.count
        // Context kind Protocol, unique. Bit 16 permits value conformances.
        parts[ro].data.words(classOnly ? 0x43 : 0x10043)
        parts[ro].data.u32(UInt32(truncatingIfNeeded: -descriptor - 4))
        parts[ro].data.u32(UInt32(truncatingIfNeeded: name - descriptor - 8))
        let writable = decl.requirements.count { $0.callbackProperty?.settable == true }
        parts[ro].data.words(classOnly ? 1 : 0, decl.requirements.count + 2 * writable, 0)
        if classOnly {
            // Generic layout constraint on Self (symbolic reference x).
            parts[refs].data.align(2)
            let selfType = parts[refs].data.string("x")
            parts[ro].data.words(31)
            parts[ro].pointer(to: Section.typeRefs.symbol, offset: selfType)
            parts[ro].data.words(0)
        }
        let base = parts[ro].data.count - 8
        for req in decl.requirements {
            let kind = req.getter ? 3 : 1
            parts[ro].data.words(kind | 0x10 | (req.isAsync ? 0x20 : 0), 0)
            if req.callbackProperty?.settable == true {
                // Instance setter and modify coroutine, in witness table order.
                parts[ro].data.words(0x14, 0, 0x16, 0)
            }
        }
        parts[Section.protocols.rawValue].pointer(to: Section.descriptors.symbol, offset: descriptor)
        parts[refs].data.align(2)
        let ref = parts[refs].data.string(prefix + "P")
        parts[fields].pointer(to: Section.typeRefs.symbol, offset: ref)
        parts[fields].data.words(0, (12 << 16) | (classOnly ? 5 : 4), 0)
        for (suffix, offset) in [("Mp", descriptor), ("TL", base)] {
            helpers[prefix + suffix] = firstGlobal + globals.count / 24
            globals.words(strings.string(prefix + suffix), (Section.descriptors.index << 16) | 0x311)
            globals.quads(offset, parts[ro].data.count - offset)
        }
        // A concrete conformance can form a key path to a default getter.
        // Its identity is the property declared in the extension.
        for req in decl.requirements where req.getter && decl.defaultMethods?.contains(req.name) == true {
            guard let getter = SwiftSymbol.protocolDefault(module: module, owner: decl.name,
                                                           method: req.name, result: req.result, getter: true) else {
                throw SourceFile(name: module, source: "").error(0, "unsupported default property descriptor")
            }
            computedProperty(getter, strings: &strings)
        }
    }

    /// Swift symbolic reference to an existential. A direct relative pointer
    /// to the local protocol descriptor is also valid in a split object.
    private mutating func existentialReference(_ name: String, module: String, strings: inout Bytes) throws -> Int {
        guard let prefix = SwiftSymbol.protocolContext(module: module, name: name) else {
            throw SourceFile(name: module, source: "").error(0, "unsupported existential type")
        }
        let descriptor = external(prefix + "Mp", strings: &strings)
        let refs = Section.typeRefs.rawValue
        parts[refs].data.align(2)
        let offset = parts[refs].data.count
        parts[refs].data.data.append(1)
        parts[refs].pointer(to: descriptor)
        _ = parts[refs].data.string("_p")
        return offset
    }

    /// Stored static properties with constant initial bytes need no once
    /// token. All accessor paths refer to the same Swift storage, including
    /// the addressor and the in-place yield of the modify coroutine.
    mutating func actorStorage(_ item: ActorNamespace, module: String, protocols: [ProtocolDecl],
                               borrowedSetters: Set<String>, text: inout Bytes, strings: inout Bytes) throws {
        let data = Section.caches.rawValue
        let ro = Section.descriptors.rawValue
        for property in item.properties {
            guard let stem = SwiftSymbol.actorProperty(module: module, owner: item, property: property) else {
                throw SourceFile(name: module, source: "").error(0, "unsupported isolated static property")
            }
            let kind = property.kind
            parts[data].data.align(8)
            let offset = parts[data].data.count
            var reference: Int?
            switch kind {
            case .boolean(let flag): parts[data].data.data.append(flag ? 1 : 0)
            case .string: parts[data].data.quads(0, -0x2000000000000000) // Swift small empty String
            case .callback: parts[data].data.zeroes(16)
            case .existential(let type):
                guard let proto = protocols.first(where: { $0.name == type }) else {
                    throw SourceFile(name: module, source: "").error(0, "missing protocol for isolated property")
                }
                if proto.bases.contains("AnyObject") { parts[data].data.zeroes(16) }
                else {
                    reference = try existentialReference(type, module: module, strings: &strings)
                    parts[data].data.zeroes(40)
                }
            }
            globals.words(strings.string(stem + "pZ"), (Section.caches.index << 16) | 0x311)
            globals.quads(offset, parts[data].data.count - offset)
            parts[ro].data.align(4)
            globals.words(strings.string(stem + "pZMV"), (Section.descriptors.index << 16) | 0x311)
            globals.quads(parts[ro].data.count, 4)
            parts[ro].data.words(0)

            func call(_ symbol: String) {
                classCall(symbol, at: text.count, strings: &strings)
                text.words(0x94000000)
            }
            func finish(_ suffix: String, _ start: Int) {
                helpers[stem + suffix] = firstGlobal + globals.count / 24
                recordMethod(stem + suffix, start, text.count, strings: &strings)
            }
            let addressor = text.count
            address(.caches, offset, register: 0, text: &text)
            text.words(0xd65f03c0)
            finish("au", addressor)

            // Save the argument or indirect result across dynamic access.
            // x19 is storage, x20:x21 hold a pair, sp+48 is the access buffer.
            for write in [false, true] {
                let start = text.count
                text.words(0xa9bb7bfd, 0x910003fd, 0xa90153f3, 0xa9025bf5)
                if write { text.words(0xaa0003f4, 0xaa0103f5) }
                else if reference != nil { text.words(0xaa0803f4) }
                address(.caches, offset, register: 19, text: &text)
                text.words(0xaa1303e0, 0x9100c3e1, write ? 0x52800422 : 0x52800402, 0xaa1f03e3)
                call("swift_beginAccess")
                if let reference {
                    // Opaque existential getters initialize the result in x8.
                    // Setters consume an indirect optional, including nil.
                    if write { text.words(0xaa1303e0, 0xaa1403e1) }
                    else { text.words(0xaa1403e0, 0xaa1303e1, 0xaa1f03e3) }
                    address(.typeRefs, reference, register: 2, text: &text)
                    call(write ? "ftls1_takeOptionalExistential" : "ftls1_copyOptionalExistential")
                } else if case .boolean = kind {
                    text.words(write ? 0x39000274 : 0x39400274)
                } else if write {
                    // Transfer the pair before releasing the previous owner.
                    text.words(0xa9400660, 0xa9005674, 0xaa0003f4, 0xaa0103f5)
                    retainOrReleaseStatic(kind, copy: false, text: &text, strings: &strings)
                } else {
                    text.words(0xa9405674)
                    retainOrReleaseStatic(kind, copy: true, text: &text, strings: &strings)
                }
                text.words(0x9100c3e0)
                call("swift_endAccess")
                if !write, reference == nil { text.words(0xaa1403e0, 0xaa1503e1) }
                text.words(0xa9425bf5, 0xa94153f3, 0xa8c57bfd, 0xd65f03c0)
                finish(write ? "sZ" : "gZ", start)
            }

            let modify = text.count
            text.words(0xa9bf7bfd, 0x910003fd, 0xaa0003e1) // caller's buffer in x1
            address(.caches, offset, register: 0, text: &text)
            text.words(0x52800422, 0xaa1f03e3)
            call("swift_beginAccess")
            address(.caches, offset, register: 1, text: &text)
            text.words(0x10000060, 0xa8c17bfd, 0xd65f03c0) // resume PC x0, yield location x1
            finish("MZ", modify)
            tailCall("swift_endAccess", text: &text, strings: &strings)

            // Public Swift setters consume their input. Functions accepting
            // borrowed arguments copy each one just before its assignment.
            if borrowedSetters.contains(property.name) {
                let copy = text.count
                if let reference {
                    // x0 is the borrowed source, x1 requests injection. The
                    // owned five-word Optional lives at sp+16 until consumed.
                    text.words(0xa9bc7bfd, 0x910003fd, 0xaa0103e3, 0xaa0003e1, 0x910043e0)
                    address(.typeRefs, reference, register: 2, text: &text)
                    call("ftls1_copyOptionalExistential")
                    text.words(0x910043e0)
                    call(stem + "sZ")
                    text.words(0xa8c47bfd, 0xd65f03c0)
                } else {
                    text.words(0xa9be7bfd, 0x910003fd, 0xa90107e0)
                    if kind == .string { text.words(0xaa0103e0) }
                    call(kind == .string ? "swift_bridgeObjectRetain" : "swift_retain")
                    text.words(0xa94107e0, 0xa8c27bfd)
                    tailCall(stem + "sZ", text: &text, strings: &strings)
                }
                let name = stem + "sZ_ftls_copy"
                helpers[name] = firstGlobal + globals.count / 24
                recordMethod(name, copy, text.count, hidden: true, strings: &strings)
            }
        }
    }

    private mutating func retainOrReleaseStatic(_ kind: ActorNamespace.Property.Kind, copy: Bool,
                                                text: inout Bytes, strings: inout Bytes) {
        let symbol: String
        switch kind {
        case .boolean: return
        case .string:
            text.words(0xaa1503e0) // String bridge object in x21
            symbol = copy ? "swift_bridgeObjectRetain" : "swift_bridgeObjectRelease"
        case .callback:
            // The context word of a nil closure need not be initialized.
            text.words(0xb4000074, 0xaa1503e0)
            symbol = copy ? "swift_retain" : "swift_release"
        case .existential:
            text.words(0xaa1403e0) // nullable class instance in x20
            symbol = copy ? "swift_retain" : "swift_release"
        }
        classCall(symbol, at: text.count, strings: &strings)
        text.words(0x94000000)
    }

    /// Ordinary accesses use a tracked 32-byte buffer above saved x19 and LR.
    /// The modify coroutine instead borrows the caller's frame across yield.
    private mutating func mutableAccessors(_ property: String, strong: Bool, offset: Int, privateSetter: Bool,
                                           privateStorage: Bool, pair: Bool, string: Bool, record: Bool, observer: Int?,
                                           text: inout Bytes, strings: inout Bytes) {
        func call(_ name: String) {
            classCall(name, at: text.count, strings: &strings)
            text.words(0x94000000)
        }
        let address = offset << 10, slot = (offset / 8) << 10
        func begin(write: Bool) {
            // x0 = &self.field, x1 = buffer, x2 = Tracking | action, x3 = nil
            text.words(0x91000280 | address, write ? 0xd2800422 : 0xd2800402, 0xaa1f03e3)
            call("swift_beginAccess")
        }
        func end() {
            text.words(record ? 0x9100c3e0 : pair ? 0x910083e0 : 0x910043e0) // buffer after the saved value
            call("swift_endAccess")
        }
        func finish(_ suffix: String, _ start: Int) {
            helpers[property + suffix] = firstGlobal + globals.count / 24
            recordMethod(property + suffix, start, text.count, hidden: privateStorage || (privateSetter && suffix == "s"),
                         strings: &strings)
        }

        if record {
            // An optional pair of Strings is four words. If x1 is zero the
            // other three words can be uninitialized, including x3.
            func bridge(_ operation: String) {
                text.words(0xb40000a1, 0xaa0103e0) // cbz x1, +20; mov x0, x1
                call(operation)
                text.words(0xf94017e0) // ldr x0, [sp, #40]
                call(operation)
            }
            func load() {
                for i in 0..<4 { text.words(0xf9400280 | (slot + (i << 10)) | i) }
            }
            let getter = text.count
            text.words(0xa9bb7bf3, 0x9100c3e1) // 80 bytes, access buffer at sp + 48
            begin(write: false)
            load()
            text.words(0xa90107e0, 0xa9020fe2)
            bridge("swift_bridgeObjectRetain")
            end()
            text.words(0xa94107e0, 0xa9420fe2, 0xa8c57bf3, 0xd65f03c0)
            finish("g", getter)

            let setter = text.count
            text.words(0xa9bb7bf3, 0xa90107e0, 0xa9020fe2, 0x9100c3e1)
            begin(write: true)
            text.words(0xf9400284 | (slot + (1 << 10)), 0xf9400285 | (slot + (3 << 10)))
            text.words(0xa94107e0, 0xa9420fe2)
            for i in 0..<4 { text.words(0xf9000280 | (slot + (i << 10)) | i) }
            text.words(0xf9000fe4, 0xf90017e5) // old bridge words at sp + 24 and sp + 40
            end()
            text.words(0xf9400fe1)
            bridge("swift_bridgeObjectRelease")
            text.words(0xa8c57bf3, 0xd65f03c0)
            finish("s", setter)
        } else if pair {
            // Store two words at sp + 16, with the access buffer at sp + 32.
            // Callback contexts use native ARC. String storage uses bridge ARC.
            let high = ((offset / 8) + 1) << 10
            let getter = text.count
            text.words(0xa9bc7bf3, 0x910083e1)
            begin(write: false)
            text.words(0xf9400280 | slot, 0xf9400281 | high)
            text.words(0xa90107e0, 0xaa0103e0) // save x0 and x1, retain x1
            call(string ? "swift_bridgeObjectRetain" : "swift_retain")
            end()
            text.words(0xa94107e0, 0xa8c47bf3, 0xd65f03c0)
            finish("g", getter)

            let setter = text.count
            text.words(0xa9bc7bf3, 0xa90107e0)
            if observer != nil {
                // Keep the incoming closure alive across a reentrant didSet.
                text.words(0xaa0103e0)
                call("swift_retain")
            }
            text.words(0x910083e1)
            begin(write: true)
            text.words(0xf9400293 | high, 0xa94107e0) // keep old object in x19
            text.words(0xf9000280 | slot, 0xf9000281 | high)
            end()
            if let observer {
                text.words(0xaa1303e0) // old closure context
                call("swift_release")
                text.words(0xaa1403e0) // internal method borrows self in x0
                let delta = (observer - text.count) / 4
                text.words(0x94000000 | (delta & 0x3ffffff))
                text.words(0xf9400fe0) // incoming context, sp + 24
            } else {
                text.words(0xaa1303e0)
            }
            text.words(0xa8c47bf3)
            tailCall(string ? "swift_bridgeObjectRelease" : "swift_release", text: &text, strings: &strings)
            finish("s", setter)
        } else {
            let getter = text.count
            text.words(0xa9bd7bf3, 0x910043e1) // save x19 and LR, buffer at sp + 16
            begin(write: false)
            text.words(0xf9400280 | slot)
            if strong { call("swift_retain") }
            text.words(0xaa0003f3) // preserve owned result across endAccess
            end()
            text.words(0xaa1303e0, 0xa8c37bf3, 0xd65f03c0)
            finish("g", getter)

            let setter = text.count
            text.words(0xa9bd7bf3, 0xaa0003f3, 0x910043e1)
            begin(write: true)
            if strong { text.words(0xf9400280 | slot) }
            text.words(0xf9000293 | slot) // transfer the consumed argument before releasing the old field
            if strong { text.words(0xaa0003f3) } // preserve the old owner in x19
            end()
            // A user deinit may read the replacement through another reference
            // to self. Finish the tracked store before running arbitrary code.
            if strong {
                text.words(0xaa1303e0)
                call("swift_release")
            }
            text.words(0xa8c37bf3, 0xd65f03c0)
            finish("s", setter)
        }
        if privateSetter || privateStorage { return }

        let modify = text.count
        text.words(0xa9bf7bfd, 0x910003fd, 0xaa0003e1) // frame pointer, caller's buffer to x1
        // The Swift coroutine buffer has 32 bytes. The tracked access
        // occupies the first 24. Borrow self in the final word until resume.
        if observer != nil { text.words(0xf9000c14) } // str x20, [x0, #24]
        begin(write: true)
        // Return the resume address in x0 and the field address in x1.
        text.words(0x10000080, 0x91000281 | address, 0xa8c17bfd, 0xd65f03c0)
        finish("M", modify)
        if let observer {
            // Stock calls didSet on normal resume only. The low bit of
            // w1 indicates unwind. Both paths end the tracked access.
            text.words(0x370000e1) // tbnz w1, #0, +28
            text.words(0xa9bf7bf3, 0xf9400c13) // save x19, LR and load self
            call("swift_endAccess")
            text.words(0xaa1303e0, 0xa8c17bf3)
            let delta = (observer - text.count) / 4
            text.words(0x14000000 | (delta & 0x3ffffff))
        }
        // Unobserved storage and unwind resume only end the access.
        tailCall("swift_endAccess", text: &text, strings: &strings)
    }

    /// Fixed-layout native root classes. The two header words belong to the
    /// runtime. Stored strings and optional callbacks occupy two words.
    private mutating func emitClass(_ item: RootClass, destructor: Int?, observer: Int?, module: String, strings: inout Bytes,
                                    text: inout Bytes) throws {
        guard (observer != nil) == (item.observedField != nil),
              let s = SwiftSymbol.rootClass(module: module, item) else {
            throw SourceFile(name: module, source: "").error(0, "unsupported class symbols")
        }
        let storage = item.fields, args = item.parameters
        let count = storage.count
        var size = 16
        let offsets = storage.map { field in
            defer { size += field.optionalRecord != nil ? 32 : field.isPair ? 16 : 8 }
            return size
        }
        func textDefault(_ field: RootClass.Field) -> Int64 {
            // Empty small string, or the zero representation of Optional.none.
            field.type == "String" ? Int64(bitPattern: 0xe000000000000000) : 0
        }
        let ro = Section.descriptors.rawValue, rw = Section.caches.rawValue
        let fields = Section.fields.rawValue, refs = Section.typeRefs.rawValue
        let name = parts[ro].data.string(item.name)
        var names = [Int]()
        for (i, symbol) in s.fields.enumerated() {
            names.append(parts[ro].data.string(storage[i].name))
            let visibility: Int = item.privateFields?.contains(storage[i].name) == true ? 0x211 : 0x311
            parts[ro].data.align(8)
            globals.words(strings.string(symbol.property + "pWvd"), (Section.descriptors.index << 16) | visibility)
            globals.quads(parts[ro].data.count, 8)
            parts[ro].data.quads(offsets[i])
            globals.words(strings.string(symbol.property + "pMV"), (Section.descriptors.index << 16) | visibility)
            globals.quads(parts[ro].data.count, 4)
            parts[ro].data.words(0)
        }
        let descriptor = parts[ro].data.count
        parts[rw].data.align(8)
        let metadata = parts[rw].data.count + 24
        globals.words(strings.string(s.owner + "Mn"), (Section.descriptors.index << 16) | 0x311)
        globals.quads(descriptor, 60)
        globals.words(strings.string(s.owner + "N"), (Section.caches.index << 16) | 0x311)
        globals.quads(metadata, (8 + count) * 8)
        globals.words(strings.string(s.initializer + "CTq"), (Section.descriptors.index << 16) | 0x311)
        globals.quads(descriptor + 52, 8)

        let accessor = text.count
        address(.caches, metadata, register: 0, text: &text)
        text.words(0xaa1f03e1, 0xd65f03c0)
        helpers[s.owner + "Ma"] = firstGlobal + globals.count / 24
        recordMethod(s.owner + "Ma", accessor, text.count, strings: &strings)

        for (i, symbol) in s.fields.enumerated() {
            let hidden = item.privateFields?.contains(storage[i].name) == true
            if let initial = storage[i].initial {
                let start = text.count
                switch initial {
                case .integer(let value):
                    loadImmediate(value, register: 0, text: &text)
                case .absentRecord:
                    text.words(0xaa1f03e0, 0xaa1f03e1, 0xaa1f03e2, 0xaa1f03e3)
                case .emptyText, .absentText, .absentCallback, .absentRecordCallback:
                    text.words(0xaa1f03e0) // mov x0, xzr
                    loadImmediate(textDefault(storage[i]), register: 1, text: &text)
                }
                text.words(0xd65f03c0)
                recordMethod(symbol.property + "pfi", start, text.count, hidden: hidden, strings: &strings)
            }
            let strong = storage[i].type != "Int"
            if storage[i].mutable {
                mutableAccessors(symbol.property, strong: strong, offset: offsets[i],
                                 privateSetter: item.privateSetters?.contains(storage[i].name) == true,
                                 privateStorage: hidden, pair: storage[i].isPair, string: storage[i].isText,
                                 record: storage[i].optionalRecord != nil,
                                 observer: storage[i].name == item.observedField ? observer : nil,
                                 text: &text, strings: &strings)
            } else {
                let getter = text.count
                text.words(0xf9400280 | ((offsets[i] / 8) << 10)) // ldr x0, [x20, #offset]
                if strong { tailCall("swift_retain", text: &text, strings: &strings) }
                else { text.words(0xd65f03c0) }
                helpers[symbol.property + "g"] = firstGlobal + globals.count / 24
                recordMethod(symbol.property + "g", getter, text.count, strings: &strings)
            }
        }

        // Both entries consume x0...x7 in parameter order. The field map
        // encodes the direct assignments independently of storage order.
        func defaults(base: Int) {
            for (slot, field) in storage.enumerated() {
                if case .integer(let value) = field.initial {
                    loadImmediate(value, register: 8, text: &text)
                    text.words(0xf9000008 | (base << 5) | ((offsets[slot] / 8) << 10))
                } else if field.optionalRecord != nil {
                    for word in 0..<4 {
                        text.words(0xf900001f | (base << 5) | ((offsets[slot] / 8 + word) << 10))
                    }
                } else if field.isPair {
                    let offset = offsets[slot] / 8
                    loadImmediate(textDefault(field), register: 8, text: &text)
                    text.words(0xf900001f | (base << 5) | (offset << 10))
                    text.words(0xf9000008 | (base << 5) | ((offset + 1) << 10))
                }
            }
        }
        let initialize = text.count
        defaults(base: 20)
        for (reg, arg) in args.enumerated() {
            text.words(0xf9000280 | ((offsets[arg.field] / 8) << 10) | reg) // str xN, [x20, #offset]
        }
        text.words(0xaa1403e0, 0xd65f03c0)
        recordMethod(s.initializer + "c", initialize, text.count, strings: &strings)
        let allocate = text.count
        let frame = (8 * (args.count + 1) + 15) & ~15
        text.words(0xd10003ff | (frame << 10)) // sub sp, sp, #frame
        for reg in args.indices { text.words(0xf90003e0 | (reg << 10) | reg) }
        text.words(0xf90003fe | (args.count << 10), 0xaa1403e0) // save LR, metatype to x0
        text.words(0xd2800001 | (size << 5), 0xd28000e2)
        classCall("swift_allocObject", at: text.count, strings: &strings)
        text.words(0x94000000)
        defaults(base: 0)
        for (reg, arg) in args.enumerated() {
            text.words(0xf94003e8 | (reg << 10), 0xf9000008 | ((offsets[arg.field] / 8) << 10))
        }
        text.words(0xf94003fe | (args.count << 10), 0x910003ff | (frame << 10), 0xd65f03c0)
        helpers[s.initializer + "C"] = firstGlobal + globals.count / 24
        recordMethod(s.initializer + "C", allocate, text.count, strings: &strings)

        let destroy = text.count
        if let destructor {
            // Borrow self in x0 for the checked body while all fields are
            // live. Both ordinary and early returns rejoin field cleanup.
            text.words(0xa9bf7bf4, 0xaa1403e0)
            let delta = (destructor - text.count) / 4
            text.words(0x94000000 | (delta & 0x3ffffff), 0xa8c17bf4)
        }
        for i in storage.indices where storage[i].type != "Int" {
            if storage[i].optionalRecord != nil {
                let slot = offsets[i] / 8
                text.words(0xa9bf7bf4, 0xf9400280 | ((slot + 1) << 10), 0xb4000080) // cbz x0, +16
                classCall("swift_bridgeObjectRelease", at: text.count, strings: &strings)
                text.words(0x94000000, 0xf9400280 | ((slot + 3) << 10))
                classCall("swift_bridgeObjectRelease", at: text.count, strings: &strings)
                text.words(0x94000000, 0xa8c17bf4)
                continue
            }
            let string = storage[i].isText
            let slot = offsets[i] / 8 + (storage[i].isPair ? 1 : 0)
            text.words(0xa9bf7bf4, 0xf9400280 | (slot << 10)) // preserve self and LR
            classCall(string ? "swift_bridgeObjectRelease" : "swift_release", at: text.count, strings: &strings)
            text.words(0x94000000, 0xa8c17bf4)
        }
        text.words(0xaa1403e0, 0xd65f03c0)
        recordMethod(s.owner + "fd", destroy, text.count, strings: &strings)
        let deallocate = text.count
        text.words(0xa9bf7bf4)
        let delta = (destroy - text.count) / 4
        text.words(0x94000000 | (delta & 0x3ffffff), 0xa8c17bf4, 0xd2800001 | (size << 5), 0xd28000e2)
        tailCall("swift_deallocClassInstance", text: &text, strings: &strings)
        recordMethod(s.owner + "fD", deallocate, text.count, strings: &strings)

        // Native, unique, with a vtable containing the allocating initializer.
        parts[ro].data.words(0x80000050)
        parts[ro].data.u32(UInt32(truncatingIfNeeded: -descriptor - 4))
        parts[ro].data.u32(UInt32(truncatingIfNeeded: name - descriptor - 8))
        parts[ro].pointer(to: localCount, offset: accessor)
        let fieldPosition = parts[fields].data.count
        parts[ro].pointer(to: Section.fields.symbol, offset: fieldPosition)
        // Field offsets begin at word 7 and are followed by the sole
        // vtable entry, the allocating initializer.
        parts[ro].data.words(0, 3, 8 + count, count + 1, count, 7, 7 + count, 1, 1)
        parts[ro].pointer(to: localCount, offset: allocate)
        let witnesses = external("$sBoWV", strings: &strings)
        parts[rw].data.quads(0)
        parts[rw].pointer(to: localCount, offset: deallocate, absolute: true)
        parts[rw].pointer(to: witnesses, absolute: true)
        parts[rw].data.quads(0, 0)
        // Swift class flags, instance address point, size, alignment mask,
        // total metadata size and metadata address point in bytes.
        parts[rw].data.words(2, 0, size, 7, (11 + count) * 8, 24)
        parts[rw].pointer(to: Section.descriptors.symbol, offset: descriptor, absolute: true)
        parts[rw].data.quads(0)
        for offset in offsets { parts[rw].data.quads(offset) }
        parts[rw].pointer(to: localCount, offset: allocate, absolute: true)
        parts[Section.registrations.rawValue].pointer(to: Section.descriptors.symbol, offset: descriptor)
        parts[refs].data.align(2)
        let ownerRef = parts[refs].data.string(String(s.owner.dropFirst(2)))
        parts[fields].pointer(to: Section.typeRefs.symbol, offset: ownerRef)
        parts[fields].data.words(0, (12 << 16) | 1, count)
        for (i, symbol) in s.fields.enumerated() {
            parts[refs].data.align(2)
            let type = symbol.fieldType
            let fieldRef = parts[refs].data.string(type.hasPrefix("$s") ? String(type.dropFirst(2)) : type)
            parts[fields].data.words(storage[i].mutable ? 2 : 0)
            parts[fields].pointer(to: Section.typeRefs.symbol, offset: fieldRef)
            parts[fields].pointer(to: Section.descriptors.symbol, offset: names[i])
        }
        for property in s.instances {
            emitStaticInstance(property, metadata: metadata, allocate: allocate, text: &text, strings: &strings)
        }
    }

    /// One once token and one permanently owned reference per static let.
    /// Swift clients may call the addressor directly instead of the getter.
    private mutating func emitStaticInstance(_ symbol: String, metadata: Int, allocate: Int,
                                             text: inout Bytes, strings: inout Bytes) {
        let data = Section.caches.rawValue, ro = Section.descriptors.rawValue
        parts[data].data.align(8)
        let token = parts[data].data.count
        parts[data].data.zeroes(16)
        globals.words(strings.string(symbol + "pZ"), (Section.caches.index << 16) | 0x311)
        globals.quads(token + 8, 8)
        parts[ro].data.align(4)
        globals.words(strings.string(symbol + "pZMV"), (Section.descriptors.index << 16) | 0x311)
        globals.quads(parts[ro].data.count, 4)
        parts[ro].data.words(0)

        let addressor = text.count
        address(.caches, token, register: 0, text: &text)
        text.words(0x91002002, 0xa9bf7be2) // x2 = destination, save it and LR
        text.words(0x10000081) // adr x1, callback (+16)
        classCall("swift_once", at: text.count, strings: &strings)
        text.words(0x94000000, 0xa8c17be0, 0xd65f03c0)
        recordMethod(symbol + "au", addressor, text.count, strings: &strings)

        // The once callback receives the destination in x0. Call init()
        // with the class metatype in x20 and transfer its owned result.
        text.words(0xa9bf7bf4, 0xa9bf7fe0) // save x20, LR and destination
        address(.caches, metadata, register: 20, text: &text)
        text.words(0x94000000 | (((allocate - text.count) / 4) & 0x03ffffff))
        text.words(0xa8c17fe9, 0xf9000120, 0xa8c17bf4, 0xd65f03c0)

        let getter = text.count
        text.words(0xa9bf7bf4)
        text.words(0x94000000 | (((addressor - text.count) / 4) & 0x03ffffff))
        text.words(0xf9400000, 0xa8c17bf4)
        tailCall("swift_retain", text: &text, strings: &strings)
        helpers[symbol + "gZ"] = firstGlobal + globals.count / 24
        recordMethod(symbol + "gZ", getter, text.count, strings: &strings)
    }

    struct DescribedEntry {
        let shape: DescribedPOD
        let initializer: Int
        let getter: Int
        let indirectString: Bool
    }

    mutating func emit(module: String, owners: [EnumDescriptor], records: [WordRecord],
                       described: [DescribedEntry], protocols: [ProtocolDecl],
                       classes: [RootClass], destructors: [String: Int], observers: [String: Int],
                       initializers: [String: (Int, Signature)], identityGetters: [String: IdentityGetter],
                       descriptionGetters: [String: Int], text: inout Bytes,
                       strings: inout Bytes, functionCount: Int, needsRecordTable: Bool) throws {
        guard needsRecordTable || !owners.isEmpty || !records.isEmpty || !described.isEmpty ||
            !protocols.isEmpty || !classes.isEmpty else {
            firstGlobal = 1 + functionCount
            return
        }
        for section in Section.allCases where section != .protocols || !protocols.isEmpty {
            parts.append(Part())
            locals.words(0, (section.index << 16) | 3) // STB_LOCAL, STT_SECTION
            locals.quads(0, 0)
        }

        let hasCases = !records.isEmpty || !described.isEmpty || owners.contains { !$0.cases.isEmpty }
        if hasCases || !classes.isEmpty {
            locals.words(0, (1 << 16) | 3) // .text section symbol
            locals.quads(0, 0)
        }
        let first = 1 + localCount + functionCount
        firstGlobal = first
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
        let raw = first + globals.count / 24
        if owners.contains(where: { $0.rawValues != nil }) {
            for symbol in ["ftls1_enum_raw", "ftls1_enum_lookup"] {
                globals.words(strings.string(symbol), 0x12)
                globals.quads(0, 0)
            }
        }
        let cases = first + globals.count / 24
        if owners.contains(where: { $0.iterable }) {
            globals.words(strings.string("ftls1_enum_cases"), 0x12)
            globals.quads(0, 0)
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
        for decl in protocols { try emitProtocol(decl, module: module, strings: &strings) }
        for item in classes {
            try emitClass(item, destructor: destructors[item.name], observer: observers[item.name],
                          module: module, strings: &strings, text: &text)
        }
        for entry in described {
            exported = false
            emit(entry, getTag: getTag, storeTag: getTag + 1, text: &text, strings: &strings)
        }
        for record in records {
            exported = true
            try emit(record, module: module, getTag: getTag, storeTag: getTag + 1,
                     identityGetter: identityGetters[record.name], descriptionGetter: descriptionGetters[record.name],
                     text: &text, strings: &strings)
            if record.internalMemberwise == true {
                guard record.stringPair, let name = SwiftSymbol.recordInitializer(module: module, type: record) else {
                    throw SourceFile(name: module, source: "").error(0, "unsupported memberwise initializer")
                }
                // Both owned strings arrive in x0...x3, exactly where
                // Swift expects the four words of the returned value.
                let start = text.count
                text.u32(0xd65f03c0)
                globals.words(strings.string(name), 0x00010212) // STV_HIDDEN
                globals.quads(start, text.count - start)
            } else if record.needsWrapper && record.parsingOnly != true {
                guard let (slot, signature) = initializers[record.name],
                      let name = SwiftSymbol.recordInitializer(module: module, type: record) else {
                    throw SourceFile(name: module, source: "").error(0, "missing record initializer")
                }
                try managedDefaults(record, module: module, initializer: name, text: &text, strings: &strings)
                if record.hasPayload {
                    let args = record.parameters.compactMap { WordRecord.FactoryParameter(field: $0, in: record) }
                    guard args.count == record.parameters.count else {
                        throw SourceFile(name: module, source: "").error(0, "unsupported nested enum initializer")
                    }
                    try recordFactory(args, nullable: false, signature: signature, owner: record, records: [:],
                                      name: name, slot: slot, text: &text, strings: &strings, consumes: true)
                } else {
                    recordInitializer(record, symbol: 1 + localCount + slot, name: name, text: &text, strings: &strings)
                }
            }
        }
        for type in owners {
            exported = type.exported
            let owner = type.name
            let count = type.cases.count
            var unionTable: Int?
            if let shape = type.strings {
                unionTable = stringCaseWitnesses(shape, getTag: getTag, storeTag: getTag + 1,
                                                text: &text, strings: &strings)
            } else if type.pair != nil {
                unionTable = stringEnumWitnesses(emptyCount: 1, pair: true, getTag: getTag, storeTag: getTag + 1,
                                                 text: &text, strings: &strings)
            } else if let layout = type.union {
                unionTable = unionWitnesses(layout, getTag: getTag, storeTag: getTag + 1, text: &text, strings: &strings)
            } else if count != 0 && tables[count] == nil {
                tables[count] = byteWitnesses(count: count, text: &text, code: localCount,
                                              getTag: getTag, storeTag: getTag + 1)
            }
            guard let prefix = SwiftSymbol.enumContext(module: module, name: owner) else {
                throw SourceFile(name: module, source: "").error(0, "cannot encode Swift enum context")
            }

            let nested = nestedFields[owner]
            guard !owner.contains(".") || nested != nil else {
                throw SourceFile(name: module, source: "").error(0, "missing parent descriptor for '\(owner)'")
            }
            let name = parts[ro].data.string(String(owner.split(separator: ".").last!))
            parts[ro].data.align(4)
            let descriptor = parts[ro].data.count
            let value = parts[rw].data.count + 16
            let accessor = first + globals.count / 24
            // STV_HIDDEN for internal types, STV_PROTECTED for public namespaces.
            let visibility = (count == 0 && type.constants.isEmpty) || type.exported ? 0x300 : 0x200
            globals.words(strings.string(prefix + "Ma"), 0x00010012 | visibility)
            globals.quads(text.count, 16)
            globals.words(strings.string(prefix + "Mn"), (Section.descriptors.index << 16) | visibility | 0x11)
            globals.quads(descriptor, 28)
            globals.words(strings.string(prefix + "N"), (Section.metadata.index << 16) | visibility | 0x11)
            globals.quads(value, 16)

            // MetadataResponse { x0 = &metadata, x1 = complete }. ADRP and
            // ADD use the page and low 12 bits of the same address.
            address(.metadata, value, register: 0, text: &text)
            text.words(0xaa1f03e1, 0xd65f03c0)

            // Unique enum. A nested type points to its parent struct
            // descriptor instead of the module at offset zero.
            if let nested {
                for offset in nested.references {
                    parts[refs].relocations.quads(offset, (Section.descriptors.symbol << 32) | 261, descriptor)
                }
            }
            parts[ro].data.words(0x52)
            parts[ro].data.u32(UInt32(truncatingIfNeeded: (nested?.parent ?? 0) - descriptor - 4))
            parts[ro].data.u32(UInt32(truncatingIfNeeded: name - descriptor - 8))
            parts[ro].pointer(to: accessor)
            let fieldOffset = parts[fields].data.count
            parts[ro].pointer(to: Section.fields.symbol, offset: fieldOffset)
            let payloads = type.strings?.references.count ?? (type.pair != nil ? 1 : (type.union?.payloadCount ?? 0))
            parts[ro].data.words(payloads, count - payloads)

            // The descriptor offset was reserved above. Finish its entire
            // record before placing any data for its stored properties.
            for field in type.constants { emit(field, text: &text, strings: &strings) }

            parts[rw].data.quads(0)
            if let table = unionTable ?? tables[count] {
                parts[rw].pointer(to: Section.metadata.symbol, offset: table, absolute: true)
            } else {
                parts[rw].pointer(to: first, absolute: true)
            }
            parts[rw].data.quads(0x201) // MetadataKind::Enum
            parts[rw].pointer(to: Section.descriptors.symbol, offset: descriptor, absolute: true)

            // Symbolic reference to a context descriptor, then a field
            // descriptor with one empty-payload record per case.
            parts[refs].data.align(2)
            let typeRef = parts[refs].data.count
            parts[refs].data.data.append(1)
            parts[refs].pointer(to: Section.descriptors.symbol, offset: descriptor)
            parts[refs].data.zeroes(1)
            parts[fields].pointer(to: Section.typeRefs.symbol, offset: typeRef)
            parts[fields].data.words(0, (12 << 16) | (payloads < 2 ? 2 : 3), count)
            let order = type.pair.map { [$0.index, 1 - $0.index] } ?? type.union?.order ?? Array(type.cases.indices)
            for (tag, index) in order.enumerated() {
                let item = type.cases[index]
                let kind = type.union?.kinds[index] ?? .empty
                let label = type.union?.labels?[index]
                // Resilient Swift consumers load each case's tag from a
                // protected UInt32. The payload-free order is declaration order.
                if type.exported {
                    guard let name = SwiftSymbol.enumProperty(module: module, name: type.name, property: item) else {
                        throw SourceFile(name: module, source: "").error(0, "unsupported enum case symbol '\(item)'")
                    }
                    parts[ro].data.align(4)
                    let nominal = nested == nil ? "AC" : "AE"
                    var payload = kind.mangling
                    if kind == .nested {
                        guard let other = type.union?.nestedType,
                              let encoded = SwiftSymbol.enumPayload(module: module, owner: owner, member: item, type: other)
                        else { throw SourceFile(name: module, source: "").error(0, "unsupported payload type symbol") }
                        payload = encoded
                    }
                    // Case symbols encode a one-element tuple. Reflection
                    // also needs the label in the symbolic type reference.
                    if label != nil { payload += "_t" }
                    let suffix = kind == .empty ? (nested == nil ? "yA2CmFWC" : "yA2EmFWC")
                        : "y" + nominal + payload + "c" + nominal + "mFWC"
                    globals.words(strings.string(name + suffix), (Section.descriptors.index << 16) | 0x311)
                    globals.quads(parts[ro].data.count, 4)
                    parts[ro].data.words(tag)
                }
                let fieldName = parts[ro].data.string(item)
                parts[fields].data.words(0)
                if let shape = type.strings {
                    parts[refs].data.align(2)
                    let ref = parts[refs].data.string(shape.references[index])
                    parts[fields].pointer(to: Section.typeRefs.symbol, offset: ref)
                } else if let pair = type.pair, index == pair.index {
                    parts[refs].data.align(2)
                    let ref = parts[refs].data.string(pair.type)
                    parts[fields].pointer(to: Section.typeRefs.symbol, offset: ref)
                } else if kind == .empty { parts[fields].data.words(0) }
                else {
                    parts[refs].data.align(2)
                    let ref = parts[refs].data.count
                    let tuple = label.map { String($0.utf8.count) + $0 + "_t" } ?? ""
                    if kind == .list || kind == .map {
                        parts[refs].data.data += Array((kind == .list ? "Say" : "SDySS").utf8) + [1]
                        parts[refs].pointer(to: Section.descriptors.symbol, offset: descriptor)
                        _ = parts[refs].data.string("G" + tuple)
                    } else if let other = type.union?.nestedType, kind == .nested,
                              let context = SwiftSymbol.enumContext(module: module, name: other) {
                        _ = parts[refs].data.string(String(context.dropFirst(2)))
                    } else { _ = parts[refs].data.string(kind.mangling + tuple) }
                    parts[fields].pointer(to: Section.typeRefs.symbol, offset: ref)
                }
                parts[fields].pointer(to: Section.descriptors.symbol, offset: fieldName)
            }
            parts[registrations].pointer(to: Section.descriptors.symbol, offset: descriptor)
            if let shape = type.strings?.pairs ?? type.pair?.index {
                stringConformances(shape, indirect: type.strings != nil, prefix: prefix, descriptor: descriptor,
                                   value: value, text: &text, strings: &strings)
                continue
            }
            if let layout = type.union {
                try unionEquality(layout, module: module, prefix: prefix, descriptor: descriptor, value: value, text: &text, strings: &strings)
                continue
            }
            try enumEntries(type, module: module, value: value, raw: raw, cases: cases,
                            prefix: prefix, descriptor: descriptor, typeRef: typeRef, text: &text, strings: &strings)
        }
    }

    private mutating func emit(_ field: EnumDescriptor.Constant, text: inout Bytes, strings: inout Bytes) {
        let ro = Section.descriptors.rawValue
        alignedConstants = true
        parts[ro].data.align(8)
        let offset = parts[ro].data.count
        // Both accessors refer to the same immutable, naturally aligned slot.
        globals.words(strings.string(field.stem + "pZ"), (Section.descriptors.index << 16) | 0x211)
        globals.quads(offset, 8)
        parts[ro].data.quads(Int(truncatingIfNeeded: field.bits))
        globals.words(strings.string(field.stem + "pZMV"), (Section.descriptors.index << 16) | 0x211)
        globals.quads(parts[ro].data.count, 4)
        parts[ro].data.words(0)
        globals.words(strings.string(field.stem + "au"), 0x00010212)
        globals.quads(text.count, 12)
        address(.descriptors, offset, register: 0, text: &text)
        text.words(0xd65f03c0)
        globals.words(strings.string(field.stem + "gZ"), 0x00010212)
        globals.quads(text.count, 16)
        address(.descriptors, offset, register: 0, text: &text)
        text.words(0xfd400000, 0xd65f03c0) // ldr d0, [x0] then ret
    }

    /// Lay out the extra sections before the section-name table.
    func layout(at start: Int, names: inout Bytes, data: inout Bytes, headers: inout Bytes) {
        guard !parts.isEmpty else { return }
        for section in Section.allCases.prefix(parts.count) {
            let part = parts[section.rawValue]
            let alignment = section == .descriptors && alignedConstants ? 8 : section.alignment
            data.zeroes((-(start + data.count)) & (alignment - 1))
            let flags = section == .metadata || section == .caches ? 3 : 2
            headers.section(names.string(section.name), 1, start + data.count, part.data.count,
                            flags: flags, alignment: alignment)
            data.append(part.data)
            data.zeroes((-(start + data.count)) & 7)
            headers.section(names.string(".rela" + section.name), 4, start + data.count, part.relocations.count,
                            flags: 0x40, link: 3, info: section.index, alignment: 8, stride: 24)
            data.append(part.relocations)
        }
    }
}

// Swift's resilient protocols describe each requirement by its address.
// Use relative indirect pointers through local relocation cells for symbols
// owned by libswiftCore. Local witnesses and type records use direct offsets.
extension ELFMetadata {
    private struct Witness {
        let requirement: String
        let isReference: Bool
        let offset: Int

        init(_ name: String, function: Int) {
            requirement = name
            isReference = false
            offset = function
        }

        init(_ name: String, reference: Int) {
            requirement = name
            isReference = true
            offset = reference + 1
        }
    }

    /// Computed optional String properties use the ordinary two-word
    /// Swift ABI. Both setters consume their input, so forwarding is a
    /// direct tail call. An inout access materializes a temporary.
    mutating func textForward(_ getter: String, to target: String, text: inout Bytes, strings: inout Bytes) {
        let stem = String(getter.dropLast(2)), setter = stem + "sZ"
        func call(_ name: String) {
            classCall(name, at: text.count, strings: &strings)
            text.words(0x94000000)
        }
        for suffix in ["gZ", "sZ"] {
            let start = text.count
            tailCall(target + suffix, text: &text, strings: &strings)
            helpers[stem + suffix] = firstGlobal + globals.count / 24
            recordMethod(stem + suffix, start, text.count, strings: &strings)
        }
        computedProperty(getter, isStatic: true, strings: &strings)
        let modify = text.count
        text.words(0xa9bf7be0) // save caller's coroutine buffer and LR
        call(getter)
        text.words(0xa8c17be2, 0xa9000440, 0xaa0203e1) // store x0:x1 and yield buffer in x1
        text.words(0x10000040, 0xd65f03c0) // return resume address in x0
        recordMethod(stem + "MZ", modify, text.count, strings: &strings)
        text.words(0x37000061, 0xa9400400) // tbnz w1, #0, unwind, else load the pair
        tailCall(setter, text: &text, strings: &strings)
        // On unwind Swift writes a copy and destroys the temporary
        // afterward. String? uses a null bridge object for nil.
        text.words(0xa9400400, 0xa9be7bfd, 0x910003fd, 0xa90107e0, 0xaa0103e0)
        call("swift_bridgeObjectRetain")
        text.words(0xa94107e0)
        call(setter)
        text.words(0xf9400fe0, 0xa8c27bfd)
        tailCall("swift_bridgeObjectRelease", text: &text, strings: &strings)
    }

    mutating func classCall(_ name: String, at offset: Int, strings: inout Bytes) {
        let symbol = external(name, strings: &strings)
        textRelocations.quads(offset, (symbol << 32) | 283, 0)
    }

    private mutating func external(_ name: String, strings: inout Bytes) -> Int {
        if let index = helpers[name] { return index }
        let index = firstGlobal + globals.count / 24
        globals.words(strings.string(name), 0x10)
        globals.quads(0, 0)
        helpers[name] = index
        return index
    }

    private mutating func cell(_ name: String, strings: inout Bytes) -> Int {
        if let offset = cells[name] { return offset }
        let target = external(name, strings: &strings)
        let section = Section.metadata.rawValue
        let offset = parts[section].data.count
        parts[section].pointer(to: target, absolute: true)
        cells[name] = offset
        return offset
    }

    // These entries already use their last word for witness selection or
    // case count. Tag the relative offset instead. Both the reference and
    // its target are word aligned, so older direct references have bit 0 clear.
    private mutating func indirectFieldType(_ type: String, strings: inout Bytes) {
        let slot = cell(type + "N", strings: &strings)
        parts[Section.descriptors.rawValue].pointer(to: Section.metadata.symbol, offset: slot + 1)
    }

    // A resilient witness table is instantiated and cached by the runtime.
    // Only its private cache is writable. The descriptor and its registration
    // in swift5_protocol_conformances must outlive the process's first cast.
    @discardableResult
    private mutating func conformance(_ name: String, prefix: String, descriptor: Int,
                                      requirements: [Witness], strings: inout Bytes, reference: String? = nil) -> Int {
        let ro = Section.descriptors.rawValue
        let cache = Section.caches.rawValue
        let proto = cell("$s" + name + "Mp", strings: &strings)
        parts[ro].data.align(4)
        let start = parts[ro].data.count
        parts[ro].pointer(to: Section.metadata.symbol, offset: proto + 1)
        parts[ro].pointer(to: Section.descriptors.symbol, offset: descriptor)
        // No fixed pattern. HasResilientWitnesses | HasGenericWitnessTable.
        parts[ro].data.words(0, 0x30000, requirements.count)
        for witness in requirements {
            let requirement = cell("$s" + witness.requirement, strings: &strings)
            parts[ro].pointer(to: Section.metadata.symbol, offset: requirement + 1)
            let symbol = witness.isReference ? Section.typeRefs.symbol : localCount
            parts[ro].pointer(to: symbol, offset: witness.offset)
        }
        // Two UInt16 fields, an absent instantiator, then private storage.
        parts[ro].data.words(0x10000, 0)
        parts[ro].pointer(to: Section.caches.symbol, offset: parts[cache].data.count)
        parts[cache].data.zeroes(16 * 8)
        parts[Section.conformances.rawValue].pointer(to: Section.descriptors.symbol, offset: start)
        globals.words(strings.string(prefix + (reference ?? name) + "AAMc"), (Section.descriptors.index << 16) | (exported ? 0x311 : 0x211))
        globals.quads(start, parts[ro].data.count - start)
        return start
    }

    private mutating func association(_ name: String, protocolName: String, typeRef: Int, target: Int) {
        let section = Section.associations.rawValue
        let refs = Section.typeRefs.rawValue
        parts[refs].data.align(2)
        let proto = parts[refs].data.string(protocolName)
        let field = parts[Section.descriptors.rawValue].data.string(name)
        parts[section].pointer(to: Section.typeRefs.symbol, offset: typeRef)
        parts[section].pointer(to: Section.typeRefs.symbol, offset: proto)
        parts[section].data.words(1, 8)
        parts[section].pointer(to: Section.descriptors.symbol, offset: field)
        parts[section].pointer(to: Section.typeRefs.symbol, offset: target)
    }

    private mutating func accessorRef(_ function: Int) -> Int {
        let refs = Section.typeRefs.rawValue
        parts[refs].data.align(2)
        let start = parts[refs].data.count
        parts[refs].data.data += [0xff, 7] // symbolic reference to a witness accessor
        parts[refs].pointer(to: localCount, offset: function)
        parts[refs].data.zeroes(1)
        return start
    }

    private mutating func tailCall(_ name: String, text: inout Bytes, strings: inout Bytes) {
        let symbol = external(name, strings: &strings)
        textRelocations.quads(text.count, (symbol << 32) | 282, 0)
        text.words(0x14000000)
    }

    // Generic Swift results arrive indirectly in x8. Preserve the destination
    // and LR around a concrete call and transfer ownership into that buffer.
    private func indirectResult(_ callee: Int, store: Int, text: inout Bytes) {
        text.words(0xa9bf7be8) // stp x8, x30, [sp, #-16]!
        let delta = UInt32(truncatingIfNeeded: (callee - text.count) / 4)
        text.u32(0x94000000 | (delta & 0x03ffffff))
        text.words(0xa8c17be8, store, 0xd65f03c0) // ldp x8, x30, [sp], #16 ; store ; ret
    }

    // FTLS borrows a String and returns either a tag or (presence, tag).
    // Both Swift entry points consume their input. Preserve the result
    // while releasing the String object and propagate a decoder error.
    private mutating func stringConstructor(_ target: String, missing: Int?, text: inout Bytes, strings: inout Bytes) {
        func call(_ index: Int) {
            textRelocations.quads(text.count, (index << 32) | 283, 0)
            text.words(0x94000000)
        }
        text.words(0xa9be7be8) // stp x8,lr,[sp,#-32]!
        if missing == nil {
            call(external("ftls1_enum_input", strings: &strings))
            text.words(0xb50000f5) // cbnz x21,restore
        }
        text.words(0xf9000be1)
        call(external(target, strings: &strings))
        if let missing {
            text.words(0x7100001f, 0x52800009 | (missing << 5), 0x1a810120) // csel w0,w9,w1,eq
        }
        text.words(0xf9000fe0, 0xf9400be0)
        call(external("swift_bridgeObjectRelease", strings: &strings))
        text.words(0xf9400fe0, 0xa8c27be8, 0xd65f03c0)
    }

    private mutating func conformances(_ type: EnumDescriptor, prefix: String, descriptor: Int, value: Int,
                                        typeRef: Int, rawTable: Int?, rawGetter: Int?, rawInit: Int?,
                                        allCases: Int?, text: inout Bytes, strings: inout Bytes) {
        // All no-payload enums are Equatable. Generic arguments are addresses.
        let equal = text.count
        text.words(0x39400000, 0x39400021, 0x6b01001f, 0x1a9f17e0, 0xd65f03c0)
        let equality = conformance("SQ", prefix: prefix, descriptor: descriptor, requirements: [
            Witness("SQ2eeoiySbx_xtFZTq", function: equal)
        ], strings: &strings)
        let refs = Section.typeRefs.rawValue
        if let rawTable, let rawGetter, let rawInit {
            parts[refs].data.align(2)
            let string = parts[refs].data.string("SS")
            association("RawValue", protocolName: "$sSY", typeRef: typeRef, target: string)
            let initialize = text.count
            text.words(0xa9400400) // ldp x0, x1, [x0] (consumed String)
            indirectResult(rawInit, store: type.cases.count == 256 ? 0x79000100 : 0x39000100, text: &text)
            let getter = text.count
            text.words(0x39400280) // ldrb w0, [x20] (swiftself)
            indirectResult(rawGetter, store: 0xa9000500, text: &text) // stp x0, x1, [x8]
            conformance("SY", prefix: prefix, descriptor: descriptor, requirements: [
                Witness("8RawValueSYTl", reference: string),
                Witness("SY8rawValuexSg03RawB0Qz_tcfCTq", function: initialize),
                Witness("SY8rawValue03RawB0QzvgTq", function: getter),
            ], strings: &strings)
            if type.codable {
                let decode: Int
                if type.customDecoder {
                    let start = text.count
                    stringConstructor(prefix + "_ftls_decode", missing: nil, text: &text, strings: &strings)
                    recordMethod(prefix + "4fromACs7Decoder_p_tKcfC", start, text.count, strings: &strings)
                    decode = text.count
                    text.words(0xa9bf7be8)
                    let delta = UInt32(truncatingIfNeeded: (start - text.count) / 4)
                    text.u32(0x94000000 | (delta & 0x03ffffff))
                    text.words(0xa8c17be8, 0xb5000055, 0x39000100, 0xd65f03c0)
                } else {
                    decode = text.count
                    text.words(0xaa0803e1)
                    address(.descriptors, rawTable, register: 2, text: &text)
                    text.words(0xd2800003 | (type.cases.count << 5))
                    tailCall("ftls1_enum_decode", text: &text, strings: &strings)
                }
                let encode = text.count
                text.words(0x39400281) // ldrb w1, [x20]
                address(.descriptors, rawTable, register: 2, text: &text)
                tailCall("ftls1_enum_encode", text: &text, strings: &strings)
                conformance("Se", prefix: prefix, descriptor: descriptor, requirements: [
                    Witness("Se4fromxs7Decoder_p_tKcfCTq", function: decode)
                ], strings: &strings)
                conformance("SE", prefix: prefix, descriptor: descriptor, requirements: [
                    Witness("SE6encode2toys7Encoder_p_tKFTq", function: encode)
                ], strings: &strings)
            }
        }
        let plain = type.exported && type.union == nil && type.rawValues == nil && type.name.contains(".")
        if plain {
            let equal = text.count
            text.words(0x53001c00, 0x53001c21, 0x6b01001f, 0x1a9f17e0, 0xd65f03c0)
            // A source client uses the synthesized name. A textual
            // interface exposes the same function under the operator.
            recordMethod(prefix + "2eeoiySbAE_AEtFZ", equal, text.count, strings: &strings)
            recordMethod(prefix + "21__derived_enum_equalsySbAE_AEtFZ", equal, text.count, strings: &strings)
            let hash = text.count
            tailCall("ftls1_tag_hashValue", text: &text, strings: &strings)
            recordMethod(prefix + "9hashValueSivg", hash, text.count, strings: &strings)
            computedProperty(prefix + "9hashValueSivg", strings: &strings)
            let combine = text.count
            tailCall("ftls1_tag_hashInto", text: &text, strings: &strings)
            recordMethod(prefix + "4hash4intoys6HasherVz_tF", combine, text.count, strings: &strings)
        }
        if rawTable != nil || plain {
            let base = accessorRef(text.count)
            address(.descriptors, equality, register: 0, text: &text)
            address(.metadata, value, register: 1, text: &text)
            text.words(0xaa1f03e2) // mov x2, xzr
            tailCall("swift_getWitnessTable", text: &text, strings: &strings)

            let hash = text.count
            text.words(0x39400280)
            if let rawTable { address(.descriptors, rawTable, register: 1, text: &text) }
            tailCall(plain ? "ftls1_tag_hashValue" : "ftls1_enum_hashValue", text: &text, strings: &strings)
            let combine = text.count
            text.words(0x39400281)
            if let rawTable { address(.descriptors, rawTable, register: 2, text: &text) }
            tailCall(plain ? "ftls1_tag_hashInto" : "ftls1_enum_hashInto", text: &text, strings: &strings)
            let seeded = text.count
            text.words(0x39400281)
            if let rawTable { address(.descriptors, rawTable, register: 2, text: &text) }
            tailCall(plain ? "ftls1_tag_rawHash" : "ftls1_enum_rawHash", text: &text, strings: &strings)
            conformance("SH", prefix: prefix, descriptor: descriptor, requirements: [
                Witness("SHSQTb", reference: base),
                Witness("SH9hashValueSivgTq", function: hash),
                Witness("SH4hash4intoys6HasherVz_tFTq", function: combine),
                Witness("SH13_rawHashValue4seedS2i_tFTq", function: seeded),
            ], strings: &strings)
        }
        if let allCases {
            parts[refs].data.align(2)
            let array = parts[refs].data.count
            parts[refs].data.data += [83, 97, 121, 1] // Say + symbolic context
            parts[refs].pointer(to: Section.descriptors.symbol, offset: descriptor)
            parts[refs].data.data += [71, 0] // G
            association("AllCases", protocolName: "$ss12CaseIterableP", typeRef: typeRef, target: array)
            let collection = accessorRef(text.count)
            // The associated type metadata in x0 is already Array<Self>.
            text.words(0xaa0003e1)
            let slot = cell("$sSayxGSlsMc", strings: &strings)
            address(.metadata, slot, register: 0, text: &text)
            text.words(0xf9400000, 0xaa1f03e2) // ldr x0, [x0] ; mov x2, xzr
            tailCall("swift_getWitnessTable", text: &text, strings: &strings)
            let list = text.count
            indirectResult(allCases, store: 0xf9000100, text: &text)
            conformance("s12CaseIterable", prefix: prefix, descriptor: descriptor, requirements: [
                Witness("s12CaseIterableP8AllCasesAB_SlTn", reference: collection),
                Witness("8AllCasess12CaseIterablePTl", reference: array),
                Witness("s12CaseIterableP8allCases03AllD0QzvgZTq", function: list),
            ], strings: &strings)
        }
    }
}

extension ELFMetadata {
    private mutating func recordMethod(_ name: String, _ start: Int, _ end: Int, hidden: Bool = false, strings: inout Bytes) {
        globals.words(strings.string(name), hidden ? 0x00010212 : 0x00010312)
        globals.quads(start, end - start)
    }

    /// Swift async entry for a single throwing witness call. Context x22
    /// starts with the parent and resume address. The remaining words hold
    /// borrowed inputs, generic context, indirect Self and the owned argument.
    mutating func asyncDefault(_ symbol: String, plan: Callable.AsyncForward, input: Int, slot: Int,
                               text: inout Bytes, strings: inout Bytes) {
        let start = text.count
        let generic = 2 + input, receiver = generic + 2, argument = receiver + 1
        func word(_ reg: Int, _ base: Int, _ index: Int) -> Int {
            (index << 10) | (base << 5) | reg
        }
        func pair(_ reg: Int, _ base: Int, _ index: Int) -> Int {
            (index << 15) | ((reg + 1) << 10) | (base << 5) | reg
        }
        // The caller borrows all inputs across suspension. Swift async
        // callees pop their own naturally aligned argument area.
        for i in 0..<(input + 2) {
            if i >= 8 { text.words(0xf9400000 | word(i, 31, i - 8)) }
            text.words(0xf9000000 | word(i, 22, 2 + i))
        }
        text.words(0xf9000000 | word(20, 22, receiver))
        if input > 6 { text.words(0x910043ff) } // add sp, sp, #16
        // Nonisolated async functions run on the generic executor. Keep the
        // current task, including cancellation, priority and task-local values.
        text.words(0x10000080, 0xaa1f03e1, 0xaa1f03e2) // adr x0, .+16 / zero executor
        tailCall("swift_task_switch", text: &text, strings: &strings)

        text.words(0xa9be7bfd, 0x910003fd) // save fp and lr, reserve two more words
        for i in 0..<input { text.words(0xf9400000 | word(i, 22, 2 + i)) }
        textRelocations.quads(text.count, ((localCount + 1 + slot) << 32) | 283, 0)
        text.words(0x94000000, 0xa9000000 | pair(0, 22, argument)) // helper returns an owned String
        text.words(0xf9400000 | word(1, 22, generic + 1), 0xf9400000 | word(2, 1, plan.slot))
        // An async witness is a relative function pointer and context size.
        text.words(0xb9800043, 0x8b030043, 0xf9000be3, 0xb9400440) // save entry, load size in w0
        classCall("swift_task_alloc", at: text.count, strings: &strings)
        text.words(0x94000000)
        let resume = text.count
        text.words(0, 0xa9002416, 0xaa1603ea, 0xaa0003f6) // stp x22, x9, [x0] / parent x10 / child x22
        text.words(0xf9400be8, 0xa8c27bfd) // restore entry x8, fp and lr
        let prefix = plan.prefixWords
        if prefix == 6 {
            text.words(0xd10043ff, 0xa9400000 | pair(11, 10, generic), 0xa90033eb) // spill metadata and witness
        } else { text.words(0xa9400000 | pair(prefix + 2, 10, generic)) }
        text.words(0xf9400000 | word(20, 10, receiver))
        for i in stride(from: 0, to: prefix, by: 2) { text.words(0xa9400000 | pair(i, 10, 2 + i)) }
        text.words(0xa9400000 | pair(prefix, 10, argument), 0xd61f0100) // br x8

        // adr x9, resume. The witness resumes with its own context in x22,
        // success in x0:x1 or the owned error in x20. Forward both unchanged.
        var adr = UInt32(0x10000009 | ((text.count - resume) << 3)).littleEndian
        withUnsafeBytes(of: &adr) { text.data.replaceSubrange(resume..<(resume + 4), with: $0) }
        text.words(0xa9bd7bfd, 0x910003fd, 0xa90107e0, 0xf90013f4) // save fp, lr, result, error
        text.words(0xaa1603e0, 0xf9400016) // child x0, parent x22
        classCall("swift_task_dealloc", at: text.count, strings: &strings)
        text.words(0x94000000, 0xf9400000 | word(0, 22, argument + 1))
        classCall("swift_bridgeObjectRelease", at: text.count, strings: &strings)
        text.words(0x94000000, 0xf94006c2, 0xf94013f4, 0xa94107e0, 0xa8c37bfd, 0xd61f0040)

        let entry = firstGlobal + globals.count / 24
        recordMethod(symbol, start, text.count, strings: &strings)
        let section = Section.metadata
        parts[section.rawValue].data.align(8)
        globals.words(strings.string(symbol + "Tu"), (section.index << 16) | 0x311)
        globals.quads(parts[section.rawValue].data.count, 8)
        parts[section.rawValue].pointer(to: entry)
        parts[section.rawValue].data.words(((argument + 3) & ~1) * 8)
    }

    // Private functions take one lane per scalar. Swift gives us the
    // receiver by address in x20. Materialize the integer and floating
    // argument banks independently, spilling excess words to the frame.
    private func recordArguments(_ record: WordRecord, spillWords: Int, text: inout Bytes) {
        if record.directTagList {
            text.words(0x53001c00) // uxtb w0,w0. The borrowed array is already in x1.
            return
        }
        precondition(record.internalWords <= 8 + spillWords)
        var gp = 0, fp = 0
        func send(_ op: Int, presence: Bool = false, invert: Bool = false) {
            let reg = gp < 8 ? gp : 9
            text.words(op | reg)
            if presence {
                text.words(0xf100001f | (reg << 5), 0x9a9f07e0 | reg)
            }
            if invert { text.words(0x52000000 | (reg << 5) | reg) }
            if gp >= 8 { text.words(0xf90003e9 | ((gp - 8) << 10)) }
            gp += 1
        }
        for i in record.fields.indices {
            let offset = record.offset(i)
            let slot = offset / 8
            if record.isOptionalTag(i) {
                let reg = gp < 8 ? gp : 9
                text.words(0x39400280 | (offset << 10) | reg,
                           0x7100001f | (record.nilTag(i) << 10) | (reg << 5),
                           0x1a9f07e0 | reg)
                if gp >= 8 { text.words(0xf90003e9 | ((gp - 8) << 10)) }
                gp += 1
            }
            if record.isOptional(i) {
                send(0x39400280 | ((offset + 8) << 10), invert: true)
            }
            if record.isDouble(i) || record.isOptionalDouble(i) {
                text.words(0xfd400280 | (slot << 10) | fp)
                fp += 1
                continue
            }
            if record.isOptionalList(i) { send(0xf9400280 | (slot << 10), presence: true) }
            if record.isNullableString(i) {
                send(0xf9400280 | ((slot + 1) << 10), presence: true)
            }
            if record.isByte(i) { send(0x39400280 | (offset << 10)) }
            else { send(0xf9400280 | (slot << 10)) }
            for n in 1..<record.payloadWords(i) { send(0xf9400280 | ((slot + n) << 10)) }
        }
    }

    mutating func namespaceFactory(_ record: WordRecord, name: String, slot: Int, text: inout Bytes,
                                   strings: inout Bytes) {
        // Borrow the text in x0/x1. The private result starts with a
        // presence lane. Swift expects the spare String word at byte 8.
        let start = text.count
        let frame = (record.internalWords + 4) & ~1
        text.words(0xd10003ff | (frame << 13), 0xa9007be8, 0x910043e8)
        textRelocations.quads(text.count, ((1 + localCount + slot) << 32) | 283, 0)
        text.words(0x94000000, 0xf94003e0, 0x910043e2)
        recordShape(record, register: 1, text: &text)
        let helper = external("ftls1_record_finishOptional", strings: &strings)
        textRelocations.quads(text.count, (helper << 32) | 283, 0)
        text.words(0x94000000, 0xf94007fe, 0x910003ff | (frame << 13), 0xd65f03c0)
        recordMethod(name, start, text.count, strings: &strings)
    }

    mutating func recordFlag(_ record: WordRecord, name: String, slot: Int, text: inout Bytes,
                             strings: inout Bytes) {
        let start = text.count
        let frame = (max(0, record.internalWords - 8) + 2) & ~1
        text.words(0xd10003ff | (frame << 13), 0xf90003fe | ((frame - 1) << 10))
        recordArguments(record, spillWords: frame - 1, text: &text)
        textRelocations.quads(text.count, ((1 + localCount + slot) << 32) | 283, 0)
        text.words(0x94000000, 0xf94003fe | ((frame - 1) << 10), 0x910003ff | (frame << 13), 0xd65f03c0)
        recordMethod(name, start, text.count, strings: &strings)
    }

    // Single-register LDR/STR of X or D scales its unsigned imm12 by 8.
    // Reject a word index that would change opcode bits when shifted.
    static func stackWordOffset(_ index: Int) -> Int? {
        guard (0...4095).contains(index) else { return nil }
        return index << 10
    }

    mutating func unionEntry(_ entry: UnionEntry?, symbol: String, slot: Int, layout: UnionLayout,
                             fields: [Field?], record: WordRecord? = nil, parameters: [Scalar] = [], listResult: Bool = false,
                             consumes: Bool = false, infallible: Bool = false,
                             input: (layout: UnionLayout, fields: [Field?], accessor: String)? = nil,
                             accessor: String = "", hidden: Bool = false, text: inout Bytes, strings: inout Bytes) throws {
        let start = text.count
        if entry?.form == .storedList {
            recordMember(.init(storedList: symbol), name: symbol, slot: slot, text: &text, strings: &strings)
            return
        }
        let ordered = layout.order
        let error = SourceFile(name: layout.name, source: "").error(0, "unsupported payload register layout")
        func mov(_ dst: Int, _ src: Int) { text.words(0xaa0003e0 | (src << 16) | dst) }
        func load(_ reg: Int, _ lane: Int) { text.words(0xf94003e0 | (lane << 10) | reg) }
        func immediate(_ reg: Int, _ value: Int) { text.words(0xd2800000 | (value << 5) | reg) }
        func select(_ dst: Int, _ src: Int) {
            text.words(0x9a800000 | (dst << 16) | (src << 5) | dst) // csel dst,src,dst,eq
        }
        // A getter spills its receiver before ten union result slots.
        // A failable initializer returns a presence lane and the record,
        // followed by the owned union argument and indirect return address.
        let lanes = record?.internalWords ?? 0
        let spill = consumes ? 0 : max(0, lanes - 7) & ~1
        let saved = consumes ? lanes + 1 : spill + 10
        let packedInput = entry?.form == .getter && entry?.element != nil
        let borrowReceiver = !consumes && (record?.embedded != nil || record?.hasPayload == true)
        let ownsArgument = consumes || input != nil
        let frame = (saved + (packedInput ? 14 : 0) + (ownsArgument ? 6 : 2)) & ~1
        guard frame <= 510 else { throw error }
        text.words(0xd10003ff | (frame << 13), 0xf90003fe | ((frame - 1) << 10))
        if ownsArgument {
            for (i, reg) in [0, 1, 2, 8].enumerated() {
                text.words(0xf90003e0 | ((saved + i) << 10) | reg)
            }
        } else if let record, record.directStringLists {
            // Swift and the private getter both borrow x0...x2 or x0...x3.
            guard parameters.count == lanes, (3...4).contains(lanes), spill == 0 else { throw error }
        } else if let record, record.scalarFlags != nil {
            guard parameters.count == lanes, spill == 0 else { throw error }
            scalarArguments(record, packed: true, text: &text)
        } else if let record, borrowReceiver {
            // Before the call the outgoing spill area and the ten result
            // slots are free. Borrow into those slots in private lane order.
            guard !packedInput, parameters.count == lanes, lanes <= saved else { throw error }
            mov(0, 20)
            recordShape(record, register: 1, text: &text)
            text.words(0x910003e2) // mov x2, sp
            let helper = external("ftls1_record_borrow", strings: &strings)
            textRelocations.quads(text.count, (helper << 32) | 283, 0)
            text.words(0x94000000)
            var gp = 0, fp = 0, stack = 0
            for (i, scalar) in parameters.enumerated() {
                guard let source = Self.stackWordOffset(i) else { throw error }
                if scalar.floating && fp < 8 {
                    text.words(0xfd4003e0 | source | fp)
                    fp += 1
                } else if !scalar.floating && gp < 8 {
                    text.words(0xf94003e0 | source | gp)
                    gp += 1
                } else {
                    // After loading i, a spill must be below the next
                    // unread lane i + 1 and outside the result area.
                    guard stack <= i, stack < spill,
                          let destination = Self.stackWordOffset(stack) else { throw error }
                    text.words(0xf94003e9 | source, 0xf90003e9 | destination)
                    stack += 1
                }
            }
        } else if let record {
            recordArguments(record, spillWords: spill, text: &text)
        }
        if packedInput {
            // Spill the borrowed triple, then expand its optional representation
            // and skip the leading presence lane for the nonoptional receiver.
            text.words(0xa90507e0, 0xf90033e2, 0x910143e0, 0x910003e1)
            let helper = external("ftls1_packed_read", strings: &strings)
            textRelocations.quads(text.count, (helper << 32) | 283, 0)
            text.words(0x94000000)
            for (reg, lane) in [1, 2, 3, 4, 6, 7, 8, 9].enumerated() { load(reg, lane) }
            text.words(0xfd4017e0)
        } else if entry?.form == .initializer {
            text.words(0xf90003e1 | (saved << 10))
        } else if listResult || consumes || (entry != nil && entry?.form != .parse) {
            // A converting initializer borrows a different payload enum.
            // Its tag order and private lanes are independent of the result.
            let fields = input?.fields ?? fields
            let ordered = input?.layout.order ?? ordered
            let parameters = entry?.form == .key ? 2 : entry?.form == .index ? 1 : 0
            mov(9, parameters)
            mov(10, parameters + 1)
            text.words(0x53001c0b | ((parameters + 2) << 5)) // uxtb w11, tag
            if let base = (input?.layout ?? layout).sharedEmptyTag {
                // Expand a shared tag to its ordinal before selecting the private lanes.
                text.words(0x1100012c | (base << 10), 0x7100017f | (base << 10), 0x1a8b018b)
            }
            let real = fields.compactMap { $0 }.first { $0.type == .scalar(.f64) }?.first
            var gp = 1
            for field in fields.compactMap({ $0 }) where field.type != .scalar(.f64) {
                let index = field.first - ((real ?? Int.max) < field.first ? 1 : 0)
                gp = max(gp, index + (field.type == .string ? 2 : 1))
            }
            guard gp + parameters <= 8 else { throw error }
            for i in (0..<parameters).reversed() { mov(gp + i, i) }
            for i in 0..<gp { mov(i, 31) }
            for (tag, ordinal) in ordered.enumerated() {
                immediate(12, ordinal)
                text.words(0x7100017f | (tag << 10)) // cmp w11,#tag
                select(0, 12)
                guard let field = fields[ordinal], field.type != .scalar(.f64) else { continue }
                let reg = field.first - ((real ?? Int.max) < field.first ? 1 : 0)
                if field.type == .bool {
                    text.words(0x9240012c) // and x12,x9,#1
                    select(reg, 12)
                } else { select(reg, 9) }
                if field.type == .string { select(reg + 1, 10) }
            }
            if real != nil { text.words(0x9e670120) } // fmov d0,x9
        }
        text.words(0x910003e8 | (spill << 13))
        textRelocations.quads(text.count, ((1 + localCount + slot) << 32) | 283, 0)
        text.words(0x94000000)
        if entry?.form == .initializer {
            load(0, saved)
            let release = external("swift_bridgeObjectRelease", strings: &strings)
            textRelocations.quads(text.count, (release << 32) | 283, 0)
            text.words(0x94000000)
        }
        if ownsArgument {
            let accessor = input?.accessor ?? accessor
            let layout = input?.layout ?? layout
            // The private body borrows its argument. Destroy the Swift
            // initializer's owned copy on both success and failure.
            for target in [accessor, "ftls1_payload_destroy"] {
                if target == accessor { mov(0, 31) }
                else {
                    mov(1, 0)
                    text.words(0x910003e0 | (saved << 13))
                    loadImmediate(layout.shape, register: 2, text: &text)
                }
                let helper = external(target, strings: &strings)
                textRelocations.quads(text.count, (helper << 32) | 283, 0)
                text.words(0x94000000)
            }
        }
        if let record, consumes {
            if record.directStringLists {
                // A failed conversion has no initialized payload. Return
                // all zeroes, including the first required reference word.
                guard !infallible, (3...4).contains(lanes) else { throw error }
                for reg in 0..<lanes { mov(reg, 31) }
                text.words(0x394003e9, 0x34000009 | ((lanes + 1) << 5)) // ldrb w9,[sp] ; cbz w9,restore
                for reg in 0..<lanes { load(reg, reg + 1) }
                load(30, frame - 1)
                text.words(0x910003ff | (frame << 13), 0xd65f03c0)
                recordMethod(symbol, start, text.count, hidden: hidden, strings: &strings)
                return
            }
            if record.scalarFlags != nil {
                guard !infallible else { throw error }
                // Optional.none uses the first spare value in the leading
                // Bool. Only read the result lanes when the body succeeded.
                text.words(0x394003e9, 0x350000a9, 0x52800040) // ldrb w9,[sp] ; cbnz w9,+20 ; mov w0,#2
                load(30, frame - 1)
                text.words(0x910003ff | (frame << 13), 0xd65f03c0)
                scalarResult(record, first: 1, text: &text)
                load(30, frame - 1)
                text.words(0x910003ff | (frame << 13), 0xd65f03c0)
                recordMethod(symbol, start, text.count, hidden: hidden, strings: &strings)
                return
            }
            if record.directTagList {
                // Optional.none uses a null array pointer. The private
                // initializer returns presence, tag and array via x8.
                text.words(0x394003ea, 0x394023e0)
                load(1, 2)
                text.words(0x7100015f, 0x9a9f1021) // cmp w10,#0 ; csel x1,x1,xzr,ne
                load(30, frame - 1)
                text.words(0x910003ff | (frame << 13), 0xd65f03c0)
                recordMethod(symbol, start, text.count, hidden: hidden, strings: &strings)
                return
            }
            if record.embedded != nil || infallible {
                load(0, saved + 3)
                recordShape(record, register: 1, text: &text)
                text.words(0x910003e2)
                let helper = external(infallible ? "ftls1_record_finish" : "ftls1_record_finishOptional", strings: &strings)
                textRelocations.quads(text.count, (helper << 32) | 283, 0)
                text.words(0x94000000)
                load(30, frame - 1)
                text.words(0x910003ff | (frame << 13), 0xd65f03c0)
                recordMethod(symbol, start, text.count, hidden: hidden, strings: &strings)
                return
            }
            load(8, saved + 3)
            text.words(0x394003ea)
            var lane = 1
            for i in record.fields.indices {
                if record.isOptionalTag(i) {
                    text.words(0x394003eb | (lane << 13), 0x394003e9 | ((lane + 1) << 13),
                               0x7100017f, 0x5280000c | (record.nilTag(i) << 5), 0x1a890189,
                               0x39000109 | (record.offset(i) << 10))
                    lane += 2
                    continue
                }
                if record.isOptional(i) {
                    let offset = record.offset(i)
                    load(9, lane + 1)
                    text.words(0xf9000109 | (offset << 7), 0x394003eb | (lane << 13), 0x5200016b,
                               0x3900010b | ((offset + 8) << 10))
                    lane += 2
                    continue
                }
                if record.isNullableString(i) || record.isOptionalList(i) {
                    text.words(0x394003eb | (lane << 13), 0x0a0a016b, 0x7100017f) // presence && success
                    lane += 1
                } else { text.words(0x7100015f) }
                for word in 0..<record.payloadWords(i) {
                    let slot = record.offset(i) / 8 + word
                    load(9, lane)
                    lane += 1
                    // Zero the first String object word (and all other
                    // fields) for Swift's Optional.none representation.
                    text.words(0x9a9f1129)
                    if record.isByte(i) { text.words(0x39000109 | (record.offset(i) << 10)) }
                    else { text.words(0xf9000109 | (slot << 10)) }
                }
            }
        }
        if spill > 0 { text.words(0x910003ff | (spill << 13)) }
        let result = entry?.result ?? (listResult ? .maybeList : consumes ? .flag : .value)
        switch result {
        case .flag: break
        case .string: load(0, 0); load(1, 1)
        case .maybeString: load(0, 1); load(1, 2)
        case .maybeList, .maybeMap:
            // Optional collections use a null reference for nil in Swift.
            // A failed private result only guarantees its presence byte.
            mov(0, 31)
            text.words(0x394003e9, 0x34000049) // ldrb w9,[sp] ; cbz w9,+8
            load(0, 1)
        case .maybeInt, .maybeWide, .maybeDouble:
            load(0, 1)
            text.words(0xb94003e1, 0x52000021) // invert presence to Swift's nil byte
        case .maybeBool:
            text.words(0xb94003e9, 0xb9400be0, 0x7100013f, 0x5280004a, 0x1a800140)
        case .value, .optional:
            let first = result == .optional ? 1 : 0
            text.words(0xb94003eb | (first << 11))
            mov(0, 31)
            mov(1, 31)
            mov(2, 31)
            for (tag, ordinal) in ordered.enumerated() {
                let representation = layout.representation(tag)
                immediate(12, representation.tag)
                text.words(0x7100017f | (ordinal << 10))
                select(2, 12)
                if let index = representation.index {
                    immediate(9, index)
                    select(0, 9)
                }
                if let field = fields[ordinal] {
                    let lane = first + field.first + (layout.optionalTexts ? 1 : 0)
                    guard lane < 10 else { throw error }
                    load(9, lane)
                    select(0, 9)
                    if field.type == .string || layout.optionalTexts {
                        load(10, lane + 1)
                        select(1, 10)
                    }
                }
            }
            if first != 0 {
                text.words(0xb94003e9, 0x7100013f)
                immediate(10, 255)
                select(2, 10)
            }
        }
        let remaining = frame - spill
        text.words(0xf94003fe | ((remaining - 1) << 10), 0x910003ff | (remaining << 13), 0xd65f03c0)
        recordMethod(symbol, start, text.count, hidden: hidden, strings: &strings)
    }

    mutating func integerInitializer(_ name: String, slot: Int, text: inout Bytes, strings: inout Bytes) {
        // Swift supplies d0, Self metadata in x0 and its witness in x1.
        // FTLS returns a retained box. Transfer it into the indirect
        // result address from x8 without assuming Self's size or stride.
        let start = text.count
        text.words(0xa9bf7be8) // stp x8, lr, [sp, #-16]!
        textRelocations.quads(text.count, ((1 + localCount + slot) << 32) | 283, 0)
        text.words(0x94000000, 0xa8c17be1) // bl body, ldp x1, lr, [sp], #16
        tailCall("ftls1_integer_store", text: &text, strings: &strings)
        recordMethod(name, start, text.count, strings: &strings)
    }

    mutating func computedProperty(_ getter: String, hidden: Bool = false, isStatic: Bool = false,
                                   strings: inout Bytes) {
        // Swift's trivial property descriptor is a zero word. Emit it in
        // the owning type's file even for a getter in an extension.
        let ro = Section.descriptors.rawValue
        parts[ro].data.align(4)
        let visibility = hidden ? 0x211 : 0x311
        let descriptor = isStatic ? String(getter.dropLast(2)) + "pZMV" : String(getter.dropLast()) + "pMV"
        globals.words(strings.string(descriptor), (Section.descriptors.index << 16) | visibility)
        globals.quads(parts[ro].data.count, 4)
        parts[ro].data.words(0)
    }

    // An indirect receiver is borrowed in x20. An initializer instead
    // consumes its argument in x0 (and x1 for a String). Save it until
    // the private call has finished borrowing the argument.
    private mutating func stringMethod(_ member: WordRecord.Member, owner: WordRecord, records: [String: WordRecord],
                                       name: String, slot: Int, text: inout Bytes, strings: inout Bytes) {
        let start = text.count
        let source: WordRecord?
        if case .convert(let type) = member.form { source = records[type]! } else { source = nil }
        let input = source ?? owner
        let saved = max(0, input.internalWords + 1 - 8)
        let output = saved + 4
        let frame = (output + owner.internalWords + 2) & ~1
        func store(_ reg: Int, _ index: Int) { text.words(0xf90003e0 | (index << 10) | reg) }
        func load(_ reg: Int, _ index: Int) { text.words(0xf94003e0 | (index << 10) | reg) }
        func call(_ target: Int) {
            textRelocations.quads(text.count, (target << 32) | 283, 0)
            text.words(0x94000000)
        }
        text.words(0xd10003ff | (frame << 13))
        store(30, saved)
        store(8, saved + 1)
        let consumesText: Bool
        switch member.form {
        case .sliceInit, .parse: consumesText = true
        default: consumesText = false
        }
        switch member.form {
        case .sliceInit:
            call(external("ftls1_string_materializeSlice", strings: &strings))
            store(1, saved + 2)
        case .parse: store(1, saved + 2)
        case .convert:
            store(20, saved + 2)
            text.words(0xaa0003f4)
            recordArguments(input, spillWords: saved, text: &text)
        case .select:
            text.words(0x53001c0a) // uxtb w10,w0
            recordArguments(owner, spillWords: saved, text: &text)
            if owner.internalWords < 8 { text.words(0xaa0a03e0 | owner.internalWords) }
            else { store(10, owner.internalWords - 8) }
        default: recordArguments(owner, spillWords: saved, text: &text)
        }
        text.words(0x910003e8 | (output << 13))
        call(1 + localCount + slot)
        if consumesText {
            load(0, saved + 2)
            call(external("swift_bridgeObjectRelease", strings: &strings))
        } else if let source {
            text.words(0xaa1403e0)
            load(20, saved + 2)
            recordShape(source, register: 1, text: &text)
            call(external("ftls1_record_destroy", strings: &strings))
        }
        switch member.form {
        case .indirectText:
            load(0, output)
            load(1, output + 1)
        case .optionalText where owner.indirect,
             .select(_, _, true) where owner.indirect,
             .parse where owner.singleString:
            load(9, output)
            load(0, output + 1)
            load(1, output + 2)
            text.words(0x7100013f, 0x9a9f1000, 0x9a9f1021)
        default:
            load(0, saved + 1)
            recordShape(owner, register: 1, text: &text)
            text.words(0x910003e2 | (output << 13))
            let optional = source == nil && member.form != .selfValue
            call(external(optional ? "ftls1_record_finishOptional" : "ftls1_record_finish", strings: &strings))
        }
        load(30, saved)
        text.words(0x910003ff | (frame << 13), 0xd65f03c0)
        recordMethod(name, start, text.count, strings: &strings)
    }

    // Swift passes an indirect receiver in x20. Expand borrowed fields
    // into the private lane order before assigning the two register banks.
    mutating func managedMethod(_ member: WordRecord.Member, signature: Signature, owner: WordRecord, records: [String: WordRecord],
                                name: String, slot: Int, text: inout Bytes, strings: inout Bytes) {
        if owner.scalarFlags != nil {
            let start = text.count
            text.words(0xd10103ff, 0xf9001ffe, 0x910003e8)
            scalarArguments(owner, packed: true, text: &text)
            textRelocations.quads(text.count, ((1 + localCount + slot) << 32) | 283, 0)
            text.words(0x94000000)
            if member.form == .optionalText {
                // Swift represents String?.none with a zero object word.
                text.words(0x394003e9, 0xf94007e0, 0xf9400be1)
                text.words(0x7100013f, 0x9a9f1000, 0x9a9f1021)
            }
            text.words(0xf9401ffe, 0x910103ff, 0xd65f03c0)
            recordMethod(name, start, text.count, strings: &strings)
            return
        }
        if case .nestedText(let type) = member.form, let child = records[type] {
            let start = text.count
            text.words(0xa9bf7bf4, 0xaa0003f4)
            recordArguments(child, spillWords: 0, text: &text)
            textRelocations.quads(text.count, ((1 + localCount + slot) << 32) | 283, 0)
            text.words(0x94000000, 0xa8c17bf4, 0xd65f03c0)
            recordMethod(name, start, text.count, strings: &strings)
            return
        }
        if member.usesStringLayout && !(member.form == .optionalText && owner.embedded != nil) {
            stringMethod(member, owner: owner, records: records, name: name, slot: slot, text: &text, strings: &strings)
            return
        }
        let result: WordRecord?
        let count: Int
        let boolean: Bool
        switch member.form {
        case .testText: result = nil; count = 2; boolean = false
        case .testWrapped: result = nil; count = 4; boolean = false
        case .recordGetter(let type): result = records[type]; count = 0; boolean = false
        case .lookupWrapped(_, _, let type): result = records[type]; count = 2; boolean = false
        case .datedPredicate, .recordQuery, .optionalText: result = nil; count = 0; boolean = false
        case .listGetter, .renderText, .recordInt, .recordDouble, .recordBool, .recordText: result = nil; count = 0; boolean = false
        case .predicate: result = nil; count = 1; boolean = false
        case .applying: result = owner; count = 1; boolean = false
        case .query(let labels, let type):
            result = records[type]; count = labels.count; boolean = type == "Bool"
        default: preconditionFailure()
        }
        let start = text.count
        let input: WordRecord?
        let trailing: Int
        switch member.form {
        case .recordQuery(_, let type, _): input = records[type]; trailing = 2
        case .datedPredicate(_, let type, _): input = records[type]; trailing = 1
        default: input = nil; trailing = 0
        }
        let selfLanes = owner.internalWords + (input?.internalWords ?? 0) + trailing
        let scratch = max(0, selfLanes + count * 3 - 8)
        let arguments = scratch + selfLanes
        let saved = arguments + count * 2 + (input == nil ? 0 : 1)
        let output = saved + 2
        let frame = (output + (result?.internalWords ?? 2) + 2) & ~1
        func store(_ reg: Int, _ index: Int) { text.words(0xf90003e0 | (index << 10) | reg) }
        func load(_ reg: Int, _ index: Int) { text.words(0xf94003e0 | (index << 10) | reg) }
        func call(_ target: Int) {
            textRelocations.quads(text.count, (target << 32) | 283, 0)
            text.words(0x94000000)
        }
        // One shifted page plus nine bits of eight-byte slots.
        precondition(frame < 1024)
        if frame >= 512 { text.words(0xd14007ff) }
        text.words(0xd10003ff | ((frame & 511) << 13))
        store(30, saved)
        store(8, saved + 1)
        if input != nil {
            store(0, arguments)
            if trailing == 1 {
                text.words(0xfd0003e0 | ((arguments - 1) << 10))
            } else {
                store(1, arguments - 2)
                store(2, arguments - 1)
            }
        }
        for i in 0..<(member.readsRecord ? count : count * 2) { store(i, arguments + i) }
        text.words(0xaa1403e0)
        recordShape(owner, register: 1, text: &text)
        text.words(0x910003e2 | (scratch << 13))
        call(external("ftls1_record_borrow", strings: &strings))

        if let input {
            load(0, arguments)
            recordShape(input, register: 1, text: &text)
            text.words(0x910003e2 | ((scratch + owner.internalWords) << 13))
            call(external("ftls1_record_borrow", strings: &strings))
        }
        var gp = 0, fp = 0, stack = 0
        for (i, scalar) in signature.parameters.enumerated() {
            let arg = i - selfLanes
            let presence: Bool
            let source: Int
            if arg < 0 {
                presence = false
                source = scratch + i
            } else if case .testWrapped = member.form {
                presence = arg == 2
                source = arguments + [0, 1, 3, 2, 3][arg]
            } else if case .lookupWrapped = member.form {
                presence = arg == 0
                source = arguments + [1, 0, 1, 2, 3][arg]
            } else {
                presence = !member.readsRecord && arg % 3 == 0
                source = member.readsRecord ? arguments + arg : arguments + (arg / 3) * 2 + (arg % 3 == 1 ? 0 : 1)
            }
            if scalar.floating && fp < 8 {
                text.words(0xfd4003e0 | (source << 10) | fp)
                fp += 1
            } else {
                let inRegister = !scalar.floating && gp < 8
                let reg = inRegister ? gp : 9
                load(reg, source)
                if presence { text.words(0xf100001f | (reg << 5), 0x9a9f07e0 | reg) }
                if inRegister { gp += 1 }
                else { store(reg, stack); stack += 1 }
            }
        }
        if !member.readsRecord { text.words(0x910003e8 | (output << 13)) }
        call(1 + localCount + slot)
        if member.readsRecord {
            // Bool and Swift.String already occupy their result registers.
        } else if let result {
            load(0, saved + 1)
            recordShape(result, register: 1, text: &text)
            text.words(0x910003e2 | (output << 13))
            let helper = member.returnsRecord || result.name == owner.name ? "ftls1_record_finish" : "ftls1_record_finishOptional"
            call(external(helper, strings: &strings))
        } else if boolean {
            // Swift uses the spare byte value 2 for Optional<Bool>.none.
            load(9, output)
            load(0, output + 1)
            text.words(0x7100013f, 0x5280004a, 0x1a8a1000)
        } else {
            load(9, output)
            load(0, output + 1)
            load(1, output + 2)
            text.words(0x7100013f, 0x9a9f1000, 0x9a9f1021)
        }
        load(30, saved)
        text.words(0x910003ff | ((frame & 511) << 13))
        if frame >= 512 { text.words(0x914007ff) }
        text.words(0xd65f03c0)
        recordMethod(name, start, text.count, strings: &strings)
    }

    // Save Swift arguments before calling any runtime helpers. The input
    // area can be reused for the owned return lanes once the arguments
    // have been expanded. Stack arguments use eight-byte Linux slots.
    mutating func recordFactory(_ args: [WordRecord.FactoryParameter], nullable: Bool, signature: Signature, owner: WordRecord,
                                records: [String: WordRecord], name: String, slot: Int,
                                text: inout Bytes, strings: inout Bytes, consumes: Bool = false) throws {
        let start = text.count
        let count = signature.parameters.count
        let scratch = max(0, count - 8)
        let inputs = scratch + count
        let output = inputs + (consumes ? args.count * 3 : 0)
        let saved = output + max(signature.resultCount, args.count * 3)
        let frame = (saved + 3) & ~1
        let error = SourceFile(name: owner.name, source: "").error(0, "unsupported record factory calling convention")
        guard frame <= 510, signature.resultCount == owner.internalWords + (nullable ? 1 : 0) else { throw error }
        func store(_ reg: Int, _ index: Int) { text.words(0xf90003e0 | (index << 10) | reg) }
        func load(_ reg: Int, _ index: Int) { text.words(0xf94003e0 | (index << 10) | reg) }
        func call(_ target: Int) {
            textRelocations.quads(text.count, (target << 32) | 283, 0)
            text.words(0x94000000)
        }
        text.words(0xd10003ff | (frame << 13))
        store(30, saved)
        store(8, saved + 1)
        var incoming = 0
        var widths: [Int] = []
        for arg in args {
            let width: Int
            switch arg.kind {
            case .tag where arg.packedTag: width = 3
            case .text: width = 2
            case .record(let type): width = records[type]?.directTagList == true ? 2 : 1
            default: width = 1
            }
            widths.append(width)
            for _ in 0..<width {
                if incoming < 8 { store(incoming, inputs + incoming) }
                else { load(9, frame + incoming - 8); store(9, inputs + incoming) }
                incoming += 1
            }
        }
        var source = inputs
        var lane = scratch
        for (i, arg) in args.enumerated() {
            let width = widths[i]
            defer { source += width }
            if case .record(let type) = arg.kind, let record = records[type], !record.directTagList {
                load(0, source)
                recordShape(record, register: 1, text: &text)
                text.words(0x910003e2 | (lane << 13))
                call(external(arg.nullable ? "ftls1_record_readChild" : "ftls1_record_borrow", strings: &strings))
                lane += record.internalWords + (arg.nullable ? 1 : 0)
                continue
            }
            if arg.packedTag {
                text.words(0x910003e0 | (source << 13), 0x910003e1 | (lane << 13))
                call(external(arg.nullable ? "ftls1_packed_read" : "ftls1_packed_readRequired", strings: &strings))
                lane += arg.nullable ? 10 : 9
                continue
            }
            if arg.kind == .flag && arg.nullable {
                load(9, source)
                text.words(0x53001d29, 0x7100093f, 0x9a9f07ea)
                store(10, lane)
                store(9, lane + 1)
                lane += 2
                continue
            }
            if arg.nullable {
                load(9, source + width - 1)
                text.words(0xf100013f, 0x9a9f07e9)
                store(9, lane)
                lane += 1
            }
            for word in 0..<width {
                load(9, source + word)
                if word == 0 {
                    switch arg.kind {
                    case .tag, .record: text.words(0x53001d29)
                    case .flag: text.words(0x12000129)
                    default: break
                    }
                }
                store(9, lane)
                lane += 1
            }
        }
        guard lane == inputs else { throw error }
        var gp = 0, fp = 0, stack = 0
        for (i, scalar) in signature.parameters.enumerated() {
            if scalar.floating && fp < 8 {
                text.words(0xfd4003e0 | ((scratch + i) << 10) | fp)
                fp += 1
            } else if !scalar.floating && gp < 8 {
                load(gp, scratch + i)
                gp += 1
            } else {
                load(9, scratch + i)
                store(9, stack)
                stack += 1
            }
        }
        text.words(0x910003e8 | (output << 13))
        call(1 + localCount + slot)
        if consumes {
            source = inputs
            for (arg, width) in zip(args, widths) {
                if arg.kind == .text {
                    load(0, source + 1)
                    call(external("swift_bridgeObjectRelease", strings: &strings))
                } else if arg.packedTag {
                    text.words(0x910003e0 | (source << 13))
                    call(external("ftls1_packed_destroy", strings: &strings))
                }
                source += width
            }
        }
        if owner.directTagList {
            // The private callee writes both lanes through x8. Swift returns
            // the enum tag and the array storage in consecutive registers.
            load(0, inputs)
            load(1, inputs + 1)
        } else {
            load(0, saved + 1)
            recordShape(owner, register: 1, text: &text)
            text.words(0x910003e2 | (output << 13))
            call(external(nullable ? "ftls1_record_finishOptional" : "ftls1_record_finish", strings: &strings))
        }
        load(30, saved)
        text.words(0x910003ff | (frame << 13), 0xd65f03c0)
        recordMethod(name, start, text.count, strings: &strings)
    }

    mutating func recordMember(_ member: WordRecord.Member, name: String, slot: Int, tagList: Bool = false,
                               text: inout Bytes, strings: inout Bytes) {
        let start = text.count
        let symbol = 1 + localCount + slot
        switch member.form {
        case .stringFunction, .integerText, .optionalStringPair: preconditionFailure() // direct Swift calling convention
        case .testText, .testWrapped, .lookupWrapped, .recordGetter, .sliceInit, .listGetter, .textTransform, .optionalTextTransform, .nestedText, .datedPredicate, .renderText, .maybeFactory, .factory, .recordQuery, .recordInt, .recordDouble, .recordBool, .recordText, .predicate, .applying, .query, .staticText, .transform, .indirectText, .directText, .optionalSelf, .selfValue, .optionalText, .parse, .convert, .select: preconditionFailure()
        case .pairInit:
            // Save the consumed argument's owner and preserve the four
            // result registers across its release.
            text.words(0xa9bd7be1)
            textRelocations.quads(text.count, (symbol << 32) | 283, 0)
            text.words(0x94000000, 0xa90107e0, 0xa9020fe2, 0xf94003e0)
            let release = external("swift_bridgeObjectRelease", strings: &strings)
            textRelocations.quads(text.count, (release << 32) | 283, 0)
            text.words(0x94000000, 0xa94107e0, 0xa9420fe2, 0xa8c37bff, 0xd65f03c0)
        case .stringLookup(_, let array):
            // Rotate the borrowed receiver ahead of the String argument.
            text.words(0xaa0003e9, 0xaa0103ea)
            let width = array ? 1 : 4
            for i in 0..<width { text.words(0xaa0003e0 | ((i + 2) << 16) | i) }
            text.words(0xaa0903e0 | width, 0xaa0a03e0 | (width + 1))
            textRelocations.quads(text.count, (symbol << 32) | 282, 0)
            text.words(0x14000000)
        case .textGetter, .textMethod:
            // Swift passes an explicit array first. Move it after the
            // receiver and expand its optional String to three lanes.
            if member.form == .textGetter {
                text.words(0xaa0203e3, 0xaa0103e2, 0x53001c00)
            } else {
                text.words(0xaa0003e4, 0x53001c20) // mov x4,x0 ; uxtb w0,w1
            }
            text.words(0xf100007f, 0x1a9f07e1) // cmp x3,#0 ; cset w1,ne
            textRelocations.quads(text.count, (symbol << 32) | 282, 0)
            text.words(0x14000000)
        case .staticUInt16, .value, .list, .constant, .staticString, .staticStrings, .staticInt64, .staticIntegers, .staticBoolPair:
            // A client compiled against static let can call the addressor
            // directly. Publish stable storage and once-initialize the owned
            // value even when the first access comes from a different DSO.
            let data = Section.caches.rawValue
            parts[data].data.align(8)
            let token = parts[data].data.count
            let bytes = member.form == .staticBoolPair ? 2 :
                member.staticWords.map { $0 * 8 } ?? (member.form == .value || member.form == .staticString ? 16 : 8)
            parts[data].data.zeroes(8 + bytes)
            let property = String(name.dropLast(2)) // ...v
            globals.words(strings.string(property + "pZ"), (Section.caches.index << 16) | 0x311)
            globals.quads(token + 8, bytes)
            let ro = Section.descriptors.rawValue
            parts[ro].data.align(4)
            globals.words(strings.string(property + "pZMV"), (Section.descriptors.index << 16) | 0x311)
            globals.quads(parts[ro].data.count, 4)
            parts[ro].data.words(0)

            address(.caches, token, register: 0, text: &text)
            text.words(0x91002002, 0xa9bf7be2) // add x2,x0,#8 ; stp x2,lr,[sp,#-16]!
            text.words(0x10000081) // adr x1,callback (+16)
            let once = external("swift_once", strings: &strings)
            textRelocations.quads(text.count, (once << 32) | 283, 0)
            text.words(0x94000000, 0xa8c17be0, 0xd65f03c0)
            recordMethod(property + "au", start, text.count, strings: &strings)
            for offset in pendingFallbacks.removeValue(forKey: name) ?? [] {
                parts[ro].relocations.quads(offset, (localCount << 32) | 261, start)
            }

            // swift_once passes its context in x0. Save the destination
            // across the FTLS initializer and transfer the +1 result.
            text.words(0xa9bf7be0)
            textRelocations.quads(text.count, (symbol << 32) | 283, 0)
            // x0...x3 can all contain a direct integer record result.
            text.words(0x94000000, 0xa8c17be9) // ldp x9,lr,[sp],#16
            if member.form == .staticBoolPair {
                packBools(text: &text)
                text.words(0x79000120) // strh w0,[x9]
            }
            for word in 0..<(bytes / 8) { text.words(0xf9000120 | (word << 10) | word) }
            text.words(0xd65f03c0)
            let getter = text.count
            text.words(0xf81f0ffe)
            let delta = UInt32(truncatingIfNeeded: (start - text.count) / 4)
            text.u32(0x94000000 | (delta & 0x03ffffff))
            text.words(0xf84107fe)
            for word in (0..<(bytes / 8)).reversed() { text.words(0xf9400000 | (word << 10) | word) }
            if member.form == .staticBoolPair {
                text.words(0x79400000, 0xd65f03c0) // ldrh w0,[x0] ; ret
            } else if tagList {
                // Retain the array in x1 while preserving the discriminator.
                text.words(0xa9bf7be0, 0xaa0103e0)
                let retain = external("swift_bridgeObjectRetain", strings: &strings)
                textRelocations.quads(text.count, (retain << 32) | 283, 0)
                text.words(0x94000000, 0xaa0003e1, 0xa8c17be0, 0xd65f03c0)
            } else if member.form == .constant || member.staticWords != nil { text.words(0xd65f03c0) }
            else { tailCall(bytes == 8 ? "swift_bridgeObjectRetain" : "ftls1_string_copy", text: &text, strings: &strings) }
            if member.storedLiteral { storedGetters[slot] = firstGlobal + globals.count / 24 }
            recordMethod(name, getter, text.count, strings: &strings)
            // Both entry points take no arguments and return an owned value.
            // Give same-module callers a weak, hidden alias of the getter.
            for alias in defaultAliases[name] ?? [] {
                globals.words(strings.string(alias), 0x00010222)
                globals.quads(getter, text.count - getter)
            }
            return
        case .string:
            // Swift takes the enum argument before the borrowed String receiver.
            text.words(0x53001c09, 0xaa0103e0, 0xaa0203e1, 0x2a0903e2)
            textRelocations.quads(text.count, (symbol << 32) | 282, 0)
            text.words(0x14000000)
        case .pair:
            // FTLS returns (enum, some, low, high). Swift encodes nil as
            // a null String object word in the final lane of the tuple.
            text.words(0xf81f0ffe)
            textRelocations.quads(text.count, (symbol << 32) | 283, 0)
            text.words(0x94000000, 0x7100003f, 0x9a9f1041, 0x9a9f1062) // cmp w1,#0 ; csel x1,x2,xzr,ne ; csel x2,x3,xzr,ne
            text.words(0xf84107fe, 0xd65f03c0)
        }
        recordMethod(name, start, text.count, strings: &strings)
    }

    mutating func enumMember(_ name: String, slot: Int, arguments: Int, optional: Bool,
                             text: inout Bytes, strings: inout Bytes) {
        // Swift passes the byte-sized receiver after the explicit arguments.
        // Internal calls use an Int32 tag in the first argument register.
        let start = text.count
        let symbol = 1 + localCount + slot
        text.words(0x53001c09 | (arguments << 5)) // uxtb w9, wSelf
        for i in (0..<arguments).reversed() {
            text.words(0xaa0003e0 | (i << 16) | (i + 1)) // mov x(i+1), xi
        }
        text.words(0x2a0903e0) // mov w0, w9
        if optional {
            // (some, Int) becomes (Int, nil discriminator).
            text.words(0xf81f0ffe) // str lr, [sp, #-16]!
            textRelocations.quads(text.count, (symbol << 32) | 283, 0)
            text.words(0x94000000, 0xaa0003e9, 0xaa0103e0, 0x52000121)
            text.words(0xf84107fe, 0xd65f03c0) // ldr lr, [sp], #16 ; ret
        } else {
            textRelocations.quads(text.count, (symbol << 32) | 282, 0)
            text.words(0x14000000)
        }
        recordMethod(name, start, text.count, strings: &strings)
    }

    private mutating func recordShape(_ record: WordRecord, register: Int, text: inout Bytes) {
        guard record.usesTable else {
            loadImmediate(record.shape, register: register, text: &text)
            return
        }
        recordTable(record.name, words: record.tableWords, register: register, text: &text)
    }

    // Optional scalar records return the leading flag, aligned payloads,
    // then a register containing the Double? tag and trailing flags.
    // Transfer the tail bytewise so adjacent fields stay intact.
    private func flagChild(_ child: WordRecord.Embedded, offset: Int, store: Bool, text: inout Bytes) {
        let last = child.size / 8
        for reg in 0..<last {
            text.words((store ? 0xf9000280 : 0xf9400280) | ((offset / 8 + reg) << 10) | reg)
        }
        for i in 0..<(child.size % 8) {
            let address = (offset + last * 8 + i) << 10
            let reg = i == 0 ? last : 9
            if store {
                if i > 0 { text.words(0x53007c09 | ((i * 8) << 16) | (last << 5)) }
                text.words(0x39000280 | address | reg)
            } else {
                text.words(0x39400280 | address | reg)
                if i > 0 { text.words(0x2a090000 | ((i * 8) << 10) | (last << 5) | last) }
            }
        }
        text.words(0xd65f03c0)
    }

    // Swift passes the optional String/list aggregate in three or four
    // registers. Stage its words so the runtime handles the spare reference
    // and the ownership of all fields together, including assignment to nil.
    private mutating func directListChild(_ child: WordRecord.Embedded, offset: Int, store: Bool,
                                          text: inout Bytes, strings: inout Bytes) {
        text.words(0xd100c3ff, 0xf90017fe) // sub sp,sp,#48 ; str lr,[sp,#40]
        if store {
            for i in 0..<child.lanes { text.words(0xf90003e0 | (i << 10) | i) }
            text.words(0x91000280 | (offset << 10), 0x910003e1)
        } else {
            // An absent value only initializes the spare reference.
            text.words(0xa9007fff, 0xa9017fff, 0x910003e0, 0x91000281 | (offset << 10))
        }
        childShape(child, storage: true, register: 2, text: &text)
        let helper = external(store ? "ftls1_record_takeAssign" : "ftls1_record_copy", strings: &strings)
        textRelocations.quads(text.count, (helper << 32) | 283, 0)
        text.words(0x94000000)
        if !store {
            for i in 0..<child.lanes { text.words(0xf94003e0 | (i << 10) | i) }
        }
        text.words(0xf94017fe, 0x9100c3ff, 0xd65f03c0)
    }

    private mutating func childShape(_ child: WordRecord.Embedded, storage: Bool, register: Int, text: inout Bytes) {
        guard let table = child.table else {
            loadImmediate(storage ? child.optionalShape : child.shape, register: register, text: &text)
            return
        }
        if storage && child.required != true {
            recordTable(child.type + "?", words: [1, UInt32(child.size), 16, 5, 0] + table,
                        register: register, text: &text)
        } else {
            recordTable(child.type, words: table, register: register, text: &text)
        }
    }

    private mutating func recordTable(_ name: String, words: @autoclosure () -> [UInt32], register: Int, text: inout Bytes) {
        let ro = Section.descriptors.rawValue
        if recordTables[name] == nil {
            parts[ro].data.align(4)
            recordTables[name] = parts[ro].data.count
            for word in words() { parts[ro].data.u32(word) }
        }
        address(.descriptors, recordTables[name]!, register: register, text: &text)
        // mvn xN,xN. The runtime reserves negative values for tables.
        text.words(0xaa2003e0 | (register << 16) | register)
    }

    // Other primaries in the same module can call a hidden generator for
    // each omitted argument. Its ordinal follows the parameter list even
    // when the stored properties are declared in a different order.
    private mutating func managedDefaults(_ record: WordRecord, module: String, initializer: String,
                                          text: inout Bytes, strings: inout Bytes) throws {
        guard let managed = record.managed else { return }
        for (position, field) in record.parameters.enumerated() {
            if let key = record.storedArguments?[field] {
                guard let member = record.members?.first(where: { $0.name == key && $0.storedLiteral }),
                      let getter = SwiftSymbol.recordMember(module: module, owner: record.name, member: member) else {
                    throw SourceFile(name: module, source: "").error(0, "missing static argument getter")
                }
                defaultAliases[getter, default: []].append(SwiftSymbol.initializerDefault(initializer, position: position))
                continue
            }
            guard managed.defaults & (1 << field) != 0 else { continue }
            let start = text.count
            switch record.spelling(field) {
            case "Bool":
                // The argument ordinal names the generator. The declaration
                // order of the fields determines the bit in trueDefaults.
                let enabled = managed.trueDefaults & (1 << field) != 0
                text.words(enabled ? 0x52800020 : 0x52800000, 0xd65f03c0) // mov w0, #flag; ret
            case "[String]":
                // Each printable ASCII literal ends with a zero byte. The
                // byte count distinguishes [] from [""] and ["", ""].
                let ro = Section.descriptors.rawValue
                let offset = parts[ro].data.count
                if let list = record.arrayDefault, list.index == field {
                    for value in list.values { _ = parts[ro].data.string(value) }
                }
                let count = parts[ro].data.count - offset
                if count == 0 { parts[ro].data.zeroes(1) } // keep the pointer inside the section
                address(.descriptors, offset, register: 0, text: &text)
                loadImmediate(count, register: 1, text: &text)
                tailCall("ftls1_strings_literal", text: &text, strings: &strings)
            case "String":
                let value = record.defaultStrings?[field] ?? ""
                let offset = parts[Section.descriptors.rawValue].data.string(value)
                address(.descriptors, offset, register: 0, text: &text)
                loadImmediate(value.utf8.count, register: 1, text: &text)
                // WordRecord only accepts unescaped printable ASCII defaults.
                text.words(0x52800022) // mov w2, #1
                tailCall("$sSS21_builtinStringLiteral17utf8CodeUnitCount7isASCIISSBp_BwBi1_tcfC",
                         text: &text, strings: &strings)
            default: continue
            }
            let symbol = SwiftSymbol.initializerDefault(initializer, position: position)
            globals.words(strings.string(symbol), 0x00010222) // STB_WEAK, STT_FUNC, STV_HIDDEN
            globals.quads(start, text.count - start)
        }
    }

    private func loadImmediate(_ value: Int, register: Int, text: inout Bytes) {
        loadImmediate(Int64(value), register: register, text: &text)
    }

    private func loadImmediate(_ value: Int64, register: Int, text: inout Bytes) {
        text.words(0xd2800000 | (Int(value & 0xffff) << 5) | register)
        for part in 1...3 {
            let bits = Int((value >> (16 * part)) & 0xffff)
            if bits != 0 { text.words(0xf2800000 | (part << 21) | (bits << 5) | register) }
        }
    }

    // Swift passes each optional String as two words, split at x7 if
    // necessary. FTLS uses an explicit presence lane before each payload.
    // Keep the incoming words alive until the borrowed call returns.
    private mutating func extendedInitializer(_ record: WordRecord, symbol: Int, text: inout Bytes,
                                              strings: inout Bytes) {
        let release = external("swift_bridgeObjectRelease", strings: &strings)
        let inputs = record.initializerSpills
        let outputs = inputs + record.initializerInputs
        let saved = outputs + record.internalWords
        let frame = record.initializerFrameWords
        text.words(0xd10003ff | (frame << 13))
        func store(_ reg: Int, _ slot: Int) { text.words(0xf90003e0 | (slot << 10) | reg) }
        func load(_ reg: Int, _ slot: Int) { text.words(0xf94003e0 | (slot << 10) | reg) }
        store(30, saved)
        store(8, saved + 1)
        // A helper expanding an indirect child can clobber d0...d7.
        // Its contents can also shift later arguments to different banks.
        var integer = 0, floating = 0
        for i in record.parameters {
            if record.isDouble(i) && record.optionalDoubleParameter != i {
                text.words(0xfd0003e0 | ((inputs + record.inputSlot(i)) << 10) | floating)
                floating += 1
                continue
            }
            let width = record.isEmbedded(i) && record.embedded?.direct == true
                ? 1 + record.embedded!.lanes : (record.isString(i) || (record.isOptional(i) || record.optionalDoubleParameter == i)) ? 2 : 1
            for word in 0..<width {
                let slot = inputs + record.inputSlot(i) + word
                if integer < 8 { store(integer, slot) }
                else {
                    load(9, frame + integer - 8)
                    store(9, slot)
                }
                integer += 1
            }
        }
        // Expand the borrowed optional payload before loading argument
        // registers. Its temporary lanes can share the result buffer.
        func callHelper(_ name: String) {
            let target = external(name, strings: &strings)
            textRelocations.quads(text.count, (target << 32) | 283, 0)
            text.words(0x94000000)
        }
        var childStart = outputs
        for child in record.children where !child.direct && record.parameters.contains(child.index) {
            load(0, inputs + record.inputSlot(child.index))
            childShape(child, storage: false, register: 1, text: &text)
            text.words(0x910003e2 | (childStart << 13))
            callHelper(child.required == true ? "ftls1_record_borrow" : "ftls1_record_readChild")
            childStart += child.inputWords
        }
        childStart = outputs
        var lane = 0
        func send(_ slot: Int, tag: Bool = false, presence: Bool = false) {
            let reg = lane < 8 ? lane : 9
            load(reg, inputs + slot)
            if presence {
                text.words(0xf100001f | (reg << 5), 0x9a9f07e0 | reg) // cmp #0, cset ne
            } else if tag {
                text.words(0x53001c00 | (reg << 5) | reg)
            }
            if lane >= 8 { store(reg, lane - 8) }
            lane += 1
        }
        var fp = 0
        for i in record.parameters {
            let slot = record.inputSlot(i)
            if record.isDouble(i) && record.optionalDoubleParameter != i {
                text.words(0xfd4003e0 | ((inputs + slot) << 10) | fp)
                fp += 1
                continue
            }
            if let group = record.group(i) {
                // Swift consumes an indirect argument. The private body
                // borrows each String until it has transferred its result.
                load(10, inputs + slot)
                for n in 0..<(2 * group.count) {
                    let reg = lane < 8 ? lane : 9
                    text.words(0xf9400140 | (n << 10) | reg)
                    if lane >= 8 { store(reg, lane - 8) }
                    lane += 1
                }
                continue
            }
            if let child = record.embeddedField(i) {
                if child.direct {
                    let reg = lane < 8 ? lane : 9
                    load(reg, inputs + slot + child.lanes)
                    text.words(0x53000000 | (reg << 5) | reg, 0x52000000 | (reg << 5) | reg)
                    if lane >= 8 { store(reg, lane - 8) }
                    lane += 1
                    for n in 0..<child.lanes { send(slot + n) }
                    continue
                }
                for n in 0..<child.inputWords {
                    if child.floating(n) && fp < 8 {
                        text.words(0xfd4003e0 | ((childStart + n) << 10) | fp)
                        fp += 1
                    } else { send(childStart + n - inputs) }
                }
                childStart += child.inputWords
                continue
            }
            if record.isOptionalTag(i) {
                let reg = lane < 8 ? lane : 9
                text.words(0x394003e0 | ((inputs + slot) << 13) | reg,
                           0x7100001f | (record.nilTag(i) << 10) | (reg << 5),
                           0x1a9f07e0 | reg)
                if lane >= 8 { store(reg, lane - 8) }
                lane += 1
            }
            if record.isOptional(i) || record.optionalDoubleParameter == i {
                let double = record.isOptionalDouble(i) || record.optionalDoubleParameter == i
                if double {
                    text.words(0xfd4003e0 | ((inputs + slot) << 10) | fp)
                    fp += 1
                }
                let reg = lane < 8 ? lane : 9
                load(reg, inputs + slot + 1)
                text.words(0x53000000 | (reg << 5) | reg, 0x52000000 | (reg << 5) | reg)
                if lane >= 8 { store(reg, lane - 8) }
                lane += 1
                if !double { send(slot) }
                continue
            }
            if record.isOptionalList(i) { send(slot, presence: true) }
            if record.isNullableString(i) { send(slot + 1, presence: true) }
            send(slot, tag: record.tagField(i) != nil)
            if record.isString(i) { send(slot + 1) }
        }
        text.words(0x910003e8 | (outputs << 13))
        textRelocations.quads(text.count, (symbol << 32) | 283, 0)
        text.words(0x94000000)
        for child in record.children where !child.direct && record.parameters.contains(child.index) {
            load(0, inputs + record.inputSlot(child.index))
            childShape(child, storage: true, register: 1, text: &text)
            callHelper("ftls1_record_destroy")
        }
        for group in record.stringFields ?? [] {
            load(0, inputs + record.inputSlot(group.index))
            loadImmediate(group.shape, register: 1, text: &text)
            callHelper("ftls1_record_destroy")
        }
        for i in record.parameters.reversed() where record.isString(i) || record.isList(i) {
            load(0, inputs + record.inputSlot(i) + (record.isList(i) ? 0 : 1))
            if record.isNullableString(i) || record.isOptionalList(i) { text.words(0xb4000040) } // cbz x0, skip
            textRelocations.quads(text.count, (release << 32) | 283, 0)
            text.words(0x94000000)
        }
        load(8, saved + 1)
        lane = outputs
        for i in record.fields.indices {
            let slot = record.offset(i) / 8
            if let child = record.embeddedField(i) {
                if child.direct {
                    for n in 0..<child.lanes {
                        load(9, lane + 1 + n)
                        text.words(0xf9000109 | ((slot + n) << 10))
                    }
                    text.words(0x394003eb | (lane << 13), 0x5200016b, 0x3900010b | ((slot + child.lanes) << 13))
                    lane += child.lanes + 1
                    continue
                }
                text.words(0x91000100 | (slot << 13))
                childShape(child, storage: false, register: 1, text: &text)
                text.words(0x910003e2 | (lane << 13))
                callHelper(child.required == true ? "ftls1_record_finish" : "ftls1_record_writeChild")
                load(8, saved + 1)
                lane += child.inputWords
                continue
            }
            if record.isOptionalTag(i) {
                text.words(0x394003eb | (lane << 13), 0x394003e9 | ((lane + 1) << 13),
                           0x7100017f, 0x5280000c | (record.nilTag(i) << 5), 0x1a890189,
                           0x39000109 | (record.offset(i) << 10))
                lane += 2
                continue
            }
            if record.isOptional(i) {
                load(9, lane + 1)
                text.words(0xf9000109 | (slot << 10), 0x394003eb | (lane << 13), 0x5200016b,
                           0x3900010b | ((slot + 1) << 13))
                lane += 2
                continue
            }
            if record.isNullableString(i) || record.isOptionalList(i) {
                text.words(0x394003e9 | (lane << 13), 0x7100013f) // ldrb w9, cmp w9,#0
                lane += 1
            }
            for word in 0..<record.payloadWords(i) {
                if record.isByte(i) {
                    text.words(0x394003e9 | (lane << 13), 0x39000109 | (record.offset(i) << 10))
                } else {
                    load(9, lane)
                    if record.isNullableString(i) || record.isOptionalList(i) { text.words(0x9a9f1129) } // csel x9,x9,xzr,ne
                    text.words(0xf9000109 | ((slot + word) << 10))
                }
                lane += 1
            }
        }
        load(30, saved)
        text.words(0x910003ff | (frame << 13), 0xd65f03c0)
    }

    // Private results use two registers, Swift uses one i16 with each
    // Bool in the low bit of its own byte. Never copy upper argument bits.
    private func packBools(text: inout Bytes) {
        text.words(0x12000000, 0x12000021, 0x2a012000) // and w0,w0,#1 ; and w1,w1,#1 ; orr w0,w0,w1,lsl #8
    }

    // Swift passes initializer arguments separately but coalesces the
    // tag and trailing flags in a receiver. FTLS always takes a presence
    // bit, the payload in d0, and individual general-purpose flag registers.
    private func scalarArguments(_ record: WordRecord, packed: Bool, text: inout Bytes) {
        let payload = record.optional.trailingZeroBitCount
        let tag = payload + 1
        text.words(0x12000000, 0x9e670000 | (payload << 5)) // and w0,w0,#1 ; fmov d0,xPayload
        text.words(0x7200001f | (tag << 5), 0x1a9f17e0 | payload) // tst wTag,#1 ; cset wPresence,eq
        if packed {
            // Read the shared register last into itself.
            for i in (tag..<record.fields.count).reversed() {
                let bit = 8 * (i - payload)
                text.words(0x53000000 | (bit << 16) | (bit << 10) | (tag << 5) | i)
            }
        } else {
            for i in tag..<record.fields.count {
                text.words(0x12000000 | ((i + 1) << 5) | i) // and wI,w(I+1),#1
            }
        }
    }

    // The failable initializer has an extra presence lane before the record.
    private func scalarResult(_ record: WordRecord, first: Int, text: inout Bytes) {
        let payload = record.optional.trailingZeroBitCount
        let tag = payload + 1
        text.words(0x394003e0 | (first << 13))
        if payload == 2 { text.words(0xf94003e1 | ((first + 1) << 10)) }
        text.words(0xf94003e0 | ((first + tag) << 10) | payload)
        text.words(0x394003e0 | ((first + payload) << 13) | tag, 0x52000000 | (tag << 5) | tag)
        for i in tag..<record.fields.count {
            let bit = 8 * (i - payload)
            text.words(0x394003e9 | ((first + i + 1) << 13))
            text.words(0x2a090000 | (bit << 10) | (tag << 5) | tag)
        }
    }

    private mutating func recordInitializer(_ record: WordRecord, symbol: Int, name: String,
                                            text: inout Bytes, strings: inout Bytes) {
        let start = text.count
        if record.scalarFlags != nil {
            // Seven result lanes at most, followed by LR.
            text.words(0xd10103ff, 0xf9001ffe, 0x910003e8)
            scalarArguments(record, packed: false, text: &text)
            textRelocations.quads(text.count, (symbol << 32) | 283, 0)
            text.words(0x94000000)
            scalarResult(record, first: 0, text: &text)
            text.words(0xf9401ffe, 0x910103ff, 0xd65f03c0)
            recordMethod(name, start, text.count, strings: &strings)
            return
        }
        if record.boolPair != nil {
            text.words(0xf81f0ffe, 0x12000000, 0x12000021)
            textRelocations.quads(text.count, (symbol << 32) | 283, 0)
            text.words(0x94000000, 0xf84107fe)
            packBools(text: &text)
            text.words(0xd65f03c0)
            recordMethod(name, start, text.count, strings: &strings)
            return
        }
        if record.directPair {
            // Save the consumed optional's object and LR. Reconstruct the
            // explicit tag before calling the four-lane initializer.
            text.words(0xa9bd7be2, 0x53001c00, 0xaa0203e3, 0xaa0103e2, 0xf100007f, 0x1a9f07e1)
            textRelocations.quads(text.count, (symbol << 32) | 283, 0)
            text.words(0x94000000, 0x7100003f, 0x9a9f1041, 0x9a9f1062)
            text.words(0xf94003e9, 0xb40000e9) // ldr x9,[sp] ; cbz x9,restore
            text.words(0xa90107e0, 0xf90013e2, 0xaa0903e0)
            let release = external("swift_bridgeObjectRelease", strings: &strings)
            textRelocations.quads(text.count, (release << 32) | 283, 0)
            text.words(0x94000000, 0xa94107e0, 0xf94013e2)
            text.words(0xa8c37be9, 0xd65f03c0)
            recordMethod(name, start, text.count, strings: &strings)
            return
        }
        if record.directTagList {
            // Swift consumes x1. Borrow it for the private initializer
            // and release it after the initializer writes its own result.
            text.words(0xa9be7be1, 0x53001c00, 0x910043e8) // stp x1,lr,[sp,#-32]! ; uxtb w0,w0 ; add x8,sp,#16
            textRelocations.quads(text.count, (symbol << 32) | 283, 0)
            text.words(0x94000000, 0xf94003e0)
            let release = external("swift_bridgeObjectRelease", strings: &strings)
            textRelocations.quads(text.count, (release << 32) | 283, 0)
            text.words(0x94000000, 0x394043e0, 0xf9400fe1, 0xa8c27be9, 0xd65f03c0)
            recordMethod(name, start, text.count, strings: &strings)
            return
        }
        if record.extended && !record.directStringLists && !record.directStringListFlag {
            extendedInitializer(record, symbol: symbol, text: &text, strings: &strings)
            recordMethod(name, start, text.count, strings: &strings)
            return
        }
        var register = 0
        if record.managed != nil {
            // The Swift initializer consumes each String and Array. Save
            // each bridge object while the FTLS body borrows it. The body
            // writes its independently owned result to x8. Direct returns
            // need a scratch buffer while the bridge references are released.
            let release = external("swift_bridgeObjectRelease", strings: &strings)
            text.words(0xd10143ff, 0xf90013fe) // reserve 80, save LR at 32
            if !record.indirect { text.words(0x910003e8) } // mov x8, sp
            var count = 0
            for i in record.parameters {
                if record.nested?.index == i {
                    text.words(0x53001c00 | (register << 5) | register) // uxtb wTag, wTag
                } else if record.isBool(i) && !record.isOptionalBool(i) {
                    // Swift passes only bit zero of a standalone i1.
                    text.words(0x12000000 | (register << 5) | register)
                }
                if record.isString(i) {
                    text.words(0xf90003e0 | ((5 + count) << 10) | (register + 1))
                    count += 1
                    register += 1
                } else if record.isList(i) {
                    text.words(0xf90003e0 | ((5 + count) << 10) | register)
                    count += 1
                }
                register += 1
            }
            textRelocations.quads(text.count, (symbol << 32) | 283, 0)
            text.words(0x94000000)
            for slot in (0..<count).reversed() {
                text.words(0xf94003e0 | ((5 + slot) << 10))
                textRelocations.quads(text.count, (release << 32) | 283, 0)
                text.words(0x94000000)
            }
            if !record.indirect { loadDirectResult(record, text: &text) }
            text.words(0xf94013fe, 0x910143ff, 0xd65f03c0)
            recordMethod(name, start, text.count, strings: &strings)
            return
        }
        // Swift passes (payload, isNil), FTLS passes (isPresent, payload).
        for i in record.parameters {
            if record.isOptional(i) {
                text.words(0x7200001f | ((register + 1) << 5)) // tst wTag, #1
                if record.isOptionalDouble(i) {
                    // Swift transports the payload bits in a GP register.
                    // The internal convention uses d0 for the trailing Double.
                    text.words(0x9e670000 | (register << 5)) // fmov d0,xN
                } else {
                    text.words(0xaa0003e0 | (register << 16) | (register + 1))
                }
                text.words(0x1a9f17e0 | register) // cset wPresence, eq
                register += 1
            }
            register += 1
        }
        if record.indirect {
            // A five-word payload needs a full-width scratch slot for the
            // final lane, even if its public representation ends in a byte.
            text.words(0xd10103ff, 0xf9001bfe, 0xf9001fe8, 0x910003e8)
        } else {
            text.words(0xd100c3ff, 0xf90013fe, 0x910003e8)
        }
        textRelocations.quads(text.count, (symbol << 32) | 283, 0)
        text.words(0x94000000)
        for i in record.fields.indices {
            let slot = record.slot(i)
            if record.isOptional(i) {
                text.words(0xf94003e0 | ((slot + 1) << 10) | slot)
                text.words(0x394003e0 | (slot << 13) | (slot + 1))
                text.words(0x52000000 | ((slot + 1) << 5) | (slot + 1)) // eor wTag, wPresence, #1
            } else {
                text.words(0xf94003e0 | (slot << 10) | slot)
            }
        }
        if record.indirect {
            text.words(0xf9401fe8)
            for slot in 0..<record.words {
                let store = slot + 1 == record.words ? 0x39000100 | (slot << 13) : 0xf9000100 | (slot << 10)
                text.words(store | slot)
            }
            text.words(0xf9401bfe, 0x910103ff, 0xd65f03c0)
        } else {
            text.words(0xf94013fe, 0x9100c3ff, 0xd65f03c0)
        }
        recordMethod(name, start, text.count, strings: &strings)
    }

    private mutating func recordWitnesses(_ record: WordRecord, getTag: Int, storeTag: Int, text: inout Bytes,
                                            strings: inout Bytes) -> Int {
        // Linux ARM64 reserves 4096 low object addresses. An optional
        // reference already uses zero, leaving tags 1...4095.
        // A group contributes its first String object word. Swift breaks
        // ties between equally spare fields in declaration order.
        let nullable = record.nullableSpareField
        let reduced = record.directPair || record.hasPayload || nullable != nil
        let required = record.fields.indices.first(where: {
            record.group($0) != nil || record.embeddedField($0)?.required == true || (record.isList($0) && !record.isOptionalList($0)) ||
                (record.isString($0) && !record.isNullableString($0))
        })
        let spare = record.directPair ? 2 : record.hasPayload ? 1 :
            (required ?? nullable).map { field in
                let within = record.embeddedField(field)?.spareOffset ?? (record.isList(field) ? 0 : 8)
                return (record.offset(field) + within) / 8
            }
        return recordWitnesses(size: record.size, managed: record.managed == nil ? nil : record,
                               boolPair: record.boolPair != nil, leadingBool: record.scalarFlags != nil,
                               spare: spare, reduced: reduced, getTag: getTag, storeTag: storeTag,
                               text: &text, strings: &strings)
    }

    private mutating func retainValueBuffer(text: inout Bytes, strings: inout Bytes) {
        // Retain the out-of-line box and return the address past its two-word header.
        let retain = external("swift_retain", strings: &strings)
        text.words(0xf81f0ffe, 0xf9400021, 0xf9000001, 0xaa0103e0)
        textRelocations.quads(text.count, (retain << 32) | 283, 0)
        text.words(0x94000000, 0x91004000, 0xf84107fe, 0xd65f03c0)
    }

    private mutating func recordWitnesses(size: Int, managed: WordRecord? = nil, boolPair: Bool = false,
                                          leadingBool: Bool, spare: Int? = nil, reduced: Bool = false,
                                          getTag: Int, storeTag: Int, text: inout Bytes, strings: inout Bytes) -> Int {
        let bufferCopy = text.count
        if size > 24 {
            retainValueBuffer(text: &text, strings: &strings)
        }
        let copy = text.count
        for field in 0..<(size / 8) {
            text.words(0xf9400022 | (field << 10), 0xf9000002 | (field << 10)) // copy via x2
        }
        for byte in (size & ~7)..<size {
            text.words(0x39400022 | (byte << 10), 0x39000002 | (byte << 10))
        }
        let noop = text.count
        text.words(0xd65f03c0)
        var destroy = noop, initialize = copy, assign = copy, takeAssign = copy
        if let record = managed {
            destroy = text.count
            recordShape(record, register: 1, text: &text)
            tailCall("ftls1_record_destroy", text: &text, strings: &strings)
            initialize = text.count
            recordShape(record, register: 2, text: &text)
            tailCall("ftls1_record_copy", text: &text, strings: &strings)
            assign = text.count
            recordShape(record, register: 2, text: &text)
            tailCall("ftls1_record_assign", text: &text, strings: &strings)
            takeAssign = text.count
            recordShape(record, register: 2, text: &text)
            tailCall("ftls1_record_takeAssign", text: &text, strings: &strings)
        }
        let get = text.count
        text.words(0x10000043)
        textRelocations.quads(text.count, (getTag << 32) | 282, 0)
        text.words(0x14000000)
        if boolPair || leadingBool {
            // The first Bool contributes all 254 extra inhabitants. Its
            // byte alone distinguishes nil, even when byte 1 is undefined.
            text.words(0x39400000, 0x71000400, 0x1a9f8000)
        } else if let spare {
            text.words(0xf9400009 | (spare << 10), 0xf140053f) // ldr x9, [x0,#offset] ; cmp x9,#4096
            if !reduced { text.words(0x11000529) }
            text.words(0x1a9f3120) // csel w0,w9,wzr,lo
        } else { text.words(0x2a1f03e0) }
        text.words(0xd65f03c0)
        let store = text.count
        text.words(0x10000044)
        textRelocations.quads(text.count, (storeTag << 32) | 282, 0)
        text.words(0x14000000)
        if boolPair || leadingBool {
            text.words(0x11000421, 0x39000001) // add w1,w1,#1 ; strb w1,[x0]
        } else if let spare {
            if !reduced { text.words(0x51000421) }
            else { text.words(0x2a0103e1) }
            text.words(0xf9000001 | (spare << 10)) // str x1,[x0,#offset]
        }
        text.words(0xd65f03c0)
        let rw = Section.metadata.rawValue
        let offset = parts[rw].data.count
        // An inline value buffer holds the value itself. Copying that
        // buffer must retain any managed fields just like initializeWithCopy.
        let initializeBuffer = size > 24 ? bufferCopy : initialize
        for function in [initializeBuffer, destroy, initialize, assign, copy, takeAssign, get, store] {
            parts[rw].pointer(to: localCount, offset: function, absolute: true)
        }
        if boolPair {
            parts[rw].data.quads(2, 2)
            parts[rw].data.words(0, 254) // alignment 1, POD, bitwise takable
            return offset
        }
        parts[rw].data.quads(size, (size + 7) & ~7)
        if leadingBool { parts[rw].data.words(size > 24 ? 0x20007 : 7, 254) }
        else if spare != nil { parts[rw].data.words(size > 24 ? 0x2030007 : 0x2010007, reduced ? 4095 : 4096) }
        else { parts[rw].data.words(size > 24 ? 0x20007 : 7, 0) }
        return offset
    }

    private mutating func recordHeader(prefix: String, name leaf: String, parent: String? = nil,
                                       offsets: [Int], witnesses table: Int, hidden: Bool = false,
                                       text: inout Bytes, strings: inout Bytes) -> (Int, Int, Int) {
        let ro = Section.descriptors.rawValue, rw = Section.metadata.rawValue
        let fields = Section.fields.rawValue, refs = Section.typeRefs.rawValue
        let count = offsets.count
        let name = parts[ro].data.string(leaf)
        parts[ro].data.align(4)
        let descriptor = parts[ro].data.count
        let metadata = parts[rw].data.count + 16
        let accessor = firstGlobal + globals.count / 24
        recordMethod(prefix + "Ma", text.count, text.count + 16, hidden: hidden, strings: &strings)
        address(.metadata, metadata, register: 0, text: &text)
        text.words(0xaa1f03e1, 0xd65f03c0)
        globals.words(strings.string(prefix + "Mn"), (Section.descriptors.index << 16) | (hidden ? 0x211 : 0x311))
        globals.quads(descriptor, 28)
        globals.words(strings.string(prefix + "N"), (Section.metadata.index << 16) | (hidden ? 0x211 : 0x311))
        globals.quads(metadata, 16 + 4 * count)

        parts[ro].data.words(0x51) // unique struct
        if let stem = parent {
            let symbol = external(stem + "Mn", strings: &strings)
            parts[ro].pointer(to: symbol)
        } else { parts[ro].data.u32(UInt32(truncatingIfNeeded: -descriptor - 4)) }
        parts[ro].data.u32(UInt32(truncatingIfNeeded: name - descriptor - 8))
        parts[ro].pointer(to: accessor)
        let fieldOffset = parts[fields].data.count
        parts[ro].pointer(to: Section.fields.symbol, offset: fieldOffset)
        parts[ro].data.words(count, 2) // field offset vector starts two words into the metadata
        parts[rw].data.quads(0)
        parts[rw].pointer(to: Section.metadata.symbol, offset: table, absolute: true)
        parts[rw].data.quads(0x200)
        parts[rw].pointer(to: Section.descriptors.symbol, offset: descriptor, absolute: true)
        for offset in offsets { parts[rw].data.words(offset) }
        parts[rw].data.align(8)
        parts[Section.registrations.rawValue].pointer(to: Section.descriptors.symbol, offset: descriptor)

        parts[refs].data.align(2)
        let typeRef = parts[refs].data.count
        parts[refs].data.data.append(1)
        parts[refs].pointer(to: Section.descriptors.symbol, offset: descriptor)
        parts[refs].data.zeroes(1)
        return (descriptor, metadata, typeRef)
    }

    private mutating func emit(_ entry: DescribedEntry, getTag: Int, storeTag: Int,
                               text: inout Bytes, strings: inout Bytes) {
        let owner = entry.shape
        let ro = Section.descriptors.rawValue, fields = Section.fields.rawValue, refs = Section.typeRefs.rawValue
        let table = recordWitnesses(size: owner.words * 8, leadingBool: true, getTag: getTag,
                                    storeTag: storeTag, text: &text, strings: &strings)
        let (descriptor, _, typeRef) = recordHeader(prefix: owner.prefix, name: owner.name,
                                                   offsets: owner.fields.map { $0.word * 8 },
                                                   witnesses: table, hidden: true, text: &text, strings: &strings)
        parts[fields].pointer(to: Section.typeRefs.symbol, offset: typeRef)
        parts[fields].data.words(0, 12 << 16, owner.fields.count)
        for field in owner.fields {
            parts[refs].data.align(2)
            let type = parts[refs].data.string(field.typeRef)
            let label = parts[ro].data.string(field.name)
            parts[fields].data.words(0)
            parts[fields].pointer(to: Section.typeRefs.symbol, offset: type)
            parts[fields].pointer(to: Section.descriptors.symbol, offset: label)
            let start = text.count
            // The concrete getter receives its indirect self in x20.
            if field.word == 0 { text.words(0x39400280) } // ldrb w0,[x20]
            else {
                for i in 0..<field.width { text.words(0xf9400280 | ((field.word + i) << 10) | i) }
            }
            text.words(0xd65f03c0)
            recordMethod(field.getter, start, text.count, hidden: true, strings: &strings)
            computedProperty(field.getter, hidden: true, strings: &strings)
        }

        func store(_ reg: Int, _ index: Int) { text.words(0xf90003e0 | (index << 10) | reg) }
        func load(_ reg: Int, _ index: Int) { text.words(0xf94003e0 | (index << 10) | reg) }
        func call(_ target: Int) {
            textRelocations.quads(text.count, (target << 32) | 283, 0)
            text.words(0x94000000)
        }

        // Swift gives the failable initializer ownership of Array arguments
        // and a result buffer in x8. The private entry borrows those arguments
        // and writes an explicit presence flag followed by the payload words.
        let setup = text.count
        let arguments = owner.words + 1
        let saved = arguments + owner.consumed.count
        let frame = (saved + 3) & ~1
        text.words(0xd10003ff | (frame << 13))
        store(30, saved)
        store(8, saved + 1)
        for (i, word) in owner.consumed.enumerated() { store(word, arguments + i) }
        for (i, type) in owner.inputs.enumerated() where type == .bool {
            text.words(0x12000000 | (i << 5) | i) // and wi,wi,#1
        }
        text.words(0x910003e8) // mov x8,sp
        call(1 + localCount + entry.initializer)
        for i in owner.consumed.indices {
            load(0, arguments + i)
            call(external("ftls1_strings_release", strings: &strings))
        }
        load(8, saved + 1)
        // Swift stores nil in the first spare Bool value (2). Padding in
        // a live Bool is undefined, so read and write its first byte only.
        text.words(0x394003e9, 0x394023ea, 0x5280004b) // presence, Bool, nil
        text.words(0x7100013f, 0x1a8b114a, 0x3900010a) // cmp, csel ne, strb
        for i in 1..<owner.words {
            load(9, i + 1)
            text.words(0xf9000109 | (i << 10))
        }
        load(30, saved)
        text.words(0x910003ff | (frame << 13), 0xd65f03c0)
        recordMethod(owner.initializer, setup, text.count, hidden: true, strings: &strings)

        // The concrete getter and protocol witness both borrow a pointer
        // in x20. Expand the fields for the private implementation, including
        // words past x7, and transfer its owned String to the caller.
        let getter = text.count
        let scratch = max(0, owner.words - 8)
        let link = scratch + (entry.indirectString ? 2 : 0)
        let size = (link + 2) & ~1
        text.words(0xd10003ff | (size << 13))
        store(30, link)
        text.words(0x39400280)
        for i in 1..<owner.words {
            text.words(0xf9400280 | (i << 10) | (i < 8 ? i : 9))
            if i >= 8 { store(9, i - 8) }
        }
        if entry.indirectString { text.words(0x910003e8 | (scratch << 13)) }
        call(1 + localCount + entry.getter)
        if entry.indirectString {
            load(0, scratch)
            load(1, scratch + 1)
        }
        load(30, link)
        text.words(0x910003ff | (size << 13), 0xd65f03c0)
        recordMethod(owner.description, getter, text.count, hidden: true, strings: &strings)
        computedProperty(owner.description, hidden: true, strings: &strings)
        conformance("s23CustomStringConvertible", prefix: owner.prefix, descriptor: descriptor, requirements: [
            Witness("s23CustomStringConvertibleP11descriptionSSvgTq", function: getter),
        ], strings: &strings)
    }

    private mutating func emit(_ record: WordRecord, module: String, getTag: Int, storeTag: Int,
                               identityGetter: IdentityGetter?, descriptionGetter: Int?, text: inout Bytes, strings: inout Bytes) throws {
        guard let prefix = SwiftSymbol.recordContext(module: module, name: record.name, enumParent: record.enumParent == true) else {
            throw SourceFile(name: module, source: "").error(0, "cannot encode struct name")
        }
        let ro = Section.descriptors.rawValue
        let refs = Section.typeRefs.rawValue
        let fields = Section.fields.rawValue
        // A table needs a relocation. Let a split consumer obtain its
        // address from the same object that owns the metadata.
        if record.usesTable {
            let start = text.count
            recordShape(record, register: 0, text: &text)
            text.words(0xd65f03c0)
            recordMethod(prefix + "Ma_ftlsShape", start, text.count, strings: &strings)
        }
        let count = record.fields.count
        let table = recordWitnesses(record, getTag: getTag, storeTag: storeTag, text: &text, strings: &strings)
        let parent = record.parentName.flatMap {
            record.enumParent == true ? SwiftSymbol.enumContext(module: module, name: $0) : SwiftSymbol.recordContext(module: module, name: $0)
        }
        let (descriptor, metadata, typeRef) = recordHeader(prefix: prefix, name: record.leafName, parent: parent,
                                                           offsets: record.fields.indices.map { record.offset($0) },
                                                           witnesses: table, text: &text, strings: &strings)
        let intRef = parts[refs].data.string("Si")
        parts[refs].data.align(2)
        let optionalRef = parts[refs].data.string("SiSg")
        parts[refs].data.align(2)
        let stringRef = parts[refs].data.string("SS")
        parts[refs].data.align(2)
        let boolRef = parts[refs].data.string("Sb")
        parts[refs].data.align(2)
        let int64Ref = parts[refs].data.string("s5Int64V")
        parts[refs].data.align(2)
        let doubleRef = parts[refs].data.string("SdSg")
        parts[fields].pointer(to: Section.typeRefs.symbol, offset: typeRef)
        parts[fields].data.words(0, 12 << 16, count)
        var rawGetter: Int?
        var idGetter = identityGetter?.offset, descriptionGetter = descriptionGetter
        for (i, field) in record.fields.enumerated() {
            guard let base = SwiftSymbol.recordContext(module: module, name: record.name, member: field, enumParent: record.enumParent == true) else {
                throw SourceFile(name: module, source: "").error(0, "unsupported stored property symbol")
            }
            let writable = record.isMutable(i)
            let optional = record.isOptional(i)
            let string = record.isString(i)
            let byte = record.isByte(i)
            let member: String
            let ref: Int
            if let group = record.group(i) {
                guard let symbol = SwiftSymbol.wrappedField(module: module, record: record.name, field: field, type: group.type),
                      let type = SwiftSymbol.recordContext(module: module, name: group.type) else {
                    throw SourceFile(name: module, source: "").error(0, "unsupported aggregate field symbol")
                }
                member = symbol
                parts[refs].data.align(2)
                ref = parts[refs].data.string(String(type.dropFirst(2)))
            } else if let child = record.embeddedField(i) {
                guard let symbol = SwiftSymbol.wrappedField(module: module, record: record.name, field: field,
                                                            type: child.type, origin: child.definingModule),
                      let type = SwiftSymbol.recordContext(module: child.definingModule ?? module, name: child.type) else {
                    throw SourceFile(name: module, source: "").error(0, "unsupported optional record symbol")
                }
                let suffix = child.required == true ? "" : "Sg"
                member = symbol + suffix
                parts[refs].data.align(2)
                ref = parts[refs].data.string(String(type.dropFirst(2)) + suffix)
            } else if let wrapper = record.wrapper, wrapper.index == i {
                guard let symbol = SwiftSymbol.wrappedField(module: module, record: record.name, field: field,
                                                            type: wrapper.type),
                      let type = SwiftSymbol.recordContext(module: module, name: wrapper.type) else {
                    throw SourceFile(name: module, source: "").error(0, "unsupported wrapper property symbol")
                }
                let suffix = record.isNullableString(i) ? "Sg" : ""
                member = symbol + suffix
                parts[refs].data.align(2)
                ref = parts[refs].data.string(String(type.dropFirst(2)) + suffix)
            } else if let list = record.arrayField(i) {
                parts[refs].data.align(2)
                let suffix = record.isOptionalList(i) ? "Sg" : ""
                if list.element == "String" {
                    let code = list.dictionary == true ? "SDyS2SG" : "SaySSG"
                    member = base + code + suffix
                    ref = parts[refs].data.string(code + suffix)
                } else {
                    guard let symbol = SwiftSymbol.listField(module: module, record: record.name, field: field,
                                                             element: list.element, enumeration: list.enumeration == true, arrayValues: list.arrayValues),
                          let element = list.enumeration == true ? SwiftSymbol.enumContext(module: module, name: list.element)
                                                               : SwiftSymbol.recordContext(module: module, name: list.element) else {
                        throw SourceFile(name: module, source: "").error(0, "unsupported list property symbol")
                    }
                    member = symbol + suffix
                    let array = "Say" + element.dropFirst(2) + "G"
                    ref = parts[refs].data.string((list.arrayValues ? "SDySS" + array + "G" : String(array)) + suffix)
                }
            } else if let child = record.tagField(i), child.external == true {
                guard let symbol = SwiftSymbol.wrappedField(module: module, record: record.name, field: field,
                                                            type: child.name, enumeration: true, origin: child.definingModule),
                      let type = SwiftSymbol.enumContext(module: child.definingModule ?? module, name: child.name) else {
                    throw SourceFile(name: module, source: "").error(0, "unsupported enum field symbol")
                }
                let suffix = record.isOptionalTag(i) ? "Sg" : ""
                member = symbol + suffix
                parts[refs].data.align(2)
                ref = parts[refs].data.string(String(type.dropFirst(2)) + suffix)
            } else if let child = record.tagField(i) {
                guard let symbol = SwiftSymbol.nestedField(module: module, record: record.name,
                                                            field: field, child: child.name) else {
                    throw SourceFile(name: module, source: "").error(0, "unsupported nested property symbol")
                }
                member = symbol + (record.isOptionalTag(i) ? "Sg" : "")
                parts[refs].data.align(2)
                ref = parts[refs].data.count
                parts[refs].data.data.append(1)
                nestedFields[record.name + "." + child.name, default: (descriptor, [])].references.append(ref + 1)
                parts[refs].data.zeroes(4)
                _ = parts[refs].data.string(record.isOptionalTag(i) ? "Sg" : "")
            } else if record.isOptionalBool(i) {
                member = base + "SbSg"
                parts[refs].data.align(2)
                ref = parts[refs].data.string("SbSg")
            } else if record.isNullableString(i) {
                member = base + "SSSg"
                parts[refs].data.align(2)
                ref = parts[refs].data.string("SSSg")
            } else if record.isUInt64(i) {
                member = base + "s6UInt64V"
                parts[refs].data.align(2)
                ref = parts[refs].data.string("s6UInt64V")
            } else if record.isInt64(i) {
                member = base + (optional ? "s5Int64VSg" : "s5Int64V")
                if optional {
                    parts[refs].data.align(2)
                    ref = parts[refs].data.string("s5Int64VSg")
                } else { ref = int64Ref }
            } else if record.isDate(i) {
                let spelling = "20FoundationEssentials4DateV" + (optional ? "Sg" : "")
                member = base + spelling
                parts[refs].data.align(2)
                ref = parts[refs].data.string(spelling)
            } else if record.isDouble(i) {
                member = base + "Sd"
                parts[refs].data.align(2)
                ref = parts[refs].data.string("Sd")
            } else if record.isOptionalDouble(i) {
                member = base + "SdSg"
                ref = doubleRef
            } else {
                member = base + (string ? "SS" : byte ? "Sb" : optional ? "SiSg" : "Si")
                ref = string ? stringRef : byte ? boolRef : optional ? optionalRef : intRef
            }
            let offset = record.offset(i)
            let slot = offset / 8
            let label = parts[ro].data.string(field)
            parts[fields].data.words(writable ? 2 : 0)
            parts[fields].pointer(to: Section.typeRefs.symbol, offset: ref)
            parts[fields].pointer(to: Section.descriptors.symbol, offset: label)
            let get = text.count
            if record.tagField(i)?.payload != nil {
                text.words(0x91000280 | (offset << 10))
                tailCall("ftls1_packed_get", text: &text, strings: &strings)
            } else if let group = record.group(i) {
                text.words(0xaa0803e0, 0x91000281 | (offset << 10))
                loadImmediate(group.shape, register: 2, text: &text)
                tailCall("ftls1_record_copy", text: &text, strings: &strings)
            } else if let child = record.embeddedField(i), child.directLists == true {
                directListChild(child, offset: offset, store: false, text: &text, strings: &strings)
            } else if let child = record.embeddedField(i), child.flagSpare {
                flagChild(child, offset: offset, store: false, text: &text)
            } else if record.embeddedField(i)?.tagList == true {
                // Optional tag/array pairs use a null array word for nil.
                text.words(0x39400280 | (offset << 10), 0xf9400281 | ((slot + 1) << 10))
                text.words(0xb40000c1, 0xa9bf7be0, 0xaa0103e0) // cbz x1,done
                let retain = external("swift_bridgeObjectRetain", strings: &strings)
                textRelocations.quads(text.count, (retain << 32) | 283, 0)
                text.words(0x94000000, 0xaa0003e1, 0xa8c17be0, 0xd65f03c0)
            } else if let child = record.embeddedField(i), child.direct {
                for n in 0..<child.lanes { text.words(0xf9400280 | ((slot + n) << 10) | n) }
                text.words(0x39400280 | ((slot + child.lanes) << 13) | child.lanes, 0xd65f03c0)
            } else if let child = record.embeddedField(i) {
                text.words(0xaa0803e0, 0x91000281 | (offset << 10))
                childShape(child, storage: true, register: 2, text: &text)
                tailCall("ftls1_record_copy", text: &text, strings: &strings)
            } else if !record.indirect && record.isList(i) {
                if slot != 0 { text.words(0xaa0003e0 | (slot << 16)) }
                tailCall("swift_bridgeObjectRetain", text: &text, strings: &strings)
            } else if record.isList(i) {
                text.words(0xf9400280 | (slot << 10))
                if record.isOptionalList(i) { text.words(0xb4000040) }
                tailCall("swift_bridgeObjectRetain", text: &text, strings: &strings)
                if record.isOptionalList(i) { text.words(0xd65f03c0) }
            } else if record.isDouble(i) {
                text.words(0xfd400280 | (slot << 10), 0xd65f03c0)
            } else if record.directPair && record.isNullableString(i) {
                text.words(0xaa0103e0, 0xaa0203e1, 0xb4000041) // mov x0,x1 ; mov x1,x2 ; cbz x1,done
                tailCall("ftls1_string_copy", text: &text, strings: &strings)
                text.words(0xd65f03c0)
            } else if record.isNullableString(i) {
                text.words(0x91000280 | (slot << 13))
                tailCall("ftls1_record_getOptionalString", text: &text, strings: &strings)
            } else if string {
                if record.indirect {
                    if slot < 64 { text.words(0xa9400680 | (slot << 15)) }
                    else { text.words(0xf9400280 | (slot << 10), 0xf9400281 | ((slot + 1) << 10)) }
                } else if slot > 0 {
                    text.words(0xaa0003e0 | (slot << 16), 0xaa0003e1 | ((slot + 1) << 16))
                }
                tailCall("ftls1_string_copy", text: &text, strings: &strings)
            } else if byte && (record.boolPair != nil || record.scalarFlags != nil) {
                let bit = (offset % 8) * 8
                text.words(0x53000000 | (bit << 16) | (bit << 10) | (slot << 5), 0xd65f03c0)
            } else if byte && !record.indirect {
                text.words(0x53001c00 | (slot << 5), 0xd65f03c0)
            } else if byte {
                text.words(0x39400280 | (offset << 10), 0xd65f03c0)
            } else if record.indirect {
                text.words(0xf9400280 | (slot << 10))
                if optional { text.words(0x39400281 | ((slot + 1) << 13)) }
                text.words(0xd65f03c0)
            } else {
                text.words(0xaa0003e0 | (slot << 16))
                if optional { text.words(0x53001c01 | ((slot + 1) << 5)) } // uxtb w1, wTag
                text.words(0xd65f03c0)
            }
            computedProperty(member + "vg", strings: &strings)
            if record.rawString == true && field == "rawValue" { rawGetter = get }
            if record.customDescription == true && field == "description" { descriptionGetter = get }
            if record.identity == .stored && field == "id" { idGetter = get }
            recordMethod(member + "vg", get, text.count, strings: &strings)
            if writable {
                let set = text.count
                if record.tagField(i)?.payload != nil {
                    text.words(0x91000283 | (offset << 10))
                    tailCall("ftls1_packed_set", text: &text, strings: &strings)
                } else if let group = record.group(i) {
                    text.words(0xaa0003e1, 0x91000280 | (offset << 10))
                    loadImmediate(group.shape, register: 2, text: &text)
                    tailCall("ftls1_record_takeAssign", text: &text, strings: &strings)
                } else if let child = record.embeddedField(i), child.directLists == true {
                    directListChild(child, offset: offset, store: true, text: &text, strings: &strings)
                } else if let child = record.embeddedField(i), child.flagSpare {
                    flagChild(child, offset: offset, store: true, text: &text)
                } else if record.embeddedField(i)?.tagList == true {
                    text.words(0xf9400289 | ((slot + 1) << 10), 0x39000280 | (offset << 10))
                    text.words(0xf9000281 | ((slot + 1) << 10), 0xaa0903e0, 0xb4000040)
                    tailCall("swift_bridgeObjectRelease", text: &text, strings: &strings)
                    text.words(0xd65f03c0)
                } else if let child = record.embeddedField(i), child.direct {
                    for n in 0..<child.lanes { text.words(0xf9000280 | ((slot + n) << 10) | n) }
                    text.words(0x39000280 | ((slot + child.lanes) << 13) | child.lanes, 0xd65f03c0)
                } else if let child = record.embeddedField(i) {
                    text.words(0xaa0003e1, 0x91000280 | (offset << 10))
                    childShape(child, storage: true, register: 2, text: &text)
                    tailCall("ftls1_record_takeAssign", text: &text, strings: &strings)
                } else if record.isList(i) {
                    // Exchange the owned array buffer, then consume the old reference.
                    text.words(0xf9400289 | (slot << 10), 0xf9000280 | (slot << 10), 0xaa0903e0)
                    if record.isOptionalList(i) { text.words(0xb4000040) }
                    tailCall("swift_bridgeObjectRelease", text: &text, strings: &strings)
                    if record.isOptionalList(i) { text.words(0xd65f03c0) }
                } else if record.isDouble(i) {
                    text.words(0xfd000280 | (slot << 10), 0xd65f03c0)
                } else if string {
                    text.words(0x91000282 | (slot << 13)) // add x2,x20,#offset
                    let setter = record.isNullableString(i) ? "ftls1_record_setOptionalString" : "ftls1_record_setString"
                    tailCall(setter, text: &text, strings: &strings)
                } else if byte {
                    if record.isBool(i) && !record.isOptionalBool(i) { text.words(0x12000000) } // and w0,w0,#1
                    text.words(0x39000280 | (offset << 10), 0xd65f03c0)
                } else {
                    text.words(0xf9000280 | (slot << 10))
                    if optional { text.words(0x39000281 | ((slot + 1) << 13)) }
                    text.words(0xd65f03c0)
                }
                recordMethod(member + "vs", set, text.count, strings: &strings)
                let modify = text.count
                // Yield (&resume, &self.field) for in-place mutation.
                text.words(0x91000281 | (offset << 10), 0x10000040, 0xd65f03c0, 0xd65f03c0)
                recordMethod(member + "vM", modify, text.count - 4, strings: &strings)
            }
        }

        if let flag = record.presenceFlag {
            let member = SwiftSymbol.recordContext(module: module, name: record.name, member: flag.name)! + "Sb"
            let offset = record.offset(flag.index)
            let get = text.count
            // Compare the stored discriminator with true.
            text.words(0x39400280 | (offset << 10), 0x7100041f, 0x1a9f17e0, 0xd65f03c0)
            computedProperty(member + "vg", strings: &strings)
            recordMethod(member + "vg", get, text.count, strings: &strings)
            let set = text.count
            // 2 - newValue maps true to true (1) and false to nil (2).
            text.words(0x12000000, 0x52800049, 0x4b000120, 0x39000280 | (offset << 10), 0xd65f03c0)
            recordMethod(member + "vs", set, text.count, strings: &strings)
        }
        parts[ro].data.align(4)
        let keys = parts[ro].data.count
        var cursor = 4 * (1 + count * 5)
        parts[ro].data.words(count)
        var localTags: [(offset: Int, values: [String])] = []
        for entry in record.coding {
            var flags = record.offset(entry.index) << 8 // offset in bytes above the flag byte
            if record.isOptionalList(entry.index) || record.isOptional(entry.index) || record.isNullableString(entry.index) || record.isOptionalTag(entry.index) { flags |= 1 }
            if entry.key == nil { flags |= 2 }
            if entry.decodeDefault { flags |= 4 }
            if let fallback = entry.fallback { flags |= 4 | (fallback << 24) }
            // Optional read policies share the default tag byte. The
            // field kind disambiguates scalar and enum fallback values.
            switch entry.read {
            case .skip: flags |= 1 << 24
            case .tolerate: flags |= 2 << 24
            case .trueOnly: flags |= 3 << 24
            case .scalar where record.spelling(entry.index) == "Int": flags |= 1 << 24
            default: break
            }
            if entry.value == nil { flags |= 8 }
            if record.isString(entry.index) { flags |= 16 }
            if record.isBool(entry.index) { flags |= 32 }
            if record.isDouble(entry.index) || record.isOptionalDouble(entry.index) { flags |= 128 }
            if record.isInt64(entry.index) { flags |= 192 }
            let start = cursor
            cursor += entry.key?.utf8.count ?? 0
            let group = record.group(entry.index)
            let child = record.embeddedField(entry.index)
            if let key = entry.storedFallback {
                guard let member = record.members?.first(where: { $0.name == key && $0.storedLiteral }),
                      let getter = SwiftSymbol.recordMember(module: module, owner: record.name, member: member)
                else { throw SourceFile(name: module, source: "").error(0, "missing static decoding default") }
                // Tag 255 is outside the literal fallback range for String and
                // [String]. Keep word three zero for the String element type.
                if record.isList(entry.index) { flags |= 48 }
                parts[ro].data.words(flags | 4 | (255 << 24), start, cursor, 0)
                pendingFallbacks[getter, default: []].append(parts[ro].data.count)
                parts[ro].data.words(0)
            } else if record.isDate(entry.index) {
                // Indirect metadata reference for the external Foundation type.
                // Use its coding witness so encoder date strategies still apply.
                let slot = cell("$s20FoundationEssentials4DateVN", strings: &strings)
                parts[ro].data.words(flags | 32, start, cursor)
                parts[ro].pointer(to: Section.metadata.symbol, offset: slot)
                parts[ro].data.words(0)
            } else if let name = group?.type ?? child?.type,
                      let type = SwiftSymbol.recordContext(module: child?.definingModule ?? module, name: name) {
                let required = group != nil || child?.required == true
                parts[ro].data.words(flags | (required ? 0x60 : 0x61), start, cursor)
                // A split object may be linked independently of the defining
                // record. Keep the relative reference local to this image.
                let slot = cell(type + "N", strings: &strings)
                parts[ro].pointer(to: Section.metadata.symbol, offset: slot)
                parts[ro].data.words(1)
            } else if let wrapper = record.wrapper, wrapper.index == entry.index,
               let type = SwiftSymbol.recordContext(module: module, name: wrapper.type) {
                parts[ro].data.words(flags, start, cursor)
                indirectFieldType(type, strings: &strings)
                parts[ro].data.words(1) // generic coding through the wrapper's witness
            } else if let list = record.arrayField(entry.index) {
                parts[ro].data.words(flags | (list.dictionary == true ? 0x70 : 48), start, cursor)
                if list.element == "String" { parts[ro].data.words(0) }
                else if let name = list.enumeration == true ? SwiftSymbol.enumContext(module: module, name: list.element)
                                                            : SwiftSymbol.recordContext(module: module, name: list.element) {
                    indirectFieldType(name, strings: &strings)
                } else { throw SourceFile(name: module, source: "").error(0, "invalid list element") }
                parts[ro].data.words(0)
            } else if let nested = record.tagField(entry.index) {
                if nested.external == true && record.hasCoders {
                    guard let type = SwiftSymbol.enumContext(module: module, name: nested.name) else {
                        throw SourceFile(name: module, source: "").error(0, "invalid enum element")
                    }
                    // A zero case count selects witness-based coding, so a
                    // custom decoder also runs inside a synthesized record.
                    parts[ro].data.words(flags | 64, start, cursor)
                    indirectFieldType(type, strings: &strings)
                    parts[ro].data.words(0)
                } else {
                    localTags.append((parts[ro].data.count + 12, nested.values))
                    parts[ro].data.words(flags | 64, start, cursor, 0, nested.values.count)
                }
            } else {
                parts[ro].data.words(flags, start, cursor)
                parts[ro].data.quads(entry.value ?? 0)
            }
        }
        for entry in record.coding {
            if let key = entry.key { parts[ro].data.data += key.utf8 }
        }
        for tag in localTags {
            let start = try rawStrings(tag.values, module: module)
            withUnsafeBytes(of: UInt32(start - keys).littleEndian) {
                parts[ro].data.data.replaceSubrange(tag.offset..<(tag.offset + 4), with: $0)
            }
        }
        recordProtocols(record, module: module, prefix: prefix, descriptor: descriptor, value: metadata,
                        keys: keys, text: &text, strings: &strings)
        if let rawGetter {
            association("RawValue", protocolName: "$sSY", typeRef: typeRef, target: stringRef)
            // The nonfailable initializer satisfies the generic failable
            // requirement. A String has the same layout as .some(String).
            let initialize = text.count
            text.words(0xa9400400, 0xa9000500, 0xd65f03c0)
            let getter = text.count
            text.words(0xa9400680) // ldp x0,x1,[x20]
            indirectResult(rawGetter, store: 0xa9000500, text: &text)
            conformance("SY", prefix: prefix, descriptor: descriptor, requirements: [
                Witness("8RawValueSYTl", reference: stringRef),
                Witness("SY8rawValuexSg03RawB0Qz_tcfCTq", function: initialize),
                Witness("SY8rawValue03RawB0QzvgTq", function: getter),
            ], strings: &strings)
        }
        if record.errorConformance == true {
            try errorConformance(module: module, owner: record.name, prefix: prefix, descriptor: descriptor,
                                 text: &text, strings: &strings)
        }
        if record.customDescription == true {
            guard let descriptionGetter else {
                throw SourceFile(name: module, source: "").error(0, "missing public String description getter")
            }
            // A single String record is passed directly to its concrete getter.
            // Load the borrowed value from generic self and return the owned String.
            let witness = text.count
            text.words(0xa9400680) // ldp x0,x1,[x20]
            let delta = UInt32(truncatingIfNeeded: (descriptionGetter - text.count) / 4)
            text.u32(0x14000000 | (delta & 0x03ffffff))
            conformance("s23CustomStringConvertible", prefix: prefix, descriptor: descriptor, requirements: [
                Witness("s23CustomStringConvertibleP11descriptionSSvgTq", function: witness),
            ], strings: &strings)
        }
        if record.identity != nil {
            guard let idGetter else {
                throw SourceFile(name: module, source: "").error(0, "missing public String id getter")
            }
            var concreteGetter = idGetter
            if record.identity == .computed,
               let symbol = SwiftSymbol.recordContext(module: module, name: record.name, member: "id") {
                if record.embedded != nil, let identityGetter {
                    // Expand the whole borrowed receiver, including nested
                    // fields, just as for any other computed String property.
                    concreteGetter = text.count
                    managedMethod(.init(recordText: "id"), signature: identityGetter.signature,
                                  owner: record, records: [:], name: symbol + "SSvg",
                                  slot: identityGetter.slot, text: &text, strings: &strings)
                } else if record.indirect {
                    concreteGetter = text.count
                    let frame = (max(0, record.internalWords - 8) + 2) & ~1
                    text.words(0xd10003ff | (frame << 13), 0xf90003fe | ((frame - 1) << 10))
                    recordArguments(record, spillWords: frame - 1, text: &text)
                    let delta = UInt32(truncatingIfNeeded: (idGetter - text.count) / 4)
                    text.u32(0x94000000 | (delta & 0x03ffffff))
                    text.words(0xf94003fe | ((frame - 1) << 10), 0x910003ff | (frame << 13), 0xd65f03c0)
                    recordMethod(symbol + "SSvg", concreteGetter, text.count, strings: &strings)
                }
                computedProperty(symbol + "SSvg", strings: &strings)
            }
            association("ID", protocolName: "$ss12IdentifiableP", typeRef: typeRef, target: stringRef)
            let hashable = accessorRef(text.count)
            // The associated-type witness accessor receives String metadata in x0.
            text.words(0xaa0003e1)
            let slot = cell("$sSSSHsMc", strings: &strings)
            address(.metadata, slot, register: 0, text: &text)
            text.words(0xf9400000, 0xaa1f03e2)
            tailCall("swift_getWitnessTable", text: &text, strings: &strings)

            // Generic self arrives by address in x20. Direct concrete
            // getters receive a register per word, without tail padding.
            let witness = text.count
            if !record.indirect {
                for slot in 0..<record.words {
                    if slot + 1 == record.words && record.size % 8 == 1 {
                        text.words(0x39400280 | (slot << 13) | slot)
                    } else {
                        text.words(0xf9400280 | (slot << 10) | slot)
                    }
                }
            }
            indirectResult(concreteGetter, store: 0xa9000500, text: &text)
            conformance("s12Identifiable", prefix: prefix, descriptor: descriptor, requirements: [
                Witness("s12IdentifiableP2IDAB_SHTn", reference: hashable),
                Witness("2IDs12IdentifiablePTl", reference: stringRef),
                Witness("s12IdentifiableP2id2IDQzvgTq", function: witness),
            ], strings: &strings)
        }
    }

    private func loadDirectResult(_ record: WordRecord, text: inout Bytes) {
        for i in record.fields.indices {
            let slot = record.slot(i)
            if record.isByte(i) { text.words(0x394003e0 | (slot << 13) | slot) }
            else { text.words(0xf94003e0 | (slot << 10) | slot) }
            if record.isOptional(i) { text.words(0x394003e0 | ((slot + 1) << 13) | (slot + 1)) }
            if record.isString(i) { text.words(0xf94003e0 | ((slot + 1) << 10) | (slot + 1)) }
        }
    }

    // Direct methods take up to four word arguments. Spill them to a
    // contiguous buffer for the same runtime operation as the indirect
    // witness. x20 (self) and the throwing convention's x21 stay intact.
    private mutating func wordCall(_ target: String, first: Int, record: WordRecord, keys: Int? = nil,
                                    result: Bool = false, text: inout Bytes, strings: inout Bytes) {
        let count = record.words
        if record.indirect {
            // Large concrete results arrive indirectly in x8, and methods
            // receive the address of self in x20 just like their witnesses.
            if result { text.words(0xaa0803e1) }
            else { text.words(0xaa1403e0 | first) }
            if let keys { address(.descriptors, keys, register: first + 1, text: &text) }
            else { recordShape(record, register: first + 1, text: &text) }
            tailCall(target, text: &text, strings: &strings)
            return
        }
        text.words(0xd100c3ff, 0xf90013fe) // sub sp, sp, #48 ; str lr, [sp, #32]
        if !result {
            for i in 0..<count { text.words(0xf90003e0 | (i << 10) | (i + first)) }
        }
        text.words(0x910003e0 | first) // add xN, sp, #0
        if let keys { address(.descriptors, keys, register: first + 1, text: &text) }
        else { recordShape(record, register: first + 1, text: &text) }
        let symbol = external(target, strings: &strings)
        textRelocations.quads(text.count, (symbol << 32) | 283, 0)
        text.words(0x94000000)
        if result {
            // Skip loads of uninitialized results on the throwing path.
            text.words(0xb5000015 | ((count + 1) << 5)) // cbnz x21, restore
            loadDirectResult(record, text: &text)
        }
        text.words(0xf94013fe, 0x9100c3ff, 0xd65f03c0)
    }

    private mutating func recordProtocols(_ record: WordRecord, module: String, prefix: String, descriptor: Int, value: Int,
                                          keys: Int, text: inout Bytes, strings: inout Bytes) {
        let count = record.scalarFlags == nil ? record.words : (record.size + 7) / 8
        let selfType = record.parentName == nil ? "AC" : "AE"
        if record.hasCoders {
            let decoder: String
            if record.rawString == true { decoder = "ftls1_record_decodeString" }
            else if record.coding.contains(where: { $0.storedFallback != nil }) { decoder = "ftls1_record_decodeStored" }
            else { decoder = "ftls1_record_decode" }
            let encoder = record.rawString == true ? "ftls1_record_encodeString" : "ftls1_record_encode"
            let initStart = text.count
            wordCall(decoder, first: 1, record: record, keys: keys, result: true, text: &text, strings: &strings)
            recordMethod(prefix + "4from" + selfType + "s7Decoder_p_tKcfC", initStart, text.count, strings: &strings)
            let encodeStart = text.count
            wordCall(encoder, first: 1, record: record, keys: keys, text: &text, strings: &strings)
            recordMethod(prefix + "6encode2toys7Encoder_p_tKF", encodeStart, text.count, strings: &strings)

            let decode = text.count
            text.words(0xaa0803e1) // mov x1, x8
            address(.descriptors, keys, register: 2, text: &text)
            tailCall(decoder, text: &text, strings: &strings)
            let encode = text.count
            text.words(0xaa1403e1) // mov x1, x20
            address(.descriptors, keys, register: 2, text: &text)
            tailCall(encoder, text: &text, strings: &strings)
            conformance("Se", prefix: prefix, descriptor: descriptor, requirements: [
                Witness("Se4fromxs7Decoder_p_tKcfCTq", function: decode)
            ], strings: &strings)
            conformance("SE", prefix: prefix, descriptor: descriptor, requirements: [
                Witness("SE6encode2toys7Encoder_p_tKFTq", function: encode)
            ], strings: &strings)
        }

        guard record.equatable else { return }
        let compare = text.count
        let numeric = (record.numeric?.doubles ?? 0) != 0
        let payload = record.tags.compactMap(\.payload).first.flatMap { SwiftSymbol.enumContext(module: module, name: $0) }
        let needsKeys = record.list != nil || record.embedded != nil
        let equalityName: String
        if payload != nil {
            equalityName = needsKeys ? "ftls1_record_equalPackedWithKeys" : "ftls1_record_equalPacked"
        } else {
            equalityName = needsKeys ? "ftls1_record_equalLists" : numeric ? "ftls1_record_numericEqual" : "ftls1_record_equal"
        }
        let equal: Int
        if record.indirect {
            recordShape(record, register: 2, text: &text)
            if let payload {
                let offset = cell(payload + "N", strings: &strings)
                address(.metadata, offset, register: 3, text: &text)
                text.words(0xf9400063)
            }
            if needsKeys { address(.descriptors, keys, register: payload == nil ? 3 : 4, text: &text) }
            tailCall(equalityName, text: &text, strings: &strings)
            equal = text.count
            recordShape(record, register: 2, text: &text)
            if let payload {
                let offset = cell(payload + "N", strings: &strings)
                address(.metadata, offset, register: 3, text: &text)
                text.words(0xf9400063)
            }
            if needsKeys { address(.descriptors, keys, register: payload == nil ? 3 : 4, text: &text) }
            tailCall(equalityName, text: &text, strings: &strings)
        } else if record.boolPair != nil {
            // Concrete operands arrive packed. Witness operands are
            // addresses, potentially unaligned, with only two live bytes.
            text.words(0x4a010009, 0x5280202a, 0x6a0a013f, 0x1a9f17e0, 0xd65f03c0)
            equal = text.count
            text.words(0x79400000, 0x79400021)
            text.u32(0x14000000 | (UInt32(truncatingIfNeeded: (compare - text.count) / 4) & 0x03ffffff))
        } else if record.optional != 0 || record.managed != nil {
            // Never compare the unspecified payload of nil or alignment
            // padding. Reconstitute both values for the field-wise helper.
            text.words(0xd10143ff, 0xf90023fe) // reserve 80, save LR at 64
            if record.scalarFlags != nil {
                // Only bit zero of a standalone i1 argument is defined.
                text.words(0x12000000, 0x12000000 | (count << 5) | count)
            } else if record.managed != nil {
                for i in record.fields.indices where record.isBool(i) && !record.isOptionalBool(i) {
                    let slot = record.slot(i)
                    for register in [slot, slot + count] {
                        text.words(0x12000000 | (register << 5) | register)
                    }
                }
            }
            for i in 0..<count {
                text.words(0xf90003e0 | (i << 10) | i, 0xf90013e0 | (i << 10) | (count + i))
            }
            text.words(0x910003e0, 0x910083e1)
            recordShape(record, register: 2, text: &text)
            if record.list != nil { address(.descriptors, keys, register: 3, text: &text) }
            let helper = external(equalityName, strings: &strings)
            textRelocations.quads(text.count, (helper << 32) | 283, 0)
            text.words(0x94000000, 0xf94023fe, 0x910143ff, 0xd65f03c0)
            equal = text.count
            recordShape(record, register: 2, text: &text)
            if record.list != nil { address(.descriptors, keys, register: 3, text: &text) }
            tailCall(equalityName, text: &text, strings: &strings)
        } else {
            for i in 0..<count {
                let destination = i == 0 ? 9 : 11
                text.words(0xca000000 | ((i + count) << 16) | (i << 5) | destination) // eor
                if i > 0 { text.words(0xaa0b0129) } // orr x9, x9, x11
            }
            text.words(0xf100013f, 0x1a9f17e0, 0xd65f03c0) // cmp x9, #0 ; cset w0, eq
            equal = text.count
            text.words(0xaa0003e9, 0xaa0103ea) // save lhs/rhs addresses in x9/x10
            for i in 0..<count {
                text.words(0xf9400120 | (i << 10) | i, 0xf9400140 | (i << 10) | (count + i))
            }
            text.u32(0x14000000 | (UInt32(truncatingIfNeeded: (compare - text.count) / 4) & 0x03ffffff))
        }
        // A serialized Swift module refers to the derived equality symbol.
        // Importing a textual declaration of == can use the operator symbol.
        let suffix = "ySb" + selfType + "_" + selfType + "tFZ"
        recordMethod(prefix + "23__derived_struct_equals" + suffix, compare, equal, strings: &strings)
        recordMethod(prefix + "2eeoi" + suffix, compare, equal, strings: &strings)
        let equality = conformance("SQ", prefix: prefix, descriptor: descriptor, requirements: [
            Witness("SQ2eeoiySbx_xtFZTq", function: equal)
        ], strings: &strings)
        guard record.hashable else { return }
        let hashStart = text.count
        let hashKeys = record.stringFields == nil && record.embedded == nil && record.optionalBooleans == nil && record.list == nil && record.nested == nil && record.numeric == nil && record.realMask == nil && record.optionalRealMask == nil ? nil : keys
        let combineName = hashKeys == nil ? "ftls1_record_hash" : "ftls1_record_keyedHash"
        let hashName = hashKeys == nil ? "ftls1_record_hashValue" : "ftls1_record_keyedHashValue"
        wordCall(combineName, first: 1, record: record, keys: hashKeys, text: &text, strings: &strings)
        recordMethod(prefix + "4hash4intoys6HasherVz_tF", hashStart, text.count, strings: &strings)
        let hashValueStart = text.count
        wordCall(hashName, first: 0, record: record, keys: hashKeys, text: &text, strings: &strings)
        recordMethod(prefix + "9hashValueSivg", hashValueStart, text.count, strings: &strings)
        computedProperty(prefix + "9hashValueSivg", strings: &strings)
        let base = accessorRef(text.count)
        address(.descriptors, equality, register: 0, text: &text)
        address(.metadata, value, register: 1, text: &text)
        text.words(0xaa1f03e2)
        tailCall("swift_getWitnessTable", text: &text, strings: &strings)
        let hash = text.count
        text.words(0xaa1403e0)
        if let hashKeys { address(.descriptors, hashKeys, register: 1, text: &text) }
        else { recordShape(record, register: 1, text: &text) }
        tailCall(hashName, text: &text, strings: &strings)
        let combine = text.count
        text.words(0xaa1403e1)
        if let hashKeys { address(.descriptors, hashKeys, register: 2, text: &text) }
        else { recordShape(record, register: 2, text: &text) }
        tailCall(combineName, text: &text, strings: &strings)
        emitHashWitnesses(prefix: prefix, descriptor: descriptor, base: base, hash: hash, combine: combine,
                          text: &text, strings: &strings)
    }

    private mutating func emitHashWitnesses(prefix: String, descriptor: Int, base: Int, hash: Int, combine: Int,
                                           text: inout Bytes, strings: inout Bytes) {
        let seeded = text.count
        tailCall("$sSHsE13_rawHashValue4seedS2i_tF", text: &text, strings: &strings)
        conformance("SH", prefix: prefix, descriptor: descriptor, requirements: [
            Witness("SHSQTb", reference: base),
            Witness("SH9hashValueSivgTq", function: hash),
            Witness("SH4hash4intoys6HasherVz_tFTq", function: combine),
            Witness("SH13_rawHashValue4seedS2i_tFTq", function: seeded),
        ], strings: &strings)
    }
}
#endif

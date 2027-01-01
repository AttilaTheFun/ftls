import FTLSCore

struct TupleElement: Hashable, Sendable {
    let label: String?
    let type: ValueType
}

/// Nominal equality is independent of the machine representation. In
/// particular, two structs with identical fields remain distinct types.
enum ValueType: Hashable, Sendable {
    case scalar(Scalar)
    case string
    case array(ArrayElement)
    indirect case inlineArray(ValueType)
    case collection(String, keyed: Bool)
    case vector(Int, Scalar)
    case tuple([TupleElement])
    case record(String)
    case object(String)
    case recordCallback(String)
    indirect case optional(ValueType)

    static let void = Self.scalar(.void)
    static let date = Self.record("FoundationEssentials.Date")
    static let splitParts = Self.record("$SplitParts")
    static let stringSet = Self.record("$StringSet")
    static let substring = Self.record("$Substring")
    static let allowedCharacters = Self.record("$AlphanumericSet")
    // Contiguous slices of one String preserve Character boundaries.
    // Append or concatenation would need separate storage. For example,
    // an "e" and a combining acute accent could fuse into one Character.
    static let characterArray = Self.record("$Characters")
    static let characterSlice = Self.record("$CharacterSlice")
    static let borrowedError = Self.record("$BorrowedError")
    var characters: Bool { self == .characterArray || self == .characterSlice }
    static let byteIterator = Self.record("$ByteIterator")
    static let character = Self.record("$Character")
    static let stringRange = Self.record("$StringRange")
    static let stringIndex = Self.record("String.Index")
    static let bool = Self.scalar(.bool)

    static func nativeCollection(_ spelling: String) -> Self? {
        if spelling == "[String:String]" { return .collection("String", keyed: true) }
        return ArrayElement(rawValue: spelling).map(Self.array)
    }

    var name: String {
        switch self {
        case .string: "String"
        case .array(let element): element.rawValue
        case .inlineArray(let element): "[\(element.name)]"
        case .collection(let name, let keyed): keyed ? "[String:\(name)]" : "[\(name)]"
        case .scalar(let type): type.spelling
        case .tuple(let parts): "(" + parts.map { ($0.label.map { $0 + ":" } ?? "") + $0.type.name }.joined(separator: ",") + ")"
        case .record(let name), .object(let name): name
        case .recordCallback(let name): "((\(name)) -> Void)"
        case .vector(let count, let type): "SIMD\(count)<\(type.spelling)>"
        case .optional(let value): value.name + "?"
        }
    }

    var element: Scalar? {
        switch self {
        case .scalar(let s), .vector(_, let s): s
        default: nil
        }
    }

    var payload: ValueType {
        if case .optional(let value) = self { return value }
        return self
    }
}

struct Field: Sendable {
    let name: String
    let type: ValueType
    let first: Int
    let mutable: Bool
    var restriction: FileTree.Restriction?
    enum Default: Sendable { case absent, scalar(Scalar, UInt64) }
    var memberDefault: Default?

    func takesArgument(_ label: String?) -> Bool {
        name == label && (mutable || memberDefault == nil)
    }
}

struct Layout: Sendable {
    var fields: [Field] = []
    var payloadGroups: [(field: Field, tags: [Int])] = []
    var managed = false
    var lanes: [Scalar] = []
    var defaults: [(field: Field, node: NodeID)] = []
    var memberwise: Bool
    var equatable: Bool
}

struct Parameter: Sendable {
    let label: String
    let type: ValueType
    let defaultValue: NodeID?
}

extension ProtocolDecl {
    /// Entry zero holds the conformance descriptor. Writable callback
    /// properties also occupy setter and modify entries.
    func witnessSlot(_ ordinal: Int) -> Int? {
        guard requirements.indices.contains(ordinal), ordinal < 4095 else { return nil }
        let slot = 1 + ordinal + 2 * requirements.prefix(ordinal).count { $0.callbackProperty?.settable == true }
        return slot < 4096 ? slot : nil
    }
}

struct Callable: Sendable {
    struct Installer: Sendable {
        struct Write: Sendable {
            let setter: Int
            let indirect: Bool
        }
        let declaration: ActorInstaller
        let symbol: String
        let writes: [Write]
    }
    /// The regular value checker owns the synchronous work through
    /// 'argument'. The Swift async entry forwards the borrowed prefix.
    struct AsyncForward: Sendable {
        let requirement: Int
        let slot: Int
        let prefixWords: Int
        let argument: NodeID
    }
    /// Keep the protocol and method signatures out of the common case.
    final class StringExtension: Sendable {
        let decl: ProtocolDecl
        let method: ProtocolDecl.Requirement

        init(_ decl: ProtocolDecl, _ method: ProtocolDecl.Requirement) {
            self.decl = decl
            self.method = method
        }
    }

    let tree: FileTree
    let function: Function
    let owner: ValueType?
    let parameters: [Parameter]
    let result: ValueType
    var borrowedGetter: (slot: Int, layout: BorrowedLayout)?
    var forward: WitnessForward?
    var stringExtension: StringExtension?
    var errorRequirement: Int?
    var asyncForward: AsyncForward?
    var installer: Installer?
    // An internal Swift String method can be called by another primary.
    // Its receiver follows the ordinary arguments in Swift's value ABI.
    var directStringMethod = false
    var importedPredicate: ImportedPredicate?
    var synchronousThrows: Bool { function.isThrowing && !function.isAsync && !initializer }

    var receiver: ValueType? {
        switch function.kind {
        case .method, .mutatingMethod, .getter, .subscriptGetter, .deinitializer, .finalMethod: owner
        default: nil
        }
    }
    var mutates: Bool { function.kind == .mutatingMethod }
    var initializer: Bool { function.kind == .initializer }
}

/// Builds a fixed lane layout before checking any bodies. Lanes are the unit
/// of storage in locals and in the private multi-result convention. There
/// are no interior pointers. Managed fields own standard Swift values.
struct ValueIndex: Sendable {
    struct ClassEntry: Sendable {
        let module: String
        let item: RootClass
        let local: Bool
        let metadata: Int
        let allocate: Int
        struct Field: Sendable {
            let type: String
            let getter: Int
            let setter: Int?
        }
        let fields: [String: Field]
        let instances: [String: Int]
    }
    private(set) var classes: [String: ClassEntry] = [:]
    private(set) var retainObject = 0
    private(set) var releaseObject = 0
    private(set) var willThrow = 0
    private(set) var metadataOperations: Range<Int> = 0..<0
    private var borrowedSetters: [String: Int] = [:]
    private var classImports: [String: Set<String>] = [:]
    let target: Target
    private var types: [String: ValueType] = [:]
    // File-local names never enter the module-wide type namespace.
    private var fileTypes: [String: [String: String]] = [:]
    private(set) var integerInitializers: [String: Int] = [:]
    private(set) var wordRecords: [String: WordRecord] = [:]
    private(set) var describedRecords: [String: DescribedPOD] = [:]
    struct TextForward {
        let source: String
        let item: ModuleInterface.Export
        let target: String
        let getter: Int
    }
    private(set) var textForwards: [TextForward] = []
    private var stockImports: Set<String> = []
    private(set) var pairEnums: [String: EnumDescriptor.PairCase] = [:]
    private(set) var stringCases: [String: EnumDescriptor.StringCases] = [:]
    private(set) var records: [String: (FileTree, Record)] = [:]
    private var aliases: [String: (FileTree, NodeID)] = [:]
    private var operators: Set<String> = []
    // Labels belong to tags, even when payloads share a storage lane.
    private(set) var payloadLabels: [ValueType: [String?]] = [:]
    private var payloadDefinitions: [String: (FileTree, NodeID)] = [:]
    private(set) var nativeUnions: [String: (layout: UnionLayout, accessor: Int)] = [:]
    // These declarations have two ABI words. Keep them out of the three-
    // word member and projection lowering used by multi-payload enums.
    private(set) var stringErrors: [String: UnionLayout] = [:]
    private(set) var enumAccessors: [String: Int] = [:]
    private(set) var enumRead = 0
    private(set) var listReaders: [String: Int] = [:]
    private(set) var arrayMapAccess: Int?
    private(set) var stringMapAccess: Int?
    private(set) var shapeAccessors: [String: Int] = [:]
    private(set) var listAccessors: [String: Int] = [:]
    private(set) var nativeOperations: [CellOperation: Int] = [:]
    private(set) var payloadBits = 0
    private(set) var dateInitializer: Int?
    private(set) var dateInterval: Int?
    private(set) var payloadDouble = 0
    private(set) var payloads: [ValueType: [Field?]] = [:]
    private(set) var cases: [ValueType: [String]] = [:]
    private var storedElements = Set<String>()
    private var customCaseOwners: Set<String> = []
    private(set) var caseIterableEnums: Set<ValueType> = []
    private(set) var stringRawValues: [ValueType: [String]] = [:]
    private(set) var layouts: [ValueType: Layout] = [:]
    private(set) var snapshot: SnapshotPlan?
    private(set) var sharedPlan: [UInt8]?
    private(set) var imports: [ImportedFunction] = []
    private(set) var wasmImportSlots: [Int] = []
    private(set) var functions: [Callable] = []
    private(set) var overloads: [String: [Int]] = [:]

    let checking: Configuration.TypeChecking
    private var compatible: Bool { checking == .compatible }
    let runtime: Bool
    let standalone: Bool
    static let arrayCapacity = 32
    var integer: Scalar { target == .wasm ? .int : .nativeInt }
    // Foundation's String extensions are visible through a sibling
    // source's import. Unqualified Foundation names remain file-scoped.
    let hasFoundationExtensions: Bool

    init(_ trees: [FileTree], target: Target, module: NativeModule?, checking: Configuration.TypeChecking,
         wasmImports: WasmImports? = nil, viewText: [BundleTextModule] = []) throws {
        standalone = module == nil
        runtime = module?.runtime == true
        hasFoundationExtensions = trees.contains(where: \.importsFoundation)
        self.checking = checking
        self.target = target
        if let live = trees.first?.liveView, live.snapshot {
            // Child input records use the normal memberwise field layout.
            // String arguments are bound to literal text at composition time.
            if !live.helpers.isEmpty { types["String"] = .string }
            types["CGFloat"] = .scalar(.f64)
        }
        if runtime {
            types["String"] = .string
            // Internal UTF-8 offset, never interchangeable with an Int or
            // exported as a Swift standard-library index.
            types["String.Index"] = .stringIndex
            let offset = Field(name: "$offset", type: .scalar(.nativeInt), first: 0, mutable: false)
            layouts[.stringIndex] = Layout(fields: [offset], lanes: [.nativeInt], memberwise: false, equatable: true)
            // Materialize local slices and single graphemes as owned
            // strings. Neither representation crosses the public ABI.
            let storage = Field(name: "$text", type: .string, first: 0, mutable: false)
            // The only set base supported here is alphanumerics. Store the
            // string of additional characters using ordinary managed slots.
            layouts[.allowedCharacters] = Layout(fields: [storage], managed: true, lanes: [.u64, .u64],
                                                  memberwise: false, equatable: false)
            let bytes = Field(name: "$bytes", type: .array(.byte), first: 0, mutable: false)
            let cursor = Field(name: "$cursor", type: .scalar(.nativeInt), first: 1, mutable: false)
            layouts[.byteIterator] = Layout(fields: [bytes, cursor], managed: true, lanes: [.nativeUInt, .nativeInt],
                                             memberwise: false, equatable: false)
            layouts[.characterArray] = Layout(fields: [storage], managed: true, lanes: [.u64, .u64],
                                               memberwise: false, equatable: true)
            layouts[.character] = Layout(fields: [storage], managed: true, lanes: [.u64, .u64],
                                         memberwise: false, equatable: true)
            // Materialized bytes start at zero, but Substring indices
            // remain relative to the original String.
            let origin = Field(name: "$origin", type: .scalar(.nativeInt), first: 2, mutable: false)
            layouts[.substring] = Layout(fields: [storage, origin], managed: true, lanes: [.u64, .u64, .nativeInt],
                                         memberwise: false, equatable: true)
            // ArraySlice<Character> stores an Int origin in Characters.
            // A Substring's origin instead measures UTF-8 bytes.
            layouts[.characterSlice] = layouts[.substring]
            // A Swift.Error argument is one borrowed box. This private
            // representation cannot be returned or stored in public fields.
            layouts[.borrowedError] = Layout(lanes: [.nativeUInt], memberwise: false, equatable: false)
            // Only inferred local values can name this type. The word is an
            // owned Swift Set, never interchangeable with its source array.
            layouts[.stringSet] = Layout(managed: true, lanes: [.nativeUInt], memberwise: false, equatable: true)
            layouts[.splitParts] = Layout(fields: [
                Field(name: "$parts", type: .array(.string), first: 0, mutable: false),
                Field(name: "$offsets", type: .array(.int), first: 1, mutable: false)
            ], managed: true, lanes: [.nativeUInt, .nativeUInt], memberwise: false, equatable: false)
            layouts[.stringRange] = Layout(fields: [
                Field(name: "lowerBound", type: .stringIndex, first: 0, mutable: false),
                Field(name: "upperBound", type: .stringIndex, first: 1, mutable: false)
            ], lanes: [.nativeInt, .nativeInt], memberwise: false, equatable: false)
            for function in StringOperation.allCases {
                imports.append(ImportedFunction(string: function))
            }
            for element in ArrayElement.allCases {
                types[element.rawValue] = .array(element)
            }
            for (element, operation) in ArrayOperation.entries {
                imports.append(ImportedFunction(array: element, operation))
            }
            for operation in CellOperation.allCases { imports.append(ImportedFunction(cell: operation)) }
            for operation in IntegerOperation.allCases { imports.append(ImportedFunction(integer: operation)) }
        }
        let wrappers = Set(trees.flatMap(\.singleStringCoders))
        var externalTags: [String: WordRecord.Nested] = [:]
        if runtime, target == .arm64(.linux), module?.enumBodies == false {
            if trees.contains(where: \.mentionsStringDictionary) ||
                module?.dependencies.contains(where: { $0.exports.contains(where: \.usesStringDictionary) }) == true {
                types["[String:String]"] = .collection("String", keyed: true)
            }
            for tree in trees {
                for (id, raw) in tree.stringRawValues {
                    let name = tree.text(id)
                    guard isIdentifier(name), tree.publicNominals.contains(name),
                          let bases = tree.inheritances.first(where: { tree.text($0) == name }) else { continue }
                    externalTags[name] = .init(index: 0, name: name, cases: tree.children(id).map(tree.text),
                                               values: raw, sendable: tree.children(bases).map(tree.text).contains("Sendable"))
                }
            }
        }
        for tree in trees {
            for fn in tree.functions where fn.kind == .typeGetter && tree.storedGetterOffsets.contains(fn.offset) &&
                fn.result.hasPrefix("[") && fn.result.hasSuffix("]") {
                storedElements.insert(String(fn.result.dropFirst().dropLast()))
            }
        }
        // Discover independent layouts before resolving optional child
        // records, regardless of the order of source files.
        if let module, runtime, target == .arm64(.linux), !module.enumBodies {
            for tree in trees {
                for record in tree.records {
                    if let type = WordRecord.candidate(record, in: tree, module: module.name, wrappers: wrappers, enums: externalTags) {
                        wordRecords[record.name] = type
                    }
                }
            }
        }
        for owner in wordRecords.values {
            for tag in owner.tags where tag.external != true && tag.plain != true && tag.codable != false {
                externalTags[owner.name + "." + tag.name] = tag
            }
        }
        // A nested enum retains the declaring module even though the
        // use site spells only Parent.Kind. Import visibility is per file.
        let visible = try Self.recordImports(trees, module: module, local: externalTags)
        // Resolve nested records to a fixed point before validating any
        // custom decoders. The source order need not follow dependencies.
        if let module, runtime, target == .arm64(.linux), !module.enumBodies {
            var changed = true
            while changed {
                changed = false
                for tree in trees {
                    for record in tree.records where wordRecords[record.name] == nil {
                        if let type = WordRecord.candidate(record, in: tree, module: module.name, wrappers: wrappers,
                                                           enums: visible[tree.file.name]?.tags ?? externalTags,
                                                           children: wordRecords, imported: visible[tree.file.name]?.records ?? [:]) {
                            wordRecords[record.name] = type
                            changed = true
                        }
                    }
                }
            }
        }
        var errorEnums = Set<String>()
        for (fileIndex, tree) in trees.enumerated() {
            if runtime, target == .arm64(.linux), module?.enumBodies == false {
                for fn in tree.functions where fn.kind == .typeGetter && fn.name == "allCases" &&
                    fn.isPublic && tree.publicNominals.contains(fn.owner) && fn.result == "[" + fn.owner + "]" {
                    customCaseOwners.insert(fn.owner)
                }
            }
            for name in tree.privateNominals.sorted() {
                guard isIdentifier(name), Scalar.resolve(name, target) == nil,
                      !tree.records.contains(where: { $0.name.hasPrefix(name + ".") }),
                      !tree.enumerations.contains(where: { tree.text($0).hasPrefix(name + ".") }),
                      !tree.functions.contains(where: { $0.owner == name && $0.isPublic }) else {
                    throw tree.file.error(0, "unsupported file-scoped type '\(name)'")
                }
                // Keep nominal identities distinct even when two files reuse a name.
                fileTypes[tree.file.name, default: [:]][name] = "$file\(fileIndex)_\(name)"
            }
            if let property = tree.staticProperties.first {
                throw tree.file.error(property.offset, "lazy static property initialization is unsupported")
            }
            for record in tree.records where tree.keyedDefaultsByOwner[record.name] != nil {
                guard wordRecords[record.name]?.hasCoders == true else {
                    throw tree.file.error(record.offset, "keyed initializer requires a supported Codable record")
                }
            }
            let rawEnums = Set(tree.stringRawValues.keys.filter { id in
                runtime && target == .arm64(.linux) && module?.enumBodies == false
                    && (isIdentifier(tree.text(id)) || isNestedFieldType(tree.text(id))) && (2...256).contains(tree.children(id).count)
            }.map(tree.text))
            for inheritance in tree.inheritances {
                if tree.children(inheritance).contains(where: { tree.text($0) == "CodingKey" }) {
                    let owner = String(tree.text(inheritance).dropLast(".CodingKeys".count))
                    guard wordRecords[owner] != nil, tree.records.contains(where: { $0.name == owner }) else {
                        throw tree.file.error(Int(tree[inheritance].offset), "CodingKeys requires a supported Codable record")
                    }
                }
                for base in tree.children(inheritance) where ["Hashable", "Codable", "Identifiable", "RawRepresentable", "Error", "CustomStringConvertible"].contains(tree.text(base)) {
                    if tree.text(base) == "Error", wordRecords[tree.text(inheritance)]?.errorConformance == true { continue }
                    if tree.text(base) == "Error", runtime, target == .arm64(.linux), module?.enumBodies == false {
                        let name = tree.text(inheritance)
                        if tree.publicNominals.contains(name), isIdentifier(name),
                           tree.equatableEnums.contains(where: { tree.text($0) == name }),
                           Set(tree.children(inheritance).map(tree.text)).isSubset(of: ["Error", "Equatable", "Sendable"]) {
                            errorEnums.insert(name)
                            continue
                        }
                    }
                    if tree.text(base) == "Hashable", runtime, target == .arm64(.linux),
                       let module, !module.enumBodies, tree.children(inheritance).count == 1 {
                        let name = tree.text(inheritance)
                        if isIdentifier(name), !tree.publicNominals.contains(name), !tree.privateNominals.contains(name),
                           let id = tree.enumerations.first(where: { tree.text($0) == name }),
                           tree.equatableEnums.contains(id),
                           !trees.contains(where: { source in
                               source.functions.contains(where: { $0.owner == name }) ||
                               source.staticProperties.contains(where: { $0.owner == name })
                           }) {
                            if let shape = EnumDescriptor.StringCases(tree, id),
                               SwiftSymbol.enumContext(module: module.name, name: name) != nil {
                                stringCases[name] = shape
                                continue
                            }
                            let cases = Array(tree.children(id))
                            if cases.count == 2, let i = cases.firstIndex(where: { !tree.children($0).isEmpty }),
                               tree.children(cases[1-i]).isEmpty, tree.associatedLabels[cases[i]] == nil,
                               tree.children(cases[i]).count == 1, let value = tree.children(cases[i]).first,
                               let pair = wordRecords[tree.text(value)], pair.stringPair, pair.hashable,
                               let type = SwiftSymbol.recordContext(module: module.name, name: pair.name),
                               SwiftSymbol.enumContext(module: module.name, name: name) != nil {
                                pairEnums[name] = .init(index: i, type: String(type.dropFirst(2)))
                                continue
                            }
                        }
                    }
                    if tree.text(base) == "CustomStringConvertible" {
                        let name = tree.text(inheritance)
                        if wordRecords[name]?.customDescription == true { continue }
                        if runtime, target == .arm64(.linux), let module, !module.enumBodies,
                           tree.children(inheritance).count == 1, let record = tree.records.first(where: { $0.name == name }),
                           let value = DescribedPOD(record, in: tree, module: module.name) {
                            describedRecords[name] = value
                            continue
                        }
                    }
                    if tree.text(base) == "RawRepresentable", wordRecords[tree.text(inheritance)]?.rawString == true { continue }
                    if tree.text(base) == "Identifiable", wordRecords[tree.text(inheritance)]?.identity != nil { continue }
                    if rawEnums.contains(tree.text(inheritance)) || wordRecords[tree.text(inheritance)] != nil,
                       ["Hashable", "Codable"].contains(tree.text(base)) { continue }
                    throw tree.file.error(Int(tree[base].offset), "unsupported conformance '\(tree.text(base))' on '\(tree.text(inheritance))'")
                }
            }
            for fn in tree.functions where fn.kind == .getter && wordRecords[fn.owner]?.errorConformance == true {
                if ["_domain", "_code", "_userInfo"].contains(fn.name) {
                    throw tree.file.error(fn.offset, "custom Error witness '\(fn.name)' is unsupported")
                }
            }
            for op in tree.operators {
                guard operators.insert(tree.text(op)).inserted else {
                    throw tree.file.error(Int(tree[op].offset), "duplicate operator")
                }
            }
            for id in tree.enumerations {
                let name = tree.text(id)
                let offset = Int(tree[id].offset)
                try reserve(name, tree.file, offset)
                let names = tree.children(id).map(tree.text)
                let namespace = names.isEmpty && tree.stringRawValues[id] == nil &&
                    !tree.caseIterableEnums.contains(id) && !tree.equatableEnums.contains(id) &&
                    (tree.publicNamespaces.contains(name) || tree.constantNamespaces[name] != nil ||
                        tree.functions.contains { $0.owner == name && ($0.kind == .typeMethod ||
                            ($0.kind == .typeGetter && $0.result == "Int")) })
                guard namespace || (!names.isEmpty && Set(names).count == names.count) else {
                    throw tree.file.error(offset, "expected distinct enum cases")
                }
                let type = ValueType.record(name)
                types[name] = type
                // Reserve the type name for duplicate checking. Native metadata
                // is sufficient for stock callers. FTLS expression lowering
                // cannot yet construct an enum with two associated values.
                if stringCases[name] != nil { continue }
                cases[type] = names
                if tree.caseIterableEnums.contains(id) { caseIterableEnums.insert(type) }
                if let raw = tree.stringRawValues[id] {
                    guard raw.count == names.count, Set(raw).count == raw.count else {
                        throw tree.file.error(offset, "expected distinct String raw values")
                    }
                    stringRawValues[type] = raw
                }
                if tree.children(id).contains(where: { !tree.children($0).isEmpty }) {
                    guard tree.stringRawValues[id] == nil, !tree.caseIterableEnums.contains(id) else {
                        throw tree.file.error(offset, "unexpected raw or iterable payload enum")
                    }
                    payloadDefinitions[name] = (tree, id)
                    let labels = tree.children(id).map { tree.associatedLabels[$0] }
                    if labels.contains(where: { $0 != nil }) { payloadLabels[type] = labels }
                } else {
                    layouts[type] = Layout(lanes: [.i32], memberwise: false, equatable: true)
                }
            }
            for record in tree.records {
                if let key = fileTypes[tree.file.name]?[record.name] {
                    guard records[key] == nil else { throw tree.file.error(record.offset, "duplicate file-local type") }
                    records[key] = (tree, record)
                } else {
                    try reserve(record.name, tree.file, record.offset)
                    records[record.name] = (tree, record)
                    types[record.name] = .record(record.name)
                }
            }
            for alias in tree.aliases {
                try reserve(tree.text(alias), tree.file, Int(tree[alias].offset))
                aliases[tree.text(alias)] = (tree, alias)
            }
        }
        if wordRecords.values.contains(where: { $0.dateMask != nil }) {
            guard types["Date"] == nil, aliases["Date"] == nil else {
                throw SourceFile(name: "Date", source: "").error(0, "ambiguous Foundation Date type")
            }
            types["Date"] = .date
            let seconds = Field(name: "$seconds", type: .scalar(.f64), first: 0, mutable: false)
            layouts[.date] = Layout(fields: [seconds], lanes: [.f64], memberwise: false, equatable: true)
            let signature = Signature(parameters: [.f64], result: .f64)
            let prefix = "$s20FoundationEssentials4DateV21timeIntervalSince1970"
            dateInitializer = imports.count
            imports.append(ImportedFunction(payload: prefix + "ACSd_tcfC", signature))
            dateInterval = imports.count
            imports.append(ImportedFunction(payload: prefix + "Sdvg", signature))
        }
        for tree in trees {
            for (item, location) in zip(tree.rootClasses, tree.classOffsets) {
                try reserve(item.name, tree.file, location.name)
            }
            for name in tree.privateNominals where types[name] != nil || aliases[name] != nil {
                throw tree.file.error(0, "shadowing a module type with a file-local type is unsupported")
            }
            for alias in tree.aliases {
                let name = tree.text(alias)
                guard let type = resolve(name), type != .void else {
                    throw tree.file.error(Int(tree[alias].offset), "unknown or recursive alias '\(name)'")
                }
                types[name] = type
            }
            for id in tree.enumerations where stringCases[tree.text(id)] == nil {
                try layout(tree.text(id), path: [])
            }
            for record in tree.records {
                try layout(fileTypes[tree.file.name]?[record.name] ?? record.name, path: [])
            }
        }
        let protocols = Dictionary(uniqueKeysWithValues: trees.flatMap(\.protocols).map { ($0.name, $0) })
        let operationsStart = imports.count
        if let module, let graph = module.stockGraph {
            try graph.validate(module, trees: trees, target: target)
        }
        if let tree = trees.first(where: { !$0.textForwards.isEmpty }) {
            guard runtime, target == .arm64(.linux), let module, !module.enumBodies else {
                throw tree.file.error(tree.textForwards[0].offset, "isolated text properties require the Linux ARM64 runtime")
            }
            try indexTextForwards(trees, module, protocols: protocols)
        }
        if runtime, target == .arm64(.linux), let module, !module.enumBodies {
            try indexClassEntries(trees, module)
            for tree in trees {
                for inheritance in tree.inheritances where errorEnums.contains(tree.text(inheritance)) ||
                    describedRecords[tree.text(inheritance)] != nil || pairEnums[tree.text(inheritance)] != nil ||
                    stringCases[tree.text(inheritance)] != nil {
                    if stringCases[tree.text(inheritance)] != nil {
                        guard protocols["String"] == nil, resolve("String", file: tree.file.name) == .string,
                              !module.dependencies.contains(where: { dep in
                                  tree.moduleImports.contains { tree.text($0) == dep.name } && dep.declaresType("String")
                              }) else {
                            throw tree.file.error(Int(tree[inheritance].offset), "cannot resolve shadowed String")
                        }
                    }
                    for base in tree.children(inheritance) {
                        let name = tree.text(base)
                        guard protocols[name] == nil, stringCases[name] == nil, resolve(name, file: tree.file.name) == nil,
                              !module.dependencies.contains(where: { dep in
                                  tree.moduleImports.contains { tree.text($0) == dep.name } && dep.declaresType(name)
                              }) else {
                            throw tree.file.error(Int(tree[base].offset), "cannot resolve shadowed \(name)")
                        }
                    }
                }
                for (item, location) in zip(tree.rootClasses, tree.classOffsets) where item.mainActor == true {
                    guard protocols["MainActor"] == nil, resolve("MainActor", file: tree.file.name) == nil,
                          !module.dependencies.contains(where: { dep in
                              tree.moduleImports.contains { tree.text($0) == dep.name }
                                  && dep.declaresType("MainActor")
                          }) else {
                        throw tree.file.error(location.name, "cannot resolve shadowed @MainActor")
                    }
                }
            }
        }
        for tree in trees {
            for ext in tree.publicExtensions where protocols[ext.owner] == nil {
                throw tree.file.error(ext.offset, "expected a local public protocol for this extension")
            }
            for fn in tree.readWriteProperties {
                guard let flag = wordRecords[fn.owner]?.presenceFlag, flag.name == fn.name,
                      tree.records.contains(where: { $0.name == fn.owner }) else {
                    throw tree.file.error(fn.offset, "setters are unsupported")
                }
            }
            for fn in tree.functions {
                if errorEnums.contains(fn.owner) {
                    throw tree.file.error(fn.offset, "custom members of a public Error enum are unsupported")
                }
                guard tree[fn.body].kind != .accessors else { throw tree.file.error(fn.offset, "setters are unsupported") }
                if fn.isAsync {
                    guard runtime, target == .arm64(.linux), let module, !module.enumBodies,
                          let decl = protocols[fn.owner] else {
                        throw tree.file.error(fn.offset, "async methods require a local Linux ARM64 runtime protocol")
                    }
                    for file in trees where file.file.name == tree.file.name || file.protocols.contains(where: { $0.name == fn.owner }) {
                        guard protocols["Sendable"] == nil, protocols["String"] == nil,
                              resolve("Sendable", file: file.file.name) == nil, resolve("String", file: file.file.name) == .string,
                              !module.dependencies.contains(where: { dep in
                                  file.moduleImports.contains { file.text($0) == dep.name } &&
                                      (dep.declaresType("Sendable") || dep.declaresType("String"))
                              }) else {
                            throw tree.file.error(fn.offset, "cannot resolve shadowed Sendable or String")
                        }
                    }
                    try declareAsyncForward(tree, fn, decl)
                    continue
                }
                if fn.mainActorOffset != nil, !classes.isEmpty, fn.parameters.contains(where: {
                    tree.text(tree.children($0).first!) == "any Error"
                }) { throw tree.file.error(fn.offset, "unsupported @MainActor class function") }
                if let decl = protocols[fn.owner], runtime, target == .arm64(.linux),
                   fn.parameters.count == 1, let parameter = fn.parameters.first,
                   let type = tree.children(parameter).first, ["Error", "any Error"].contains(tree.text(type)) {
                    guard protocols["Error"] == nil, resolve("Error", file: tree.file.name) == nil,
                          module?.dependencies.contains(where: { dep in
                              tree.moduleImports.contains { tree.text($0) == dep.name } && dep.declaresType("Error")
                          }) != true else {
                        throw tree.file.error(fn.offset, "cannot resolve shadowed Error")
                    }
                    try declareErrorExtension(tree, fn, parameter, decl)
                    continue
                }
                if let owner = tree.isolatedAssignmentOwner(of: fn) {
                    guard runtime, target == .arm64(.linux), let module, !module.enumBodies,
                          let item = trees.lazy.flatMap(\.actorNamespaces).first(where: { $0.name == owner }),
                          protocols["MainActor"] == nil, resolve("MainActor", file: tree.file.name) == nil,
                          resolve("String", file: tree.file.name) == .string,
                          !module.dependencies.contains(where: { dep in
                              tree.moduleImports.contains { tree.text($0) == dep.name } &&
                                  ["MainActor", "String", "Void", owner].contains(where: dep.declaresType)
                          }) else {
                        throw tree.file.error(fn.offset, "expected a local isolated namespace and unshadowed Swift types")
                    }
                    try declareInstaller(tree, fn, item, protocols, module.name)
                    continue
                }
                if let param = tree.existentialParameter(of: fn),
                   tree.text(tree.children(param).first!) != "any Error" || classes.isEmpty {
                    let name = String(tree.text(tree.children(param).first!).dropFirst(4))
                    if let offset = fn.mainActorOffset,
                       protocols["MainActor"] != nil || resolve("MainActor", file: tree.file.name) != nil {
                        throw tree.file.error(offset, "cannot resolve shadowed @MainActor")
                    }
                    try declareReader(tree, fn, param, name, protocols[name])
                    continue
                }
                if let decl = protocols[fn.owner] {
                    if fn.parameters.isEmpty { try declareDefault(tree, fn) }
                    else if runtime, target == .arm64(.linux), fn.result == "String" || fn.result == "Void" {
                        try declareStringExtension(tree, fn, decl)
                    } else { try declareForward(tree, fn, decl) }
                    continue
                }
                if runtime, target == .arm64(.linux), let module, !module.enumBodies,
                   fn.kind == .getter, resolve(fn.owner, file: tree.file.name) == nil,
                   let (origin, layout) = visible[tree.file.name]?.records[fn.owner] {
                    guard !fn.isPublic, !fn.isThrowing, fn.mainActorOffset == nil,
                          tree.restrictions[fn.offset] == nil, fn.parameters.isEmpty, fn.result == "Bool",
                          resolve("Bool", file: tree.file.name) == .bool, resolve("String", file: tree.file.name) == .string,
                          !module.dependencies.contains(where: { dependency in
                              tree.moduleImports.contains { tree.text($0) == dependency.name } &&
                                  (dependency.declaresType("Bool") || dependency.declaresType("String"))
                          }),
                          let plan = ImportedPredicate(layout, fn.name, origin: origin, module: module.name),
                          !functions.contains(where: { $0.importedPredicate?.symbol == plan.symbol }) else {
                        throw tree.file.error(fn.offset, "expected an unambiguous internal Bool getter on an indirect imported record")
                    }
                    // The caller owns the whole record. Reads through self
                    // borrow the field only long enough to perform the test.
                    let pointer = Parameter(label: "_", type: .scalar(.nativeUInt), defaultValue: nil)
                    functions.append(Callable(tree: tree, function: fn, owner: nil, parameters: [pointer],
                                              result: .bool, importedPredicate: plan))
                    continue
                }
                try declare(tree, fn)
            }
        }
        metadataOperations = operationsStart..<imports.count
        if runtime, target == .arm64(.linux), let module, !module.enumBodies {
            for tree in trees {
                for id in tree.enumerations where tree.equatableEnums.contains(id) {
                    let name = tree.text(id)
                    let isError = errorEnums.contains(name)
                    guard tree.publicNominals.contains(name), !name.contains(".") || isNestedFieldType(name),
                          let fields = payloads[.record(name)],
                          let layout = UnionLayout(name: name, cases: tree.children(id).map(tree.text),
                                                   fields: fields, labels: payloadLabels[.record(name)],
                                                   sendable: tree.inheritances.contains(where: {
                                                       tree.text($0) == name && tree.children($0).map(tree.text).contains("Sendable")
                                                   }), stringError: isError),
                          let prefix = SwiftSymbol.enumContext(module: module.name, name: name) else {
                        if isError { throw tree.file.error(Int(tree[id].offset), "unsupported Error enum layout") }
                        continue
                    }
                    if isError {
                        stringErrors[name] = layout
                        continue
                    }
                    nativeUnions[name] = (layout, imports.count)
                    imports.append(ImportedFunction(payload: prefix + "Ma",
                                                    Signature(parameters: [.nativeUInt], result: .nativeUInt)))
                }
            }
            if types["[String:String]"] != nil {
                stringMapAccess = imports.count
                imports.append(ImportedFunction(payload: "ftls1_stringMetadata", Signature(parameters: [], result: .nativeUInt)))
                imports.append(ImportedFunction(payload: "ftls1_dictionaryGet",
                    Signature(parameters: [.nativeUInt, .u64, .u64], result: .bool, moreResults: [.u64, .u64], swiftTuple: true)))
                imports.append(ImportedFunction(payload: "ftls1_dictionaryPut",
                    Signature(parameters: [.nativeUInt, .u64, .u64, .u64, .u64, .bool], result: .nativeUInt)))
            }
            if wordRecords.values.contains(where: { $0.lists.contains(where: \.arrayValues) }) {
                arrayMapAccess = imports.count
                let word = Scalar.nativeUInt
                imports.append(ImportedFunction(payload: "ftls1_arrayMetadata", Signature(parameters: [word], result: word)))
                imports.append(ImportedFunction(payload: "ftls1_arrayMapGet",
                    Signature(parameters: [word, .u64, .u64, word], result: word)))
                imports.append(ImportedFunction(payload: "ftls1_arrayMapPut",
                    Signature(parameters: [word, .u64, .u64, word, .bool, word], result: word)))
            }
            let elements = Set(wordRecords.values.flatMap { $0.lists.filter { $0.enumeration != true }.map(\.element) })
                .union(wordRecords.values.compactMap { $0.rawString == true || $0.directPair || $0.stringPair || storedElements.contains($0.name) || $0.embedded != nil ? $0.name : nil })
            for element in elements.sorted() where element != "String" {
                guard let elementRecord = wordRecords[element],
                      let prefix = SwiftSymbol.recordContext(module: module.name, name: element) else {
                    throw SourceFile(name: module.name, source: "").error(0, "unsupported record array element")
                }
                if elementRecord.usesTable {
                    shapeAccessors[element] = imports.count
                    imports.append(ImportedFunction(payload: prefix + "Ma_ftlsShape",
                                                    Signature(parameters: [], result: .nativeUInt)))
                }
                listAccessors[element] = imports.count
                imports.append(ImportedFunction(payload: prefix + "Ma",
                                                Signature(parameters: [.nativeUInt], result: .nativeUInt)))
                let words = lanes(.record(element))
                listReaders[element] = imports.count
                let address = Scalar.nativeUInt
                let read = Signature(parameters: [address, .nativeInt, address, address, address],
                                     result: words[0], moreResults: Array(words.dropFirst()), recordBuffer: .read)
                let append = Signature(parameters: [address, address, address, address] + words,
                                       result: address, recordBuffer: .append)
                imports.append(ImportedFunction(payload: "ftls1_record_at", read))
                imports.append(ImportedFunction(payload: "ftls1_record_append", append))
            }
            for owner in caseIterableEnums.sorted(by: { $0.name < $1.name })
                where stringRawValues[owner] != nil && customCaseOwners.contains(owner.name) {
                guard let prefix = SwiftSymbol.enumContext(module: module.name, name: owner.name) else { continue }
                enumAccessors[owner.name] = imports.count
                imports.append(ImportedFunction(payload: prefix + "Ma", Signature(parameters: [.nativeUInt], result: .nativeUInt)))
            }
            if !enumAccessors.isEmpty {
                enumRead = imports.count
                imports.append(ImportedFunction(payload: "ftls1_enum_at",
                    Signature(parameters: [.nativeUInt, .nativeInt, .nativeUInt], result: .i32)))
                imports.append(ImportedFunction(payload: "ftls1_enum_append",
                    Signature(parameters: [.nativeUInt, .i32, .nativeUInt], result: .nativeUInt)))
            }
            if stringMapAccess != nil || !nativeUnions.isEmpty || !listAccessors.isEmpty || !enumAccessors.isEmpty {
                for op in CellOperation.allCases {
                    guard let signature = op.nativeSignature else { continue }
                    nativeOperations[op] = imports.count
                    imports.append(ImportedFunction(payload: "ftls1_payload_" + op.rawValue, signature))
                }
                payloadBits = imports.count
                imports.append(ImportedFunction(payload: "ftls1_payload_bits", Signature(parameters: [.f64], result: .nativeUInt)))
                payloadDouble = imports.count
                imports.append(ImportedFunction(payload: "ftls1_payload_double", Signature(parameters: [.nativeUInt], result: .f64)))
            }
        }
        if let live = trees.first(where: { $0.liveView != nil }) {
            guard target == .wasm, trees.count == 1, module == nil else {
                throw live.file.error(0, "expected a single Wasm live view")
            }
            if live.liveView?.shared != true { imports += ViewOperation.liveImports }
        }
        var calls: Set<String> = []
        for tree in trees where tree.importsFoundation { calls.formUnion(tree.calledNames) }
        for name in ["sin", "cos", "asin", "acos", "atan2"] where calls.contains(name) && overloads[name] == nil {
            let item = ImportedFunction(math: name)
            if let slot = overloads[item.symbol]?.first {
                let fn = functions[slot]
                throw fn.tree.file.error(fn.function.offset, "symbol conflicts with runtime import '\(item.symbol)'")
            }
            imports.append(item)
        }
        var seen = Set<String>()
        var linked = Set(imports.map(\.symbol))
        for tree in trees {
            for node in tree.moduleImports {
                let name = tree.text(node)
                guard seen.insert(name).inserted else { continue }
                if let wasmImports {
                    if name == "Swift" { continue }
                    guard let exports = wasmImports[name] else {
                        throw tree.file.error(Int(tree[node].offset), "no direct Wasm target dependency named '\(name)'")
                    }
                    imports += exports.map { ImportedFunction(wasmModule: name, export: $0) }
                    wasmImportSlots += exports.map(\.slot)
                    continue
                }
                var matches = module?.dependencies.filter { $0.name == name } ?? []
                // Linux Swift 6 ships Synchronization in the toolchain.
                // It is visible to named modules, with no callable API in
                // this profile. Type lookup and calls still fail closed.
                if matches.isEmpty, stockImports.contains(name) { continue }
                if matches.isEmpty, name == "Synchronization", module != nil, target == .arm64(.linux) {
                    matches.append(ModuleInterface(name: name, platform: .linux, exports: []))
                }
                guard matches.count == 1, let dependency = matches.first,
                      dependency.name != module?.name, target == .arm64(dependency.platform) else {
                    throw tree.file.error(Int(tree[node].offset), "expected a unique compatible module '\(name)'")
                }
                try dependency.validate()
                // A saved importing interface is not evidence of the
                // provider's current case order. Check the defining layout.
                for record in dependency.wordRecords ?? [] {
                    for field in record.children {
                        guard let origin = field.definingModule else { continue }
                        let providers = module?.dependencies.filter { $0.name == origin } ?? []
                        guard providers.count == 1, let provider = providers.first,
                              provider.platform == dependency.platform else {
                            throw tree.file.error(Int(tree[node].offset), "missing record provider '\(origin)'")
                        }
                        try provider.validate()
                        guard let child = provider.wordRecords?.first(where: { $0.name == field.type }),
                              !record.sendable || child.sendable,
                              child.importedEmbedding(from: origin, at: field.index) == field else {
                            throw tree.file.error(Int(tree[node].offset), "incompatible record '\(origin).\(field.type)'")
                        }
                    }
                    for tag in record.tags {
                        guard let origin = tag.definingModule else { continue }
                        let providers = module?.dependencies.filter { $0.name == origin } ?? []
                        guard providers.count == 1, let provider = providers.first,
                              provider.platform == dependency.platform, tag.matches(provider) else {
                            throw tree.file.error(Int(tree[node].offset), "incompatible or missing enum '\(origin).\(tag.name)'")
                        }
                        try provider.validate()
                    }
                }
                for item in dependency.exports {
                    if let origins = item.classModules,
                       !origins.allSatisfy({ classes[$0.key]?.module == $0.value }) {
                        throw tree.file.error(Int(tree[node].offset), "missing class dependency for '\(item.name)'")
                    }
                    if let owner = item.borrowedProtocol {
                        throw tree.file.error(Int(tree[node].offset), "importing borrowed 'any \(owner)' calls is unsupported")
                    }
                    guard linked.insert(item.symbol).inserted, let signature = item.signature(on: dependency.platform) else {
                        throw tree.file.error(Int(tree[node].offset), "conflicting import '\(item.symbol)'")
                    }
                    var imported = ImportedFunction(module: name, export: item, signature: signature)
                    if item.isolatedText == true {
                        let setter = String(item.symbol.dropLast(2)) + "sZ"
                        guard linked.insert(setter).inserted else {
                            throw tree.file.error(Int(tree[node].offset), "conflicting property setter")
                        }
                        imported.textSetter = imports.count + 1
                        imports.append(imported)
                        imports.append(.init(payload: setter, Self.textSetter))
                    } else { imports.append(imported) }
                }
            }
        }
        if let tree = trees.first, let live = tree.liveView, live.shared {
            guard imports.isEmpty || (live.snapshot && imports.count == wasmImportSlots.count) else {
                throw tree.file.error(0, "shared views cannot import functions")
            }
            var view = ViewBody(tree: tree, index: self, viewText: viewText)
            _ = try view.lower(live.body)
            sharedPlan = view.plan?.bytes
            snapshot = view.snapshot
        }
    }

    private struct RecordImports {
        var tags: [String: WordRecord.Nested]
        var records: [String: (String, WordRecord)] = [:]
    }

    private static func recordImports(_ trees: [FileTree], module: NativeModule?,
                                      local: [String: WordRecord.Nested]) throws -> [String: RecordImports] {
        guard let module, module.dependencies.contains(where: { $0.wordRecords != nil }) else { return [:] }
        var shadowed = Set<String>()
        for tree in trees {
            shadowed.formUnion(tree.records.map(\.name))
            shadowed.formUnion(tree.rootClasses.map(\.name))
            shadowed.formUnion(tree.protocols.map(\.name))
            shadowed.formUnion(tree.enumerations.map(tree.text))
            shadowed.formUnion(tree.aliases.map(tree.text))
        }
        // Forming an embedded child reads its stored-field offsets.
        // Check each supplied module before consulting that layout.
        let names = Set(trees.flatMap { tree in tree.moduleImports.map(tree.text) })
        for dependency in module.dependencies where names.contains(dependency.name) {
            try dependency.validate()
        }
        var result = [String: RecordImports]()
        for tree in trees where !tree.records.isEmpty || tree.functions.contains(where: { $0.kind == .getter }) {
            let imports = Set(tree.moduleImports.map(tree.text))
            let visible = module.dependencies.filter { imports.contains($0.name) }
            var available = RecordImports(tags: local)
            for dependency in visible {
                guard !shadowed.contains(dependency.name),
                      !visible.contains(where: { $0.declaresType(dependency.name) }) else { continue }
                for owner in dependency.wordRecords ?? [] where owner.parentName == nil {
                    guard !shadowed.contains(owner.name),
                          !visible.contains(where: { $0.name != dependency.name && $0.declaresType(owner.name) })
                    else { continue }
                    available.records[owner.name] = (dependency.name, owner)
                    for var tag in owner.tags where tag.importable {
                        tag.definingModule = dependency.name
                        available.tags[owner.name + "." + tag.name] = tag
                    }
                }
            }
            result[tree.file.name] = available
        }
        return result
    }

    private static var textSetter: Signature {
        Signature(parameters: [.bool, .u64, .u64], result: .void, nullableTags: 1)
    }

    private mutating func indexTextForwards(_ trees: [FileTree], _ module: NativeModule,
                                            protocols: [String: ProtocolDecl]) throws {
        var used = Set<String>()
        for tree in trees where !tree.textForwards.isEmpty {
            let visible = Set(tree.moduleImports.map(tree.text))
            let dependencies = module.dependencies.filter { visible.contains($0.name) }
            for property in tree.textForwards {
                func failure() -> CompilerDiagnostic {
                    tree.file.error(property.offset, "expected a unique @MainActor String? get/set property")
                }
                let receiver = property.sourceOwner
                let names = [property.owner, property.name, receiver, property.sourceName] + [property.module].compactMap { $0 }
                guard names.allSatisfy({ isIdentifier($0) && RootClass.accepts($0) }),
                      tree.publicNamespaces.contains(property.owner),
                      resolve("MainActor", file: tree.file.name) == nil, protocols["MainActor"] == nil,
                      resolve("String", file: tree.file.name) == .string,
                      !dependencies.contains(where: { $0.declaresType("String") || $0.declaresType("MainActor") }),
                      let prefix = SwiftSymbol.enumProperty(module: module.name, name: property.owner,
                                                           property: property.name) else { throw failure() }
                let base = property.module ?? receiver
                guard resolve(base, file: tree.file.name) == nil, protocols[base] == nil,
                      !trees.contains(where: { source in
                          source.rootClasses.contains { $0.name == base } ||
                              source.functions.contains { ($0.owner.isEmpty && $0.name == base) ||
                                  ($0.owner == property.owner && ($0.name == property.name || $0.name == base)) } ||
                              source.staticProperties.contains {
                                  $0.owner == property.owner && ($0.name == base || $0.name == property.name)
                              } ||
                              source.textForwards.contains { $0.owner == property.owner && $0.name == base }
                      }) else { throw failure() }
                var candidates: [String] = []
                for name in visible where property.module == nil || property.module == name {
                    if let graph = module.stockGraph, graph.producers.contains(where: { $0.name == name }) {
                        if let origin = try graph.origin(importing: name, property: property, file: tree.file) {
                            candidates.append(origin)
                            stockImports.insert(name)
                            used.insert(name)
                            used.insert(origin)
                        }
                    }
                    for dep in dependencies where dep.name == name && dep.declaresType(receiver) {
                        guard dep.exports.contains(where: {
                            $0.enumOwner == receiver && $0.name == property.sourceName && $0.isolatedText == true
                        }) else { throw failure() }
                        candidates.append(dep.name)
                    }
                }
                guard candidates.count == 1, let origin = candidates.first,
                      let target = SwiftSymbol.enumProperty(module: origin, name: receiver, property: property.sourceName)
                else { throw failure() }
                var item = ModuleInterface.Export(name: property.name, labels: [], parameters: [], result: "String?",
                                                  symbol: prefix + "SSSgvgZ", enumOwner: property.owner)
                item.isolatedText = true
                item.mainActor = true
                guard let signature = item.signature(on: .linux),
                      !textForwards.contains(where: { $0.item.qualifiedName == item.qualifiedName }) else { throw failure() }
                textForwards.append(.init(source: tree.file.name, item: item, target: target + "SSSgv", getter: imports.count))
                imports.append(.init(payload: item.symbol, signature))
                imports.append(.init(payload: prefix + "SSSgvsZ", Self.textSetter))
            }
        }
        if let graph = module.stockGraph, Set(graph.producers.map(\.name)) != used {
            throw SourceFile(name: module.name, source: "").error(0, "unrelated stock producer in graph")
        }
    }

    private mutating func indexClassEntries(_ trees: [FileTree], _ module: NativeModule) throws {
        let imported = Set(trees.flatMap { tree in tree.moduleImports.map(tree.text) })
        let local = trees.flatMap(\.rootClasses)
        let dependencies = module.dependencies.filter { imported.contains($0.name) && $0.rootClasses != nil }
        guard !local.isEmpty || !dependencies.isEmpty else { return }
        for tree in trees {
            classImports[tree.file.name] = Set(tree.moduleImports.map(tree.text)).union([module.name])
        }
        let word = Scalar.nativeUInt
        retainObject = imports.count
        imports.append(.init(payload: "swift_retain", Signature(parameters: [word], result: word)))
        releaseObject = imports.count
        imports.append(.init(payload: "swift_release", Signature(parameters: [word], result: .void)))
        willThrow = imports.count
        imports.append(.init(payload: "swift_willThrow", Signature(parameters: [word], result: .void, context: .willThrow)))
        for (owner, items) in [(module.name, local)] + dependencies.map({ ($0.name, $0.rootClasses ?? []) }) {
            for item in items {
                guard classes[item.name] == nil, resolve(item.name) == nil,
                      let symbols = SwiftSymbol.rootClass(module: owner, item)
                else {
                    for tree in trees {
                        if let node = tree.moduleImports.first(where: { tree.text($0) == owner }) {
                            throw tree.file.error(Int(tree[node].offset), "conflicting class '\(item.name)' from '\(owner)'")
                        }
                    }
                    throw trees[0].file.error(0, "conflicting class '\(item.name)'")
                }
                let storage = item.fields
                let args = item.parameters.map { storage[$0.field].type == "Int" ? Scalar.nativeInt : word }
                let slot = imports.count
                imports.append(.init(payload: symbols.owner + "Ma", Signature(parameters: [word], result: word)))
                imports.append(.init(payload: symbols.initializer + "C",
                                     Signature(parameters: [word] + args, result: word, context: .method)))
                var fields = [String: ClassEntry.Field]()
                for (field, symbol) in zip(storage, symbols.fields) {
                    let lane: Scalar = field.type == "Int" ? .nativeInt : word
                    var read = Signature(parameters: [word], result: lane, context: .instance)
                    var write = Signature(parameters: [lane, word], result: .void, context: .instance)
                    if let type = field.optionalRecord ?? field.callbackInput {
                        if owner == module.name, wordRecords[type]?.stringPair != true {
                            let file = trees.first { $0.rootClasses.contains(item) } ?? trees[0]
                            let i = file.rootClasses.firstIndex(of: item) ?? 0
                            let j = storage.firstIndex(of: field) ?? 0
                            let offsets = file.classFieldOffsets.indices.contains(i) ? file.classFieldOffsets[i] : []
                            throw file.file.error(offsets.indices.contains(j) ? offsets[j] : 0,
                                                  "expected a local public record containing two Strings")
                        }
                    }
                    if field.optionalRecord != nil {
                        read = Signature(parameters: [word], result: .bool, moreResults: [.u64, .u64, .u64, .u64],
                                         context: .instance, nullableResult: true)
                        write = Signature(parameters: [word, .bool, .u64, .u64, .u64, .u64],
                                          result: .void, context: .method, nullableTags: 2)
                    } else if field.isCallback {
                        read = Signature(parameters: [word], result: word, moreResults: [word],
                                         swiftTuple: true, context: .instance)
                        write = Signature(parameters: [word, word, word], result: .void, context: .method)
                    } else if field.isText {
                        let optional = field.type == "String?"
                        read = Signature(parameters: [word], result: optional ? .bool : .u64,
                                         moreResults: optional ? [.u64, .u64] : [.u64],
                                         swiftString: !optional, context: .instance, nullableResult: optional)
                        // The method convention puts self first, then skips
                        // the internal presence lane of Optional<String>.
                        write = Signature(parameters: optional ? [word, .bool, .u64, .u64] : [word, .u64, .u64],
                                          result: .void, context: .method, nullableTags: optional ? 2 : 0)
                    }
                    let getter = imports.count
                    imports.append(.init(payload: symbol.property + "g", read))
                    let setter = field.mutable ? imports.count : nil
                    if setter != nil {
                        imports.append(.init(payload: symbol.property + "s", write))
                    }
                    fields[field.name] = .init(type: field.type, getter: getter, setter: setter)
                }
                var instances = [String: Int]()
                for (name, symbol) in zip(item.staticInstances ?? [], symbols.instances) {
                    instances[name] = imports.count
                    imports.append(.init(payload: symbol + "gZ",
                                         Signature(parameters: [word], result: word, context: .method)))
                }
                classes[item.name] = ClassEntry(module: owner, item: item, local: owner == module.name,
                                                metadata: slot, allocate: slot + 1, fields: fields,
                                                instances: instances)
                types[item.name] = .object(item.name)
            }
        }
        if resolve("Error") == nil && !trees.contains(where: { $0.protocols.contains { $0.name == "Error" } }) {
            types["any Error"] = .object("any Error")
        }
    }

    private func reserve(_ name: String, _ file: SourceFile, _ offset: Int) throws {
        guard Scalar.resolve(name, target) == nil, types[name] == nil, aliases[name] == nil,
              !["Self", "SIMD2", "SIMD3", "SIMD4"].contains(name) else {
            throw file.error(offset, "duplicate or reserved type '\(name)'")
        }
    }

    func isNestedFieldType(_ name: String) -> Bool {
        guard let dot = name.firstIndex(of: "."),
              let owner = wordRecords[String(name[..<dot])] else { return false }
        return owner.tags.contains { $0.external != true && name[name.index(after: dot)...] == $0.name }
    }

    func resolve(_ name: String, owner: ValueType? = nil, file: String? = nil, depth: Int = 0) -> ValueType? {
        if stringCases[name] != nil { return nil }
        if let file, let entry = classes[name], classImports[file]?.contains(entry.module) != true { return nil }
        if name == "Self" { return owner }
        if let file, let key = fileTypes[file]?[name] { return .record(key) }
        if let owner {
            var context = owner.name
            while true {
                if let type = types[context + "." + name] { return type }
                guard let dot = context.lastIndex(of: ".") else { break }
                context.removeSubrange(dot...)
            }
        }
        if let type = types[name] { return type }
        if standalone, name.first == "[", name.last == "]" {
            let item = String(name.dropFirst().dropLast())
            if item == "Int" { return .inlineArray(.scalar(integer)) }
            guard !item.contains("["), depth < 32,
                  let type = resolve(item, owner: owner, file: file, depth: depth + 1) else { return nil }
            if case .tuple(let parts) = type {
                // The same width bound as a plain record. Preserve labels
                // and component types for projections and indexed writes.
                guard parts.count <= 8, parts.allSatisfy({
                    if case .scalar = $0.type { true } else { false }
                }) else { return nil }
                return .inlineArray(type)
            }
            guard case .record(let key) = type, records[key] != nil, let layout = layouts[type],
                  (1...8).contains(layout.fields.count),
                  layout.fields.allSatisfy({ if case .scalar = $0.type { true } else { false } })
            else { return nil }
            return .inlineArray(type)
        }
        if runtime, name.first == "[", name.last == "]" {
            let keyed = name.hasPrefix("[String:")
            var item = String(name.dropFirst(keyed ? 8 : 1).dropLast())
            if let owner, wordRecords[owner.name + "." + item] != nil { item = owner.name + "." + item }
            if keyed, item.first == "[", item.last == "]", target == .arm64(.linux) {
                let element = String(item.dropFirst().dropLast())
                if wordRecords.values.contains(where: { $0.lists.contains { $0.arrayValues && $0.element == element } }) {
                    return .collection(item, keyed: true)
                }
            }
            if !keyed, caseIterableEnums.contains(.record(item)), stringRawValues[.record(item)] != nil,
               target == .arm64(.linux), customCaseOwners.contains(item) {
                return .collection(item, keyed: false)
            }
            if !keyed, let record = wordRecords[item], record.rawString == true || record.directPair || record.stringPair || storedElements.contains(item) ||
                record.embedded != nil || wordRecords.values.contains(where: { $0.lists.contains { $0.element == item } }) {
                return .collection(item, keyed: false)
            }
            if let (tree, id) = payloadDefinitions[item] {
                // A collection is one reference even when its element is
                // the enclosing enum. Never recurse into the element layout.
                let supported = ["Bool", "Int", "Double", "String", "[" + item + "]", "[String:" + item + "]"]
                guard tree.children(id).allSatisfy({ tag in
                    tree.children(tag).allSatisfy { supported.contains(tree.text($0)) }
                }) else { return nil }
                return .collection(item, keyed: keyed)
            }
        }
        if name.first == "(", name.last == ")" {
            guard depth < 32 else { return nil }
            let parts = name.dropFirst().dropLast().split(separator: ",", omittingEmptySubsequences: false)
            guard (2...32).contains(parts.count) else { return nil }
            var values: [TupleElement] = []
            var labels = Set<String>()
            for part in parts {
                let pieces = part.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                let label = pieces.count == 2 ? String(pieces[0]) : nil
                if let label, !isIdentifier(label) || label == "_" || !labels.insert(label).inserted { return nil }
                let spelling = String(pieces.last!)
                guard !spelling.contains("("), let type = resolve(spelling, owner: owner, file: file, depth: depth + 1),
                      type != .void else { return nil }
                if case .tuple = type.payload { return nil }
                values.append(TupleElement(label: label, type: type))
            }
            return .tuple(values)
        }
        if let s = Scalar.resolve(name, target) { return .scalar(s) }
        guard depth < 32 else { return nil }
        if let (tree, id) = aliases[name] {
            return resolve(tree.text(tree.children(id).first!), depth: depth + 1)
        }
        if name.last == "?", let type = resolve(String(name.dropLast()), owner: owner, file: file, depth: depth + 1),
           type != .void, type.payload == type { return .optional(type) }
        if name.hasPrefix("SIMD"), name.hasSuffix(">"), let split = name.firstIndex(of: "<"),
           let count = Int(name[..<split].dropFirst(4)), (2...4).contains(count),
           let scalar = Scalar.resolve(String(name[name.index(after: split)...].dropLast()), target),
           scalar.floating || scalar.integer {
            return .vector(count, scalar)
        }
        return nil
    }

    func managed(_ type: ValueType) -> Bool {
        guard runtime else { return false }
        switch type.payload {
        case .string, .array, .collection, .object, .recordCallback: return true
        case .tuple(let elements): return elements.contains { managed($0.type) }
        case .record: return layouts[type.payload]?.managed == true
        default: return false
        }
    }

    func lanes(_ type: ValueType) -> [Scalar] {
        switch type {
        case .string: [.u64, .u64]
        case .array, .collection, .object: [.nativeUInt]
        case .recordCallback: [.nativeUInt, .nativeUInt]
        case .inlineArray(let element):
            [integer] + Array(repeating: lanes(element), count: Self.arrayCapacity).flatMap { $0 }
        case .scalar(let s): s == .void ? [] : [s]
        case .vector(let n, let s): Array(repeating: s, count: n)
        case .record: layouts[type]!.lanes
        case .tuple(let types): types.flatMap { lanes($0.type) }
        case .optional(let t): [.bool] + lanes(t)
        }
    }

    func field(_ name: String, in type: ValueType) -> Field? {
        if case .tuple(let elements) = type {
            var offset = 0
            for (i, element) in elements.enumerated() {
                if element.label == name || String(i) == name {
                    return Field(name: name, type: element.type, first: offset, mutable: true)
                }
                offset += lanes(element.type).count
            }
            return nil
        }
        if case .vector(let count, let element) = type,
           let i = ["x", "y", "z", "w"].firstIndex(of: name), i < count {
            return Field(name: name, type: .scalar(element), first: i, mutable: true)
        }
        return layouts[type]?.fields.first { $0.name == name }
    }

    // Check literals in the declaring file even if every caller overrides
    // the field. An omitted argument never evaluates a caller expression.
    func memberDefault(_ id: NodeID, type: ValueType, tree: FileTree) throws -> Field.Default {
        if case .optional = type, tree[id].kind == .reference, tree.text(id) == "nil" { return .absent }
        if type.payload == .bool, tree[id].kind == .boolean {
            return .scalar(.bool, tree.text(id) == "true" ? 1 : 0)
        }
        let negative = tree[id].kind == .prefix && tree.text(id) == "-"
        let value = negative ? tree.children(id).first! : id
        guard case .scalar(let scalar) = type.payload, scalar.integer || scalar.floating,
              tree[value].kind == .integer || tree[value].kind == .floating else {
            throw tree.file.error(Int(tree[id].offset), "expected a matching scalar literal or optional nil")
        }
        return .scalar(scalar, try tree.literal(value, scalar, negative: negative, target: target).1)
    }

    // Only a validated stored property and its initializer may use an
    // imported type. Its storage has no source-visible member names.
    private func importedChild(_ name: String, owner: String, file: String) -> (ValueType, Layout)? {
        guard let record = wordRecords[owner], records[owner]?.0.file.name == file,
              let child = record.embedded, child.type == name, let origin = child.definingModule,
              let fields = child.importedFields else { return nil }
        let key = "$import." + origin + "." + name
        var layout = Layout(managed: true, memberwise: false, equatable: true)
        for (i, code) in fields.enumerated() {
            let type: ValueType
            switch code {
            case 0: type = .scalar(.nativeInt)
            case 1: type = .scalar(.i32)
            case 4: type = .string
            case 5: type = .optional(.string)
            case 7: type = .collection(key + ".\(i)", keyed: false)
            default: return nil
            }
            layout.fields.append(Field(name: "$\(i)", type: type, first: layout.lanes.count, mutable: false))
            layout.lanes += lanes(type)
        }
        return (.record(key), layout)
    }

    private func importedTag(_ name: String, owner: String, file: String) -> ValueType? {
        guard let record = wordRecords[owner], records[owner]?.0.file.name == file,
              let tag = record.tags.first(where: { $0.name == name }),
              let origin = tag.definingModule else { return nil }
        return .record("$import." + origin + "." + name)
    }

    private mutating func layout(_ name: String, path: [String]) throws {
        let type = ValueType.record(name)
        guard layouts[type] == nil else { return }
        if let (tree, id) = payloadDefinitions[name] {
            guard path.count < 32, !path.contains(name) else {
                throw tree.file.error(Int(tree[id].offset), "recursive or excessively nested enum '\(name)'")
            }
            // Slot zero is the tag. Cases with the same payload type
            // share storage. Only the active case owns its value.
            guard tree.children(id).count <= 64 else {
                throw tree.file.error(Int(tree[id].offset), "expected at most 64 cases in a payload enum")
            }
            var groups: [ValueType: Int] = [:]
            var layout = Layout(lanes: [.i32], memberwise: false, equatable: tree.equatableEnums.contains(id))
            var fields: [Field?] = []
            for item in tree.children(id) {
                let parts = tree.children(item)
                guard let child = parts.first else { fields.append(nil); continue }
                let offset = Int(tree[child].offset)
                guard parts.count == 1, let value = resolve(tree.text(child), owner: type), value != .void else {
                    throw tree.file.error(offset, "expected a single supported associated value")
                }
                if case .record(let other) = value.payload {
                    try self.layout(other, path: path + [name])
                    if layout.equatable, layouts[value.payload]?.equatable != true {
                        throw tree.file.error(offset, "associated value does not conform to Equatable")
                    }
                }
                if case .tuple(let elements) = value.payload {
                    guard !layout.equatable else { throw tree.file.error(offset, "tuple payload equality is unsupported") }
                    for element in elements {
                        if case .record(let other) = element.type.payload { try self.layout(other, path: path + [name]) }
                    }
                }
                if managed(value) { layout.managed = true }
                let tag = fields.count
                if let group = groups[value] {
                    layout.payloadGroups[group].tags.append(tag)
                    fields.append(layout.payloadGroups[group].field)
                } else {
                    let field = Field(name: tree.text(item), type: value, first: layout.lanes.count, mutable: false)
                    groups[value] = layout.payloadGroups.count
                    layout.payloadGroups.append((field, [tag]))
                    fields.append(field)
                    layout.lanes += lanes(value)
                }
                guard layout.lanes.count <= 128 else { throw tree.file.error(offset, "enum exceeds 128 scalar lanes") }
            }
            payloads[type] = fields
            layouts[type] = layout
            return
        }
        guard let (tree, record) = records[name] else { return }
        if let start = path.firstIndex(of: name) {
            let cycle = (path[start...] + [name]).joined(separator: " -> ")
            throw tree.file.error(record.offset, "struct '\(name)' contains itself through stored properties (\(cycle))")
        }
        guard path.count < 32, !record.fields.isEmpty else {
            throw tree.file.error(record.offset, "empty or excessively nested struct '\(name)'")
        }
        var layout = Layout(memberwise: !record.hasInitializer, equatable: record.equatable)
        for id in record.fields {
            let fieldName = tree.text(id)
            let parts = tree.children(id)
            var spelling = tree.text(parts.first!)
            if spelling.isEmpty, parts.count == 2, let value = parts.last {
                guard checking != .explicit else {
                    throw tree.file.error(Int(tree[id].offset), "Explicit requires a field type annotation")
                }
                switch tree[value].kind {
                case .integer: spelling = "Int"
                case .floating: spelling = "Double"
                case .prefix where tree.text(value) == "-" && tree[tree.children(value).first!].kind == .integer:
                    spelling = "Int"
                case .prefix where tree.text(value) == "-" && tree[tree.children(value).first!].kind == .floating:
                    spelling = "Double"
                case .boolean: spelling = "Bool"
                case .string: spelling = "String"
                case .call where tree.children(value).isEmpty &&
                    (records[name + "." + tree.text(value)] != nil || records[tree.text(value)] != nil):
                    spelling = tree.text(value)
                default: throw tree.file.error(Int(tree[value].offset), "expected a literal, a record initializer with no arguments or an explicit field type")
                }
            }
            let file = tree.privateNominals.contains(record.name) ? tree.file.name : nil
            let tag = importedTag(spelling, owner: name, file: tree.file.name)
            if let tag { layouts[tag] = Layout(lanes: [.i32], memberwise: false, equatable: true) }
            let child = importedChild(spelling, owner: name, file: tree.file.name)
            if let (childType, childLayout) = child { layouts[childType] = childLayout }
            guard let fieldType = tag ?? child?.0 ?? resolve(spelling, owner: type, file: file), fieldType != .void,
                  !layout.fields.contains(where: { $0.name == fieldName }) else {
                throw tree.file.error(Int(tree[id].offset), "invalid or duplicate field '\(fieldName): \(spelling)'")
            }
            if case .record(let other) = fieldType.payload {
                try self.layout(other, path: path + [name])
                if record.equatable && layouts[fieldType.payload]?.equatable != true {
                    throw tree.file.error(Int(tree[id].offset), "field does not conform to Equatable")
                }
            }
            if case .tuple(let elements) = fieldType.payload {
                guard !record.equatable else { throw tree.file.error(record.offset, "tuple field equality is unsupported") }
                for element in elements {
                    if case .record(let other) = element.type.payload { try self.layout(other, path: path + [name]) }
                }
            }
            if managed(fieldType) { layout.managed = true }
            var field = Field(name: fieldName, type: fieldType, first: layout.lanes.count,
                              mutable: tree[id].kind == .variable, restriction: tree.restrictions[Int(tree[id].offset)])
            if let value = parts.dropFirst().first {
                // An extension initializer still runs the stored defaults.
                if layout.memberwise { field.memberDefault = try memberDefault(value, type: fieldType, tree: tree) }
                layout.defaults.append((field, value))
            } else if layout.memberwise, field.mutable, case .optional = fieldType {
                field.memberDefault = .absent
            }
            layout.fields.append(field)
            layout.lanes += lanes(fieldType)
            let limit = wordRecords[name] == nil ? 128 : 500
            guard layout.lanes.count <= limit else {
                throw tree.file.error(record.offset, "struct exceeds \(limit) scalar lanes")
            }
        }
        layouts[type] = layout
    }

    /// Opaque existentials are indirect. Class-bound values are a pair.
    /// Admit only the use checked here. No conversion, escape, implicit
    /// copy or lookup through the ordinary scalar overload set is safe.
    private mutating func declareInstaller(_ tree: FileTree, _ fn: Function, _ owner: ActorNamespace,
                                           _ protocols: [String: ProtocolDecl], _ module: String) throws {
        func failure() -> CompilerDiagnostic {
            tree.file.error(fn.offset, "expected one direct isolated assignment for each argument of '\(fn.name)'")
        }
        let body = tree.children(fn.body)
        let locals = Set(fn.parameters.map(tree.text))
        guard fn.isPublic, fn.result == "Void", !fn.isThrowing, !fn.isAsync,
              body.count == fn.parameters.count, locals.count == body.count, !locals.contains(owner.name),
              locals.allSatisfy(RootClass.accepts) else { throw failure() }
        var inputs: [ActorInstaller.Input] = []
        var writes: [Callable.Installer.Write] = []
        var words = 0
        for (param, stmt) in zip(fn.parameters, body) {
            let parts = tree.children(param)
            let sides = tree.children(stmt)
            guard tree[stmt].kind == .assign, tree.text(stmt) == "=", sides.count == 2,
                  let lhs = sides.first, tree[lhs].kind == .member,
                  tree.children(lhs).count == 1, let base = tree.children(lhs).first,
                  tree[base].kind == .reference, tree.text(base) == owner.name,
                  let rhs = sides.last, tree[rhs].kind == .reference, tree.text(rhs) == tree.text(param),
                  let field = owner.properties.first(where: { $0.name == tree.text(lhs) }),
                  let stem = SwiftSymbol.actorProperty(module: module, owner: owner, property: field),
                  (1...3).contains(parts.count), let annotation = parts.first else { throw failure() }
            let type = tree.text(annotation)
            let label = parts.dropFirst().first.map(tree.text) ?? "_"
            let value = parts.dropFirst(2).first
            let indirect: Bool, inject: Bool
            switch field.kind {
            case .string:
                guard type == "String" else { throw failure() }
                if let value, tree[value].kind != .string || tree.text(value) != "\"\"" { throw failure() }
                indirect = false
                inject = false
            case .existential(let name):
                guard let decl = protocols[name], resolve(name, file: tree.file.name) == nil,
                      type == "any " + name || type == "(any " + name + ")?" else { throw failure() }
                indirect = !decl.bases.contains("AnyObject")
                inject = type.hasPrefix("any ")
                if let value, inject || tree[value].kind != .reference || tree.text(value) != "nil" { throw failure() }
            default: throw failure()
            }
            inputs.append(.init(label: label, property: field.name, inject: inject, defaulted: value != nil))
            let symbol = stem + "sZ_ftls_copy"
            let setter = borrowedSetters[symbol] ?? imports.count
            if setter == imports.count {
                borrowedSetters[symbol] = setter
                let signature = Signature(parameters: [.nativeUInt, indirect ? .bool : .nativeUInt], result: .void)
                imports.append(.init(payload: symbol, signature))
            }
            writes.append(.init(setter: setter, indirect: indirect))
            words += indirect ? 1 : 2
        }
        let declaration = ActorInstaller(name: fn.name, owner: owner.name, inputs: inputs)
        guard let symbol = SwiftSymbol.actorInstaller(module: module, declaration, owner: owner) else { throw failure() }
        let parameter = Parameter(label: "_", type: .scalar(.nativeUInt), defaultValue: nil)
        let plan = Callable.Installer(declaration: declaration, symbol: symbol, writes: writes)
        functions.append(Callable(tree: tree, function: fn, owner: nil, parameters: Array(repeating: parameter, count: words),
                                  result: .void, installer: plan))
    }

    private mutating func declareReader(_ tree: FileTree, _ fn: Function, _ param: NodeID,
                                        _ name: String, _ decl: ProtocolDecl?) throws {
        func unsupported(_ feature: String) -> CompilerDiagnostic {
            tree.file.error(fn.offset, "unsupported \(feature) for borrowed 'any \(name)' in '\(fn.name)'")
        }
        guard let decl, target == .arm64(.linux), resolve(name, file: tree.file.name) == nil else {
            throw unsupported("unknown or imported protocol")
        }
        // Today only AnyObject and Sendable bases are allowed, and
        // requirements carry no isolation of their own. Resolve inherited
        // and per-requirement isolation here before admitting refinements
        // or @MainActor / nonisolated members.
        if decl.mainActor && fn.mainActorOffset == nil {
            throw tree.file.error(fn.offset, "reading a @MainActor requirement of '\(name)' requires a @MainActor function")
        }
        let layout: BorrowedLayout = decl.bases.contains("AnyObject") ? .classBound : .opaque
        guard fn.kind == .free, fn.isPublic, fn.parameters.count == 1, tree.children(param).count == 1,
              fn.result == "Bool", !fn.isThrowing else {
            throw unsupported("signature (expected a public, synchronous, nonthrowing Bool function with one unlabeled argument)")
        }
        let statements = tree.children(fn.body)
        guard statements.count == 1, var expr = statements.first else { throw unsupported("body (expected one getter)") }
        if tree[expr].kind == .exit {
            let parts = tree.children(expr)
            guard parts.count == 1, let value = parts.first else { throw unsupported("return") }
            expr = value
        }
        let member = tree.text(expr)
        guard tree[expr].kind == .member, tree.children(expr).count == 1, let base = tree.children(expr).first,
              tree[base].kind == .reference, tree.text(base) == tree.text(param) else {
            throw unsupported("expression (expected a direct Bool getter on '\(tree.text(param))')")
        }
        guard let ordinal = decl.requirements.firstIndex(where: { $0.name == member && $0.getter }),
              decl.requirements[ordinal].result == "Bool", ordinal < 4095 else {
            throw unsupported("requirement '\(member)' (expected a synchronous Bool getter)")
        }
        guard let slot = decl.witnessSlot(ordinal) else { throw unsupported("witness table offset") }
        let storage: ValueType = layout == .opaque ? .scalar(.nativeUInt) :
            .tuple(layout.parameters.map { TupleElement(label: nil, type: .scalar($0)) })
        let input = Parameter(label: "_", type: storage, defaultValue: nil)
        functions.append(Callable(tree: tree, function: fn, owner: nil, parameters: [input],
                                  result: .bool, borrowedGetter: (slot, layout)))
    }

    /// A single suspension after synchronous let bindings. The argument
    /// prefix is immutable and the last argument is an owned String for the
    /// duration of the witness call. Neither the receiver nor a suspension
    /// may appear in the synchronous helper.
    private mutating func declareAsyncForward(_ tree: FileTree, _ fn: Function, _ decl: ProtocolDecl) throws {
        func failure() -> CompilerDiagnostic {
            tree.file.error(fn.offset, "expected a nonisolated async throwing protocol default ending in a String witness call")
        }
        let statements = tree.children(fn.body)
        guard fn.kind == .method, fn.isPublic, fn.isThrowing, fn.result == "String",
              fn.mainActorOffset == nil, tree.restrictions[fn.offset] == nil, !decl.mainActor, decl.bases == ["Sendable"],
              resolve(fn.owner, file: tree.file.name) == nil, resolve("String") == .string,
              (1...4).contains(fn.parameters.count), let exit = statements.last, tree[exit].kind == .exit,
              let attempt = tree.children(exit).first, tree[attempt].kind == .tryExpr, tree.text(attempt) == "await",
              let call = tree.children(attempt).first, tree[call].kind == .call, tree.text(call) == fn.name,
              tree.children(call).count == fn.parameters.count else { throw failure() }
        var names: Set<String> = [fn.name, "self"]
        var parameters: [Parameter] = [], types: [String] = []
        for id in fn.parameters {
            let parts = tree.children(id)
            guard names.insert(tree.text(id)).inserted, parts.count <= 2, let first = parts.first,
                  let type = resolve(tree.text(first)) else { throw failure() }
            types.append(tree.text(first))
            parameters.append(.init(label: parts.dropFirst().first.map(tree.text) ?? "_", type: type, defaultValue: nil))
        }
        var labels: [String] = [], arguments: [NodeID] = []
        for id in tree.children(call) {
            if tree[id].kind == .argument, let value = tree.children(id).first {
                labels.append(tree.text(id))
                arguments.append(value)
            } else {
                labels.append("_")
                arguments.append(id)
            }
        }
        for (id, parameter) in zip(arguments.dropLast(), fn.parameters) {
            guard tree[id].kind == .reference, tree.text(id) == tree.text(parameter) else { throw failure() }
        }
        guard let last = arguments.last else { throw failure() }
        var pending = [last]
        for binding in statements.dropLast() {
            guard tree[binding].kind == .constant, names.insert(tree.text(binding)).inserted else { throw failure() }
            pending.append(binding)
        }
        while let id = pending.popLast() {
            switch tree[id].kind {
            case .tryExpr, .throwStmt, .exit, .localFunction: throw failure()
            case .reference where tree.text(id) == "self": throw failure()
            case .call where decl.requirements.contains(where: { $0.name == tree.text(id) }): throw failure()
            default: pending.append(contentsOf: tree.children(id))
            }
        }
        func requirement(_ labels: [String], _ types: [String]) throws -> Int {
            let matches = decl.requirements.indices.filter { ordinal in
                let req = decl.requirements[ordinal]
                return req.name == fn.name && req.parameters.map(\.label) == labels
            }
            guard matches.count == 1, let ordinal = matches.first, decl.requirements[ordinal].asyncStringMethod,
                  decl.requirements[ordinal].parameters.map(\.type) == types else { throw failure() }
            return ordinal
        }
        let source = try requirement(parameters.map(\.label), types)
        let target = try requirement(labels, Array(repeating: "String", count: parameters.count))
        guard source != target, let slot = decl.witnessSlot(target) else { throw failure() }
        let plan = Callable.AsyncForward(requirement: source, slot: slot, prefixWords: (parameters.count - 1) * 2,
                                         argument: last)
        functions.append(Callable(tree: tree, function: fn, owner: nil, parameters: parameters, result: .string,
                                  asyncForward: plan))
    }

    private mutating func declareErrorExtension(_ tree: FileTree, _ fn: Function, _ parameter: NodeID,
                                               _ decl: ProtocolDecl) throws {
        let parts = tree.children(parameter)
        let label = parts.dropFirst().first.map(tree.text) ?? "_"
        let matches = decl.requirements.indices.filter { ordinal in
            let req = decl.requirements[ordinal]
            return req.errorMethod && req.name == fn.name && req.result == fn.result && req.parameters[0].label == label
        }
        guard fn.kind == .method, fn.isPublic, !fn.isThrowing, tree.restrictions[fn.offset] == nil,
              resolve(fn.owner, file: tree.file.name) == nil, !decl.bases.contains("AnyObject"),
              parts.count <= 2, matches.count == 1, let ordinal = matches.first else {
            throw tree.file.error(fn.offset, "expected a synchronous matching Error requirement with an optional result")
        }
        let input = Parameter(label: label, type: .borrowedError, defaultValue: nil)
        let result = ValueType.optional(fn.result == "Int?" ? .scalar(.nativeInt) : .string)
        functions.append(Callable(tree: tree, function: fn, owner: nil, parameters: [input],
                                  result: result, errorRequirement: ordinal))
    }

    /// The method is externally callable with a generic context. Keep it
    /// out of ordinary overload lookup, which has no way to pass that context.
    private mutating func declareStringExtension(_ tree: FileTree, _ fn: Function, _ decl: ProtocolDecl) throws {
        func failure() -> CompilerDiagnostic {
            tree.file.error(fn.offset, "expected a public synchronous protocol method taking one to three Strings")
        }
        guard fn.kind == .method, fn.isPublic, !fn.isThrowing, tree.restrictions[fn.offset] == nil,
              resolve(fn.owner, file: tree.file.name) == nil, resolve("String") == .string,
              !decl.bases.contains("AnyObject"), (1...3).contains(fn.parameters.count) else { throw failure() }
        let inputs = try fn.parameters.map { id -> ProtocolDecl.Parameter in
            let parts = tree.children(id)
            guard (1...2).contains(parts.count), let type = parts.first, tree.text(type) == "String" else {
                throw failure()
            }
            return .init(label: parts.dropFirst().first.map(tree.text) ?? "_", name: tree.text(id), type: "String")
        }
        let method = ProtocolDecl.Requirement(name: fn.name, parameters: inputs, result: fn.result)
        let parameters = inputs.map { Parameter(label: $0.label, type: .string, defaultValue: nil) }
        functions.append(Callable(tree: tree, function: fn, owner: nil, parameters: parameters,
                                  result: fn.result == "Void" ? .void : .string, stringExtension: .init(decl, method)))
    }

    /// Only an unmodified argument prefix may cross the tail call. There
    /// must be a unique matching overload at both ends of the call.
    private mutating func declareForward(_ tree: FileTree, _ fn: Function, _ decl: ProtocolDecl) throws {
        func failure() -> CompilerDiagnostic {
            tree.file.error(fn.offset, "expected a synchronous protocol default forwarding an argument prefix")
        }
        guard fn.kind == .method, fn.isPublic, !fn.isThrowing, tree.restrictions[fn.offset] == nil,
              resolve(fn.owner, file: tree.file.name) == nil, !decl.bases.contains("AnyObject"),
              let result = Scalar.resolve(fn.result, target), tree[fn.body].kind == .block,
              tree.children(fn.body).count == 1, var call = tree.children(fn.body).first else { throw failure() }
        if tree[call].kind == .exit {
            guard tree.children(call).count == 1, let inner = tree.children(call).first else { throw failure() }
            call = inner
        }
        let args = Array(tree.children(call))
        guard tree[call].kind == .call, tree.text(call) == fn.name, !args.isEmpty,
              args.count < fn.parameters.count else { throw failure() }
        var names = Set<String>()
        var labels: [String] = [], types: [String] = []
        for parameter in fn.parameters {
            let parts = Array(tree.children(parameter))
            let local = tree.text(parameter)
            guard local != fn.name, names.insert(local).inserted, (1...2).contains(parts.count) else { throw failure() }
            labels.append(parts.count == 2 ? tree.text(parts[1]) : "_")
            types.append(tree.text(parts[0]))
        }
        var given: [String] = []
        for (argument, parameter) in zip(args, fn.parameters) {
            var ref = argument
            if tree[argument].kind == .argument {
                guard let value = tree.children(argument).first else { throw failure() }
                ref = value
                given.append(tree.text(argument))
            } else { given.append("_") }
            guard tree[ref].kind == .reference, tree.text(ref) == tree.text(parameter) else { throw failure() }
        }
        func ordinal(_ labels: [String]) throws -> Int {
            let candidates = decl.requirements.indices.filter { i in
                let req = decl.requirements[i]
                return req.name == fn.name && req.parameters.map(\.label) == labels
                    && req.parameters.map(\.type).elementsEqual(types.prefix(labels.count))
            }
            guard candidates.count == 1, let index = candidates.first else { throw failure() }
            let req = decl.requirements[index]
            guard req.result == fn.result, req.forwardWords != nil else { throw failure() }
            return index
        }
        let source = try ordinal(labels), destination = try ordinal(given)
        guard let incoming = decl.requirements[source].forwardWords,
              let outgoing = decl.requirements[destination].forwardWords else { throw failure() }
        guard let slot = decl.witnessSlot(destination) else { throw failure() }
        let plan = WitnessForward(requirement: source, slot: slot, incoming: incoming, outgoing: outgoing)
        let words = Array(repeating: Parameter(label: "_", type: .scalar(.nativeUInt), defaultValue: nil),
                          count: incoming + 2)
        functions.append(Callable(tree: tree, function: fn, owner: nil, parameters: words,
                                  result: .scalar(result), forward: plan))
    }

    /// Self and the generic context are borrowed and unused. Leave these
    /// functions out of overload lookup until we can pass that context.
    private mutating func declareDefault(_ tree: FileTree, _ fn: Function) throws {
        guard resolve(fn.owner, file: tree.file.name) == nil,
              fn.kind == .method || fn.kind == .getter, fn.isPublic, tree.restrictions[fn.offset] == nil,
              fn.parameters.isEmpty, !fn.isThrowing,
              let result = Scalar.resolve(fn.result, target) else {
            throw tree.file.error(fn.offset, "expected a public synchronous nullary protocol default")
        }
        // A bare call could resolve to a requirement before a global of
        // the same name. Accept only closed scalar expressions for now.
        var pending = [fn.body]
        while let id = pending.popLast() {
            switch tree[id].kind {
            case .block, .exit, .integer, .boolean, .prefix, .binary, .conditional:
                pending.append(contentsOf: tree.children(id))
            default:
                throw tree.file.error(Int(tree[id].offset), "expected a self-independent scalar protocol default")
            }
        }
        functions.append(Callable(tree: tree, function: fn, owner: nil, parameters: [], result: .scalar(result)))
    }

    private mutating func declare(_ tree: FileTree, _ fn: Function) throws {
        var owner = resolve(fn.owner, file: tree.file.name)
        if case .object(let name) = owner, classes[name]?.local == false {
            throw tree.file.error(fn.offset, "unsupported extension member of imported class '\(name)'")
        }
        if owner == nil, runtime, target == .arm64(.linux), fn.owner.hasPrefix("Array<"), fn.owner.hasSuffix(">"),
           fn.kind == .method {
            let item = String(fn.owner.dropFirst(6).dropLast())
            if wordRecords[item]?.stringPair == true { owner = .collection(item, keyed: false) }
        }
        if owner == nil, runtime, fn.owner == "StringProtocol", fn.kind == .getter,
           tree.restrictions[fn.offset] != nil, fn.result == "String" {
            // File-local text getters can borrow the materialized text of
            // both String and Substring without exposing an index to callers.
            owner = .string
        }
        if owner == nil, runtime, target == .arm64(.linux), fn.owner == "FixedWidthInteger",
           fn.kind == .initializer, fn.isPublic, fn.result == "Self" {
            owner = .fixedInteger
            layouts[.fixedInteger] = Layout(managed: true, lanes: [.nativeUInt], memberwise: false, equatable: false)
        }
        let scope = tree.privateNominals.contains(fn.owner) || tree.restrictions[fn.offset] != nil
            ? tree.file.name : nil
        func error(_ message: String) -> CompilerDiagnostic { tree.file.error(fn.offset, message) }
        if !fn.owner.isEmpty && (owner == nil || owner == .void) { throw error("unknown type '\(fn.owner)'") }
        if fn.kind == .free && resolve(fn.name, file: tree.file.name) != nil { throw error("reserved function name '\(fn.name)'") }
        let decoder = fn.isThrowing && runtime && target == .arm64(.linux) && !fn.owner.contains(".") &&
            fn.kind == .initializer && fn.isPublic && fn.result == "Self" && tree.publicNominals.contains(fn.owner) &&
            fn.parameters.count == 1 && owner.map { stringRawValues[$0] != nil } == true &&
            tree.children(fn.parameters[0]).map(tree.text) == ["Decoder", "from"] &&
            tree.inheritances.contains { tree.text($0) == fn.owner && tree.children($0).map(tree.text).contains("Codable") }
        if fn.isThrowing && !decoder && (classes.isEmpty || fn.kind != .free) {
            throw error("throwing function lowering is unsupported")
        }
        if fn.kind == .initializer, let owner, layouts[owner] == nil || cases[owner]?.isEmpty == true {
            throw error("expected an inhabited nominal initializer")
        }
        if fn.kind == .typeGetter, let owner, let names = cases[owner],
           names.contains(fn.name) || (fn.name == "allCases" && caseIterableEnums.contains(owner) && !customCaseOwners.contains(fn.owner)) {
            throw error("enum case name conflict or custom allCases implementation")
        }
        if fn.kind == .getter, fn.name == "rawValue", let owner, stringRawValues[owner] != nil {
            throw error("custom rawValue implementation is unsupported")
        }
        if fn.kind == .getter, let owner, field(fn.name, in: owner) != nil {
            throw error("duplicate property '\(fn.name)'")
        }
        let parameters = try fn.parameters.map { p -> Parameter in
            let parts = tree.children(p)
            let name = tree.text(parts.first!)
            if decoder { return Parameter(label: "from", type: .string, defaultValue: nil) }
            var resolved = resolve(name, owner: owner, file: classes[name] == nil ? scope : tree.file.name)
            if resolved == nil, fn.kind == .initializer {
                resolved = importedTag(name, owner: fn.owner, file: tree.file.name)
                    ?? importedChild(name, owner: fn.owner, file: tree.file.name)?.0
            }
            // Internal calls borrow materialized slice or character lanes.
            // The public failable initializer has a separate ABI conversion.
            if resolved == nil, runtime {
                if name == "Substring", !fn.isPublic || (fn.kind == .initializer && fn.result == "Self?" && parts.count == 1) {
                    resolved = .substring
                } else if name == "Character", !fn.isPublic { resolved = .character }
            }
            guard let type = resolved, type != .void else {
                throw error("unknown value type '\(name)'")
            }
            let label = parts.count > 1 ? tree.text(parts[parts.startIndex + 1]) : "_"
            return Parameter(label: label, type: type, defaultValue: parts.count > 2 ? parts.last : nil)
        }
        if fn.kind == .initializer, let owner, stringRawValues[owner] != nil,
           parameters.map(\.label) == ["rawValue"] {
            throw error("custom String raw initializer is unsupported")
        }
        guard let result = resolve(fn.result, owner: owner, file: classes[fn.result] == nil ? scope : tree.file.name) else {
            throw error("unknown result type '\(fn.result)'")
        }
        if owner == .fixedInteger {
            guard parameters.count == 1, let parameter = parameters.first, parameter.type == .scalar(.f64),
                  parameter.label != "_", parameter.label != "exactly", parameter.defaultValue == nil else {
                throw error("expected a labeled Double parameter on the integer initializer")
            }
            integerInitializers[parameter.label] = functions.count
        }
        var info = Callable(tree: tree, function: fn, owner: owner, parameters: parameters, result: result)
        if runtime, target == .arm64(.linux), fn.owner == "String", owner == .string,
           !fn.isPublic, scope == nil, fn.kind == .method || fn.kind == .mutatingMethod {
            guard fn.kind == .method, !fn.isAsync, !fn.isThrowing, result == .string,
                  parameters.count == 1, parameters[0].type == .scalar(.nativeInt),
                  parameters[0].defaultValue == nil else {
                throw error("expected an internal String method with one required Int argument and a String result")
            }
            info.directStringMethod = true
        }
        if fn.kind == .deinitializer {
            // Only the destroying entry can invoke this body. It is never
            // a source-level method, even for a call from inside the class.
            guard case .object = owner, result == .void, parameters.isEmpty else {
                throw error("unsupported deinitializer")
            }
            functions.append(info)
            return
        }
        if fn.isThrowing && !decoder {
            guard case .object(let name) = result, classes[name] != nil else {
                throw error("throwing functions require a class result")
            }
        }
        let isOperator = fn.name.first.map { "+-*/%&!=<>^|~?".contains($0) } ?? false
        if isOperator {
            guard parameters.count == 2, result != .void, info.receiver == nil,
                  Binary(rawValue: fn.name) != nil || operators.contains(fn.name),
                  parameters.contains(where: { p in
                      if let owner { return p.type == owner }
                      if case .record = p.type { return true }
                      return false
                  }) else { throw error("invalid or undeclared binary operator '\(fn.name)'") }
        }
        for slot in overloads[fn.name] ?? [] {
            let other = functions[slot]
            if owner == other.owner, info.receiver == other.receiver,
               !compatible || other.result == info.result || fn.kind != .free || isOperator,
               parameters.elementsEqual(other.parameters, by: { $0.type == $1.type && $0.label == $1.label }) {
                throw error("duplicate declaration '\(fn.name)'")
            }
        }
        overloads[fn.name, default: []].append(functions.count)
        functions.append(info)
    }

    func declaration(_ slot: Int) throws -> Declaration {
        let info = functions[slot]
        var args = info.directStringMethod ? [] : info.receiver.map(lanes) ?? []
        for p in info.parameters { args += lanes(p.type) }
        if info.directStringMethod { args += lanes(.string) }
        if info.owner == .fixedInteger || info.stringExtension != nil || info.errorRequirement != nil {
            args += [.nativeUInt, .nativeUInt]
        }
        let results = (info.mutates ? lanes(info.receiver!) : []) + lanes(info.result)
        guard args.count <= 512, results.count <= 512 else {
            throw info.tree.file.error(info.function.offset, "function exceeds value calling convention limits")
        }
        var signature = Signature(parameters: args, result: results.first ?? .void,
                                  moreResults: Array(results.dropFirst()))
        if info.importedPredicate != nil { signature.context = .method }
        if info.stringExtension != nil || info.asyncForward != nil { signature.swiftString = info.result == .string }
        if info.errorRequirement != nil {
            signature.swiftOptional = info.result.payload == .scalar(.nativeInt)
            signature.nullableResult = info.result.payload == .string
        }
        if info.synchronousThrows {
            signature.swiftError = true
            signature.moreResults.append(.nativeUInt)
        }
        let name = info.function.name
        let freeCount = overloads[name]?.count { functions[$0].owner == nil }
        let exported = info.owner == nil && freeCount == 1 && (name.first?.isLetter == true || name.first == "_")
        return Declaration(function: info.function, signature: signature,
                           linkName: exported ? nil : "$ftls\(slot)_\(info.owner?.name ?? "global")_\(name)")
    }
}

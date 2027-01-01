import FTLSCore

/// The internal Swift ABI of an indirect, immutable POD record. A leading
/// Bool provides the spare values for Optional. All remaining fields have
/// word alignment and use one word per Int, including those in tuples.
struct DescribedPOD: Sendable {
    struct Stored: Sendable {
        let name: String
        let getter: String
        let typeRef: String
        let word: Int
        let width: Int
    }

    let name: String
    let prefix: String
    let fields: [Stored]
    let words: Int
    let description: String
    let initializer: String
    let inputs: [Scalar]
    let consumed: [Int]

    init?(_ record: Record, in tree: FileTree, module: String) {
        name = record.name
        guard isIdentifier(name), !tree.publicNominals.contains(name), !tree.privateNominals.contains(name),
              !record.equatable, record.hasInitializer, record.fields.count <= 16,
              let stem = SwiftSymbol.recordContext(module: module, name: name),
              let getter = SwiftSymbol.recordContext(module: module, name: name, member: "description") else { return nil }
        prefix = stem
        description = getter + "SSvg"
        var stored: [Stored] = []
        var next = 0
        for field in record.fields {
            let property = tree.text(field)
            let parts = tree.children(field)
            guard tree[field].kind == .constant, tree.restrictions[Int(tree[field].offset)] == nil,
                  parts.count == 1, let type = parts.first, isIdentifier(property), property != "description",
                  let member = SwiftSymbol.recordContext(module: module, name: name, member: property) else { return nil }
            let spelling = tree.text(type)
            let typeRef: String, suffix: String, width: Int
            if next == 0 {
                guard spelling == "Bool" else { return nil }
                typeRef = "Sb"
                suffix = typeRef
                width = 1
            } else if spelling == "Int" {
                typeRef = "Si"
                suffix = typeRef
                width = 1
            } else {
                guard let ref = SwiftSymbol.integerPair(spelling),
                      let encoded = SwiftSymbol.integerPair(spelling, context: [module, name, property]) else { return nil }
                typeRef = ref
                suffix = encoded
                width = 2
            }
            stored.append(Stored(name: property, getter: member + suffix + "vg", typeRef: typeRef, word: next, width: width))
            next += width
        }
        guard (5...16).contains(next) else { return nil }
        fields = stored
        words = next

        let members = tree.functions.filter { $0.owner == record.name }
        guard members.count == 2, members.allSatisfy({
            !$0.isAsync && !$0.isThrowing && !$0.isPublic && $0.mainActorOffset == nil && tree.restrictions[$0.offset] == nil
        }), members.contains(where: { $0.kind == .getter && $0.name == "description" && $0.result == "String" }),
        let constructor = members.first(where: { $0.kind == .initializer && $0.result == "Self?" }) else { return nil }
        var lanes: [Scalar] = [], arrays: [Int] = []
        var labels: [String] = [], types: [String] = []
        for parameter in constructor.parameters {
            let parts = tree.children(parameter)
            guard (1...2).contains(parts.count), let type = parts.first else { return nil }
            let spelling = tree.text(type)
            switch spelling {
            case "[String]":
                arrays.append(lanes.count)
                lanes.append(.nativeUInt)
            case "Int": lanes.append(.nativeInt)
            case "Bool": lanes.append(.bool)
            case "(Int,Int)": lanes += [.nativeInt, .nativeInt]
            default: return nil
            }
            types.append(spelling)
            labels.append(parts.dropFirst().first.map(tree.text) ?? "_")
        }
        guard (1...8).contains(lanes.count),
              let initName = SwiftSymbol.indirectInitializer(module: module, owner: name, labels: labels, types: types)
        else { return nil }
        initializer = initName
        inputs = lanes
        consumed = arrays
    }
}

/// Frozen records with a direct ABI up to four words and larger
/// managed records with an indirect result.
struct WordRecord: Codable, Equatable, Sendable {
    let name: String
    var enumParent: Bool?
    var factories: [String]?
    var parentName: String? { name.firstIndex(of: ".").map { String(name[..<$0]) } }
    var leafName: String { name.lastIndex(of: ".").map { String(name[name.index(after: $0)...]) } ?? name }
    let fields: [String]
    let mutable: UInt128
    let optional: UInt128
    let parameters: [Int]
    let managed: Managed?
    let coding: [Coding]
    let sendable: Bool
    let hashable: Bool
    let equatable: Bool
    // Interfaces through version 20 always described Codable records.
    var codable: Bool?
    var hasCoders: Bool { codable ?? true }
    var rawString: Bool?
    var members: [Member]?
    // The two independent Bool lanes share one i16 in Swift's direct ABI.
    struct BoolPair: Codable, Equatable, Sendable {
        let defaults: UInt128
        let trueDefaults: UInt128
    }
    var boolPair: BoolPair?
    // In a direct scalar aggregate, flags following a Double? share
    // its discriminator register. Private lanes remain independent.
    struct ScalarFlags: Codable, Equatable, Sendable {
        let booleans: UInt128
        let defaults: UInt128
        let trueDefaults: UInt128
    }
    var scalarFlags: ScalarFlags?

    struct Member: Codable, Equatable, Sendable {
        enum Form: Codable, Equatable, Sendable {
            case value, list, textGetter
            case pairInit, stringLookup(label: String, array: Bool)
            case factory([FactoryParameter]), maybeFactory([FactoryParameter]), staticUInt16, renderText
            case recordInt, recordDouble, recordText, recordBool, predicate(String)
            case datedPredicate(first: String, type: String, second: String)
            case recordQuery(first: String, type: String, second: String)
            case staticText, constant, staticString, staticStrings
            case stringFunction(labels: [String], predicate: Bool)
            case optionalStringPair(label: String, first: String, second: String)
            case staticInt64, staticIntegers(words: Int), staticBoolPair
            case indirectText, directText, optionalSelf, selfValue, optionalText
            case select(label: String, type: String, text: Bool)
            case testText, testWrapped(String, String), lookupWrapped(String, String, String)
            case sliceInit, listGetter(String), recordGetter(String), nestedText(String), textTransform, optionalTextTransform
            case integerText([String])
            case parse(label: String)
            case convert(type: String)
            case transform(label: String, item: String, enumeration: Bool)
            case applying(type: String)
            case query(labels: [String], result: String)
            case textMethod(label: String)
            case string(label: String, argument: String)
            case pair(label: String, type: String, first: String, second: String)
        }
        let name: String
        let form: Form

        init?(integerGetter info: Callable, owner: WordRecord) {
            let fn = info.function
            guard fn.kind == .typeGetter, fn.isPublic, info.tree.storedGetterOffsets.contains(fn.offset),
                  owner.integerLayout || owner.boolPair != nil else { return nil }
            name = fn.name
            if owner.boolPair != nil {
                guard info.result == .record(owner.name) else { return nil }
                form = .staticBoolPair
            } else if info.result == .scalar(.i64) { form = .staticInt64 }
            else if info.result == .record(owner.name) { form = .staticIntegers(words: owner.words) }
            else { return nil }
        }

        var staticWords: Int? {
            switch form {
            case .staticInt64, .staticUInt16: 1
            case .staticIntegers(let words): words
            default: nil
            }
        }

        init(storedList: String) {
            name = storedList
            form = .list
        }

        init(staticString: String, array: Bool) {
            name = staticString
            form = array ? .staticStrings : .staticString
        }

        init(recordText: String) {
            name = recordText
            form = .recordText
        }

        init?(pair info: Callable, array: Bool) {
            guard info.function.isPublic, !info.function.isThrowing, info.parameters.count == 1,
                  let p = info.parameters.first, p.type == .string, p.defaultValue == nil else { return nil }
            name = info.function.name
            if info.initializer, !array, p.label == "_", info.result == info.owner {
                form = .pairInit
            } else if info.function.kind == .method, p.label != "_", info.result == .optional(.string) {
                form = .stringLookup(label: p.label, array: array)
            } else { return nil }
        }

        var returnsRecord: Bool {
            if case .recordGetter = form { return true }
            return false
        }

        var isCollectionOrRecordGetter: Bool {
            if returnsRecord { return true }
            if case .listGetter = form { return true }
            return false
        }

        var arrayExtension: Bool {
            if case .stringLookup(_, true) = form { return true }
            return false
        }

        init(constant: String) {
            name = constant
            form = .constant
        }

        init?(_ info: Callable, owner: String) {
            name = info.function.name
            switch info.function.kind {
            case .getter where info.result == .string: form = .textGetter
            case .method where info.result == .string && info.parameters.count == 1 &&
                info.parameters[0].type == .collection(owner, keyed: false) && info.parameters[0].defaultValue == nil:
                form = .textMethod(label: info.parameters[0].label)
            case .typeGetter where info.result == .record(owner): form = .value
            case .typeGetter where info.result == .collection(owner, keyed: false): form = .list
            case .method, .typeMethod:
                guard info.parameters.count == 1, let parameter = info.parameters.first,
                      parameter.defaultValue == nil else { return nil }
                if info.function.kind == .method, info.result == .string, case .record(let type) = parameter.type {
                    form = .string(label: parameter.label, argument: type)
                } else if info.function.kind == .typeMethod, parameter.type == .string,
                          case .tuple(let parts) = info.result, parts.count == 2,
                          case .record(let type) = parts[0].type, parts[1].type == .optional(.record(owner)),
                          let first = parts[0].label, let second = parts[1].label {
                    form = .pair(label: parameter.label, type: type, first: first, second: second)
                } else { return nil }
            default: return nil
            }
        }

        init?(_ info: Callable, record: WordRecord, records: [String: WordRecord]) {
            name = info.function.name
            if info.function.kind == .typeGetter, info.result == .string,
               info.tree.storedGetterOffsets.contains(info.function.offset), record.directStringLists {
                form = .staticString
                return
            }
            if info.function.kind == .typeGetter, info.result == .array(.string),
               info.tree.storedGetterOffsets.contains(info.function.offset),
               record.parentName == nil, record.managed != nil, !record.directTagList {
                form = .staticStrings
                return
            }
            if record.scalarFlags != nil {
                guard info.function.kind == .getter, !info.function.isThrowing,
                      info.parameters.isEmpty, info.result == .bool else { return nil }
                form = .recordBool
                return
            }
            if record.parentName == nil, record.managed != nil, record.embedded == nil,
               info.function.kind == .typeMethod, !info.function.isThrowing,
               (1...2).contains(info.parameters.count),
               info.parameters.allSatisfy({ $0.type == .string && $0.defaultValue == nil }),
               info.result == .bool || info.result == .string {
                form = .stringFunction(labels: info.parameters.map(\.label), predicate: info.result == .bool)
                return
            }
            if info.function.kind == .typeMethod, info.function.isPublic, !info.function.isThrowing,
               info.parameters.count == 1, let arg = info.parameters.first, arg.type == .string,
               arg.defaultValue == nil {
                if arg.label == "_", info.result == .optional(.string) {
                    form = .optionalTextTransform
                    return
                }
                if record.parentName == nil, let (first, second) = SwiftSymbol.optionalStringPair(info.result.name) {
                    form = .optionalStringPair(label: arg.label, first: first, second: second)
                    return
                }
            }
            if info.function.kind == .typeMethod, info.function.isPublic, !info.function.isThrowing,
               (1...2).contains(info.parameters.count), info.result == .optional(.string),
               info.parameters.allSatisfy({ $0.type == .scalar(.nativeInt) && $0.defaultValue == nil }) {
                form = .integerText(info.parameters.map(\.label))
                return
            }
            if record.hasRequiredNested, info.function.isPublic, !info.function.isThrowing {
                let arg = info.parameters.first
                if info.function.kind == .getter, case .collection(let type, false) = info.result,
                   record.lists.contains(where: { $0.element == type }), type.hasPrefix(record.name + ".") {
                    form = .listGetter(type)
                    return
                }
                if info.function.kind == .typeGetter, info.result == .string,
                   info.tree.storedGetterOffsets.contains(info.function.offset) {
                    form = .staticString
                    return
                }
                if info.parameters.count == 1, arg?.label == "_", arg?.defaultValue == nil {
                    if info.initializer, info.result == .optional(.record(record.name)), arg?.type == .string {
                        form = .parse(label: "_")
                        return
                    }
                    if info.function.kind == .typeMethod && info.result == .string {
                        if arg?.type == .string { form = .textTransform; return }
                        if case .record(let child) = arg?.type, child == record.embedded?.type, records[child]?.nestedParser == true {
                            form = .nestedText(child)
                            return
                        }
                    }
                }
            }
            if info.function.kind == .getter, info.function.isPublic, !info.function.isThrowing,
               info.parameters.isEmpty, case .record(let type) = info.result, let output = records[type],
               Self.canReturnRecord(record, output) {
                form = .recordGetter(type)
                return
            }
            if record.usesTable, record.indirect, record.internalWords <= 240, info.function.isPublic,
               !info.function.isThrowing {
                let args = info.parameters
                let unlabeledMethod = info.function.kind == .method && args.first?.label == "_" && args.first?.defaultValue == nil
                if unlabeledMethod, args.count == 1, info.result == .bool, args[0].type == .string {
                    form = .testText
                    return
                }
                let hasArrayDictionary = record.lists.contains(where: \.arrayValues)
                if hasArrayDictionary, info.function.kind == .getter, case .collection(let type, false) = info.result, records[type] != nil {
                    form = .listGetter(type)
                    return
                }
                if hasArrayDictionary, unlabeledMethod {
                    if args.count == 2, args[1].label != "_" {
                        if info.result == .bool, args[0].type == .string,
                           case .optional(.record(let type)) = args[1].type, records[type]?.rawString == true,
                           let fallback = args[1].defaultValue, info.tree.text(fallback) == "nil" {
                            form = .testWrapped(args[1].label, type)
                            return
                        }
                        if case .optional(.record(let type)) = args[0].type, records[type]?.rawString == true,
                           args[1].type == .string, args[1].defaultValue == nil,
                           case .optional(.record(let result)) = info.result, let output = records[result],
                           output.indirect, output.isString(0), !output.isNullableString(0), output.internalWords <= 240 {
                            form = .lookupWrapped(args[1].label, type, result)
                            return
                        }
                    }
                }
            }
            let directFactory = record.directTagList && info.function.kind == .typeMethod && info.result == .record(record.name)
            if (record.usesTable || directFactory) && !info.function.isThrowing {
                if info.function.kind == .typeGetter, info.result == .scalar(.u16),
                   info.tree.storedGetterOffsets.contains(info.function.offset) {
                    form = .staticUInt16
                    return
                }
                if info.function.kind == .method && info.parameters.isEmpty && info.result == .string {
                    form = .renderText
                    return
                }
                if info.function.kind == .typeMethod && info.result.payload == .record(record.name) {
                    let args = info.parameters.compactMap { FactoryParameter($0, in: info.tree, records: records) }
                    guard args.count == info.parameters.count else { return nil }
                    form = info.result == .record(record.name) ? .factory(args) : .maybeFactory(args)
                    return
                }
            }
            if info.function.kind == .method, !info.function.isThrowing,
               info.parameters.count == 2, info.parameters.allSatisfy({ $0.defaultValue == nil && $0.label != "_" }),
               case .record(let type) = info.parameters[0].type,
               let input = records[type], input.indirect, record.indirect,
               record.internalWords + input.internalWords <= 244,
               record.tags.allSatisfy({ $0.nullable != true }) {
                let first = info.parameters[0].label, second = info.parameters[1].label
                if info.parameters[1].type == .string && info.result == .optional(.string) && input.usesTable {
                    form = .recordQuery(first: first, type: type, second: second)
                } else if info.parameters[1].type == .date && info.result == .bool && record.dateMask != nil && record.usesTable && input.packed {
                    form = .datedPredicate(first: first, type: type, second: second)
                } else { return nil }
                return
            }
            if info.function.kind == .getter, info.function.name != "id" || record.identity == nil,
               record.usesTable, record.indirect, record.internalWords <= 248,
               info.parameters.isEmpty, !info.function.isThrowing {
                if info.result == .scalar(.f64) { form = .recordDouble; return }
                if info.result == .string { form = .recordText; return }
                if info.result == .bool { form = .recordBool; return }
            }
            if record.compactTextReceiver, info.function.kind == .getter, !info.function.isThrowing,
               info.parameters.isEmpty, info.result == .string {
                form = .recordText
                return
            }
            guard record.embedded != nil, info.parameters.allSatisfy({ $0.defaultValue == nil }) else { return nil }
            if record.indirect && record.usesTable && record.internalWords <= 248 && !info.function.isThrowing {
                if info.function.kind == .getter && info.result == .string &&
                    (info.function.name != "id" || record.identity == nil) {
                    form = .recordText
                    return
                }
                if info.function.kind == .getter && info.result == .scalar(.nativeInt) {
                    form = .recordInt
                    return
                }
                if info.function.kind == .getter && info.result == .bool {
                    form = .recordBool
                    return
                }
                if info.function.kind == .method, info.result == .bool, info.parameters.count == 1,
                   let p = info.parameters.first, p.label == "_", case .record(let type) = p.type,
                   records[type] == nil {
                    form = .predicate(type)
                    return
                }
            }
            guard let first = info.parameters.first else { return nil }
            switch info.function.kind {
            case .typeMethod where info.parameters.count == 1:
                if first.type == .string, first.label == "_", info.result == .string {
                    form = .staticText
                } else if first.type == .collection(record.name, keyed: false),
                          case .collection(let type, keyed: false) = info.result {
                    form = .transform(label: first.label, item: type, enumeration: records[type] == nil)
                } else { return nil }
            case .method:
                if info.result == .record(record.name), info.parameters.count == 1, first.label == "_",
                   case .optional(.record(let type)) = first.type {
                    form = .applying(type: type)
                } else if info.parameters.count <= 2, info.parameters.allSatisfy({ $0.type == .optional(.string) }),
                          case .optional(let type) = info.result {
                    form = .query(labels: info.parameters.map(\.label), result: type.name)
                } else { return nil }
            default: return nil
            }
        }

        init?(indirect info: Callable, owner: WordRecord, records: [String: WordRecord]) {
            if owner.nestedParser, info.function.isPublic, !info.function.isThrowing {
                name = info.function.name
                if info.initializer, info.result == .optional(.record(owner.name)),
                   info.parameters.map(\.type) == [.substring], info.parameters[0].label == "_" {
                    form = .sliceInit
                    return
                }
                if info.function.kind == .getter && info.result == .string { form = .indirectText; return }
                return nil
            }
            if owner.optionalTextReceiver, info.function.isPublic, !info.function.isThrowing,
               info.function.kind == .getter, info.result == .optional(.string) {
                name = info.function.name
                form = .optionalText
                return
            }
            guard owner.stringLayout || owner.singleString, info.function.isPublic, !info.function.isThrowing,
                  info.parameters.allSatisfy({ $0.defaultValue == nil }) else { return nil }
            let fn = info.function
            name = fn.name
            let optionalSelf = ValueType.optional(.record(owner.name))
            switch fn.kind {
            case .getter where fn.name != "id" || owner.identity == nil:
                if info.result == .string { form = owner.singleString ? .directText : .indirectText }
                else if info.result == .record(owner.name) && owner.indirect { form = .selfValue }
                else if info.result == optionalSelf && owner.indirect { form = .optionalSelf }
                else { return nil }
            case .typeGetter where owner.indirect && info.result == .string && info.tree.storedGetterOffsets.contains(fn.offset):
                form = .staticString
            case .method where owner.indirect && info.parameters.count == 1:
                let arg = info.parameters[0]
                guard case .record(let type) = arg.type,
                      info.result == optionalSelf || info.result == .optional(.string) else { return nil }
                form = .select(label: arg.label, type: type, text: info.result == .optional(.string))
            case .initializer where info.parameters.count == 1:
                let arg = info.parameters[0]
                if info.result == optionalSelf, arg.type == .string, arg.label != "_" || owner.parsingOnly == true {
                    form = .parse(label: arg.label)
                } else if owner.indirect, info.result == .record(owner.name), arg.label == "_",
                          case .record(let type) = arg.type, type != owner.name, records[type]?.stringLayout == true,
                          owner.labels != ["_"] {
                    form = .convert(type: type)
                } else { return nil }
            default: return nil
            }
        }

        var storedLiteral: Bool { form == .staticString || form == .staticStrings }
        var usesStringLayout: Bool {
            switch form {
            case .sliceInit, .staticString, .indirectText, .optionalSelf, .selfValue, .optionalText, .select, .parse, .convert: true
            default: false
            }
        }

        var factoryArguments: [FactoryParameter]? {
            switch form {
            case .factory(let args), .maybeFactory(let args): args
            default: nil
            }
        }
        var directOptionalText: Bool {
            switch form {
            case .optionalTextTransform, .integerText, .optionalStringPair: true
            default: false
            }
        }
        var typeMember: Bool {
            switch form {
            case .factory, .maybeFactory, .staticUInt16: true
            default: false
            }
        }
        private static func canReturnRecord(_ owner: WordRecord, _ result: WordRecord) -> Bool {
            owner.name != result.name && [owner, result].allSatisfy {
                $0.parentName == nil && $0.indirect && $0.managed != nil && $0.packed &&
                    !$0.hasPayload && $0.internalWords <= 240
            }
        }

        var readsRecord: Bool {
            switch form {
            case .testText, .testWrapped, .listGetter, .datedPredicate, .renderText, .recordText, .recordInt, .recordDouble, .recordBool, .predicate: true
            default: false
            }
        }
        var wrapsReceiver: Bool {
            switch form {
            case .testText, .testWrapped, .lookupWrapped, .recordGetter, .sliceInit, .listGetter, .nestedText, .datedPredicate, .renderText, .recordQuery, .recordText, .recordInt, .recordDouble, .recordBool, .predicate, .applying, .query, .indirectText, .optionalSelf, .selfValue, .optionalText, .select, .parse, .convert: true
            default: false
            }
        }

        func valid(owner: WordRecord, records: [WordRecord], enums: [ModuleInterface.RawEnum]) -> Bool {
            switch form {
            case .pairInit, .stringLookup: return owner.stringPair
            case .convert(let type): return type != owner.name && owner.stringLayout && records.contains { $0.name == type && $0.stringLayout }
            case .renderText: return owner.indirect && owner.usesTable
            case .maybeFactory(let args):
                return owner.usesTable && owner.isString(0) && !owner.isNullableString(0) &&
                    args.count <= 16 && args.allSatisfy { $0.valid(records: records, enums: enums) }
            case .staticUInt16: return owner.usesTable
            case .factory(let args):
                return (owner.usesTable || owner.directTagList) && args.count <= 16 && args.allSatisfy { $0.valid(records: records, enums: enums) }
            case .datedPredicate(_, let type, _):
                return owner.dateMask != nil && owner.indirect && owner.usesTable && records.contains {
                    $0.name == type && $0.indirect && $0.packed && owner.internalWords + $0.internalWords <= 244
                }
            case .recordQuery(_, let type, _):
                return owner.indirect && owner.tags.allSatisfy({ $0.nullable != true }) && records.contains {
                    $0.name == type && $0.usesTable && owner.internalWords + $0.internalWords <= 244
                }
            case .recordBool where owner.scalarFlags != nil: return true
            case .recordText where owner.compactTextReceiver: return true
            case .stringFunction(let labels, _):
                return owner.parentName == nil && owner.managed != nil && owner.embedded == nil &&
                    (1...2).contains(labels.count) && labels.allSatisfy(isIdentifier)
            case .recordText, .recordInt, .recordDouble, .recordBool, .predicate:
                return owner.usesTable && owner.indirect && owner.internalWords <= 248
            case .directText: return owner.singleString
            case .parse: return owner.stringLayout || owner.singleString || owner.hasRequiredNested
            case .sliceInit: return owner.nestedParser
            case .optionalTextTransform: return true
            case .optionalStringPair(let label, let first, let second):
                return owner.parentName == nil && isIdentifier(label) && first != second &&
                    [first, second].allSatisfy { isIdentifier($0) && $0 != "_" }
            case .integerText(let labels): return (1...2).contains(labels.count) && labels.allSatisfy(isIdentifier)
            case .textTransform: return owner.hasRequiredNested
            case .nestedText(let child): return owner.hasRequiredNested && owner.embedded?.type == child &&
                records.contains { $0.name == child && $0.nestedParser }
            case .testText: return owner.usesTable && owner.indirect
            case .testWrapped(_, let type): return owner.usesTable && owner.indirect && records.contains { $0.name == type && $0.rawString == true }
            case .lookupWrapped(_, let type, let result):
                return owner.usesTable && owner.indirect && records.contains { $0.name == type && $0.rawString == true } &&
                    records.contains { $0.name == result && $0.indirect && $0.isString(0) && !$0.isNullableString(0) }
            case .recordGetter(let type):
                return records.contains { $0.name == type && Self.canReturnRecord(owner, $0) }
            case .listGetter(let type): return owner.usesTable && owner.indirect && records.contains { $0.name == type }
            case .indirectText: return owner.stringLayout || owner.nestedParser
            case .staticString: return owner.stringLayout || owner.hasRequiredNested || owner.directStringLists
            case .staticStrings: return owner.parentName == nil && owner.managed != nil && !owner.directTagList
            case .optionalText: return owner.optionalTextReceiver
            case .optionalSelf, .selfValue, .select: return owner.stringLayout
            case .staticInt64: return owner.integerLayout
            case .staticIntegers(let words): return owner.integerLayout && words == owner.words
            case .staticBoolPair: return owner.boolPair != nil
            case .constant: return owner.integerDefault == name
            case .staticText: return owner.embedded != nil
            case .transform(_, let type, let tag):
                return owner.embedded != nil && (tag ? enums.contains { $0.name == type } : records.contains { $0.name == type })
            case .applying(let type):
                return owner.embedded != nil && records.contains { $0.name == type && $0.rawString == true }
            case .query(let labels, let type):
                return owner.embedded != nil && (1...2).contains(labels.count) &&
                    (type == "Bool" || type == "String" || records.contains {
                        $0.name == type && $0.indirect && $0.packed && $0.embedded == nil &&
                        $0.nested == nil && $0.isString(0) && !$0.isNullableString(0)
                    })
            case .value: return owner.directTagList || owner.rawString == true
            default: return takesPair ? owner.directPair : owner.rawString == true
            }
        }

        var takesPair: Bool {
            switch form {
            case .textGetter, .textMethod: true
            default: false
            }
        }

        var enumType: String? {
            switch form {
            case .staticBoolPair, .staticStrings, .stringFunction, .optionalStringPair: nil
            case .select(_, let type, _), .predicate(let type): type
            case .testText, .testWrapped, .lookupWrapped, .recordGetter, .sliceInit, .listGetter, .nestedText, .textTransform, .optionalTextTransform, .integerText, .pairInit, .stringLookup, .convert, .indirectText, .directText, .optionalSelf, .selfValue, .optionalText, .staticString, .parse, .staticInt64, .staticIntegers: nil
            case .datedPredicate, .renderText, .factory, .maybeFactory, .staticUInt16, .recordQuery, .recordInt, .recordDouble, .recordBool, .recordText, .value, .list, .textGetter, .textMethod, .staticText, .constant, .transform, .applying, .query: nil
            case .string(_, let type), .pair(_, let type, _, _): type
            }
        }

        func declaration(owner: String) -> String {
            let base = "`\(name)`"
            switch form {
            case .convert(let type): return "  public init(_ value: `\(type)`)\n"
            case .testText: return "  public func \(base)(_ value: Swift.String) -> Swift.Bool\n"
            case .testWrapped(let label, let type): return "  public func \(base)(_ value: Swift.String, `\(label)` other: `\(type)`? = nil) -> Swift.Bool\n"
            case .lookupWrapped(let label, let type, let result): return "  public func \(base)(_ value: `\(type)`?, `\(label)` other: Swift.String) -> `\(result)`?\n"
            case .sliceInit: return "  public init?(_ value: Swift.Substring)\n"
            case .recordGetter(let type): return "  public var \(base): `\(type)` { get }\n"
            case .listGetter(let type): return "  public var \(base): [\(type)] { get }\n"
            case .nestedText(let type): return "  public static func \(base)(_ value: \(type)) -> Swift.String\n"
            case .integerText(let labels):
                let arguments = labels.enumerated().map { i, label in
                    (label == "_" ? "_" : "`\(label)`") + " p\(i): Swift.Int"
                }
                return "  public static func \(base)(" + arguments.joined(separator: ", ") + ") -> Swift.String?\n"
            case .optionalTextTransform: return "  public static func \(base)(_ value: Swift.String) -> Swift.String?\n"
            case .optionalStringPair(let label, let first, let second):
                let argument = label == "_" ? "_" : "`\(label)`"
                return "  public static func \(base)(\(argument) value: Swift.String) -> " +
                    "(`\(first)`: Swift.String, `\(second)`: Swift.String)?\n"
            case .textTransform: return "  public static func \(base)(_ value: Swift.String) -> Swift.String\n"
            case .pairInit: return "  public init(_ value: Swift.String)\n"
            case .stringLookup(let label, _): return "  public func \(base)(`\(label)` value: Swift.String) -> Swift.String?\n"
            case .parse("_"): return "  public init?(_ value: Swift.String)\n"
            case .parse(let label): return "  public init?(`\(label)` value: Swift.String)\n"
            case .staticString: return "  public static let \(base): Swift.String\n"
            case .staticStrings: return "  public static let \(base): [Swift.String]\n"
            case .staticUInt16: return "  public static var \(base): Swift.UInt16 { get }\n"
            case .renderText: return "  public func \(base)() -> Swift.String\n"
            case .factory(let args), .maybeFactory(let args):
                let suffix = form == .factory(args) ? "" : "?"
                let parameters = args.enumerated().map { index, arg in
                    let label = arg.label == "_" ? "_" : "`" + arg.label + "`"
                    return label + " p" + String(index) + ": " + arg.spelling + (arg.fallback.map { " = " + $0.rawValue } ?? "")
                }
                return "  public static func \(base)(" + parameters.joined(separator: ", ") + ") -> `\(owner)`" + suffix + "\n"
            case .datedPredicate(let first, let type, let second):
                return "  public func \(base)(`\(first)` input: `\(type)`, `\(second)` date: FoundationEssentials.Date) -> Swift.Bool\n"
            case .recordQuery(let first, let type, let second):
                return "  public func \(base)(`\(first)` input: `\(type)`, `\(second)` text: Swift.String) -> Swift.String?\n"
            case .recordDouble: return "  public var \(base): Swift.Double { get }\n"
            case .recordInt: return "  public var \(base): Swift.Int { get }\n"
            case .recordBool: return "  public var \(base): Swift.Bool { get }\n"
            case .predicate(let type): return "  public func \(base)(_ value: `\(type)`) -> Swift.Bool\n"
            case .recordText, .indirectText, .directText: return "  public var \(base): Swift.String { get }\n"
            case .selfValue: return "  public var \(base): `\(owner)` { get }\n"
            case .optionalText: return "  public var \(base): Swift.String? { get }\n"
            case .optionalSelf: return "  public var \(base): `\(owner)`? { get }\n"
            case .select(let label, let type, let text):
                let arg = label == "_" ? "_" : "`\(label)`"
                let result = text ? "Swift.String" : "`\(owner)`"
                return "  public func \(base)(\(arg) value: `\(type)`) -> \(result)?\n"
            case .staticInt64: return "  public static var \(base): Swift.Int64 { get }\n"
            case .staticIntegers, .staticBoolPair: return "  public static var \(base): `\(owner)` { get }\n"
            case .constant: return "  public static var \(base): Swift.Int { get }\n"
            case .staticText: return "  public static func \(base)(_ text: Swift.String) -> Swift.String\n"
            case .stringFunction(let labels, let predicate):
                let arguments = labels.enumerated().map { i, label in
                    let name = label == "_" ? "_" : "`\(label)`"
                    return "\(name) p\(i): Swift.String"
                }
                let result = predicate ? "Swift.Bool" : "Swift.String"
                return "  public static func \(base)(" + arguments.joined(separator: ", ") + ") -> \(result)\n"
            case .transform(let label, let item, _):
                return "  public static func \(base)(\(label == "_" ? "_" : "`\(label)`") values: [`\(owner)`]) -> [`\(item)`]\n"
            case .applying(let type): return "  public func \(base)(_ item: `\(type)`?) -> `\(owner)`\n"
            case .query(let labels, let result):
                let args = labels.enumerated().map { i, label in
                    (label == "_" ? "_" : "`\(label)`") + " p\(i): Swift.String?"
                }.joined(separator: ", ")
                let output = result == "Bool" || result == "String" ? "Swift." + result : "`\(result)`"
                return "  public func \(base)(\(args)) -> \(output)?\n"
            case .textGetter: return "  public var \(base): Swift.String { get }\n"
            case .textMethod(let label):
                return "  public func \(base)(`\(label)` items: [`\(owner)`]) -> Swift.String\n"
            case .value: return "  public static var \(base): `\(owner)` { get }\n"
            case .list: return "  public static var \(base): [`\(owner)`] { get }\n"
            case .string(let label, let type):
                return "  public func \(base)(`\(label)` p: `\(type)`) -> Swift.String\n"
            case .pair(let label, let type, let first, let second):
                return "  public static func \(base)(`\(label)` p: Swift.String) -> " +
                    "(`\(first)`: `\(type)`, `\(second)`: `\(owner)`?)\n"
            }
        }
    }

    var integerLayout: Bool {
        parentName == nil && managed == nil && boolPair == nil && optional == 0 && (1...4).contains(words)
    }

    var singleString: Bool {
        parentName == nil && rawString != true && wrapper == nil && fields.count == 1 &&
            isString(0) && !isNullableString(0)
    }

    var nestedParser: Bool {
        parentName != nil && enumParent != true && indirect && isString(0) && !isNullableString(0) &&
            !packed && internalWords <= 8 && fields.indices.allSatisfy { isString($0) || spelling($0) == "Int" }
    }
    var hasRequiredNested: Bool {
        embedded?.required == true && embedded?.index == 0 && embedded?.type.hasPrefix(name + ".") == true &&
            usesTable && internalWords <= 240
    }

    // The record_borrow helper accepts both relocated tables and compact
    // field codes. Double? expands into a presence bit and an FP argument.
    var compactTextReceiver: Bool {
        parentName == nil && indirect && !usesTable && managed != nil && packed &&
            fields.indices.allSatisfy { isString($0) || isBool($0) || isOptionalDouble($0) || spelling($0) == "Int" }
    }

    // Optional String getters return three private lanes. The receiver
    // can include byte-sized flags and words interleaved with Strings.
    var optionalTextReceiver: Bool {
        if stringLayout || scalarFlags != nil || directStringLists { return true }
        if embedded != nil && usesTable && indirect && internalWords <= 240 { return true }
        return indirect && parentName == nil && isString(0) && !isNullableString(0) && internalWords <= 240 &&
            fields.indices.allSatisfy { isString($0) || isList($0) || isBool($0) || spelling($0) == "Int" }
    }

    var stringLayout: Bool {
        indirect && parentName == nil && isString(0) && !isNullableString(0) &&
            fields.indices.allSatisfy { isString($0) || isList($0) }
    }

    var nested: Nested?
    struct PresenceFlag: Codable, Equatable {
        let index: Int
        let name: String

        // Recognize a public Bool backed by private optional storage.
        // Assigning false removes the key from synthesized encodings.
        init?(index: Int, field: String, owner: String, tree: FileTree) {
            let accessors = tree.readWriteProperties.filter { $0.owner == owner }
            guard accessors.count == 1, let fn = accessors.first, fn.isPublic, fn.kind == .getter,
                  fn.result == "Bool", field != "newValue" else { return nil }
            let blocks = Array(tree.children(fn.body))
            guard blocks.count == 2, tree.children(blocks[0]).count == 1, tree.children(blocks[1]).count == 1,
                  let get = tree.children(blocks[0]).first, let set = tree.children(blocks[1]).first,
                  tree[get].kind == .binary, tree.text(get) == "==",
                  tree[set].kind == .assign, tree.text(set) == "=" else { return nil }
            let test = Array(tree.children(get)), assignment = Array(tree.children(set))
            func reference(_ node: NodeID, _ value: String) -> Bool {
                tree[node].kind == .reference && tree.text(node) == value
            }
            guard test.count == 2, assignment.count == 2, reference(test[0], field),
                  tree[test[1]].kind == .boolean, tree.text(test[1]) == "true",
                  reference(assignment[0], field), tree[assignment[1]].kind == .conditional else { return nil }
            let choice = Array(tree.children(assignment[1]))
            guard choice.count == 3, reference(choice[0], "newValue"),
                  tree[choice[1]].kind == .boolean, tree.text(choice[1]) == "true",
                  reference(choice[2], "nil") else { return nil }
            self.index = index
            self.name = fn.name
        }
    }
    var presenceFlag: PresenceFlag?
    var storedDefaults: UInt128?
    var optionalBooleans: UInt128?
    var additionalTags: [Nested]?
    var tags: [Nested] { nested.map { [$0] + (additionalTags ?? []) } ?? [] }
    func tagField(_ index: Int) -> Nested? {
        if nested?.index == index { return nested }
        return additionalTags?.first { $0.index == index }
    }
    var numeric: Numeric?
    var parsingOnly: Bool?
    // A memberwise initializer synthesized by Swift is internal even
    // when the type and every property are public.
    var internalMemberwise: Bool?
    var optionalDoubleParameter: Int?
    func inputSlot(_ index: Int) -> Int {
        slot(index) + ((optionalDoubleParameter ?? Int.max) < index ? 1 : 0)
    }
    var dateMask: UInt128?
    func isDate(_ i: Int) -> Bool { (dateMask ?? 0) & (1 << i) != 0 }
    var realMask: UInt128?
    var optionalRealMask: UInt128?
    var optionalInt64Mask: UInt128?
    var unsigned64Mask: UInt128?
    func isUInt64(_ i: Int) -> Bool { (unsigned64Mask ?? 0) & (1 << i) != 0 }
    struct ArrayDefault: Codable, Equatable, Sendable {
        let index: Int
        let values: [String]
        var valid: Bool {
            !values.isEmpty && values.allSatisfy { value in
                value.utf8.allSatisfy { (32...126).contains($0) && $0 != 34 && $0 != 92 }
            }
        }
    }
    var arrayDefault: ArrayDefault?
    var integerDefault: String?
    // Field index to the name of a public static let on this type.
    var storedArguments: [Int: String]?
    var defaultCase: String?
    var flagGetters: [String]?
    struct List: Codable, Equatable, Sendable {
        let index: Int
        let element: String
        var nullable: Bool?
        var dictionary: Bool?
        var arrayValues: Bool { dictionary == true && element != "String" }
        var enumeration: Bool?
    }
    struct Embedded: Codable, Equatable, Sendable {
        let index: Int
        let type: String
        let shape: Int
        let size: Int
        let lanes: Int
        // Direct integer payloads use a trailing nil byte. Indirect
        // managed children have a compact shape and spare references.
        var table: [UInt32]?
        var required: Bool?
        var floatingLanes: [Int]?
        // Required children historically began with a nonoptional String.
        // A different spare reference needs its actual byte offset.
        var spareOffset: Int?
        var flagSpare: Bool { table?.dropFirst(2).first == 18 }
        var directLists: Bool?
        var definingModule: String?

        // A field table is consumed by generated copy and destruction
        // routines. Verify its bounds before any private lane is used.
        var importedFields: [Int]? {
            guard definingModule != nil, required == true, shape == 0,
                  directLists == nil, spareOffset == nil, floatingLanes == [],
                  (33...2048).contains(size), (1...240).contains(lanes),
                  let table, (3...129).contains(table.count),
                  table[0] == table.count - 2, table[1] == size else { return nil }
            var offset = 0, words = 0, codes = [Int]()
            for entry in table.dropFirst(2) {
                let code = Int(entry & 255)
                if code != 1 { offset = (offset + 7) & ~7 }
                guard Int(entry >> 8) == offset else { return nil }
                switch code {
                case 0, 7: offset += 8; words += 1
                case 1: offset += 1; words += 1
                case 4: offset += 16; words += 2
                case 5: offset += 16; words += 3
                default: return nil
                }
                codes.append(code)
            }
            return codes.first == 4 && offset == size && words == lanes ? codes : nil
        }
        var direct: Bool { shape == 0 && table == nil }
        var inputWords: Int { lanes + (required == true ? 0 : 1) }
        var needsStoredInitialization: Bool {
            (0..<(shape & 15)).contains {
                let code = (shape >> (4 + 4 * $0)) & 15
                return code == 3 || code == 6 || code >= 11
            }
        }
        var tagList: Bool { size == 16 && lanes == 2 && shape == ((1 << 62) | 0x712) }
        var optionalShape: Int { (1 << 62) | 0x81 | (shape << 8) }
        func floating(_ lane: Int) -> Bool {
            if let floatingLanes { return floatingLanes.contains(lane) }
            var n = 1
            for i in 0..<(shape & 15) {
                let code = (shape >> (4 + i * 4)) & 15
                if lane == n { return code == 2 }
                if code == 3 && lane == n + 1 { return true }
                if (11...13).contains(code) { n += code - 9 }
                else { n += code == 5 ? 3 : [3, 4, 6, 9, 10].contains(code) ? 2 : 1 }
            }
            return false
        }
    }
    // Nonoptional all-String aggregates have an indirect Swift ABI.
    // ARC can operate on their consecutive String fields, while coding,
    // reflection and symbol names retain the original nominal type.
    struct StringFields: Codable, Equatable, Sendable {
        let index: Int
        let type: String
        let count: Int
        var shape: Int {
            var result = (1 << 62) | count
            for i in 0..<count { result |= 4 << (4 + 4 * i) }
            return result
        }
    }
    var stringFields: [StringFields]?
    func group(_ index: Int) -> StringFields? { stringFields?.first { $0.index == index } }
    func asGroup(at index: Int) -> StringFields? {
        guard (3...14).contains(fields.count), hasCoders, nullableStrings == 0, wrapper == nil,
              fields.indices.allSatisfy(isString) else { return nil }
        return StringFields(index: index, type: name, count: fields.count)
    }
    struct IntDefault: Codable, Equatable, Sendable {
        let index: Int
        let value: Int
    }
    var literalDefault: IntDefault?
    var otherIntegers: [IntDefault]?
    var defaultStrings: [Int: String]?
    var embedded: Embedded?
    var additionalEmbedded: [Embedded]?
    var children: [Embedded] { embedded.map { [$0] + (additionalEmbedded ?? []) } ?? [] }
    func embeddedField(_ i: Int) -> Embedded? {
        if let embedded, embedded.index == i { return embedded }
        return additionalEmbedded?.first { $0.index == i }
    }
    // The descriptor stores field codes followed by either a compact
    // child shape or a relative offset to a nested descriptor.
    var tableWords: [UInt32] {
        var result = [UInt32(storageCount), UInt32(size)]
        for field in storageFields {
            result.append(UInt32((field.offset << 8) | field.code))
        }
        if embedded != nil {
            result += Array(repeating: 0, count: 2 * storageCount)
            for child in children {
                let start = 2 + storageCount + child.index * 2
                if let table = child.table {
                    result[start] = UInt32(result.count)
                    result += table
                } else {
                    result[start] = UInt32(truncatingIfNeeded: child.shape)
                    result[start + 1] = UInt32(truncatingIfNeeded: child.shape >> 32)
                }
            }
        }
        return result
    }

    func embedding(at index: Int, required: Bool = false) -> Embedded? {
        if !required, directStringLists {
            return Embedded(index: index, type: name, shape: 0, size: size, lanes: internalWords,
                            table: tableWords, directLists: true)
        }
        if !required, scalarFlags != nil {
            // The first Bool encodes absence with 2. Mark that byte in
            // the nested layout, independently of the Double? tag.
            var table = tableWords
            table[2] = 18
            return Embedded(index: index, type: name, shape: 0, size: size, lanes: internalWords,
                            table: table, floatingLanes: [optional.trailingZeroBitCount + 2])
        }
        if usesTable || required {
            guard managed != nil, indirect, internalWords <= 240, size <= 2048 else { return nil }
            let spare: Int
            if !required, parentName != nil, !hasCoders, equatable,
               fields.indices.allSatisfy({ isString($0) || spelling($0) == "Int" || spelling($0) == "Int?" }),
               let first = fields.indices.first(where: { isString($0) && !isNullableString($0) }) {
                spare = offset(first) + 8
            } else if required, !hasCoders, parentName == nil, equatable,
               fields.indices.allSatisfy({ isString($0) || isList($0) }),
               let first = fields.indices.first(where: {
                   (isString($0) && !isNullableString($0)) || (isList($0) && !isOptionalList($0))
               }) {
                spare = offset(first) + (isList(first) ? 0 : 8)
            } else {
                guard hasCoders || (required && parentName != nil), isString(0), !isNullableString(0) else { return nil }
                spare = 8
            }
            var floats: [Int] = []
            var cursor = required ? 0 : 1
            for i in fields.indices {
                if let child = embeddedField(i) {
                    for lane in 0..<child.inputWords where child.floating(lane) { floats.append(cursor + lane) }
                    cursor += child.inputWords
                } else {
                    if isDouble(i) { floats.append(cursor) }
                    if isOptionalDouble(i) { floats.append(cursor + 1) }
                    cursor += payloadWords(i)
                    if isOptional(i) || isNullableString(i) || isOptionalTag(i) || isOptionalList(i) { cursor += 1 }
                }
            }
            return Embedded(index: index, type: name, shape: 0, size: size, lanes: internalWords,
                            table: tableWords, required: required ? true : nil, floatingLanes: floats,
                            spareOffset: spare == 8 ? nil : spare)
        }
        if managed == nil, optional == 0, (1...3).contains(fields.count), hasCoders {
            return Embedded(index: index, type: name, shape: 0, size: 8 * fields.count + 1, lanes: fields.count)
        }
        if numeric != nil, indirect, storageCount <= 12, optional != 0 {
            return Embedded(index: index, type: name, shape: shape, size: size + 1, lanes: internalWords)
        }
        // Four bits for the count and fourteen field codes fit below the packed marker at bit 62.
        guard storageCount <= 14, embedded == nil || embedded?.direct == true, indirect || directTagList,
              tags.allSatisfy({ $0.nullable != true }),
              fields.indices.contains(where: { (isList($0) && !isOptionalList($0)) || (isString($0) && !isNullableString($0)) }),
              (realMask ?? 0).nonzeroBitCount <= 8 else { return nil }
        return Embedded(index: index, type: name, shape: shape, size: size, lanes: internalWords)
    }
    // Imported children must fit the same indirect ABI as a local
    // required child. Preserve the provider's exact layout and metadata.
    func importedEmbedding(from module: String, at index: Int) -> Embedded? {
        guard parentName == nil, hasCoders, equatable, embedded == nil, stringFields == nil,
              wrapper == nil, !hasPayload, !tags.contains(where: { $0.definingModule != nil }),
              var child = embedding(at: index, required: true) else { return nil }
        child.definingModule = module
        return child.importedFields == nil ? nil : child
    }

    func isEmbedded(_ i: Int) -> Bool { embeddedField(i) != nil }
    var list: List?
    var additionalLists: [List]?
    var lists: [List] { list.map { [$0] + (additionalLists ?? []) } ?? [] }
    func arrayField(_ index: Int) -> List? {
        if list?.index == index { return list }
        return additionalLists?.first { $0.index == index }
    }
    // A wrapper shares String storage, but its nominal type must survive
    // reflection, method mangling and generic keyed coding.
    struct Wrapper: Codable, Equatable, Sendable {
        let index: Int
        let type: String
    }
    var wrapper: Wrapper?
    var initializerLabels: [String]?
    var labels: [String] { initializerLabels ?? parameters.map { fields[$0] } }
    var stringPair: Bool {
        fields.count == 2 && strings == 3 && nullableStrings == 0 &&
            parameters == [0, 1] && managed != nil && !hasCoders && !extended
    }
    var directPair: Bool {
        !hasCoders && fields.count == 2 && nested?.external == true && nested?.index == 0 &&
            wrapper?.index == 1 && nullableStrings == 2 && mutable == 0 &&
            parameters == [0, 1] && nested?.nullable != true
    }
    // Swift passes a byte discriminator followed by one owned Array reference.
    var directTagList: Bool {
        fields.count == 2 && parameters == [0, 1] && nested?.index == 0 &&
            nested?.external != true && nested?.nullable != true && additionalTags == nil &&
            list?.index == 1 && list?.nullable != true && list?.dictionary != true && additionalLists == nil &&
            managed != nil && strings == 0 && booleans == 0 && optional == 0 &&
            embedded == nil && wrapper == nil && stringFields == nil && numeric == nil &&
            coding.map(\.index) == [0, 1] && coding.allSatisfy { $0.key != nil && !$0.decodeDefault }
    }
    var directStringTag: Bool {
        !hasCoders && fields.count == 2 && strings == 1 && nullableStrings == 0 && wrapper == nil &&
            nested?.index == 1 && nested?.nullable != true && nested?.external != true && parameters == [0, 1]
    }
    // One String and one or two Arrays of String fit in x0...x3. A
    // standalone Bool may replace the second Array. Its byte sits at
    // the start of a lane, regardless of where it occurs in the record.
    private var directCollection: Bool {
        (2...3).contains(fields.count) && strings.nonzeroBitCount == 1 &&
            nullableStrings == 0 && optional == 0 &&
            lists.count + booleans.nonzeroBitCount == fields.count - 1 && lists.allSatisfy {
                $0.element == "String" && $0.nullable != true && $0.dictionary != true && $0.enumeration != true
            } && (strings | listMask | booleans) == (1 << fields.count) - 1 &&
            parentName == nil && nested == nil && embedded == nil && wrapper == nil &&
            stringFields == nil && numeric == nil && realMask == nil && unsigned64Mask == nil &&
            parameters == Array(fields.indices) && storedDefaults == nil &&
            coding.map(\.index) == parameters && coding.allSatisfy { $0.key != nil && !$0.decodeDefault }
    }
    var directStringLists: Bool { booleans == 0 && directCollection }
    var directStringListFlag: Bool {
        list != nil && booleans.nonzeroBitCount == 1 && optionalBooleans == nil &&
            equatable && !hashable && !hasCoders && identity == nil && errorConformance == nil &&
            members == nil && projections == nil && directCollection
    }
    func isList(_ i: Int) -> Bool { arrayField(i) != nil }
    func isOptionalList(_ i: Int) -> Bool { arrayField(i)?.nullable == true }
    var packed: Bool {
        if list != nil || embedded != nil || stringFields != nil || (realMask != nil && managed != nil && indirect) { return true }
        if optionalBooleans != nil || tags.contains(where: { $0.nullable == true }) || fields.count > 8 || (managed != nil && optional != 0) || (defaultCase != nil && !directStringTag) { return true }
        return fields.indices.contains { isByte($0) && offset($0) != slot($0) * 8 }
    }
    var projections: [Projection]?
    struct Projection: Codable, Equatable, Sendable {
        let name: String
        let type: String
        let initializer: Bool
        var infallible: Bool?
        // A static method takes a borrowed payload and returns [Self]?.
        var listLabel: String?
    }
    func isDouble(_ i: Int) -> Bool { (realMask ?? 0) & (1 << i) != 0 }

    var identity: Identity?
    var errorConformance: Bool?
    var customDescription: Bool?

    enum Identity: String, Codable, Sendable { case stored, computed }

    struct Numeric: Codable, Equatable, Sendable {
        let int64: UInt128
        let doubles: UInt128
        let defaults: UInt128
    }

    func isInt64(_ i: Int) -> Bool { (optionalInt64Mask ?? numeric?.int64 ?? 0) & (1 << i) != 0 }
    func isOptionalDouble(_ i: Int) -> Bool { (optionalRealMask ?? numeric?.doubles ?? 0) & (1 << i) != 0 }

    struct Nested: Codable, Equatable, Sendable {
        let index: Int
        let name: String
        let cases: [String]
        let values: [String]
        let sendable: Bool
        var nullable: Bool?
        var codable: Bool?
        var flags: [String]?
        var initialCase: String?
        var plain: Bool?
        var external: Bool?
        /// A nested enum from another module keeps its defining ABI context.
        var definingModule: String?
        var payload: String?

        var importable: Bool {
            external != true && plain != true && codable != false && flags == nil && payload == nil
        }

        func matches(_ provider: ModuleInterface) -> Bool {
            guard let dot = name.firstIndex(of: "."),
                  let owner = provider.wordRecords?.first(where: { $0.name == name[..<dot] }) else { return false }
            let child = name[name.index(after: dot)...]
            return owner.tags.contains {
                $0.importable && $0.name == child && $0.cases == cases && $0.values == values && $0.sendable == sendable
            }
        }

    }

    struct Managed: Codable, Equatable, Sendable {
        let strings: UInt128
        let booleans: UInt128
        let defaults: UInt128
        let trueDefaults: UInt128
        var nullableStrings: UInt128?
    }

    struct Coding: Codable, Equatable, Sendable {
        let index: Int
        let key: String?
        let decodeDefault: Bool
        var fallback: Int?
        enum Read: String, Codable, Sendable { case skip, tolerate, trueOnly, scalar }
        var read: Read?
        let value: Int?
        var storedFallback: String?
    }

    var listMask: UInt128 { lists.reduce(0) { $0 | (1 << $1.index) } }
    var strings: UInt128 { managed?.strings ?? 0 }
    var booleans: UInt128 { boolPair == nil ? scalarFlags?.booleans ?? managed?.booleans ?? 0 : 3 }
    var nullableStrings: UInt128 { managed?.nullableStrings ?? 0 }
    // A nil String? already occupies object word zero. An indirect
    // record without a required reference can still use 1...4095 in
    // its first optional String for the record's own extra inhabitants.
    // This does not make zero available for a failable projection.
    var nullableSpareField: Int? {
        guard strings != 0, strings == nullableStrings, (1...127).contains(fields.count),
              strings >> fields.count == 0,
              parentName == nil, hasCoders, equatable, optional == 0, optionalBooleans == nil,
              list == nil, embedded == nil, wrapper == nil, stringFields == nil, nested == nil,
              additionalLists == nil, additionalEmbedded == nil, additionalTags == nil,
              numeric == nil, dateMask == nil, realMask == nil, optionalRealMask == nil,
              optionalInt64Mask == nil, unsigned64Mask == nil,
              parameters == Array(fields.indices), storedDefaults == nil, indirect
        else { return nil }
        return strings.trailingZeroBitCount
    }

    var supportsPayloadProjection: Bool {
        scalarFlags != nil || directStringLists || ((indirect || directTagList) && managed != nil && (embedded == nil || usesTable))
    }
    var hasProjectionSpare: Bool {
        scalarFlags != nil || strings & ~nullableStrings != 0 || embeddedField(0)?.required == true ||
            lists.contains { $0.nullable != true }
    }
    var extended: Bool { packed || fields.count > 4 || nullableStrings != 0 }
    var hasPayload: Bool { tags.contains { $0.payload != nil } }
    func payloadWords(_ i: Int) -> Int {
        if tagField(i)?.payload != nil { return 9 }
        if let group = group(i) { return 2 * group.count }
        return isString(i) ? 2 : 1
    }
    var internalWords: Int {
        // A nontrivial argument arrives by address. Private calls carry
        // each payload word instead of that address.
        let expanded = (stringFields ?? []).reduce(0) { $0 + 2 * $1.count - 1 }
        let child = children.reduce(0) { $0 + ($1.direct ? 0 : $1.inputWords - 1) }
        let nullable = lists.filter { $0.nullable == true }.count + tags.filter { $0.nullable == true }.count
        let payloads = tags.filter { $0.payload != nil }.count * 8
        return payloads + words + expanded + child + nullable + nullableStrings.nonzeroBitCount + (optionalBooleans ?? 0).nonzeroBitCount
    }
    // The initializer only receives its explicit parameters. In particular,
    // an omitted optional field needs result space but no argument spill.
    var initializerSpills: Int {
        var count = 0
        for i in parameters {
            if let child = embeddedField(i) { count += child.inputWords }
            else if isOptional(i) || optionalDoubleParameter == i { count += 2 }
            else {
                count += payloadWords(i)
                if isNullableString(i) || isOptionalList(i) || isOptionalTag(i) { count += 1 }
            }
        }
        return max(0, count - 8)
    }
    var initializerInputs: Int { parameters.max().map { inputSlot($0 + 1) } ?? 0 }
    var initializerFrameWords: Int { (initializerSpills + initializerInputs + internalWords + 3) & ~1 }

    func isOptionalBool(_ i: Int) -> Bool { (optionalBooleans ?? 0) & (1 << i) != 0 }
    func isOptionalTag(_ i: Int) -> Bool { isOptionalBool(i) || tagField(i)?.nullable == true }
    func nilTag(_ i: Int) -> Int { isOptionalBool(i) ? 2 : tagField(i)!.cases.count }
    func isNullableString(_ i: Int) -> Bool { nullableStrings & (1 << i) != 0 }
    // Packed byte fields can share a register in a direct result.
    // Only use the indirect wrapper when storage exceeds four words.
    var indirect: Bool { size > 32 }
    var needsWrapper: Bool { optional != 0 || managed != nil || boolPair != nil }
    var words: Int { slot(fields.count) }
    func isString(_ i: Int) -> Bool { strings & (1 << i) != 0 }
    func isBool(_ i: Int) -> Bool { booleans & (1 << i) != 0 }
    func isByte(_ i: Int) -> Bool { isBool(i) || (tagField(i) != nil && tagField(i)?.payload == nil) }
    var storageCount: Int { fields.count + (stringFields ?? []).reduce(0) { $0 + $1.count - 1 } }
    var usesTable: Bool {
        if embedded?.table != nil || additionalEmbedded != nil || storageCount > 14 || tags.filter({ $0.nullable == true }).count > 1 { return true }
        if let embedded, !embedded.direct { return fields.count + (embedded.shape & 15) >= 14 }
        return false
    }
    var storageFields: [(code: Int, offset: Int)] {
        var entries: [(Int, Int)] = []
        for i in fields.indices {
            let start = offset(i)
            if let group = group(i) {
                for n in 0..<group.count { entries.append((4, start + 16 * n)) }
            } else if tagField(i)?.payload != nil {
                entries.append((17, start))
            } else if tagField(i)?.nullable == true {
                // Table entries reserve the high byte for the nil discriminator.
                entries.append((14 | (nilTag(i) << 24), start))
            } else { entries.append((storageCode(i), start)) }
        }
        return entries
    }

    func storageCode(_ i: Int) -> Int {
        if let child = embeddedField(i) {
            if child.table != nil { return child.required == true ? 15 : 16 }
            return child.direct ? 10 + child.lanes : 8
        }
        if isList(i) { return isOptionalList(i) ? 10 : 7 }
        if isNullableString(i) { return 5 }
        if isString(i) { return 4 }
        if isOptionalBool(i) { return 9 }
        if isByte(i) { return 1 }
        if isDouble(i) { return 2 }
        if isOptionalDouble(i) { return 3 }
        if isOptional(i) { return 6 }
        return 0
    }

    // A compact layout packs the field count and four bits per field.
    // Larger layouts use a relocated table in the object file.
    var shape: Int {
        precondition(!usesTable)
        var shape = (1 << 62) | storageCount
        var shift = 4
        for i in fields.indices {
            if let group = group(i) {
                for _ in 0..<group.count {
                    shape |= 4 << shift
                    shift += 4
                }
            } else {
                shape |= storageCode(i) << shift
                shift += 4
            }
        }
        if let embedded { shape |= embedded.shape << (4 + fields.count * 4) }
        return shape
    }
    func isOptional(_ i: Int) -> Bool { optional & (1 << i) != 0 }
    func isMutable(_ i: Int) -> Bool { mutable & (1 << i) != 0 }
    func spelling(_ i: Int) -> String {
        if let group = group(i) { return group.type }
        if let embedded = embeddedField(i) { return embedded.type + (embedded.required == true ? "" : "?") }
        if let wrapper, wrapper.index == i { return wrapper.type + (isNullableString(i) ? "?" : "") }
        if let list = arrayField(i), list.arrayValues { return "[String:[" + list.element + "]]?" }
        if let list = arrayField(i) { return (list.dictionary == true ? "[String:" : "[") + list.element + (isOptionalList(i) ? "]?" : "]") }
        if let nested = tagField(i) { return nested.name + (isOptionalTag(i) ? "?" : "") }
        if isDate(i) { return isOptional(i) ? "Date?" : "Date" }
        if isDouble(i) { return "Double" }
        if isUInt64(i) { return "UInt64" }
        if isInt64(i) { return isOptional(i) ? "Int64?" : "Int64" }
        if isOptionalDouble(i) { return "Double?" }
        if isString(i) { return isNullableString(i) ? "String?" : "String" }
        if isBool(i) { return isOptionalBool(i) ? "Bool?" : "Bool" }
        return isOptional(i) ? "Int?" : "Int"
    }
    func slot(_ i: Int) -> Int {
        let extra = children.reduce(0) { $0 + ($1.direct && $1.index < i ? $1.lanes : 0) }
        return i + extra + ((optional | strings) & ((1 << i) &- 1)).nonzeroBitCount
    }
    // Register lanes are independent of stored byte offsets. A one-byte
    // field can occupy the tail padding after an optional discriminator.
    func offset(_ i: Int) -> Int {
        var end = 0
        for j in 0..<i {
            if !isByte(j) { end = (end + 7) & ~7 }
            if let group = group(j) {
                end += group.count * 16
                continue
            }
            if tagField(j)?.payload != nil { end += 17; continue }
            end += isByte(j) ? 1 : isString(j) ? 16 : isOptional(j) ? 9 : embeddedField(j)?.size ?? 8
        }
        return i == fields.count || isByte(i) ? end : (end + 7) & ~7
    }
    var size: Int { offset(fields.count) }

    func valid(module: String) -> Bool {
        if let groups = stringFields {
            guard !groups.isEmpty, groups.count <= fields.count, hasCoders, managed != nil,
                  embedded == nil, list == nil, members == nil, wrapper == nil, parentName == nil,
                  Set(groups.map(\.index)).count == groups.count,
                  tags.allSatisfy({ $0.nullable != true }) else { return false }
            for group in groups {
                let i = group.index
                guard (3...14).contains(group.count), fields.indices.contains(i), parameters.contains(i),
                      group.type != name, isIdentifier(group.type), group.type != "_",
                      !isString(i), !isByte(i), !isOptional(i), !isDouble(i) else { return false }
            }
        }
        for extra in otherIntegers ?? [] {
            guard fields.indices.contains(extra.index), spelling(extra.index) == "Int", let managed,
                  managed.defaults & (1 << extra.index) != 0 else { return false }
        }
        for (i, value) in defaultStrings ?? [:] {
            guard fields.indices.contains(i), isString(i), !isNullableString(i), let managed,
                  managed.defaults & (1 << i) != 0, value.utf8.allSatisfy({ (32...126).contains($0) && $0 != 34 && $0 != 92 })
            else { return false }
        }
        if let literalDefault {
            let i = literalDefault.index
            guard fields.indices.contains(i), spelling(i) == "Int", integerDefault == nil,
                  let managed, managed.defaults & (1 << i) != 0 else { return false }
        }
        guard children.count <= fields.count, children.allSatisfy({ (1...2048).contains($0.size) && (1...240).contains($0.lanes) }) else { return false }
        if let presenceFlag {
            let i = presenceFlag.index
            guard indirect, fields.indices.contains(i), isMutable(i), isOptionalBool(i),
                  !fields.contains(presenceFlag.name), isIdentifier(presenceFlag.name),
                  SwiftSymbol.recordContext(module: module, name: name, member: presenceFlag.name) != nil else { return false }
        }
        if let storedDefaults {
            guard storedDefaults != 0, storedDefaults & ~mutable == 0,
                  fields.indices.allSatisfy({ storedDefaults & (1 << $0) == 0 || ["Int", "Bool", "String"].contains(spelling($0)) || embeddedField($0)?.required == true })
            else { return false }
        }
        if usesTable && (managed == nil || !indirect) { return false }
        if enumParent == true {
            guard parentName != nil, indirect, fields.indices.allSatisfy(isString),
                  nullableStrings == 0, !hasCoders else { return false }
        } else if factories != nil { return false }
        let simpleGetters = members?.allSatisfy { $0.readsRecord || $0.returnsRecord || $0.directOptionalText } ?? true
        if let parentName {
            guard name == parentName + "." + leafName, isIdentifier(parentName), parentName != "_", nested == nil, list == nil, wrapper == nil,
                  rawString == nil, identity == nil, members == nil || nestedParser || (usesTable && simpleGetters) else { return false }
            // A nested record may own a top-level record constructed at
            // its field declaration. It contributes no initializer argument.
            for child in children {
                guard fields.indices.contains(child.index), !child.type.contains("."), child.table != nil,
                      child.directLists == true || (child.required == true && (storedDefaults ?? 0) & (1 << child.index) != 0),
                      !parameters.contains(child.index) else { return false }
            }
        }
        guard isIdentifier(leafName), leafName != "_", (1...127).contains(fields.count),
              (mutable | optional | strings | booleans) >> fields.count == 0, !hashable || equatable,
              fields.allSatisfy({ isIdentifier($0) && $0 != "_" }),
              Set(fields).count == fields.count,
              parameters.allSatisfy(fields.indices.contains), Set(parameters).count == parameters.count,
              coding.count == fields.count, Set(coding.map(\.index)) == Set(fields.indices),
              Set(coding.compactMap(\.key)).count == coding.compactMap(\.key).count else { return false }
        for entry in coding {
            if entry.fallback == nil && entry.read == nil && entry.storedFallback == nil { continue }
            let i = entry.index
            guard hasCoders, managed != nil, !entry.decodeDefault, entry.key != nil, isMutable(i) else { return false }
            if let key = entry.storedFallback {
                guard entry.fallback == nil, entry.read == nil, entry.value == nil,
                      parentName == nil, isIdentifier(key), key != "_", wrapper?.index != i,
                      spelling(i) == "String" || spelling(i) == "[String]" else { return false }
                continue
            }
            if let read = entry.read {
                switch read {
                case .skip, .tolerate:
                    guard entry.fallback == nil, isEmbedded(i) || (isOptionalTag(i) && tagField(i)?.external == true) ||
                        (read == .skip && isOptionalBool(i)) else { return false }
                case .trueOnly:
                    guard entry.fallback == nil && isOptionalBool(i) else { return false }
                case .scalar:
                    guard let value = entry.fallback,
                          (isString(i) && !isNullableString(i) && wrapper?.index != i && (32...126).contains(value)) ||
                          (isBool(i) && !isOptionalBool(i) && (0...1).contains(value)) ||
                          (["Int", "Double"].contains(spelling(i)) && value == 0) else { return false }
                }
                continue
            }
            guard let fallback = entry.fallback else { return false }
            if let tag = tagField(i) {
                guard !isOptionalTag(i), tag.cases.indices.contains(fallback) else { return false }
            } else {
                guard fallback == 0, (isList(i) && !isOptionalList(i) && arrayField(i)?.dictionary != true) ||
                      (isString(i) && !isNullableString(i) && wrapper?.index != i) else { return false }
            }
        }
        if let arrayDefault {
            let i = arrayDefault.index
            guard fields.indices.contains(i), arrayField(i)?.element == "String",
                  arrayField(i)?.dictionary != true, !isOptionalList(i),
                  arrayDefault.valid, let managed, managed.defaults & (1 << i) != 0 else { return false }
        }
        if let integerDefault {
            guard let i = fields.firstIndex(of: integerDefault), spelling(i) == "Int",
                  managed != nil, (managed!.defaults & (1 << i)) != 0 else { return false }
        }
        if let storedArguments {
            guard !storedArguments.isEmpty, let managed, parentName == nil else { return false }
            for (i, key) in storedArguments {
                guard fields.indices.contains(i), parameters.contains(i), isIdentifier(key), key != "_",
                      managed.defaults & (1 << i) != 0, defaultStrings?[i] == nil, arrayDefault?.index != i,
                      spelling(i) == "String" || spelling(i) == "[String]" else { return false }
            }
        }
        let simpleMembers = members?.allSatisfy { member in
            if member.readsRecord || member.returnsRecord || member.typeMember || member.directOptionalText { return true }
            if member.form == .optionalText && embedded != nil && usesTable { return true }
            if case .lookupWrapped = member.form { return true }
            guard hasRequiredNested else { return false }
            switch member.form {
            case .parse("_"), .nestedText, .staticString, .textTransform: return true
            default: return false
            }
        } ?? true
        if let additionalEmbedded {
            guard embedded != nil, !additionalEmbedded.isEmpty, simpleMembers,
                  Set(children.map(\.index)).count == children.count,
                  children.allSatisfy({ !$0.direct || !parameters.contains($0.index) }),
                  children.filter({ parameters.contains($0.index) }).reduce(0, { count, child in count + (0..<child.inputWords).filter(child.floating).count }) <= 8 else { return false }
        }
        for child in children {
            let i = child.index
            if let origin = child.definingModule {
                guard isIdentifier(origin), !["_", "Swift", "Foundation", module].contains(origin),
                      child.importedFields != nil, isIdentifier(child.type), child.type != "_",
                      parentName == nil, !hasCoders, equatable, !hashable, mutable == 0, indirect,
                      parameters.contains(i), children.count == 1, tags.isEmpty, stringFields == nil,
                      list == nil, wrapper == nil, projections == nil, members == nil else { return false }
            }
            if child.direct {
                guard (1...3).contains(child.lanes), child.size == 8 * child.lanes + 1,
                      (parameters.contains(i) || usesTable), simpleMembers else { return false }
            } else if child.table != nil {
                if child.directLists == true {
                    guard child.required == nil, !hasCoders, (3...4).contains(child.lanes),
                          child.size == 8 * child.lanes else { return false }
                } else if child.flagSpare {
                    guard child.required == nil, !hasCoders, (18...28).contains(child.size) else { return false }
                } else if child.size <= 32 { return false }
                guard usesTable, simpleMembers, child.shape == 0,
                      child.required != true || parameters.contains(i) || (storedDefaults ?? 0) & (1 << i) != 0,
                      child.required == true || !parameters.contains(i) else { return false }
            } else {
                guard !child.needsStoredInitialization || (!parameters.contains(i) && simpleMembers),
                      simpleMembers || (parameters.last == i && list != nil), (1...14).contains(child.shape & 15),
                      (1...28).contains(child.lanes),
                      (33...224).contains(child.size) || (child.tagList && !parameters.contains(i) && simpleMembers) else { return false }
            }
            let localChild = child.type.hasPrefix(name + ".") &&
                isIdentifier(String(child.type.dropFirst(name.count + 1)))
            guard fields.indices.contains(i), child.type != name, isIdentifier(child.type) || localChild,
                  hasCoders || localChild || child.required != true || (storedDefaults ?? 0) & (1 << i) != 0 ||
                    (equatable && child.table != nil && parameters.contains(i)),
                  !isString(i), !isList(i), !isBool(i), tagField(i) == nil, !isOptional(i), !isDouble(i),
                  (realMask == nil && optionalRealMask == nil) || children.allSatisfy({ !parameters.contains($0.index) || ($0.required == true && optionalRealMask == nil && children.count == 1 && ($0.floatingLanes?.count ?? 0) + (realMask ?? 0).nonzeroBitCount <= 8) }),
                  simpleMembers || optional == 0,
                  simpleMembers || !tags.contains(where: { $0.nullable == true }),
                  projections == nil || usesTable else { return false }
            if let projections {
                // Only getters reuse the outgoing stack space. Preserve
                // the existing limit on converting initializers.
                guard internalWords <= 248 || projections.allSatisfy({ !$0.initializer }) else { return false }
                // Packed records use a nullable leading string. Its zero
                // reference cannot also represent a failed initialization.
                guard hasProjectionSpare || (hasPayload && projections.allSatisfy({ !$0.initializer || $0.infallible == true })) else { return false }
            }
        }
        if errorConformance == false || customDescription == false { return false }
        if errorConformance == true && !Set(fields).isDisjoint(with: ["_domain", "_code", "_userInfo"]) { return false }
        if customDescription == true && !singleString { return false }
        if !hasCoders && ((!equatable && errorConformance == nil && customDescription == nil) || rawString != nil) { return false }
        if let wrapper {
            guard rawString == nil, isIdentifier(wrapper.type), wrapper.type != name, wrapper.type != "_",
                  fields.indices.contains(wrapper.index), isString(wrapper.index),
                  isNullableString(wrapper.index) || (managed?.defaults ?? 0) & (1 << wrapper.index) == 0
            else { return false }
        }
        if let rawString {
            guard rawString, fields == ["rawValue"], parameters == [0], strings == 1,
                  nullableStrings == 0, mutable == 0, identity == nil, nested == nil, list == nil,
                  managed?.defaults == 0 else { return false }
        }
        if initializerLabels != nil && !(singleString && labels == ["_"] && parameters == [0]) &&
            ((!directPair && !directStringTag && !directTagList) || labels.count != parameters.count ||
            !labels.allSatisfy(isIdentifier) || labels.allSatisfy({ $0 == "_" })) { return false }
        if let defaultCase, nested?.cases.contains(defaultCase) != true { return false }
        if let scalarFlags {
            // A leading Bool provides the spare values. There may be one
            // aligned Int before the payload and up to three trailing flags.
            let payload = optional.trailingZeroBitCount
            guard (1...2).contains(payload), optional == 1 << payload,
                  optionalRealMask == optional, (1...3).contains(fields.count - payload - 1),
                  booleans == (1 | ((1 << fields.count) - (1 << (payload + 1)))),
                  parentName == nil, parameters == Array(fields.indices), initializerLabels == nil,
                  boolPair == nil, managed == nil, numeric == nil, realMask == nil, dateMask == nil,
                  equatable, !hashable, !hasCoders, optionalBooleans == nil, storedDefaults == nil,
                  nested == nil, additionalTags == nil, list == nil, embedded == nil, errorConformance == nil,
                  scalarFlags.defaults >> fields.count == 0,
                  scalarFlags.trueDefaults & ~(booleans & scalarFlags.defaults) == 0,
                  members?.allSatisfy({ $0.form == .recordBool || $0.form == .optionalText }) != false
            else { return false }
        } else if let boolPair {
            guard fields.count == 2, parameters == [0, 1], parentName == nil,
                  initializerLabels == nil, managed == nil, numeric == nil, optional == 0,
                  equatable, !hashable, !hasCoders, optionalBooleans == nil, storedDefaults == nil,
                  nested == nil, list == nil, embedded == nil, errorConformance == nil,
                  boolPair.defaults < 4, boolPair.trueDefaults & ~boolPair.defaults == 0,
                  fields.indices.allSatisfy({ spelling($0) == "Bool" }),
                  members?.allSatisfy({ $0.form == .staticBoolPair }) != false else { return false }
        } else if extended && !directPair && !directTagList && !directStringLists && !directStringListFlag {
            // A required imported child starts with a nonoptional String.
            // Its object word supplies the same 4096 spares as a direct field.
            let importedSpare = embedded?.definingModule != nil && embedded?.importedFields?.first == 4
            guard indirect, strings != 0,
                  importedSpare || lists.contains(where: { $0.nullable != true }) || strings & ~nullableStrings != 0 ||
                    (hasPayload && isNullableString(0)) || nullableSpareField != nil,
                  nullableStrings & ~strings == 0,
                  fields.indices.allSatisfy({ i in
                      parameters.contains(i) || (isMutable(i) && (isOptional(i) || isNullableString(i) ||
                          isOptionalTag(i) || isList(i) || isEmbedded(i) || (storedDefaults ?? 0) & (1 << i) != 0))
                  }),
                  coding.map(\.index) == Array(fields.indices) else { return false }
            if packed {
                guard (realMask ?? 0).nonzeroBitCount + (optionalRealMask ?? 0).nonzeroBitCount <= 8,
                      internalWords <= 500, initializerFrameWords <= 510, (optionalRealMask ?? 0) & ~optional == 0, optional & (strings | booleans) == 0,
                      coding.allSatisfy({ $0.key != nil && !$0.decodeDefault }) else { return false }
            }
        }
        if let identity {
            guard managed != nil, !fields.contains("ID"),
                  SwiftSymbol.recordContext(module: module, name: name, member: "id") != nil else { return false }
            switch identity {
            case .stored:
                guard let i = fields.firstIndex(of: "id"), isString(i), !isNullableString(i) else { return false }
            case .computed:
                guard embedded == nil || (usesTable && indirect && internalWords <= 248),
                      nested == nil || indirect, !fields.contains("id") else { return false }
            }
        }
        if let additionalLists {
            guard list != nil, !additionalLists.isEmpty, Set(lists.map(\.index)).count == lists.count else { return false }
        }
        for list in lists {
            // Self arrays use a nominal substitution in both accessor and
            // initializer symbols. Do not emit a regular element reference.
            if list.enumeration == true && (list.element == "String" || list.element.contains(".")) { return false }
            if list.dictionary == true && list.enumeration == true { return false }
            if list.arrayValues && (hasCoders || parameters.contains(list.index) || list.nullable != true) { return false }
            guard list.nullable != true || embedded == nil || simpleMembers,
                  list.element != name, fields.indices.contains(list.index),
                  (isIdentifier(list.element) || (list.element.hasPrefix(name + ".") &&
                   isIdentifier(String(list.element.dropFirst(name.count + 1))))), list.element != "_",
                  !isString(list.index), !isByte(list.index), !isDouble(list.index), !isOptional(list.index),
                  !isInt64(list.index),
                  managed != nil else { return false }
        }
        var bytes = booleans
        if let optionalBooleans {
            guard optionalBooleans != 0, optionalBooleans & ~booleans == 0, embedded == nil || simpleMembers,
                  managed != nil, (managed?.trueDefaults ?? 0) & optionalBooleans == 0 else { return false }
        }
        if let additionalTags {
            guard nested != nil, !additionalTags.isEmpty,
                  Set(tags.map(\.index)).count == tags.count else { return false }
        }
        if hasPayload {
            // The witness table uses the first optional String's spare
            // object word. All packed values share one inner metadata type.
            // Each optional child has its own compact shape and spare
            // reference. The initializer only receives the explicit fields.
            for field in children {
                guard !field.direct, field.table == nil, field.required != true,
                      !parameters.contains(field.index) else { return false }
            }
            // A nullable array uses zero for nil. Unlike a required array
            // it cannot displace the leading String as the spare field.
            // Keep the packed initializer restricted to scalar arguments.
            if let list {
                guard list.element == "String", list.nullable == true, list.dictionary != true,
                      additionalLists == nil, tagField(list.index) == nil, !parameters.contains(list.index) else { return false }
            }
            guard isNullableString(0), Set(tags.compactMap(\.payload)).count == 1,
                  fields.indices.allSatisfy({ isNullableString($0) || isOptionalBool($0) ||
                      tagField($0)?.payload != nil || isEmbedded($0) || isOptionalList($0) })
            else { return false }
        }
        for nested in tags {
            if let earlier = tags.first(where: { $0.name == nested.name && $0.external == nested.external }) {
                guard earlier.payload == nested.payload, earlier.cases == nested.cases, earlier.values == nested.values,
                      earlier.flags == nested.flags, earlier.codable == nested.codable,
                      earlier.plain == nested.plain, earlier.sendable == nested.sendable else { return false }
            }
            if let payload = nested.payload {
                guard isIdentifier(payload), nested.plain == true, nested.nullable == true, nested.cases.count == 3,
                      usesTable, !hasCoders, !hashable else { return false }
            }
            if let flags = nested.flags {
                guard nested.external != true, nested.plain != true, !flags.isEmpty, Set(flags).count == flags.count,
                      flags.allSatisfy({ isIdentifier($0) && $0 != "_" && !$0.isEmpty && !nested.cases.contains($0) }) else { return false }
            }
            if let tag = nested.initialCase {
                guard nested.nullable != true, nested.cases.contains(tag), self.nested?.index != nested.index,
                      (managed?.defaults ?? 0) & (1 << nested.index) != 0 else { return false }
            }
            if nested.plain == true && (nested.codable != false || nested.external == true || nested.values != nested.cases) { return false }
            if let origin = nested.definingModule {
                guard isIdentifier(origin), !["_", "Swift", "Foundation", module].contains(origin),
                      nested.external == true, nested.name.contains("."), nested.payload == nil,
                      nested.plain == nil, nested.flags == nil, nested.codable == nil,
                      nested.initialCase == nil, nested.nullable == nil,
                      !hasCoders, indirect, !hashable, equatable, tags.count == 1,
                      self.parentName == nil, mutable == 0 else { return false }
            }
            if nested.external == true && !directPair && !indirect { return false }
            let components = nested.name.split(separator: ".", omittingEmptySubsequences: false)
            guard (nested.codable != false || !hasCoders), managed != nil, fields.indices.contains(nested.index),
                  components.count == 1 || (nested.external == true && components.count == 2),
                  components.allSatisfy({ isIdentifier(String($0)) && $0 != "_" }),
                  !["_", "Bool", "String", "Int"].contains(nested.name),
                  !sendable || nested.sendable, !isBool(nested.index), !isString(nested.index), !isOptional(nested.index),
                  (2...256).contains(nested.cases.count), nested.cases.count == nested.values.count,
                  nested.cases.allSatisfy({ isIdentifier($0) && $0 != "_" }),
                  Set(nested.cases).count == nested.cases.count,
                  Set(nested.values).count == nested.values.count,
                  coding.map(\.index) == Array(fields.indices),
                  coding.allSatisfy({ $0.key != nil && !$0.decodeDefault }) else { return false }
            if nested.nullable == true && (nested.cases.count >= 256 || defaultCase != nil) { return false }
            bytes |= 1 << nested.index
        }
        if let i = optionalDoubleParameter {
            guard parameters.contains(i), isDouble(i), usesTable, (managed?.defaults ?? 0) & (1 << i) != 0 else { return false }
        }
        if let dateMask {
            guard dateMask != 0, dateMask & ~((realMask ?? 0) | (optionalRealMask ?? 0)) == 0 else { return false }
        }
        let childMask = children.reduce(UInt128(0)) { $0 | (1 << $1.index) }
        if let mask = unsigned64Mask {
            // The managed layout uses one word per UInt64. Equality uses
            // all bits. Codable needs its own unsigned runtime operations.
            guard mask != 0, mask >> fields.count == 0, !hasCoders, let managed,
                  numeric == nil, !hashable, mask & (strings | bytes | optional | childMask | listMask) == 0,
                  mask & (managed.defaults | (realMask ?? 0)) == 0,
                  fields.indices.allSatisfy({ !isUInt64($0) || (parameters.contains($0) && spelling($0) == "UInt64") })
            else { return false }
        }
        if let mask = optionalInt64Mask {
            guard managed != nil, numeric == nil, mask != 0, mask & ~optional == 0,
                  mask & (optionalRealMask ?? 0) == 0,
                  !parameters.contains(where: isInt64) else { return false }
        }
        if let realMask {
            guard extended, managed != nil, realMask != 0, realMask >> fields.count == 0,
                  realMask & (strings | bytes | optional) == 0, coding.allSatisfy({ $0.key != nil && !$0.decodeDefault })
            else { return false }
        }
        if let projections {
            // The failable initializer wrapper writes zero on failure.
            // Here that bit pattern is a successful record with nil fields.
            if nullableSpareField != nil && projections.contains(where: { $0.initializer && $0.infallible != true }) {
                return false
            }
            guard supportsPayloadProjection, !projections.isEmpty,
                  projections.allSatisfy({ entry in
                      guard let label = entry.listLabel else { return true }
                      return !entry.initializer && entry.infallible == nil && parentName == nil &&
                          label != "_" && isIdentifier(label)
                  }),
                  (scalarFlags == nil && !directStringLists) || projections.allSatisfy({ $0.infallible == nil }),
                  projections.allSatisfy({ isIdentifier($0.name) && isIdentifier($0.type) &&
                                          $0.name != "_" && $0.type != "_" }) else { return false }
        }
        if let managed {
            let defaultIndex = literalDefault?.index ?? integerDefault.flatMap { fields.firstIndex(of: $0) }
            var integerMask: UInt128 = defaultIndex.map { 1 << $0 } ?? 0
            if let index = optionalDoubleParameter { integerMask |= 1 << index }
            for i in fields.indices where spelling(i) == "Int" { integerMask |= 1 << i }
            guard strings != 0 || directTagList, (packed || optional == 0), strings & booleans == 0,
                  managed.defaults & ~(strings | booleans | optional | integerMask | listMask | childMask | (defaultCase == nil && !tags.contains(where: { $0.nullable == true }) ? 0 : bytes)) == 0,
                  managed.trueDefaults & ~(managed.defaults & booleans) == 0,
                  fields.indices.allSatisfy({ managed.defaults & (1 << $0) == 0 || parameters.contains($0) }),
                  coding.allSatisfy({ (!isString($0.index) && !isBool($0.index)) || ($0.key != nil && !$0.decodeDefault) })
            else { return false }
        } else if words > 4 && numeric == nil && scalarFlags == nil { return false }
        if let numeric {
            guard managed == nil, nested == nil, optional == numeric.doubles,
                  (numeric.int64 | numeric.doubles | numeric.defaults) >> fields.count == 0,
                  numeric.int64 & optional == 0, numeric.doubles == 0 || numeric.doubles == 1 << (fields.count - 1),
                  parameters == Array(fields.indices), coding.map(\.index) == parameters,
                  coding.allSatisfy({ $0.key != nil && !$0.decodeDefault }) else { return false }
        }
        if let internalMemberwise {
            guard internalMemberwise, stringPair, initializerLabels == nil, parsingOnly == nil,
                  managed?.defaults == 0, storedDefaults == nil, rawString == nil,
                  identity == nil, equatable, parentName == nil else { return false }
        }
        if let parsingOnly {
            let indirectStrings = stringLayout && wrapper == nil && nullableStrings == 0 && fields.indices.allSatisfy(isString)
            return parsingOnly && (singleString || indirectStrings) && parameters.isEmpty && !hasCoders
        }
        return SwiftSymbol.recordInitializer(module: module, type: self) != nil
    }

    private static func number(_ id: NodeID, tree: FileTree) -> Int? {
        if tree[id].kind == .integer { return Int(tree.text(id)) }
        if tree[id].kind == .prefix, tree.text(id) == "-", let child = tree.children(id).first,
           tree[child].kind == .integer { return Int("-" + tree.text(child)) }
        return nil
    }

    static func candidate(_ record: Record, in tree: FileTree, module: String, wrappers: Set<String>,
                          enums: [String: Nested], children: [String: Self] = [:],
                          imported: [String: (String, WordRecord)] = [:]) -> Self? {
        let name = record.name
        guard tree.publicNominals.contains(name), (1...127).contains(record.fields.count),
              let inheritance = tree.inheritances.first(where: { tree.text($0) == name }) else { return nil }
        let bases = tree.children(inheritance).map(tree.text)
        let raw = bases.contains("RawRepresentable")
        let codable = bases.contains("Codable")
        let error = bases.contains("Error")
        let description = bases.contains("CustomStringConvertible")
        guard raw == tree.singleStringCoders.contains(name), codable || record.equatable || error || description,
              bases.allSatisfy({ ["Codable", "Sendable", "Hashable", "Equatable", "Identifiable", "RawRepresentable",
                                  "Error", "CustomStringConvertible"].contains($0) }) else {
            return nil
        }
        let fields = record.fields.map(tree.text)
        if description && !fields.contains("description") {
            guard tree.functions.contains(where: {
                $0.owner == name && $0.name == "description" && $0.kind == .getter && $0.isPublic && $0.result == "String"
            }) else { return nil }
        }
        var identity: Identity?
        if bases.contains("Identifiable") {
            if fields.contains("id") {
                identity = .stored
            } else {
                guard tree.functions.contains(where: {
                    $0.owner == name && $0.kind == .getter && $0.name == "id" && $0.isPublic && $0.result == "String"
                }) else { return nil }
                identity = .computed
            }
        }
        var keys: [Int: String] = [:]
        var order: [Int] = []
        let nested = tree.enumerations.filter { tree.text($0).hasPrefix(name + ".") }
        var extraTags: [Nested] = []
        var child: Nested?
        for id in nested where tree.text(id) != name + ".CodingKeys" {
            let full = tree.text(id)
            let short = String(full.dropFirst(name.count + 1))
            guard tree.publicNominals.contains(full),
                  let inheritance = tree.inheritances.first(where: { tree.text($0) == full }) else { return nil }
            let methods = tree.functions.filter { $0.owner == full }
            let bases = tree.children(inheritance).map(tree.text)
            let raw = tree.stringRawValues[id]
            var payload: String?
            let arguments = tree.children(id).map { tree.children($0).map(tree.text) }
            if raw == nil, arguments.count == 3, arguments[0] == ["Int"], arguments[1].isEmpty,
               arguments[2].count == 1, bases.contains("Equatable"), !bases.contains("Hashable") {
                payload = arguments[2][0]
            } else if raw == nil {
                guard !codable, bases.allSatisfy({ ["Equatable", "Hashable", "Sendable"].contains($0) }),
                      tree.children(id).allSatisfy({ tree.children($0).isEmpty }) else { return nil }
            } else if bases.first != "String" { return nil }
            guard payload != nil || methods.allSatisfy({ $0.kind == .getter && $0.isPublic && $0.result == "Bool" }) else { return nil }
            let flags = payload == nil ? methods.map(\.name) : []
            guard !codable || bases.contains("Codable"),
                  bases.allSatisfy({ ["String", "Codable", "Sendable", "Equatable", "Hashable"].contains($0) })
            else { return nil }
            let matches = fields.indices.filter { index in
                let field = tree.children(record.fields[index]).first.map(tree.text)
                return field == short || field == short + "?"
            }
            guard !matches.isEmpty else { return nil }
            for index in matches {
                let field = Nested(index: index, name: short, cases: tree.children(id).map(tree.text),
                               values: raw ?? tree.children(id).map(tree.text), sendable: bases.contains("Sendable"),
                               nullable: tree.children(record.fields[index]).first.map(tree.text) == short + "?" ? true : nil,
                               codable: bases.contains("Codable") ? nil : false, flags: flags.isEmpty ? nil : flags, plain: raw == nil ? true : nil, payload: payload)
                if child == nil { child = field } else { extraTags.append(field) }
            }
        }
        if let id = nested.first(where: { tree.text($0) == name + ".CodingKeys" }) {
            let type = name + ".CodingKeys"
            guard codable, nested.count == 1, tree.text(id) == type,
                  let decl = tree.inheritances.first(where: { tree.text($0) == type }),
                  tree.children(decl).map(tree.text) == ["String", "CodingKey"],
                  let raw = tree.stringRawValues[id], !tree.functions.contains(where: { $0.owner == type }) else {
                return nil
            }
            for (key, wire) in zip(tree.children(id), raw) {
                guard let i = fields.firstIndex(of: tree.text(key)), keys[i] == nil else { return nil }
                keys[i] = wire
                order.append(i)
            }
            order += fields.indices.filter { keys[$0] == nil }
        } else {
            order = Array(fields.indices)
            for i in order { keys[i] = fields[i] }
        }
        var mutable: UInt128 = 0, optional: UInt128 = 0
        var strings: UInt128 = 0, booleans: UInt128 = 0, nullableStrings: UInt128 = 0
        var arrays: [List] = []
        var storedDefaults: UInt128 = 0
        var presenceFlag: PresenceFlag?
        var optionalBooleans: UInt128 = 0
        var groups: [StringFields] = []
        var embedded: Embedded?
        var otherChildren: [Embedded] = []
        var wrapper: Wrapper?
        var dates: UInt128 = 0, optionalWide: UInt128 = 0, unsignedWide: UInt128 = 0
        var wide: UInt128 = 0, doubles: UInt128 = 0, reals: UInt128 = 0
        var coding: [Coding] = []
        for i in order {
            let field = record.fields[i]
            let parts = tree.children(field)
            guard (1...2).contains(parts.count), let first = parts.first else { return nil }
            var spelling = tree.text(first)
            if spelling.isEmpty, parts.count == 2, let value = parts.last {
                switch tree[value].kind {
                case .integer: spelling = "Int"
                case .boolean: spelling = "Bool"
                case .string: spelling = "String"
                case .call where tree.children(value).isEmpty: spelling = tree.text(value)
                default: return nil
                }
            }
            let restriction = tree.restrictions[Int(tree[field].offset)]
            if !tree.publicFields.contains(field) || restriction != nil {
                guard restriction == .lexical, spelling == "Bool?", presenceFlag == nil,
                      let flag = PresenceFlag(index: i, field: fields[i], owner: name, tree: tree) else { return nil }
                presenceFlag = flag
            }
            // Nested nominal lookup precedes standard and module types.
            let unwrapped = spelling.hasSuffix("?") ? String(spelling.dropLast()) : spelling
            let local = name + "." + unwrapped
            let hasLocal = tree.records.contains { $0.name == local }
            let nullable = spelling == "Int?" || spelling == "Int64?" || spelling == "Double?" || spelling == "Date?"
            let variable = tree[field].kind == .variable
            switch spelling {
            case _ where hasLocal || (parts.count == 2 && spelling == unwrapped && children[unwrapped] != nil):
                let childName = hasLocal ? local : unwrapped
                guard let field = children[childName]?.embedding(at: i, required: spelling == unwrapped) else { return nil }
                if let initial = parts.dropFirst().first {
                    guard variable, field.required == true, tree[initial].kind == .call, tree.text(initial) == unwrapped,
                          tree.children(initial).isEmpty else { return nil }
                    storedDefaults |= 1 << i
                }
                if embedded == nil { embedded = field } else { otherChildren.append(field) }
            case "Int", "Int?": break
            case "UInt64" where parts.count == 1 && !codable: unsignedWide |= 1 << i
            case "Int64?" where parts.count == 1: optionalWide |= 1 << i
            case "Int64" where parts.count == 1: wide |= 1 << i
            case "Date?" where tree.importsFoundation && parts.count == 1:
                dates |= 1 << i
                doubles |= 1 << i
            case "Date" where tree.importsFoundation && parts.count == 1:
                dates |= 1 << i
                reals |= 1 << i
            case "Double" where parts.count == 1: reals |= 1 << i
            case "Double?" where parts.count == 1: doubles |= 1 << i
            case "String?" where parts.count == 1:
                strings |= 1 << i
                nullableStrings |= 1 << i
            case "String" where parts.count == 1 || (variable && tree[parts.last!].kind == .string): strings |= 1 << i
            case "Bool?" where parts.count == 1: booleans |= 1 << i; optionalBooleans |= 1 << i
            case "Bool" where parts.count == 1 || (variable && tree[parts.last!].kind == .boolean): booleans |= 1 << i
            case _ where spelling.hasPrefix("[") && (spelling.hasSuffix("]") || spelling.hasSuffix("]?")):
                let optionalList = spelling.hasSuffix("?")
                if let initial = parts.dropFirst().first {
                    guard !optionalList, variable, tree[initial].kind == .array, tree.children(initial).isEmpty else { return nil }
                }
                let element = String(spelling.dropFirst().dropLast(optionalList ? 2 : 1))
                if element.hasPrefix("String:["), element.hasSuffix("]"), optionalList, parts.count == 1 {
                    let item = String(element.dropFirst(8).dropLast())
                    guard isIdentifier(item), item != "String" else { return nil }
                    arrays.append(List(index: i, element: item, nullable: true, dictionary: true))
                    break
                }
                if element == "String:String" {
                    guard parts.count == 1 else { return nil }
                    arrays.append(List(index: i, element: "String", nullable: optionalList ? true : nil, dictionary: true))
                    break
                }
                let qualified = name + "." + element
                let local = tree.records.contains { $0.name == qualified }
                arrays.append(List(index: i, element: local ? qualified : element, nullable: optionalList ? true : nil,
                                   enumeration: !local && enums[element] != nil ? true : nil))
            case _ where (child?.index == i || extraTags.contains { $0.index == i }) && parts.count == 1: break
            case _ where enums[unwrapped] != nil && parts.count == 1:
                let tag = enums[unwrapped]!
                let field = Nested(index: i, name: unwrapped, cases: tag.cases, values: tag.values,
                                   sendable: tag.sendable, nullable: spelling.hasSuffix("?") ? true : nil,
                                   external: true, definingModule: tag.definingModule)
                if child == nil { child = field } else { extraTags.append(field) }
            case _ where parts.count == 1:
                let type = spelling.hasSuffix("?") ? String(spelling.dropLast()) : spelling
                if spelling.hasSuffix("?"), let field = children[type]?.embedding(at: i) {
                    if embedded == nil { embedded = field } else { otherChildren.append(field) }
                    break
                }
                if let group = children[spelling]?.asGroup(at: i) {
                    groups.append(group)
                    break
                }
                if !spelling.hasSuffix("?"), !wrappers.contains(type), let field = children[type]?.embedding(at: i, required: true) {
                    if embedded == nil { embedded = field } else { otherChildren.append(field) }
                    break
                }
                if let (origin, item) = imported[spelling], !wrappers.contains(type), children[type] == nil {
                    guard !bases.contains("Sendable") || item.sendable,
                          let field = item.importedEmbedding(from: origin, at: i) else { return nil }
                    if embedded == nil { embedded = field } else { otherChildren.append(field) }
                    break
                }
                guard wrapper == nil, wrappers.contains(type) else { return nil }
                wrapper = Wrapper(index: i, type: type)
                strings |= 1 << i
                if spelling.hasSuffix("?") { nullableStrings |= 1 << i }
            default: return nil
            }
            if variable { mutable |= 1 << i }
            if nullable { optional |= 1 << i }
            let initial = parts.dropFirst().first
            let value = initial.flatMap { number($0, tree: tree) }
            if variable && (spelling == "Bool" && initial != nil || spelling == "Int" && value != nil || spelling == "String" && initial != nil || storedDefaults & (1 << i) != 0) {
                storedDefaults |= 1 << i
            } else if let initial, value == nil, arrays.last?.index != i {
                guard nullable, tree[initial].kind == .reference, tree.text(initial) == "nil" else { return nil }
            }
            // A missing CodingKey needs a usable initial value. An immutable
            // property with a default is encoded but never read from input.
            if keys[i] == nil, initial == nil, !(nullable && variable) { return nil }
            let preserve = keys[i] == nil || (!variable && initial != nil)
            var fallback: Int?
            var storedFallback: String?
            var read: Coding.Read?
            if let source = tree.keyedDefaultsByOwner[name]?[fields[i]] {
                switch source {
                case .empty: fallback = 0
                case .zero: read = .scalar; fallback = 0
                case .ascii(let code): read = .scalar; fallback = code
                case .flag(let value): read = .scalar; fallback = value ? 1 : 0
                case .skip: read = .skip
                case .tolerate: read = .tolerate
                case .trueOnly: read = .trueOnly
                case .stored(let key):
                    guard tree.functions.contains(where: {
                        $0.owner == name && $0.name == key && $0.isPublic &&
                            $0.kind == .typeGetter && $0.result == spelling &&
                            tree.storedGetterOffsets.contains($0.offset)
                    }) else { return nil }
                    storedFallback = key
                case .enumCase(let source):
                    guard let tag = ([child].compactMap { $0 } + extraTags).first(where: { $0.index == i }),
                          let ordinal = tag.cases.firstIndex(of: source) else { return nil }
                    fallback = ordinal
                }
            }
            coding.append(Coding(index: i, key: keys[i], decodeDefault: preserve, fallback: fallback,
                                 read: read, value: preserve ? value : nil, storedFallback: storedFallback))
        }
        let initializers = tree.functions.filter { $0.owner == name && $0.kind == .initializer && $0.result == "Self" }
        // Single-argument conversions delegate to the field initializer.
        let primary = initializers.filter { initializers.count == 1 || $0.parameters.count > 1 }
        let parsingOnly = initializers.isEmpty && strings.nonzeroBitCount == fields.count && nullableStrings == 0 &&
            tree.functions.contains { fn in
                guard fn.owner == name, fn.kind == .initializer, fn.isPublic, fn.result == "Self?",
                      fn.parameters.count == 1, let arg = fn.parameters.first else { return false }
                return tree.children(arg).map(tree.text) == ["String"]
            }
        let memberwise = !name.contains(".") && fields.count == 2 && strings == 3 &&
            nullableStrings == 0 && identity == nil && !codable && !raw && record.equatable &&
            record.fields.allSatisfy { tree.children($0).count == 1 } &&
            !tree.functions.contains { $0.owner == name && $0.kind == .initializer }
        guard primary.count == 1 || parsingOnly || memberwise else { return nil }
        var arrayDefault: ArrayDefault?
        var literalDefault: IntDefault?
        var others: [IntDefault] = []
        var texts: [Int: String] = [:]
        var integerDefault: String?
        var storedArguments: [Int: String] = [:]
        var defaultCase: String?
        var optionalDoubleParameter: Int?
        var parameters: [Int] = memberwise ? [0, 1] : []
        var labels: [String] = memberwise ? fields : []
        var defaults: UInt128 = 0, trueDefaults: UInt128 = 0
        for param in primary.first?.parameters ?? [] {
            let parts = tree.children(param)
            let label = parts.dropFirst().first.map(tree.text) ?? "_"
            labels.append(label)
            guard (1...3).contains(parts.count),
                  let i = fields.firstIndex(of: label) ?? fields.firstIndex(of: tree.text(param)),
                  let declared = tree.children(record.fields[i]).first else { return nil }
            if tree.text(parts.first!) != tree.text(declared) {
                guard optionalDoubleParameter == nil, tree.text(declared) == "Double", tree.text(parts.first!) == "Double?",
                      parts.count == 3, tree[parts.last!].kind == .reference, tree.text(parts.last!) == "nil" else { return nil }
                optionalDoubleParameter = i
                defaults |= 1 << i
                parameters.append(i)
                continue
            }
            if parts.count == 3, let node = parts.last {
                switch tree[node].kind {
                case .reference where tree.text(node) == "nil" && arrays.contains(where: { $0.index == i && $0.nullable == true }): break
                case .dictionary where tree.text(declared) == "[String:String]" && tree.children(node).isEmpty: break
                case .array where arrays.contains(where: { $0.index == i && $0.nullable != true && $0.dictionary != true }) && tree.children(node).isEmpty: break
                case .array where tree.text(declared) == "[String]":
                    guard arrayDefault == nil, tree.children(node).allSatisfy({
                        tree[$0].kind == .string && tree.text($0).first == "\"" && tree.text($0).last == "\""
                    }) else { return nil }
                    arrayDefault = ArrayDefault(index: i, values: tree.children(node).map {
                        String(tree.text($0).dropFirst().dropLast())
                    })
                case .member where ["String", "[String]"].contains(tree.text(declared)):
                    guard let base = tree.children(node).first, tree[base].kind == .reference,
                          tree.text(base) == name || tree.text(base) == "Self",
                          tree.functions.contains(where: {
                              $0.owner == name && $0.name == tree.text(node) && $0.isPublic &&
                                  $0.kind == .typeGetter && $0.result == tree.text(declared) &&
                                  tree.storedGetterOffsets.contains($0.offset)
                          }) else { return nil }
                    storedArguments[i] = tree.text(node)
                case .member where tree.text(declared) == "Int" && tree.text(node) == fields[i]:
                    guard integerDefault == nil, let base = tree.children(node).first,
                          tree[base].kind == .reference, tree.text(base) == "Self",
                          tree.functions.contains(where: {
                              $0.owner == name && $0.name == fields[i] && $0.isPublic &&
                                  $0.kind == .typeGetter && $0.result == "Int" && tree.storedGetterOffsets.contains($0.offset)
                          }) else { return nil }
                    integerDefault = fields[i]
                case .member where child?.index == i && tree.children(node).isEmpty:
                    defaultCase = tree.text(node)
                case .member where tree.children(node).isEmpty:
                    guard let j = extraTags.firstIndex(where: { $0.index == i }) else { return nil }
                    extraTags[j].initialCase = tree.text(node)
                case .integer where tree.text(declared) == "Int" && strings != 0 && tree.text(node) != "0":
                    guard let value = number(node, tree: tree) else { return nil }
                    if literalDefault == nil { literalDefault = IntDefault(index: i, value: value) }
                    else { others.append(IntDefault(index: i, value: value)) }
                case .integer where tree.text(node) == "0" && ["Int", "Int64"].contains(tree.text(declared)): break
                case .reference where tree.text(node) == "nil" && ((child?.nullable == true && child?.index == i) || extraTags.contains { $0.index == i && $0.nullable == true } || optionalBooleans & (1 << i) != 0): break
                case .reference where tree.text(node) == "nil" && (embedded?.index == i || otherChildren.contains(where: { $0.index == i }) || (optional | nullableStrings) & (1 << i) != 0): break
                case .string where (strings & ~nullableStrings) & (1 << i) != 0:
                    if tree.text(node) != "\"\"" { texts[i] = String(tree.text(node).dropFirst().dropLast()) }
                case .boolean where (booleans & ~optionalBooleans) & (1 << i) != 0:
                    if tree.text(node) == "true" { trueDefaults |= 1 << i }
                default: return nil
                }
                defaults |= 1 << i
            }
            parameters.append(i)
        }
        var pair: BoolPair?
        var flags: ScalarFlags?
        if strings == 0 && booleans != 0 {
            guard storedDefaults == 0 else { return nil }
            if booleans == 3, fields.count == 2 {
                pair = BoolPair(defaults: defaults, trueDefaults: trueDefaults)
            } else {
                guard doubles != 0, wide == 0 else { return nil }
                flags = ScalarFlags(booleans: booleans, defaults: defaults, trueDefaults: trueDefaults)
            }
        }
        let managed = strings == 0 && arrays.isEmpty ? nil : Managed(strings: strings, booleans: booleans, defaults: defaults,
                                                    trueDefaults: trueDefaults,
                                                    nullableStrings: nullableStrings == 0 ? nil : nullableStrings)
        let numeric = wide != 0 || (doubles != 0 || defaults != 0) && managed == nil && pair == nil && flags == nil
            ? Numeric(int64: wide, doubles: doubles, defaults: defaults) : nil
        let namespace = name.split(separator: ".").first.map { tree.publicNamespaces.contains(String($0)) } == true
        let type = Self(name: name, enumParent: namespace ? true : nil, fields: fields, mutable: mutable, optional: optional,
                        parameters: parameters, managed: managed,
                        coding: coding, sendable: bases.contains("Sendable"),
                        hashable: bases.contains("Hashable"), equatable: record.equatable,
                        codable: codable ? nil : false, rawString: raw ? true : nil, boolPair: pair, scalarFlags: flags, nested: child,
                        presenceFlag: presenceFlag, storedDefaults: storedDefaults == 0 || managed == nil ? nil : storedDefaults,
                        optionalBooleans: optionalBooleans == 0 ? nil : optionalBooleans,
                        additionalTags: extraTags.isEmpty ? nil : extraTags, numeric: numeric,
                        parsingOnly: parsingOnly ? true : nil, internalMemberwise: memberwise ? true : nil,
                        optionalDoubleParameter: optionalDoubleParameter, dateMask: dates == 0 ? nil : dates, realMask: reals == 0 ? nil : reals,
                        optionalRealMask: (strings != 0 || flags != nil) && doubles != 0 ? doubles : nil,
                        optionalInt64Mask: optionalWide == 0 ? nil : optionalWide,
                        unsigned64Mask: unsignedWide == 0 ? nil : unsignedWide, arrayDefault: arrayDefault,
                        integerDefault: integerDefault, storedArguments: storedArguments.isEmpty ? nil : storedArguments,
                        defaultCase: defaultCase,
                        stringFields: groups.isEmpty ? nil : groups, literalDefault: literalDefault,
                        otherIntegers: others.isEmpty ? nil : others, defaultStrings: texts.isEmpty ? nil : texts,
                        embedded: embedded, additionalEmbedded: otherChildren.isEmpty ? nil : otherChildren, list: arrays.first,
                        additionalLists: arrays.count > 1 ? Array(arrays.dropFirst()) : nil,
                        wrapper: wrapper, initializerLabels: labels == parameters.map({ fields[$0] }) ? nil : labels,
                        identity: identity, errorConformance: error ? true : nil, customDescription: description ? true : nil)
        return type.valid(module: module) ? type : nil
    }

    var declarations: String {
        var protocols: [String] = []
        if hasCoders { protocols.append("Swift.Codable") }
        if rawString == true { protocols.append("Swift.RawRepresentable") }
        if hashable { protocols.append("Swift.Hashable") }
        else if equatable { protocols.append("Swift.Equatable") }
        if sendable { protocols.append("Swift.Sendable") }
        if identity != nil { protocols.append("Swift.Identifiable") }
        if errorConformance == true { protocols.append("Swift.Error") }
        if customDescription == true { protocols.append("Swift.CustomStringConvertible") }
        var source = parentName.map { "extension " + quoted($0) + " {\n" } ?? ""
        source += "@frozen public struct " + quoted(leafName) + " : " + protocols.joined(separator: ", ") + " {\n"
        if rawString == true { source += "  public typealias RawValue = Swift.String\n" }
        if identity != nil { source += "  public typealias ID = Swift.String\n" }
        if identity == .computed { source += "  public var id: Swift.String { get }\n" }
        var seenTags = Set<String>()
        for nested in tags where nested.external != true && nested.payload == nil && seenTags.insert(nested.name).inserted {
            source += "  @frozen public enum " + quoted(nested.name) + " : "
            if nested.plain != true { source += "Swift.String, " }
            if nested.codable != false { source += "Swift.Codable, " }
            source += "Swift.Hashable"
            if nested.sendable { source += ", Swift.Sendable" }
            source += " {\n"
            for item in nested.cases { source += "    case " + quoted(item) + "\n" }
            if nested.plain == true {
                let type = quoted(nested.name)
                source += "    public static func == (a: \(type), b: \(type)) -> Swift.Bool\n"
                source += "    public func hash(into hasher: inout Swift.Hasher)\n"
                source += "    public var hashValue: Swift.Int { get }\n  }\n"
                continue
            }
            for flag in nested.flags ?? [] { source += "    public var " + quoted(flag) + ": Swift.Bool { get }\n" }
            source += "    public init?(rawValue: Swift.String)\n"
            source += "    public typealias RawValue = Swift.String\n"
            source += "    public var rawValue: Swift.String { get }\n  }\n"
        }
        func type(_ i: Int) -> String {
            if let group = group(i) { return quoted(group.type) }
            if let embedded = embeddedField(i) {
                let prefix = embedded.definingModule.map { quoted($0) + "." } ?? ""
                return prefix + embedded.type.split(separator: ".").map { quoted(String($0)) }.joined(separator: ".") + (embedded.required == true ? "" : "?")
            }
            if let wrapper, wrapper.index == i { return quoted(wrapper.type) + (isNullableString(i) ? "?" : "") }
            if let list = arrayField(i) {
                let item = list.element == "String" ? "Swift.String" : list.element.split(separator: ".").map { quoted(String($0)) }.joined(separator: ".")
                if list.arrayValues { return "[Swift.String: [" + item + "]]?" }
                return (list.dictionary == true ? "[Swift.String: " : "[") + item + (isOptionalList(i) ? "]?" : "]")
            }
            if let nested = tagField(i) {
                let path = nested.name.split(separator: ".").map { quoted(String($0)) }.joined(separator: ".")
                let prefix = nested.definingModule.map { quoted($0) + "." } ?? ""
                return prefix + path + (isOptionalTag(i) ? "?" : "")
            }
            if isDate(i) { return "FoundationEssentials." + spelling(i) }
            return "Swift." + spelling(i)
        }
        for (i, field) in fields.enumerated() {
            let keyword = isMutable(i) ? "var" : "let"
            let access = presenceFlag?.index == i ? "private" : "public"
            source += "  \(access) \(keyword) \(quoted(field)): \(type(i))\n"
        }
        if let presenceFlag {
            source += "  public var \(quoted(presenceFlag.name)): Swift.Bool { get set }\n"
        }
        let labels = zip(parameters, self.labels).map { i, label in
            let argument = label == "_" ? "_ value" + String(i) : quoted(label)
            let parameter = argument + ": " + type(i)
            if optionalDoubleParameter == i { return parameter + "? = nil" }
            if let flags = scalarFlags, flags.defaults & (1 << i) != 0 {
                if isBool(i) { return parameter + (flags.trueDefaults & (1 << i) != 0 ? " = true" : " = false") }
                return parameter + (isOptionalDouble(i) ? " = nil" : " = 0")
            }
            if let boolPair, boolPair.defaults & (1 << i) != 0 {
                return parameter + (boolPair.trueDefaults & (1 << i) != 0 ? " = true" : " = false")
            }
            if let numeric, numeric.defaults & (1 << i) != 0 {
                return parameter + (isOptionalDouble(i) ? " = nil" : " = 0")
            }
            guard let managed, managed.defaults & (1 << i) != 0 else { return parameter }
            if let key = storedArguments?[i] { return parameter + " = " + quoted(name) + "." + quoted(key) }
            if let value = defaultStrings?[i] { return parameter + " = \"" + value + "\"" }
            if let other = otherIntegers?.first(where: { $0.index == i }) { return parameter + " = " + String(other.value) }
            if let literalDefault, literalDefault.index == i { return parameter + " = " + String(literalDefault.value) }
            if integerDefault == fields[i] { return parameter + " = " + quoted(name) + "." + quoted(fields[i]) }
            if let value = tagField(i)?.initialCase { return parameter + " = ." + quoted(value) }
            if nested?.index == i, let defaultCase { return parameter + " = ." + quoted(defaultCase) }
            if isEmbedded(i) || isNullableString(i) || isOptional(i) || isOptionalTag(i) { return parameter + " = nil" }
            if let arrayDefault, arrayDefault.index == i {
                let list = arrayDefault.values.map { "\"" + $0 + "\"" }.joined(separator: ", ")
                return parameter + " = [" + list + "]"
            }
            if isOptionalList(i) { return parameter + " = nil" }
            if arrayField(i)?.dictionary == true { return parameter + " = [:]" }
            if isList(i) { return parameter + " = []" }
            if spelling(i) == "Int" { return parameter + " = 0" }
            if isString(i) { return parameter + " = \"\"" }
            return parameter + (managed.trueDefaults & (1 << i) != 0 ? " = true" : " = false")
        }.joined(separator: ", ")
        if parsingOnly != true && internalMemberwise != true { source += "  public init(\(labels))\n" }
        for member in members ?? [] where !member.arrayExtension { source += member.declaration(owner: name) }
        for flag in flagGetters ?? [] { source += "  public var \(quoted(flag)): Swift.Bool { get }\n" }
        for projection in projections ?? [] {
            let label = quoted(projection.name), type = quoted(projection.type)
            if projection.initializer { source += "  public init\(projection.infallible == true ? "" : "?")(\(label): \(type))\n" }
            else if let argument = projection.listLabel {
                source += "  public static func \(label)(\(quoted(argument)): \(type)) -> [\(quoted(leafName))]?\n"
            } else { source += "  public var \(label): \(type) { get }\n" }
        }
        if hasCoders {
            source += "  public init(from decoder: any Swift.Decoder) throws\n"
            source += "  public func encode(to encoder: any Swift.Encoder) throws\n"
        }
        // String-backed RawRepresentable records inherit the standard
        // library's generic equality and hashing implementations.
        if equatable && rawString != true {
            // The synthesized witness has a different symbol from an
            // explicit operator declaration in a textual interface.
            source += "  @_implements(Swift.Equatable, ==(_:_:)) public static func __derived_struct_equals"
            source += "(_ a: \(quoted(leafName)), _ b: \(quoted(leafName))) -> Swift.Bool\n"
        }
        if hashable && rawString != true {
            source += "  public var hashValue: Swift.Int { get }\n"
            source += "  public func hash(into hasher: inout Swift.Hasher)\n"
        }
        source += "}\n"
        for nested in tags where nested.external != true && nested.plain != true && seenTags.remove(nested.name) != nil {
            source += "extension " + quoted(name) + "." + quoted(nested.name) + " : Swift.RawRepresentable {}\n"
        }
        for method in factories ?? [] {
            source += "  public static func " + quoted(method) + "(_ text: Swift.String) -> " + quoted(leafName) + "?\n"
        }
        if parentName != nil { source += "}\n" }
        return source
    }

    private func quoted(_ name: String) -> String { "`\(name)`" }
}

extension FileTree {
    // Restrict the stored getter to literal leaves. References or calls
    // would require shared lazy storage for internal reads as well.
    private func literalText(_ node: NodeID) -> Bool {
        if self[node].kind == .string { return true }
        return self[node].kind == .binary && text(node) == "+" && children(node).allSatisfy(literalText)
    }

    // A constructor with a single implicit enum case can supply a
    // stored static value. The record ABI validates its full layout.
    mutating func lowerTagConstants() {
        var lowered: Set<Int> = []
        for property in staticProperties where property.isPublic {
            let call = property.value
            if self[call].kind == .array, property.type == "[String]" ||
                (property.type == nil && !children(call).isEmpty),
               records.contains(where: { $0.name == property.owner }) || publicNamespaces.contains(property.owner),
               children(call).allSatisfy({ self[$0].kind == .string }) {
                let body = append(.block, at: property.offset, children: [call])
                functions.append(Function(name: property.name, offset: property.offset, parameters: [],
                                          result: "[String]", body: body, owner: property.owner, kind: .typeGetter, isPublic: true))
                storedGetterOffsets.insert(property.offset)
                lowered.insert(property.offset)
                continue
            }
            if self[call].kind == .array, let first = children(call).first,
               enumerations.contains(where: { text($0) == property.owner && equatableEnums.contains($0) }),
               property.type == nil || property.type == "[" + text(first) + "]",
               children(call).allSatisfy({ element in
                   self[element].kind == .call && text(element) == text(first) &&
                   children(element).allSatisfy { argument in
                       self[argument].kind == .argument && children(argument).first.map { self[$0].kind == .string } == true
                   }
               }) {
                let result = "[" + text(first) + "]"
                let body = append(.block, at: property.offset, children: [call])
                functions.append(Function(name: property.name, offset: property.offset, parameters: [],
                                          result: result, body: body, owner: property.owner, kind: .typeGetter, isPublic: true))
                storedGetterOffsets.insert(property.offset)
                lowered.insert(property.offset)
                continue
            }
            if (property.type == nil || property.type == "String"), literalText(call) {
                let body = append(.block, at: property.offset, children: [call])
                functions.append(Function(name: property.name, offset: property.offset, parameters: [],
                                          result: "String", body: body, owner: property.owner, kind: .typeGetter, isPublic: true))
                storedGetterOffsets.insert(property.offset)
                lowered.insert(property.offset)
                continue
            }
            guard self[call].kind == .call, text(call) == property.owner,
                  property.type == nil || property.type == property.owner,
                  children(call).count == 1, let argument = children(call).first,
                  self[argument].kind == .member, children(argument).isEmpty,
                  let record = records.first(where: { $0.name == property.owner }),
                  record.fields.count == 2, let first = record.fields.first,
                  let tag = children(first).first,
                  enumerations.contains(where: { text($0) == property.owner + "." + text(tag) })
            else { continue }
            let body = append(.block, at: property.offset, children: [call])
            functions.append(Function(name: property.name, offset: property.offset, parameters: [],
                                      result: property.owner, body: body, owner: property.owner, kind: .typeGetter, isPublic: true))
            storedGetterOffsets.insert(property.offset)
            lowered.insert(property.offset)
        }
        staticProperties.removeAll { lowered.contains($0.offset) }
    }

    // Accept only literal arithmetic and references to stored integer
    // literals. General lazy initialization requires a shared internal
    // addressor as well as the public one.
    mutating func lowerIntegerRecords() {
        guard !staticProperties.isEmpty else { return }
        var lowered: Set<Int> = []
        for property in staticProperties where property.isPublic {
            let call = property.value
            guard self[call].kind == .call, text(call) == property.owner,
                  property.type == nil || property.type == property.owner else { continue }
            let constructors = functions.filter { $0.owner == property.owner && $0.kind == .initializer }
            guard constructors.count == 1, let initFn = constructors.first, !initFn.isThrowing,
                  children(initFn.body).allSatisfy({ statement in
                      guard self[statement].kind == .assign, text(statement) == "=",
                            let lhs = children(statement).first, let base = memberBase(lhs, text(lhs)),
                            self[base].kind == .reference, text(base) == "self",
                            let rhs = children(statement).last, self[rhs].kind == .reference else { return false }
                      return initFn.parameters.contains { text($0) == text(rhs) }
                  }) else { continue }
            // Missing arguments are safe only for literal defaults. Leave
            // labels, types and the binding of omitted arguments to the
            // ordinary call checker, including the all-default case.
            let boolPair = initFn.parameters.count == 2 && initFn.parameters.allSatisfy { parameter in
                let parts = children(parameter)
                guard let type = parts.first, text(type) == "Bool" else { return false }
                return parts.count == 2 || (parts.count == 3 && self[parts.last!].kind == .boolean)
            }
            guard boolPair || initFn.parameters.count == children(call).count else { continue }
            let literals = Set(functions.compactMap { fn -> String? in
                guard fn.owner == property.owner, fn.kind == .typeGetter, storedGetterOffsets.contains(fn.offset),
                      fn.result == "Int" || fn.result == "Int64",
                      let value = children(fn.body).first, self[value].kind == .integer else { return nil }
                return fn.name
            })
            func constant(_ id: NodeID) -> Bool {
                switch self[id].kind {
                case .boolean: boolPair
                case .integer: true
                case .reference: literals.contains(text(id))
                case .argument: children(id).allSatisfy(constant)
                case .binary: ["+", "-", "*"].contains(text(id)) && children(id).allSatisfy(constant)
                default: false
                }
            }
            guard children(call).allSatisfy(constant) else { continue }
            let body = append(.block, at: property.offset, children: [call])
            functions.append(Function(name: property.name, offset: property.offset, parameters: [],
                                      result: property.owner, body: body, owner: property.owner, kind: .typeGetter, isPublic: true))
            storedGetterOffsets.insert(property.offset)
            lowered.insert(property.offset)
        }
        staticProperties.removeAll { lowered.contains($0.offset) }
    }

    // Lower a pair of single-value Codable witnesses as one unit. Only
    // remove the functions after checking every statement and argument.
    mutating func lowerStringCoders() {
        for inheritance in inheritances where children(inheritance).contains(where: { text($0) == "RawRepresentable" }) {
            let owner = text(inheritance)
            let members = functions.filter { $0.owner == owner && $0.isThrowing }
            guard members.count == 2, let decoder = members.first(where: { $0.kind == .initializer }),
                  let encoder = members.first(where: { $0.kind == .method && $0.name == "encode" }),
                  decoder.result == "Self", encoder.result == "Void",
                  let input = coderArgument(decoder, "from", "Decoder"),
                  let output = coderArgument(encoder, "to", "Encoder"),
                  matchesDecoder(decoder.body, input), matchesEncoder(encoder.body, output),
                  transparentRawInitializer(owner)
            else { continue }
            singleStringCoders.insert(owner)
            lowerRawConstants(owner)
            functions.removeAll { $0.owner == owner && $0.isThrowing }
        }
    }

    // Both the generic witness and literal propagation rely on an exact
    // identity initializer. Do not erase transformations or effects.
    private func transparentRawInitializer(_ owner: String) -> Bool {
        let initializers = functions.filter { $0.owner == owner && $0.kind == .initializer && !$0.isThrowing }
        guard initializers.count == 1, let fn = initializers.first, fn.result == "Self",
              coderArgument(fn, "rawValue", "String") == "rawValue",
              children(fn.body).count == 1, let assignment = children(fn.body).first,
              self[assignment].kind == .assign, text(assignment) == "=",
              let lhs = children(assignment).first, let base = memberBase(lhs, "rawValue"),
              self[base].kind == .reference, text(base) == "self",
              let rhs = children(assignment).last, self[rhs].kind == .reference, text(rhs) == "rawValue"
        else { return false }
        return true
    }

    private mutating func lowerRawConstants(_ owner: String) {
        var literals: Set<String> = []
        var lowered: Set<Int> = []
        for property in staticProperties where property.owner == owner && property.isPublic {
            let value = property.value
            let type: String
            if self[value].kind == .call, text(value) == owner, children(value).count == 1,
               let arg = children(value).first, self[arg].kind == .argument, text(arg) == "rawValue",
               let literal = children(arg).first, self[literal].kind == .string,
               property.type == nil || property.type == owner {
                type = owner
                literals.insert(property.name)
            } else if self[value].kind == .array, property.type == "[" + owner + "]",
                      children(value).allSatisfy({ self[$0].kind == .member && children($0).isEmpty && literals.contains(text($0)) }) {
                type = "[" + owner + "]"
            } else { continue }
            let body = append(.block, at: property.offset, children: [value])
            functions.append(Function(name: property.name, offset: property.offset, parameters: [], result: type,
                                      body: body, owner: owner, kind: .typeGetter, isPublic: true))
            storedGetterOffsets.insert(property.offset)
            lowered.insert(property.offset)
        }
        staticProperties.removeAll { lowered.contains($0.offset) }
    }

    // Specialize a straight-line keyed initializer only if each read
    // matches the stored type, key, order, and missing-value semantics.
    mutating func lowerKeyedDecoders() {
        for record in records {
            let owner = record.name
            let methods = functions.filter { $0.owner == owner && $0.isThrowing }
            guard methods.count == 1, let fn = methods.first, fn.kind == .initializer,
                  fn.result == "Self", let input = coderArgument(fn, "from", "Decoder"),
                  let inheritance = inheritances.first(where: { text($0) == owner }),
                  children(inheritance).contains(where: { text($0) == "Codable" }),
                  let defaults = keyedDefaults(record, fn.body, input) else { continue }
            // Encoding and decoding traverse one table. The custom decoder
            // reads in field order, so the explicit cases must agree with it.
            // WordRecord validates the raw strings and CodingKey conformance.
            let type = owner + ".CodingKeys"
            if let keys = enumerations.first(where: { text($0) == type }) {
                guard !publicNominals.contains(type),
                      children(keys).map(text) == record.fields.map(text) else { continue }
            }
            keyedDefaultsByOwner[owner] = defaults
            functions.removeAll { $0.owner == owner && $0.isThrowing }
        }
    }

    private func keyedDefaults(_ record: Record, _ body: NodeID, _ input: String) -> [String: KeyedDefault]? {
        let statements = children(body)
        guard statements.count <= record.fields.count + 1, let binding = statements.first,
              self[binding].kind == .constant, children(binding).count == 2,
              let annotation = children(binding).first, text(annotation).isEmpty,
              let rhs = children(binding).last, let (getter, argument) = triedCall(rhs),
              let base = memberBase(getter, "container"), self[base].kind == .reference, text(base) == input,
              self[argument].kind == .argument, text(argument) == "keyedBy",
              let type = children(argument).first, let keys = memberBase(type, "self"),
              self[keys].kind == .reference, text(keys) == "CodingKeys" else { return nil }
        var defaults: [String: KeyedDefault] = [:]
        var reads = statements.dropFirst()
        for field in record.fields {
            let name = text(field)
            guard name != input, name != text(binding), self[field].kind == .variable,
                  let declared = children(field).first else { return nil }
            let spelling = text(declared)
            let optional = spelling.hasSuffix("?")
            guard let statement = reads.first, self[statement].kind == .assign, text(statement) == "=",
                  let lhs = children(statement).first, self[lhs].kind == .reference, text(lhs) == name,
                  var expr = children(statement).last else {
                guard optional, children(field).count == 1 else { return nil }
                defaults[name] = .skip
                continue
            }
            reads = reads.dropFirst()
            if optional, self[expr].kind == .binary, text(expr) == "??", let first = children(expr).first,
               let last = children(expr).last, text(last) == "nil", self[last].kind == .reference,
               self[first].kind == .tryExpr, text(first) == "?" { expr = first }
            guard self[expr].kind == .tryExpr, var call = children(expr).first else { return nil }
            if text(expr) == "?", optional { defaults[name] = .tolerate }
            else if !text(expr).isEmpty { return nil }
            if spelling == "Bool?", self[call].kind == .conditional, defaults[name] == nil {
                let parts = Array(children(call))
                guard parts.count == 3, self[parts[0]].kind == .binary, text(parts[0]) == "==",
                      text(parts[1]) == "true", text(parts[2]) == "nil",
                      let rhs = children(parts[0]).last, text(rhs) == "true",
                      let base = children(parts[0]).first else { return nil }
                call = base
                defaults[name] = .trueOnly
            }
            let expected = optional ? String(spelling.dropLast()) : spelling
            if self[call].kind == .binary && text(call) == "??" {
                guard !optional, let fallback = children(call).last, let first = children(call).first else { return nil }
                switch self[fallback].kind {
                case .string where spelling == "String" && text(fallback) == "\"\"": defaults[name] = .empty
                case .string where spelling == "String":
                    let bytes = Array(text(fallback).utf8)
                    guard bytes.count == 3, bytes.first == 34, bytes.last == 34, (32...126).contains(bytes[1]) else { return nil }
                    defaults[name] = .ascii(Int(bytes[1]))
                case .boolean where spelling == "Bool": defaults[name] = .flag(text(fallback) == "true")
                case .integer where text(fallback) == "0" && ["Int", "Double"].contains(spelling):
                    defaults[name] = .zero
                case .array where spelling.hasPrefix("[") && children(fallback).isEmpty: defaults[name] = .empty
                case .member where children(fallback).isEmpty: defaults[name] = .enumCase(text(fallback))
                case .member where spelling == "String" || spelling == "[String]":
                    guard children(fallback).count == 1, let base = children(fallback).first, self[base].kind == .reference,
                          text(base) == "Self" || (text(base) == record.name && text(base) != input &&
                              text(base) != text(binding) && !record.fields.contains(where: { text($0) == text(base) }))
                    else { return nil }
                    defaults[name] = .stored(text(fallback))
                default: return nil
                }
                call = first
            }
            let operation = optional || defaults[name] != nil ? "decodeIfPresent" : "decode"
            let args = Array(children(call))
            guard self[call].kind == .invoke, args.count == 3,
                  let local = memberBase(args[0], operation), self[local].kind == .reference, text(local) == text(binding),
                  let value = memberBase(args[1], "self"), self[args[2]].kind == .argument, text(args[2]) == "forKey",
                  let key = children(args[2]).first, self[key].kind == .member, children(key).isEmpty, text(key) == name
            else { return nil }
            if self[value].kind == .array {
                guard children(value).count == 1, let element = children(value).first,
                      self[element].kind == .reference, expected == "[" + text(element) + "]" else { return nil }
            } else if self[value].kind != .reference || text(value) != expected { return nil }
        }
        return reads.isEmpty ? defaults : nil
    }

    private func coderArgument(_ fn: Function, _ label: String, _ type: String) -> String? {
        guard fn.isPublic, fn.parameters.count == 1, let arg = fn.parameters.first,
              children(arg).map(text) == [type, label] else { return nil }
        return text(arg)
    }

    private func memberBase(_ node: NodeID, _ name: String) -> NodeID? {
        guard self[node].kind == .member, text(node) == name, children(node).count == 1 else { return nil }
        return children(node).first
    }

    private func containerCall(_ node: NodeID, _ input: String) -> Bool {
        guard self[node].kind == .invoke, children(node).count == 1,
              let getter = children(node).first, let base = memberBase(getter, "singleValueContainer")
        else { return false }
        return self[base].kind == .reference && text(base) == input
    }

    private func triedCall(_ node: NodeID) -> (NodeID, NodeID)? {
        guard self[node].kind == .tryExpr, text(node).isEmpty, let call = children(node).first,
              self[call].kind == .invoke, children(call).count == 2,
              let fn = children(call).first, let arg = children(call).last else { return nil }
        return (fn, arg)
    }

    private func matchesDecoder(_ body: NodeID, _ input: String) -> Bool {
        guard input != "rawValue", children(body).count == 1, let assignment = children(body).first,
              self[assignment].kind == .assign, text(assignment) == "=",
              let field = children(assignment).first, self[field].kind == .reference, text(field) == "rawValue",
              let rhs = children(assignment).last, let (fn, type) = triedCall(rhs),
              let container = memberBase(fn, "decode"), containerCall(container, input),
              let base = memberBase(type, "self") else { return false }
        return self[base].kind == .reference && text(base) == "String"
    }

    private func matchesEncoder(_ body: NodeID, _ output: String) -> Bool {
        guard output != "rawValue", children(body).count == 2, let binding = children(body).first,
              self[binding].kind == .variable, text(binding) != "rawValue",
              let type = children(binding).first, text(type).isEmpty,
              let call = children(binding).last, containerCall(call, output),
              let statement = children(body).last, let (fn, field) = triedCall(statement),
              let local = memberBase(fn, "encode"), self[local].kind == .reference, text(local) == text(binding)
        else { return false }
        return self[field].kind == .reference && text(field) == "rawValue"
    }
}

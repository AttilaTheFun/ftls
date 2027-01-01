public struct SourceFile: Sendable, Equatable {
    public let name: String
    public let source: String

    public init(name: String, source: String) {
        self.name = name
        self.source = source
    }

    /// Swift compares identifier spellings by bytes. A String-keyed scope can
    /// otherwise bind a reference to a different, canonically equivalent name.
    /// Keep only the NFC representative until every lookup uses byte keys.
    @_spi(IdentifierSpelling)
    public func checkIdentifierSpelling(_ text: String, at offset: Int) throws {
        guard !text.utf8.allSatisfy({ $0 < 128 }) else { return }
        // Use the standard library on WASI as well. Never rewrite the source.
        guard !text.utf8.elementsEqual(text._nfcCodeUnits) else { return }
        // SwiftSyntax includes the backticks. Report the same payload and
        // offset as the native lexer, preserving the delimiters for a fix.
        let raw = text.utf8.first == 96 && text.utf8.last == 96
        let name = raw ? String(decoding: text.utf8.dropFirst().dropLast(), as: UTF8.self) : text
        let normalized = String(decoding: Array(name._nfcCodeUnits), as: UTF8.self)
        let shared = zip(name.unicodeScalars, normalized.unicodeScalars).lazy.prefix { $0 == $1 }.count
        let start = name.unicodeScalars.prefix(49).count <= 48 ? 0 : max(0, shared - 16)
        func describe(_ spelling: String) -> String {
            // Keep the first mismatch visible even in a very long identifier.
            let scalars = spelling.unicodeScalars.dropFirst(start)
            let excerpt = scalars.prefix(48)
            let points = excerpt.map { scalar in
                let hex = String(scalar.value, radix: 16, uppercase: true)
                return "U+" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex
            }
            let tick = raw ? "\u{60}" : ""
            let value = (start > 0 ? "…" : "") + String(excerpt) + (excerpt.endIndex != scalars.endIndex ? "…" : "")
            return "'\(tick)\(value)\(tick)' (\(points.joined(separator: " ")))"
        }
        throw error(offset, "non-NFC identifier \(describe(name)) is not supported yet. Use NFC \(describe(normalized))")
    }

    public func error(_ offset: Int, _ message: String) -> CompilerDiagnostic {
        let prefix = source.utf8.prefix(max(0, offset))
        let last = prefix.lastIndex(of: 10).map { prefix.index(after: $0) } ?? prefix.startIndex
        return CompilerDiagnostic(file: name, offset: offset,
            line: 1 + prefix.count(where: { $0 == 10 }),
            column: 1 + prefix.distance(from: last, to: prefix.endIndex), message: message)
    }
}

public struct CompilerDiagnostic: Error, Codable, CustomStringConvertible, Sendable {
    public let file: String
    public let offset: Int
    public let line: Int
    public let column: Int
    public let message: String
    public var description: String { "\(file):\(line):\(column): error: \(message)" }
}

public protocol SourceParser: Sendable {
    func parse(_ file: SourceFile) throws -> FileTree
}

public struct NodeID: Sendable, Hashable {
    fileprivate let index: UInt32
}

public enum Operation: UInt8, Sendable {
    case accessors, typedClosure, tupleLoop, guardedPattern, dictionary, functionReference, tryExpr
    case optionalChain, chainInput, casePattern, caseBinding
    case block, parameter, variable, constant, assign, branch, loop, forRange, exit, call
    case reference, integer, floating, boolean, prefix, partialRange, binary
    case tuple, destructure, localFunction, uninitialized
    case member, invoke, argument, array, subscriptCall, unwrap, conditional, guardStmt, selection, arm
    case breakStmt, continueStmt, string, builder, interpolation, optionalBinding, conditions, transform, statementSwitch, keyPath, closureArgument
    case throwStmt
}

/// Variable length payloads live in flat side tables. IDs belong to one file.
public struct Node: Sendable {
    public let kind: Operation
    public let offset: UInt32
    fileprivate let text: UInt32
    fileprivate let first: UInt32
    fileprivate let count: UInt32
}

public struct Record: Sendable {
    public let name: String
    public let offset: Int
    public let fields: [NodeID]
    public let equatable: Bool
    public let hasInitializer: Bool

    public init(name: String, offset: Int, fields: [NodeID], equatable: Bool, hasInitializer: Bool) {
        self.name = name
        self.offset = offset
        self.fields = fields
        self.equatable = equatable
        self.hasInitializer = hasInitializer
    }
}

public struct Function: Sendable {
    public enum Kind: Sendable {
        case free, method, mutatingMethod, typeMethod, finalMethod, initializer, deinitializer, getter, typeGetter, subscriptGetter
    }
    public let owner: String
    public let isPublic: Bool
    public let isThrowing: Bool
    public let isAsync: Bool
    public let mainActorOffset: Int?
    public let kind: Kind
    public let name: String
    public let offset: Int
    public let parameters: [NodeID]
    public let result: String
    public let body: NodeID
    /// Exclusive UTF-8 end of the definition. Zero opts out of partial reuse.
    public let endOffset: Int

    public init(name: String, offset: Int, parameters: [NodeID], result: String, body: NodeID,
                owner: String = "", kind: Kind = .free, endOffset: Int = 0, isPublic: Bool = false,
                isThrowing: Bool = false, isAsync: Bool = false, mainActorOffset: Int? = nil) {
        self.mainActorOffset = mainActorOffset
        self.isThrowing = isThrowing
        self.isAsync = isAsync
        self.isPublic = isPublic
        self.endOffset = endOffset
        self.owner = owner
        self.kind = kind
        self.name = name
        self.offset = offset
        self.parameters = parameters
        self.result = result
        self.body = body
    }
}

/// A reserved line comment retained by both parsers for compiler plugins.
/// The byte offset points at the first slash.
public struct Directive: Sendable {
    public let offset: Int
    public let text: String
    public let validPrefix: Bool

    public init?(offset: Int, comment: String) {
        guard comment.hasPrefix("//") else { return nil }
        let body = comment.dropFirst(2).drop(while: { $0 == " " || $0 == "\t" })
        self.offset = offset
        validPrefix = body.hasPrefix("ftls:")
        if validPrefix {
            text = String(body.dropFirst(5))
        } else {
            // Retain likely misspellings for diagnostics only. Never treat
            // a doc comment or a differently cased prefix as a contract.
            let candidate = body.drop(while: { $0 == "/" || $0.isWhitespace })
            guard candidate.prefix(4).lowercased() == "ftls" else { return nil }
            let tail = candidate.dropFirst(4).drop(while: { $0.isWhitespace })
            guard tail.first == ":" || tail.prefix(5).lowercased() == "prove" else { return nil }
            text = String(body)
        }
    }
}

/// Public protocol requirements retain source order for Swift witness dispatch.
public struct ProtocolDecl: Equatable, Codable, Sendable {
    /// A synchronous callback. The enclosing parameter or property names
    /// its result. Isolation belongs to the callback independently of the
    /// method receiving it.
    public struct Callback: Equatable, Codable, Sendable {
        public let inputs: [String]
        public let mainActor: Bool
        public let sendable: Bool

        public init?(inputs: [String], attributes: [String], parameter: Bool) {
            var names = Set(attributes)
            guard names.count == attributes.count, (names.remove("escaping") != nil) == parameter,
                  !names.isEmpty, names.isSubset(of: ["MainActor", "Sendable"]),
                  !parameter || names.contains("Sendable")
            else { return nil }
            self.inputs = inputs
            self.mainActor = names.contains("MainActor")
            self.sendable = names.contains("Sendable")
        }
    }

    /// Optional function storage. Its type is not an escaping parameter.
    public struct CallbackProperty: Equatable, Codable, Sendable {
        public let callback: Callback
        public let settable: Bool

        public init(callback: Callback, settable: Bool) {
            self.callback = callback
            self.settable = settable
        }
    }

    public struct Parameter: Equatable, Codable, Sendable {
        public let label: String
        public let name: String
        public let type: String
        public let callback: Callback?

        public init(label: String, name: String, type: String, callback: Callback? = nil) {
            self.label = label
            self.name = name
            self.type = type
            self.callback = callback
        }
    }

    public struct Requirement: Equatable, Codable, Sendable {
        public let name: String
        public let parameters: [Parameter]
        public let result: String
        public let getter: Bool
        public let callbackProperty: CallbackProperty?
        public let isAsync: Bool
        public let isThrowing: Bool

        public init(name: String, parameters: [Parameter] = [], result: String,
                    getter: Bool = false, callbackProperty: CallbackProperty? = nil,
                    isAsync: Bool = false, isThrowing: Bool = false) {
            self.name = name
            self.parameters = parameters
            self.result = result
            self.getter = getter
            self.callbackProperty = callbackProperty
            self.isAsync = isAsync
            self.isThrowing = isThrowing
        }
    }

    public let name: String
    public let mainActor: Bool
    public let bases: [String]
    public let requirements: [Requirement]
    /// Public extension implementations, populated when the module joins
    /// declarations across files. Only nullary requirements are eligible.
    public var defaultMethods: [String]?
    /// Indices distinguish default implementations of overloaded requirements.
    public var forwardingMethods: [Int]?
    /// Signatures of synchronous extension methods with String arguments.
    /// An extension may supply a requirement or add a new method. Only
    /// requirements occupy witness table entries.
    public var stringMethods: [Requirement]?
    /// Requirement ordinals with a synchronous implementation accepting
    /// a borrowed Swift.Error existential.
    public var errorMethods: [Int]?
    /// Indices of nonisolated, async throwing extension implementations.
    public var asyncMethods: [Int]?

    public var hasCallbacks: Bool {
        requirements.contains { $0.callbackProperty != nil || $0.parameters.contains { $0.callback != nil } }
    }

    public init(name: String, mainActor: Bool, bases: [String], requirements: [Requirement]) {
        self.name = name
        self.mainActor = mainActor
        self.bases = bases
        self.requirements = requirements
    }
}

/// Fixed-layout root class. The initializer transfers each argument to
/// a distinct field. Parameter order need not match declaration order.
public struct RootClass: Codable, Equatable, Sendable {
    /// Only unescaped identifiers are supported in this grammar.
    public static func accepts(_ identifier: String) -> Bool {
        switch identifier {
        case "_", "Any", "Self", "self", "super", "init", "deinit", "import", "inout",
             "let", "var", "class", "struct", "protocol", "extension", "enum", "case",
             "func", "associatedtype", "operator", "typealias", "subscript", "precedencegroup",
             "private", "fileprivate", "internal", "public", "static", "where", "is", "as",
             "if", "else", "switch", "default", "guard", "for", "in", "while", "repeat",
             "continue", "break", "fallthrough", "defer", "return", "do", "catch", "throw",
             "try", "throws", "rethrows", "true", "false", "nil", "borrowing", "consuming":
            return false
        default: return !identifier.hasPrefix("$")
        }
    }

    public let name: String
    public let field: String
    public let type: String
    /// Absent for nonisolated classes and pre-isolation interfaces.
    public let mainActor: Bool?
    /// Public static let properties initialized by calling this class's init().
    public let staticInstances: [String]?
    /// Mutable fields whose setter is accessible only in this class.
    public let privateSetters: [String]?
    /// These stored fields occupy real slots but are only visible inside the class.
    public let privateFields: [String]?
    /// Observed storage still occupies its declared slot. A client must
    /// write through the accessors even in a whole-module build.
    public let observedField: String?
    /// Absent for immutable storage in existing module interfaces.
    public let mutable: Bool?
    public enum Initial: Codable, Equatable, Sendable {
        case integer(Int64)
        case emptyText
        case absentText
        case absentCallback
        case absentRecordCallback(String)
        case absentRecord(String)

        public var type: String {
            switch self {
            case .integer: "Int"
            case .emptyText: "String"
            case .absentText: "String?"
            case .absentCallback: "(() -> Void)?"
            case .absentRecordCallback(let name): "((\(name)) -> Void)?"
            case .absentRecord(let name): name + "?"
            }
        }

        public static func decimal(_ text: String) -> Initial? {
            let digits = text.utf8.dropFirst(text.hasPrefix("-") ? 1 : 0)
            guard digits.allSatisfy({ (48...57).contains($0) }), let value = Int64(text) else { return nil }
            return .integer(value)
        }
    }
    public struct Field: Codable, Equatable, Sendable {
        public let name, type: String
        public let mutable: Bool
        public let initial: Initial?
        public var optionalRecord: String? {
            if case .absentRecord(let name) = initial { return name }
            return nil
        }
        public var callbackInput: String? {
            if case .absentRecordCallback(let name) = initial { return name }
            return nil
        }
        public var isCallback: Bool { type == "(() -> Void)?" || callbackInput != nil }
        public var isPair: Bool { isText || isCallback }
        public var isText: Bool { type == "String" || type == "String?" }
        public init(_ name: String, _ type: String, mutable: Bool, initial: Initial? = nil) {
            self.initial = initial
            self.name = name
            self.type = type
            self.mutable = mutable
        }
    }
    public struct Parameter: Codable, Equatable, Sendable {
        public let label: String
        public let field: Int
    }
    // Keep the original single-field wire format for modules 112–115.
    private let initial: Initial?
    private let additional: [Field]?
    private let initializer: [Parameter]?
    public var fields: [Field] {
        [Field(field, type, mutable: mutable == true, initial: initial)] + (additional ?? [])
    }
    public var hasDefaults: Bool { initial != nil || additional?.contains { $0.initial != nil } == true }
    public var parameters: [Parameter] { initializer ?? [Parameter(label: "_", field: 0)] }
    public var hasLayout: Bool { additional != nil || initializer != nil }
    public var validLayout: Bool {
        let storage = fields
        if let names = staticInstances {
            guard mainActor == true, parameters.isEmpty, (1...8).contains(names.count),
                  Set(names).count == names.count, names.allSatisfy(Self.accepts),
                  Set(names).isDisjoint(with: storage.map(\.name)) else { return false }
        }
        if let observedField {
            guard storage.contains(where: { $0.name == observedField && $0.mutable && $0.callbackInput != nil }),
                  privateSetters?.contains(observedField) != true else { return false }
        }
        if let names = privateFields {
            guard !names.isEmpty, Set(names).count == names.count, Set(names).isDisjoint(with: privateSetters ?? []),
                  names == storage.filter({ $0.mutable && $0.optionalRecord != nil && names.contains($0.name) }).map(\.name)
            else { return false }
        }
        if let names = privateSetters {
            guard !names.isEmpty, Set(names).count == names.count,
                  names == storage.filter({ $0.mutable && names.contains($0.name) }).map(\.name) else { return false }
        }
        let required = storage.indices.filter { storage[$0].initial == nil }
        guard mainActor != false, mutable != false, additional?.isEmpty != true, storage.count <= 8,
              storage.allSatisfy({ $0.initial == nil || $0.initial?.type == $0.type }),
              storage.allSatisfy({ (!$0.isPair && $0.optionalRecord == nil) || ($0.mutable && $0.initial != nil) }),
              Set(storage.map(\.name)).count == storage.count, parameters.count == required.count,
              parameters.map(\.field).sorted() == required,
              parameters.allSatisfy({ $0.label == "_" || Self.accepts($0.label) }) else { return false }
        return initializer == nil || storage.count > 1 || parameters.first?.label != "_"
    }

    /// Shared check for the direct assignments recognized by both parsers.
    public init?(name: String, fields: [Field], arguments: [(label: String, name: String, type: String)],
                 assignments: [(field: String, argument: String)], mainActor: Bool = false,
                 staticInstances: [String] = [], privateSetters: [String] = [], privateFields: [String] = [],
                 observedField: String? = nil) {
        guard let first = fields.first, fields.count <= 8, arguments.count <= fields.count,
              arguments.count == assignments.count, Set(arguments.map(\.name)).count == arguments.count else { return nil }
        var order: [Parameter] = []
        for arg in arguments {
            guard let assignment = assignments.first(where: { $0.argument == arg.name }),
                  let slot = fields.firstIndex(where: { $0.name == assignment.field }),
                  fields[slot].type == arg.type else { return nil }
            order.append(Parameter(label: arg.label, field: slot))
        }
        self.name = name
        self.mainActor = mainActor ? true : nil
        self.staticInstances = staticInstances.isEmpty ? nil : staticInstances
        self.privateSetters = privateSetters.isEmpty ? nil : privateSetters
        self.privateFields = privateFields.isEmpty ? nil : privateFields
        self.observedField = observedField
        field = first.name
        type = first.type
        mutable = first.mutable ? true : nil
        initial = first.initial
        additional = fields.count == 1 ? nil : Array(fields.dropFirst())
        initializer = fields.count == 1 && order.first?.label == "_" ? nil : order
        guard validLayout else { return nil }
    }

    public init(name: String, field: String, type: String, mutable: Bool = false) {
        self.name = name
        self.field = field
        self.type = type
        self.mutable = mutable ? true : nil
        mainActor = nil
        staticInstances = nil
        privateSetters = nil
        privateFields = nil
        observedField = nil
        initial = nil
        additional = nil
        initializer = nil
    }
}

/// An uninhabited public enum whose main-actor isolated static storage
/// can be initialized entirely in the object file.
public struct ActorNamespace: Codable, Equatable, Sendable {
    public struct Property: Codable, Equatable, Sendable {
        public enum Kind: Codable, Equatable, Sendable {
            case string, boolean(Bool), callback, existential(String)
        }
        public let name: String
        public let kind: Kind

        public init?(name: String, annotation: [String]?, initial: String?) {
            self.name = name
            if initial == "\"\"", annotation == nil || annotation == ["String"] {
                kind = .string
            } else if let initial, let value = Bool(initial), annotation == nil || annotation == ["Bool"] {
                kind = .boolean(value)
            } else if let annotation, initial == nil || initial == "nil" {
                if annotation == ["(", "@", "MainActor", "(", ")", "->", "Void", ")", "?"] {
                    kind = .callback
                } else if annotation.count == 5, annotation.prefix(2) == ["(", "any"], annotation.suffix(2) == [")", "?"] {
                    kind = .existential(annotation[2])
                } else { return nil }
            } else { return nil }
        }
    }

    public let name: String
    public let properties: [Property]
    /// Swift 6 infers Sendable on global-actor function types. The object
    /// and the textual interface must agree about the type of the callback.
    public var sendableCallbacks: Bool?

    public init(name: String, properties: [Property]) {
        self.name = name
        self.properties = properties
    }
}

public struct FileTree: Sendable {
    /// The two accessors must forward to the same qualified property.
    /// A forwarding setter transfers the owned input without modifying it.
    public struct TextForward: Sendable, Equatable {
        public let owner: String
        public let name: String
        public let offset: Int
        public let module: String?
        public let sourceOwner: String
        public let sourceName: String
    }
    public private(set) var textForwards: [TextForward] = []

    public mutating func recordTextForward(_ tokens: [String], owner: String, at offset: Int) throws {
        func invalid() -> CompilerDiagnostic { file.error(offset, "expected an isolated String? get/set forwarding property") }
        guard tokens.starts(with: ["@", "MainActor", "public", "static", "var"]), tokens.count > 12,
              tokens[6..<12].elementsEqual([":", "String", "?", "{", "get", "{"]) else {
            guard tokens.count >= 2 else { throw invalid() }
            throw file.error(offset, "unsupported member attribute '@\(tokens[1])'")
        }
        guard let end = tokens.firstIndex(of: "}") else { throw invalid() }
        let start = tokens[12] == "return" ? 13 : 12
        guard end == start + 3 || end == start + 5 else { throw invalid() }
        let path = Array(tokens[start..<end])
        guard path[1] == ".", path[path.count - 2] == ".",
              tokens[(end + 1)...].elementsEqual(["set", "{"] + path + ["=", "newValue", "}", "}"]),
              path.first != "newValue" else { throw invalid() }
        textForwards.append(TextForward(owner: owner, name: tokens[5], offset: offset,
                                        module: path.count == 5 ? path[0] : nil,
                                        sourceOwner: path[path.count - 3], sourceName: path.last!))
        needsValues = true
    }

    public private(set) var actorNamespaces: [ActorNamespace] = []
    public private(set) var actorNamespaceAttributes: Set<Int> = []

    public mutating func recordNamespace(_ item: ActorNamespace, offset: Int, attribute: Int) {
        actorNamespaces.append(item)
        actorNamespaceAttributes.insert(attribute)
        let id = append(.reference, at: offset, text: item.name)
        enumerations.append(id)
        publicNominals.insert(item.name)
        publicNamespaces.insert(item.name)
        needsValues = true
    }

    public private(set) var rootClasses: [RootClass] = []
    public private(set) var classOffsets: [(name: Int, fieldType: Int)] = []
    public private(set) var classFieldOffsets: [[Int]] = []

    public mutating func recordClass(_ item: RootClass, at offset: Int, fieldType: Int) {
        recordClass(item, at: offset, fieldTypes: [fieldType])
    }
    public mutating func recordClass(_ item: RootClass, at offset: Int, fieldTypes: [Int]) {
        rootClasses.append(item)
        classOffsets.append((offset, fieldTypes.first ?? offset))
        classFieldOffsets.append(fieldTypes)
        needsValues = true
    }

    public var protocols: [ProtocolDecl] = []
    public var publicExtensions: [(owner: String, offset: Int)] = []
    public var directives: [Directive] = []
    public let file: SourceFile
    /// UTF-8 offsets of the attribute and the declaration keyword. Keep
    /// individual extensions and overloaded functions distinct.
    public private(set) var mainActorDeclarations: [(attribute: Int, declaration: Int)] = []

    public mutating func recordMainActor(at offset: Int, declaration: Int) {
        mainActorDeclarations.append((offset, declaration))
        // An attribute-only edit must invalidate the scalar index.
        needsValues = true
    }

    public private(set) var entryType: (name: String, attribute: Int)?

    public mutating func recordEntryType(_ name: String, at offset: Int) throws {
        guard entryType == nil else { throw file.error(offset, "only one @main type is allowed per module") }
        entryType = (name, offset)
        needsValues = true
    }

    /// Spelled attributes only. No class, peer storage or accessor is
    /// lowered until these names can be resolved to a module's macros.
    public private(set) var observationAttributes: [ObservationAttribute] = []

    public mutating func recordObservation(_ attribute: ObservationAttribute) {
        observationAttributes.append(attribute)
        needsValues = true
    }

    public var functions: [Function] = []
    @_spi(PackageCommands) public enum CommandOutput: Sendable {
        case readLine(Int), input, otherwise, endRead, lineBreak
        case literal(NodeID)
        case textProperty(NodeID)
        case integer(Int)
    }
    @_spi(PackageCommands) public internal(set) var commandOutput: [CommandOutput] = []
    public var readWriteProperties: [Function] = []
    public var records: [Record] = []
    /// Static stored properties require once-only initialization. Their
    /// expression must never be evaluated on every property read.
    public struct StaticProperty: Sendable {
        public let owner: String
        public let name: String
        public let isPublic: Bool
        public let type: String?
        public let offset: Int
        public let value: NodeID

        public init(owner: String, name: String, isPublic: Bool, type: String?, offset: Int, value: NodeID) {
            self.owner = owner
            self.name = name
            self.isPublic = isPublic
            self.type = type
            self.offset = offset
            self.value = value
        }
    }
    public var storedGetterOffsets: Set<Int> = []
    public enum KeyedDefault: Sendable {
        case empty, enumCase(String), ascii(Int), flag(Bool), zero, stored(String)
        case skip, tolerate, trueOnly
    }
    public var keyedDefaultsByOwner: [String: [String: KeyedDefault]] = [:]
    public var singleStringCoders: Set<String> = []
    public var staticProperties: [StaticProperty] = []
    /// Internal caseless enums containing only literal scalar constants.
    public var constantNamespaces: [String: [StaticProperty]] = [:]
    public var aliases: [NodeID] = []
    public var operators: [NodeID] = []
    public var enumerations: [NodeID] = []
    public var equatableEnums: Set<NodeID> = []
    public var caseIterableEnums: Set<NodeID> = []
    /// External name of a single associated value, by case declaration or pattern.
    /// A binding may omit its label even if the constructor requires one.
    public var associatedLabels: [NodeID: String] = [:]
    /// Second label, when the enum case declares two associated values.
    public var secondAssociatedLabels: [NodeID: String] = [:]
    public var stringRawValues: [NodeID: [String]] = [:]
    /// A literal constant has no visible initialization effects. Represent
    /// its value with the same getter convention as a computed property.
    public mutating func appendStringConstant(owner: String, name: String, offset: Int,
                                              literal: String, at start: Int, isPublic: Bool) {
        appendLiteralConstant(owner: owner, name: name, offset: offset, literal: literal, at: start,
                              kind: .string, type: "String", isPublic: isPublic)
    }

    public mutating func appendLiteralConstant(owner: String, name: String, offset: Int,
                                               literal: String, at start: Int, kind: Operation,
                                               type: String, isPublic: Bool) {
        storedGetterOffsets.insert(offset)
        let value = append(kind, at: start, text: literal)
        let body = append(.block, at: start, children: [value])
        functions.append(Function(name: name, offset: offset, parameters: [], result: type,
                                  body: body, owner: owner, kind: .typeGetter,
                                  endOffset: start + literal.utf8.count, isPublic: isPublic))
    }

    public var importsFoundation = false
    /// Literal stored properties keyed by the enclosing view body.
    public internal(set) var viewStrings: [NodeID: [String: NodeID]] = [:]
    /// Host-projected Bool bindings, in stored property declaration order.
    public internal(set) var viewBoolStates: [NodeID: [String]] = [:]
    public struct LiveView: Sendable {
        public let body: NodeID
        public let name: String
        public let navigation: Bool
        public struct Record: Sendable {
            public enum Field: Sendable {
                case int, bool, optionalEnum(String, [String])
            }
            public let name: String
            public enum Initialization: Sendable { case required, defaultZero, fixedZero }
            public let fields: [(name: String, type: Field)]
            public let initialization: [Initialization]
            public let key: Int
        }
        public struct Slot: Sendable {
            public let name: String
            public let initial: NodeID
            public enum Kind: Sendable { case int, bool, optionalBool, optionalEnum(String, [String]), intSet, size, records(Record) }
            public let kind: Kind
            public var isBool: Bool { if case .bool = kind { return true }; return false }
            public var isInt: Bool { if case .int = kind { return true }; return false }
            public var record: Record? {
                if case .records(let record) = kind { return record }
                return nil
            }
        }
        public let shared: Bool
        public let snapshot: Bool
        public let colorScheme: String?
        public enum Modifier: String, Sendable {
            case toolbarTitleDisplayMode, defaultScrollAnchor

            public var options: [String] {
                switch self {
                case .toolbarTitleDisplayMode: ["automatic", "inline", "large"]
                case .defaultScrollAnchor: ["center", "top", "bottom", "leading", "trailing",
                                            "topLeading", "topTrailing", "bottomLeading", "bottomTrailing"]
                }
            }
        }
        public struct Helper: Sendable {
            public enum Kind: Sendable { case method, getter, view }
            public let kind: Kind
            public enum Result: Sendable { case view, dimension, integer, action }
            public let result: Result
            public var returnsDimension: Bool { result == .dimension }
            public let colorGetters: [(name: String, body: NodeID)]
            public let parameters: [NodeID]
            public let body: NodeID
        }
        public internal(set) var helpers: [String: Helper] = [:]
        @_spi(PackageViews) public internal(set) var previewCalls: [NodeID] = []
        @_spi(PackageViews) public internal(set) var reservedNames = Set<String>()
        public internal(set) var usedActionBodies: Set<NodeID> = []
        public let modifiers: [String: (method: Modifier, option: Int)]
        public internal(set) var updates: [Range<Int>] = []
        public internal(set) var dimensions: [(name: String, value: NodeID)] = []
        public let colors: [(name: String, value: NodeID)]
        public let slots: [Slot]
        public var state: String { slots[0].name }
        public var initial: NodeID { slots[0].initial }
        public internal(set) var targets: [Int] = []
        public internal(set) var replacements: [Int: NodeID] = [:]
        public internal(set) var snapshotWrites: [Int: NodeID] = [:]
        public var actions: [NodeID: Int] = [:]
    }
    public internal(set) var liveView: LiveView?
    /// First member with a named trailing closure, in source order.
    /// View lowering must reject it until the host supports callbacks.
    public internal(set) var firstNamedCallback: NodeID?
    public internal(set) var viewBodies = false
    public var moduleImports: [NodeID] = []
    public var publicTypeOffset: Int?
    /// Declared access. Effective access also depends on enclosing types.
    public var publicNominals: Set<String> = []
    public var publicFields: Set<NodeID> = []
    public enum Restriction: String, Sendable { case lexical, file }
    /// Indexed by the UTF-8 offset of a member name within its own file.
    public var restrictions: [Int: Restriction] = [:]
    public var privateNominals: Set<String> = []

    public mutating func restrict(_ access: Restriction?, from first: Int) {
        guard let access else { return }
        for function in functions[first...] { restrictions[function.offset] = access }
    }
    /// Top-level caseless enums with public static methods or constants.
    public var publicNamespaces: Set<String> = []
    public mutating func recordNamespace(_ name: String, from first: Int) {
        if functions[first...].contains(where: {
            $0.owner == name && $0.isPublic && ($0.kind == .typeMethod || storedGetterOffsets.contains($0.offset))
        }) || staticProperties.contains(where: { $0.owner == name && $0.isPublic })
            || textForwards.contains(where: { $0.owner == name }) {
            publicNamespaces.insert(name)
        }
    }
    /// Protocol requirements retained for synthesis and interface emission.
    /// The node carries the type name and its children preserve source order.
    public var inheritances: [NodeID] = []
    public mutating func recordInheritance(_ owner: String, at offset: Int, _ bases: [(String, Int)]) {
        guard !bases.isEmpty else { return }
        let children = bases.map { append(.reference, at: $0.1, text: $0.0) }
        inheritances.append(append(.reference, at: offset, text: owner, children: children))
    }
    public var needsValues = false

    public var calledNames: Set<String> {
        var result: Set<String> = []
        for node in nodes where node.kind == .call { result.insert(strings[Int(node.text)]) }
        return result
    }
    /// Parameters, fields and local type annotations are interned. A
    /// function result lives directly on the declaration instead.
    public var mentionsStringDictionary: Bool {
        symbols["[String:String]"] != nil || functions.contains { $0.result == "[String:String]" }
    }
    private var nodes: [Node] = []
    private var edges: [NodeID] = []
    private var strings: [String] = []
    private var symbols: [String: UInt32] = [:]

    public init(file: SourceFile) {
        self.file = file
        // Avoid repeated arena growth on typical files without overallocating
        // for large comment blocks or invalid input.
        let estimate = min(16_384, file.source.utf8.count / 8)
        nodes.reserveCapacity(estimate)
        edges.reserveCapacity(estimate)
    }

    public subscript(_ id: NodeID) -> Node { nodes[Int(id.index)] }
    public func text(_ id: NodeID) -> String { strings[Int(self[id].text)] }
    public func children(_ id: NodeID) -> ArraySlice<NodeID> {
        let node = self[id]
        return edges[Int(node.first)..<Int(node.first + node.count)]
    }

    /// Each question mark guards the rest of the postfix expression.
    /// Parentheses, argument expressions and closure bodies end their own
    /// chains before the containing expression continues.
    public mutating func finishChains(_ inputs: ArraySlice<(NodeID, Int)>, suffix: NodeID) -> NodeID {
        var result = suffix
        for (base, offset) in inputs.reversed() {
            result = append(.optionalChain, at: offset, children: [base, result])
        }
        return result
    }

    public mutating func append(_ kind: Operation, at offset: Int, text: String = "",
                                children: [NodeID] = []) -> NodeID {
        // Canonical equivalence is correct for identifiers but can merge
        // different Unicode.Scalar values in quoted source text.
        let symbol = kind == .string ? UInt32(strings.count) : (symbols[text] ?? UInt32(strings.count))
        if symbol == strings.count {
            if kind != .string { symbols[text] = symbol }
            strings.append(text)
        }
        let id = NodeID(index: UInt32(nodes.count))
        nodes.append(Node(kind: kind, offset: UInt32(offset), text: symbol,
                          first: UInt32(edges.count), count: UInt32(children.count)))
        edges.append(contentsOf: children)
        return id
    }
}

extension FileTree {
    /// A for-where condition runs after element binding, once per iteration.
    public mutating func filteredLoop(_ block: NodeID, predicate: NodeID?, at offset: Int) -> NodeID {
        guard let predicate else { return block }
        let branch = append(.branch, at: offset, children: [predicate, block])
        return append(.block, at: offset, children: [branch])
    }

    /// Preserve the compact representation for a switch with one
    /// expression per arm or consistent explicit returns. A statement
    /// switch gets a lexical scope for each alternative.
    public mutating func switchNode(at offset: Int, subject: NodeID,
                                    arms: [(offset: Int, patterns: [NodeID], statement: NodeID)]) -> NodeID {
        let fallback = arms.last?.patterns.isEmpty == true
        let returns = arms.first.map { self[$0.statement].kind == .exit } ?? false
        let statements = arms.contains { arm in
            self[arm.statement].kind == .block || self[arm.statement].kind == .assign || self[arm.statement].kind == .continueStmt || self[arm.statement].kind == .breakStmt ||
                (self[arm.statement].kind == .exit) != returns
        }
        var parts = [subject]
        for arm in arms {
            let value: NodeID
            if self[arm.statement].kind == .breakStmt { value = append(.block, at: arm.offset) }
            else if self[arm.statement].kind == .block {
                let items = children(arm.statement)
                if let last = items.last, self[last].kind == .breakStmt {
                    value = append(.block, at: arm.offset, children: Array(items.dropLast()))
                } else { value = arm.statement }
            }
            else if statements { value = append(.block, at: arm.offset, children: [arm.statement]) }
            else if returns, let result = children(arm.statement).first { value = result }
            else { value = arm.statement }
            if arm.patterns.isEmpty { parts.append(value) }
            else { parts.append(append(.arm, at: arm.offset, children: arm.patterns + [value])) }
        }
        let result = append(statements ? .statementSwitch : .selection, at: offset,
                            text: fallback ? "" : "exhaustive", children: parts)
        if returns && !statements { return append(.exit, at: offset, children: [result]) }
        return result
    }
}

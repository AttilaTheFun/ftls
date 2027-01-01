/// Streaming parser for the FTLS language subset.
public struct NativeParser: SourceParser {
    private let command: Bool
    private var builderClosures = false
    @_spi(SDKClients) public init(builderClosures: Bool) {
        self.init()
        self.builderClosures = builderClosures
    }
    private var textOwners = [String: Set<String>]()

    public init() { command = false }
    @_spi(PackageCommands) public init(command: Bool) { self.command = command }
    @_spi(PackageCommands) public init(commandTextOwners: [String: Set<String>]) {
        command = true
        textOwners = commandTextOwners
    }

    /// Decide which grammar to use for a resource-bearing leaf. The full
    /// declaration parser still checks every import, statement and getter.
    @_spi(PackageResources) public static func importsFoundation(_ file: SourceFile) throws -> Bool {
        var source = file.source
        return try source.withUTF8 { bytes in
            var lexer = Lexer(file: file, bytes: bytes)
            var token = try lexer.next()
            while token.text == "import" {
                if try lexer.next().text == "Foundation" { return true }
                token = try lexer.next()
                if token.text == ";" { token = try lexer.next() }
            }
            return false
        }
    }

    public func parse(_ file: SourceFile) throws -> FileTree {
        try parse(file, computedNamespacesOnly: false)
    }

    /// Keep a package constant provider separate from ordinary executable
    /// code. Parse the original expressions, guards and returns unchanged.
    @_spi(PackageResources) public func parseComputedNamespaces(_ file: SourceFile) throws -> FileTree {
        try parse(file, computedNamespacesOnly: true)
    }

    private func parse(_ file: SourceFile, computedNamespacesOnly: Bool) throws -> FileTree {
        var source = file.source
        guard source.utf8.count < UInt32.max else {
            throw file.error(0, "source exceeds 32-bit offset limit")
        }
        return try source.withUTF8 { bytes in
            var parser = Parser(lexer: Lexer(file: file, bytes: bytes), tree: FileTree(file: file))
            parser.builderClosures = builderClosures
            try parser.parse(command: command, computedNamespacesOnly: computedNamespacesOnly,
                             commandOwners: textOwners)
            parser.tree.directives = parser.lexer.directives
            return parser.tree
        }
    }
}

struct Expression {
    var id: NodeID
    var height = 1
}

struct Parser: ~Copyable {
    var lexer: Lexer
    var tree: FileTree
    var commandTextOwners = Set<String>()
    var token = Token()
    var nesting = 0
    var blockEnd = 0
    var builderClosures = false
    var beforeBlock = false
    var viewCoreGraphics = false
    var viewFoundation = false

    func error(_ message: String) -> CompilerDiagnostic { tree.file.error(token.offset, message) }

    @inline(__always)
    mutating func advance() throws { token = try lexer.next() }

    @inline(__always)
    mutating func take(_ text: String) throws -> Bool {
        guard token.text == text else { return false }
        try advance()
        return true
    }

    mutating func require(_ text: String) throws {
        if try !take(text) { throw error("expected '\(text)'") }
    }

    mutating func name() throws -> Token {
        let result = token
        guard result.kind == .identifier else { throw error("expected an identifier") }
        switch result.text {
        case "_", "func", "true", "false", "if", "else", "while", "return", "var", "let",
             "struct", "extension", "class", "import", "for", "do", "throw", "public", "nil",
             "switch", "break", "continue", "guard", "defer", "in", "case", "as", "is":
            throw error("expected an identifier")
        default: break
        }
        try advance()
        return result
    }

    mutating func parse(command: Bool = false, computedNamespacesOnly: Bool = false,
                        commandOwners: [String: Set<String>] = [:]) throws {
        if command { tree.needsValues = true }
        try advance()
        while token.kind != .end {
            if computedNamespacesOnly {
                if try take("import") {
                    if try take("Foundation") {
                        tree.importsFoundation = true
                    } else if try !take("Swift") {
                        throw error("unsupported bundle import '\(token.text)'")
                    }
                } else {
                    try require("public")
                    try enumeration(owner: "", isPublic: true, computedOnly: true)
                }
                try separator(atTopLevel: true)
                continue
            }
            if command {
                if token.text == "print" || token.text == "if" { return try parseCommandOutput() }
                guard ["func", "public", "import", "enum"].contains(token.text) else {
                    throw error("expected imports, scalar functions or command statements")
                }
            }
            var mainActor: Int?, entry: Int?
            var observable: (String, Int)?
            while token.text == "@" {
                let offset = token.offset
                try advance()
                let attribute = try name()
                if attribute.text == "Observable" || token.text == "." {
                    let spelling = try attributeSpelling(attribute.text)
                    guard spelling == "Observable" || spelling == "Observation.Observable" else {
                        throw tree.file.error(offset, "cannot resolve attribute '@\(spelling)' by module")
                    }
                    guard observable == nil else { throw tree.file.error(offset, "duplicate @Observable") }
                    observable = (spelling, offset)
                    continue
                }
                if attribute.text == "main" {
                    guard entry == nil else { throw tree.file.error(offset, "duplicate @main") }
                    entry = offset
                    continue
                }
                guard attribute.text == "MainActor" else {
                    throw tree.file.error(offset, "unsupported declaration attribute '@\(attribute.text)'")
                }
                guard mainActor == nil else { throw tree.file.error(offset, "duplicate @MainActor") }
                guard token.text != "(", token.text != "." else { throw error("expected bare @MainActor") }
                mainActor = offset
            }
            if let observable {
                if let entry { throw tree.file.error(entry, "unsupported @main class") }
                try observationClass(observable, mainActor: mainActor)
                try separator(atTopLevel: true)
                continue
            }
            let isPublic = try take("public")
            if command && isPublic && token.text != "func" { throw error("expected a public function") }
            let limited = !isPublic && (token.text == "private" || token.text == "fileprivate")
            if limited {
                try advance()
                guard ["struct", "extension"].contains(token.text) else { throw error("expected a struct or extension") }
            }
            if let entry, token.text != "struct" && token.text != "enum" {
                throw tree.file.error(entry, "@main requires a supported top-level struct or enum")
            }
            if let mainActor, token.text != "protocol", token.text != "final" {
                guard ["func", "struct", "enum", "extension"].contains(token.text) else {
                    throw error("unsupported @MainActor declaration")
                }
                tree.recordMainActor(at: mainActor, declaration: token.offset)
            }
            if token.text == "class" || token.text == "final" {
                guard isPublic && token.text == "final" else {
                    throw error("expected a public final root class")
                }
                try rootClass(mainActor: mainActor != nil)
                try separator(atTopLevel: true)
                continue
            }
            if isPublic && !["func", "enum", "struct", "protocol", "extension"].contains(token.text) {
                tree.publicTypeOffset = token.offset
            }
            switch token.text {
            case "macro":
                throw error("user macro declarations and module resolution are unsupported")
            case "protocol":
                guard isPublic else { throw error("expected a public protocol") }
                tree.needsValues = true
                try protocolDeclaration(mainActor: mainActor != nil)
            case "import":
                try advance()
                guard !isPublic else { throw error("unsupported public import") }
                let module = try name()
                if module.text == "Foundation" { tree.importsFoundation = true }
                else {
                    let node = tree.append(.reference, at: module.offset, text: module.text)
                    tree.moduleImports.append(node)
                    // File-scoped imports decide which properties can be
                    // String operands. A package dependency alone cannot.
                    if let names = commandOwners[module.text] { commandTextOwners.formUnion(names) }
                }
                tree.needsValues = true
            case "enum":
                tree.needsValues = true
                if let mainActor, isPublic, entry == nil {
                    try actorNamespace(attribute: mainActor)
                } else { try enumeration(owner: "", isPublic: isPublic, entry: entry) }
            case "struct", "extension":
                tree.needsValues = true
                try record(isPublic: isPublic, limited: limited, entry: entry)
            case "typealias":
                tree.needsValues = true
                try advance()
                let alias = try name()
                try require("=")
                let type = try typeNode()
                tree.aliases.append(tree.append(.reference, at: alias.offset, text: alias.text, children: [type]))
            case "infix":
                tree.needsValues = true
                try advance()
                try require("operator")
                let op = token
                guard op.kind == .oper, precedence(op.text) == 0 else {
                    throw error("expected a new infix operator")
                }
                try advance()
                // DefaultPrecedence is non-associative. Only accept an explicit
                // precedence if the parser can resolve it without a second pass.
                if try take(":") { try require("DefaultPrecedence") }
                tree.operators.append(tree.append(.reference, at: op.offset, text: op.text))
            default: try function(owner: "", kind: .free, isPublic: isPublic, mainActorOffset: mainActor)
            }
            try separator(atTopLevel: true)
        }
    }

    mutating func actorNamespace(attribute: Int) throws {
        try require("enum")
        let owner = try name()
        try require("{")
        var properties: [ActorNamespace.Property] = []
        while try !take("}") {
            try require("public")
            try require("static")
            try require("var")
            let property = try name()
            var annotation: [String]?
            if try take(":") {
                if try take("(") {
                    if try take("any") { annotation = ["(", "any", try name().text] }
                    else {
                        for part in ["@", "MainActor", "(", ")", "->", "Void"] { try require(part) }
                        annotation = ["(", "@", "MainActor", "(", ")", "->", "Void"]
                    }
                    try require(")")
                    try require("?")
                    annotation?.append(contentsOf: [")", "?"])
                } else { annotation = [try name().text] }
            }
            let initial = try take("=") ? token.text : nil
            if initial != nil { try advance() }
            guard let field = ActorNamespace.Property(name: property.text, annotation: annotation, initial: initial) else {
                throw tree.file.error(property.offset, "unsupported isolated static property")
            }
            properties.append(field)
            try separator()
        }
        tree.recordNamespace(.init(name: owner.text, properties: properties), offset: owner.offset, attribute: attribute)
    }

    mutating func protocolDeclaration(mainActor: Bool) throws {
        try require("protocol")
        let type = try name().text
        var bases: [String] = []
        if try take(":") {
            repeat { bases.append(try name().text) } while try take(",")
        }
        try require("{")
        var requirements: [ProtocolDecl.Requirement] = []
        while try !take("}") {
            if try take("var") {
                let property = try name().text
                try require(":")
                let function = try take("(") ? try protocolCallback(parameter: false) : nil
                let result = try typeName()
                if function != nil {
                    try require(")")
                    try require("?")
                }
                try require("{")
                try require("get")
                let settable = function != nil ? try take("set") : false
                try require("}")
                let callback = function.map { ProtocolDecl.CallbackProperty(callback: $0, settable: settable) }
                requirements.append(.init(name: property, result: result, getter: true, callbackProperty: callback))
            } else {
                try require("func")
                let method = try name().text
                try require("(")
                var parameters: [ProtocolDecl.Parameter] = []
                if try !take(")") {
                    repeat {
                        let label = token.text
                        if try !take("_") { _ = try name() }
                        let local = token.text == ":" ? label : try name().text
                        try require(":")
                        let callback = token.text == "@" ? try protocolCallback(parameter: true) : nil
                        parameters.append(.init(label: label, name: local, type: try typeName(), callback: callback))
                    } while try take(",")
                    try require(")")
                }
                let asynchronous = try take("async")
                let throwing = try take("throws")
                let result = try take("->") ? typeName() : "Void"
                requirements.append(.init(name: method, parameters: parameters, result: result,
                                          isAsync: asynchronous, isThrowing: throwing))
            }
            try separator()
        }
        tree.protocols.append(.init(name: type, mainActor: mainActor, bases: bases, requirements: requirements))
    }

    mutating func protocolCallback(parameter: Bool) throws -> ProtocolDecl.Callback {
        var attributes: [String] = []
        while try take("@") { attributes.append(try name().text) }
        try require("(")
        var inputs: [String] = []
        if try !take(")") {
            repeat { inputs.append(try typeName()) } while try take(",")
            try require(")")
        }
        try require("->")
        guard let callback = ProtocolDecl.Callback(inputs: inputs, attributes: attributes, parameter: parameter) else {
            throw error(parameter ? "expected @escaping @Sendable callback with optional @MainActor" :
                        "expected @MainActor or @Sendable callback property")
        }
        return callback
    }

    mutating func enumeration(owner: String, isPublic: Bool = false, restricted: Bool = false,
                              entry: Int? = nil, computedOnly: Bool = false) throws {
        let first = tree.functions.count
        try require("enum")
        let type = try name()
        if let entry { try tree.recordEntryType(type.text, at: entry) }
        let full = owner.isEmpty ? type.text : owner + "." + type.text
        if restricted && type.text != "CodingKeys" { throw error("restricted nested types are unsupported") }
        var hasStrings = false, iterable = false, equatable = false
        var bases: [(String, Int)] = []
        let inherits = try take(":")
        if inherits {
            if computedOnly { throw error("expected a namespace without conformances") }
            repeat {
                guard !bases.contains(where: { $0.0 == token.text }) else { throw error("duplicate enum inheritance") }
                bases.append((token.text, token.offset))
                if token.text == "Equatable" || token.text == "Hashable" { equatable = true }
                if token.text == "CaseIterable" {
                    guard !iterable else { throw error("duplicate CaseIterable conformance") }
                    iterable = true
                }
                if token.text == "String" {
                    guard !hasStrings else { throw error("duplicate enum raw type") }
                    hasStrings = true
                }
                guard ["String", "Sendable", "CaseIterable", "Equatable", "Hashable", "Codable"].contains(token.text) ||
                        (token.text == "Error" && owner.isEmpty && isPublic) ||
                        (token.text == "CodingKey" && type.text == "CodingKeys" && !owner.isEmpty && !isPublic) else {
                    throw error("unsupported enum inheritance")
                }
                try advance()
            } while try take(",")
        }
        try require("{")
        if restricted && !bases.contains(where: { $0.0 == "CodingKey" }) {
            throw error("expected a CodingKey enum")
        }
        tree.recordInheritance(full, at: type.offset, bases)
        var cases: [NodeID] = []
        var raw: [String] = []
        while try !take("}") {
            if computedOnly, token.text != "public" { throw error("expected a public static computed property") }
            if token.text == "@", isPublic, owner.isEmpty, !inherits, try startsMainActorProperty() {
                let offset = token.offset
                var words: [String] = []
                var braces = 0
                repeat {
                    guard token.kind != .end, words.count < 32 else { throw error("unsupported isolated property") }
                    words.append(token.text)
                    if token.text == "{" { braces += 1 }
                    if token.text == "}" { braces -= 1 }
                    try advance()
                } while braces != 0 || words.last != "}"
                try tree.recordTextForward(words, owner: full, at: offset)
                try separator()
                continue
            }
            if try take("case") {
                repeat {
                    let item = try name()
                    var payload: [NodeID] = []
                    var label: String?, second: String?
                    if try take("(") {
                        guard !hasStrings, !iterable else {
                            throw error("associated values cannot use raw types or synthesized CaseIterable")
                        }
                        label = try associatedLabel()
                        payload.append(try typeNode())
                        if try take(",") {
                            second = try associatedLabel()
                            payload.append(try typeNode())
                        }
                        try require(")")
                    }
                    let node = tree.append(.reference, at: item.offset, text: item.text, children: payload)
                    if let label { tree.associatedLabels[node] = label }
                    if let second { tree.secondAssociatedLabels[node] = second }
                    cases.append(node)
                    if try take("=") {
                        guard hasStrings, token.kind == .string, !token.text.utf8.contains(92) else {
                            throw error("expected an unescaped String raw value")
                        }
                        raw.append(String(decoding: token.text.utf8.dropFirst().dropLast(), as: UTF8.self))
                        try advance()
                    } else if hasStrings { raw.append(item.text) }
                } while try take(",")
            } else {
                let visible = try take("public")
                let access = try memberRestriction(visible: visible)
                let start = tree.functions.count
                defer { tree.restrict(access, from: start) }
                let isStatic = try take("static")
                if computedOnly, !isStatic || token.text != "var" {
                    throw error("expected a public static computed property")
                }
                if !isStatic && token.text == "struct" {
                    try record(isPublic: visible, parent: full)
                    try separator()
                    continue
                }
                if !isStatic && (token.text == "init" || token.text == "subscript") {
                    let kind: Function.Kind = token.text == "init" ? .initializer : .subscriptGetter
                    try function(owner: full, kind: kind, isPublic: visible)
                    try separator()
                    continue
                }
                if token.text == "func" {
                    try function(owner: full, kind: isStatic ? .typeMethod : .method, isPublic: visible)
                    try separator()
                    continue
                }
                if isStatic, try take("let") {
                    try literalConstant(owner: full, isPublic: visible, access: access)
                    try separator()
                    continue
                }
                try require("var")
                let getter = try name()
                try require(":")
                let result = try typeName()
                let code = try block(property: true)
                tree.functions.append(Function(name: getter.text, offset: getter.offset, parameters: [],
                                               result: result, body: code, owner: full, kind: isStatic ? .typeGetter : .getter,
                                               endOffset: blockEnd, isPublic: visible))
            }
            try separator()
        }
        let id = tree.append(.reference, at: type.offset, text: full, children: cases)
        tree.enumerations.append(id)
        if isPublic { tree.publicNominals.insert(full) }
        if isPublic, owner.isEmpty, !inherits, cases.isEmpty {
            tree.recordNamespace(full, from: first)
        }
        if hasStrings { tree.stringRawValues[id] = raw }
        if iterable { tree.caseIterableEnums.insert(id) }
        if equatable { tree.equatableEnums.insert(id) }
    }

    private func startsMainActorProperty() throws -> Bool {
        var probe = Lexer(file: lexer.file, bytes: lexer.bytes, position: lexer.position)
        for spelling in ["MainActor", "public", "static", "var"] {
            if try probe.next().text != spelling { return false }
        }
        return true
    }

    mutating func memberRestriction(visible: Bool, fileDefault: Bool = false) throws -> FileTree.Restriction? {
        if token.text == "@" {
            let offset = token.offset
            try advance()
            let first = try name()
            let spelling = try attributeSpelling(first.text)
            throw tree.file.error(offset, "unsupported member attribute '@\(spelling)'")
        }
        if visible { return nil }
        let access: FileTree.Restriction?
        if try take("private") { access = .lexical }
        else if try take("fileprivate") { access = .file }
        else { access = fileDefault ? .file : nil }
        if access != nil && token.text == "struct" {
            throw error("restricted nested types are unsupported")
        }
        return access
    }

    mutating func literalConstant(owner: String, isPublic: Bool, access: FileTree.Restriction?) throws {
        let property = try name()
        let type = try take(":") ? try typeName() : nil
        try require("=")
        let first = token
        let value = try expression().id
        let kind = tree[value].kind
        guard (kind == .string || kind == .integer), Int(tree[value].offset) == first.offset else {
            if let access { tree.restrictions[property.offset] = access }
            tree.staticProperties.append(.init(owner: owner, name: property.text, isPublic: isPublic,
                                               type: type, offset: property.offset, value: value))
            return
        }
        tree.storedGetterOffsets.insert(property.offset)
        let result = type ?? (kind == .string ? "String" : "Int")
        let body = tree.append(.block, at: first.offset, children: [value])
        tree.functions.append(Function(name: property.text, offset: property.offset, parameters: [], result: result,
                                       body: body, owner: owner, kind: .typeGetter,
                                       endOffset: first.offset + first.text.utf8.count, isPublic: isPublic))
    }

    private mutating func className() throws -> Token {
        guard RootClass.accepts(token.text) else { throw error("unsupported class identifier '\(token.text)'") }
        return try name()
    }

    private struct ClassInitializer {
        var start: Int
        var args: [(label: String, name: String, type: String)]
        var assignments: [(field: String, argument: String)]
    }

    private mutating func classInitializer() throws -> ClassInitializer {
        let start = token.offset
        try require("init")
        try require("(")
        var args: [(label: String, name: String, type: String)] = []
        if token.text != ")" {
            repeat {
                let label = token.text
                if try !take("_") { _ = try className() }
                let local = token.text == ":" && label != "_" ? label : try className().text
                try require(":")
                args.append((label, local, try className().text))
            } while try take(",")
        }
        try require(")")
        guard try take("{") else { throw error("unsupported class initializer effect '\(token.text)'") }
        var assignments: [(field: String, argument: String)] = []
        while token.text != "}" {
            guard token.text == "self" else { throw error("unsupported initializer statement '\(token.text)'") }
            try require("self")
            try require(".")
            let field = try className()
            try require("=")
            guard args.contains(where: { $0.name == token.text }) else {
                throw error("expected initializer parameter for '\(field.text)'")
            }
            assignments.append((field.text, try className().text))
            try separator()
        }
        try require("}")
        return ClassInitializer(start: start, args: args, assignments: assignments)
    }

    private mutating func rootClass(mainActor: Bool) throws {
        try require("final")
        try require("class")
        let owner = try className()
        guard token.text == "{" else { throw error("unsupported class header at '\(token.text)'") }
        try require("{")
        var fields: [RootClass.Field] = [], fieldTypes: [Int] = [], instances: [String] = []
        var restricted: [String] = [], hidden: [String] = []
        var observed: String?
        var initializer: ClassInitializer?
        var destroyed = false
        while token.text != "}" {
            if token.text == "deinit" {
                guard !destroyed else {
                    throw error("unsupported additional class member '\(token.text)'")
                }
                guard !mainActor else { throw error("user deinit on a @MainActor class is unsupported") }
                destroyed = true
                let start = token.offset
                try advance()
                guard token.text == "{" else { throw error("expected a synchronous deinit body") }
                let body = try block()
                tree.functions.append(Function(name: "deinit.body", offset: start, parameters: [], result: "Void",
                                               body: body, owner: owner.text, kind: .deinitializer, endOffset: blockEnd))
                try separator()
                continue
            }
            let isPrivate = try take("private")
            if isPrivate, token.text != "var" { throw error("expected a private stored var") }
            if !isPrivate, try !take("public") {
                throw error("expected public class member, found '\(token.text)'")
            }
            if token.text == "init" {
                guard initializer == nil else { throw error("only one initializer is supported") }
                initializer = try classInitializer()
                try separator()
                continue
            }
            if token.text == "func" || token.text == "final" {
                _ = try take("final")
                guard token.text == "func" else { throw error("expected a public instance method") }
                try function(owner: owner.text, kind: .finalMethod, isPublic: true)
                try separator()
                continue
            }
            if token.text == "static" {
                guard mainActor, instances.count < 8 else { throw error("expected a static let on a @MainActor class") }
                try advance()
                try require("let")
                let property = try className()
                if try take(":") { try require(owner.text) }
                try require("=")
                try require(owner.text)
                try require("(")
                try require(")")
                try separator()
                instances.append(property.text)
                continue
            }
            guard fields.count < 8 else { throw error("expected at most eight stored class fields") }
            let privateSetter = try take("private")
            if privateSetter {
                try require("(")
                try require("set")
                try require(")")
            }
            let mutable = try take("var")
            if privateSetter && !mutable { throw error("expected var after private(set)") }
            if !mutable { try require("let") }
            let name = try className()
            if privateSetter { restricted.append(name.text) }
            if isPrivate { hidden.append(name.text) }
            guard !fields.contains(where: { $0.name == name.text }) else {
                throw tree.file.error(name.offset, "duplicate class field '\(name.text)'")
            }
            let typed = try take(":")
            if typed, token.text == "(" {
                let offset = token.offset
                try require("(")
                try require("(")
                let initial: RootClass.Initial = token.text == ")" ? .absentCallback :
                    .absentRecordCallback(try className().text)
                for part in [")", "->", "Void", ")", "?"] { try require(part) }
                fields.append(.init(name.text, initial.type, mutable: mutable, initial: initial))
                fieldTypes.append(offset)
                if try take("{") {
                    let start = token.offset
                    guard observed == nil, case .absentRecordCallback = initial, try take("didSet"),
                          token.text == "{" else {
                        throw error("expected a single didSet without parameters on a record callback")
                    }
                    observed = name.text
                    let body = try block()
                    tree.functions.append(Function(name: "didSet.body", offset: start, parameters: [],
                                                   result: "Void", body: body, owner: owner.text, kind: .finalMethod,
                                                   endOffset: blockEnd))
                    try require("}")
                }
                try separator()
                continue
            }
            let annotation = typed ? try className() : nil
            var initial: RootClass.Initial?
            if let annotation, try take("?") {
                guard mutable else {
                    throw tree.file.error(name.offset, "expected mutable optional field '\(name.text)'")
                }
                initial = annotation.text == "String" ? .absentText : .absentRecord(annotation.text)
            } else if try take("=") {
                if token.kind == .string, token.text == "\"\"" {
                    initial = .emptyText
                } else {
                    let start = token.offset
                    let negative = try take("-")
                    guard token.kind == .integer, !negative || token.offset == start + 1,
                          let literal = RootClass.Initial.decimal((negative ? "-" : "") + token.text) else {
                        throw tree.file.error(start, "expected a signed decimal Int default or empty String for '\(name.text)'")
                    }
                    initial = literal
                }
                try advance()
            }
            if let annotation, annotation.text == "String", initial == nil {
                throw tree.file.error(annotation.offset, "stored String requires an empty literal or implicit optional nil")
            }
            let annotated = initial?.type.hasSuffix("?") == true ? initial?.type : annotation?.text
            guard let type = annotated ?? initial?.type, initial == nil || initial?.type == type,
                  !["?", "!", "{"].contains(token.text) else {
                throw error("unsupported stored class property '\(name.text)' at '\(token.text)'")
            }
            fields.append(.init(name.text, type, mutable: mutable, initial: initial))
            fieldTypes.append(annotation?.offset ?? name.offset)
            try separator()
        }
        guard let initializer else { throw error("expected a public class initializer") }
        guard let item = RootClass(name: owner.text, fields: fields, arguments: initializer.args,
                                   assignments: initializer.assignments, mainActor: mainActor,
                                   staticInstances: instances, privateSetters: restricted, privateFields: hidden,
                                   observedField: observed) else {
            throw tree.file.error(initializer.start, "initializer must assign one matching parameter per stored field")
        }
        try require("}")
        tree.recordClass(item, at: owner.offset, fieldTypes: fieldTypes)
    }

    mutating func record(isPublic: Bool, parent: String = "", limited: Bool = false, entry: Int? = nil) throws {
        guard parent.split(separator: ".").count < 16 else { throw error("excessive type nesting") }
        let ext = token.text == "extension"
        try advance()
        let type = try name()
        if let entry { try tree.recordEntryType(type.text, at: entry) }
        var owner = parent.isEmpty ? type.text : parent + "." + type.text
        if ext {
            while try take(".") { owner += "." + (try name().text) }
        }
        if !ext && isPublic { tree.publicNominals.insert(owner) }
        if !ext && limited { tree.privateNominals.insert(owner) }
        var equatable = false
        if ext, try take("where") {
            guard ["SIMD2", "SIMD3", "SIMD4", "Array"].contains(owner) else {
                throw error("expected Array element or SIMD scalar constraint")
            }
            try require(owner == "Array" ? "Element" : "Scalar")
            try require("==")
            owner += "<" + (try name().text) + ">"
        } else if !ext, try take(":") {
            var bases: [(String, Int)] = []
            repeat {
                let inherited = try name()
                let known = ["Equatable", "Sendable", "Hashable", "Codable", "Identifiable", "RawRepresentable", "Error", "CustomStringConvertible"]
                if entry != nil, !known.contains(inherited.text) {
                    throw tree.file.error(inherited.offset, "unsupported @main conformance '\(inherited.text)'")
                }
                guard known.contains(inherited.text), !bases.contains(where: { $0.0 == inherited.text }) else {
                    throw tree.file.error(inherited.offset, "unsupported or duplicate struct inheritance")
                }
                bases.append((inherited.text, inherited.offset))
                if inherited.text == "Equatable" || inherited.text == "Hashable" { equatable = true }
            } while try take(",")
            tree.recordInheritance(owner, at: type.offset, bases)
        }
        try require("{")
        if ext && isPublic {
            tree.publicExtensions.append((owner, type.offset))
            while try !take("}") {
                _ = try take("public")
                if try take("var") {
                    let property = try name()
                    try require(":")
                    let result = try typeNode()
                    let body = try block(property: true)
                    tree.functions.append(Function(name: property.text, offset: property.offset, parameters: [],
                        result: tree.text(result), body: body, owner: owner, kind: .getter,
                        endOffset: blockEnd, isPublic: true))
                } else {
                    guard token.text == "func" else { throw error("expected a public protocol method or getter") }
                    try function(owner: owner, kind: .method, isPublic: true)
                }
                try separator()
            }
            return
        }
        var fields: [NodeID] = []
        var hasInitializer = false
        while try !take("}") {
            let visible = try take("public")
            let access = try memberRestriction(visible: visible, fileDefault: ext && limited)
            let start = tree.functions.count
            defer { tree.restrict(access, from: start) }
            if token.text == "struct" {
                try record(isPublic: visible, parent: owner)
                try separator()
                continue
            }
            if token.text == "enum" {
                try enumeration(owner: owner, isPublic: visible, restricted: access != nil)
                try separator()
                continue
            }
            let isStatic = try take("static")
            if isStatic, try take("let") {
                try literalConstant(owner: owner, isPublic: visible, access: access)
                try separator()
                continue
            }
            let mutates = !isStatic && token.text == "mutating"
            if mutates { try advance() }
            if token.text == "let" || token.text == "var" {
                let mutable = token.text == "var"
                guard !mutates else { throw error("unexpected mutating modifier") }
                try advance()
                var names = [try name()]
                while try take(",") { names.append(try name()) }
                let fieldType: NodeID
                if names.count == 1 && token.text == "=" {
                    fieldType = tree.append(.reference, at: names[0].offset)
                } else {
                    try require(":")
                    fieldType = try typeNode()
                }
                if token.text == "{" {
                    guard mutable, names.count == 1 else { throw error("expected one computed var") }
                    let body = try block(property: true)
                    tree.functions.append(Function(name: names[0].text, offset: names[0].offset, parameters: [],
                        result: tree.text(fieldType), body: body, owner: owner, kind: isStatic ? .typeGetter : .getter,
                        endOffset: blockEnd, isPublic: visible))
                } else {
                    guard !ext, !isStatic else { throw error("expected a computed property") }
                    var parts = [fieldType]
                    if try take("=") {
                        guard names.count == 1 else { throw error("expected a single initialized property") }
                        parts.append(try expression().id)
                    }
                    for field in names {
                        let id = tree.append(mutable ? .variable : .constant, at: field.offset,
                                             text: field.text, children: parts)
                        fields.append(id)
                        if visible { tree.publicFields.insert(id) }
                        if let access { tree.restrictions[field.offset] = access }
                    }
                }
            } else {
                let kind: Function.Kind
                if token.text == "init" && !isStatic && !mutates {
                    hasInitializer = true
                    kind = .initializer
                } else if token.text == "subscript" && !isStatic && !mutates {
                    kind = .subscriptGetter
                } else {
                    kind = isStatic ? .typeMethod : mutates ? .mutatingMethod : .method
                }
                try function(owner: owner, kind: kind, isPublic: visible)
            }
            try separator()
        }
        if !ext {
            tree.records.append(Record(name: owner, offset: type.offset, fields: fields,
                                       equatable: equatable, hasInitializer: hasInitializer))
        }
    }

    mutating func function(owner: String, kind: Function.Kind, isPublic: Bool = false, mainActorOffset: Int? = nil) throws {
        let fn: Token
        if kind == .initializer || kind == .subscriptGetter {
            fn = token
            try advance()
        } else {
            try require("func")
            if token.kind == .oper {
                tree.needsValues = true
                fn = token
                try advance()
            } else {
                fn = try name()
            }
        }
        let failable = kind == .initializer ? try take("?") : false
        let parameters = try parameterList(fn, kind: kind)
        if token.text == "async", kind != .method || !isPublic || mainActorOffset != nil {
            throw error("async functions are not yet supported")
        }
        let asynchronous = try take("async")
        let throwing = try take("throws")
        if asynchronous && !throwing { throw error("expected an async throwing protocol method") }
        if throwing { tree.needsValues = true }
        let result: String
        if kind == .initializer { result = failable ? "Self?" : "Self" }
        else { result = try take("->") ? typeName() : "Void" }
        let body = try block()
        tree.functions.append(Function(name: fn.text, offset: fn.offset, parameters: parameters,
                                       result: result, body: body, owner: owner, kind: kind,
                                       endOffset: blockEnd, isPublic: isPublic, isThrowing: throwing,
                                       isAsync: asynchronous, mainActorOffset: mainActorOffset))
    }

    mutating func parameterList(_ fn: Token, kind: Function.Kind) throws -> [NodeID] {
        try require("(")
        var parameters: [NodeID] = []
        if try !take(")") {
            repeat {
                let label = token
                let parameter: Token
                if try take("_") {
                    parameter = try name()
                } else {
                    if ["for", "in", "as"].contains(label.text) {
                        try advance()
                        parameter = try name()
                    } else {
                        _ = try name()
                        parameter = token.text == ":" ? label : try name()
                    }
                }
                try require(":")
                var parts = [try typeNode()]
                let implicit = fn.kind == .oper || kind == .subscriptGetter && label.offset == parameter.offset
                if !implicit && label.text != "_" || token.text == "=" {
                    tree.needsValues = true
                    parts.append(tree.append(.reference, at: label.offset, text: implicit ? "_" : label.text))
                    if try take("=") { parts.append(try expression().id) }
                }
                parameters.append(tree.append(.parameter, at: parameter.offset, text: parameter.text, children: parts))
            } while try take(",") && token.text != ")"
            try require(")")
        }
        return parameters
    }

    mutating func typeName(depth: Int = 0) throws -> String {
        guard depth < 32 else { throw error("type exceeds 32 levels") }
        if try take("any") {
            tree.needsValues = true
            return "any " + (try name().text)
        }
        if try take("@") {
            if token.text == "escaping" { throw error("escaping closures are unsupported") }
            throw error("unsupported type attribute")
        }
        if try take("[") {
            tree.needsValues = true
            var element = try typeName(depth: depth + 1)
            if try take(":") { element += ":" + (try typeName(depth: depth + 1)) }
            try require("]")
            return "[" + element + "]" + (try take("?") ? "?" : "")
        }
        if try take("(") {
            tree.needsValues = true
            if token.text == ")" { throw error("empty tuple and escaping closure types are unsupported") }
            var parts: [String] = []
            repeat {
                var item = try typeName(depth: depth + 1)
                if try take(":") { item += ":" + (try typeName(depth: depth + 1)) }
                parts.append(item)
            } while try take(",")
            try require(")")
            if token.text == "->" { throw error("function types and escaping closures are unsupported") }
            return "(" + parts.joined(separator: ",") + ")" + (try take("?") ? "?" : "")
        }
        var text = try name().text
        if try take(".") {
            tree.needsValues = true
            text += "." + (try name().text)
        }
        if try take("<") {
            tree.needsValues = true
            text += "<" + (try name().text) + ">"
            if try take(">?") { return text + "?" }
            try require(">")
        }
        if try take("?") {
            tree.needsValues = true
            text += "?"
        }
        return text
    }

    mutating func separator(atTopLevel: Bool = false) throws {
        if try take(";") { return }
        if token.newline || (atTopLevel ? token.kind == .end : token.text == "}") { return }
        throw error("expected newline or ';' before '\(token.text)'")
    }

    mutating func typeNode() throws -> NodeID {
        let offset = token.offset
        let type = try typeName()
        return tree.append(.reference, at: offset, text: type)
    }

    mutating func block(caseBody: Bool = false, opened: Bool = false, property: Bool = false) throws -> NodeID {
        let start = token.offset
        guard nesting < 40 else { throw error("block nesting exceeds 40 levels") }
        nesting += 1
        defer { nesting -= 1 }
        if !caseBody && !opened { try require("{") }
        if property, token.text == "get", lexer.followedByBrace {
            try advance()
            let getter = try block()
            var bodies = [getter]
            if try take("set") { bodies.append(try block()) }
            blockEnd = token.offset + 1
            try require("}")
            return bodies.count == 1 ? getter : tree.append(.accessors, at: start, children: bodies)
        }
        var statements: [NodeID] = []
        while token.text != "}" && (!caseBody || (token.text != "case" && token.text != "default")) {
            guard token.kind != .end else { throw error("expected '}'") }
            if token.text == "var" || token.text == "let" {
                let mutable = token.text == "var"
                try advance()
                repeat { statements.append(try binding(mutable)) } while try take(",")
            } else {
                statements.append(try statement())
            }
            if caseBody && (token.text == "case" || token.text == "default") { break }
            try separator()
        }
        if caseBody {
            guard let first = statements.first else { throw error("empty case") }
            if statements.count == 1 && ![Operation.constant, .variable, .uninitialized, .destructure, .localFunction,
                                         .branch, .loop, .guardStmt, .forRange, .statementSwitch].contains(tree[first].kind) {
                return first
            }
            return tree.append(.block, at: start, children: statements)
        }
        blockEnd = token.offset + 1
        try advance()
        return tree.append(.block, at: start, children: statements)
    }

    mutating func binding(_ mutable: Bool) throws -> NodeID {
        let start = token.offset
        if !mutable, try take("(") {
            tree.needsValues = true
            var parts: [NodeID] = []
            repeat {
                let item = token
                if try !take("_") { _ = try name() }
                parts.append(tree.append(.reference, at: item.offset, text: item.text))
            } while try take(",")
            try require(")")
            try require("=")
            parts.append(try expression().id)
            return tree.append(.destructure, at: start, children: parts)
        }
        let binding = try name()
        let type = try take(":") ? typeNode() : tree.append(.reference, at: binding.offset)
        if token.text == "=" && token.leadingSpace != token.trailingSpace {
            throw error("inconsistent whitespace around '='")
        }
        if token.text != "=", mutable, tree.text(type).hasSuffix("?") {
            let empty = tree.append(.reference, at: binding.offset, text: "nil")
            return tree.append(.variable, at: binding.offset, text: binding.text, children: [type, empty])
        }
        if token.text != "=" && !mutable && !tree.text(type).isEmpty {
            tree.needsValues = true
            return tree.append(.uninitialized, at: binding.offset, text: binding.text, children: [type])
        }
        try require("=")
        let rhs: NodeID
        if token.text == "switch" {
            rhs = try statement()
            guard tree[rhs].kind == .selection else { throw error("expected a switch expression") }
        } else { rhs = try expression().id }
        return tree.append(mutable ? .variable : .constant, at: binding.offset,
                           text: binding.text, children: [type, rhs])
    }

    // At the top level of a control-flow operand the next brace
    // belongs to the statement. Parentheses start a normal expression.
    mutating func controlOperand() throws -> NodeID {
        let previous = beforeBlock
        beforeBlock = true
        defer { beforeBlock = previous }
        return try expression().id
    }

    private mutating func associatedLabel() throws -> String? {
        guard token.kind == .identifier, try lexer.followedByColon() else { return nil }
        let label = token.text
        try advance()
        try require(":")
        return label == "_" ? nil : label
    }

    mutating func enumPattern() throws -> NodeID {
        let outerLet = try take("let")
        try require(".")
        let tag = try name()
        guard try take("(") else {
            guard !outerLet else { throw error("expected an associated value binding") }
            return tree.append(.member, at: tag.offset, text: tag.text)
        }
        let label = try associatedLabel()
        if !outerLet && token.text != "_" { try require("let") }
        let variable = token
        if try !take("_") { _ = try name() }
        try require(")")
        let binding = tree.append(.reference, at: variable.offset, text: variable.text)
        let pattern = tree.append(.casePattern, at: tag.offset, text: tag.text, children: [binding])
        if let label { tree.associatedLabels[pattern] = label }
        return pattern
    }

    mutating func conditionElement(beforeBody: Bool = false) throws -> NodeID {
        let start = token.offset
        if try take("case") {
            tree.needsValues = true
            let pattern = try enumPattern()
            try require("=")
            let rhs = try beforeBody ? controlOperand() : expression().id
            return tree.append(.caseBinding, at: start, children: [pattern, rhs])
        }
        guard try take("let") else { return try beforeBody ? controlOperand() : expression().id }
        tree.needsValues = true
        let variable = try name()
        let rhs: NodeID
        if try take("=") { rhs = try beforeBody ? controlOperand() : expression().id }
        else { rhs = tree.append(.reference, at: variable.offset, text: variable.text) }
        return tree.append(.optionalBinding, at: variable.offset, text: variable.text, children: [rhs])
    }

    mutating func statement() throws -> NodeID {
        let first = token
        switch first.text {
        case "func":
            tree.needsValues = true
            try function(owner: "", kind: .free)
            let fn = tree.functions.removeLast()
            guard !fn.isThrowing else { throw error("throwing local functions are unsupported") }
            let result = tree.append(.reference, at: fn.offset, text: fn.result)
            return tree.append(.localFunction, at: fn.offset, text: fn.name,
                               children: fn.parameters + [result, fn.body])
        case "break", "continue":
            tree.needsValues = true
            try advance()
            return tree.append(first.text == "break" ? .breakStmt : .continueStmt, at: first.offset)
        case "for":
            tree.needsValues = true
            try advance()
            let variable = token
            var pattern: [NodeID] = []
            if try take("(") {
                repeat {
                    let item = token
                    if try !take("_") { _ = try name() }
                    pattern.append(tree.append(.reference, at: item.offset, text: item.text))
                } while try take(",")
                try require(")")
                guard pattern.count >= 2 else { throw error("expected tuple pattern") }
            } else if try !take("_") { _ = try name() }
            try require("in")
            let range = try controlOperand()
            let offset = token.offset
            let condition = try take("where") ? try controlOperand() : nil
            let loop = try block()
            let body = tree.filteredLoop(loop, predicate: condition, at: offset)
            if !pattern.isEmpty { return tree.append(.tupleLoop, at: first.offset, children: pattern + [range, body]) }
            return tree.append(.forRange, at: first.offset, text: variable.text, children: [range, body])
        case "guard":
            tree.needsValues = true
            try advance()
            var parts: [NodeID] = []
            repeat {
                guard parts.count < 16 else { throw error("too many guard conditions") }
                parts.append(try conditionElement())
            } while try take(",")
            try require("else")
            parts.append(try block())
            return tree.append(.guardStmt, at: first.offset, children: parts)
        case "switch":
            tree.needsValues = true
            try advance()
            let subject = try controlOperand()
            try require("{")
            var arms: [(Int, [NodeID], NodeID)] = []
            while token.text == "case" || token.text == "default" {
                let offset = token.offset
                var patterns: [NodeID] = []
                if try take("case") {
                    repeat {
                        guard patterns.count < 64 else { throw error("too many switch patterns") }
                        let key = (token.text == "." || token.text == "let") ? try enumPattern() : try expression().id
                        let location = token.offset
                        if try take("where") {
                            let predicate = try expression().id
                            patterns.append(tree.append(.guardedPattern, at: location, children: [key, predicate]))
                        } else { patterns.append(key) }
                    } while try take(",")
                } else { try advance() }
                try require(":")
                let statement = try block(caseBody: true)
                arms.append((offset, patterns, statement))
                if patterns.isEmpty { break }
            }
            try require("}")
            return tree.switchNode(at: first.offset, subject: subject, arms: arms)
        case "throw":
            tree.needsValues = true
            try advance()
            let error = try expression().id
            return tree.append(.throwStmt, at: first.offset, children: [error])
        case "return":
            try advance()
            if token.text == "switch" {
                let selected = try statement()
                guard tree[selected].kind == .selection else { throw error("unexpected return inside switch expression") }
                return tree.append(.exit, at: first.offset, children: [selected])
            }
            var values: [NodeID] = []
            if !["}", ";", "case", "default"].contains(token.text) { values.append(try expression().id) }
            return tree.append(.exit, at: first.offset, children: values)
        case "if", "while":
            try advance()
            let start = token.offset
            var elements = [try conditionElement(beforeBody: true)]
            var commas: [Int] = []
            while token.text == "," {
                guard elements.count < 16 else { throw error("too many conditions") }
                commas.append(token.offset)
                try advance()
                elements.append(try conditionElement(beforeBody: true))
            }
            var condition = elements[0]
            if elements.contains(where: { tree[$0].kind == .optionalBinding || tree[$0].kind == .caseBinding }) {
                condition = tree.append(.conditions, at: start, children: elements)
            } else {
                for (comma, rhs) in zip(commas, elements.dropFirst()) {
                    condition = tree.append(.binary, at: comma, text: "&&", children: [condition, rhs])
                }
            }
            let body = try block()
            var parts = [condition, body]
            if first.text == "if", try take("else") {
                if token.text == "if" {
                    guard nesting < 40 else { throw error("excessive else-if nesting") }
                    nesting += 1
                    let offset = token.offset
                    let nested = try statement()
                    nesting -= 1
                    parts.append(tree.append(.block, at: offset, children: [nested]))
                } else { parts.append(try block()) }
            }
            return tree.append(first.text == "if" ? .branch : .loop, at: first.offset, children: parts)
        default: return try expression().id
        }
    }

    private func precedence(_ text: String) -> Int {
        switch text {
        case "=", "+=", "-=", "*=", "/=", "%=", "&+=", "&-=", "&*=", "&=", "|=", "^=", "<<=", ">>=": 1
        case "?": 2
        case "||": 3
        case "&&": 4
        case "==", "!=", ">", "<", ">=", "<=": 5
        case "??": 6
        case "..<", "...": 7
        case "+", "-", "&+", "&-", "|", "^": 8
        case "*", "/", "%", "&*", "&": 9
        case "<<", ">>": 10
        default: 0
        }
    }

    mutating func expression(_ minimum: Int = 1) throws -> Expression {
        guard nesting < 41 else { throw error("expression nesting exceeds 40 levels") }
        nesting += 1
        defer { nesting -= 1 }
        let start = token.offset
        if try take("try") {
            tree.needsValues = true
            let modifier = token.text == "?" && !token.leadingSpace ? "?" : token.text == "await" ? "await" : ""
            if !modifier.isEmpty { try advance() }
            let inner = try expression(minimum)
            guard inner.height < 64 else { throw error("expression exceeds 64 levels") }
            let id = tree.append(.tryExpr, at: start, text: modifier, children: [inner.id])
            return Expression(id: id, height: inner.height + 1)
        }
        var result = try postfix()
        var compared = false, shifted = false
        while token.kind == .oper && token.text != "->" {
            if token.newline && !token.trailingSpace && (token.text == "-" || token.text == "!" || token.text == "~") { break }
            let op = token
            let precedenceValue = precedence(op.text)
            let rank = precedenceValue == 0 ? 5 : precedenceValue
            if rank < minimum { break }
            if op.leadingSpace != op.trailingSpace {
                throw error("inconsistent whitespace around '\(op.text)'")
            }
            if rank == 5 && compared { throw error("comparison operators are non-associative") }
            if rank == 10 && shifted { throw error("shift operators are non-associative") }
            shifted = rank == 10
            compared = rank == 5
            try advance()
            if rank == 2 {
                tree.needsValues = true
                let yes = try expression()
                try require(":")
                let no = try expression(rank)
                let height = max(result.height, yes.height, no.height) + 1
                guard height <= 64 else { throw error("expression exceeds 64 levels") }
                result = Expression(id: tree.append(.conditional, at: op.offset, children: [result.id, yes.id, no.id]),
                                    height: height)
                continue
            }
            if rank == 10 || op.text == "&" || op.text == "|" || op.text == "^" { tree.needsValues = true }
            if rank == 1 && op.text != "=" || rank == 6 || rank == 7 { tree.needsValues = true }
            let rhs = try expression(rank == 6 ? rank : rank + 1)
            let height = max(result.height, rhs.height) + 1
            guard height <= 64 else { throw error("expression exceeds 64 levels") }
            result = Expression(id: tree.append(rank == 1 ? .assign : .binary, at: op.offset,
                                                text: op.text, children: [result.id, rhs.id]), height: height)
        }
        return result
    }

    mutating func arguments(_ close: String, height: inout Int, member: Bool = false) throws -> [NodeID] {
        let previous = beforeBlock
        beforeBlock = false
        defer { beforeBlock = previous }
        var args: [NodeID] = []
        if try !take(close) {
            repeat {
                // A keyword may be a label even when it cannot be a
                // standalone expression, as in String(decoding:as:).
                if ["as", "in", "for", "while", "where"].contains(token.text) {
                    let label = token
                    try advance()
                    try require(":")
                    tree.needsValues = true
                    let value = try argumentExpression()
                    args.append(tree.append(.argument, at: label.offset, text: label.text, children: [value.id]))
                    height = max(height, value.height + 1)
                    continue
                }
                let first = try argumentExpression()
                var value = first
                let label = tree[first.id]
                if label.kind == .reference, try take(":") {
                    tree.needsValues = true
                    if member && args.isEmpty && token.text == close {
                        try advance()
                        return [tree.append(.functionReference, at: Int(label.offset), text: tree.text(first.id))]
                    }
                    value = try argumentExpression()
                    let id = tree.append(.argument, at: Int(label.offset), text: tree.text(first.id), children: [value.id])
                    args.append(id)
                } else {
                    args.append(first.id)
                }
                height = max(height, value.height + 1)
            } while try take(",") && token.text != close
            try require(close)
        }
        guard height <= 64 else { throw error("expression exceeds 64 levels") }
        return args
    }

    mutating func transformClosure() throws -> (String, Expression) {
        try advance()
        var parameter = "$0"
        if try take("_") {
            try require("in")
            parameter = "_"
        }
        var body = try expression()
        if parameter == "$0", tree[body.id].kind == .reference, token.text == "in" || token.text == "->" {
            parameter = tree.text(body.id)
            guard parameter != "$0", parameter != "nil", parameter != "self" else {
                throw error("expected a closure parameter")
            }
            if try take("->") {
                let type = try typeNode()
                try require("in")
                let code = try block(opened: true)
                let node = tree.append(.typedClosure, at: Int(tree[type].offset), children: [type, code])
                return (parameter, Expression(id: node, height: 2))
            }
            try require("in")
            body = try expression()
        }
        guard token.text == "}" else {
            throw error("expected one closure expression without assignments or array mutation")
        }
        try advance()
        return (parameter, body)
    }

    /// The transform consumes the path directly. Store the same projection
    /// tree as a shorthand closure, with the receiver at the backslash.
    mutating func argumentExpression() throws -> Expression {
        if token.text == "{" {
            let start = token.offset
            let (parameter, body) = try transformClosure()
            let node = tree.append(.closureArgument, at: start, text: parameter, children: [body.id])
            return Expression(id: node, height: body.height)
        }
        guard token.text == "\\" else { return try expression() }
        let slash = token.offset
        try require("\\")
        var body = tree.append(.reference, at: slash, text: "$0")
        var depth = 1
        repeat {
            try require(".")
            let field = try name()
            if field.text == "self" {
                guard depth == 1, token.text == ")" else { throw error("expected a standalone identity key path") }
                break
            }
            guard depth < 63 else { throw error("key path exceeds expression depth limit") }
            body = tree.append(.member, at: field.offset, text: field.text, children: [body])
            depth += 1
        } while token.text == "."
        return Expression(id: tree.append(.keyPath, at: slash, children: [body]), height: depth)
    }

    func transformArgument(_ arg: NodeID, for method: String) -> (String, NodeID)? {
        let input: NodeID
        if ["contains", "first", "firstIndex", "lastIndex", "removeAll", "prefix", "drop", "max"].contains(method) {
            let label = method == "max" ? "by" : (method == "prefix" || method == "drop" ? "while" : "where")
            guard tree[arg].kind == .argument, tree.text(arg) == label,
                  let value = tree.children(arg).first else { return nil }
            input = value
        } else {
            guard ["map", "flatMap", "compactMap", "mapValues", "compactMapValues", "filter", "allSatisfy"].contains(method) else { return nil }
            input = arg
        }
        switch tree[input].kind {
        case .keyPath where method != "max" && method != "drop": return ("$0", tree.children(input).first!)
        case .closureArgument: return (tree.text(input), tree.children(input).first!)
        default: return nil
        }
    }

    mutating func postfix() throws -> Expression {
        var e = try primary()
        var chains: [(NodeID, Int)] = []
        while true {
            let whereAt = token.offset
            if try take(".") {
                tree.needsValues = true
                let member = token
                if member.kind == .integer && member.text.utf8.allSatisfy({ (48...57).contains($0) }) {
                    try advance()
                } else { _ = try name() }
                e.id = tree.append(.member, at: member.offset, text: member.text, children: [e.id])
            } else if token.text == "...", !token.leadingSpace, lexer.closesSubscript {
                tree.needsValues = true
                try advance()
                e.id = tree.append(.partialRange, at: whereAt, text: "from", children: [e.id])
            } else if !token.newline && (token.text == "[" || token.text == "(") {
                tree.needsValues = true
                let subscripted = token.text == "["
                try advance()
                var height = e.height
                let member = !subscripted && tree[e.id].kind == .member
                let args = try arguments(subscripted ? "]" : ")", height: &height, member: member)
                if member, tree.text(e.id) == "reduce", args.count == 1, !beforeBlock, token.text == "{",
                   tree[args[0]].kind != .argument {
                    let (parameter, body) = try transformClosure()
                    guard parameter == "$0" else { throw error("expected shorthand reduce closure") }
                    e.id = tree.append(.transform, at: whereAt, text: parameter, children: [e.id, args[0], body.id])
                    height = max(height, body.height + 1)
                } else if member, let arg = args.first, tree[arg].kind == .functionReference, tree.children(arg).isEmpty {
                    e.id = tree.append(.functionReference, at: whereAt, text: tree.text(arg), children: [e.id])
                } else if member, args.count == 1, let arg = args.first,
                   let (name, body) = transformArgument(arg, for: tree.text(e.id)) {
                    e.id = tree.append(.transform, at: whereAt, text: name, children: [e.id, body])
                } else {
                    e.id = tree.append(subscripted ? .subscriptCall : .invoke, at: whereAt, children: [e.id] + args)
                }
                e.height = max(e.height, height - 1)
            } else if !beforeBlock, token.text == "{", [.member, .reference].contains(tree[e.id].kind),
                      ["map", "flatMap", "compactMap", "filter", "allSatisfy", "contains", "first", "firstIndex", "lastIndex", "removeAll", "prefix", "drop", "max", "mapValues", "compactMapValues"].contains(tree.text(e.id)) {
                tree.needsValues = true
                let (parameter, body) = try transformClosure()
                e.id = tree.append(.transform, at: whereAt, text: parameter, children: [e.id, body.id])
                e.height = max(e.height, body.height)
            } else if !beforeBlock, builderClosures, token.text == "{" {
                let namedBuilder = (tree[e.id].kind == .call && tree.text(e.id) == "ForEach")
                    || (tree[e.id].kind == .reference && tree.text(e.id) == "GeometryReader")
                // Both .member { ... } and .member(args) { ... } keep
                // their receiver. Point diagnostics at the member name.
                let member = tree[e.id].kind == .invoke ? tree.children(e.id).first! : e.id
                if namedBuilder || tree[member].kind == .member {
                    // A member trailing closure may bind one value or start
                    // immediately with a statement. Keep the complete block
                    // for subsequent checking, including chained callbacks.
                    try advance()
                    var parameter = ""
                    if try namedBuilder || (token.kind == .identifier && lexer.followedByIn()) {
                        parameter = try name().text
                        try require("in")
                        if !namedBuilder, tree.firstNamedCallback == nil {
                            tree.firstNamedCallback = member
                        }
                    }
                    let content = try block(opened: true)
                    e.id = tree.append(.builder, at: whereAt, text: parameter, children: [e.id, content])
                } else {
                    let content = try block()
                    e.id = tree.append(.builder, at: whereAt, children: [e.id, content])
                }
            } else if !token.leadingSpace, token.text == "?", lexer.startsOptionalPostfix {
                tree.needsValues = true
                try advance()
                guard [".", "[", "("].contains(token.text) else { throw error("expected a member, subscript or call") }
                chains.append((e.id, whereAt))
                e.id = tree.append(.chainInput, at: whereAt)
            } else if !token.leadingSpace, try take("!") {
                tree.needsValues = true
                e.id = tree.append(.unwrap, at: whereAt, children: [e.id])
            } else { break }
            e.height += 1
            guard e.height <= 64 else { throw error("expression exceeds 64 levels") }
        }
        if !chains.isEmpty { e.id = tree.finishChains(chains[...], suffix: e.id) }
        return e
    }

    mutating func delimitedString() throws -> Expression {
        let previous = beforeBlock
        beforeBlock = false
        defer { beforeBlock = previous }
        let start = token.offset
        let delimiter = token.delimiter
        var holes: [(range: Range<Int>, value: NodeID)] = []
        var height = 1
        while token.kind == .interpolated {
            guard holes.count < 256 else { throw error("too many interpolation segments") }
            let slash = lexer.position - 2 - delimiter.pounds
            try advance()
            let part = try expression()
            height = max(height, part.height + 1)
            guard height <= 64, token.text == ")" else { throw error("expected one interpolation expression") }
            holes.append((slash..<lexer.position, part.id))
            token = try lexer.stringTail(delimiter)
        }
        let id = try tree.appendDelimitedString(in: start..<lexer.position, pounds: delimiter.pounds,
                                                multiline: delimiter.multiline, holes: holes)
        try advance()
        return Expression(id: id, height: height)
    }

    mutating func interpolation() throws -> Expression {
        let previous = beforeBlock
        beforeBlock = false
        defer { beforeBlock = previous }
        let offset = token.offset
        var height = 1
        var parts: [NodeID] = []
        while true {
            let more = token.kind == .interpolated
            let bytes = token.text.utf8.dropFirst().dropLast(more ? 2 : 1)
            let start = token.offset + 1
            if !bytes.isEmpty {
                let literal = "\"" + String(decoding: bytes, as: UTF8.self) + "\""
                parts.append(tree.append(.string, at: start, text: literal))
            }
            if !more { break }
            guard parts.count < 256 else { throw error("too many interpolation segments") }
            try advance()
            let part = try expression()
            height = max(height, part.height + 1)
            guard height <= 64, token.text == ")" else { throw error("expected one interpolation expression") }
            parts.append(tree.append(.argument, at: start + bytes.count, children: [part.id]))
            token = try lexer.stringTail(StringDelimiter())
        }
        try advance()
        return Expression(id: tree.append(.interpolation, at: offset, children: parts), height: height)
    }

    /// Store dictionary entries as alternating key and value nodes so evaluation
    /// order is explicit and a key is never confused with an argument label.
    mutating func collectionLiteral(at offset: Int) throws -> Expression {
        let previous = beforeBlock
        beforeBlock = false
        defer { beforeBlock = previous }
        if try take(":") {
            try require("]")
            return Expression(id: tree.append(.dictionary, at: offset))
        }
        var items: [NodeID] = []
        var dictionary = false
        var height = 1
        if try !take("]") {
            repeat {
                let element = try expression()
                if items.isEmpty { dictionary = token.text == ":" }
                items.append(element.id)
                height = max(height, element.height + 1)
                if dictionary {
                    try require(":")
                    let value = try expression()
                    items.append(value.id)
                    height = max(height, value.height + 1)
                }
            } while try take(",") && token.text != "]"
            try require("]")
        }
        guard height <= 64 else { throw error("expression exceeds 64 levels") }
        return Expression(id: tree.append(dictionary ? .dictionary : .array, at: offset, children: items), height: height)
    }

    mutating func primary() throws -> Expression {
        if viewCoreGraphics { try checkViewSDKReference(expression: true) }
        let first = token
        let kind: Operation
        switch first.kind {
        case .interpolated, .delimitedString:
            tree.needsValues = true
            if first.delimiter.width > 1 { return try delimitedString() }
            return try interpolation()
        case .string:
            tree.needsValues = true
            kind = .string
        case .integer: kind = .integer
        case .floating: kind = .floating
        case .identifier:
            if first.text == "true" || first.text == "false" {
                kind = .boolean
            } else if first.text == "nil" {
                tree.needsValues = true
                kind = .reference
            } else {
                _ = try name()
                var text = first.text
                if !token.leadingSpace && token.text == "<" && ["SIMD2","SIMD3","SIMD4"].contains(text) {
                    try advance()
                    text += "<" + (try name().text) + ">"
                    try require(">")
                    tree.needsValues = true
                }
                if !token.newline, try take("(") {
                    var height = 1
                    let args = try arguments(")", height: &height)
                    if text == "SIMD2" || text == "SIMD3" || text == "SIMD4" || text.hasPrefix("Int") || text.hasPrefix("UInt") { tree.needsValues = true }
                    return Expression(id: tree.append(.call, at: first.offset, text: text, children: args), height: height)
                }
                return Expression(id: tree.append(.reference, at: first.offset, text: text))
            }
        case .symbol where builderClosures && first.text == "$":
            try advance()
            guard !token.leadingSpace else { throw error("expected projected property name") }
            let property = try name()
            return Expression(id: tree.append(.reference, at: first.offset, text: "$" + property.text))
        case .symbol where first.text == "$0" || first.text == "$1":
            kind = .reference
        case .symbol where first.text == ".":
            tree.needsValues = true
            try advance()
            let member = try name()
            return Expression(id: tree.append(.member, at: member.offset, text: member.text))
        case .symbol where first.text == "{":
            throw error("stored or escaping closures are unsupported")
        case .symbol where first.text == "[":
            tree.needsValues = true
            try advance()
            return try collectionLiteral(at: first.offset)
        case .symbol where first.text == "(":
            let previous = beforeBlock
            beforeBlock = false
            defer { beforeBlock = previous }
            try advance()
            let inner = try expression()
            if token.text != "," {
                try require(")")
                return inner
            }
            tree.needsValues = true
            var items = [inner.id]
            var height = inner.height + 1
            while try take(",") {
                let part = try expression()
                height = max(height, part.height + 1)
                items.append(part.id)
            }
            guard height <= 64 else { throw error("expression exceeds 64 levels") }
            try require(")")
            return Expression(id: tree.append(.tuple, at: first.offset, children: items), height: height)
        case .oper where first.text == "..." || first.text == "..<":
            guard !first.trailingSpace else { throw error("unexpected space after range operator") }
            tree.needsValues = true
            try advance()
            let bound = try expression(Int.max)
            guard bound.height < 64 else { throw error("expression exceeds 64 levels") }
            return Expression(id: tree.append(.partialRange, at: first.offset,
                              text: first.text == "..." ? "through" : "before", children: [bound.id]),
                              height: bound.height + 1)
        case .oper where first.text == "-" || first.text == "!" || first.text == "~":
            if first.text == "~" { tree.needsValues = true }
            guard !first.trailingSpace else { throw error("unexpected space after prefix operator") }
            try advance()
            // Prefix operators bind more tightly than every infix operator.
            let rhs = try expression(Int.max)
            guard rhs.height < 64 else { throw error("expression exceeds 64 levels") }
            return Expression(id: tree.append(.prefix, at: first.offset, text: first.text, children: [rhs.id]),
                              height: rhs.height + 1)
        default: throw error("expected expression, found '\(first.text)'")
        }
        try advance()
        return Expression(id: tree.append(kind, at: first.offset, text: first.text))
    }
}

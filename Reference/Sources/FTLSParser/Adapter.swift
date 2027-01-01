@_spi(IdentifierSpelling) import FTLSCore
import SwiftOperators
import SwiftParser
import SwiftParserDiagnostics
import SwiftSyntax

public struct SwiftSyntaxParser: SourceParser {
    public init() {}

    public func parse(_ file: SourceFile) throws -> FileTree {
        guard file.source.utf8.count < Int(UInt32.max) else {
            throw file.error(0, "source exceeds 32-bit offset limit")
        }
        var parser = Parser(file.source, maximumNestingLevel: 64)
        let syntax = SourceFileSyntax.parse(from: &parser)
        if syntax.hasError, let first = ParseDiagnosticsGenerator.diagnostics(for: syntax).first {
            throw file.error(first.position.utf8Offset, first.message)
        }
        var adapter = Adapter(tree: FileTree(file: file))
        // Avoid materializing TokenKind payloads for ordinary ASCII files.
        let checkSpelling = file.source.utf8.contains { $0 >= 128 }
        for token in syntax.tokens(viewMode: .sourceAccurate) {
            if checkSpelling, case .identifier(let name) = token.tokenKind {
                try file.checkIdentifierSpelling(name, at: token.positionAfterSkippingLeadingTrivia.utf8Offset)
            }
            adapter.collect(token.leadingTrivia, at: token.position.utf8Offset)
            adapter.collect(token.trailingTrivia, at: token.endPositionBeforeTrailingTrivia.utf8Offset)
        }
        try adapter.operators.addSourceFile(syntax) { error in
            throw file.error(error.asDiagnostic.position.utf8Offset, error.asDiagnostic.message)
        }
        for item in syntax.statements { try adapter.declaration(item) }
        return adapter.tree
    }
}

private extension SyntaxProtocol {
    var offset: Int { positionAfterSkippingLeadingTrivia.utf8Offset }
}

private struct Adapter: ~Copyable {
    var tree: FileTree
    mutating func collect(_ trivia: Trivia, at start: Int) {
        var offset = start
        for piece in trivia {
            switch piece {
            case .lineComment(let comment), .docLineComment(let comment):
                if let directive = Directive(offset: offset, comment: comment) {
                    tree.directives.append(directive)
                }
            default: break
            }
            offset += piece.sourceLength.utf8Length
        }
    }

    var chains: [(NodeID, Int)] = []
    var expressionDepth = 0
    var blockDepth = 0
    var base = 0

    func error(_ node: some SyntaxProtocol, _ message: String) -> CompilerDiagnostic {
        tree.file.error(base + node.offset, message)
    }

    var operators = OperatorTable.standardOperators

    mutating func rootClass(_ decl: ClassDeclSyntax, mainActor: Bool) throws {
        guard decl.modifiers.map(\.trimmedDescription) == ["public", "final"],
              decl.genericParameterClause == nil, decl.genericWhereClause == nil,
              decl.inheritanceClause == nil, RootClass.accepts(decl.name.text) else {
            throw error(decl.classKeyword, "expected a public final root class")
        }
        let members = Array(decl.memberBlock.members)
        var fields: [RootClass.Field] = [], offsets: [Int] = [], instances: [String] = []
        var restricted: [String] = [], hidden: [String] = []
        var observed: String?
        // Collect layout in declaration order, independently of where
        // the initializer and the methods occur.
        var initializer: InitializerDeclSyntax?
        for member in members {
            if let decl = member.decl.as(InitializerDeclSyntax.self) {
                guard initializer == nil else { throw error(decl, "only one initializer is supported") }
                initializer = decl
                continue
            }
            guard let storage = member.decl.as(VariableDeclSyntax.self) else { continue }
            if let modifier = storage.modifiers.first(where: { $0.name.text == "static" }) {
                let tokens = storage.tokens(viewMode: .sourceAccurate).map(\.text)
                guard mainActor, instances.count < 8, let first = storage.bindings.first,
                      let name = first.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
                      RootClass.accepts(name) else { throw error(modifier, "expected a static let on a @MainActor class") }
                var header = ["public", "static", "let", name]
                if first.typeAnnotation != nil { header += [":", decl.name.text] }
                guard tokens == header + ["=", decl.name.text, "(", ")"] else {
                    throw error(modifier, "expected static let initialized with this class's init()")
                }
                instances.append(name)
                continue
            }
            guard let binding = storage.bindings.first,
                  let field = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier,
                  RootClass.accepts(field.text), fields.count < 8,
                  ["let", "var"].contains(storage.bindingSpecifier.text) else {
                throw error(member, "expected a public stored property")
            }
            let syntax = binding.typeAnnotation?.type
            let optional = syntax?.as(OptionalTypeSyntax.self)
            let annotation = (optional?.wrappedType ?? syntax)?.as(IdentifierTypeSyntax.self)?.name
            let isPrivate = storage.modifiers.count == 1 && storage.modifiers.first?.name.text == "private"
            var tokens = [isPrivate ? "private" : "public"]
            if isPrivate {
                hidden.append(field.text)
            } else if storage.modifiers.contains(where: { $0.name.text == "private" }) {
                guard storage.bindingSpecifier.text == "var" else { throw error(member, "expected var after private(set)") }
                tokens += ["private", "(", "set", ")"]
                restricted.append(field.text)
            }
            tokens += [storage.bindingSpecifier.text, field.text]
            if let syntax, let optional, annotation == nil {
                tokens += [":", "(", "("]
                var actual = storage.tokens(viewMode: .sourceAccurate).map(\.text)
                if let access = binding.accessorBlock {
                    guard observed == nil, case .accessors(let list) = access.accessors, list.count == 1,
                          let observer = list.first, observer.accessorSpecifier.text == "didSet",
                          observer.attributes.isEmpty, observer.modifier == nil, observer.parameters == nil,
                          observer.effectSpecifiers == nil, observer.body != nil else {
                        throw error(access, "expected a single didSet without parameters on a record callback")
                    }
                    observed = field.text
                    let suffix = access.tokens(viewMode: .sourceAccurate).map(\.text)
                    guard actual.suffix(suffix.count).elementsEqual(suffix) else {
                        throw error(access, "unsupported observed property")
                    }
                    actual.removeLast(suffix.count)
                }
                var initial = RootClass.Initial.absentCallback
                if actual.count == tokens.count + 6, RootClass.accepts(actual[tokens.count]) {
                    initial = .absentRecordCallback(actual[tokens.count])
                    tokens.append(actual[tokens.count])
                }
                tokens += [")", "->", "Void", ")", "?"]
                guard actual == tokens else {
                    throw error(optional, "expected an optional callback with zero or one record argument")
                }
                fields.append(.init(field.text, initial.type, mutable: storage.bindingSpecifier.text == "var",
                                    initial: initial))
                offsets.append(base + syntax.offset)
                continue
            }
            if let annotation { tokens += [":", annotation.text] }
            var initial: RootClass.Initial?
            if let optional {
                guard let annotation, binding.initializer == nil else {
                    throw error(optional, "expected an optional stored property with implicit nil")
                }
                tokens.append("?")
                initial = annotation.text == "String" ? .absentText : .absentRecord(annotation.text)
            } else if let value = binding.initializer?.value {
                if value.trimmedDescription == "\"\"" {
                    initial = .emptyText
                } else if let literal = RootClass.Initial.decimal(value.trimmedDescription) {
                    initial = literal
                } else {
                    throw error(value, "expected a signed decimal Int default or empty String")
                }
                tokens.append("=")
                tokens += value.tokens(viewMode: .sourceAccurate).map(\.text)
            }
            let annotated = optional == nil ? annotation?.text : initial?.type
            guard let type = annotated ?? initial?.type, RootClass.accepts(type),
                  initial == nil || initial?.type == type,
                  storage.tokens(viewMode: .sourceAccurate).map(\.text) == tokens else {
                throw error(member, "expected a public stored property")
            }
            fields.append(.init(field.text, type, mutable: storage.bindingSpecifier.text == "var", initial: initial))
            offsets.append(base + (annotation ?? field).offset)
        }
        guard let initDecl = initializer, let body = initDecl.body else { throw error(decl.name, "expected a class initializer") }
        var header = ["public", "init", "("]
        var args: [(label: String, name: String, type: String)] = []
        for parameter in initDecl.signature.parameterClause.parameters {
            let label = parameter.firstName.text, local = parameter.secondName?.text ?? label
            guard let type = parameter.type.as(IdentifierTypeSyntax.self)?.name.text,
                  label == "_" || RootClass.accepts(label), RootClass.accepts(local), RootClass.accepts(type) else {
                throw error(parameter, "expected a named initializer parameter")
            }
            if !args.isEmpty { header.append(",") }
            header.append(label)
            if parameter.secondName != nil { header.append(local) }
            header += [":", type]
            args.append((label, local, type))
        }
        header += [")", "{"]
        var assignments: [(field: String, argument: String)] = []
        for statement in body.statements {
            let tokens = statement.item.tokens(viewMode: .sourceAccurate).map(\.text)
            guard tokens.count == 5, tokens[0] == "self", tokens[1] == ".", tokens[3] == "=" else {
                throw error(statement, "expected a stored property assignment")
            }
            assignments.append((tokens[2], tokens[4]))
            header += tokens
            if statement.semicolon != nil { header.append(";") }
        }
        header.append("}")
        guard initDecl.tokens(viewMode: .sourceAccurate).map(\.text) == header,
              let item = RootClass(name: decl.name.text, fields: fields, arguments: args,
                                   assignments: assignments, mainActor: mainActor,
                                   staticInstances: instances, privateSetters: restricted, privateFields: hidden,
                                   observedField: observed) else {
            throw error(initDecl, "expected one matching initializer parameter per stored field")
        }
        var destroyed = false
        for member in members {
            if let variable = member.decl.as(VariableDeclSyntax.self) {
                if let access = variable.bindings.first?.accessorBlock,
                   case .accessors(let list) = access.accessors, let observer = list.first, let body = observer.body {
                    let code = try block(body)
                    tree.functions.append(Function(name: "didSet.body", offset: observer.accessorSpecifier.offset,
                                                   parameters: [], result: "Void", body: code, owner: decl.name.text,
                                                   kind: .finalMethod,
                                                   endOffset: body.rightBrace.endPositionBeforeTrailingTrivia.utf8Offset))
                }
                continue
            }
            if member.decl.is(InitializerDeclSyntax.self) { continue }
            if let method = member.decl.as(FunctionDeclSyntax.self) {
                let modifiers = method.modifiers.map(\.trimmedDescription)
                guard modifiers == ["public"] || modifiers == ["public", "final"] else {
                    throw error(method, "expected a public instance method")
                }
                try function(method, owner: decl.name.text, finalMethod: true)
                continue
            }
            guard !destroyed, let destructor = member.decl.as(DeinitializerDeclSyntax.self),
                  destructor.attributes.isEmpty, destructor.modifiers.isEmpty,
                  destructor.effectSpecifiers == nil, let body = destructor.body else {
                throw error(member, "expected a synchronous deinitializer or public instance method")
            }
            guard !mainActor else { throw error(member, "user deinit on a @MainActor class is unsupported") }
            destroyed = true
            let code = try block(body)
            tree.functions.append(Function(name: "deinit.body", offset: destructor.deinitKeyword.offset, parameters: [],
                                           result: "Void", body: code, owner: decl.name.text, kind: .deinitializer,
                                           endOffset: body.rightBrace.endPositionBeforeTrailingTrivia.utf8Offset))
        }
        tree.recordClass(item, at: base + decl.name.offset, fieldTypes: offsets)
    }

    mutating func observationClass(_ decl: ClassDeclSyntax) throws {
        let keyword = decl.classKeyword.offset
        let owner = decl.name.text
        var found = false, isolated = false
        for attr in decl.attributes {
            guard let attribute = attr.as(AttributeSyntax.self) else { throw error(attr, "unsupported class attribute") }
            let name = spelling(attribute.attributeName)
            if attribute.leftParen != nil { throw error(attr, "unsupported arguments on '@\(name)'") }
            if name == "MainActor" {
                guard !isolated else { throw error(attr, "duplicate @MainActor") }
                tree.recordMainActor(at: attr.offset, declaration: keyword)
                isolated = true
                continue
            }
            guard name == "Observable" || name == "Observation.Observable" else {
                throw error(attr, "cannot resolve attribute '@\(name)' by module")
            }
            guard !found else { throw error(attr, "duplicate @Observable") }
            tree.recordObservation(.init(name, at: attr.offset, declaration: keyword, owner: owner))
            found = true
        }
        guard found else { throw error(decl.classKeyword, "unsupported class declaration") }
        guard decl.modifiers.contains(where: { $0.name.text == "final" }) else {
            throw error(decl.classKeyword, "@Observable requires a supported final class")
        }
        if let params = decl.genericParameterClause { throw error(params, "unsupported generic @Observable class") }
        if let bases = decl.inheritanceClause {
            throw error(bases, "unsupported inheritance or conformance on @Observable class")
        }
        var fields = ObservationFields()
        for member in decl.memberBlock.members {
            if let initializer = member.decl.as(InitializerDeclSyntax.self) {
                throw error(initializer.initKeyword, "unsupported @Observable member 'init'")
            }
            guard let v = member.decl.as(VariableDeclSyntax.self) else {
                let first = member.decl.firstToken(viewMode: .sourceAccurate)?.text ?? ""
                throw error(member, "unsupported @Observable member '\(first)'")
            }
            var marker: (String, Int)?
            for attr in v.attributes {
                guard let attribute = attr.as(AttributeSyntax.self) else { throw error(attr, "unsupported property attribute") }
                let spelling = spelling(attribute.attributeName)
                try ObservationFields.attribute(spelling, at: attr.offset, file: tree.file, previous: marker?.0)
                if attribute.leftParen != nil { throw error(attr, "unsupported arguments on '@\(spelling)'") }
                marker = (spelling, attr.offset)
            }
            for modifier in v.modifiers where !["private", "fileprivate", "internal", "public"].contains(modifier.name.text) {
                throw error(modifier, "unsupported @Observable member '\(modifier.name.text)'")
            }
            guard v.bindings.count == 1, let binding = v.bindings.first,
                  let field = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier else {
                throw error(v, "unsupported multiple observation bindings or pattern")
            }
            if let marker {
                tree.recordObservation(.init(marker.0, at: marker.1, declaration: v.bindingSpecifier.offset,
                                             owner: owner, property: field.text))
            }
            let mutable = v.bindingSpecifier.text == "var"
            if let accessor = binding.accessorBlock {
                guard mutable, binding.initializer == nil, case .getter = accessor.accessors else {
                    throw error(accessor, "unsupported accessors or observers on '\(field.text)'")
                }
                _ = try getter(accessor)
            }
            let type = binding.typeAnnotation.map { spelling($0.type) }
            let value = try binding.initializer.map { try expr($0.value) }
            try fields.check(field.text, at: field.offset, mutable: mutable, attribute: marker?.0,
                             type: type, value: value, computed: binding.accessorBlock != nil, tree: tree)
        }
    }

    mutating func declaration(_ item: CodeBlockItemSyntax) throws {
        if let decl = item.item.as(ClassDeclSyntax.self) {
            if decl.attributes.isEmpty || spelling(decl.attributes) == "@MainActor" {
                try rootClass(decl, mainActor: !decl.attributes.isEmpty)
            } else { try observationClass(decl) }
            return
        }
        if item.item.is(MacroDeclSyntax.self) {
            throw error(item, "user macro declarations and module resolution are unsupported")
        }
        if let decl = item.item.as(ProtocolDeclSyntax.self) {
            tree.needsValues = true
            try protocolDeclaration(decl)
            return
        }
        var mainActorOffset: Int?
        if let attributes = item.item.as(DeclSyntax.self)?.asProtocol(WithAttributesSyntax.self)?.attributes,
           !attributes.isEmpty {
            for attr in attributes {
                guard let attribute = attr.as(AttributeSyntax.self), attribute.leftParen == nil else {
                    throw error(attr, "unsupported declaration attribute")
                }
                let name = spelling(attribute.attributeName)
                if name == "main" {
                    guard let type = item.item.as(StructDeclSyntax.self)?.name
                        ?? item.item.as(EnumDeclSyntax.self)?.name else {
                        throw error(attr, "@main requires a supported top-level struct or enum")
                    }
                    try tree.recordEntryType(type.text, at: attr.offset)
                    continue
                }
                guard name == "MainActor" else { throw error(attr, "unsupported declaration attribute '@\(name)'") }
                guard mainActorOffset == nil else { throw error(attr, "duplicate @MainActor") }
                mainActorOffset = attr.offset
                guard let keyword = item.item.as(FunctionDeclSyntax.self)?.funcKeyword
                    ?? item.item.as(StructDeclSyntax.self)?.structKeyword
                    ?? item.item.as(EnumDeclSyntax.self)?.enumKeyword
                    ?? item.item.as(ExtensionDeclSyntax.self)?.extensionKeyword else {
                    throw error(attr, "unsupported @MainActor declaration")
                }
                tree.recordMainActor(at: attr.offset, declaration: keyword.offset)
            }
        }
        if let fn = item.item.as(FunctionDeclSyntax.self) {
            guard !fn.modifiers.contains(where: { ["private", "fileprivate"].contains($0.name.text) }) else {
                throw error(fn, "restricted top-level functions are unsupported")
            }
            try function(fn, owner: "", mainActorOffset: mainActorOffset)
            return
        }
        tree.needsValues = true
        if !item.item.is(EnumDeclSyntax.self), !item.item.is(StructDeclSyntax.self),
           !item.item.is(ExtensionDeclSyntax.self), item.item.firstToken(viewMode: .sourceAccurate)?.text == "public" {
            tree.publicTypeOffset = item.offset
        }
        if let module = item.item.as(ImportDeclSyntax.self) {
            guard module.modifiers.isEmpty, module.attributes.isEmpty, module.importKindSpecifier == nil,
                  module.path.count == 1 else { throw error(module, "expected an unqualified import") }
            let name = module.path.trimmedDescription
            if name == "Foundation" { tree.importsFoundation = true }
            else {
                let node = tree.append(.reference, at: base + module.path.offset, text: name)
                tree.moduleImports.append(node)
            }
        } else if let decl = item.item.as(EnumDeclSyntax.self) {
            if let mainActorOffset, decl.modifiers.contains(where: { $0.name.text == "public" }),
               decl.attributes.count == 1 {
                try actorNamespace(decl, attribute: mainActorOffset)
            } else { try enumeration(decl, owner: "") }
        } else if let record = item.item.as(StructDeclSyntax.self) {
            try structure(record, parent: "")
        } else if let ext = item.item.as(ExtensionDeclSyntax.self) {
            guard ext.inheritanceClause == nil else { throw error(ext, "extension conformances are unsupported") }
            var owner = ext.extendedType.trimmedDescription
            if ext.modifiers.contains(where: { $0.name.text == "public" }) {
                guard ext.modifiers.count == 1, ext.genericWhereClause == nil else {
                    throw error(ext, "expected an unconstrained public protocol extension")
                }
                tree.publicExtensions.append((owner, ext.extendedType.offset))
                for member in ext.memberBlock.members {
                    if let property = member.decl.as(VariableDeclSyntax.self) {
                        guard property.attributes.isEmpty, property.bindingSpecifier.text == "var",
                              property.modifiers.allSatisfy({ $0.name.text == "public" && $0.detail == nil }),
                              property.bindings.count == 1, let binding = property.bindings.first,
                              let name = binding.pattern.as(IdentifierPatternSyntax.self),
                              binding.initializer == nil, let annotation = binding.typeAnnotation,
                              let accessor = binding.accessorBlock else {
                            throw error(property, "expected a public protocol extension getter")
                        }
                        let type = typeNode(annotation.type)
                        let body = try getter(accessor)
                        tree.functions.append(Function(name: name.identifier.text, offset: name.offset, parameters: [],
                            result: tree.text(type), body: body, owner: owner, kind: .getter,
                            endOffset: accessor.rightBrace.endPositionBeforeTrailingTrivia.utf8Offset, isPublic: true))
                        continue
                    }
                    guard let fn = member.decl.as(FunctionDeclSyntax.self),
                          fn.modifiers.allSatisfy({ $0.name.text == "public" }) else {
                        throw error(member, "expected a public protocol extension method")
                    }
                    try function(fn, owner: owner, publicDefault: true)
                }
                return
            }
            if let clause = ext.genericWhereClause {
                guard let condition = clause.requirements.first?.requirement.as(SameTypeRequirementSyntax.self),
                      clause.requirements.count == 1, condition.leftType.trimmedDescription == (owner == "Array" ? "Element" : "Scalar") else {
                    throw error(clause, "unsupported extension constraint")
                }
                owner += "<" + condition.rightType.trimmedDescription + ">"
            }
            guard try members(ext.memberBlock, owner: owner, fileDefault: ext.modifiers.contains { ["private", "fileprivate"].contains($0.name.text) }).isEmpty else {
                throw error(ext, "stored properties in extension")
            }
        } else if let alias = item.item.as(TypeAliasDeclSyntax.self) {
            let type = typeNode(alias.initializer.value)
            let id = tree.append(.reference, at: alias.name.offset, text: alias.name.text, children: [type])
            tree.aliases.append(id)
        } else if let op = item.item.as(OperatorDeclSyntax.self), op.fixitySpecifier.text == "infix" {
            let id = tree.append(.reference, at: op.name.offset, text: op.name.text)
            tree.operators.append(id)
        } else { throw error(item, "unsupported declaration") }
    }

    mutating func typeNode(_ type: TypeSyntax) -> NodeID {
        let name = spelling(type)
        if name.hasPrefix("any ") || name.contains("<") || name.hasSuffix("?") || name.contains(".") || name.first == "(" {
            tree.needsValues = true
        }
        return tree.append(.reference, at: base + type.offset, text: name)
    }

    mutating func actorNamespace(_ decl: EnumDeclSyntax, attribute: Int) throws {
        guard decl.modifiers.count == 1, decl.genericParameterClause == nil, decl.genericWhereClause == nil,
              decl.inheritanceClause == nil else { throw error(decl, "unsupported isolated namespace") }
        var properties: [ActorNamespace.Property] = []
        for member in decl.memberBlock.members {
            guard let field = member.decl.as(VariableDeclSyntax.self), field.attributes.isEmpty,
                  field.modifiers.map(\.trimmedDescription) == ["public", "static"], field.bindingSpecifier.text == "var",
                  field.bindings.count == 1, let binding = field.bindings.first, binding.accessorBlock == nil,
                  let id = binding.pattern.as(IdentifierPatternSyntax.self),
                  let property = ActorNamespace.Property(name: id.identifier.text,
                      annotation: binding.typeAnnotation?.type.tokens(viewMode: .sourceAccurate).map(\.text),
                      initial: binding.initializer?.value.trimmedDescription) else {
                throw error(member, "unsupported isolated static property")
            }
            properties.append(property)
        }
        tree.recordNamespace(.init(name: decl.name.text, properties: properties), offset: decl.name.offset, attribute: attribute)
    }

    func spelling(_ type: some SyntaxProtocol) -> String {
        if let erased = type.as(SomeOrAnyTypeSyntax.self), erased.someOrAnySpecifier.text == "any" {
            return "any " + erased.constraint.tokens(viewMode: .sourceAccurate).map(\.text).joined()
        }
        let tokens = type.tokens(viewMode: .sourceAccurate).map(\.text)
        if tokens.count == 5, tokens.prefix(2) == ["(", "any"], tokens.suffix(2) == [")", "?"] {
            return "(any " + tokens[2] + ")?"
        }
        return tokens.joined()
    }

    func protocolCallback(_ type: AttributedTypeSyntax, parameter: Bool) throws -> (ProtocolDecl.Callback, String) {
        guard type.specifiers.isEmpty,
              let fn = type.baseType.as(FunctionTypeSyntax.self), fn.effectSpecifiers == nil,
              fn.parameters.allSatisfy({ $0.firstName == nil && $0.ellipsis == nil && $0.inoutKeyword == nil }),
              let callback = ProtocolDecl.Callback(
                inputs: fn.parameters.map { spelling($0.type) },
                attributes: type.attributes.map { String(spelling($0).dropFirst()) }, parameter: parameter)
        else { throw error(type, "unsupported protocol callback") }
        return (callback, spelling(fn.returnClause.type))
    }

    mutating func protocolDeclaration(_ decl: ProtocolDeclSyntax) throws {
        let mainActor = spelling(decl.attributes) == "@MainActor"
        guard (decl.attributes.isEmpty || mainActor), spelling(decl.modifiers) == "public",
              decl.primaryAssociatedTypeClause == nil, decl.genericWhereClause == nil else {
            throw error(decl, "expected a public protocol")
        }
        let bases = decl.inheritanceClause?.inheritedTypes.map { spelling($0.type) } ?? []
        var requirements: [ProtocolDecl.Requirement] = []
        for member in decl.memberBlock.members {
            if let v = member.decl.as(VariableDeclSyntax.self) {
                guard v.attributes.isEmpty, v.modifiers.isEmpty, v.bindingSpecifier.text == "var",
                      v.bindings.count == 1, let b = v.bindings.first, let n = b.pattern.as(IdentifierPatternSyntax.self),
                      let type = b.typeAnnotation?.type, b.initializer == nil,
                      let block = b.accessorBlock else {
                    throw error(v, "expected a protocol property requirement")
                }
                if let optional = type.as(OptionalTypeSyntax.self),
                   let tuple = optional.wrappedType.as(TupleTypeSyntax.self), tuple.elements.count == 1,
                   let item = tuple.elements.first, item.firstName == nil, item.inoutKeyword == nil, item.ellipsis == nil,
                   let attributed = item.type.as(AttributedTypeSyntax.self) {
                    let (callback, result) = try protocolCallback(attributed, parameter: false)
                    let settable = spelling(block) == "{getset}"
                    guard settable || spelling(block) == "{get}" else { throw error(block, "unsupported accessors") }
                    let property = ProtocolDecl.CallbackProperty(callback: callback, settable: settable)
                    requirements.append(.init(name: n.identifier.text, result: result, getter: true, callbackProperty: property))
                } else {
                    guard spelling(block) == "{get}" else { throw error(block, "expected get-only property") }
                    requirements.append(.init(name: n.identifier.text, result: spelling(type), getter: true))
                }
                continue
            }
            guard let fn = member.decl.as(FunctionDeclSyntax.self), fn.attributes.isEmpty, fn.modifiers.isEmpty,
                  fn.genericParameterClause == nil, fn.genericWhereClause == nil, fn.body == nil else {
                throw error(member, "unsupported protocol requirement")
            }
            let effects = fn.signature.effectSpecifiers
            if let clause = effects?.throwsClause, spelling(clause) != "throws" {
                throw error(clause, "unsupported protocol throws clause")
            }
            var parameters: [ProtocolDecl.Parameter] = []
            for p in fn.signature.parameterClause.parameters {
                guard p.attributes.isEmpty, p.modifiers.isEmpty, p.ellipsis == nil, p.defaultValue == nil else {
                    throw error(p, "unsupported protocol parameter")
                }
                let label = p.firstName.text, name = (p.secondName ?? p.firstName).text
                if let attributed = p.type.as(AttributedTypeSyntax.self) {
                    let (callback, result) = try protocolCallback(attributed, parameter: true)
                    parameters.append(.init(label: label, name: name, type: result, callback: callback))
                } else {
                    parameters.append(.init(label: label, name: name, type: spelling(p.type)))
                }
            }
            let result = fn.signature.returnClause.map { spelling($0.type) } ?? "Void"
            requirements.append(.init(name: fn.name.text, parameters: parameters, result: result,
                                      isAsync: effects?.asyncSpecifier != nil, isThrowing: effects?.throwsClause != nil))
        }
        tree.protocols.append(.init(name: decl.name.text, mainActor: mainActor, bases: bases, requirements: requirements))
    }

    mutating func literalConstant(_ v: VariableDeclSyntax, owner: String, access: FileTree.Restriction?) throws -> Bool {
        guard v.modifiers.contains(where: { $0.name.text == "static" }),
              v.bindingSpecifier.text == "let", v.bindings.count == 1, let binding = v.bindings.first,
              binding.accessorBlock == nil, let n = binding.pattern.as(IdentifierPatternSyntax.self),
              let literal = binding.initializer?.value else { return false }
        let string = literal.is(StringLiteralExprSyntax.self)
        if let text = literal.as(StringLiteralExprSyntax.self) {
            guard !text.segments.contains(where: { $0.is(ExpressionSegmentSyntax.self) }) else { return false }
            if text.openingPounds != nil || text.openingQuote.text == "\"\"\"" {
                let value = try expr(literal)
                let body = tree.append(.block, at: literal.offset, children: [value])
                tree.storedGetterOffsets.insert(n.offset)
                tree.functions.append(Function(name: n.identifier.text, offset: n.offset, parameters: [],
                    result: binding.typeAnnotation.map { spelling($0.type) } ?? "String", body: body, owner: owner,
                    kind: .typeGetter, endOffset: literal.endPositionBeforeTrailingTrivia.utf8Offset,
                    isPublic: v.modifiers.contains { $0.name.text == "public" }))
                return true
            }
        } else if !literal.is(IntegerLiteralExprSyntax.self) {
            let value = try expr(literal)
            if let access { tree.restrictions[n.offset] = access }
            tree.staticProperties.append(.init(owner: owner, name: n.identifier.text,
                                               isPublic: v.modifiers.contains { $0.name.text == "public" },
                                               type: binding.typeAnnotation.map { spelling($0.type) },
                                               offset: n.offset, value: value))
            return true
        }
        let result = binding.typeAnnotation.map { spelling($0.type) } ?? (string ? "String" : "Int")
        tree.appendLiteralConstant(owner: owner, name: n.identifier.text, offset: n.offset,
                                   literal: literal.trimmedDescription, at: literal.offset,
                                   kind: string ? .string : .integer, type: result,
                                   isPublic: v.modifiers.contains { $0.name.text == "public" })
        return true
    }

    mutating func structure(_ record: StructDeclSyntax, parent: String) throws {
        guard parent.split(separator: ".").count < 16 else { throw error(record, "excessive type nesting") }
        let name = parent.isEmpty ? record.name.text : parent + "." + record.name.text
        if record.modifiers.contains(where: { ["private", "fileprivate"].contains($0.name.text) }) { tree.privateNominals.insert(name) }
        if record.modifiers.contains(where: { $0.name.text == "public" }) { tree.publicNominals.insert(name) }
        tree.recordInheritance(name, at: record.name.offset,
                               record.inheritanceClause?.inheritedTypes.map { (spelling($0.type), $0.type.offset) } ?? [])
        let fields = try members(record.memberBlock, owner: name)
        let inherited = record.inheritanceClause?.inheritedTypes.map { $0.type.trimmedDescription } ?? []
        guard Set(inherited).count == inherited.count,
              inherited.allSatisfy({ ["Equatable", "Sendable", "Hashable", "Codable", "Identifiable", "RawRepresentable", "Error", "CustomStringConvertible"].contains($0) }),
              record.genericParameterClause == nil else { throw error(record, "unsupported struct") }
        tree.records.append(Record(name: name, offset: record.name.offset, fields: fields,
            equatable: inherited.contains("Equatable") || inherited.contains("Hashable"),
            hasInitializer: record.memberBlock.members.contains { $0.decl.is(InitializerDeclSyntax.self) }))
    }

    mutating func specialMember(_ member: MemberBlockItemSyntax, owner: String) throws -> Bool {
        if let ctor = member.decl.as(InitializerDeclSyntax.self), let body = ctor.body {
            let params = try parameters(ctor.signature.parameterClause)
            let code = try self.block(body)
            tree.functions.append(Function(name: "init", offset: ctor.initKeyword.offset,
                parameters: params, result: ctor.optionalMark == nil ? "Self" : "Self?",
                body: code, owner: owner, kind: .initializer,
                endOffset: body.rightBrace.endPositionBeforeTrailingTrivia.utf8Offset,
                isPublic: ctor.modifiers.contains { $0.name.text == "public" },
                isThrowing: try throwing(ctor.signature)))
        } else if let sub = member.decl.as(SubscriptDeclSyntax.self), let accessor = sub.accessorBlock {
            let params = try parameters(sub.parameterClause, subscripted: true)
            let code = try getter(accessor)
            tree.functions.append(Function(name: "subscript", offset: sub.subscriptKeyword.offset,
                parameters: params, result: spelling(sub.returnClause.type), body: code,
                owner: owner, kind: .subscriptGetter,
                endOffset: accessor.rightBrace.endPositionBeforeTrailingTrivia.utf8Offset,
                isPublic: sub.modifiers.contains { $0.name.text == "public" }))
        } else { return false }
        return true
    }

    func restriction(_ member: MemberBlockItemSyntax, fileDefault: Bool = false) throws -> FileTree.Restriction? {
        if let attribute = member.decl.asProtocol(WithAttributesSyntax.self)?.attributes.first {
            throw error(attribute, "unsupported member attribute '\(attribute.trimmedDescription)'")
        }
        let access: FileTree.Restriction?
        switch member.decl.firstToken(viewMode: .sourceAccurate)?.text {
        case "private": access = .lexical
        case "fileprivate": access = .file
        case "public": access = nil
        default: access = fileDefault ? .file : nil
        }
        if access != nil {
            if let key = member.decl.as(EnumDeclSyntax.self), key.name.text == "CodingKeys",
               key.inheritanceClause?.inheritedTypes.contains(where: { spelling($0.type) == "CodingKey" }) == true {
                return access
            }
            if member.decl.is(StructDeclSyntax.self) || member.decl.is(EnumDeclSyntax.self) {
                throw error(member, "restricted nested types are unsupported")
            }
        }
        return access
    }

    mutating func enumeration(_ decl: EnumDeclSyntax, owner: String) throws {
        let name = owner.isEmpty ? decl.name.text : owner + "." + decl.name.text
        let first = tree.functions.count
        var cases: [NodeID] = []
        let inherited = decl.inheritanceClause?.inheritedTypes.map { spelling($0.type) } ?? []
        let codingKeys = !owner.isEmpty && decl.name.text == "CodingKeys" &&
            !decl.modifiers.contains(where: { $0.name.text == "public" })
        let publicEnum = owner.isEmpty && decl.modifiers.contains(where: { $0.name.text == "public" })
        guard Set(inherited).count == inherited.count,
              inherited.allSatisfy({ ["String", "CaseIterable", "Sendable", "Equatable", "Hashable", "Codable"].contains($0) ||
                  ($0 == "Error" && publicEnum) ||
                  ($0 == "CodingKey" && codingKeys) }) else {
            throw error(decl, "unsupported enum inheritance")
        }
        tree.recordInheritance(name, at: decl.name.offset,
                               decl.inheritanceClause?.inheritedTypes.map { (spelling($0.type), $0.type.offset) } ?? [])
        let strings = inherited.contains("String")
        var raw: [String] = []
        for item in decl.memberBlock.members {
            if publicEnum, inherited.isEmpty, let property = item.decl.as(VariableDeclSyntax.self),
               !property.attributes.isEmpty {
                let words = property.tokens(viewMode: .sourceAccurate).map(\.text)
                try tree.recordTextForward(words, owner: name, at: property.offset)
                continue
            }
            let access = try restriction(item)
            let start = tree.functions.count
            defer { tree.restrict(access, from: start) }
            if let group = item.decl.as(EnumCaseDeclSyntax.self) {
                for element in group.elements {
                    var payload: [NodeID] = []
                    if let clause = element.parameterClause {
                        guard !strings, !inherited.contains("CaseIterable"), (1...2).contains(clause.parameters.count),
                              clause.parameters.last?.trailingComma == nil else {
                            throw error(clause, "expected one or two associated values")
                        }
                        for param in clause.parameters {
                            guard param.secondName == nil, param.defaultValue == nil, param.modifiers.isEmpty else {
                                throw error(param, "expected an ordinary associated value")
                            }
                            payload.append(typeNode(param.type))
                        }
                    }
                    if let value = element.rawValue?.value {
                        guard strings, let literal = value.as(StringLiteralExprSyntax.self),
                              literal.openingPounds == nil, literal.openingQuote.text == "\"",
                              !literal.trimmedDescription.utf8.contains(92) else {
                            throw error(value, "expected an unescaped String raw value")
                        }
                        let text = literal.trimmedDescription
                        raw.append(String(decoding: text.utf8.dropFirst().dropLast(), as: UTF8.self))
                    } else if strings { raw.append(element.name.text) }
                    let node = tree.append(.reference, at: element.name.offset, text: element.name.text, children: payload)
                    if let label = element.parameterClause?.parameters.first?.firstName?.text, label != "_" {
                        tree.associatedLabels[node] = label
                    }
                    if payload.count == 2, let label = element.parameterClause?.parameters.last?.firstName?.text,
                       label != "_" { tree.secondAssociatedLabels[node] = label }
                    cases.append(node)
                }
            } else if let child = item.decl.as(StructDeclSyntax.self) {
                try structure(child, parent: name)
            } else if try specialMember(item, owner: name) {
                continue
            } else if let fn = item.decl.as(FunctionDeclSyntax.self) {
                try function(fn, owner: name)
            } else if let v = item.decl.as(VariableDeclSyntax.self), v.bindings.count == 1,
                      let b = v.bindings.first, let n = b.pattern.as(IdentifierPatternSyntax.self) {
                let isStatic = v.modifiers.contains { $0.name.text == "static" }
                let visible = v.modifiers.contains { $0.name.text == "public" }
                if try literalConstant(v, owner: name, access: access) { continue }
                guard v.bindingSpecifier.text == "var", let t = b.typeAnnotation?.type,
                      let accessor = b.accessorBlock else { throw error(v, "expected a computed property") }
                let code = try getter(accessor)
                tree.functions.append(Function(name: n.identifier.text, offset: n.offset, parameters: [],
                                                result: spelling(t), body: code, owner: name,
                                                kind: isStatic ? .typeGetter : .getter,
                                                endOffset: accessor.rightBrace.endPositionBeforeTrailingTrivia.utf8Offset,
                                                isPublic: visible))
            } else { throw error(item, "unsupported enum declaration") }
        }
        let id = tree.append(.reference, at: decl.name.offset, text: name, children: cases)
        tree.enumerations.append(id)
        if decl.modifiers.contains(where: { $0.name.text == "public" }) { tree.publicNominals.insert(name) }
        if owner.isEmpty, tree.publicNominals.contains(name), inherited.isEmpty, cases.isEmpty {
            tree.recordNamespace(name, from: first)
        }
        if strings { tree.stringRawValues[id] = raw }
        if inherited.contains("CaseIterable") { tree.caseIterableEnums.insert(id) }
        if inherited.contains("Equatable") || inherited.contains("Hashable") { tree.equatableEnums.insert(id) }
    }

    mutating func members(_ block: MemberBlockSyntax, owner: String, fileDefault: Bool = false) throws -> [NodeID] {
        var fields: [NodeID] = []
        for member in block.members {
            let access = try restriction(member, fileDefault: fileDefault)
            let start = tree.functions.count
            defer { tree.restrict(access, from: start) }
            if let e = member.decl.as(EnumDeclSyntax.self) {
                try enumeration(e, owner: owner)
            } else if let fn = member.decl.as(FunctionDeclSyntax.self) {
                try function(fn, owner: owner)
            } else if let child = member.decl.as(StructDeclSyntax.self) {
                try structure(child, parent: owner)
            } else if try specialMember(member, owner: owner) {
                continue
            } else if let v = member.decl.as(VariableDeclSyntax.self) {
                if try literalConstant(v, owner: owner, access: access) { continue }
                let t = v.bindings.last?.typeAnnotation?.type
                let isStatic = v.modifiers.contains { $0.name.text == "static" }
                let visible = v.modifiers.contains { $0.name.text == "public" }
                let type: NodeID
                if let t { type = typeNode(t) }
                else if v.bindings.count == 1, let b = v.bindings.first, b.initializer != nil {
                    type = tree.append(.reference, at: b.pattern.offset)
                } else { throw error(v, "expected type") }
                for b in v.bindings {
                    guard let n = b.pattern.as(IdentifierPatternSyntax.self),
                          b.initializer == nil || v.bindings.count == 1 && b.accessorBlock == nil else {
                        throw error(b, "unsupported property")
                    }
                    if let accessor = b.accessorBlock {
                        let code = try getter(accessor)
                        tree.functions.append(Function(name: n.identifier.text, offset: n.offset, parameters: [],
                            result: tree.text(type), body: code, owner: owner, kind: isStatic ? .typeGetter : .getter,
                            endOffset: accessor.rightBrace.endPositionBeforeTrailingTrivia.utf8Offset, isPublic: visible))
                    } else {
                        guard !isStatic else { throw error(b, "expected a computed property") }
                        var parts = [type]
                        if let value = b.initializer?.value { parts.append(try expr(value)) }
                        let id = tree.append(v.bindingSpecifier.text == "let" ? .constant : .variable,
                                             at: n.offset, text: n.identifier.text, children: parts)
                        fields.append(id)
                        if visible { tree.publicFields.insert(id) }
                        if let access { tree.restrictions[n.offset] = access }
                    }
                }
            } else { throw error(member, "unsupported member") }
        }
        return fields
    }

    mutating func getter(_ accessor: AccessorBlockSyntax) throws -> NodeID {
        if case .getter(let statements) = accessor.accessors {
            return try block(statements, offset: accessor.leftBrace.offset)
        }
        guard case .accessors(let list) = accessor.accessors else { throw error(accessor, "expected getter") }
        var bodies: [NodeID] = []
        for item in list {
            guard bodies.count < 2, item.accessorSpecifier.text == (bodies.isEmpty ? "get" : "set"),
                  item.attributes.isEmpty, item.modifier == nil, item.parameters == nil,
                  item.effectSpecifiers == nil, let code = item.body else { throw error(item, "expected get or set") }
            bodies.append(try block(code))
        }
        guard let getter = bodies.first else { throw error(accessor, "expected getter") }
        return bodies.count == 1 ? getter : tree.append(.accessors, at: base + accessor.leftBrace.offset, children: bodies)
    }

    mutating func parameters(_ clause: FunctionParameterClauseSyntax, binary: Bool = false,
                             subscripted: Bool = false) throws -> [NodeID] {
        var params: [NodeID] = []
        for p in clause.parameters {
            let name = p.secondName ?? p.firstName
            guard name.text != "_", p.attributes.isEmpty, p.modifiers.isEmpty, p.ellipsis == nil else {
                throw error(p, "expected a named parameter")
            }
            var parts = [typeNode(p.type)]
            let implicit = binary || subscripted && p.secondName == nil
            let label = implicit ? "_" : p.firstName.text
            if label != "_" || p.defaultValue != nil {
                tree.needsValues = true
                parts.append(tree.append(.reference, at: p.firstName.offset, text: label))
                if let value = p.defaultValue { parts.append(try expr(value.value)) }
            }
            params.append(tree.append(.parameter, at: name.offset, text: name.text, children: parts))
        }
        return params
    }

    func throwing(_ signature: FunctionSignatureSyntax) throws -> Bool {
        guard let effects = signature.effectSpecifiers else { return false }
        guard effects.trimmedDescription == "throws" else {
            throw error(effects, "unsupported function effects")
        }
        return true
    }

    mutating func function(_ fn: FunctionDeclSyntax, owner: String, mainActorOffset: Int? = nil,
                           publicDefault: Bool = false, finalMethod: Bool = false) throws {
        guard let body = fn.body, fn.genericParameterClause == nil,
              fn.genericWhereClause == nil, mainActorOffset != nil || fn.attributes.isEmpty,
              finalMethod || fn.modifiers.allSatisfy({ ["public", "private", "fileprivate", "static", "mutating"].contains($0.name.text) }) else {
            throw error(fn, "expected a synchronous function definition")
        }
        if fn.signature.effectSpecifiers != nil { tree.needsValues = true }
        let binary = fn.name.tokenKind != .identifier(fn.name.text)
        let kind: Function.Kind
        if owner.isEmpty { kind = .free }
        else if finalMethod { kind = .finalMethod }
        else if fn.modifiers.contains(where: { $0.name.text == "static" }) { kind = .typeMethod }
        else if fn.modifiers.contains(where: { $0.name.text == "mutating" }) { kind = .mutatingMethod }
        else { kind = .method }
        let visible = publicDefault || fn.modifiers.contains { $0.name.text == "public" }
        let asynchronous = fn.signature.effectSpecifiers?.asyncSpecifier != nil
        if asynchronous {
            guard visible, kind == .method, mainActorOffset == nil,
                  fn.signature.effectSpecifiers?.throwsClause?.trimmedDescription == "throws" else {
                throw error(fn, "expected a public async throwing protocol method")
            }
        }
        let parameters = try parameters(fn.signature.parameterClause, binary: binary)
        let result = fn.signature.returnClause.map { spelling($0.type) } ?? "Void"
        if binary || result.contains("<") || result.hasSuffix("?") || result.contains(".") || result.first == "(" { tree.needsValues = true }
        let code = try block(body)
        tree.functions.append(Function(name: fn.name.text, offset: fn.name.offset,
            parameters: parameters, result: result, body: code, owner: owner, kind: kind,
            endOffset: body.rightBrace.endPositionBeforeTrailingTrivia.utf8Offset,
            isPublic: visible, isThrowing: try asynchronous || throwing(fn.signature),
            isAsync: asynchronous, mainActorOffset: mainActorOffset))
    }

    mutating func block(_ block: CodeBlockSyntax) throws -> NodeID {
        try self.block(block.statements, offset: block.offset)
    }

    mutating func block(_ statements: CodeBlockItemListSyntax, offset: Int) throws -> NodeID {
        blockDepth += 1
        defer { blockDepth -= 1 }
        guard blockDepth <= 32 else { throw error(statements, "excessive block nesting") }
        var items: [NodeID] = []
        for item in statements {
            if let declaration = item.item.as(FunctionDeclSyntax.self) {
                tree.needsValues = true
                try function(declaration, owner: "")
                let fn = tree.functions.removeLast()
                guard !fn.isThrowing else { throw error(declaration, "throwing local functions are unsupported") }
                let result = tree.append(.reference, at: fn.offset, text: fn.result)
                items.append(tree.append(.localFunction, at: fn.offset, text: fn.name,
                                         children: fn.parameters + [result, fn.body]))
            } else if let binding = item.item.as(VariableDeclSyntax.self) {
                guard binding.attributes.isEmpty, binding.modifiers.isEmpty else { throw error(binding, "unsupported binding") }
                for b in binding.bindings {
                    if let tuple = b.pattern.as(TuplePatternSyntax.self), let value = b.initializer?.value {
                        tree.needsValues = true
                        var parts: [NodeID] = []
                        for part in tuple.elements {
                            parts.append(tree.append(.reference, at: base + part.pattern.offset,
                                                     text: part.pattern.trimmedDescription))
                        }
                        parts.append(try expr(value))
                        items.append(tree.append(.destructure, at: base + tuple.offset, children: parts))
                        continue
                    }
                    guard let name = b.pattern.as(IdentifierPatternSyntax.self), b.accessorBlock == nil else {
                        throw error(binding, "expected an initialized binding")
                    }
                    let type: NodeID
                    if let t = b.typeAnnotation?.type { type = typeNode(t) }
                    else { type = tree.append(.reference, at: base + name.offset) }
                    guard let value = b.initializer?.value else {
                        tree.needsValues = true
                        if binding.bindingSpecifier.text == "var" {
                            guard tree.text(type).hasSuffix("?") else { throw error(b, "expected an initializer") }
                            let empty = tree.append(.reference, at: base + name.offset, text: "nil")
                            items.append(tree.append(.variable, at: base + name.offset, text: name.identifier.text,
                                                     children: [type, empty]))
                        } else {
                            items.append(tree.append(.uninitialized, at: base + name.offset, text: name.identifier.text,
                                                     children: [type]))
                        }
                        continue
                    }
                    let rhs = try expr(value)
                    items.append(tree.append(binding.bindingSpecifier.text == "let" ? .constant : .variable,
                                             at: base + name.offset, text: name.identifier.text, children: [type, rhs]))
                }
            } else if let b = item.item.as(BreakStmtSyntax.self) {
                guard b.label == nil else { throw error(b, "unsupported loop label") }
                tree.needsValues = true
                items.append(tree.append(.breakStmt, at: base + b.offset))
            } else if let c = item.item.as(ContinueStmtSyntax.self) {
                guard c.label == nil else { throw error(c, "unsupported loop label") }
                tree.needsValues = true
                items.append(tree.append(.continueStmt, at: base + c.offset))
            } else if let g = item.item.as(GuardStmtSyntax.self) {
                tree.needsValues = true
                var parts: [NodeID] = []
                for condition in g.conditions {
                    guard parts.count < 16 else { throw error(g, "too many guard conditions") }
                    parts.append(try conditionElement(condition))
                }
                parts.append(try block(g.body))
                items.append(tree.append(.guardStmt, at: base + g.offset, children: parts))
            } else if let statement = item.item.as(ThrowStmtSyntax.self) {
                tree.needsValues = true
                let value = try expr(statement.expression)
                items.append(tree.append(.throwStmt, at: base + statement.offset, children: [value]))
            } else if let r = item.item.as(ReturnStmtSyntax.self) {
                var values: [NodeID] = []
                if let e = r.expression { values.append(try expr(e)) }
                items.append(tree.append(.exit, at: base + r.offset, children: values))
            } else if let loop = item.item.as(ForStmtSyntax.self) {
                tree.needsValues = true
                let tuple = loop.pattern.as(TuplePatternSyntax.self)
                guard loop.pattern.is(IdentifierPatternSyntax.self) || loop.pattern.is(WildcardPatternSyntax.self) || tuple != nil,
                      loop.typeAnnotation == nil,
                      loop.tryKeyword == nil, loop.awaitKeyword == nil, loop.caseKeyword == nil else {
                    throw error(loop, "expected a range loop")
                }
                let sequence = try expr(loop.sequence)
                let predicate = try loop.whereClause.map { try expr($0.condition) }
                let body = try self.block(loop.body)
                let parts = [sequence, tree.filteredLoop(body, predicate: predicate, at: base + (loop.whereClause?.offset ?? 0))]
                if let tuple {
                    guard tuple.elements.count >= 2 else { throw error(tuple, "expected tuple pattern") }
                    var pattern: [NodeID] = []
                    for part in tuple.elements {
                        guard part.label == nil, part.pattern.is(IdentifierPatternSyntax.self) || part.pattern.is(WildcardPatternSyntax.self) else {
                            throw error(part, "expected a name or wildcard")
                        }
                        pattern.append(tree.append(.reference, at: base + part.pattern.offset, text: part.pattern.trimmedDescription))
                    }
                    items.append(tree.append(.tupleLoop, at: base + loop.offset, children: pattern + parts))
                    continue
                }
                items.append(tree.append(.forRange, at: base + loop.offset, text: loop.pattern.trimmedDescription,
                                         children: parts))
            } else if let w = item.item.as(WhileStmtSyntax.self) {
                let parts = try [condition(w.conditions), self.block(w.body)]
                items.append(tree.append(.loop, at: base + w.offset, children: parts))
            } else if let e = item.item.as(ExpressionStmtSyntax.self)?.expression ?? item.item.as(ExprSyntax.self) {
                items.append(try expr(e))
            } else {
                throw error(item, "unsupported statement")
            }
        }
        return tree.append(.block, at: base + offset, children: items)
    }

    /// SwiftSyntax can put the binding outside or inside the case call.
    /// Accept only a single identifier or wildcard in either position.
    mutating func casePattern(_ pattern: PatternSyntax) throws -> NodeID {
        if let tuple = pattern.as(TuplePatternSyntax.self) {
            var items: [NodeID] = []
            for part in tuple.elements {
                guard part.label == nil, let value = part.pattern.as(ExpressionPatternSyntax.self) else {
                    throw error(part, "expected an unlabeled literal pattern")
                }
                items.append(try expr(value.expression))
            }
            return tree.append(.tuple, at: base + tuple.offset, children: items)
        }
        var parts = Array(pattern.tokens(viewMode: .sourceAccurate))[...]
        let outer = parts.first?.text == "let"
        if outer { parts = parts.dropFirst() }
        guard parts.first?.text == "." else {
            guard !outer, let value = pattern.as(ExpressionPatternSyntax.self) else {
                throw error(pattern, "unsupported case pattern")
            }
            return try expr(value.expression)
        }
        parts = parts.dropFirst()
        guard let tag = parts.popFirst(), case .identifier = tag.tokenKind else { throw error(pattern, "expected a case name") }
        if parts.isEmpty && !outer { return tree.append(.member, at: base + tag.offset, text: tag.text) }
        guard parts.popFirst()?.text == "(" else { throw error(pattern, "expected a case binding") }
        var label: String?
        if parts.dropFirst().first?.text == ":", let token = parts.popFirst() {
            if token.text != "_" { label = token.text }
            parts = parts.dropFirst()
        }
        if !outer && parts.first?.text != "_", parts.popFirst()?.text != "let" { throw error(pattern, "expected let") }
        guard parts.count == 2, let name = parts.first, parts.last?.text == ")" else {
            throw error(pattern, "expected one associated value")
        }
        if name.text != "_" {
            guard case .identifier = name.tokenKind else { throw error(name, "expected a binding") }
        }
        let variable = tree.append(.reference, at: base + name.offset, text: name.text)
        let node = tree.append(.casePattern, at: base + tag.offset, text: tag.text, children: [variable])
        if let label { tree.associatedLabels[node] = label }
        return node
    }

    mutating func conditionElement(_ item: ConditionElementSyntax) throws -> NodeID {
        if let match = item.condition.as(MatchingPatternConditionSyntax.self) {
            tree.needsValues = true
            guard match.typeAnnotation == nil else { throw error(match, "unexpected pattern type") }
            let pattern = try casePattern(match.pattern)
            let value = try expr(match.initializer.value)
            return tree.append(.caseBinding, at: base + match.offset, children: [pattern, value])
        }
        if let expression = item.condition.as(ExprSyntax.self) { return try expr(expression) }
        guard let binding = item.condition.as(OptionalBindingConditionSyntax.self),
              binding.bindingSpecifier.text == "let", binding.typeAnnotation == nil,
              let name = binding.pattern.as(IdentifierPatternSyntax.self) else {
            throw error(item, "expected Boolean condition or let binding")
        }
        tree.needsValues = true
        let rhs: NodeID
        if let value = binding.initializer?.value { rhs = try expr(value) }
        else { rhs = tree.append(.reference, at: base + name.offset, text: name.identifier.text) }
        return tree.append(.optionalBinding, at: base + name.offset, text: name.identifier.text, children: [rhs])
    }

    mutating func condition(_ conditions: ConditionElementListSyntax) throws -> NodeID {
        if conditions.contains(where: { $0.condition.is(OptionalBindingConditionSyntax.self) || $0.condition.is(MatchingPatternConditionSyntax.self) }) {
            guard conditions.count <= 16 else { throw error(conditions, "too many conditions") }
            var parts: [NodeID] = []
            for item in conditions { parts.append(try conditionElement(item)) }
            return tree.append(.conditions, at: base + conditions.offset, children: parts)
        }
        guard conditions.count <= 16, let first = conditions.first, let lhs = first.condition.as(ExprSyntax.self) else {
            throw error(conditions, "expected Boolean conditions")
        }
        var result = try expr(lhs)
        var comma = first.trailingComma
        for part in conditions.dropFirst() {
            guard let e = part.condition.as(ExprSyntax.self), let separator = comma else {
                throw error(part, "expected a Boolean condition")
            }
            let rhs = try expr(e)
            result = tree.append(.binary, at: base + separator.offset, text: "&&", children: [result, rhs])
            comma = part.trailingComma
        }
        return result
    }

    mutating func arguments(_ args: LabeledExprListSyntax) throws -> [NodeID] {
        var result: [NodeID] = []
        for arg in args {
            let value = try expr(arg.expression)
            if let label = arg.label {
                tree.needsValues = true
                result.append(tree.append(.argument, at: base + label.offset, text: label.text, children: [value]))
            } else { result.append(value) }
        }
        return result
    }

    mutating func selection(_ e: ExprSyntax) throws -> NodeID? {
        if let s = e.as(SwitchExprSyntax.self) {
            tree.needsValues = true
            let subject = try expr(s.subject)
            var arms: [(Int, [NodeID], NodeID)] = []
            for element in s.cases {
                guard let arm = element.as(SwitchCaseSyntax.self), !arm.statements.isEmpty,
                      arms.last?.1.isEmpty != true, let item = arm.statements.first?.item else {
                    throw error(element, "expected a nonempty switch case")
                }
                var patterns: [NodeID] = []
                if let label = arm.label.as(SwitchCaseLabelSyntax.self) {
                    for entry in label.caseItems {
                        guard patterns.count < 64 else { throw error(arm, "unsupported switch pattern") }
                        let key = try casePattern(entry.pattern)
                        if let clause = entry.whereClause {
                            let predicate = try expr(clause.condition)
                            patterns.append(tree.append(.guardedPattern, at: base + clause.offset, children: [key, predicate]))
                        } else { patterns.append(key) }
                    }
                } else if !arm.label.is(SwitchDefaultLabelSyntax.self) {
                    throw error(arm, "unsupported switch case")
                }
                let statement: NodeID
                if arm.statements.count > 1 || item.is(VariableDeclSyntax.self) || item.is(ExpressionStmtSyntax.self) ||
                    item.is(FunctionDeclSyntax.self) || item.is(WhileStmtSyntax.self) || item.is(GuardStmtSyntax.self) || item.is(ForStmtSyntax.self) {
                    statement = try block(arm.statements, offset: arm.statements.offset)
                } else if let exit = item.as(ReturnStmtSyntax.self) {
                    let values = try exit.expression.map { [try expr($0)] } ?? []
                    statement = tree.append(.exit, at: base + exit.offset, children: values)
                } else if let stop = item.as(BreakStmtSyntax.self), stop.label == nil {
                    statement = tree.append(.breakStmt, at: base + stop.offset)
                } else if let skip = item.as(ContinueStmtSyntax.self), skip.label == nil {
                    statement = tree.append(.continueStmt, at: base + skip.offset)
                } else if let value = item.as(ExprSyntax.self) { statement = try expr(value) }
                else { throw error(arm, "unsupported switch body") }
                arms.append((base + arm.offset, patterns, statement))
            }
            return tree.switchNode(at: base + e.offset, subject: subject, arms: arms)
        }
        return nil
    }

    func transformClosure(_ call: FunctionCallExprSyntax) -> ClosureExprSyntax? {
        guard call.additionalTrailingClosures.isEmpty else { return nil }
        let method: String
        if let member = call.calledExpression.as(MemberAccessExprSyntax.self), member.declName.argumentNames == nil {
            method = member.declName.baseName.text
        } else if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self), call.leftParen == nil {
            method = ref.baseName.text
        } else { return nil }
        guard ["map", "flatMap", "compactMap", "filter", "allSatisfy", "contains", "first", "firstIndex", "lastIndex", "prefix", "drop", "max", "mapValues", "compactMapValues"].contains(method) else { return nil }
        if call.leftParen == nil { return call.trailingClosure }
        let label: String? = switch method {
        case "max": "by"
        case "prefix", "drop": "while"
        case "contains", "first", "firstIndex", "lastIndex": "where"
        default: nil
        }
        guard call.trailingClosure == nil, call.arguments.count == 1, let argument = call.arguments.first,
              argument.label?.text == label else { return nil }
        return argument.expression.as(ClosureExprSyntax.self)
    }

    mutating func application(_ e: ExprSyntax) throws -> NodeID? {
        if let c = e.as(FunctionCallExprSyntax.self), let paren = c.leftParen,
           let member = c.calledExpression.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "reduce",
           let closure = c.trailingClosure, closure.signature == nil, c.additionalTrailingClosures.isEmpty,
           c.arguments.count == 1, let seed = c.arguments.first, seed.label == nil,
           closure.statements.count == 1, let body = closure.statements.first?.item.as(ExprSyntax.self) {
            let parts = try [postfix(c.calledExpression), expr(seed.expression), expr(body)]
            tree.needsValues = true
            return tree.append(.transform, at: base + paren.offset, text: "$0", children: parts)
        }
        if let c = e.as(FunctionCallExprSyntax.self), let closure = transformClosure(c) {
            let name: String
            if let signature = closure.signature {
                guard signature.capture == nil, signature.attributes.isEmpty, signature.effectSpecifiers == nil,
                      let parameters = signature.parameterClause?.as(ClosureShorthandParameterListSyntax.self),
                      parameters.count == 1, let parameter = parameters.first else { return nil }
                name = parameter.name.text
            } else { name = "$0" }
            let callee = try postfix(c.calledExpression)
            let value: NodeID
            if let result = closure.signature?.returnClause {
                let type = typeNode(result.type)
                let code = try block(closure.statements, offset: closure.statements.offset)
                value = tree.append(.typedClosure, at: base + result.type.offset, children: [type, code])
            } else {
                guard closure.statements.count == 1, let body = closure.statements.first?.item.as(ExprSyntax.self) else {
                    throw error(closure, "expected an expression")
                }
                value = try expr(body)
            }
            let parts = [callee, value]
            tree.needsValues = true
            return tree.append(.transform, at: base + (c.leftParen ?? closure.leftBrace).offset, text: name, children: parts)
        }
        if let c = e.as(FunctionCallExprSyntax.self), c.trailingClosure == nil,
           c.additionalTrailingClosures.isEmpty, let paren = c.leftParen {
            if let member = c.calledExpression.as(MemberAccessExprSyntax.self), member.declName.argumentNames == nil,
               c.arguments.count == 1, let argument = c.arguments.first, argument.trailingComma == nil,
               let path = argument.expression.as(KeyPathExprSyntax.self), path.root == nil {
                let method = member.declName.baseName.text
                let transform = (["contains", "first", "firstIndex", "lastIndex"].contains(method) && argument.label?.text == "where") ||
                      (method == "prefix" && argument.label?.text == "while") ||
                      (["map", "flatMap", "compactMap", "mapValues", "compactMapValues", "filter", "allSatisfy"].contains(method) && argument.label == nil)
                guard (1...62).contains(path.components.count) else { throw error(path, "unsupported key path transform") }
                let callee = try postfix(c.calledExpression)
                var body = tree.append(.reference, at: base + path.backslash.offset, text: "$0")
                for component in path.components {
                    guard case .property(let field) = component.component, field.genericArgumentClause == nil,
                          field.declName.argumentNames == nil else { throw error(component, "expected a property") }
                    let name = field.declName.baseName
                    if name.text == "self" {
                        guard path.components.count == 1 else { throw error(path, "expected a standalone identity key path") }
                    } else {
                        body = tree.append(.member, at: base + name.offset, text: name.text, children: [body])
                    }
                }
                tree.needsValues = true
                if transform {
                    return tree.append(.transform, at: base + paren.offset, text: "$0", children: [callee, body])
                }
                var input = tree.append(.keyPath, at: base + path.backslash.offset, children: [body])
                if let label = argument.label {
                    input = tree.append(.argument, at: base + label.offset, text: label.text, children: [input])
                }
                return tree.append(.invoke, at: base + paren.offset, children: [callee, input])
            }
            let args = try arguments(c.arguments)
            if let ref = c.calledExpression.as(DeclReferenceExprSyntax.self), ref.argumentNames == nil {
                let name = ref.baseName.text
                if ["SIMD2", "SIMD3", "SIMD4"].contains(name) || name.hasPrefix("Int") || name.hasPrefix("UInt") {
                    tree.needsValues = true
                }
                return tree.append(.call, at: base + e.offset, text: ref.baseName.text, children: args)
            }
            tree.needsValues = true
            if let generic = c.calledExpression.as(GenericSpecializationExprSyntax.self) {
                return tree.append(.call, at: base + e.offset, text: spelling(generic), children: args)
            }
            let callee = try postfix(c.calledExpression)
            return tree.append(.invoke, at: base + paren.offset, children: [callee] + args)
        }
        if let s = e.as(SubscriptCallExprSyntax.self) {
            tree.needsValues = true
            let parts = try [postfix(s.calledExpression)] + arguments(s.arguments)
            return tree.append(.subscriptCall, at: base + s.leftSquare.offset, children: parts)
        }
        if let m = e.as(MemberAccessExprSyntax.self) {
            tree.needsValues = true
            var parts: [NodeID] = []
            if let parent = m.base { parts.append(try postfix(parent)) }
            let member = tree.append(.member, at: base + m.declName.offset, text: m.declName.baseName.text, children: parts)
            if let names = m.declName.argumentNames {
                guard names.arguments.count == 1, let label = names.arguments.first else {
                    throw error(names, "expected a single argument label")
                }
                return tree.append(.functionReference, at: base + names.offset, text: label.name.text, children: [member])
            }
            return member
        }
        return nil
    }

    mutating func additional(_ e: ExprSyntax) throws -> NodeID? {
        if let tuple = e.as(TupleExprSyntax.self), tuple.elements.count > 1 {
            tree.needsValues = true
            let values = try arguments(tuple.elements)
            return tree.append(.tuple, at: base + tuple.offset, children: values)
        }
        if let d = e.as(DictionaryExprSyntax.self) {
            tree.needsValues = true
            var elements: [NodeID] = []
            if case .elements(let entries) = d.content {
                for entry in entries {
                    elements.append(try expr(entry.key))
                    elements.append(try expr(entry.value))
                }
            }
            return tree.append(.dictionary, at: base + e.offset, children: elements)
        }
        if let a = e.as(ArrayExprSyntax.self) {
            tree.needsValues = true
            var elements: [NodeID] = []
            for item in a.elements { elements.append(try expr(item.expression)) }
            return tree.append(.array, at: base + e.offset, children: elements)
        }
        if let t = e.as(TernaryExprSyntax.self) {
            tree.needsValues = true
            let parts = try [expr(t.condition), expr(t.thenExpression), expr(t.elseExpression)]
            return tree.append(.conditional, at: base + t.questionMark.offset, children: parts)
        }
        if let chain = e.as(OptionalChainingExprSyntax.self) {
            tree.needsValues = true
            let input = try postfix(chain.expression)
            let offset = base + chain.questionMark.offset
            chains.append((input, offset))
            return tree.append(.chainInput, at: offset)
        }
        if let u = e.as(ForceUnwrapExprSyntax.self) {
            tree.needsValues = true
            let child = try postfix(u.expression)
            return tree.append(.unwrap, at: base + u.exclamationMark.offset, children: [child])
        }
        if e.is(NilLiteralExprSyntax.self) {
            tree.needsValues = true
            return tree.append(.reference, at: base + e.offset, text: "nil")
        }
        return nil
    }

    mutating func expr(_ input: ExprSyntax) throws -> NodeID {
        let mark = chains.count
        let suffix = try postfix(input)
        guard chains.count > mark else { return suffix }
        defer { chains.removeLast(chains.count - mark) }
        guard tree[suffix].kind != .chainInput else { throw error(input, "expected a member or subscript") }
        return tree.finishChains(chains[mark...], suffix: suffix)
    }

    /// Recurse through a receiver without ending its optional chain.
    mutating func postfix(_ input: ExprSyntax) throws -> NodeID {
        // Bound flat chains before SwiftSyntax builds a deep left spine.
        // Fold on demand to avoid rewriting the entire source file.
        let parentBase = base
        defer { base = parentBase }
        let e: ExprSyntax
        if let sequence = input.as(SequenceExprSyntax.self) {
            guard sequence.elements.count <= 127 else {
                throw tree.file.error(base + input.position.utf8Offset,
                                      "expression exceeds 64 terms. Split it into typed local bindings")
            }
            let file = tree.file
            e = try operators.foldSingle(sequence) { error in
                throw file.error(parentBase + error.asDiagnostic.position.utf8Offset, error.asDiagnostic.message)
            }
            // foldSingle returns a detached tree. Its child positions start
            // at the expression, including leading trivia, even in nested calls.
            base += input.position.utf8Offset - e.position.utf8Offset
        } else {
            e = input
        }
        // A flat token sequence can become a deep tree after precedence folding.
        guard expressionDepth + 2 * (blockDepth - 1) < 64 else {
            // Skipping trivia asks SwiftSyntax for the first token recursively,
            // which can itself exhaust a worker thread's stack on this path.
            throw tree.file.error(base + e.position.utf8Offset,
                                  "expression exceeds 64 levels. Split it into typed local bindings")
        }
        expressionDepth += 1
        defer { expressionDepth -= 1 }
        if let attempt = e.as(TryExprSyntax.self), attempt.questionOrExclamationMark?.text != "!" {
            tree.needsValues = true
            if attempt.questionOrExclamationMark == nil, let awaited = attempt.expression.as(AwaitExprSyntax.self) {
                let call = try expr(awaited.expression)
                return tree.append(.tryExpr, at: base + e.offset, text: "await", children: [call])
            }
            let value = try expr(attempt.expression)
            return tree.append(.tryExpr, at: base + e.offset, text: attempt.questionOrExclamationMark?.text ?? "", children: [value])
        }
        if let i = e.as(IfExprSyntax.self) {
            var parts = try [condition(i.conditions), block(i.body)]
            if let other = i.elseBody {
                if let b = other.as(CodeBlockSyntax.self) { parts.append(try block(b)) }
                else if let nested = other.as(IfExprSyntax.self) {
                    let node = try expr(ExprSyntax(nested))
                    parts.append(tree.append(.block, at: base + nested.offset, children: [node]))
                } else { throw error(other, "expected else block or if") }
            }
            return tree.append(.branch, at: base + e.offset, children: parts)
        }
        if let i = e.as(InfixOperatorExprSyntax.self) {
            let parts = try [expr(i.leftOperand), expr(i.rightOperand)]
            let op = i.operator.trimmedDescription
            let compound = ["+=", "-=", "*=", "/=", "%=", "&+=", "&-=", "&*=", "&=", "|=", "^=", "<<=", ">>="].contains(op)
            if compound || ["??", "..<", "...", "&", "|", "^", "<<", ">>"].contains(op) { tree.needsValues = true }
            return tree.append(op == "=" || compound ? .assign : .binary, at: base + i.operator.offset, text: op, children: parts)
        }
        if let p = e.as(PostfixOperatorExprSyntax.self), p.operator.text == "..." {
            tree.needsValues = true
            let value = try expr(p.expression)
            return tree.append(.partialRange, at: base + p.operator.offset, text: "from", children: [value])
        }
        if let p = e.as(PrefixOperatorExprSyntax.self) {
            if p.operator.text == "..." || p.operator.text == "..<" {
                tree.needsValues = true
                let value = try expr(p.expression)
                return tree.append(.partialRange, at: base + e.offset,
                                   text: p.operator.text == "..." ? "through" : "before", children: [value])
            }
            if p.operator.text == "~" { tree.needsValues = true }
            let value = try expr(p.expression)
            return tree.append(.prefix, at: base + e.offset, text: p.operator.text, children: [value])
        }
        if let applicationID = try application(e) { return applicationID }
        if let additionalID = try additional(e) { return additionalID }
        if let selected = try selection(e) { return selected }
        if let t = e.as(TupleExprSyntax.self), t.elements.count == 1,
           let element = t.elements.first, element.label == nil {
            return try expr(element.expression)
        }
        if let ref = e.as(DeclReferenceExprSyntax.self), ref.argumentNames == nil {
            return tree.append(.reference, at: base + e.offset, text: ref.baseName.text)
        }
        if let literal = e.as(StringLiteralExprSyntax.self) {
            tree.needsValues = true
            if literal.openingPounds != nil || literal.openingQuote.text == "\"\"\"" {
                var holes: [(range: Range<Int>, value: NodeID)] = []
                for segment in literal.segments {
                    if segment.is(StringSegmentSyntax.self) { continue }
                    guard let hole = segment.as(ExpressionSegmentSyntax.self),
                          hole.expressions.count == 1, let argument = hole.expressions.first, argument.label == nil,
                          argument.trailingComma == nil, holes.count < 256 else {
                        throw error(segment, "expected one interpolation expression")
                    }
                    let start = base + hole.backslash.offset
                    let end = base + hole.rightParen.endPositionBeforeTrailingTrivia.utf8Offset
                    holes.append((start..<end, try expr(argument.expression)))
                }
                let end = base + literal.endPositionBeforeTrailingTrivia.utf8Offset
                return try tree.appendDelimitedString(in: (base + literal.offset)..<end,
                    pounds: literal.openingPounds?.text.utf8.count ?? 0,
                    multiline: literal.openingQuote.text == "\"\"\"", holes: holes)
            }
            if literal.segments.contains(where: { $0.is(ExpressionSegmentSyntax.self) }) {
                var parts: [NodeID] = []
                for segment in literal.segments {
                    if let text = segment.as(StringSegmentSyntax.self) {
                        if !text.content.text.isEmpty {
                            parts.append(tree.append(.string, at: base + text.offset, text: "\"" + text.content.text + "\""))
                        }
                    } else if let hole = segment.as(ExpressionSegmentSyntax.self),
                              hole.expressions.count == 1, let argument = hole.expressions.first, argument.label == nil,
                              argument.trailingComma == nil, parts.count < 256 {
                        let value = try expr(argument.expression)
                        parts.append(tree.append(.argument, at: base + hole.offset, children: [value]))
                    } else { throw error(segment, "expected one interpolation expression") }
                }
                return tree.append(.interpolation, at: base + e.offset, children: parts)
            }
            return tree.append(.string, at: base + e.offset, text: literal.trimmedDescription)
        }
        if let i = e.as(IntegerLiteralExprSyntax.self) {
            return tree.append(.integer, at: base + e.offset, text: i.literal.text)
        }
        if let f = e.as(FloatLiteralExprSyntax.self) {
            return tree.append(.floating, at: base + e.offset, text: f.literal.text)
        }
        if let b = e.as(BooleanLiteralExprSyntax.self) {
            return tree.append(.boolean, at: base + e.offset, text: b.literal.text)
        }
        throw error(e, "unsupported expression")
    }
}

import FTLS
import SwiftParser
import SwiftSyntax

/// Physical source statistics are independent of build mode, macro expansion
/// and target. An appearance in this table alone never implies a failure.
public struct SourceCounts: Codable, Equatable {
    public private(set) var lines = 0
    public private(set) var functions = 0
    public private(set) var imports: [String: Int] = [:]
    public private(set) var features: [String: Int] = [:]
    public private(set) var syntaxErrors = false

    mutating func merge(_ other: SourceCounts) {
        lines += other.lines
        functions += other.functions
        imports.merge(other.imports, uniquingKeysWith: +)
        features.merge(other.features, uniquingKeysWith: +)
        syntaxErrors = syntaxErrors || other.syntaxErrors
    }

    init() {}

    public init(source: String) {
        self.init(source: source, file: Parser.parse(source: source))
    }

    fileprivate init(source: String, file: SourceFileSyntax) {
        lines = source.utf8.count(where: { $0 == 10 })
        if !source.isEmpty && source.utf8.last != 10 { lines += 1 }
        syntaxErrors = file.hasError
        var nodes = [Syntax(file)]
        while let node = nodes.popLast() {
            nodes.append(contentsOf: node.children(viewMode: .sourceAccurate).filter { !$0.is(TokenSyntax.self) })
            let key: String
            switch node.kind {
            case .importDecl:
                let path = node.cast(ImportDeclSyntax.self).path.trimmedDescription
                imports[path, default: 0] += 1
                continue
            case .functionDecl:
                functions += 1
                let fn = node.cast(FunctionDeclSyntax.self)
                if fn.signature.effectSpecifiers?.asyncSpecifier != nil { features["async function", default: 0] += 1 }
                if fn.signature.effectSpecifiers?.throwsClause != nil { features["throwing function", default: 0] += 1 }
                continue
            case .attribute: key = "@" + node.cast(AttributeSyntax.self).attributeName.trimmedDescription
            case .actorDecl: key = "actor"
            case .classDecl: key = "class"
            case .protocolDecl: key = "protocol"
            case .associatedTypeDecl: key = "associated type"
            case .structDecl: key = "struct"
            case .enumDecl: key = "enum"
            case .enumCaseParameterClause: key = "enum payload"
            case .extensionDecl: key = "extension"
            case .inheritanceClause: key = "inheritance or conformance"
            case .genericParameterClause: key = "generic declaration"
            case .genericWhereClause: key = "generic where clause"
            case .genericArgumentClause: key = "generic arguments"
            case .functionCallExpr:
                // Measure immediate argument syntax independently of the
                // receiver type. Only compilation can resolve the overload.
                let call = node.cast(FunctionCallExprSyntax.self)
                guard let member = call.calledExpression.as(MemberAccessExprSyntax.self) else { continue }
                let method = member.declName.baseName.text
                guard ["map", "compactMap", "flatMap", "filter", "contains", "allSatisfy"].contains(method),
                      call.additionalTrailingClosures.isEmpty else { continue }
                if call.trailingClosure != nil, call.arguments.isEmpty {
                    key = method + " trailing closure"
                } else if call.trailingClosure == nil, call.arguments.count == 1,
                          let argument = call.arguments.first {
                    if argument.expression.is(KeyPathExprSyntax.self) { key = method + " key path" }
                    else if argument.expression.is(ClosureExprSyntax.self) { key = method + " closure argument" }
                    else { continue }
                } else { continue }
            case .closureExpr: key = "closure"
            case .functionType: key = "function type"
            case .initializerDecl: key = "initializer"
            case .deinitializerDecl: key = "deinitializer"
            case .ifConfigDecl: key = "conditional compilation"
            case .someOrAnyType:
                key = node.cast(SomeOrAnyTypeSyntax.self).someOrAnySpecifier.text == "some" ? "opaque type" : "existential"
            case .stringLiteralExpr: key = "string literal"
            case .expressionSegment: key = "string interpolation"
            case .keyPathExpr: key = "key path"
            case .arrayExpr: key = "array literal"
            case .dictionaryExpr: key = "dictionary literal"
            case .arrayType: key = "array type"
            case .dictionaryType: key = "dictionary type"
            case .optionalType: key = "optional type"
            case .optionalBindingCondition: key = "optional binding"
            case .optionalChainingExpr: key = "optional chaining"
            case .subscriptCallExpr: key = "subscript"
            case .awaitExpr: key = "await"
            case .tryExpr: key = "try"
            case .throwStmt: key = "throw"
            case .doStmt: key = "do"
            case .deferStmt: key = "defer"
            case .macroExpansionExpr, .macroExpansionDecl: key = "macro expansion"
            case .forStmt: key = "for"
            case .switchExpr: key = "switch"
            default: continue
            }
            features[key, default: 0] += 1
        }
    }
}

public struct Probe: Codable {
    public let emittedBytes: Int?
    public let diagnostic: CompilerDiagnostic?

    init(_ files: [SourceFile], compiler: Compiler, target: Target) throws {
        do {
            let product = try compiler.compile(sources: files, to: target)
            emittedBytes = product.bytes.count
            diagnostic = nil
        } catch let failure as CompilerDiagnostic {
            diagnostic = failure
            emittedBytes = nil
        }
    }
}

public struct ModuleInventory: Codable {
    public struct File: Codable {
        public let path: String
        public let counts: SourceCounts
        public let standalone: Probe
        public let declarations: [DeclarationProbe]?
    }

    public let module: String
    public let files: [File]
    public let counts: SourceCounts
    public let combined: Probe
    public let firstErrors: [String: Int]

    /// Each isolated probe contributes at most one diagnostic. A nested
    /// declaration can overlap its enclosing type, so these are counts of
    /// failed probes, never counts of distinct unsupported source lines.
    public var declarationErrors: [String: Int] {
        var counts: [String: Int] = [:]
        for file in files {
            for probe in file.declarations ?? [] {
                if let error = probe.diagnostic { counts[error.message, default: 0] += 1 }
            }
        }
        return counts
    }

    public init(module: String, sources: [SourceFile], target: Target, declarations: Bool = false,
                configuration: FTLS.Configuration = .init(typeChecking: .fast)) throws {
        let compiler = Compiler(configuration: configuration)
        self.module = module
        var totals = SourceCounts()
        var problems: [String: Int] = [:]
        files = try sources.map { input in
            let tree = Parser.parse(source: input.source)
            let counts = SourceCounts(source: input.source, file: tree)
            let members: [DeclarationProbe]?
            if declarations, case .arm64(let platform) = target {
                members = try DeclarationProbe.scan(input, tree: tree, platform: platform, options: configuration)
            } else { members = nil }
            let probe = try Probe([input], compiler: compiler, target: target)
            totals.merge(counts)
            if let failure = probe.diagnostic { problems[failure.message, default: 0] += 1 }
            return File(path: input.name, counts: counts, standalone: probe, declarations: members)
        }
        counts = totals
        firstErrors = problems
        combined = try Probe(sources, compiler: compiler, target: target)
    }
}

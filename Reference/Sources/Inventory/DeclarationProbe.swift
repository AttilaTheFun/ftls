import FTLS
import SwiftSyntax

/// A search for small app boundaries. Each probe discards the enclosing
/// scope and other declarations. Success means only that this particular
/// extraction produced a callable native symbol.
public struct DeclarationProbe: Codable {
    public let name: String
    public let kind: String
    public let firstLine: Int
    public let lastLine: Int
    public let exports: [String]
    public let diagnostic: CompilerDiagnostic?

    static func scan(_ input: SourceFile, tree: SourceFileSyntax, platform: ARM64Platform) throws -> [Self] {
        let positions = SourceLocationConverter(fileName: input.name, tree: tree)
        let bytes = Array(input.source.utf8)
        let options = FTLS.Configuration(typeChecking: .fast)
        let functions = Compiler(configuration: options, module: NativeModule("Probe", runtime: true))
        let enums = Compiler(configuration: options, module: NativeModule("Probe", runtime: true, enumBodies: true))
        let views = Compiler.staticViews(module: "Probe", platform: platform, configuration: options)
        var results: [Self] = []
        var stack = [Syntax(tree)]
        while let node = stack.popLast() {
            for child in node.children(viewMode: .sourceAccurate).reversed() where !child.is(TokenSyntax.self) {
                stack.append(child)
            }

            let name: String, kind: String, prefix: String, compiler: Compiler
            let start: AbsolutePosition
            if let fn = node.as(FunctionDeclSyntax.self), fn.body != nil, fn.attributes.isEmpty {
                name = fn.name.text
                kind = "function"
                start = fn.funcKeyword.positionAfterSkippingLeadingTrivia
                prefix = "public "
                compiler = functions
            } else if let view = node.as(StructDeclSyntax.self),
                      view.inheritanceClause?.inheritedTypes.contains(where: { $0.type.trimmedDescription == "View" }) == true {
                name = view.name.text
                kind = "view"
                start = view.positionAfterSkippingLeadingTrivia
                prefix = "import SwiftUI\n"
                compiler = views
            } else if let decl = node.as(EnumDeclSyntax.self), decl.memberBlock.members.contains(where: {
                $0.decl.is(FunctionDeclSyntax.self) || $0.decl.is(VariableDeclSyntax.self)
            }) {
                name = decl.name.text
                kind = "enum"
                start = decl.positionAfterSkippingLeadingTrivia
                prefix = ""
                compiler = enums
            } else { continue }

            let end = node.endPositionBeforeTrailingTrivia
            guard !node.hasError, start < end else { continue }
            let source = prefix + String(decoding: bytes[start.utf8Offset..<end.utf8Offset], as: UTF8.self)
            let candidate = SourceFile(name: input.name, source: source)
            var session = compiler.makeSession()
            session.update(candidate)
            let symbols: [String], issue: CompilerDiagnostic?
            do {
                _ = try session.compile(to: .arm64(platform))
                symbols = session.moduleInterface?.exports.map(\.symbol) ?? []
                issue = symbols.isEmpty ? input.error(start.utf8Offset, "no public entry point") : nil
            } catch let error as CompilerDiagnostic {
                let original = start.utf8Offset + max(0, error.offset - prefix.utf8.count)
                issue = input.error(min(original, end.utf8Offset), error.message)
                symbols = []
            }
            results.append(Self(name: name, kind: kind, firstLine: positions.location(for: start).line,
                                lastLine: positions.location(for: end).line, exports: symbols, diagnostic: issue))
        }
        return results
    }
}

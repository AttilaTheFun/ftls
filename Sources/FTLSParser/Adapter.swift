import FTLSCore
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
        for item in syntax.statements {
            guard let function = item.item.as(FunctionDeclSyntax.self) else {
                throw adapter.error(item, "expected a top-level function")
            }
            try adapter.function(function)
        }
        return adapter.tree
    }
}

private extension SyntaxProtocol {
    var offset: Int { positionAfterSkippingLeadingTrivia.utf8Offset }
}

private struct Adapter: ~Copyable {
    var tree: FileTree
    var expressionDepth = 0
    var base = 0

    func error(_ node: some SyntaxProtocol, _ message: String) -> CompilerDiagnostic {
        tree.file.error(base + node.offset, message)
    }

    mutating func function(_ fn: FunctionDeclSyntax) throws {
        guard let body = fn.body, fn.genericParameterClause == nil,
              fn.genericWhereClause == nil, fn.signature.effectSpecifiers == nil,
              fn.attributes.isEmpty, fn.modifiers.allSatisfy({ $0.name.text == "public" }),
              fn.name.tokenKind == .identifier(fn.name.text) else {
            throw error(fn, "expected a plain, synchronous function definition")
        }
        var parameters: [NodeID] = []
        for p in fn.signature.parameterClause.parameters {
            guard p.firstName.text == "_", let name = p.secondName, name.text != "_",
                  p.attributes.isEmpty, p.modifiers.isEmpty, p.defaultValue == nil,
                  p.ellipsis == nil else { throw error(p, "expected ‘_ name: Type’") }
            let type = tree.append(.reference, at: base + p.type.offset, text: p.type.trimmedDescription)
            parameters.append(tree.append(.parameter, at: base + name.offset, text: name.text, children: [type]))
        }
        let result = fn.signature.returnClause?.type.trimmedDescription ?? "Void"
        let block = try block(body)
        tree.functions.append(Function(name: fn.name.text, offset: base + fn.name.offset,
            parameters: parameters, result: result, body: block))
    }

    mutating func block(_ block: CodeBlockSyntax) throws -> NodeID {
        var items: [NodeID] = []
        for item in block.statements {
            if let binding = item.item.as(VariableDeclSyntax.self) {
                guard binding.attributes.isEmpty, binding.modifiers.isEmpty,
                      binding.bindings.count == 1, let b = binding.bindings.first,
                      let name = b.pattern.as(IdentifierPatternSyntax.self),
                      b.accessorBlock == nil, let value = b.initializer?.value,
                      let t = b.typeAnnotation?.type else {
                    throw error(binding, "Explicit requires one initialized binding with a type annotation")
                }
                let type = tree.append(.reference, at: base + t.offset, text: t.trimmedDescription)
                let rhs = try expr(value)
                items.append(tree.append(binding.bindingSpecifier.text == "let" ? .constant : .variable,
                                         at: base + name.offset, text: name.identifier.text, children: [type, rhs]))
            } else if let r = item.item.as(ReturnStmtSyntax.self) {
                var values: [NodeID] = []
                if let e = r.expression { values.append(try expr(e)) }
                items.append(tree.append(.exit, at: base + r.offset, children: values))
            } else if let w = item.item.as(WhileStmtSyntax.self) {
                let parts = try [condition(w.conditions), self.block(w.body)]
                items.append(tree.append(.loop, at: base + w.offset, children: parts))
            } else if let e = item.item.as(ExpressionStmtSyntax.self)?.expression ?? item.item.as(ExprSyntax.self) {
                items.append(try expr(e))
            } else {
                throw error(item, "unsupported statement")
            }
        }
        return tree.append(.block, at: base + block.offset, children: items)
    }

    mutating func condition(_ conditions: ConditionElementListSyntax) throws -> NodeID {
        guard conditions.count == 1, let e = conditions.first?.condition.as(ExprSyntax.self) else {
            throw error(conditions, "expected a single Boolean condition")
        }
        return try expr(e)
    }

    mutating func expr(_ input: ExprSyntax) throws -> NodeID {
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
            e = try OperatorTable.standardOperators.foldSingle(sequence) { error in
                throw file.error(parentBase + error.asDiagnostic.position.utf8Offset, error.asDiagnostic.message)
            }
            // foldSingle returns a detached tree. Its child positions start
            // at the expression, including leading trivia, even in nested calls.
            base += input.position.utf8Offset - e.position.utf8Offset
        } else {
            e = input
        }
        // A flat token sequence can become a deep tree after precedence folding.
        guard expressionDepth < 64 else {
            // Skipping trivia asks SwiftSyntax for the first token recursively,
            // which can itself exhaust a worker thread's stack on this path.
            throw tree.file.error(base + e.position.utf8Offset,
                                  "expression exceeds 64 levels. Split it into typed local bindings")
        }
        expressionDepth += 1
        defer { expressionDepth -= 1 }
        if let i = e.as(IfExprSyntax.self) {
            var parts = try [condition(i.conditions), block(i.body)]
            if let other = i.elseBody {
                guard let b = other.as(CodeBlockSyntax.self) else {
                    throw error(other, "use a braced else block")
                }
                parts.append(try block(b))
            }
            return tree.append(.branch, at: base + e.offset, children: parts)
        }
        if let i = e.as(InfixOperatorExprSyntax.self) {
            let parts = try [expr(i.leftOperand), expr(i.rightOperand)]
            let op = i.operator.trimmedDescription
            return tree.append(op == "=" ? .assign : .binary, at: base + i.operator.offset, text: op, children: parts)
        }
        if let p = e.as(PrefixOperatorExprSyntax.self) {
            let value = try expr(p.expression)
            return tree.append(.prefix, at: base + e.offset, text: p.operator.text, children: [value])
        }
        if let c = e.as(FunctionCallExprSyntax.self),
           let name = c.calledExpression.as(DeclReferenceExprSyntax.self),
           name.argumentNames == nil, c.trailingClosure == nil, c.additionalTrailingClosures.isEmpty {
            var args: [NodeID] = []
            for arg in c.arguments {
                guard arg.label == nil else { throw error(arg, "argument labels are unsupported") }
                args.append(try expr(arg.expression))
            }
            return tree.append(.call, at: base + e.offset, text: name.baseName.text, children: args)
        }
        if let t = e.as(TupleExprSyntax.self), t.elements.count == 1,
           let element = t.elements.first, element.label == nil {
            return try expr(element.expression)
        }
        if let ref = e.as(DeclReferenceExprSyntax.self), ref.argumentNames == nil {
            return tree.append(.reference, at: base + e.offset, text: ref.baseName.text)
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

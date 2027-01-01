@_spi(PackageResources) import FTLSCore

/// Checked text constants for a single immutable copy of one package
/// target. Nothing in this representation is a host address or a URL.
struct BundleTextModule: Sendable, Equatable {
    struct Member: Sendable, Equatable {
        let owner: String
        let name: String
        let bytes: [UInt8]
    }

    let package: String
    let target: String
    let members: [Member]
    let byteCount: Int

    typealias Resource = WasmPackageSession.BundledResource

    init(package: String, target: String, files: [SourceFile], copies: [Resource], available: Int) throws {
        let resources = copies.filter { $0.copy.target == target }
        guard !resources.isEmpty, resources.allSatisfy({ $0.package == package }),
              !files.isEmpty, Self.valid(target) else {
            throw WasmPackageSession.Selection.invalid("expected an unambiguous local bundle for '\(target)'")
        }
        let limit = min(available, WasmCommand.textLimit)
        var size = 0
        var decoded = [String: Bool]()
        var result = [Member]()
        var owners = Set<String>()
        for file in files {
            let tree = try NativeParser().parseComputedNamespaces(file)
            guard tree.importsFoundation, !tree.enumerations.isEmpty, tree.directives.isEmpty else {
                throw file.error(0, "expected import Foundation and a public namespace")
            }
            var pending = Set<String>()
            for id in tree.enumerations {
                let name = tree.text(id)
                guard Self.valid(name), name != target, owners.insert(name).inserted else {
                    throw file.error(Int(tree[id].offset), "ambiguous or duplicate namespace '\(name)'")
                }
                pending.insert(name)
            }
            var names = Set<String>()
            for function in tree.functions {
                let name = function.name
                guard function.isPublic, function.kind == .typeGetter, function.result == "String",
                      Self.valid(name), names.insert(function.owner + "." + name).inserted else {
                    throw file.error(function.offset, "expected a distinct public static String property")
                }
                pending.remove(function.owner)
                var checker = TextChecker(tree: tree)
                let program: TextProgram
                do {
                    program = try checker.check(function.body)
                } catch let reason as CompilerDiagnostic {
                    // Keep the failing expression's position and the precise subset rule.
                    throw file.error(reason.offset,
                        "bundle getter '\(function.owner).\(name)' is not supported yet (\(reason.message))")
                }
                let text = try program.evaluate(resources, in: tree, available: limit - size, decoded: &decoded)
                guard text.bytes.count <= limit - size else {
                    throw file.error(function.offset, "text from '\(text.origin)' exceeds the image data budget")
                }
                size += text.bytes.count
                result.append(Member(owner: function.owner, name: name, bytes: text.bytes))
            }
            if let name = pending.sorted().first {
                throw file.error(0, "expected a computed String property on '\(name)'")
            }
        }
        self.package = package
        self.target = target
        members = result
        byteCount = size
    }

    fileprivate static func valid(_ name: String) -> Bool {
        isIdentifier(name) && RootClass.accepts(name) &&
            !["Swift", "Foundation", "Bundle", "URL", "String", "await", "actor", "package", "open"].contains(name)
    }
}

private struct TextProgram {
    enum Step {
        case find(NodeID, String)
        case decode(NodeID, Int)
    }

    struct Guard {
        let steps: [Step]
        let fallback: [UInt8]
    }

    let conditions: [Guard]
    let result: Int

    /// Resolve *all* lookup paths before choosing a branch. In particular,
    /// an early miss cannot conceal a nonportable path in a later guard.
    func evaluate(_ files: [BundleTextModule.Resource], in tree: FileTree, available: Int,
                  decoded: inout [String: Bool]) throws -> (bytes: [UInt8], origin: String) {
        var slots = [BundleTextModule.Resource?]()
        var failure: [UInt8]?
        for condition in conditions {
            for step in condition.steps {
                let value: BundleTextModule.Resource?
                switch step {
                case let .find(node, path):
                    value = try lookup(path, in: files, at: node, tree: tree)
                case let .decode(node, index):
                    let file = slots[index]
                    if let file, file.bytes.count > available {
                        throw tree.file.error(Int(tree[node].offset), "text from '\(file.copy.path)' exceeds the image data budget")
                    }
                    if let file, file.bytes.starts(with: [0xef, 0xbb, 0xbf]) {
                        throw tree.file.error(Int(tree[node].offset), "unsupported UTF-8 BOM in '\(file.copy.path)'")
                    }
                    // The bundle is immutable. A large file used in several
                    // guards needs at most one UTF-8 validation in this build.
                    value = file.flatMap { source in
                        let path = source.copy.path
                        if let valid = decoded[path] { return valid ? source : nil }
                        let valid = String(validating: source.bytes, as: UTF8.self) != nil
                        decoded[path] = valid
                        return valid ? source : nil
                    }
                }
                slots.append(value)
                if value == nil && failure == nil { failure = condition.fallback }
            }
        }
        if let failure { return (failure, tree.file.name) }
        guard let file = slots[result] else { throw tree.file.error(0, "missing checked text binding") }
        return (file.bytes, file.copy.path)
    }

    private func lookup(_ path: String, in files: [BundleTextModule.Resource], at id: NodeID,
                        tree: FileTree) throws -> BundleTextModule.Resource? {
        let request = path.utf8.split(separator: 47)
        for file in files {
            let stored = file.copy.destination.utf8.split(separator: 47)
            var length = 0
            for (a, b) in zip(request, stored) {
                if !a.elementsEqual(b) {
                    let lhs = String(decoding: a, as: UTF8.self)
                    let rhs = String(decoding: b, as: UTF8.self)
                    if lhs == rhs || lhs.lowercased() == rhs.lowercased() ||
                        lhs.uppercased().lowercased() == rhs.uppercased().lowercased() {
                        throw tree.file.error(Int(tree[id].offset), "'\(path)' aliases '\(file.copy.path)'")
                    }
                    break
                }
                length += 1
            }
            if length == min(stored.count, request.count) {
                guard stored.count == request.count else {
                    throw tree.file.error(Int(tree[id].offset), "ambiguous file or directory '\(path)' in '\(file.copy.path)'")
                }
                return file
            }
        }
        return nil
    }
}

/// The supported declarations of the imported SDK. Bundle.module is the
/// accessor supplied by a resource-bearing package target. Only these
/// overloads and argument conversions are available during constant checking.
private enum ResourceType: String {
    case bundleType = "Bundle.Type", stringType = "String.Type"
    case bundle = "Bundle", url = "URL", string = "String", encoding = "String.Encoding"
    case optionalURL = "URL?", optionalString = "String?"
}

private struct ResourceDeclaration {
    let receiver: ResourceType
    let name: String
    let parameters: [(label: String, type: ResourceType)]
    let result: ResourceType
    let throwing: Bool

    static let lookup = Self(receiver: .bundle, name: "url",
                             parameters: [("forResource", .optionalString), ("withExtension", .optionalString)],
                             result: .optionalURL, throwing: false)
    static let declarations = [
        lookup,
        Self(receiver: .bundle, name: "url", parameters: lookup.parameters + [("subdirectory", .optionalString)],
             result: .optionalURL, throwing: false),
        Self(receiver: .stringType, name: "init",
             parameters: [("contentsOf", .url), ("encoding", .encoding)], result: .string, throwing: true)
    ]
}

private struct TextChecker {
    let tree: FileTree
    private var scope = [String: (Int, ResourceType)]()
    private var optional = [String: (step: TextProgram.Step, type: ResourceType, helper: Bool, node: NodeID)]()
    private var used = Set<String>()

    init(tree: FileTree) { self.tree = tree }

    mutating func check(_ body: NodeID) throws -> TextProgram {
        var statements = tree.children(body)
        var groups = [TextProgram.Guard]()
        var result: NodeID?
        while let statement = statements.popFirst() {
            let parts = tree.children(statement)
            switch tree[statement].kind {
            case .constant, .localFunction:
                try declare(statement)
            case .guardStmt:
                guard parts.count > 1, let block = parts.last else { throw fail(statement, "expected guarded bindings") }
                let steps = try bind(parts.dropLast())
                groups.append(.init(steps: steps, fallback: try fallback(singleReturn(block))))
            case .branch:
                guard let condition = parts.first, tree[condition].kind == .conditions,
                      let then = parts.dropFirst().first else { throw fail(statement, "expected if let") }
                let steps = try bind(tree.children(condition))
                result = try singleReturn(then)
                let other: NodeID
                if parts.count == 3, let block = parts.last {
                    other = try singleReturn(block)
                } else if let next = statements.popFirst() {
                    other = try returned(next)
                } else { throw fail(statement, "expected a fallback return") }
                groups.append(.init(steps: steps, fallback: try fallback(other)))
            case .exit:
                result = try returned(statement)
            default:
                throw fail(statement, "expected optional bindings and an explicit return")
            }
            if result != nil, let extra = statements.first { throw fail(extra, "unexpected code after return") }
        }
        guard !groups.isEmpty, let result else { throw fail(body, "expected a guarded String return") }
        if let unused = optional.filter({ !used.contains($0.key) }).values.min(by: { tree[$0.node].offset < tree[$1.node].offset }) {
            throw fail(unused.node, "expected the optional value to be used in a binding")
        }
        return .init(conditions: groups, result: try binding(result, of: .string))
    }

    private func singleReturn(_ block: NodeID) throws -> NodeID {
        guard tree[block].kind == .block, tree.children(block).count == 1,
              let statement = tree.children(block).first else { throw fail(block, "expected a single return") }
        return try returned(statement)
    }

    private func fallback(_ value: NodeID) throws -> [UInt8] {
        guard tree[value].kind == .string else { throw fail(value, "expected a String literal fallback") }
        return Array(try tree.stringLiteralValue(value).utf8)
    }

    // Immutable optional locals can be substituted at their binding. A
    // leading, parameterless helper cannot capture any other declaration.
    private mutating func declare(_ id: NodeID) throws {
        let name = tree.text(id), parts = tree.children(id)
        let helper = tree[id].kind == .localFunction
        guard BundleTextModule.valid(name), scope[name] == nil, optional[name] == nil,
              parts.count == 2, let type = parts.first, let body = parts.last,
              !helper || (scope.isEmpty && optional.isEmpty) else {
            throw fail(id, "expected an immutable optional or a leading parameterless helper")
        }
        let expression = try helper ? singleReturn(body) : body
        let (step, inferred) = try resolve(expression)
        guard tree.text(type) == inferred.rawValue || (!helper && tree.text(type).isEmpty) else {
            throw fail(type, "expected \(inferred.rawValue)")
        }
        optional[name] = (step, inferred, helper, id)
    }

    private mutating func bind(_ elements: ArraySlice<NodeID>) throws -> [TextProgram.Step] {
        var steps = [TextProgram.Step]()
        for id in elements {
            let name = tree.text(id)
            guard tree[id].kind == .optionalBinding, BundleTextModule.valid(name), scope[name] == nil,
                  let expression = tree.children(id).first else {
                throw fail(id, "expected a distinct optional binding")
            }
            let base = tree.text(expression)
            let step: TextProgram.Step, type: ResourceType
            if let local = optional[base] {
                let expected: Operation = local.helper ? .call : .reference
                guard tree[expression].kind == expected, tree.children(expression).isEmpty, scope[base] == nil else {
                    throw fail(expression, "expected the declared optional or a parameterless call")
                }
                used.insert(base)
                (step, type) = (local.step, local.type)
            } else {
                (step, type) = try resolve(expression)
            }
            guard optional[name] == nil || (name == base && tree[expression].kind == .reference) else {
                throw fail(id, "ambiguous binding")
            }
            steps.append(step)
            scope[name] = (scope.count, type == .optionalURL ? .url : .string)
        }
        return steps
    }

    private func returned(_ id: NodeID) throws -> NodeID {
        guard tree[id].kind == .exit, let value = tree.children(id).first else {
            throw fail(id, "expected an explicit return")
        }
        return value
    }

    private func binding(_ id: NodeID, of type: ResourceType) throws -> Int {
        guard tree[id].kind == .reference, let (slot, kind) = scope[tree.text(id)], kind == type else {
            throw fail(id, "expected a bound \(type.rawValue)")
        }
        return slot
    }

    private func receiver(_ id: NodeID) throws -> ResourceType {
        // The whole module rejects conflicting declarations of these names.
        // A package with no imported Foundation has no such declarations.
        guard tree.importsFoundation else { throw fail(id, "expected import Foundation") }
        if tree[id].kind == .reference {
            switch tree.text(id) {
            case "Bundle": return .bundleType
            case "String": return .stringType
            default: break
            }
        }
        if tree[id].kind == .member, tree.text(id) == "module", let base = tree.children(id).first,
           tree[base].kind == .reference, try receiver(base) == .bundleType { return .bundle }
        throw fail(id, "expected a resource bundle")
    }

    private func resolve(_ id: NodeID) throws -> (TextProgram.Step, ResourceType) {
        let optionalTry = tree[id].kind == .tryExpr && tree.text(id) == "?"
        let call = optionalTry ? tree.children(id).first ?? id : id
        var arguments = tree.children(call)
        let owner: ResourceType, name: String
        if tree[call].kind == .invoke, let member = arguments.popFirst(),
           tree[member].kind == .member, let base = tree.children(member).first {
            owner = try receiver(base)
            name = tree.text(member)
        } else if tree[call].kind == .call, tree.text(call) == "String", tree.importsFoundation {
            owner = .stringType
            name = "init"
        } else { throw fail(call, "expected a Foundation URL lookup or UTF-8 read") }

        let labels = arguments.map(tree.text)
        guard let decl = ResourceDeclaration.declarations.first(where: {
            $0.receiver == owner && $0.name == name && $0.parameters.map(\.label) == labels
        }), decl.throwing == optionalTry else {
            throw fail(id, "unsupported Foundation overload or throwing convention")
        }
        var components = [String]()
        var slot: Int?
        for (argument, parameter) in zip(arguments, decl.parameters) {
            guard tree[argument].kind == .argument, let value = tree.children(argument).first else {
                throw fail(argument, "expected a labeled argument")
            }
            switch parameter.type {
            case .url:
                slot = try binding(value, of: .url)
            case .encoding:
                guard tree[value].kind == .member, tree.text(value) == "utf8", tree.children(value).isEmpty else {
                    throw fail(value, "expected .utf8")
                }
            case .optionalString:
                guard tree[value].kind == .string else { throw fail(value, "expected a literal for '\(parameter.label)'") }
                let text = try tree.stringLiteralValue(value)
                guard !text.isEmpty, parameter.label == "subdirectory" || !text.utf8.contains(47),
                      parameter.label != "withExtension" || !text.hasPrefix(".") else {
                    throw fail(value, "invalid resource component")
                }
                components.append(text)
            default: throw fail(argument, "unsupported resource argument")
            }
        }
        if decl.result == .string, let slot { return (.decode(id, slot), .optionalString) }
        guard decl.result == .optionalURL, components.count >= 2 else { throw fail(id, "expected a bundle URL") }
        let file = components[0] + "." + components[1]
        let path = components.count == 3 ? components[2] + "/" + file : file
        var paths = WasmPackageSession.Selection.Paths()
        do { _ = try paths.register(path, resource: true) }
        catch { throw fail(id, "unsupported bundle path '\(path)'") }
        return (.find(id, path), .optionalURL)
    }

    private func fail(_ node: NodeID, _ message: String) -> CompilerDiagnostic {
        tree.file.error(Int(tree[node].offset), message)
    }
}

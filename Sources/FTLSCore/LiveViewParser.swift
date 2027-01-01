/// A single SwiftUI screen, optionally wrapped in a WindowGroup.
/// Reuse the ordinary expression parser and keep button bodies as Swift
/// statements. Only the host owns the State storage between evaluations.
public struct LiveViewParser: SourceParser {
    private let shared: Bool
    private let snapshot: Bool
    public init(shared: Bool = false, snapshot: Bool = false) {
        self.shared = shared || snapshot
        self.snapshot = snapshot
    }

    public func parse(_ file: SourceFile) throws -> FileTree {
        var source = file.source
        guard source.utf8.count < UInt32.max else { throw file.error(0, "source exceeds 32-bit offset limit") }
        return try source.withUTF8 { bytes in
            var parser = Parser(lexer: Lexer(file: file, bytes: bytes), tree: FileTree(file: file))
            parser.builderClosures = true
            parser.tree.needsValues = true
            try parser.liveScreen(shared: shared, snapshot: snapshot)
            parser.tree.directives = parser.lexer.directives
            return parser.tree
        }
    }

    /// Parse the @main entry and screen together or in separate files.
    /// Only imports written in the screen make functions visible to its actions.
    @_spi(PackageViews)
    public static func packageSnapshot(_ files: [SourceFile], modules: [String: Set<String>]) throws -> FileTree {
        var entry: (file: SourceFile, app: LiveApp)?
        var screen: SourceFile?
        var previews = [LivePreview]()
        let conditions = ConditionalParser(os: "WASI", architecture: "wasm32",
                                           modules: WasmSDK.modules.union(modules.keys).union(["SwiftUI"]),
                                           defines: ["SWIFT_PACKAGE"])
        for input in files {
            let (file, restricted) = try conditions.classifiedSource(input)
            var source = file.source
            guard source.utf8.count < UInt32.max else { throw file.error(0, "source exceeds 32-bit offset limit") }
            if files.count == 1 {
                screen = file
                break
            }
            try source.withUTF8 { bytes in
                var parser = Parser(lexer: Lexer(file: file, bytes: bytes), tree: FileTree(file: file))
                _ = try parser.liveImports(modules, package: true, allowEmpty: true)
                if parser.token.kind == .end {
                    if let restricted {
                        throw input.error(restricted, "a skipped source can only test literal os and canImport conditions")
                    }
                    return
                }
                let app = try parser.liveApp(snapshot: true)
                if parser.token.text == "#" || (app != nil && parser.token.kind == .end) {
                    if let app {
                        guard entry == nil else { throw file.error(app.name.offset, "duplicate @main App") }
                        entry = (file, app)
                    }
                    if let preview = try parser.packagePreview() { previews.append(preview) }
                    guard parser.token.kind == .end else { throw parser.error("unexpected declaration after preview") }
                } else {
                    if app != nil && !["struct", "enum", "extension"].contains(parser.token.text) {
                        throw parser.error("expected a screen or preview after the App")
                    }
                    guard screen == nil else { throw parser.error("expected one snapshot screen") }
                    screen = file
                }
            }
        }
        guard let screen else {
            throw (files.first ?? SourceFile(name: "<package>", source: "")).error(0, "expected an @main App and a screen")
        }
        var source = screen.source
        return try source.withUTF8 { bytes in
            var parser = Parser(lexer: Lexer(file: screen, bytes: bytes), tree: FileTree(file: screen))
            parser.builderClosures = true
            parser.tree.needsValues = true
            try parser.liveScreen(shared: true, snapshot: true, entry: entry, modules: modules,
                                  requiresEntry: true, previews: previews)
            parser.tree.directives = parser.lexer.directives
            return parser.tree
        }
    }
}

private typealias LivePreview = (file: SourceFile, view: Token)
private typealias LiveApp = (name: Token, root: Token, navigation: Bool, colorScheme: String?)

extension Parser {
    private mutating func expect(_ tokens: String...) throws {
        for text in tokens { try require(text) }
    }

    fileprivate mutating func liveApp(snapshot: Bool) throws -> LiveApp? {
        guard try take("@") else { return nil }
        try expect("main", "struct")
        let app = try name()
        try expect(":", "App", "{", "var", "body", ":", "some", "Scene", "{", "WindowGroup", "{")
        let navigation = try take("NavigationStack")
        if navigation { try require("{") }
        let root = try name()
        try expect("(", ")")
        if navigation { try require("}") }
        var colorScheme: String?
        if snapshot, try take(".") {
            try expect("preferredColorScheme", "(", ".")
            guard token.text == "light" || token.text == "dark" else { throw error("expected light or dark") }
            colorScheme = token.text
            try advance()
            try require(")")
        }
        try expect("}", "}", "}")
        try separator(atTopLevel: true)
        return (app, root, navigation, colorScheme)
    }

    // Package previews are fixed syntax. Nothing in this declaration
    // runs and it never selects a different product entry point.
    fileprivate mutating func packagePreview() throws -> LivePreview? {
        guard try take("#") else { return nil }
        guard token.text == "Preview", !token.leadingSpace, !token.newline else {
            throw error("expected #Preview")
        }
        try advance()
        if try take("(") {
            guard token.kind == .string, !token.text.utf8.contains(92) else {
                throw error("expected a plain preview name")
            }
            try advance()
            try require(")")
        }
        try require("{")
        let navigation = try take("NavigationStack")
        if navigation { try require("{") }
        let view = try name()
        try expect("(", ")")
        if navigation { try require("}") }
        try require("}")
        try separator(atTopLevel: true)
        if token.text == "#" { throw error("expected at most one #Preview in this file") }
        return (tree.file, view)
    }

    // Only a package snapshot with an explicit import or re-export can
    // spell the owning module here. The stored value remains a size or
    // a layout dimension and has no Foundation object representation.
    private mutating func geometryTypePrefix() throws {
        guard viewCoreGraphics else { return }
        try checkViewSDKReference()
        guard try take("CoreGraphics") else { return }
        try require(".")
        guard token.text == "CGFloat" || token.text == "CGSize" else {
            throw error("CoreGraphics.\(token.text) is unavailable in FTLS snapshots")
        }
    }

    mutating func checkViewSDKReference(expression: Bool = false) throws {
        guard token.kind == .identifier else { return }
        // Module-qualified expression lookup is separate from the two
        // type positions above. Never strip a prefix from an arbitrary
        // call and bind it to a local function with the same name.
        if (viewFoundation && token.text == "Foundation") || (expression && token.text == "CoreGraphics") {
            let module = token
            try advance()
            guard try take(".") else { throw tree.file.error(module.offset, "expected a member of \(module.text)") }
            throw error("\(module.text).\(token.text) is unavailable in FTLS snapshot expressions")
        }
        switch token.text {
        case "CGPoint", "CGRect", "CGVector", "CGAffineTransform": break
        case "URLSession", "URL", "URLRequest", "Calendar", "Date", "DateComponents",
             "Data", "JSONEncoder", "JSONDecoder", "TimeInterval", "Bundle", "FileManager":
            guard viewFoundation else { return }
        default: return
        }
        throw error("\(token.text) is unavailable in FTLS snapshots")
    }

    fileprivate mutating func liveImports(_ modules: [String: Set<String>], package: Bool,
                                          allowEmpty: Bool = false) throws -> Set<String> {
        try advance()
        if allowEmpty && token.kind == .end { return [] }
        var swiftUI = false
        var calls = Set<String>()
        while try take("import") {
            switch token.text {
            case "SwiftUI": swiftUI = true
            case "Foundation" where package:
                viewFoundation = true
                viewCoreGraphics = true
            case "CoreGraphics" where package:
                viewCoreGraphics = true
            case "Isomer", "Observation": break
            default:
                guard let exports = modules[token.text] else { throw error("unsupported live view import '\(token.text)'") }
                let node = tree.append(.reference, at: token.offset, text: token.text)
                tree.moduleImports.append(node)
                calls.formUnion(exports)
            }
            try advance()
            try separator(atTopLevel: true)
        }
        guard swiftUI else { throw error("expected import SwiftUI") }
        return calls
    }

    fileprivate mutating func liveScreen(shared: Bool, snapshot: Bool, entry: (file: SourceFile, app: LiveApp)? = nil,
                                         modules: [String: Set<String>] = [:], requiresEntry: Bool = false,
                                         previews: [LivePreview] = []) throws {
        var calls = try liveImports(modules, package: requiresEntry)
        var modifiers: [String: (method: FileTree.LiveView.Modifier, option: Int)] = [:]
        if snapshot { try viewExtensions(&modifiers) }
        var app = try liveApp(snapshot: snapshot)
        if snapshot { try viewExtensions(&modifiers) }
        var tags: (name: String, cases: [String])?
        if snapshot, try take("enum") { tags = try recordEnum() }
        var record: FileTree.LiveView.Record?
        try require("struct")
        var view = try name()
        try require(":")
        if snapshot, token.text == "Identifiable" {
            record = try recordType(view.text, tags: tags)
            try require("struct")
            view = try name()
            try require(":")
        }
        guard record?.name != view.text, tags?.name != view.text else {
            throw tree.file.error(view.offset, "expected the root View declared by the app")
        }
        try expect("View", "{")
        var properties: [FileTree.LiveView.Slot] = []
        repeat {
            // An executable package can present a read-only root. Keep the
            // standalone parser's guarantee that it has a first state slot.
            if requiresEntry && token.text != "@" { break }
            try expect("@", "State", "private", "var")
            let property = try name()
            guard property.text != "body", !properties.contains(where: { $0.name == property.text }) else {
                throw tree.file.error(property.offset, "duplicate view property")
            }
            guard properties.count < 32 else { throw error("too many live state slots") }
            let annotated = try take(":")
            if snapshot, annotated, try take("[") {
                guard let record, !properties.contains(where: { $0.record != nil }) else {
                    throw error("expected one array of Identifiable records")
                }
                try expect(record.name, "]", "=")
                let initial = tree.append(.array, at: token.offset)
                try expect("[", "]")
                properties.append(.init(name: property.text, initial: initial, kind: .records(record)))
                try separator(atTopLevel: true)
                continue
            }
            if annotated { try geometryTypePrefix() }
            let annotation = annotated ? try name().text : nil
            if snapshot, annotation == "Set" {
                guard !properties.contains(where: { if case .intSet = $0.kind { return true }; return false }) else {
                    throw error("expected at most one Set<Int> state")
                }
                try expect("<", "Int", ">", "=")
                let initial = tree.append(.array, at: token.offset)
                try expect("[", "]")
                properties.append(.init(name: property.text, initial: initial, kind: .intSet))
                try separator(atTopLevel: true)
                continue
            }
            if let tags, annotation == tags.name, !token.leadingSpace, try take("?") {
                try require("=")
                let initial = try expression().id
                properties.append(.init(name: property.text, initial: initial, kind: .optionalEnum(tags.name, tags.cases)))
                try separator(atTopLevel: true)
                continue
            }
            let optionalBool = snapshot && annotation == "Bool" && token.text == "?" && !token.leadingSpace
            if optionalBool { try advance() }
            try require("=")
            if optionalBool {
                guard ["nil", "false", "true"].contains(token.text) else {
                    throw error("expected nil, false or true for Bool? state")
                }
                let initial = tree.append(token.text == "nil" ? .reference : .boolean, at: token.offset, text: token.text)
                properties.append(.init(name: property.text, initial: initial, kind: .optionalBool))
                try advance()
                try separator(atTopLevel: true)
                continue
            }
            if viewCoreGraphics {
                try checkViewSDKReference()
                if token.text == "CoreGraphics" { try geometryTypePrefix() }
            }
            if snapshot, token.text == "CGSize" || (annotation == "CGSize" && token.text == ".") {
                guard annotation == nil || annotation == "CGSize" else { throw error("expected CGSize state") }
                let offset = token.offset
                _ = try take("CGSize")
                try expect(".", "zero")
                let initial = tree.append(.member, at: offset, text: "zero")
                properties.append(.init(name: property.text, initial: initial, kind: .size))
                try separator(atTopLevel: true)
                continue
            }
            let flag = shared && (token.text == "true" || token.text == "false")
            guard (flag || token.kind == .integer), annotation == nil || annotation == (flag ? "Bool" : "Int") else {
                throw error("expected a matching literal for @State")
            }
            let initial = tree.append(flag ? .boolean : .integer, at: token.offset, text: token.text)
            properties.append(.init(name: property.text, initial: initial, kind: flag ? .bool : .int))
            try advance()
            try separator(atTopLevel: true)
        } while shared && token.text == "@"
        guard record == nil || properties.contains(where: { $0.record != nil }) else {
            throw error("expected an empty array state property for the declared record")
        }
        if tags != nil, record == nil, !properties.contains(where: {
            if case .optionalEnum = $0.kind { return true }
            return false
        }) { throw error("expected optional state for the declared enum") }
        var helpers: [String: FileTree.LiveView.Helper] = [:]
        var reserved: Set<String> = ["body","self","View","Text","Button","VStack","ZStack","HStack",
            "GeometryReader","ForEach","Color","String","CGFloat","Bool","Int","CGSize","Set","Image",
            "Rectangle","RoundedRectangle","Capsule","Circle","Spacer","Divider","Label","Toggle",view.text]
        reserved.formUnion([tags?.name, record?.name].compactMap { $0 })
        reserved.formUnion(properties.map(\.name))
        var colors: [(name: String, value: NodeID)] = []
        var dimensions: [(name: String, value: NodeID)] = []
        while snapshot, try take("private") {
            if token.text != "let" {
                try viewHelper(&helpers, reserved: reserved, child: false)
                continue
            }
            try require("let")
            let field = try name()
            guard helpers[field.text] == nil, reserved.insert(field.text).inserted else {
                throw tree.file.error(field.offset, "duplicate view property")
            }
            guard colors.count + dimensions.count < 64 else { throw error("too many stored view properties") }
            var numeric = false
            if try take(":") {
                try geometryTypePrefix()
                numeric = try take("CGFloat")
                if !numeric { try require("Color") }
            }
            try require("=")
            let value = try expression().id
            if numeric { dimensions.append((field.text, value)) }
            else { colors.append((field.text, value)) }
            try separator()
        }
        try expect("var", "body", ":", "some", "View")
        let body = try block()
        if snapshot { try separator() }
        while snapshot, token.text != "}" {
            _ = try take("private")
            try viewHelper(&helpers, reserved: reserved, child: false)
        }
        try require("}")
        try separator(atTopLevel: true)
        if snapshot {
            while token.text == "struct" { try viewHelper(&helpers, reserved: reserved, child: true) }
            try viewExtensions(&modifiers)
        }
        if app == nil { app = try liveApp(snapshot: snapshot) }
        if let entry {
            if let app { throw tree.file.error(app.name.offset, "duplicate @main App") }
            app = entry.app
        }
        if requiresEntry && app == nil { throw error("expected an @main App in the executable target") }
        // Build calls in the screen tree even when the preview lives in
        // another file. Diagnostics for an unknown name stay at its use.
        var previewCalls: [NodeID] = []
        if requiresEntry {
            var companions = previews
            if let local = try packagePreview() { companions.append(local) }
            var checked = Set<String>()
            for preview in companions where preview.view.text != view.text {
                let name = preview.view.text
                guard let child = helpers[name], child.kind == .view,
                      child.parameters.allSatisfy({ tree.children($0).count == 2 }) else {
                    throw preview.file.error(preview.view.offset, "expected a declared View with no required inputs")
                }
                if checked.insert(name).inserted {
                    let offset = preview.file.name == tree.file.name ? preview.view.offset : Int(tree[child.body].offset)
                    previewCalls.append(tree.append(.call, at: offset, text: name))
                }
            }
        }
        if token.text == "@" { throw error("expected only one @main App") }
        guard token.kind == .end else { throw error("expected one live screen") }
        if let app {
            let file = entry?.file ?? tree.file
            guard app.root.text == view.text else {
                throw file.error(app.root.offset, "expected the root View declared by the app")
            }
            let name = app.name.text
            guard name != view.text, name != tags?.name, name != record?.name, helpers[name] == nil,
                  !colors.contains(where: { $0.name == name }), !dimensions.contains(where: { $0.name == name }) else {
                throw file.error(app.name.offset, "conflicting App name")
            }
        }
        if shared {
            tree.functions.append(Function(name: snapshot ? "ftls_plan3" : "ftls_plan2", offset: view.offset, parameters: [],
                                           result: "UInt", body: body, isPublic: true))
        } else {
            let context = tree.append(.reference, at: view.offset, text: "UInt")
            let parameter = tree.append(.parameter, at: view.offset, text: "context", children: [context])
            tree.functions.append(Function(name: "ftls_body1", offset: view.offset, parameters: [parameter],
                                           result: "Void", body: body, isPublic: true))
        }
        var live = FileTree.LiveView(body: body, name: view.text, navigation: app?.navigation ?? false,
                                     shared: shared, snapshot: snapshot, colorScheme: app?.colorScheme,
                                     modifiers: modifiers, colors: colors, slots: properties)
        live.helpers = helpers
        live.previewCalls = previewCalls
        live.dimensions = dimensions
        if requiresEntry {
            // Preserve the names that would shadow an imported type. The
            // checker also checks bindings local to each builder scope.
            live.reservedNames = reserved.union(helpers.keys).union(calls)
            live.reservedNames.formUnion(["SwiftUI", "Isomer", "Observation", "App", "WindowGroup"])
            if let app { live.reservedNames.insert(app.name.text) }
        }
        // The mutation is checked as a free function, outside the View's
        // scope. Keep an imported function from bypassing a shadowing member.
        calls.subtract(reserved)
        calls.subtract(helpers.keys)
        if let app { calls.remove(app.name.text) }
        var actionCalls = 0
        var stack = [body]
        while let node = stack.popLast() {
            let parts = tree.children(node)
            if tree[node].kind == .builder, let call = parts.first, tree[call].kind == .call,
               tree.text(call) == "Button", let closure = parts.last {
                let slot = live.actions.count
                guard slot < 64 else { throw tree.file.error(Int(tree[node].offset), "too many live actions") }
                let start = live.targets.count
                let mutations = try actionStatements(closure, helpers: helpers, calls: &actionCalls,
                                                     used: &live.usedActionBodies)
                guard !mutations.isEmpty, snapshot || mutations.count == 1,
                      start + mutations.count <= 128 else {
                    throw tree.file.error(Int(tree[closure].offset), "unsupported number of state updates")
                }
                for mutation in mutations {
                    let target = try liveAction(mutation, properties: properties, slot: live.targets.count,
                                                shared: shared, calls: calls)
                    if live.targets[start...].contains(target) {
                        switch properties[target].kind {
                        case .int, .bool, .records: break
                        default: throw tree.file.error(Int(tree[mutation].offset), "expected one assignment to this state slot")
                        }
                    }
                    if properties[target].record != nil {
                        if tree[mutation].kind == .invoke || tree[tree.children(mutation).first!].kind == .subscriptCall {
                            live.snapshotWrites[live.targets.count] = mutation
                        } else {
                            live.replacements[live.targets.count] = tree.children(mutation).last!
                        }
                    }
                    switch properties[target].kind {
                    case .optionalBool, .optionalEnum, .intSet, .size:
                        live.snapshotWrites[live.targets.count] = mutation
                    default: break
                    }
                    live.targets.append(target)
                }
                live.updates.append(start..<live.targets.count)
                live.actions[node] = slot
            } else {
                stack.append(contentsOf: parts.reversed())
            }
        }
        tree.liveView = live
    }

    // Resolve direct calls after parsing the whole screen, including
    // forward references. Keep each mutation's original node and offset
    // so the ordinary checks see the same sequence as an inline action.
    private func actionStatements(_ closure: NodeID, helpers: [String: FileTree.LiveView.Helper],
                                  calls: inout Int, used: inout Set<NodeID>) throws -> [NodeID] {
        var frames: [(body: NodeID, remaining: ArraySlice<NodeID>)] = [(closure, tree.children(closure))]
        var statements: [NodeID] = []
        while var frame = frames.popLast() {
            guard let node = frame.remaining.popFirst() else { continue }
            frames.append(frame)
            let offset = Int(tree[node].offset)
            if tree[node].kind == .call, let helper = helpers[tree.text(node)], helper.result == .action {
                guard tree.children(node).isEmpty else {
                    throw tree.file.error(offset, "expected an action call without arguments")
                }
                guard !frames.contains(where: { $0.body == helper.body }) else {
                    throw tree.file.error(offset, "recursive action method")
                }
                guard frames.count <= 32, calls < 1024 else {
                    throw tree.file.error(offset, "action method expansion limit exceeded")
                }
                calls += 1
                used.insert(helper.body)
                frames.append((helper.body, tree.children(helper.body)))
            } else {
                guard statements.count < 128 else {
                    throw tree.file.error(offset, "unsupported number of state updates")
                }
                statements.append(node)
            }
        }
        return statements
    }

    // Reuse ordinary function parameters and stored field nodes. Helpers
    // never add guest entry points or own state.
    private mutating func viewHelper(_ helpers: inout [String: FileTree.LiveView.Helper],
                                     reserved: Set<String>, child: Bool) throws {
        let kind: FileTree.LiveView.Helper.Kind
        if child { try require("struct"); kind = .view }
        else if try take("var") { kind = .getter }
        else { try require("func"); kind = .method }
        let key = try name()
        guard helpers.count < 64, helpers[key.text] == nil, !reserved.contains(key.text) else {
            throw tree.file.error(key.offset, "duplicate, conflicting or excessive view helper")
        }
        var inputs: [NodeID] = []
        var result: FileTree.LiveView.Helper.Result = .view
        switch kind {
        case .method:
            inputs = try parameterList(key, kind: .method)
            if try take("->") {
                if try take("CGFloat") { result = .dimension }
                else if try take("Int") { result = .integer }
                else if try take("Void") { result = .action }
                else { try expect("some", "View") }
            } else {
                guard token.text == "{" else { throw error("expected a method body or return type") }
                result = .action
            }
            if result == .action, !inputs.isEmpty {
                throw tree.file.error(key.offset, "action method parameters are unsupported")
            }
        case .getter: try expect(":", "some", "View")
        case .view:
            try expect(":", "View", "{")
            while true {
                let mutable = try take("var")
                if !mutable { try require("let") }
                let field = try name()
                try require(":")
                if mutable && field.text == "body" { try expect("some", "View"); break }
                guard field.text != "body", inputs.count < 32 else { throw error("invalid child view input") }
                var parts = [try typeNode()]
                if try take("=") { parts.append(try expression().id) }
                inputs.append(tree.append(mutable ? .variable : .constant, at: field.offset,
                                          text: field.text, children: parts))
                try separator()
            }
            // A child with no stored fields needs no record layout.
            if !inputs.isEmpty {
                tree.records.append(Record(name: key.text, offset: key.offset, fields: inputs,
                                           equatable: false, hasInitializer: false))
            }
        }
        let names = inputs.map { tree.text($0) }
        guard names.count <= 32, Set(names).count == names.count, !names.contains("self") else {
            throw error("invalid view helper inputs")
        }
        let body = try block()
        var colors: [(name: String, body: NodeID)] = []
        if child {
            var members = Set(names + ["body", "self", "Color"])
            while token.text != "}" {
                try separator()
                _ = try take("private")
                try require("var")
                let property = try name()
                guard colors.count < 16, members.insert(property.text).inserted else {
                    throw tree.file.error(property.offset, "duplicate or excessive child color property")
                }
                try expect(":", "Color")
                colors.append((property.text, try block()))
            }
            try require("}")
        }
        helpers[key.text] = .init(kind: kind, result: result, colorGetters: colors,
                                  parameters: inputs, body: body)
        try separator(atTopLevel: child)
    }

    private mutating func recordEnum() throws -> (name: String, cases: [String]) {
        let type = try name().text
        guard !["Int", "Bool", "View", "Identifiable", "CGSize", "Set"].contains(type) else {
            throw error("conflicting enum type")
        }
        try expect("{", "case")
        var cases: [String] = []
        repeat {
            let item = try name()
            guard cases.count < 32, !cases.contains(item.text) else {
                throw tree.file.error(item.offset, "expected up to 32 distinct enum cases")
            }
            cases.append(item.text)
        } while try take(",")
        try require("}")
        try separator(atTopLevel: true)
        return (type, cases)
    }

    private mutating func recordType(_ type: String, tags: (name: String, cases: [String])?) throws -> FileTree.LiveView.Record {
        guard !["Int", "Bool", "View", "Identifiable", "CGSize", "Set"].contains(type), tags?.name != type else {
            throw error("conflicting record type")
        }
        try expect("Identifiable", "{")
        var fields: [(name: String, type: FileTree.LiveView.Record.Field)] = []
        var initialization: [FileTree.LiveView.Record.Initialization] = []
        while token.text != "}" {
            let constant = try take("let")
            if !constant { try require("var") }
            let field = try name()
            guard fields.count < 8, !fields.contains(where: { $0.name == field.text }) else {
                throw tree.file.error(field.offset, "expected up to eight distinct fields")
            }
            let kind: FileTree.LiveView.Record.Field
            var defaulted = false
            if try take(":") {
                let annotation = try name().text
                if annotation == "Int" { kind = .int }
                else if annotation == "Bool" { kind = .bool }
                else if let tags, annotation == tags.name {
                    try expect("?", "=", "nil")
                    defaulted = true
                    kind = .optionalEnum(tags.name, tags.cases)
                } else { throw error("expected Int, Bool or an optional tag enum") }
            } else {
                try expect("=", "false")
                defaulted = true
                kind = .bool
            }
            if field.text == "id" {
                guard constant, case .int = kind else { throw error("expected let id: Int") }
            }
            fields.append((field.text, kind))
            initialization.append(defaulted ? (constant ? .fixedZero : .defaultZero) : .required)
            try separator()
        }
        guard let key = fields.firstIndex(where: { $0.name == "id" }) else { throw error("missing let id: Int") }
        try advance()
        try separator(atTopLevel: true)
        return .init(name: type, fields: fields, initialization: initialization, key: key)
    }

    /// Accept only wrappers whose entire body is a known modifier. The
    /// Wasm target is outside the Apple platform list, so the wildcard
    /// in a well-formed availability check always selects the first arm.
    private mutating func viewExtensions(
        _ methods: inout [String: (method: FileTree.LiveView.Modifier, option: Int)]
    ) throws {
        while try take("extension") {
            try expect("View", "{")
            while token.text != "}" {
                try expect("@", "ViewBuilder", "func")
                let wrapper = try name()
                guard methods[wrapper.text] == nil, FileTree.LiveView.Modifier(rawValue: wrapper.text) == nil,
                      !["padding", "frame", "body", "self"].contains(wrapper.text) else {
                    throw tree.file.error(wrapper.offset, "duplicate or conflicting View modifier")
                }
                try expect("(", ")", "->", "some", "View", "{")
                let guarded = try take("if")
                if guarded { try appleAvailability() }
                if try take("self") { try require(".") }
                guard let method = FileTree.LiveView.Modifier(rawValue: token.text) else {
                    throw error("expected a supported View modifier")
                }
                try advance()
                try expect("(", ".")
                guard let option = method.options.firstIndex(of: token.text) else {
                    throw error("unsupported option for '\(method.rawValue)'")
                }
                try advance()
                try require(")")
                if guarded { try expect("}", "else", "{", "self", "}") }
                try require("}")
                try separator()
                methods[wrapper.text] = (method, option)
            }
            try advance()
            try separator(atTopLevel: true)
        }
    }

    private mutating func appleAvailability() throws {
        try expect("#", "available", "(")
        var seen: Set<String> = []
        repeat {
            guard ["iOS", "macOS", "tvOS", "watchOS", "visionOS"].contains(token.text),
                  seen.insert(token.text).inserted else { throw error("expected a distinct Apple platform") }
            try advance()
            let components = token.text.split(separator: ".", omittingEmptySubsequences: false)
            guard token.kind == .integer || token.kind == .floating,
                  components.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
                throw error("expected a platform version")
            }
            try advance()
            try require(",")
        } while token.text != "*"
        try expect("*", ")", "{")
    }

    private func rejectCollectionMutation(_ node: NodeID, properties: [FileTree.LiveView.Slot]) throws {
        // Follow only the receiver. Avoid attributing unrelated operations
        // inside argument expressions to the state vector.
        var receiver = node
        var member: String?
        var subscripted = false
        while let parent = tree.children(receiver).first {
            switch tree[receiver].kind {
            case .invoke, .transform, .builder: break
            case .member: member = tree.text(receiver)
            case .subscriptCall: subscripted = true
            default: return
            }
            receiver = parent
        }
        guard tree[receiver].kind == .reference,
              properties.contains(where: { $0.name == tree.text(receiver) && $0.record != nil }) else { return }
        let operation: String
        if subscripted, let member { operation = "field update '.\(member)'" }
        else if subscripted { operation = "subscript update" }
        else if let member { operation = "'\(member)'" }
        else { return }
        throw tree.file.error(Int(tree[node].offset), "unsupported record array \(operation), assign a complete array literal")
    }

    /// Synthesize (T) -> T around a mutation. The ordinary checker
    /// handles typing and checked arithmetic, including overflow traps.
    private mutating func liveAction(_ mutation: NodeID, properties: [FileTree.LiveView.Slot],
                                     slot: Int, shared: Bool, calls: Set<String>) throws -> Int {
        let offset = Int(tree[mutation].offset)
        if tree[mutation].kind == .invoke, tree.children(mutation).count == 2,
           let method = tree.children(mutation).first, tree[method].kind == .member, tree.text(method) == "append",
           let base = tree.children(method).first, tree[base].kind == .reference,
           let target = properties.firstIndex(where: { $0.name == tree.text(base) && $0.record != nil }) {
            return target
        }
        if tree[mutation].kind == .assign, tree.text(mutation) == "=",
           let lhs = tree.children(mutation).first, tree[lhs].kind == .subscriptCall,
           tree.children(lhs).count == 2, let base = tree.children(lhs).first, tree[base].kind == .reference,
           let target = properties.firstIndex(where: { $0.name == tree.text(base) && $0.record != nil }) {
            return target
        }
        if tree[mutation].kind == .assign, let lhs = tree.children(mutation).first {
            try rejectCollectionMutation(lhs, properties: properties)
        } else {
            try rejectCollectionMutation(mutation, properties: properties)
        }
        if tree[mutation].kind == .invoke, tree.children(mutation).count == 2,
           let method = tree.children(mutation).first, tree[method].kind == .member, tree.text(method) == "insert",
           let base = tree.children(method).first, tree[base].kind == .reference,
           let target = properties.firstIndex(where: { $0.name == tree.text(base) }),
           case .intSet = properties[target].kind { return target }
        guard tree[mutation].kind == .assign,
              let lhs = tree.children(mutation).first, tree[lhs].kind == .reference,
              let target = properties.firstIndex(where: { $0.name == tree.text(lhs) }) else {
            throw tree.file.error(offset, "expected one assignment to an @State property")
        }
        if case .optionalBool = properties[target].kind {
            guard tree.text(mutation) == "=", let rhs = tree.children(mutation).last,
                  tree[rhs].kind == .boolean || (tree[rhs].kind == .reference && tree.text(rhs) == "nil") else {
                throw tree.file.error(offset, "expected assignment of nil, false or true to Bool? state")
            }
            return target
        }
        switch properties[target].kind {
        case .optionalEnum, .intSet, .size:
            guard tree.text(mutation) == "=" else { throw tree.file.error(offset, "expected a state assignment") }
            return target
        default: break
        }
        if properties[target].record != nil {
            if let value = tree.children(mutation).last {
                try rejectCollectionMutation(value, properties: properties)
            }
            guard tree.text(mutation) == "=", let value = tree.children(mutation).last,
                  tree[value].kind == .array else {
                throw tree.file.error(offset, "expected a complete record array literal")
            }
            return target
        }
        let state = properties[target].name
        let typeName = properties[target].isBool ? "Bool" : "Int"
        // Keep generated names out of the user's scope.
        var pending = [mutation]
        while let id = pending.popLast() {
            switch tree[id].kind {
            case .reference where tree.text(id) == state, .integer, .binary, .prefix: break
            case .boolean where shared: break
            case .assign where id == mutation: break
            case .call where calls.contains(tree.text(id)) && !tree.text(id).hasPrefix("ftls_") &&
                    tree.children(id).count == 1: break
            default: throw tree.file.error(Int(tree[id].offset), "expected a scalar expression using '\(state)'")
            }
            pending.append(contentsOf: tree.children(id))
        }
        let type = tree.append(.reference, at: offset, text: typeName)
        let input = tree.append(.parameter, at: offset, text: "$input", children: [type])
        let value = tree.append(.reference, at: offset, text: "$input")
        let local = tree.append(.variable, at: offset, text: state, children: [type, value])
        let result = tree.append(.reference, at: offset, text: state)
        let exit = tree.append(.exit, at: offset, children: [result])
        let block = tree.append(.block, at: offset, children: [local, mutation, exit])
        tree.functions.append(Function(name: "ftls_action\(shared ? 2 : 1)_\(slot)", offset: offset, parameters: [input],
                                       result: typeName, body: block, isPublic: true))
        return target
    }
}

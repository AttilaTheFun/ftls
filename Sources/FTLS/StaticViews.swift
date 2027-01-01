@_spi(PackageViews) import FTLSCore

/// A separate front end for a restricted class of Isomer view bodies.
/// Calls a versioned Swift runtime surface. No SwiftUI dependency in FTLS.
extension Compiler {
    /// A single Wasm screen with versioned SwiftUI host operations.
    public static func liveView(configuration: Configuration = .init()) -> Compiler {
        Compiler(configuration: configuration, parser: LiveViewParser())
    }

    /// A self-contained Wasm view with a bounded plan and scalar actions.
    public static func sharedView(configuration: Configuration = .init()) -> Compiler {
        Compiler(configuration: configuration, parser: LiveViewParser(shared: true))
    }

    /// A guest-rendered FTV3 snapshot with fixed host state cells.
    public static func snapshotView(configuration: Configuration = .init()) -> Compiler {
        Compiler(configuration: configuration, parser: LiveViewParser(snapshot: true))
    }

    public static func staticViews(module: String, platform: ARM64Platform,
                                   configuration: Configuration = .init()) -> Compiler {
        let runtime = ModuleInterface(name: "FTLSViewRuntime", platform: platform,
                                      exports: ViewOperation.allCases.filter { !$0.liveOnly }.map(\.prototype))
        return Compiler(configuration: configuration, parser: ViewParser(),
                        module: NativeModule(module, dependencies: [runtime]))
    }
}

enum ViewOperation: String, CaseIterable {
    case bytes, text, stack, end, font, weight, system, bold, italic, monospaced, tracking, kerning

    case labelTitle, label, labelStyle, custom, fixedSize, digits, lines, scale, width

    case priority, dimensions, background, divider, spacer
    case expand, textAlignment, truncation
    case beginKey, keyLiteral, keyText, keyImage, endKey, underline, strike, color, style

    case depthStack, grid, row, fill, padding

    case toggleTitle, toggleLabel, disabled, readBool, keyString

    case screen, stateInt, keyInt, button, buttonStyle, inset, expandBoth, navigationTitle

    var liveOnly: Bool {
        switch self {
        case .screen, .stateInt, .keyInt, .button, .buttonStyle, .inset, .expandBoth, .navigationTitle: true
        default: false
        }
    }

    static let liveImports: [ImportedFunction] = allCases.compactMap { op in
        switch op {
        case .bytes, .stack, .end, .text, .beginKey, .keyLiteral, .endKey, .font, .color: break
        default: guard op.liveOnly else { return nil }
        }
        return ImportedFunction(module: "FTLSViewRuntime", export: op.prototype, signature: op.signature(.wasm))
    }

    func signature(_ target: Target) -> Signature {
        let types = ([Scalar.nativeUInt] + parameters).map { Scalar.resolve($0.spelling, target)! }
        return Signature(parameters: types, result: result)
    }

    var result: Scalar { self == .readBool ? .bool : .void }
    var symbol: String { "ftls_view1_" + rawValue }

    var parameters: [Scalar] {
        switch self {
        case .screen: [.bool]
        case .stateInt, .button, .buttonStyle: [.nativeInt]
        case .keyInt, .inset, .expandBoth, .navigationTitle: []
        case .bytes: [.u64, .u64, .nativeInt]
        case .text, .disabled: [.bool]
        case .toggleTitle, .toggleLabel, .readBool: [.nativeInt]
        case .keyString: []
        case .depthStack: [.nativeInt]
        case .grid: [.nativeInt, .bool, .f64, .bool, .f64]
        case .row: []
        case .fill: [.nativeInt, .f64, .nativeInt, .f64]
        case .padding: [.f64]
        case .stack: [.bool, .nativeInt, .bool, .f64]
        case .font, .weight, .lines, .labelStyle, .expand, .textAlignment, .truncation: [.nativeInt]
        case .labelTitle, .label, .digits, .beginKey, .keyLiteral, .keyText, .keyImage, .endKey: []
        case .underline, .strike, .color, .style: [.nativeInt]
        case .priority, .scale: [.f64]
        case .width: [.f64, .nativeInt]
        case .dimensions: [.f64, .f64]
        case .background: [.nativeInt, .f64]
        case .custom: [.f64, .bool, .bool]
        case .fixedSize: [.bool, .bool]
        case .system: [.f64, .nativeInt, .nativeInt]
        case .tracking, .kerning: [.f64]
        case .spacer, .divider, .end, .bold, .italic, .monospaced: []
        }
    }

    var prototype: ModuleInterface.Export {
        let types = ["UInt"] + parameters.map(\.spelling)
        return .init(name: symbol, labels: Array(repeating: "_", count: types.count),
                     parameters: types, result: result.spelling, symbol: symbol)
    }
}

/// Check the builder tree in source order and emit native calls. No
/// callbacks, source text or view descriptions are interpreted at runtime.
struct ViewBody {
    let tree: FileTree
    let index: ValueIndex
    private var code: Body
    private(set) var snapshot: SnapshotPlan?
    private(set) var plan: SharedViewPlan?
    // Bind references to their original state slot or row lane once.
    // A child never looks up its caller's locals or captures screen state.
    private enum Input {
        case text(NodeID)
        case int(SnapshotPlan.Source)
        case bool(SnapshotPlan.Source)
        case dimension(Length?, optional: Bool)
        case enumTag(slot: Int, names: [String])
        case color([SnapshotPlan.Component])
    }
    private enum Length {
        case literal(UInt64), dynamic(SnapshotPlan.Component.Source)
    }
    private var inputs: [String: Input] = [:]
    private var insideChild = false
    private var activeHelpers = Set<NodeID>()
    private var usedHelpers = Set<NodeID>()
    private var helperCalls = 0
    private var screen: FileTree.LiveView? { insideChild ? nil : tree.liveView }

    private var layout: ValueChecker?
    private var layoutInputs: [(address: Int, slot: Int)] = []
    private var layoutRows: [SnapshotPlan.RowLayout] = []
    private var layoutFields: [(field: Int, set: Int?, slot: Int)] = []
    private var storedDimensions: [String: Input] = [:]
    private var geometry: String?
    private var item: (parameter: String, record: FileTree.LiveView.Record)?
    private var storedColors: [String: [UInt64]] = [:]
    private var constants: [String: NodeID] = [:]
    private var states: [String: UInt64] = [:]
    private var slots: [String: Int] = [:]

    private let importedText: [BundleTextModule]

    init(tree: FileTree, index: ValueIndex, viewText: [BundleTextModule] = []) {
        let imports = Set(tree.moduleImports.map(tree.text))
        importedText = viewText.filter { imports.contains($0.target) }
        self.tree = tree
        self.index = index
        if let live = tree.liveView, live.snapshot { snapshot = SnapshotPlan(live, file: tree.file) }
        else if tree.liveView?.shared == true { plan = SharedViewPlan() }
        code = Body(locals: [index.target == .wasm ? .uint : .nativeUInt])
        for (i, item) in index.imports.enumerated() where item.module == "FTLSViewRuntime" {
            slots[item.symbol] = index.functions.count + i
        }
    }

    private enum Kind { case text, stack, view }
    private static let fonts = ["largeTitle", "title", "title2", "title3", "headline", "body", "callout",
                                "subheadline", "footnote", "caption", "caption2"]
    private static let weights = ["ultraLight", "thin", "light", "regular", "medium", "semibold", "bold", "heavy", "black"]
    private static let colors = ["primary", "secondary", "red", "orange", "blue", "green", "purple", "pink"]
    private static let alignments = ["center", "leading", "trailing", "top", "bottom",
                                     "topLeading", "topTrailing", "bottomLeading", "bottomTrailing"]
    private static let shapes = ["Rectangle", "RoundedRectangle", "Circle", "Capsule", "Ellipse"]
    private static let designs = ["default", "monospaced", "rounded", "serif"]

    private func error(_ id: NodeID, _ message: String) -> CompilerDiagnostic {
        tree.file.error(Int(tree[id].offset), message)
    }

    // Validate preview-only child views using normal call and builder
    // rules. Each check gets its own snapshot. Share the expansion limit
    // and the set of checked bodies, never layout, IDs or emitted records.
    @inline(never)
    private mutating func checkPreviews(_ calls: [NodeID]) throws {
        for call in calls {
            var trial = self
            try trial.emit(call, depth: 0)
            usedHelpers = trial.usedHelpers
            helperCalls = trial.helperCalls
        }
    }

    mutating func lower(_ root: NodeID) throws -> Body {
        // Reject callbacks before expanding helpers or selecting records.
        // An unsupported callback must never disappear with its receiver.
        if let member = tree.firstNamedCallback {
            throw error(member, "unsupported named callback '.\(tree.text(member))' in view builder")
        }
        guard tree.children(root).count == 1, let view = tree.children(root).first else {
            throw error(root, "expected a single root view")
        }
        if let live = tree.liveView {
            try bytes(live.name.utf8, at: root)
            try call(.screen, live.navigation ? 1 : 0)
            if let scheme = live.colorScheme { try snapshot?.append(17, [scheme == "light" ? 1 : 2]) }
            for (name, value) in live.colors {
                let channels = try snapshotColor(value, allowStored: false)
                storedColors[name] = channels
            }
            for (name, value) in live.dimensions {
                let bits = try number(value)
                guard abs(Double(bitPattern: bits)) <= 65_536 else { throw error(value, "invalid stored dimension") }
                storedDimensions[name] = .dimension(.literal(bits), optional: false)
            }
            for slot in live.slots where !live.snapshot {
                try bytes(slot.name.utf8, at: root)
                if slot.isBool {
                    try plan?.append(.stateBool, [tree.text(slot.initial) == "true" ? 1 : 0], file: tree.file)
                } else {
                    try call(.stateInt, tree.literal(slot.initial, .int, negative: false, target: .wasm).1)
                }
            }
        }
        constants = tree.viewStrings[root] ?? [:]
        for (slot, name) in (tree.viewBoolStates[root] ?? []).enumerated() {
            states[name] = UInt64(slot)
        }
        if let calls = tree.liveView?.previewCalls, !calls.isEmpty { try checkPreviews(calls) }
        _ = try emit(view, depth: 0, viewport: true)
        if let live = tree.liveView {
            usedHelpers.formUnion(live.usedActionBodies)
            if let unused = live.helpers.values.filter({ !usedHelpers.contains($0.body) }).min(by: {
                tree[$0.body].offset < tree[$1.body].offset
            }) { throw error(unused.body, "unreferenced view helper cannot be checked") }
            if let layout {
                snapshot?.layout = WebAssembly.snapshotLayout(layout.body, inputs: layoutInputs, rows: layoutRows)
            }
            try snapshot?.finish(live, tree: tree)
        }
        code.code.append(.exit)
        return code
    }

    private mutating func call(_ op: ViewOperation, _ values: UInt64...) throws {
        if snapshot != nil {
            try snapshot?.viewOperation(op, values)
            return
        }
        if plan != nil {
            guard let operation = SharedViewPlan.Operation(rawValue: op.rawValue) else {
                throw tree.file.error(0, "unsupported shared view operation '\(op.rawValue)'")
            }
            try plan?.append(operation, values, file: tree.file)
            return
        }
        let signature = op.signature(index.target)
        guard let slot = slots[op.symbol], index.imports[slot - index.functions.count].signature == signature,
              values.count == op.parameters.count else {
            throw tree.file.error(0, "missing or incompatible view runtime function '\(op.symbol)'")
        }
        code.code.append(.get(0))
        for (type, bits) in zip(signature.parameters.dropFirst(), values) { code.code.append(.literal(type, bits)) }
        code.code.append(.call(slot))
    }

    private func argument(_ node: NodeID) -> (String, NodeID) {
        if tree[node].kind == .argument { return (tree.text(node), tree.children(node).first!) }
        return ("_", node)
    }

    private func tag(_ id: NodeID, _ options: [String]) throws -> UInt64 {
        guard tree[id].kind == .member, tree.children(id).isEmpty,
              let value = options.firstIndex(of: tree.text(id)) else {
            throw error(id, "expected a member of " + options.joined(separator: ", "))
        }
        return UInt64(value)
    }

    private func number(_ id: NodeID) throws -> UInt64 {
        let negative = tree[id].kind == .prefix && tree.text(id) == "-"
        let literal = negative ? tree.children(id).first! : id
        guard tree[literal].kind == .integer || tree[literal].kind == .floating else {
            throw error(id, "expected a literal size")
        }
        return try tree.literal(literal, .f64, negative: negative, target: index.target).1
    }

    private mutating func importedString(_ id: NodeID) throws {
        guard let base = tree.children(id).first, tree[base].kind == .reference else {
            throw error(id, "expected a text namespace")
        }
        let owner = tree.text(base), name = tree.text(id)
        guard let live = tree.liveView, !live.reservedNames.contains(owner),
              !tree.moduleImports.contains(where: { tree.text($0) == owner }),
              inputs[owner] == nil, constants[owner] == nil, geometry != owner, item?.parameter != owner else {
            throw error(base, "cannot resolve shadowed text namespace '\(owner)'")
        }
        let matches = importedText.filter { $0.members.contains { $0.owner == owner } }
        guard matches.count == 1,
              let member = matches[0].members.first(where: { $0.owner == owner && $0.name == name }) else {
            throw error(id, "expected one directly imported text property '\(owner).\(name)'")
        }
        try bytes(member.bytes, at: id)
    }

    private mutating func literal(_ id: NodeID) throws {
        let spelling = tree.text(id)
        guard tree[id].kind == .string, !spelling.utf8.contains(92) else {
            throw error(id, "expected plain text without escapes or interpolation")
        }
        try bytes(spelling.utf8.dropFirst().dropLast(), at: id)
    }

    private mutating func bytes(_ input: some Collection<UInt8>, at id: NodeID) throws {
        // The final chunk can split a scalar across words, so the runtime
        // decodes UTF-8 only after all chunks have arrived.
        var bytes = input[...]
        guard bytes.count <= 32_768 else { throw error(id, "text literal exceeds 32 KiB") }
        if snapshot != nil {
            snapshot?.text = Array(bytes)
            return
        }
        if plan != nil {
            plan?.text = Array(bytes)
            return
        }
        while !bytes.isEmpty {
            let count = min(16, bytes.count)
            var a: UInt64 = 0, b: UInt64 = 0
            for (i, byte) in bytes.prefix(count).enumerated() {
                if i < 8 { a |= UInt64(byte) << (i * 8) }
                else { b |= UInt64(byte) << ((i - 8) * 8) }
            }
            try call(.bytes, a, b, UInt64(count))
            bytes = bytes.dropFirst(count)
        }
    }

    private func color(_ arg: NodeID) throws -> (UInt64, UInt64) {
        var base = arg
        var opacity = 1.0.bitPattern
        if tree[arg].kind == .invoke {
            let inputs = tree.children(arg)
            guard inputs.count == 2, let method = inputs.first, tree[method].kind == .member,
                  tree.text(method) == "opacity", let receiver = tree.children(method).first,
                  let amount = inputs.last, argument(amount).0 == "_" else {
                throw error(arg, "expected a Color with literal opacity")
            }
            base = receiver
            opacity = try number(amount)
        }
        guard tree[base].kind == .member, let type = tree.children(base).first,
              tree[type].kind == .reference, tree.text(type) == "Color",
              let tag = Self.colors.firstIndex(of: tree.text(base)) else {
            throw error(arg, "expected a named Color")
        }
        return (UInt64(tag), opacity)
    }

    private func binding(_ arg: NodeID) throws -> UInt64 {
        let (label, value) = argument(arg)
        let projected = tree.text(value)
        guard label == "isOn", tree[value].kind == .reference, projected.hasPrefix("$"),
              let slot = states[String(projected.dropFirst())] else {
            throw error(arg, "expected isOn: followed by a projected @State Bool")
        }
        return slot
    }

    /// A String interpolation reads the current binding during each render.
    /// Keep the branch in the compiled body so only the selected bytes are sent.
    private mutating func conditionalString(_ expression: NodeID) throws {
        let parts = tree.children(expression)
        if snapshot != nil {
            let (slot, inverted) = try snapshotCondition(parts.first!)
            try snapshot?.append(21, [0], source: slot, inverted: inverted)
            for part in parts.dropFirst() {
                try literal(part)
                try call(.keyLiteral)
            }
            return
        }
        guard let test = parts.first, tree[test].kind == .reference, let slot = states[tree.text(test)] else {
            throw error(expression, "expected an @State Bool condition")
        }
        try call(.readBool, slot)
        code.code.append(.branch)
        try literal(parts.dropFirst().first!)
        code.code.append(.alternate)
        try literal(parts.last!)
        code.code.append(.end)
        try call(.keyString)
    }

    private mutating func beginLayout(_ callee: NodeID, row: Bool) throws {
        let name = tree.text(callee)
        guard [.reference, .call].contains(tree[callee].kind), (name == "GridRow") == row else {
            throw error(callee, row ? "expected GridRow" : "expected a stack or grid")
        }
        let labels: [String]
        switch name {
        case "VStack", "HStack": labels = ["alignment", "spacing"]
        case "ZStack": labels = ["alignment"]
        case "Grid": labels = ["alignment", "horizontalSpacing", "verticalSpacing"]
        case "GridRow": labels = []
        default: throw error(callee, "unsupported view builder")
        }
        var next = 0
        var alignment: UInt64 = 0
        var spacing: UInt64?, vertical: UInt64?
        for arg in tree.children(callee) {
            let (label, value) = argument(arg)
            guard let position = labels[next...].firstIndex(of: label) else {
                throw error(arg, "unexpected layout argument")
            }
            next = position + 1
            switch label {
            case "alignment":
                let choices = name == "HStack" ? ["center", "top", "bottom"] :
                    name == "VStack" ? ["center", "leading", "trailing"] : Self.alignments
                alignment = try tag(value, choices)
            case "verticalSpacing": vertical = try number(value)
            default: spacing = try number(value)
            }
        }
        switch name {
        case "GridRow": try call(.row)
        case "Grid": try call(.grid, alignment, spacing == nil ? 0 : 1, spacing ?? 0,
                              vertical == nil ? 0 : 1, vertical ?? 0)
        case "ZStack": try call(.depthStack, alignment)
        default: try call(.stack, name == "HStack" ? 1 : 0, alignment, spacing == nil ? 0 : 1, spacing ?? 0)
        }
    }

    private func bound(_ id: NodeID) -> Input? {
        guard tree[id].kind == .reference else { return nil }
        let name = tree.text(id)
        return inputs[name] ?? (insideChild ? nil : storedDimensions[name])
    }

    private mutating func layoutChecker() -> ValueChecker {
        if let layout { return layout }
        let checker = ValueChecker(index, 0, .init(typeChecking: index.checking))
        checker.body.locals = Array(repeating: .int, count: SnapshotPlan.rendererLocals)
        layout = checker
        return checker
    }

    private func checkLayoutBudget(_ checker: ValueChecker, at node: NodeID) throws {
        guard checker.body.locals.count <= 1024, checker.body.code.count <= 4096 else {
            throw error(node, "layout computation exceeds the guest limit")
        }
    }

    // Check the same arithmetic AST as a Swift function. Bind only the
    // leaves available at this call site, each with its current value.
    private mutating func computedLength(_ node: NodeID, inferred: Bool) throws -> Length {
        let checker = layoutChecker()
        checker.scopes = [[:]]
        checker.boundProjections.removeAll(keepingCapacity: true)
        var pending = [(node, false)]
        var count = 0
        var contextual = false
        while let (id, converting) = pending.popLast() {
            count += 1
            guard count <= 256 else { throw error(id, "layout expression is too large") }
            let name = tree.text(id)
            let parts = tree.children(id)
            switch tree[id].kind {
            case .integer, .floating: continue
            case .member:
                if converting, let (field, type) = recordField(id), case .int = type {
                    checker.boundProjections[id] = loadRowField(field, checker)
                    continue
                }
                guard let address = viewportAddress(id) ?? sizeAddress(id) else {
                    throw error(id, "expected a viewport or size dimension")
                }
                checker.boundProjections[id] = loadLayout(address, .f64, checker)
                contextual = true
                continue
            case .reference:
                if let local = checker.local(name) {
                    guard converting || local.value.type == .scalar(.f64) else {
                        throw error(id, "convert Int to CGFloat explicitly")
                    }
                    continue
                }
                let value: Value
                switch bound(id) {
                case .dimension(let length?, false):
                    contextual = true
                    switch length {
                    case .literal(let bits):
                        checker.body.code.append(.literal(.f64, bits))
                        value = checker.scalar(.f64)
                    case .dynamic(.memory(let address)): value = loadLayout(address, .f64, checker)
                    case .dynamic(.computed(let slot)): value = Value(type: .scalar(.f64), first: slot, count: 1)
                    }
                case .int(.state(let slot)): value = loadLayout(8192 + slot * 8, .int, checker)
                case .int(.field(let field)): value = loadRowField(field, checker)
                case .int(.constant(let bits)):
                    checker.body.code.append(.literal(.int, bits))
                    value = checker.scalar(.int)
                case nil:
                    guard let slot = screen?.slots.firstIndex(where: { $0.name == name && $0.isInt }) else {
                        throw error(id, "unknown layout input")
                    }
                    value = loadLayout(8192 + slot * 8, .int, checker)
                default: throw error(id, "expected a numeric layout input")
                }
                guard converting || value.type == .scalar(.f64) else {
                    throw error(id, "convert Int to CGFloat explicitly")
                }
                try checker.bind(id, value, mutable: false)
                continue
            case .prefix where name == "-": break
            case .binary where ["+", "-", "*", "/"].contains(name): break
            case .call where ["min", "max", "abs", "CGFloat"].contains(name):
                guard inputs[name] == nil, screen?.helpers[name] == nil, name != geometry,
                      !index.imports.contains(where: { $0.name == name && $0.visible(in: tree) }),
                      storedColors[name] == nil, storedDimensions[name] == nil,
                      screen?.slots.contains(where: { $0.name == name }) != true,
                      parts.count == (name == "min" || name == "max" ? 2 : 1) else {
                    throw error(id, "invalid layout call")
                }
                if name == "CGFloat" {
                    guard let operand = parts.first, tree[operand].kind == .reference ||
                            (tree[operand].kind == .member && recordField(operand) != nil) else {
                        throw error(id, "expected a scalar input for CGFloat conversion")
                    }
                    contextual = true
                    pending.append((operand, true))
                    continue
                }
            default: throw error(id, "unsupported layout expression")
            }
            for part in parts.reversed() { pending.append((part, false)) }
        }
        guard contextual || !inferred else { throw error(node, "annotate the layout constant with CGFloat") }
        let value = try checker.require(node, .scalar(.f64))
        try checkLayoutBudget(checker, at: node)
        return .dynamic(.computed(value.first))
    }

    private mutating func loadRowField(_ field: Int, _ checker: ValueChecker, inSet set: Int? = nil) -> Value {
        if let input = layoutFields.first(where: { $0.field == field && $0.set == set }) {
            return Value(type: .scalar(.int), first: input.slot, count: 1)
        }
        let value = checker.allocate(.scalar(.int))
        layoutFields.append((field, set, value.first))
        return value
    }

    private mutating func loadLayout(_ address: Int, _ type: Scalar, _ checker: ValueChecker) -> Value {
        if let input = layoutInputs.first(where: { $0.address == address }) {
            return Value(type: .scalar(type), first: input.slot, count: 1)
        }
        let value = checker.allocate(.scalar(type))
        layoutInputs.append((address, value.first))
        return value
    }

    private mutating func pushLength(_ length: Length, _ checker: ValueChecker) {
        switch length {
        case .literal(let bits): checker.body.code.append(.literal(.f64, bits))
        case .dynamic(.computed(let slot)): checker.body.code.append(.get(slot))
        case .dynamic(.memory(let address)):
            let input = loadLayout(address, .f64, checker)
            checker.body.code.append(.get(input.first))
        }
    }

    private mutating func updateLength(_ node: NodeID, mutable: Set<String>,
                                       when condition: (slot: Int, tag: UInt64)? = nil) throws {
        let parts = tree.children(node)
        let op = tree.text(node)
        guard tree[node].kind == .assign, let lhs = parts.first, let rhs = parts.last,
              tree[lhs].kind == .reference, mutable.contains(tree.text(lhs)),
              case .dimension(let old?, false) = bound(lhs), ["=", "+=", "-="].contains(op) else {
            throw error(node, "expected an assignment to a local CGFloat variable")
        }
        // Each update gets a fresh local. A prior binding can still name
        // the old value, including a copy made before a conditional update.
        let checker = layoutChecker()
        pushLength(old, checker)
        let next = checker.scalar(.f64)
        if let condition {
            checker.body.code += [.get(condition.slot), .literal(.int, condition.tag), .binary(.eq, .int), .branch]
        }
        let value = try length(rhs)
        if op != "=" { checker.body.code.append(.get(next.first)) }
        pushLength(value, checker)
        if op != "=" { checker.body.code.append(.binary(op == "+=" ? .add : .sub, .f64)) }
        checker.body.code.append(.set(next.first))
        if condition != nil { checker.body.code.append(.end) }
        inputs[tree.text(lhs)] = .dimension(.dynamic(.computed(next.first)), optional: false)
        try checkLayoutBudget(checker, at: node)
    }

    private mutating func layoutSwitch(_ node: NodeID, mutable: Set<String>) throws {
        let parts = tree.children(node)
        guard let subject = parts.first, tree.text(node) == "exhaustive" else {
            throw error(node, "expected an exhaustive layout switch")
        }
        let checker = layoutChecker()
        let slot: Int, names: [String], optional: Bool
        if let (field, type) = recordField(subject), case .optionalEnum(_, let cases) = type {
            slot = loadRowField(field, checker).first
            names = cases
            optional = true
        } else if case .enumTag(let value, let cases) = bound(subject) {
            slot = value
            names = cases
            optional = false
        } else { throw error(subject, "expected an optional enum field or an unwrapped enum") }
        var seen = Set<Int>()
        for arm in parts.dropFirst() {
            let pieces = tree.children(arm)
            guard tree[arm].kind == .arm, pieces.count == 2, let pattern = pieces.first, let block = pieces.last,
                  tree[block].kind == .block, tree.children(pattern).isEmpty else {
                throw error(arm, "expected one enum case or nil per arm")
            }
            let tag: Int
            if optional, tree[pattern].kind == .reference, tree.text(pattern) == "nil" { tag = 0 }
            else if tree[pattern].kind == .member, let index = names.firstIndex(of: tree.text(pattern)) {
                tag = index + 1
            } else { throw error(pattern, "unknown layout switch case") }
            guard seen.insert(tag).inserted else { throw error(pattern, "duplicate layout switch case") }
            for update in tree.children(block) {
                try updateLength(update, mutable: mutable, when: (slot, UInt64(tag)))
            }
        }
        guard seen.count == names.count + (optional ? 1 : 0) else { throw error(node, "non-exhaustive layout switch") }
        try checkLayoutBudget(checker, at: node)
    }

    private mutating func layoutPredicate(_ id: NodeID, _ checker: ValueChecker) throws {
        let parts = tree.children(id), name = tree.text(id)
        if tree[id].kind == .binary, name == "||" || name == "&&",
           let lhs = parts.first, let rhs = parts.last {
            try layoutPredicate(lhs, checker)
            checker.body.code.append(.booleanBranch)
            if name == "||" { checker.body.code += [.literal(.bool, 1), .alternate] }
            try layoutPredicate(rhs, checker)
            if name == "&&" { checker.body.code += [.alternate, .literal(.bool, 0)] }
            checker.body.code.append(.end)
        } else if tree[id].kind == .prefix, name == "!", let operand = parts.first {
            try layoutPredicate(operand, checker)
            checker.body.code.append(.not)
        } else if tree[id].kind == .invoke, parts.count == 2, let method = parts.first,
                  tree[method].kind == .member, tree.text(method) == "contains",
                  let base = tree.children(method).first, tree[base].kind == .reference,
                  bound(base) == nil, let live = screen,
                  let slot = live.slots.firstIndex(where: { $0.name == tree.text(base) }),
                  case .intSet = live.slots[slot].kind, let key = parts.last,
                  let (field, type) = recordField(key), case .int = type {
            let flag = loadRowField(field, checker, inSet: slot)
            checker.body.code.append(.get(flag.first))
        } else if let (field, type) = recordField(id), case .bool = type {
            let flag = loadRowField(field, checker)
            checker.body.code.append(.get(flag.first))
        } else if tree[id].kind == .reference, bound(id) == nil,
                  let slot = screen?.slots.firstIndex(where: { $0.name == name && $0.isBool }) {
            let flag = loadLayout(8192 + 8 * slot, .int, checker)
            checker.body.code.append(.get(flag.first))
        } else { throw error(id, "unsupported layout condition") }
    }

    private func validLayoutName(_ name: String) -> Bool {
        !["self", "nil", "CGFloat", "min", "max", "abs"].contains(name) &&
            inputs[name] == nil && name != geometry && name != item?.parameter &&
            storedColors[name] == nil && storedDimensions[name] == nil && screen?.helpers[name] == nil &&
            screen?.slots.contains(where: { $0.name == name }) != true
    }

    private mutating func layoutBranch(_ node: NodeID, mutable: Set<String>, depth: Int) throws {
        let parts = tree.children(node)
        guard depth < 8, let test = parts.first else { throw error(node, "layout conditions exceed nesting limit") }
        let checker = layoutChecker()
        let outer = inputs
        // Seed the join locals before the branch. An omitted else leaves
        // them unchanged. Branch-local declarations never escape.
        var joins: [(String, Int)] = []
        for name in mutable.sorted() {
            guard case .dimension(let value?, false) = inputs[name] else { throw error(node, "invalid layout local") }
            pushLength(value, checker)
            joins.append((name, checker.scalar(.f64).first))
        }
        if tree[test].kind == .conditions {
            let conditions = tree.children(test)
            guard conditions.count == 1, let binding = conditions.first,
                  tree[binding].kind == .optionalBinding, validLayoutName(tree.text(binding)),
                  let rhs = tree.children(binding).first, tree[rhs].kind == .reference, bound(rhs) == nil,
                  let live = screen, let slot = live.slots.firstIndex(where: { $0.name == tree.text(rhs) }),
                  case .optionalEnum(_, let names) = live.slots[slot].kind else {
                throw error(test, "expected a distinct binding for optional enum state")
            }
            let tag = loadLayout(8192 + slot * 8, .int, checker)
            inputs[tree.text(binding)] = .enumTag(slot: tag.first, names: names)
            checker.body.code.append(.get(tag.first))
        } else {
            try layoutPredicate(test, checker)
        }
        checker.body.code.append(.branch)
        for (index, block) in parts.dropFirst().enumerated() {
            if index != 0 { checker.body.code.append(.alternate) }
            try layoutBindings(tree.children(block)[...], updates: true, inherited: mutable, depth: depth + 1)
            for (name, slot) in joins {
                guard case .dimension(let value?, false) = inputs[name] else { throw error(block, "invalid layout update") }
                pushLength(value, checker)
                checker.body.code.append(.set(slot))
            }
            inputs = outer
        }
        checker.body.code.append(.end)
        for (name, slot) in joins { inputs[name] = .dimension(.dynamic(.computed(slot)), optional: false) }
        try checkLayoutBudget(checker, at: node)
    }

    private mutating func layoutBindings(_ nodes: ArraySlice<NodeID>, updates: Bool = false,
                                         inherited: Set<String> = [], depth: Int = 0) throws {
        guard nodes.count <= 32 else { throw error(nodes.first!, "too many layout bindings") }
        var mutable = inherited
        for node in nodes {
            if updates, tree[node].kind == .branch {
                try layoutBranch(node, mutable: mutable, depth: depth)
                continue
            }
            let name = tree.text(node), parts = tree.children(node)
            if updates, tree[node].kind == .assign {
                try updateLength(node, mutable: mutable)
                continue
            }
            if updates, tree[node].kind == .statementSwitch {
                try layoutSwitch(node, mutable: mutable)
                continue
            }
            let variable = updates && tree[node].kind == .variable
            guard tree[node].kind == .constant || variable, parts.count == 2, let type = parts.first,
                  let value = parts.last, ["", "CGFloat"].contains(tree.text(type)),
                  validLayoutName(name) else {
                throw error(node, "expected a distinct CGFloat binding")
            }
            let length = try length(value, inferred: tree.text(type).isEmpty)
            inputs[name] = .dimension(length, optional: false)
            if variable { mutable.insert(name) }
        }
    }

    private mutating func length(_ node: NodeID, inferred: Bool = false) throws -> Length {
        if tree[node].kind == .call, let helper = screen?.helpers[tree.text(node)] {
            guard helper.result == .dimension else { throw error(node, "expected a CGFloat helper") }
            return try withHelper(helper, at: node) { view, result in try view.length(result) }
        }
        if tree[node].kind == .binary, tree.text(node) == "??",
           let lhs = tree.children(node).first, let rhs = tree.children(node).last,
           case .dimension(let value, true) = bound(lhs) {
            let fallback = try length(rhs)
            return value ?? fallback
        }
        if let input = bound(node) {
            guard case .dimension(let value?, false) = input else { throw error(node, "expected a CGFloat value") }
            return value
        }
        if let address = viewportAddress(node) { return .dynamic(.memory(address)) }
        let literal = tree[node].kind == .prefix && tree.text(node) == "-" ? tree.children(node).first! : node
        if inferred || ![.integer, .floating].contains(tree[literal].kind) {
            return try computedLength(node, inferred: inferred)
        }
        let bits = try number(node)
        guard abs(Double(bitPattern: bits)) <= 65_536 else { throw error(node, "invalid view dimension") }
        return .literal(bits)
    }

    private mutating func input(_ node: NodeID, as type: ValueType) throws -> Input {
        let name = tree.text(node)
        let slot = tree[node].kind == .reference ? screen?.slots.firstIndex { $0.name == name } : nil
        switch type {
        case .string:
            if case .text(let id) = bound(node) { return .text(id) }
            if tree[node].kind == .string && !name.utf8.contains(92) { return .text(node) }
        case .scalar(.int), .bool:
            if let value = bound(node) {
                switch (value, type) {
                case (.int, .scalar(.int)), (.bool, .bool): return value
                default: break
                }
            } else if let slot, let property = screen?.slots[slot] {
                if property.isInt && type == .scalar(.int) { return .int(.state(slot)) }
                if property.isBool && type == .bool { return .bool(.state(slot)) }
            } else if let (index, field) = recordField(node) {
                if case .int = field, type == .scalar(.int) { return .int(.field(index)) }
                if case .bool = field, type == .bool { return .bool(.field(index)) }
            } else if type == .bool, tree[node].kind == .boolean {
                return .bool(.constant(name == "true" ? 1 : 0))
            } else if type == .scalar(.int) {
                if tree[node].kind == .binary, name == "%" || name == "/",
                   let lhs = tree.children(node).first, let rhs = tree.children(node).last,
                   case .int(.constant(let bits)) = bound(lhs) {
                    let value = Int32(truncatingIfNeeded: bits)
                    let divisor = Int32(truncatingIfNeeded: try SnapshotPlan.intCell(rhs, tree: tree))
                    guard divisor != 0, !(value == .min && divisor == -1) else {
                        throw error(node, "invalid constant Int division")
                    }
                    let result = name == "%" ? value % divisor : value / divisor
                    return .int(.constant(UInt64(UInt32(bitPattern: result))))
                }
                return .int(.constant(try SnapshotPlan.intCell(node, tree: tree)))
            }
        case .scalar(.f64): return .dimension(try length(node), optional: false)
        case .optional(.scalar(.f64)):
            if tree[node].kind == .reference, name == "nil" { return .dimension(nil, optional: true) }
            if case .dimension(let value, _) = bound(node) { return .dimension(value, optional: true) }
            return .dimension(try length(node), optional: true)
        default: break
        }
        throw error(node, "expected a matching '\(type.name)' view input")
    }

    private func defaultInput(_ value: Field.Default, as type: ValueType, at id: NodeID) throws -> Input {
        switch (type, value) {
        case (.optional(.scalar(.f64)), .absent): return .dimension(nil, optional: true)
        case (.scalar(.f64), .scalar(_, let bits)), (.optional(.scalar(.f64)), .scalar(_, let bits)):
            guard abs(Double(bitPattern: bits)) <= 65_536 else { throw error(id, "invalid view dimension") }
            return .dimension(.literal(bits), optional: type != type.payload)
        case (.scalar(.int), .scalar(_, let bits)): return .int(.constant(bits))
        case (.bool, .scalar(_, let bits)): return .bool(.constant(bits))
        default: throw error(id, "unsupported view input default")
        }
    }

    private mutating func withHelper<Result>(_ helper: FileTree.LiveView.Helper, at id: NodeID,
                                             evaluate: (inout Self, NodeID) throws -> Result) throws -> Result {
        helperCalls += 1
        guard activeHelpers.count < 32, helperCalls <= 1024 else { throw error(id, "view helper expansion limit") }
        let child = helper.kind == .view
        let name = tree.text(id)
        guard inputs[name] == nil, name != geometry, name != item?.parameter, !insideChild || child,
              (helper.kind == .getter) == (tree[id].kind == .reference),
              activeHelpers.insert(helper.body).inserted else {
            throw error(id, "recursive, inaccessible or incorrectly called view helper")
        }
        usedHelpers.insert(helper.body)
        var arguments = tree.children(id)[...]
        var bindings: [String: Input] = [:]
        var row: (parameter: String, record: FileTree.LiveView.Record)?
        let fields = child ? index.layouts[.record(tree.text(id))]?.fields : nil
        for (offset, parameter) in helper.parameters.enumerated() {
            let name = tree.text(parameter)
            let parts = tree.children(parameter)
            let spelling = tree.text(parts.first!)
            let label = child ? name : (parts.count < 2 ? "_" : tree.text(parts.dropFirst().first!))
            let next = arguments.first.map(argument)
            let field = fields?[offset]
            let supplied = field?.takesArgument(next?.0) ?? (label == next?.0)
            if supplied { arguments = arguments.dropFirst() }
            if !child, let item, spelling == item.record.name {
                guard supplied, parts.count <= 2, let arg = next?.1, tree[arg].kind == .reference,
                      tree.text(arg) == item.parameter, row == nil else {
                    throw error(id, "expected the current ForEach element")
                }
                row = (name, item.record)
                continue
            }
            guard ["Int","String","Bool","CGFloat","CGFloat?"].contains(spelling),
                  let type = index.resolve(spelling) else { throw error(parameter, "unsupported view input type") }
            var fallback = field?.memberDefault
            if !child, parts.count == 3 {
                fallback = try index.memberDefault(parts.last!, type: type, tree: tree)
            }
            if supplied, let value = next?.1 { bindings[name] = try input(value, as: type) }
            else if let fallback { bindings[name] = try defaultInput(fallback, as: type, at: parameter) }
            else { throw error(id, "expected view input '\(label)' in declaration order") }
        }
        guard arguments.isEmpty else { throw error(arguments.first!, "unexpected view argument") }
        let statements = tree.children(helper.body)
        guard var result = statements.last else {
            throw error(helper.body, "expected one view result")
        }
        if helper.result == .integer && statements.count != 1 {
            throw error(result, "expected a single row lookup")
        }
        let explicitReturn = tree[result].kind == .exit
        if explicitReturn {
            guard let value = tree.children(result).first else { throw error(result, "expected a returned result") }
            result = value
        } else if helper.result == .dimension && statements.count > 1 {
            throw error(result, "expected return in a multi-statement CGFloat helper")
        }
        let saved = (inputs, insideChild, geometry, item)
        defer {
            (inputs, insideChild, geometry, item) = saved
            activeHelpers.remove(helper.body)
        }
        inputs = bindings
        insideChild = child
        geometry = nil
        item = row
        for property in helper.colorGetters {
            inputs[property.name] = .color(try colorSwitch(property.body))
        }
        try layoutBindings(statements.dropLast(), updates: helper.kind == .method && explicitReturn)
        return try evaluate(&self, result)
    }

    private func solidColor(_ id: NodeID) -> Bool {
        switch tree[id].kind {
        case .reference: return !insideChild && bound(id) == nil && storedColors[tree.text(id)] != nil
        case .call: return tree.text(id) == "Color"
        case .member:
            guard let base = tree.children(id).first else { return false }
            return tree[base].kind == .reference && tree.text(base) == "Color"
        default: return false
        }
    }

    private func viewportBackground(_ id: NodeID) -> (color: NodeID, ignoresSafeArea: Bool)? {
        if solidColor(id) { return (id, false) }
        let parts = tree.children(id)
        guard tree[id].kind == .invoke, parts.count == 1, let method = parts.first,
              tree[method].kind == .member, tree.text(method) == "ignoresSafeArea",
              let color = tree.children(method).first, solidColor(color) else { return nil }
        return (color, true)
    }

    private mutating func viewportFrame(alignment: UInt64) throws {
        try snapshot?.append(23, [1,0,1,0,alignment], components: [
            .init(argument: 1, source: .memory(8704)), .init(argument: 3, source: .memory(8712))
        ])
    }

    // Admit only adjacent complementary filters with exactly the same
    // binding and body. The renderer shares one row site across both passes.
    private struct Filter {
        let collection: String
        let test: SnapshotPlan.Partition
        let body: NodeID
    }

    private func rowFilter(_ id: NodeID) throws -> Filter? {
        let parts = tree.children(id)
        guard tree[id].kind == .builder, let call = parts.first, tree[call].kind == .call,
              tree.text(call) == "ForEach", tree.children(call).count == 1,
              let source = tree.children(call).first, tree[source].kind == .transform,
              let method = tree.children(source).first, tree.text(method) == "filter" else { return nil }
        guard tree[method].kind == .member, let base = tree.children(method).first,
              tree[base].kind == .reference, inputs[tree.text(base)] == nil,
              let record = screen?.slots.first(where: { $0.name == tree.text(base) })?.record,
              let predicate = tree.children(source).last else { throw error(source, "expected a filtered record array") }
        let inverted = tree[predicate].kind == .prefix && tree.text(predicate) == "!"
        let test = inverted ? tree.children(predicate).first! : predicate
        guard tree[test].kind == .member, let row = tree.children(test).first,
              tree[row].kind == .reference, tree.text(row) == tree.text(source),
              let field = record.fields.firstIndex(where: { $0.name == tree.text(test) }),
              case .bool = record.fields[field].type else {
            throw error(predicate, "expected a Bool field or its negation in a row filter")
        }
        return Filter(collection: tree.text(base), test: .init(field: field, inverted: inverted), body: parts.last!)
    }

    private func sameBody(_ first: NodeID, _ second: NodeID) -> Bool {
        var pending = [(first, second)]
        while let (a, b) = pending.popLast() {
            let left = tree.children(a), right = tree.children(b)
            guard tree[a].kind == tree[b].kind, tree.text(a).utf8.elementsEqual(tree.text(b).utf8),
                  left.count == right.count else { return false }
            pending.append(contentsOf: zip(left, right))
        }
        return true
    }

    private mutating func emitRows(_ id: NodeID, callee: NodeID, children: ArraySlice<NodeID>,
                                   depth: Int, allowRows: Bool, filter: Filter?) throws -> Kind {
        let args = tree.children(callee)
        let parameter = tree.text(id)
        guard allowRows, item == nil, parameter != geometry, !parameter.isEmpty, !["self", "nil"].contains(parameter),
              inputs[parameter] == nil, storedDimensions[parameter] == nil, let live = screen,
              !live.slots.contains(where: { $0.name == parameter }),
              !live.colors.contains(where: { $0.name == parameter }) else {
            throw error(id, "expected ForEach over a record array in a stack with a distinct parameter")
        }
        if args.count == 2, let range = args.first, tree[range].kind == .binary,
           tree.text(range) == "..<", let second = args.last {
            let (label, path) = argument(second)
            guard label == "id", tree[path].kind == .keyPath, let key = tree.children(path).first,
                  tree[key].kind == .reference, tree.text(key) == "$0",
                  let start = tree.children(range).first, let end = tree.children(range).last else {
                throw error(id, "expected id: \\.self on a literal range")
            }
            let lower = Int32(truncatingIfNeeded: try SnapshotPlan.intCell(start, tree: tree))
            let upper = Int32(truncatingIfNeeded: try SnapshotPlan.intCell(end, tree: tree))
            guard lower < upper, Int64(upper) - Int64(lower) <= 32, !children.isEmpty else {
                throw error(range, "expected 1...32 elements and a nonempty ForEach body")
            }
            try snapshot?.beginRange()
            defer {
                inputs[parameter] = nil
                snapshot?.endRange()
            }
            for index in lower..<upper {
                inputs[parameter] = .int(.constant(UInt64(UInt32(bitPattern: index))))
                snapshot?.beginElement(index)
                for child in children { try emit(child, depth: depth + 1) }
            }
            return .view
        }
        guard args.count == 1, let arg = args.first,
              tree[arg].kind == .reference || filter != nil else {
            throw error(id, "expected a record array or literal range in ForEach")
        }
        let collection = filter?.collection ?? tree.text(arg)
        guard inputs[collection] == nil,
              let record = live.slots.first(where: { $0.name == collection })?.record else {
            throw error(id, "expected a record array or literal range in ForEach")
        }
        item = (parameter, record)
        try snapshot?.beginRows(partition: filter?.test)
        let start = layout?.body.code.count ?? 0
        layoutFields.removeAll(keepingCapacity: true)
        for child in children { try emit(child, depth: depth + 1) }
        try snapshot?.endRows()
        if !layoutFields.isEmpty, let layout, let loop = snapshot?.loops.last {
            layoutRows.append(.init(record: loop.lowerBound, code: start..<layout.body.code.count, fields: layoutFields))
        }
        item = nil
        return .view
    }

    @discardableResult
    private mutating func emit(_ id: NodeID, depth: Int, row: Bool = false, allowRows: Bool = false,
                               viewport: Bool = false, filter: Filter? = nil) throws -> Kind {
        guard depth < 32, code.code.count < 80_000 else { throw error(id, "view builder exceeds lowering limit") }
        if snapshot != nil, tree[id].kind == .call || tree[id].kind == .reference,
           let helper = tree.liveView?.helpers[tree.text(id)] {
            guard helper.result == .view else { throw error(id, "expected a view result") }
            _ = try withHelper(helper, at: id) { view, result in
                try view.emit(result, depth: depth + 1)
            }
            return .view
        }
        if snapshot != nil, solidColor(id) {
            let channels = try snapshotColor(id)
            try snapshot?.append(28, [0,0])
            try snapshot?.append(29, channels)
            return .view
        }
        let parts = tree.children(id)
        switch tree[id].kind {
        case .branch where snapshot != nil:
            let (slot, inverted) = try snapshotCondition(parts.first!)
            try snapshot?.append(18, [0], source: slot, inverted: inverted)
            let branches = parts.dropFirst()
            for child in tree.children(branches.first!) { try emit(child, depth: depth + 1) }
            try snapshot?.append(19)
            if branches.count == 2 {
                for child in tree.children(branches.last!) { try emit(child, depth: depth + 1) }
            }
            try snapshot?.append(20)
            return .view
        case .builder:
            let callee = parts.first!, name = tree.text(callee)
            let children = tree.children(parts.last!)
            if name == "GeometryReader", snapshot != nil {
                let parameter = tree.text(id)
                guard viewport, tree[callee].kind == .reference,
                      !parameter.isEmpty, !["self", "nil"].contains(parameter),
                      let live = tree.liveView, !live.slots.contains(where: { $0.name == parameter }),
                      !live.colors.contains(where: { $0.name == parameter }),
                      storedDimensions[parameter] == nil, live.helpers[parameter] == nil,
                      let child = children.last, tree[child].kind != .branch else {
                    throw error(id, "expected a full-viewport GeometryReader with a distinct parameter and one child")
                }
                let saved = (geometry, inputs)
                defer { (geometry, inputs) = saved }
                geometry = parameter
                try layoutBindings(children.dropLast())
                snapshot?.useViewport()
                try emit(child, depth: depth + 1)
                try viewportFrame(alignment: 5)
                return .view
            }
            if name == "ForEach", snapshot != nil {
                return try emitRows(id, callee: callee, children: children, depth: depth,
                                    allowRows: allowRows, filter: filter)
            }
            if let slot = tree.liveView?.actions[id] {
                let args = tree.children(callee)
                guard args.count == 1, let title = args.first else { throw error(id, "expected a Button title") }
                try literal(title)
                if let live = tree.liveView, live.shared, !live.snapshot {
                    try call(.button, UInt64(slot), UInt64(live.targets[slot]))
                } else { try call(.button, UInt64(slot)) }
                return .view
            }
            if name == "Toggle", !row, tree[callee].kind == .call {
                let args = tree.children(callee)
                guard args.count == 1, let arg = args.first, children.count == 1, let label = children.first else {
                    throw error(id, "expected one Toggle binding and one label")
                }
                let slot = try binding(arg)
                try emit(label, depth: depth + 1)
                try call(.toggleLabel, slot)
                return .view
            }
            try beginLayout(callee, row: row)
            guard !children.isEmpty else { throw error(id, "empty view builder") }
            // A solid color and the reader both accept the stack's entire
            // proposal. Only the background may paint into safe areas.
            // Never propagate this through general recursion.
            if snapshot != nil, viewport, name == "ZStack", tree.text(id).isEmpty,
               children.count == 2, let first = children.first, let background = viewportBackground(first),
               let reader = children.last, tree[reader].kind == .builder,
               let base = tree.children(reader).first, tree.text(base) == "GeometryReader" {
                try emit(background.color, depth: depth + 1)
                try viewportFrame(alignment: 0)
                if background.ignoresSafeArea { try snapshot?.append(48) }
                try emit(reader, depth: depth + 1, viewport: true)
                try call(.end)
                return .stack
            }
            var remaining = children
            while let child = remaining.popFirst() {
                if name == "Grid" && tree[child].kind != .builder { throw error(child, "expected a GridRow") }
                let filter = snapshot == nil ? nil : try rowFilter(child)
                if let filter {
                    guard let next = remaining.popFirst(), let other = try rowFilter(next),
                          filter.collection == other.collection, filter.test.field == other.test.field,
                          filter.test.inverted != other.test.inverted, tree.text(child) == tree.text(next),
                          sameBody(filter.body, other.body) else {
                        throw error(child, "expected adjacent complementary filters with identical row bodies")
                    }
                }
                try emit(child, depth: depth + 1, row: name == "Grid", allowRows: name != "Grid", filter: filter)
            }
            try call(.end)
            return .stack
        case .call where parts.isEmpty && ["Divider", "Spacer"].contains(tree.text(id)):
            try call(tree.text(id) == "Divider" ? .divider : .spacer)
            return .view
        case .call where tree.text(id) == "Toggle" && parts.count == 2:
            let (first, title) = argument(parts.first!)
            guard first == "_" else { throw error(id, "expected a Toggle title") }
            try literal(title)
            try call(.toggleTitle, binding(parts.last!))
            return .view
        case .call where tree.text(id) == "Label" && parts.count == 2:
            let (first, title) = argument(parts.first!)
            let (second, image) = argument(parts.last!)
            guard first == "_", second == "systemImage" else { throw error(id, "expected Label title and systemImage") }
            try literal(title)
            try call(.labelTitle)
            try literal(image)
            try call(.label)
            return .view
        case .call where tree.text(id) == "Text" && parts.count == 1:
            let (label, text) = argument(parts.first!)
            guard label == "_" || label == "verbatim" else { throw error(id, "unknown Text initializer") }
            if tree[text].kind == .interpolation, label == "_" {
                try call(.beginKey)
                for segment in tree.children(text) {
                    if tree[segment].kind == .string {
                        try literal(segment)
                        try call(.keyLiteral)
                    } else {
                        let value = tree.children(segment).first!
                        let args = tree.children(value)
                        if let input = bound(value) {
                            guard case .int(let source) = input else { throw error(value, "expected an Int view input") }
                            try snapshot?.append(8, [0], source: source)
                        } else if let (field, type) = recordField(value) {
                            guard case .int = type else { throw error(value, "expected an Int record field") }
                            try snapshot?.append(8, [0], source: .field(field))
                        } else if tree[value].kind == .reference, let live = screen,
                           let slot = live.slots.firstIndex(where: { $0.name == tree.text(value) && $0.isInt }) {
                            if live.shared { try call(.keyInt, UInt64(slot)) }
                            else { try call(.keyInt) }
                        } else if snapshot != nil, tree[value].kind == .call,
                                  let helper = screen?.helpers[tree.text(value)], helper.result == .integer {
                            let source = try withHelper(helper, at: value) { view, result in
                                try view.rowSearch(result, contains: false)
                            }
                            try snapshot?.append(8, [0], source: source)
                        } else if tree[value].kind == .conditional {
                            try conditionalString(value)
                        } else if tree[value].kind == .call, tree.text(value) == "Image",
                           args.count == 1, let arg = args.first, argument(arg).0 == "systemName" {
                            try literal(argument(arg).1)
                            try call(.keyImage)
                        } else {
                            guard try emit(value, depth: depth + 1) == .text else {
                                throw error(value, "expected interpolated Text, Image or conditional String")
                            }
                            try call(.keyText)
                        }
                    }
                }
                try call(.endKey)
            } else if case .text(let string) = bound(text) {
                try literal(string)
                try call(.text, 1)
            } else if tree[text].kind == .reference, let stored = constants[tree.text(text)] {
                try literal(stored)
                try call(.text, 1)
            } else if tree[text].kind == .member, !importedText.isEmpty {
                // Text(String) displays the value verbatim, including any
                // Markdown delimiters. It is never a localized literal key.
                try importedString(text)
                try call(.text, 1)
            } else {
                try literal(text)
                try call(.text, label == "verbatim" ? 1 : 0)
            }
            return .text
        case .invoke:
            let member = parts.first!
            guard tree[member].kind == .member, let base = tree.children(member).first else {
                throw error(id, "expected a view modifier")
            }
            let name = tree.text(member)
            let args = parts.dropFirst()
            if name == "fill", tree[base].kind == .call, let shape = Self.shapes.firstIndex(of: tree.text(base)),
               args.count == 1, let arg = args.first, argument(arg).0 == "_" {
                let inputs = tree.children(base)
                var radius: UInt64 = 0
                if tree.text(base) == "RoundedRectangle" {
                    guard inputs.count == 1, let input = inputs.first, argument(input).0 == "cornerRadius" else {
                        throw error(base, "expected a corner radius")
                    }
                    radius = try number(argument(input).1)
                } else if !inputs.isEmpty { throw error(base, "unexpected shape arguments") }
                if snapshot != nil {
                    guard (0...65_536).contains(Double(bitPattern: radius)) else {
                        throw error(base, "invalid shape radius")
                    }
                    try snapshot?.append(28, [UInt64(shape), radius])
                    try appendColor(29, arg)
                    return .view
                }
                let (color, opacity) = try color(arg)
                try call(.fill, UInt64(shape), radius, color, opacity)
                return .view
            }
            let kind = try emit(base, depth: depth + 1)
            return try applyModifier(name, member: member, at: id, args: args, kind: kind)
        default: throw error(id, "unsupported view builder expression")
        }
    }

    // Modifier dispatch happens after recursively emitting the base. Keep its
    // temporaries out of every recursive frame in unoptimized Wasm builds.
    private mutating func applyModifier(_ name: String, member: NodeID, at id: NodeID,
                                        args: ArraySlice<NodeID>, kind: Kind) throws -> Kind {
        if snapshot != nil, try snapshotModifier(name, args: Array(args), kind: kind, at: id) {
            return name == "foregroundColor" || name == "multilineTextAlignment" ? .text : .view
        }
        if tree.liveView != nil {
            if name == "padding", args.isEmpty {
                try call(.inset)
                return .view
            }
            if name == "navigationTitle", args.count == 1, let title = args.first {
                try literal(title)
                try call(.navigationTitle)
                return .view
            }
            if name == "buttonStyle", args.count == 1, let style = args.first {
                try call(.buttonStyle, tag(style, ["automatic", "bordered", "borderedProminent"]))
                return .view
            }
            if name == "frame", args.count == 2, let x = args.first, let y = args.last,
               argument(x).0 == "maxWidth", argument(y).0 == "maxHeight" {
                _ = try tag(argument(x).1, ["infinity"])
                _ = try tag(argument(y).1, ["infinity"])
                try call(.expandBoth)
                return .view
            }
        }
        if kind == .text, name == "underline" || name == "strikethrough" {
            var color: UInt64 = 0
            if !args.isEmpty {
                guard args.count == 1, let first = args.first, argument(first).0 == "color" else {
                    throw error(id, "expected color argument")
                }
                color = try tag(argument(first).1, Self.colors) + 1
            }
            try call(name == "underline" ? .underline : .strike, color)
            return .text
        }
        if name == "frame", (1...2).contains(args.count), let first = args.first {
            var alignment: UInt64 = 0
            if args.count == 2 {
                let (label, value) = argument(args.last!)
                if label == "height", argument(first).0 == "width" {
                    try call(.dimensions, number(argument(first).1), number(value))
                    return .view
                }
                guard label == "alignment" else { throw error(id, "expected frame alignment") }
                alignment = try tag(value, ["center", "leading", "trailing"])
            }
            let (label, value) = argument(first)
            if label == "width" {
                try call(.width, number(value), alignment)
            } else if label == "maxWidth", tree[value].kind == .member, tree.children(value).isEmpty,
                      tree.text(value) == "infinity" {
                try call(.expand, alignment)
            } else { throw error(first, "expected width or infinite maxWidth") }
            return .view
        }
        if name == "fixedSize", args.count == 2 {
            let (h, x) = argument(args.first!)
            let (v, y) = argument(args.last!)
            guard h == "horizontal", v == "vertical", tree[x].kind == .boolean, tree[y].kind == .boolean else {
                throw error(id, "expected horizontal and vertical Boolean literals")
            }
            try call(.fixedSize, tree.text(x) == "true" ? 1 : 0, tree.text(y) == "true" ? 1 : 0)
            return .view
        }
        if args.count == 1, let arg = args.first, argument(arg).0 == "_" {
            switch name {
            case "disabled" where tree[arg].kind == .boolean:
                try call(.disabled, tree.text(arg) == "true" ? 1 : 0)
                return .view
            case "layoutPriority":
                try call(.priority, number(arg))
                return .view
            case "padding":
                try call(.padding, number(arg))
                return .view
            case "background":
                let (color, opacity) = try color(arg)
                try call(.background, color, opacity)
                return .view
            case "tracking": try call(.tracking, number(arg))
            case "foregroundColor" where kind == .text: try call(.color, tag(arg, Self.colors))
            case "foregroundStyle" where kind == .text: try call(.style, tag(arg, Self.colors))
            case "kerning" where kind == .text: try call(.kerning, number(arg))
            case "fontWeight" where kind == .text:
                if snapshot != nil {
                    let weight = try tag(arg, Self.snapshotWeights)
                    try snapshot?.append(40, [weight])
                } else { try call(.weight, tag(arg, Self.weights)) }
            case "font" where kind == .text: try font(arg)
            case "font": try call(.font, tag(arg, Self.fonts))
            case "lineLimit" where tree[arg].kind == .integer:
                try call(.lines, tree.literal(arg, .nativeInt, negative: false, target: index.target).1)
                return .view
            case "multilineTextAlignment":
                try call(.textAlignment, tag(arg, ["center", "leading", "trailing"]))
                return .view
            case "truncationMode":
                try call(.truncation, tag(arg, ["head", "middle", "tail"]))
                return .view
            case "minimumScaleFactor":
                try call(.scale, number(arg))
                return .view
            case "labelStyle":
                try call(.labelStyle, tag(arg, ["automatic", "titleAndIcon", "iconOnly", "titleOnly"]))
                return .view
            default: throw error(member, "unsupported modifier '\(name)'")
            }
        } else if args.isEmpty, kind == .text {
            switch name {
            case "bold": try call(.bold)
            case "italic": try call(.italic)
            case "monospaced": try call(.monospaced)
            case "monospacedDigit": try call(.digits)
            default: throw error(member, "unsupported Text modifier '\(name)'")
            }
        } else { throw error(id, "unsupported view modifier arguments") }
        return kind
    }

    private static let snapshotWeights = ["regular", "bold", "black"]

    private mutating func snapshotFont(_ id: NodeID) throws {
        let parts = tree.children(id)
        guard tree[id].kind == .invoke, let callee = parts.first, tree[callee].kind == .member else {
            throw error(id, "expected a text style or system font")
        }
        if tree.text(callee) == "weight", let base = tree.children(callee).first, parts.count == 2 {
            let style = try tag(base, Self.fonts)
            let weight = try tag(parts.last!, Self.snapshotWeights)
            try snapshot?.append(10, [style])
            try snapshot?.append(40, [weight])
            return
        }
        guard tree.text(callee) == "system", tree.children(callee).isEmpty,
              let first = parts.dropFirst().first, argument(first).0 == "size" else {
            throw error(id, "expected a system font with size first")
        }
        var weight: UInt64?, design: UInt64?
        for part in parts.dropFirst(2) {
            let (label, value) = argument(part)
            switch label {
            case "weight" where weight == nil && design == nil: weight = try tag(value, Self.snapshotWeights)
            case "design" where design == nil: design = try tag(value, ["default", "rounded"])
            default: throw error(part, "unexpected system font argument")
            }
        }
        try appendStyleNumber(41, argument(first).1, limit: 65_536, name: "font size", extra: [weight ?? 0, design ?? 0])
    }

    private mutating func font(_ id: NodeID) throws {
        if tree[id].kind == .member {
            try call(.font, tag(id, Self.fonts))
            return
        }
        if snapshot != nil { return try snapshotFont(id) }
        var custom = id
        let invocation = tree.children(id)
        if tree[id].kind == .invoke, invocation.count == 1, let member = invocation.first,
           tree[member].kind == .member, tree.text(member) == "bold", let base = tree.children(member).first {
            custom = base
        }
        let arguments = tree.children(custom)
        if tree[custom].kind == .invoke, arguments.count == 3, let member = arguments.first,
           tree[member].kind == .member, tree.children(member).isEmpty, tree.text(member) == "custom" {
            let (label, name) = argument(arguments.dropFirst().first!)
            let (size, value) = argument(arguments.last!)
            guard label == "_", size == "size" || size == "fixedSize" else {
                throw error(id, "expected font name and size or fixedSize")
            }
            try literal(name)
            try call(.custom, number(value), size == "fixedSize" ? 1 : 0, custom != id ? 1 : 0)
            return
        }
        let parts = tree.children(id)
        guard tree[id].kind == .invoke, let callee = parts.first, tree[callee].kind == .member,
              tree.children(callee).isEmpty, tree.text(callee) == "system" else {
            throw error(id, "expected a text style or system font")
        }
        var size: UInt64?, weight: UInt64?, design: UInt64?
        for arg in parts.dropFirst() {
            let (label, value) = argument(arg)
            switch label {
            case "size" where size == nil: size = try number(value)
            case "weight" where size != nil && weight == nil && design == nil: weight = try tag(value, Self.weights)
            case "design" where size != nil && design == nil: design = try tag(value, Self.designs)
            default: throw error(arg, "unexpected system font argument")
            }
        }
        guard let size else { throw error(id, "expected system font size") }
        try call(.system, size, weight ?? 3, design ?? 0)
    }
}

private extension ViewBody {
    private func recordField(_ node: NodeID) -> (Int, FileTree.LiveView.Record.Field)? {
        guard let item, tree[node].kind == .member, let base = tree.children(node).first,
              tree[base].kind == .reference, tree.text(base) == item.parameter,
              let field = item.record.fields.firstIndex(where: { $0.name == tree.text(node) }) else { return nil }
        return (field, item.record.fields[field].type)
    }

    // Bind only scalar inputs and fields from the current record. Use the
    // normal expression checker for types, short circuiting and comparisons.
    private mutating func rowSearch(_ node: NodeID, contains: Bool) throws -> SnapshotPlan.Source {
        guard let live = screen, let vector = snapshot?.vector, let site = snapshot?.records.count,
              let record = live.slots[vector.slot].record, snapshot?.insideRows == false else {
            throw error(node, "expected a record search outside ForEach")
        }
        let transform: NodeID
        let projection: Int?
        let fallback: UInt64
        if contains {
            transform = node
            projection = nil
            fallback = 0
        } else {
            guard tree[node].kind == .binary, tree.text(node) == "??",
                  let chain = tree.children(node).first, tree[chain].kind == .optionalChain,
                  let call = tree.children(chain).first, let member = tree.children(chain).last,
                  tree[member].kind == .member, let base = tree.children(member).first,
                  tree[base].kind == .chainInput,
                  let field = record.fields.firstIndex(where: { $0.name == tree.text(member) }),
                  case .int = record.fields[field].type, let rhs = tree.children(node).last else {
                throw error(node, "expected first(where:) with an optional Int field and literal fallback")
            }
            transform = call
            projection = field
            fallback = try SnapshotPlan.intCell(rhs, tree: tree)
        }
        guard tree[transform].kind == .transform, let method = tree.children(transform).first,
              tree.text(method) == (contains ? "contains" : "first"),
              let base = tree.children(method).first, tree[base].kind == .reference, bound(base) == nil,
              tree.text(base) == live.slots[vector.slot].name, let predicate = tree.children(transform).last else {
            throw error(node, "expected a predicate on the record array")
        }

        let parameter = tree.text(transform)
        let checker = layoutChecker()
        let start = checker.body.code.count
        checker.scopes = [[:]]
        checker.boundProjections.removeAll(keepingCapacity: true)
        layoutFields.removeAll(keepingCapacity: true)
        var pending = [predicate]
        while let part = pending.popLast() {
            let name = tree.text(part)
            switch tree[part].kind {
            case .integer, .boolean: continue
            case .member:
                guard let receiver = tree.children(part).first, tree[receiver].kind == .reference,
                      tree.text(receiver) == parameter, parameter != "_",
                      let field = record.fields.firstIndex(where: { $0.name == name }) else {
                    throw error(part, "expected a field of the predicate parameter")
                }
                let slot = loadRowField(field, checker).first
                let type: ValueType
                switch record.fields[field].type {
                case .int: type = .scalar(.int)
                case .bool: type = .bool
                case .optionalEnum: throw error(part, "unsupported optional field in row predicate")
                }
                checker.boundProjections[part] = Value(type: type, first: slot, count: 1)
            case .reference:
                guard name != parameter, name != "$0", name != "_" else {
                    throw error(part, "expected a field of the predicate parameter")
                }
                if checker.local(name) != nil { continue }
                guard case .int(let source) = try input(part, as: .scalar(.int)) else {
                    throw error(part, "expected an Int input")
                }
                let slot = try styleSelector(source, at: part, checker)
                let value = Value(type: .scalar(.int), first: slot, count: 1)
                checker.scopes[0][name] = Place(value: value, mutable: false)
            case .binary where ["&&", "||", "==", "!=", "<", "<=", ">", ">="].contains(name),
                 .prefix where name == "!" || name == "-":
                pending += tree.children(part)
            default: throw error(part, "unsupported row search predicate")
            }
        }
        guard parameter != "$0" || !layoutFields.isEmpty else {
            throw error(predicate, "use a row field or an explicit predicate parameter")
        }
        let match = try checker.require(predicate, .bool)
        let result = checker.allocate(contains ? .bool : .scalar(.int))
        try checkLayoutBudget(checker, at: node)
        let search = SnapshotPlan.Search(match: match.first, result: result.first,
                                         field: projection, fallback: fallback)
        layoutRows.append(.init(record: site, code: start..<checker.body.code.count,
                                fields: layoutFields, search: search))
        return .computed(result.first)
    }

    mutating func snapshotCondition(_ expression: NodeID) throws -> (SnapshotPlan.Source, Bool) {
        let inverted = tree[expression].kind == .prefix && tree.text(expression) == "!"
        let test = inverted ? tree.children(expression).first! : expression
        if tree[test].kind == .transform {
            return (try rowSearch(test, contains: true), inverted)
        }
        if let input = bound(test) {
            guard case .bool(let source) = input else { throw error(test, "expected a Bool view input") }
            return (source, inverted)
        }
        if tree[test].kind == .invoke, tree.children(test).count == 2, let method = tree.children(test).first,
           tree[method].kind == .member, tree.text(method) == "contains", let base = tree.children(method).first,
           tree[base].kind == .reference, bound(base) == nil, let live = screen,
           let slot = live.slots.firstIndex(where: { $0.name == tree.text(base) }),
           case .intSet = live.slots[slot].kind, let key = tree.children(test).last {
            return (.contains(slot: slot, key: try SnapshotPlan.intCell(key, tree: tree)), inverted)
        }
        if tree[test].kind == .binary, let lhs = tree.children(test).first, let rhs = tree.children(test).last,
           tree[lhs].kind == .reference, bound(lhs) == nil, let live = screen,
           let slot = live.slots.firstIndex(where: { $0.name == tree.text(lhs) }),
           case .optionalEnum(_, let cases) = live.slots[slot].kind, ["==", "!="].contains(tree.text(test)) {
            let tag = try SnapshotPlan.enumTag(rhs, cases: cases, tree: tree)
            return (.equalsTag(slot: slot, tag: tag), inverted != (tree.text(test) == "!="))
        }
        if tree[test].kind == .binary, let lhs = tree.children(test).first, let rhs = tree.children(test).last,
           tree[lhs].kind == .reference, bound(lhs) == nil, let live = screen,
           let slot = live.slots.firstIndex(where: { $0.name == tree.text(lhs) }),
           case .optionalBool = live.slots[slot].kind {
            let op = tree.text(test)
            if op == "??", tree[rhs].kind == .boolean {
                // nil ?? true is true, so only an explicit false fails.
                let fallback = tree.text(rhs) == "true"
                return (.equalsTag(slot: slot, tag: fallback ? 1 : 2), inverted != fallback)
            }
            if ["==", "!="].contains(op), tree[rhs].kind == .reference, tree.text(rhs) == "nil" {
                return (.equalsTag(slot: slot, tag: 0), inverted != (op == "!="))
            }
            throw error(test, "expected a Bool literal fallback or comparison with nil")
        }
        if let (field, type) = recordField(test) {
            guard case .bool = type else { throw error(test, "expected a Bool record field") }
            return (.field(field), inverted)
        }
        guard tree[test].kind == .reference,
              let slot = screen?.slots.firstIndex(where: { $0.name == tree.text(test) && $0.isBool }) else {
            throw error(expression, "expected a Bool state property or its negation")
        }
        return (.state(slot), inverted)
    }

    // A child getter selects one validated RGBA tuple from a bounded
    // switch. The host receives ordinary color arguments on every redraw.
    private mutating func colorSwitch(_ body: NodeID) throws -> [SnapshotPlan.Component] {
        let statements = tree.children(body)
        guard statements.count == 1, var result = statements.first else {
            throw error(body, "expected one color switch")
        }
        if tree[result].kind == .exit, let value = tree.children(result).first { result = value }
        let parts = tree.children(result)
        guard tree[result].kind == .selection, tree.text(result).isEmpty, (3...66).contains(parts.count),
              let subject = parts.first, case .int(let source) = bound(subject), let fallback = parts.last else {
            throw error(result, "expected an Int input switch with 1...64 cases and a default color")
        }
        let checker = layoutChecker()
        let selector = try styleSelector(source, at: subject, checker)
        var slots: [Int] = []
        for bits in try snapshotColor(fallback) {
            checker.body.code.append(.literal(.f64, bits))
            slots.append(checker.scalar(.f64).first)
        }
        var seen = Set<UInt64>()
        for arm in parts.dropFirst().dropLast() {
            let children = tree.children(arm)
            guard tree[arm].kind == .arm, children.count == 2, let key = children.first,
                  let color = children.last else { throw error(arm, "expected one Int literal per color case") }
            let value = try SnapshotPlan.intCell(key, tree: tree)
            guard seen.insert(value).inserted else { throw error(key, "duplicate color case") }
            checker.body.code += [.get(selector), .literal(.int, value), .binary(.eq, .int), .branch]
            for (slot, bits) in zip(slots, try snapshotColor(color)) {
                checker.body.code += [.literal(.f64, bits), .set(slot)]
            }
            checker.body.code.append(.end)
        }
        try checkLayoutBudget(checker, at: result)
        return slots.enumerated().map { .init(argument: $0.offset, source: .computed($0.element)) }
    }

    private mutating func appendStyleNumber(_ op: UInt8, _ node: NodeID, limit: Double, name: String,
                                            extra: [UInt64] = []) throws {
        let values = try styleValues(node) { view, leaf in
            let bits = try view.number(leaf)
            guard (0...limit).contains(Double(bitPattern: bits)) else { throw view.error(leaf, "invalid \(name)") }
            return [.literal(bits)]
        }
        switch values[0] {
        case .literal(let bits): try snapshot?.append(op, [bits] + extra)
        case .dynamic(let source):
            try snapshot?.append(op, [0] + extra, components: [.init(argument: 0, source: source)])
        }
    }

    private mutating func styleSelector(_ source: SnapshotPlan.Source, at id: NodeID,
                                        _ checker: ValueChecker) throws -> Int {
        switch source {
        case .constant(let bits):
            checker.body.code.append(.literal(.int, bits))
            return checker.scalar(.int).first
        case .state(let slot): return loadLayout(8192 + 8 * slot, .int, checker).first
        case .field(let field): return loadRowField(field, checker).first
        default: throw error(id, "expected an Int input")
        }
    }

    // Leaves are validated constants or already computed locals. Only
    // these pure, nontrapping values may be selected without a branch.
    private mutating func styleValues(_ node: NodeID, depth: Int = 0,
                                      leaf: (Self, NodeID) throws -> [Length]) throws -> [Length] {
        guard tree[node].kind == .conditional else { return try leaf(self, node) }
        let parts = tree.children(node)
        guard depth < 8, parts.count == 3, let test = parts.first, tree[test].kind == .binary,
              let comparison = Binary(rawValue: tree.text(test)), comparison.comparison,
              let lhs = tree.children(test).first, let rhs = tree.children(test).last else {
            throw error(node, "expected a style comparison of depth at most 8")
        }
        let checker = layoutChecker()
        let selector: Int, key: UInt64
        if let (field, type) = recordField(lhs), case .optionalEnum = type {
            guard comparison == .eq || comparison == .ne, tree[rhs].kind == .reference, tree.text(rhs) == "nil" else {
                throw error(test, "expected == nil or != nil for an optional enum field")
            }
            selector = loadRowField(field, checker).first
            key = 0 // Nil is the validated zero tag in a record row.
        } else {
            guard case .int(let source) = try input(lhs, as: .scalar(.int)) else {
                throw error(lhs, "expected an Int style input")
            }
            selector = try styleSelector(source, at: lhs, checker)
            key = try SnapshotPlan.intCell(rhs, tree: tree)
        }
        checker.body.code += [.get(selector), .literal(.int, key), .binary(comparison, .int)]
        let condition = checker.scalar(.bool)
        let yes = try styleValues(parts[parts.startIndex + 1], depth: depth + 1, leaf: leaf)
        let no = try styleValues(parts.last!, depth: depth + 1, leaf: leaf)
        var values: [Length] = []
        for (a, b) in zip(yes, no) {
            pushLength(a, checker)
            pushLength(b, checker)
            checker.body.code += [.get(condition.first), .select(.f64)]
            values.append(.dynamic(.computed(checker.scalar(.f64).first)))
        }
        try checkLayoutBudget(checker, at: node)
        return values
    }

    private mutating func appendColor(_ op: UInt8, _ node: NodeID) throws {
        if tree[node].kind == .conditional {
            let values = try styleValues(node) { view, id in
                if case .color(let components) = view.bound(id) {
                    return components.map { .dynamic($0.source) }
                }
                return try view.snapshotColor(id, contextual: true).map(Length.literal)
            }
            var components: [SnapshotPlan.Component] = []
            for (index, value) in values.enumerated() {
                guard case .dynamic(let source) = value else { throw error(node, "expected a selected color") }
                components.append(.init(argument: index, source: source))
            }
            try snapshot?.append(op, [0,0,0,0], components: components)
        } else if case .color(let components) = bound(node) {
            try snapshot?.append(op, [0,0,0,0], components: components)
        } else {
            let channels = try snapshotColor(node, contextual: op == 22)
            try snapshot?.append(op, channels)
        }
    }

    private func snapshotColor(_ node: NodeID, allowStored: Bool = true, contextual: Bool = false) throws -> [UInt64] {
        var color = node
        var opacity = 1.0
        if tree[node].kind == .invoke {
            let args = tree.children(node)
            guard args.count == 2, let method = args.first, tree[method].kind == .member,
                  tree.text(method) == "opacity", let base = tree.children(method).first else {
                throw error(node, "expected a constant Color opacity")
            }
            opacity = Double(bitPattern: try number(args.last!))
            guard (0...1).contains(opacity) else { throw error(node, "invalid Color opacity") }
            color = base
        }
        // Do not interpret a parameter or a state property as the SwiftUI type.
        if tree[color].kind == .call || tree[color].kind == .member {
            guard geometry != "Color", item?.parameter != "Color", inputs["Color"] == nil,
                  screen?.slots.contains(where: { $0.name == "Color" }) != true else {
                throw error(color, "Color is shadowed by a view input")
            }
        }
        var channels: [UInt64]
        if allowStored, !insideChild, bound(color) == nil, tree[color].kind == .reference, let stored = storedColors[tree.text(color)] {
            channels = stored
        } else if tree[color].kind == .member, ["white", "black", "clear"].contains(tree.text(color)),
                  tree.children(color).first.map({ tree[$0].kind == .reference && tree.text($0) == "Color" }) ?? contextual {
            let value = tree.text(color) == "white" ? 1.0 : 0.0
            channels = Array(repeating: value.bitPattern, count: 3)
            channels.append(tree.text(color) == "clear" ? 0 : Double(1).bitPattern)
        } else {
            let parts = tree.children(color)
            guard tree[color].kind == .call, tree.text(color) == "Color", (3...4).contains(parts.count) else {
                throw error(color, "expected a constant RGB Color")
            }
            channels = []
            for (arg, label) in zip(parts, ["red", "green", "blue", "opacity"]) {
                let (key, value) = argument(arg)
                let bits = try number(value)
                guard key == label, (0...1).contains(Double(bitPattern: bits)) else {
                    throw error(arg, "expected a color channel in 0...1")
                }
                channels.append(bits)
            }
            if channels.count == 3 { channels.append(Double(1).bitPattern) }
        }
        channels[3] = (Double(bitPattern: channels[3]) * opacity).bitPattern
        return channels
    }

    private func sizeAddress(_ id: NodeID) -> Int? {
        guard tree[id].kind == .member, let base = tree.children(id).first,
              tree[base].kind == .reference, bound(base) == nil, tree.text(base) != item?.parameter,
              let live = screen, let slot = live.slots.firstIndex(where: { $0.name == tree.text(base) }),
              case .size = live.slots[slot].kind else { return nil }
        switch tree.text(id) {
        case "width": return 8192 + 8 * slot
        case "height": return 11_264 + 8 * slot
        default: return nil
        }
    }

    private func viewportAddress(_ id: NodeID) -> Int? {
        guard let geometry, tree[id].kind == .member, let size = tree.children(id).first,
              tree[size].kind == .member, tree.text(size) == "size",
              let base = tree.children(size).first, tree[base].kind == .reference,
              tree.text(base) == geometry else { return nil }
        switch tree.text(id) {
        case "width": return 8704
        case "height": return 8712
        default: return nil
        }
    }

    private mutating func snapshotModifier(_ name: String, args: [NodeID], kind: Kind, at id: NodeID) throws -> Bool {
        func dimension(_ node: NodeID, signed: Bool = false) throws -> UInt64 {
            let bits = try number(node), value = Double(bitPattern: bits)
            guard abs(value) <= 65_536, signed || value >= 0 else { throw error(node, "invalid view dimension") }
            return bits
        }
        if let wrapper = tree.liveView?.modifiers[name], args.isEmpty {
            try snapshot?.append(wrapper.method == .toolbarTitleDisplayMode ? 56 : 57, [UInt64(wrapper.option)])
            return true
        }
        if let method = FileTree.LiveView.Modifier(rawValue: name) {
            guard args.count == 1, let arg = args.first else { throw error(id, "expected one modifier option") }
            let option = try tag(arg, method.options)
            try snapshot?.append(method == .toolbarTitleDisplayMode ? 56 : 57, [option])
            return true
        }
        switch name {
        case "foregroundColor" where kind == .text && args.count == 1 &&
            !(tree[args[0]].kind == .member && tree.children(args[0]).isEmpty && Self.colors.contains(tree.text(args[0]))):
            try appendColor(22, args[0])
        case "background" where args.count == 1:
            try appendColor(30, args[0])
        case "multilineTextAlignment":
            guard kind == .text, args.count == 1, let arg = args.first, argument(arg).0 == "_" else {
                throw error(id, "expected multilineTextAlignment(_:) on Text")
            }
            let alignment = try tag(arg, ["leading", "center", "trailing"])
            try snapshot?.append(42, [alignment])
        case "ignoresSafeArea":
            throw error(id, "expected ignoresSafeArea() on a solid root background before GeometryReader")
        case "scaleEffect", "opacity":
            guard args.count == 1, let arg = args.first, argument(arg).0 == "_" else {
                throw error(id, "expected \(name)(_:)")
            }
            let scale = name == "scaleEffect"
            try appendStyleNumber(scale ? 39 : 37, argument(arg).1, limit: scale ? 16 : 1, name: name)
        case "cornerRadius", "shadow":
            let clip = name == "cornerRadius"
            guard args.count == 1, let arg = args.first, argument(arg).0 == (clip ? "_" : "radius") else {
                throw error(id, clip ? "expected cornerRadius(_:)" : "expected shadow(radius:)")
            }
            let radius = try dimension(argument(arg).1)
            try snapshot?.append(clip ? 35 : 36, [radius])
        case "offset":
            guard args.count == 2 else { throw error(id, "expected offset(x:y:)") }
            var values: [UInt64] = []
            var components: [SnapshotPlan.Component] = []
            for (index, arg) in args.enumerated() {
                let (label, value) = argument(arg)
                guard label == (index == 0 ? "x" : "y") else { throw error(arg, "expected offset(x:y:)") }
                // Signed size cells are valid offsets. A frame must instead
                // use a checked local so negative dimensions trap.
                if let address = sizeAddress(value) {
                    components.append(.init(argument: index, source: .memory(address)))
                    values.append(0)
                    continue
                }
                switch try length(value) {
                case .literal(let bits): values.append(bits)
                case .dynamic(let source):
                    components.append(.init(argument: index, source: source))
                    values.append(0)
                }
            }
            try snapshot?.append(38, values, components: components)
        case "padding" where !args.isEmpty:
            guard args.count <= 2, args.allSatisfy({ argument($0).0 == "_" }) else { throw error(id, "invalid padding") }
            var mask: UInt64 = 15
            if args.count == 2 {
                let edge = try tag(args[0], ["top","leading","bottom","trailing","vertical","horizontal","all"])
                mask = [1,2,4,8,5,10,15][Int(edge)]
            }
            let amount = try dimension(args.last!, signed: true)
            try snapshot?.append(24, [mask, amount])
        case "frame":
            var modes: [UInt64] = [0,0,0,0,0]
            var components: [SnapshotPlan.Component] = []
            var last = -1
            var expand: Bool?
            for arg in args {
                let (label, value) = argument(arg)
                if label == "alignment", last >= 0 && last < 4 {
                    modes[4] = try tag(value, Self.alignments)
                    last = 4
                    continue
                }
                let axis = ["width":0, "height":2, "maxWidth":0, "maxHeight":2][label]
                let infinite = label.hasPrefix("max")
                guard let axis, axis > last, expand == nil || expand == infinite else {
                    throw error(arg, "expected ordered frame dimensions")
                }
                last = axis
                expand = infinite
                if infinite { _ = try tag(value, ["infinity"]) }
                modes[axis] = infinite ? 2 : 1
                if !infinite {
                    switch try length(value) {
                    case .dynamic(let source): components.append(.init(argument: axis + 1, source: source))
                    case .literal(let bits):
                        guard Double(bitPattern: bits) >= 0 else { throw error(value, "invalid view dimension") }
                        modes[axis + 1] = bits
                    }
                }
            }
            guard last >= 0 else { throw error(id, "expected a frame dimension") }
            try snapshot?.append(23, modes, components: components)
        default: return false
        }
        return true
    }
}

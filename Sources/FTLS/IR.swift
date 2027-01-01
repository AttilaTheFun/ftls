import FTLSCore

enum Scalar: String, Hashable, Sendable {
    case i8 = "Int8", i16 = "Int16", i32 = "Int32", i64 = "Int64", int = "Int"
    case u8 = "UInt8", u16 = "UInt16", u32 = "UInt32", u64 = "UInt64", uint = "UInt"
    case f32 = "Float", f64 = "Double", bool = "Bool", void = "Void"

    case unicode = "Unicode.Scalar"
    case nativeInt = "<Int>", nativeUInt = "<UInt>"

    static func resolve(_ name: String, _ target: Target) -> Scalar? {
        if case .arm64 = target {
            if name == "Int" { return .nativeInt }
            if name == "UInt" { return .nativeUInt }
        }
        return Scalar(rawValue: name)
    }

    var spelling: String {
        switch self {
        case .nativeInt: "Int"
        case .nativeUInt: "UInt"
        default: rawValue
        }
    }

    var floating: Bool { self == .f32 || self == .f64 }
    var integer: Bool { !floating && self != .bool && self != .void && self != .unicode }
    var signed: Bool {
        switch self {
        case .i8, .i16, .i32, .i64, .int, .nativeInt: true
        default: false
        }
    }
    var bits: Int {
        switch self {
        case .i8, .u8: 8
        case .i16, .u16: 16
        case .i64, .u64, .f64, .nativeInt, .nativeUInt: 64
        default: 32
        }
    }
}

struct Signature: Hashable, Sendable {
    let parameters: [Scalar]
    let result: Scalar
    var moreResults: [Scalar] = []
    var swiftOptional = false
    var swiftString = false
    var swiftTuple = false
    // The last logical operand of a class entry is Swift self (x20).
    // A throwing call carries a second result through swifterror (x21).
    enum Context: Hashable, Sendable { case instance, method, willThrow }
    var context: Context?
    var swiftError = false
    // A native record array operation passes a contiguous slice of the
    // evaluation stack to a generic Swift helper, before type metadata.
    enum RecordBuffer: Hashable, Sendable { case read, append }
    var recordBuffer: RecordBuffer?
    // Indirect frozen record results use the actual field widths. In
    // particular a trailing Bool does not own the stride padding.
    var swiftRecord = false
    // Swift uses a null object word for Optional<Array> and Optional<String>.
    // FTLS keeps an explicit tag, including inside a private Swift function.
    var nullableTags: UInt32 = 0
    var nullableResult = false
    var indirectResult: Bool { resultCount > 1 && !swiftOptional && !swiftString && !swiftTuple && !swiftError && !nullableResult }

    var resultCount: Int { result == .void ? 0 : 1 + moreResults.count }

    func resultType(_ i: Int) -> Scalar { i == 0 ? result : moreResults[i - 1] }
}

struct Declaration: Sendable {
    let function: Function
    var signature: Signature
    var linkName: String?
    var hidden = false
    var recordFlag: String?
    var recordMember: WordRecord.Member?
    var projection: WordRecord.Projection?
    var unionEntry: (owner: String, entry: UnionEntry)?
    var namespaceFactory: (type: String, symbol: String)?
    var enumEntry: String?
    var symbol: String { linkName ?? function.name }
}

extension FileTree {
    func existentialParameter(of fn: Function) -> NodeID? {
        fn.parameters.first { text(children($0).first!).hasPrefix("any ") }
    }

    func isolatedAssignmentOwner(of fn: Function) -> String? {
        guard fn.kind == .free, fn.mainActorOffset != nil,
              let first = children(fn.body).first, self[first].kind == .assign,
              let member = children(first).first, self[member].kind == .member,
              let base = children(member).first, self[base].kind == .reference else { return nil }
        return text(base)
    }

    func checkDeclarationSupport(allowReaders: Bool = false) throws {
        let observation = observationAttributes.first
        if !mainActorDeclarations.isEmpty {
            // Match by attribute location so another overload or an enclosing
            // type cannot inherit a checked declaration's isolation.
            var readers = Set<Int>()
            if allowReaders {
                readers.formUnion(actorNamespaceAttributes)
                for fn in functions {
                    if let offset = fn.mainActorOffset,
                       existentialParameter(of: fn) != nil || isolatedAssignmentOwner(of: fn) != nil {
                        readers.insert(offset)
                    }
                }
            }
            if let first = mainActorDeclarations.first(where: { !readers.contains($0.attribute) }),
               first.attribute < (observation?.offset ?? Int.max) {
                throw file.error(first.attribute, "@MainActor isolation is not yet supported here")
            }
        }
        if let observation {
            throw file.error(observation.offset, "cannot resolve macro '@\(observation.spelling)' by module")
        }
    }
}

struct Index: Sendable {
    var names: [String: Int] = [:]
    var declarations: [Declaration] = []

    let target: Target
    var values: ValueIndex?
    var interface: ModuleInterface?
    var entryPointNotes: [CompilerDiagnostic] = []
    var byteEnums: [EnumDescriptor] = []
    var protocolSources: [String: String] = [:]
    var classSources: [String: String] = [:]

    init(_ trees: [FileTree], target: Target, module: NativeModule? = nil,
         checking: Configuration.TypeChecking = .explicit, wasmImports: WasmImports? = nil) throws {
        for tree in trees {
            try tree.checkDeclarationSupport(allowReaders: target == .arm64(.linux) && module?.enumBodies == false)
        }
        try Self.checkEntryType(trees)
        try self.init(trees, for: target, module: module, checking: checking, wasmImports: wasmImports)
        if let module { try publish(module, trees: trees) }
    }

    /// The final Wasm image only needs function signatures and export names.
    /// Each contributing target has already been checked in its own index.
    init(wasmDefinitions: [Declaration]) {
        target = .wasm
        declarations = wasmDefinitions
    }

    // A free main selected by the linker cannot satisfy a type's
    // @main request. Look only for direct static methods (including
    // extensions), then stop before lowering until a thunk exists.
    private static func checkEntryType(_ trees: [FileTree]) throws {
        var entry: (file: SourceFile, name: String, offset: Int)?
        for tree in trees {
            guard let type = tree.entryType else { continue }
            guard entry == nil else {
                throw tree.file.error(type.attribute, "only one @main type is allowed per module")
            }
            entry = (tree.file, type.name, type.attribute)
        }
        guard let entry else { return }
        var found = false
        for tree in trees {
            for fn in tree.functions where fn.owner == entry.name && fn.kind == .typeMethod &&
                fn.name == "main" && fn.parameters.isEmpty && fn.result == "Void" {
                guard !found else { throw tree.file.error(fn.offset, "ambiguous static main() for @main") }
                found = true
            }
        }
        guard found else {
            throw entry.file.error(entry.offset, "@main requires a supported static func main() returning Void")
        }
        throw entry.file.error(entry.offset, "@main entry point emission is not yet supported")
    }

    private mutating func indexClasses(_ trees: [FileTree], _ module: NativeModule?) throws {
        // Collect all names before resolving a strong field, even across files.
        let protocols = Set(trees.flatMap { $0.protocols.map(\.name) })
        let usesText = trees.contains { $0.rootClasses.contains { $0.fields.contains(where: \.isText) } }
        let usesCallback = trees.contains { $0.rootClasses.contains { $0.fields.contains(where: \.isCallback) } }
        func shadowed(_ name: String) -> Bool {
            name == "Int" || (usesText && name == "String") || (usesCallback && name == "Void") ||
                classSources[name] != nil
        }
        for tree in trees where !tree.rootClasses.isEmpty {
            guard target == .arm64(.linux), let module, !module.enumBodies else {
                throw tree.file.error(tree.classOffsets[0].name, "final classes require a Linux ARM64 native module")
            }
            for (item, location) in zip(tree.rootClasses, tree.classOffsets) {
                if protocols.contains(item.name) || protocols.contains("Int") ||
                    (usesText && protocols.contains("String")) || (usesCallback && protocols.contains("Void")) {
                    throw tree.file.error(location.name, "protocol conflicts with class layout for '\(item.name)'")
                }
                guard classSources.updateValue(tree.file.name, forKey: item.name) == nil else {
                    throw tree.file.error(location.name, "duplicate class '\(item.name)'")
                }
                guard SwiftSymbol.rootClass(module: module.name, item) != nil else {
                    throw tree.file.error(location.name, "unsupported class or property name '\(item.name).\(item.field)'")
                }
            }
        }
        for tree in trees {
            for (i, item) in tree.rootClasses.enumerated() {
                for (j, field) in item.fields.enumerated() where !field.isPair && field.type != "Int" && classSources[field.type] == nil {
                    // ValueIndex checks the complete local record after all files have been collected.
                    if field.optionalRecord != nil, module?.runtime == true { continue }
                    let offsets = tree.classFieldOffsets[i]
                    let location = j < offsets.count ? offsets[j] : tree.classOffsets[i].name
                    throw tree.file.error(location, "unsupported stored class field type '\(field.type)'")
                }
            }
            for alias in tree.aliases where shadowed(tree.text(alias)) {
                throw tree.file.error(Int(tree[alias].offset), "typealias conflicts with class layout")
            }
            for record in tree.records where shadowed(record.name) {
                throw tree.file.error(record.offset, "unsupported redeclaration or extension of '\(record.name)'")
            }
            for node in tree.enumerations where shadowed(tree.text(node)) {
                throw tree.file.error(Int(tree[node].offset), "enum conflicts with class layout")
            }
            for fn in tree.functions where classSources[fn.owner] != nil &&
                fn.kind != .deinitializer && fn.kind != .finalMethod {
                throw tree.file.error(fn.offset, "unsupported extension member '\(fn.owner).\(fn.name)'")
            }
        }
    }

    private init(_ trees: [FileTree], for target: Target, module: NativeModule?,
                 checking: Configuration.TypeChecking, wasmImports: WasmImports?) throws {
        self.target = target
        if let module, module.swiftVersion != 5 && module.swiftVersion != 6 {
            throw SourceFile(name: module.name, source: "").error(0, "expected Swift language mode 5 or 6")
        }
        if trees.contains(where: { !$0.rootClasses.isEmpty }) {
            try indexClasses(trees, module)
        }
        for tree in trees where !tree.protocols.isEmpty {
            guard target == .arm64(.linux), module?.enumBodies == false else {
                throw tree.file.error(0, "public protocols require a Linux ARM64 native module")
            }
            for decl in tree.protocols {
                guard protocolSources.updateValue(tree.file.name, forKey: decl.name) == nil else {
                    throw tree.file.error(0, "duplicate protocol '\(decl.name)'")
                }
            }
        }
        if wasmImports != nil || module?.runtime == true || trees.contains(where: { $0.needsValues }) {
            try indexValues(trees, module, checking: checking, wasmImports: wasmImports)
            return
        }
        for tree in trees {
            for f in tree.functions {
                if names[f.name] != nil {
                    try indexValues(trees, module, checking: checking)
                    return
                }
                guard Scalar(rawValue: f.name) == nil else {
                    throw tree.file.error(f.offset, "duplicate or reserved function name '\(f.name)'")
                }
                let signature = try tree.signature(of: f, for: target)
                names[f.name] = declarations.count
                declarations.append(Declaration(function: f, signature: signature))
            }
        }
    }

    // The IR numbers imports after definitions. Wasm remaps them to
    // leading indices, while native relocation slots preserve this order.
    func signature(_ slot: Int) -> Signature {
        if slot < declarations.count { return declarations[slot].signature }
        return values!.imports[slot - declarations.count].signature
    }

    private mutating func indexValues(_ trees: [FileTree], _ module: NativeModule?,
                                      checking: Configuration.TypeChecking, wasmImports: WasmImports? = nil) throws {
        let index = try ValueIndex(trees, target: target, module: module, checking: checking, wasmImports: wasmImports)
        values = index
        names.removeAll()
        declarations = try index.functions.indices.map(index.declaration)
    }
}

extension FileTree {
    func signature(of f: Function, for target: Target) throws -> Signature {
        let parameters = try f.parameters.map { try bindingType($0, target) }
        guard let result = Scalar.resolve(f.result, target) else {
            throw file.error(f.offset, "unknown result type '\(f.result)'")
        }
        return Signature(parameters: parameters, result: result)
    }

    func bindingType(_ id: NodeID, _ target: Target) throws -> Scalar {
        let name = text(children(id).first!)
        guard let type = Scalar.resolve(name, target), type != .void else {
            throw file.error(Int(self[id].offset), "unknown value type '\(name)'")
        }
        return type
    }
}

enum Binary: String {
    case add = "+", sub = "-", mul = "*", div = "/", rem = "%"
    case wrapAdd = "&+", wrapSub = "&-", wrapMul = "&*"
    case eq = "==", ne = "!=", lt = "<", le = "<=", gt = ">", ge = ">="
    case and = "&&", or = "||"
    case bitAnd = "&", bitOr = "|", bitXor = "^", shl = "<<", shr = ">>"

    var bitwise: Bool {
        switch self {
        case .bitAnd, .bitOr, .bitXor, .shl, .shr: true
        default: false
        }
    }

    var comparison: Bool {
        switch self {
        case .eq, .ne, .lt, .le, .gt, .ge: true
        default: false
        }
    }
}

/// A single-protocol existential at a Linux ARM64 Swift call boundary.
enum BorrowedLayout: Sendable {
    case opaque, classBound

    var parameters: [Scalar] {
        self == .classBound ? [.nativeUInt, .nativeUInt] : [.nativeUInt]
    }

    var getterSignature: Signature { Signature(parameters: parameters, result: .bool) }
}

/// Keep this call site compact. A full Signature would enlarge every
/// instruction, even in functions that never use witnesses.
struct StringWitness {
    let slot: UInt16
    let count: UInt8
    let returnsString: Bool

    var parameterWords: Int { 2 * Int(count) + 2 }
    var signature: Signature {
        let arguments = Array(repeating: Scalar.u64, count: 2 * Int(count)) + [.nativeUInt, .nativeUInt]
        return Signature(parameters: arguments, result: returnsString ? .u64 : .void,
                         moreResults: returnsString ? [.u64] : [], swiftString: returnsString)
    }
}

/// Typed stack instructions. Control boundaries carry no live values except
/// a Boolean produced by a short-circuiting conditional.
enum Instruction {
    case literal(Scalar, UInt64), get(Int), set(Int), call(Int)
    /// One checked field of an immutable indirect Swift record.
    case borrowedLoad(Scalar, offset: Int)
    /// Invoke the owned (code, context) pair and release its context.
    case optionalCallback(release: Int)
    case callRecordCallback
    case witnessBool(Int, BorrowedLayout)
    case witnessString(StringWitness)
    case binary(Binary, Scalar), convert(Scalar, Scalar), negate(Scalar), squareRoot(Scalar), absolute(Scalar), not
    case select(Scalar)
    case branch, booleanBranch, alternate, end, loop, test, repeatLoop, breakLoop, continueLoop
    case exit, drop, unreachable, packed(PackedOperation)
}

/// A protocol extension method forwarding a prefix of its register
/// arguments to another synchronous requirement of the same Self.
struct WitnessForward: Sendable {
    let requirement: Int
    let slot: Int
    let incoming: Int
    let outgoing: Int
}

struct Body {
    var forward: WitnessForward?
    var optimizeSelection = false
    var locals: [Scalar] = []
    var code: [Instruction] = []
    var packed: [Int: PackedLane] = [:]
    var packedCount = 0

    /// A short, pure, nontrapping assignment can run speculatively.
    /// The scalar subset has no address-taken locals or inout parameters.
    /// Keep all effects, including checked arithmetic, behind the branch.
    mutating func selectAssignment(condition: Int, branch: Int, outerLocals: Int) {
        let end = code.count - 2
        guard branch - condition <= 12, end > branch + 1, end - branch <= 6,
              case .set(let slot) = code[end], slot < outerLocals, locals[slot].integer else { return }
        for i in (branch + 1)..<end {
            switch code[i] {
            case .literal, .get, .binary(.wrapAdd, _), .binary(.wrapSub, _), .binary(.wrapMul, _):
                continue
            default: return
            }
        }
        // Wasm select consumes the true value, false value and predicate
        // in that order. ARM64 can reuse the flags from a final comparison.
        let predicate = Array(code[condition..<branch])
        let count = end - branch - 1
        for i in 0..<count { code[condition + i] = code[branch + 1 + i] }
        code.removeLast(code.count - condition - count)
        code.append(.get(slot))
        code.append(contentsOf: predicate)
        code.append(.select(locals[slot]))
        code.append(.set(slot))
    }

    /// Only remove operations with identical overflow and evaluation behavior.
    mutating func emit(_ op: Binary, _ type: Scalar, optimize: Bool) {
        if optimize, type.integer, case .literal(_, let rhs) = code.last {
            if (rhs == 0 && [.add, .sub, .wrapAdd, .wrapSub].contains(op)) ||
               (rhs == 1 && [.mul, .wrapMul, .div].contains(op)) {
                code.removeLast()
                return
            }
            if code.count >= 2, case .literal(_, let lhs) = code[code.count - 2] {
                let bits: UInt64
                switch op {
                case .wrapAdd: bits = lhs &+ rhs
                case .wrapSub: bits = lhs &- rhs
                case .wrapMul: bits = lhs &* rhs
                default: code.append(.binary(op, type)); return
                }
                code.removeLast(2)
                let shift = 64 - type.bits
                let value = type.signed
                    ? UInt64(bitPattern: Int64(bitPattern: bits << shift) >> shift)
                    : (bits << shift) >> shift
                code.append(.literal(type, value))
                return
            }
        }
        code.append(.binary(op, type))
    }
}

import FTLSCore

public typealias SourceFile = FTLSCore.SourceFile
public typealias CompilerDiagnostic = FTLSCore.CompilerDiagnostic
public typealias FileTree = FTLSCore.FileTree
public typealias NodeID = FTLSCore.NodeID
public typealias Function = FTLSCore.Function
public typealias SourceParser = FTLSCore.SourceParser
public typealias NativeParser = FTLSCore.NativeParser
public typealias ConditionalParser = FTLSCore.ConditionalParser

public enum ARM64Platform: String, Sendable, Hashable, Codable {
    case macOS, linux
}

public enum Target: Sendable, Hashable {
    case wasm
    case arm64(ARM64Platform)
}

public struct Configuration: Sendable {
    public enum TypeChecking: String, Sendable { case explicit, fast, compatible }
    public var typeChecking: TypeChecking
    public var optimize: Bool
    /// Maximum overload alternatives visited per function by Compatible.
    public var inferenceLimit: Int

    /// Optional budget shared by all exports of one Wasm instance. Each
    /// function entry and loop header consumes one unit, including the
    /// final loop condition. Zero traps on entry. Nil emits no counter.
    public var wasmFuel: UInt32?

    /// Add the version 1 batch adapter for one standalone Float function.
    /// Each row contains one Float for each parameter, followed in memory
    /// by the next row. Results occupy a separate array after all inputs.
    public var wasmFloatBatch: WasmEntryPoint?

    /// In standalone Wasm modules, each host call starts with
    /// wasmFuel units. Internal calls, including recursion, share that budget.
    public var wasmFuelPerCall: Bool

    public init(typeChecking: TypeChecking = .explicit, optimize: Bool = true, inferenceLimit: Int = 256,
                wasmFuel: UInt32? = nil, wasmFloatBatch: WasmEntryPoint? = nil,
                wasmFuelPerCall: Bool = false) {
        self.wasmFuelPerCall = wasmFuelPerCall
        self.wasmFloatBatch = wasmFloatBatch
        self.wasmFuel = wasmFuel
        self.inferenceLimit = inferenceLimit
        self.typeChecking = typeChecking
        self.optimize = optimize
    }
}

public struct Metrics: Codable, Sendable {
    public internal(set) var parsingNS = 0
    public internal(set) var pluginChecks = 0
    public internal(set) var pluginNS = 0
    public internal(set) var declarationsReused = 0
    public internal(set) var indexingNS = 0
    public internal(set) var checkingAndIRNS = 0
    public internal(set) var encodingNS = 0
    public internal(set) var objectLayoutReused = false
    public internal(set) var linkLayoutReused = false
    public internal(set) var linkingNS = 0
    public internal(set) var functionsLinked = 0
    public internal(set) var relocationsApplied = 0
    /// In parallel builds, checking and encoding sum the work on each
    /// task. This counter is elapsed wall time for the concurrent body phase.
    public internal(set) var parallelBodyWallNS = 0
    public internal(set) var filesParsed = 0
    public internal(set) var functions = 0
    public internal(set) var functionsReused = 0
}

public struct Artifact: Sendable {
    public let bytes: [UInt8]
    public let metrics: Metrics
}

func elapsed(_ start: ContinuousClock.Instant) -> Int {
    let d = start.duration(to: .now).components
    return Int(clamping: d.seconds * 1_000_000_000 + d.attoseconds / 1_000_000_000)
}

public struct Compiler: Sendable {
    public let configuration: Configuration
    public let parser: any SourceParser
    public let plugins: [any CompilerPlugin]
    public let module: NativeModule?

    public init(configuration: Configuration = .init(), parser: any SourceParser = NativeParser(),
                plugins: [any CompilerPlugin] = [], module: NativeModule? = nil) {
        self.module = module
        self.configuration = configuration
        self.parser = parser
        self.plugins = plugins
    }

    public func compile(_ source: String, to target: Target = .wasm) throws -> [UInt8] {
        try compile(sources: [SourceFile(name: "Input.swift", source: source)], to: target).bytes
    }

    public func compile(sources: [SourceFile], to target: Target = .wasm) throws -> Artifact {
        var session = try prepare(sources)
        return try session.compile(to: target)
    }

    /// Compile and link a freestanding Linux ARM64 executable in memory.
    public func link(sources: [SourceFile], entry: String = "main") throws -> Artifact {
        var session = try prepare(sources)
        return try session.link(entry: entry)
    }

    /// Emit a target-specific intermediate for a later Linux ARM64 link.
    public func compileLinkInput(sources: [SourceFile]) throws -> Artifact {
        var session = try prepare(sources)
        return try session.build(to: .arm64(.linux), product: .linkInput)
    }

    private func prepare(_ sources: [SourceFile]) throws -> CompilationSession {
        var session = CompilationSession(compiler: self, reusable: false)
        for source in sources {
            guard !session.contains(source.name) else {
                throw source.error(0, "duplicate source file name")
            }
            session.update(source)
        }
        return session
    }

    public func makeSession() -> CompilationSession { CompilationSession(compiler: self) }
}

/// Successful semantic checks can describe a module without claiming
/// that an object exists or retaining a machine-code buffer.
public struct TypeCheckResult: Sendable {
    public let metrics: Metrics
    fileprivate let index: Index
    fileprivate let trees: [FileTree]

    public var symbols: [[String]] {
        var slot = 0
        return trees.map { tree in
            let end = slot + tree.functions.count
            defer { slot = end }
            return index.declarations[slot..<end].map(\.symbol) + index.classEntries(tree).map(\.symbol)
        }
    }

    public var declarationNames: [[String]] {
        trees.map { tree in
            tree.functions.map { fn in fn.owner.isEmpty ? fn.name : fn.owner + "." + fn.name }
                + index.classEntries(tree).map(\.name)
        }
    }
}

extension Index {
    /// Include public namespace and class accessors, allocating initializer
    /// and deallocator even without free-standing function bodies.
    func classEntries(_ tree: FileTree) -> [(name: String, symbol: String)] {
        guard let module = interface?.name else { return [] }
        var result: [(String, String)] = []
        for item in interface?.actorNamespaces ?? [] where tree.actorNamespaces.contains(where: { $0.name == item.name }) {
            for property in item.properties {
                guard let symbol = SwiftSymbol.actorProperty(module: module, owner: item, property: property) else {
                    preconditionFailure("unvalidated isolated namespace")
                }
                let name = item.name + "." + property.name
                result.append((name, symbol + "gZ"))
                result.append((name + ".set", symbol + "sZ"))
                result.append((name + ".modify", symbol + "MZ"))
                result.append((name + ".address", symbol + "au"))
            }
        }
        for item in tree.rootClasses {
            guard let s = SwiftSymbol.rootClass(module: module, item) else {
                preconditionFailure("unvalidated class in native module")
            }
            for (name, symbol) in zip(item.staticInstances ?? [], s.instances) {
                result.append((item.name + "." + name, symbol + "gZ"))
                result.append((item.name + "." + name + ".address", symbol + "au"))
            }
            for (field, symbols) in zip(item.fields, s.fields) {
                if item.privateFields?.contains(field.name) == true { continue }
                let name = item.name + "." + field.name
                if field.initial != nil { result.append((name + ".initial", symbols.property + "pfi")) }
                result.append((name, symbols.property + "g"))
                if field.mutable, item.privateSetters?.contains(field.name) != true {
                    result.append((name + ".set", symbols.property + "s"))
                    result.append((name + ".modify", symbols.property + "M"))
                }
            }
            result.append((item.name + ".init", s.initializer + "C"))
            result.append((item.name + ".deinit", s.owner + "fD"))
        }
        return result
    }
}

/// Single-owner cache. Input order determines export order and function IDs.
public struct CompilationSession: ~Copyable {
    private struct Symbol: Equatable {
        let name: String
        let signature: Signature
    }

    /// A single backing buffer per file, with body boundaries in bytes
    /// (Wasm) or function indices (native). Never rely on a hash match for
    /// correctness. A changed file is reparsed before comparing ranges.
    private struct CachedFile {
        let code: EncodedFile
        let source: String
        let entries: [Entry]
        var stale = false

        struct Entry {
            let start: Int
            let end: Int
            let code: Range<Int>
        }

        // A scalar body depends only on this slice, the target and the
        // ordered symbol table. Revisit this if globals or code-affecting
        // attributes outside the slice become legal on the scalar path.
        func unchanged(in tree: FileTree) -> [Bool] {
            var old = source, new = tree.file.source
            return old.withUTF8 { a in
                new.withUTF8 { b in
                    zip(entries, tree.functions).map { entry, fn in
                        guard entry.start >= 0, entry.end > entry.start, entry.end <= a.count,
                              fn.offset >= 0, fn.endOffset > fn.offset, fn.endOffset <= b.count,
                              entry.end - entry.start == fn.endOffset - fn.offset else { return false }
                        return a[entry.start..<entry.end].elementsEqual(b[fn.offset..<fn.endOffset])
                    }
                }
            }
        }
    }

    private let compiler: Compiler
    private let reusable: Bool
    private var linker = NativeLinker()
    fileprivate enum Product: Equatable {
        case module, executable(String), linkInput
    }
    private var product = Product.module
    private var valueCache: ValueCache?
    private struct CheckedBodies {
        let target: Target
        let files: [ValueCache.File]
        let imports: [String]?
    }
    private var checkedBodies: CheckedBodies?
    private var checked: TypeCheckResult?
    private var nativeIndex: Index?
    public var moduleInterface: ModuleInterface? { nativeIndex?.interface }
    @_spi(Driver) public var entryPointNotes: [CompilerDiagnostic] { nativeIndex?.entryPointNotes ?? [] }
    private var lastArtifact: Artifact? {
        didSet { if lastArtifact == nil { nativeIndex = nil } }
    }
    private var scalarIndex: Index?
    private var wasmHeader: [UInt8]?
    private var objectImage: ObjectFile.Image?
    private var valueModule = false
    private var symbols: [Symbol] = []
    private var encoded: [String: CachedFile] = [:]
    private var lastTarget: Target?
    private var names: [String] = []
    private var sources: [String: SourceFile] = [:]
    private var parsed: [String: FileTree] = [:]

    fileprivate init(compiler: Compiler, reusable: Bool = true) {
        self.compiler = compiler
        self.reusable = reusable
    }
    fileprivate func contains(_ name: String) -> Bool { sources[name] != nil }
    var packageSources: [SourceFile] { names.compactMap { sources[$0] } }

    public mutating func update(_ source: SourceFile) {
        if let old = sources[source.name] {
            if old.source.utf8.elementsEqual(source.source.utf8) { return }
        } else {
            scalarIndex = nil
            names.append(source.name)
        }
        lastArtifact = nil
        checked = nil
        sources[source.name] = source
        parsed[source.name] = nil
        encoded[source.name]?.stale = true
    }

    public mutating func remove(_ name: String) {
        lastArtifact = nil
        checked = nil
        sources[name] = nil
        parsed[name] = nil
        encoded[name] = nil
        scalarIndex = nil
        names.removeAll { $0 == name }
    }

    public mutating func compile(to target: Target = .wasm) throws -> Artifact {
        try build(to: target, product: .module)
    }

    private mutating func parseFiles(_ metrics: inout Metrics) throws -> [FileTree] {
        let start = ContinuousClock.now
        var trees: [FileTree] = []
        trees.reserveCapacity(names.count)
        for name in names {
            try Task.checkCancellation()
            if let tree = parsed[name] {
                trees.append(tree)
            } else {
                var tree = try compiler.parser.parse(sources[name]!)
                if compiler.module?.runtime == true {
                    // Both parsers preserve the full property in source order.
                    // Only function bodies receive slots in the native ABI.
                    let properties = tree.functions.filter { tree[$0.body].kind == .accessors }
                    if !properties.isEmpty {
                        tree.readWriteProperties = properties
                        tree.functions = tree.functions.filter { tree[$0.body].kind != .accessors }
                    }
                    tree.lowerStringCoders()
                    tree.lowerKeyedDecoders()
                    tree.lowerLiteralByteArrays()
                    tree.lowerTagConstants()
                    tree.lowerIntegerRecords()
                    try tree.collectNamespaceConstants()
                }
                parsed[name] = tree
                trees.append(tree)
                metrics.filesParsed += 1
            }
        }
        metrics.parsingNS = elapsed(start)
        return trees
    }

    /// Run the same target-specific front end as compile, including
    /// plugins and typed IR construction. Discard each body immediately.
    /// Skip the value optimizer, code generator and object writer.
    public mutating func typeCheck(for target: Target = .wasm) throws -> TypeCheckResult {
        try Task.checkCancellation()
        var metrics = Metrics()
        if let checked, checked.index.target == target {
            metrics.functions = checked.metrics.functions
            metrics.functionsReused = metrics.functions
            metrics.declarationsReused = metrics.functions
            metrics.pluginChecks = checked.metrics.pluginChecks
            return TypeCheckResult(metrics: metrics, index: checked.index, trees: checked.trees)
        }
        let trees = try parseFiles(&metrics)
        let start = ContinuousClock.now
        let index = try Index(trees, target: target, module: compiler.module,
                              checking: compiler.configuration.typeChecking)
        metrics.functions = index.declarations.count
        // A callee body edit preserves the caller's type check. Only
        // reuse results for the same declarations, checker kind,
        // imported operations and target.
        let files = trees.map(ValueCache.File.init)
        let imports = index.values?.imports.map(\.symbol)
        var same: [Bool] = []
        if let old = checkedBodies, old.target == target, old.imports == imports {
            same = ValueCache.compare(old.files, files, count: metrics.functions)
        }
        metrics.indexingNS = elapsed(start)
        try compiler.validate(trees, index, &metrics)

        let checking = ContinuousClock.now
        var slot = 0
        for tree in trees {
            for _ in tree.functions {
                try Task.checkCancellation()
                if !same.isEmpty, same[slot] {
                    metrics.functionsReused += 1
                } else if let values = index.values {
                    _ = try ValueChecker(values, slot, compiler.configuration).check()
                } else {
                    _ = try Checker(tree: tree, index: index, declaration: index.declarations[slot],
                                    configuration: compiler.configuration).check()
                }
                slot += 1
            }
        }
        metrics.checkingAndIRNS = elapsed(checking)
        let result = TypeCheckResult(metrics: metrics, index: index, trees: trees)
        checkedBodies = CheckedBodies(target: target, files: files, imports: imports)
        checked = result
        return result
    }

    /// Symbol ownership for a successful named native build, in source order.
    /// An edit invalidates the snapshot before the next compile.
    public func definitions() throws -> [[String]] {
        guard let nativeIndex else { throw noSnapshot() }
        var slot = 0
        return names.map { name in
            let end = slot + parsed[name]!.functions.count
            defer { slot = end }
            return nativeIndex.declarations[slot..<end].map(\.symbol) + nativeIndex.classEntries(parsed[name]!).map(\.symbol)
        }
    }

    /// Swift declaration names parallel to definitions(), before ABI
    /// adaptation. An overloaded name can occur more than once.
    public func declarationNames() throws -> [[String]] {
        guard let nativeIndex else { throw noSnapshot() }
        return names.map { file in
            parsed[file]!.functions.map { fn in fn.owner.isEmpty ? fn.name : fn.owner + "." + fn.name }
                + nativeIndex.classEntries(parsed[file]!).map(\.name)
        }
    }

    /// Reuse the already checked and encoded native functions for a Swift
    /// driver output file map. The callback may stream each object to disk.
    public func emitObjects(_ write: (String, [UInt8]) throws -> Void) throws {
        guard let index = nativeIndex, case .arm64(let platform) = index.target else { throw noSnapshot() }
        let bodies: [MachineFunction]
        if let cache = valueCache, case .arm64(let functions) = cache.code, index.values != nil {
            bodies = functions
        } else {
            var all: [MachineFunction] = []
            all.reserveCapacity(index.declarations.count)
            for name in names {
                guard let file = encoded[name], case .arm64(let functions) = file.code else { throw noSnapshot() }
                all += functions
            }
            bodies = all
        }
        let writer = ObjectFile(index: index, bodies: bodies)
        var slot = 0
        for name in names {
            try Task.checkCancellation()
            let end = slot + parsed[name]!.functions.count
            try write(name, writer.emit(platform, range: slot..<end, source: name).bytes)
            slot = end
        }
    }

    private func noSnapshot() -> CompilerDiagnostic {
        SourceFile(name: "<module>", source: "").error(0, "compile a named ARM64 module first")
    }

    /// Link an ELF executable. A stable layout preserves unchanged functions
    /// and calls across edits. The returned bytes are an immutable snapshot.
    public mutating func link(entry: String = "main") throws -> Artifact {
        try build(to: .arm64(.linux), product: .executable(entry))
    }

    // File insertion and removal discard the index. For an edit, require
    // the same declarations at the same slots within each file. Refresh
    // every node ID in reparsed files, even for byte-identical functions.
    private mutating func refresh(_ trees: [FileTree], target: Target, _ metrics: inout Metrics) -> Index? {
        guard var index = scalarIndex.take(), index.target == target else { return nil }
        var slot = 0, reused = 0
        for tree in trees {
            guard !tree.needsValues, let file = encoded[tree.file.name],
                  file.entries.count == tree.functions.count else { return nil }
            if !file.stale {
                reused += tree.functions.count
                slot += tree.functions.count
                continue
            }
            for function in tree.functions {
                let old = index.declarations[slot]
                guard old.symbol.utf8.elementsEqual(function.name.utf8),
                      let signature = try? tree.signature(of: function, for: target),
                      signature == old.signature else { return nil }
                index.declarations[slot] = Declaration(function: function, signature: old.signature)
                slot += 1
            }
        }
        metrics.declarationsReused = reused
        return index
    }

    fileprivate mutating func build(to target: Target, product: Product) throws -> Artifact {
        var metrics = Metrics()
        try Task.checkCancellation()
        if compiler.module != nil && product != .module {
            throw SourceFile(name: "<module>", source: "").error(0, "named modules require relocatable output")
        }
        if self.product != product {
            lastArtifact = nil
            objectImage = nil
            self.product = product
            // Link inputs use a fresh session today. Also drop the previous
            // image if a reusable session ever starts producing link inputs.
            switch product {
            case .module, .linkInput: linker = NativeLinker()
            case .executable: break
            }
        }
        if let lastArtifact, lastTarget == target {
            metrics.pluginChecks = lastArtifact.metrics.pluginChecks
            metrics.functions = lastArtifact.metrics.functions
            metrics.declarationsReused = metrics.functions
            metrics.functionsReused = metrics.functions
            return Artifact(bytes: lastArtifact.bytes, metrics: metrics)
        }
        lastArtifact = nil
        let trees = try parseFiles(&metrics)
        let start = ContinuousClock.now
        let cached = refresh(trees, target: target, &metrics)
        let index: Index
        if let cached {
            index = cached
        } else if let checked, checked.index.target == target {
            // A check has declarations but no object layout. Still run
            // the normal checks below before touching cached machine code.
            index = checked.index
            metrics.declarationsReused = index.declarations.count
        } else {
            index = try Index(trees, target: target, module: compiler.module,
                              checking: compiler.configuration.typeChecking)
        }
        // Calls encode function indices. Only reuse code when every exported
        // name, slot and signature is unchanged.
        if reusable, cached == nil {
            wasmHeader = nil
            objectImage = nil
            let current = index.declarations.map { Symbol(name: $0.symbol, signature: $0.signature) }
            let values = index.values != nil
            if lastTarget != target || symbols != current || values != valueModule {
                lastTarget = target
                encoded.removeAll(keepingCapacity: true)
                valueCache = nil
                symbols = current
            }
            valueModule = values
        }
        metrics.indexingNS = elapsed(start)
        try compiler.validate(trees, index, &metrics)
        // refresh takes the index. Only a successful assembly restores it,
        // so a partial failure always forces a full layout on the next link.
        let patchLink: Bool
        if case .executable(let entry) = product {
            patchLink = cached != nil && entry == linker.currentEntry
        } else {
            patchLink = false
        }
        let artifact = try assemble(trees, index, metrics, patchLink: patchLink)
        if reusable {
            if index.values == nil && compiler.module == nil { scalarIndex = index }
            lastArtifact = artifact
            if compiler.module != nil { nativeIndex = index }
        }
        return artifact
    }

    private mutating func finish(_ encoder: consuming ModuleEncoder, metrics: inout Metrics) throws -> [UInt8] {
        let start = ContinuousClock.now
        let bytes: [UInt8]
        switch product {
        case .module: bytes = try encoder.finish()
        case .linkInput: bytes = try encoder.linkInput()
        case .executable(let entry):
            return try encoder.link(entry, using: &linker, metrics: &metrics)
        }
        metrics.encodingNS += elapsed(start)
        return bytes
    }

    mutating func assemble(_ trees: [FileTree], _ index: Index, _ initial: Metrics,
                           patchLink: Bool = false) throws -> Artifact {
        var metrics = initial
        metrics.functions = index.declarations.count
        if let values = index.values, let snapshot = values.snapshot {
            let start = ContinuousClock.now
            let bytes = try WebAssembly.snapshot(snapshot, values: values, configuration: compiler.configuration)
            metrics.encodingNS += elapsed(start)
            return Artifact(bytes: bytes, metrics: metrics)
        }
        if let values = index.values {
            return try assembleValues(trees, index, values, metrics)
        }
        var start = ContinuousClock.now
        var edits: [NativeLinker.Edit] = []
        let patching = objectImage != nil || patchLink
        var encoder = ModuleEncoder(index, configuration: compiler.configuration, chunkSize: patching ? 0 : nil, wasmHeader: wasmHeader)
        if reusable, index.target == .wasm { wasmHeader = encoder.wasmHeader }
        metrics.encodingNS = elapsed(start)
        var cursor = 0
        for tree in trees {
            let name = tree.file.name
            let end = cursor + tree.functions.count
            let cache = encoded[name]
            if let cache, !cache.stale {
                start = .now
                if !patching { encoder.reuse(cache.code) }
                metrics.encodingNS += elapsed(start)
                metrics.functionsReused += tree.functions.count
            } else {
                let offset = encoder.codeOffset
                start = .now
                let unchanged = cache?.unchanged(in: tree) ?? []
                var entries: [CachedFile.Entry] = []
                if reusable { entries.reserveCapacity(tree.functions.count) }
                metrics.indexingNS += elapsed(start)
                for slot in cursor..<end {
                    let decl = index.declarations[slot]
                    try Task.checkCancellation()
                    let first = encoder.codeOffset - offset
                    defer {
                        if reusable {
                            let fn = decl.function
                            entries.append(.init(start: fn.offset, end: fn.endOffset,
                                                 code: first..<(encoder.codeOffset - offset)))
                        }
                    }
                    let position = slot - cursor
                    if let cache, position < unchanged.count, unchanged[position] {
                        start = .now
                        encoder.reuse(cache.code, range: cache.entries[position].code)
                        metrics.encodingNS += elapsed(start)
                        metrics.functionsReused += 1
                        continue
                    }
                    start = .now
                    let body = try Checker(tree: tree, index: index, declaration: decl,
                                           configuration: compiler.configuration).check()
                    metrics.checkingAndIRNS += elapsed(start)
                    start = .now
                    try encoder.append(body, declaration: decl, file: tree.file)
                    metrics.encodingNS += elapsed(start)
                }
                if reusable {
                    start = .now
                    let code = encoder.copyBodies(from: offset)
                    if patchLink, case .arm64(let bodies) = code {
                        edits.append(.init(first: cursor, bodies: bodies))
                    }
                    if let cache, objectImage?.update(cache.code, code, first: cursor) == false {
                        objectImage = nil
                    }
                    encoded[name] = CachedFile(code: code, source: tree.file.source, entries: entries)
                    metrics.encodingNS += elapsed(start)
                }
            }
            cursor = end
        }
        if patching {
            if let image = objectImage {
                metrics.objectLayoutReused = true
                return Artifact(bytes: image.bytes, metrics: metrics)
            }
            if patchLink, linker.update(edits, metrics: &metrics) {
                return Artifact(bytes: linker.image, metrics: metrics)
            }
            // The layout changed. Gather every cached file again,
            // including the unchanged ones skipped above.
            start = .now
            encoder = ModuleEncoder(index, configuration: compiler.configuration)
            for name in names { encoder.reuse(encoded[name]!.code) }
            metrics.encodingNS += elapsed(start)
        }
        if reusable, product == .module, case .arm64(let platform) = index.target {
            start = .now
            let image = try encoder.object(platform, keepOffsets: true)
            objectImage = image
            metrics.encodingNS += elapsed(start)
            return Artifact(bytes: image.bytes, metrics: metrics)
        }
        let bytes = try finish(encoder, metrics: &metrics)
        return Artifact(bytes: bytes, metrics: metrics)
    }

    /// Determine the command's imports before assigning library slots.
    /// The body compiler consumes these same trees and parse counts.
    struct ParsedTarget {
        let trees: [FileTree]
        let metrics: Metrics
    }

    mutating func parseWasmTarget() throws -> ParsedTarget {
        var metrics = Metrics()
        let trees = try parseFiles(&metrics)
        return ParsedTarget(trees: trees, metrics: metrics)
    }

    /// A package target has its own lookup and checking context. Encode only
    /// the bodies here, after binding imports to positions in the final image.
    mutating func compileWasmTarget(_ environment: WasmEnvironment, reuseBodies: Bool,
                                    prepared: ParsedTarget?) throws -> WasmObject {
        let parsed = try prepared ?? parseWasmTarget()
        var metrics = parsed.metrics
        let trees = parsed.trees
        let start = ContinuousClock.now
        let index = try Index(trees, target: .wasm, checking: compiler.configuration.typeChecking,
                              wasmImports: environment.imports)
        let (exports, calls) = try environment.resolve(trees, index)
        let command = environment.command ? try WasmCommand(trees, index, environment) : nil
        metrics.functions = index.declarations.count
        metrics.indexingNS = elapsed(start)
        if !reuseBodies { valueCache = nil }
        let artifact = try assembleValues(trees, index, index.values!, metrics, wasmCalls: calls)
        return WasmObject(definitions: index.declarations, exports: exports, artifact: artifact, command: command)
    }

    private mutating func assembleValues(_ trees: [FileTree], _ index: Index, _ values: ValueIndex,
                                         _ initial: Metrics, wasmCalls: [Int]? = nil) throws -> Artifact {
        var metrics = initial
        let recording = reusable && (valueModule || wasmCalls != nil)
        var start = ContinuousClock.now
        let files = recording ? trees.map(ValueCache.File.init) : []
        let imports = recording ? values.imports.map(\.symbol) : []
        var same = valueCache?.compare(files, imports: imports) ?? []
        var entries: [ValueCache.Entry] = []
        if recording { entries.reserveCapacity(index.declarations.count) }
        metrics.indexingNS += elapsed(start)
        start = .now
        var encoder = ModuleEncoder(index, configuration: compiler.configuration, chunkSize: wasmCalls?.count)
        let offset = encoder.codeOffset
        var optimizer = ValueOptimizer()
        metrics.encodingNS = elapsed(start)
        for (slot, declaration) in index.declarations.enumerated() {
            try Task.checkCancellation()
            start = .now
            let first = encoder.codeOffset - offset
            let budget = optimizer.remaining
            var calls: [Int] = []
            defer {
                if recording {
                    entries.append(.init(range: first..<(encoder.codeOffset - offset), calls: calls, budget: budget))
                }
            }
            if let cache = valueCache, !same.isEmpty {
                let previous = cache.entries[slot]
                // A changed callee can become inlineable even when its old
                // body was not. Track every backward edge before inlining.
                if same[slot], previous.calls.allSatisfy({ same[$0] }),
                   optimizer.restore(slot, from: cache.optimizer, budget: previous.budget) {
                    calls = previous.calls
                    encoder.reuse(cache.code, range: previous.range)
                    metrics.functionsReused += 1
                    metrics.encodingNS += elapsed(start)
                    continue
                }
                same[slot] = false
            }
            let checked = try ValueChecker(values, slot, compiler.configuration).check()
            let body: Body
            if compiler.configuration.optimize {
                if recording {
                    for op in checked.code {
                        if case .call(let callee) = op, callee < slot { calls.append(callee) }
                    }
                }
                body = optimizer.optimize(checked, parameters: declaration.signature.parameters.count,
                                          slot: slot, target: index.target)
            } else { body = checked }
            metrics.checkingAndIRNS += elapsed(start)
            start = .now
            try encoder.append(body, declaration: declaration, file: values.functions[slot].tree.file,
                               wasmCalls: wasmCalls)
            metrics.encodingNS += elapsed(start)
        }
        start = .now
        let snapshot = recording ? ValueCache(files: files, imports: imports, code: encoder.copyBodies(from: offset),
                                               entries: entries, optimizer: optimizer) : nil
        metrics.encodingNS += elapsed(start)
        let bytes: [UInt8]
        if wasmCalls != nil {
            guard case .wasm(let chunk) = encoder.finishChunk() else { preconditionFailure("expected Wasm bodies") }
            bytes = chunk
        } else {
            bytes = try finish(encoder, metrics: &metrics)
        }
        if recording { valueCache = snapshot }
        return Artifact(bytes: bytes, metrics: metrics)
    }
}

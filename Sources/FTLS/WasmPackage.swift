@_spi(PackageViews) @_spi(PackageCommands) @_spi(PackageResources) import FTLSCore

/// Compile one product of an already resolved Swift package. The host supplies
/// target membership and file contents. No manifest or filesystem is accessed.
/// Each target has a separate compiler session and imports only direct dependencies.
public struct WasmPackageSession: ~Copyable {
    /// Part of the cache key even when the host keeps its own runtime digest.
    public static let sdkIdentity = WasmSDK.tag + "/" + WasmSDK.sha256
    static func sdkConflict(_ name: String) -> String? {
        guard WasmSDK.modules.contains(name) else { return nil }
        return "FTLS reserves '\(name)' for the WASI SDK and cannot use it as a package target"
    }

    /// A selected single-target product. The package identity, product
    /// name and resolved Swift module name need not match.
    public struct Product: Equatable, Sendable {
        public enum Kind: Sendable { case library, snapshotView, command }
        public let package: String
        public let name: String
        /// First declared target. For a library use roots to see all of them.
        public let target: String
        public let roots: [String]
        public let kind: Kind

        public init(package: String, name: String, target: String, kind: Kind = .library) {
            self.package = package
            self.name = name
            self.target = target
            roots = [target]
            self.kind = kind
        }

        /// All library roots in declaration order, including any that
        /// another root also imports. No new module or implicit imports.
        public init(package: String, name: String, libraryTargets roots: [String]) throws {
            guard (1...8).contains(roots.count), let first = roots.first,
                  roots.allSatisfy({ $0.utf8.count <= 128 && isIdentifier($0) }),
                  Set(roots.map { $0.lowercased() }).count == roots.count else {
                throw WasmPackageSession.error("expected 1 to 8 distinct library target names")
            }
            self.package = package
            self.name = name
            self.target = first
            self.roots = roots
            kind = .library
        }
    }

    public struct Target: Sendable {
        public let name: String
        public let dependencies: [String]
        public let sources: [SourceFile]

        public init(_ name: String, dependencies: [String] = [], sources: [SourceFile]) {
            self.name = name
            self.dependencies = dependencies
            self.sources = sources
        }
    }

    public struct Module: Sendable {
        public let name: String
        public let exports: [String]
        public let metrics: Metrics
    }

    public struct Build: Sendable {
        public let product: Product
        /// Dependency order, visiting roots in declaration order. Libraries
        /// expose only public root functions. Commands expose memory and _start.
        public let modules: [Module]
        public let bytes: [UInt8]
        /// Input commands only. After a trap, read one byte from this address.
        public internal(set) var commandStatusOffset: Int?
        /// Available when the selection was bound with toolchain digests.
        public let dependencies: DependencyCache?
        /// Libraries taken from a previous selection, in build order.
        public let reusedDependencies: [String]
        /// Files to publish with this image, in selection order.
        public let resources: [BundledResource]
    }

    public private(set) var lastSuccessfulBuild: Build?
    public let product: Product
    private let order: [String]
    private let targets: [String: State]
    private var owners: [String: String]
    // Set only for a host-selected product. Its granted file set is fixed.
    var selectedSizes: [String: Int]?
    var resources: [BundledResource] = []

    /// An opt-in compiler check, separate from scalar library exports.
    /// Only a bound local target can supply the immutable resource bytes.
    func bundleText(in name: String, available: Int = WasmCommand.textLimit) throws -> BundleTextModule {
        guard selectedSizes != nil, let state = targets[name], state.dependencies.isEmpty else {
            throw Self.error("expected a selected resource target with no dependencies")
        }
        return try BundleTextModule(package: product.package, target: name, files: state.session.packageSources,
                                    copies: resources, available: available)
    }
    private let configuration: Configuration
    private var toolchain: ToolchainDigests?
    private var offered: DependencyCache?
    var origins: [String: PackageOrigin] = [:]

    mutating func offer(_ cache: DependencyCache?, for digests: ToolchainDigests) {
        toolchain = digests
        if let cache, cache.matches(product.package, digests, configuration) { offered = cache }
    }

    public init(product: Product, targets: [Target], configuration: Configuration = .init()) throws {
        guard !product.package.isEmpty, !product.name.isEmpty else {
            throw Self.error("expected a package identity and product name")
        }
        guard product.roots.allSatisfy(isIdentifier) else {
            throw Self.error("invalid Swift product target")
        }
        guard configuration.wasmFloatBatch == nil,
              !configuration.wasmFuelPerCall || configuration.wasmFuel != nil else {
            throw Self.error("Wasm packages require a fuel budget for per-call metering and do not support batch adapters")
        }
        var configuration = configuration
        // Compile all linked helpers against the same budget.
        if product.kind != .library && configuration.wasmFuel == nil { configuration.wasmFuel = 1_000_000 }
        var states: [String: State] = [:], owners: [String: String] = [:]
        for target in targets {
            let name = target.name
            if let conflict = Self.sdkConflict(name) { throw Self.error(conflict) }
            if product.kind == .snapshotView, ["SwiftUI", "Isomer"].contains(name) {
                throw Self.error("conflicting snapshot SDK module '\(name)'")
            }
            guard isIdentifier(name), !["_", "Swift", "Builtin"].contains(name),
                  states[name] == nil else {
                throw Self.error("invalid or duplicate Swift target '\(name)'")
            }
            guard target.dependencies.allSatisfy(isIdentifier) else {
                throw Self.error("invalid dependency of target '\(name)'")
            }
            guard Set(target.dependencies).count == target.dependencies.count else {
                throw Self.error("duplicate dependency of target '\(name)'")
            }
            for source in target.sources {
                try Self.checkPath(source)
                guard owners.updateValue(name, forKey: source.name) == nil else {
                    throw source.error(0, "duplicate package source")
                }
            }
            states[name] = try State(target, configuration, command: product.kind == .command && name == product.target)
        }
        // Explicit stack so a deep dependency chain cannot exhaust a Wasm stack.
        var active = Set<String>(), done = Set<String>()
        var order: [String] = []
        // Visit the product first. Still validate cycles and missing edges
        // in every supplied target outside its closure.
        for (index, start) in (product.roots + targets.map(\.name)).enumerated() where !done.contains(start) {
            var pending = [(start, false)]
            while let (name, leaving) = pending.popLast() {
                if done.contains(name) { continue }
                guard let target = states[name] else { throw Self.error("missing Swift target '\(name)'") }
                if leaving {
                    active.remove(name)
                    done.insert(name)
                    if index < product.roots.count { order.append(name) }
                } else {
                    guard active.insert(name).inserted else { throw Self.error("cyclic target dependency at '\(name)'") }
                    pending.append((name, true))
                    for child in target.dependencies.reversed() { pending.append((child, false)) }
                }
            }
        }
        self.configuration = configuration
        self.product = product
        self.order = order
        self.targets = states
        self.owners = owners
    }

    private static func error(_ message: String) -> CompilerDiagnostic {
        SourceFile(name: "<package>", source: "").error(0, message)
    }

    private static func checkPath(_ source: SourceFile) throws {
        let path = source.name.utf8
        guard source.name.hasSuffix(".swift"), source.name != "Package.swift",
              path.allSatisfy({ $0 >= 32 && $0 != 127 && $0 != 92 && $0 != 58 }),
              path.split(separator: 47, omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && $0.first != 46
              }) else {
            throw source.error(0, "expected a project-relative Swift source path")
        }
    }

    /// Replace a source or add it to an unrestricted target. Graph edits
    /// and membership changes in a Selection require a new session.
    public mutating func update(_ source: SourceFile, in target: String) throws {
        if let selectedSizes {
            guard source.name.utf8.count <= 1024, let slot = selectedSizes.index(forKey: source.name),
                  selectedSizes[slot].key.utf8.elementsEqual(source.name.utf8),
                  owners[source.name]?.utf8.elementsEqual(target.utf8) == true else {
                throw Self.error("source does not match the selected target and path")
            }
            let otherBytes = selectedSizes.values.reduce(0, +) - selectedSizes[slot].value
            guard source.source.utf8.count <= Selection.byteLimit - otherBytes else {
                throw Self.error("selected sources exceed 128 KiB")
            }
        }
        try Self.checkPath(source)
        guard isIdentifier(target), let state = targets[target] else {
            throw Self.error("missing Swift target '\(target)'")
        }
        if let owner = owners[source.name], owner != target {
            throw source.error(0, "source already belongs to target '\(owner)'")
        }
        try state.update(source)
        selectedSizes?[source.name] = source.source.utf8.count
        owners[source.name] = target
    }

    public mutating func remove(_ path: String) throws {
        guard selectedSizes == nil else { throw Self.error("select the product again to remove files") }
        guard let entry = owners.index(forKey: path), owners[entry].key.utf8.elementsEqual(path.utf8),
              let state = targets[owners[entry].value] else {
            throw Self.error("unknown package source '\(path)'")
        }
        owners.remove(at: entry)
        state.filenames.removeValue(forKey: path.split(separator: "/").last!)
        state.session.remove(path)
        state.object = nil
        state.screen = nil
    }

    /// A failed edit may leave useful parsed files in individual sessions.
    /// Publish a new immutable image only once all targets have succeeded.
    public mutating func compile() throws -> Build {
        let previous = offered
        offered = nil
        var saved = toolchain.map { DependencyCache(package: product.package, toolchain: $0, flags: configuration) }
        var hits = [String]()
        var exportedBy = [String: String]()
        var definitions: [Declaration] = [], modules: [Module] = []
        var chunks: [[UInt8]] = []
        var entry: CompilationSession.ParsedTarget?
        var importCount = 0
        var textModules = [BundleTextModule]()
        var textMetrics = [String: Metrics]()
        if product.kind == .command || product.kind == .snapshotView {
            let root = targets[product.target]!
            // Type-check immutable providers before binding the executable.
            // They export data only, so occupy no Wasm function slots.
            var available = WasmCommand.textLimit
            for name in root.dependencies where selectedSizes != nil {
                try Task.checkCancellation()
                guard let leaf = targets[name], leaf.dependencies.isEmpty else { continue }
                let copies = resources.filter { $0.copy.target == name }
                guard !copies.isEmpty else { continue }
                let sources = leaf.session.packageSources
                guard try sources.contains(where: NativeParser.importsFoundation) else { continue }
                var input = WasmEnvironment(module: name, first: 0, imports: [:], snapshot: false, command: false)
                input.isTextProvider = true
                var measured = Metrics()
                if let cached = previous?.entries[name],
                   cached.matches([], sources, input, copies), cached.object.text != nil {
                    leaf.object = cached.object
                    leaf.environment = input
                    hits.append(name)
                }
                if leaf.environment != input || leaf.object?.text == nil {
                    let module = try bundleText(in: name, available: available)
                    measured.filesParsed = sources.count
                    measured.functions = module.members.count
                    leaf.object = WasmObject(definitions: [], exports: [],
                        artifact: Artifact(bytes: [], metrics: measured), command: nil, text: module)
                    leaf.environment = input
                } else if let text = leaf.object?.text {
                    measured.functions = text.members.count
                    measured.declarationsReused = text.members.count
                }
                guard let object = leaf.object, let text = object.text, text.byteCount <= available else {
                    throw Self.error("imported text exceeds the image data budget")
                }
                available -= text.byteCount
                textModules.append(text)
                textMetrics[name] = measured
                saved?.entries[name] = .init(edges: [], files: sources, resources: copies,
                                              environment: input, object: object)
            }
        }
        if product.kind == .command {
            let root = targets[product.target]!
            let owners = Dictionary(uniqueKeysWithValues: textModules.map { ($0.target, Set($0.members.map(\.owner))) })
            root.bindCommandOwners(owners, configuration)
            if let cached = root.object?.command {
                importCount = cached.importCount
            } else {
                let parsed = try root.session.parseWasmTarget()
                importCount = WasmCommand.importCount(parsed.trees)
                entry = parsed
            }
        }
        for name in order {
            try Task.checkCancellation()
            let target = targets[name]!
            if let metrics = textMetrics[name] {
                modules.append(Module(name: name, exports: [], metrics: metrics))
                continue
            }
            var imports = WasmImports()
            for child in target.dependencies {
                if targets[child]!.object!.text != nil && name != product.target {
                    throw Self.error("only the executable can import resource text from '\(child)'")
                }
                imports[child] = targets[child]!.object!.exports
            }
            let root = product.roots.contains(name)
            // WASI imports precede all definitions including the dependencies.
            let first = definitions.count + importCount
            var input = WasmEnvironment(module: name, first: first, imports: imports,
                                        snapshot: product.kind == .snapshotView, command: root && product.kind == .command)
            input.origin = origins[name]
            if root { input.textModules = textModules }
            if root && product.kind == .snapshotView {
                let (values, metrics) = try target.snapshot(input, configuration)
                guard let plan = values.snapshot else { throw Self.error("missing snapshot plan") }
                let bytes = try WebAssembly.snapshot(plan, values: values, configuration: configuration,
                                                     definitions: definitions, chunks: chunks)
                let exports = ["memory", "ftls_plan3"] + plan.actions.indices.map { "ftls_action3_\($0)" }
                modules.append(Module(name: name, exports: exports, metrics: metrics))
                let result = Build(product: product, modules: modules, bytes: bytes,
                                   dependencies: saved, reusedDependencies: hits, resources: resources)
                lastSuccessfulBuild = result
                return result
            }
            // Never seed the parser or its incremental body cache. Only a
            // newly bound library can use this path. A miss in a dependency
            // also invalidates its importers, even if the interface survived.
            let copies = resources.filter { $0.copy.target == name }
            if !root, let entry = previous?.entries[name],
               target.dependencies.allSatisfy({ hits.contains($0) }),
               entry.matches(target.dependencies, target.session.packageSources, input, copies) {
                target.environment = input
                target.object = entry.object
                hits.append(name)
            }
            let (object, metrics) = try target.compile(input, prepared: root ? entry : nil)
            if !root || product.kind == .library {
                saved?.entries[name] = .init(edges: target.dependencies, files: target.session.packageSources,
                                             resources: copies, environment: input, object: object)
            }
            if root && object.command == nil && object.exports.isEmpty {
                throw Self.error("root target '\(name)' requires a public scalar function")
            }
            if root && product.roots.count > 1 {
                for symbol in object.exports {
                    if let other = exportedBy.updateValue(name, forKey: symbol.name) {
                        throw Self.error("FTLS cannot export '\(symbol.name)' from both '\(other)' and '\(name)' in one Wasm module")
                    }
                }
            }
            for var declaration in object.definitions {
                declaration.hidden = !root || !declaration.function.isPublic
                definitions.append(declaration)
            }
            chunks.append(object.artifact.bytes)
            if let command = object.command {
                let bytes = command.image(definitions, chunks, configuration)
                modules.append(Module(name: name, exports: ["memory", "_start"], metrics: metrics))
                let result = Build(product: product, modules: modules, bytes: bytes,
                                   commandStatusOffset: command.statusOffset,
                                   dependencies: saved, reusedDependencies: hits, resources: resources)
                lastSuccessfulBuild = result
                return result
            }
            modules.append(Module(name: name, exports: object.exports.map(\.name), metrics: metrics))
        }
        var image = WebAssembly(Index(wasmDefinitions: definitions), configuration: configuration,
                                includeHeader: true, cachedHeader: nil)
        for chunk in chunks { image.reuse(chunk[...]) }
        let result = Build(product: product, modules: modules, bytes: image.finish(),
                           dependencies: saved, reusedDependencies: hits, resources: resources)
        lastSuccessfulBuild = result
        return result
    }

    private final class State {
        let dependencies: [String]
        var session: CompilationSession
        var environment: WasmEnvironment?
        var object: WasmObject?
        var filenames = [Substring: String]()
        var screen: ValueIndex?
        private var commandOwners = [String: Set<String>]()

        /// A different set of type names changes whether a member used in
        /// print is a scalar expression or part of a String expression.
        func bindCommandOwners(_ owners: [String: Set<String>], _ configuration: Configuration) {
            guard owners != commandOwners else { return }
            let files = session.packageSources
            let parser = ConditionalParser(NativeParser(commandTextOwners: owners), os: "WASI", architecture: "wasm32",
                                           modules: WasmSDK.modules.union(dependencies), defines: ["SWIFT_PACKAGE"])
            session = Compiler(configuration: configuration, parser: parser).makeSession()
            for file in files { session.update(file) }
            commandOwners = owners
            object = nil
            environment = nil
        }

        init(_ target: Target, _ configuration: Configuration, command: Bool) throws {
            dependencies = target.dependencies
            let parser = ConditionalParser(NativeParser(command: command), os: "WASI", architecture: "wasm32",
                                           modules: WasmSDK.modules.union(dependencies), defines: ["SWIFT_PACKAGE"])
            session = Compiler(configuration: configuration, parser: parser).makeSession()
            for file in target.sources { try update(file) }
        }

        func update(_ source: SourceFile) throws {
            // Swift uses the basename to distinguish file-private declarations.
            // Reject aliases before changing a valid incremental session.
            let name = source.name.split(separator: "/").last!
            if let existing = filenames[name], !existing.utf8.elementsEqual(source.name.utf8) {
                throw source.error(0, "filename '\(name)' already used by '\(existing)' in this target")
            }
            filenames[name] = source.name
            session.update(source)
            object = nil
            screen = nil
        }

        func snapshot(_ input: WasmEnvironment, _ configuration: Configuration) throws -> (ValueIndex, Metrics) {
            var metrics = Metrics()
            if input == environment, let screen {
                metrics.functions = screen.functions.count
                metrics.declarationsReused = metrics.functions
                return (screen, metrics)
            }
            let files = session.packageSources
            let modules = input.imports.mapValues { Set($0.map(\.name)) }
            let tree = try LiveViewParser.packageSnapshot(files, modules: modules)
            let values = try ValueIndex([tree], target: .wasm, module: nil, checking: configuration.typeChecking,
                                        wasmImports: input.imports, viewText: input.textModules)
            metrics.filesParsed = files.count
            metrics.functions = values.functions.count
            screen = values
            environment = input
            return (values, metrics)
        }

        func compile(_ input: WasmEnvironment, prepared: CompilationSession.ParsedTarget?) throws -> (WasmObject, Metrics) {
            let unchanged = input == environment
            if unchanged, let object {
                var metrics = Metrics()
                metrics.functions = object.definitions.count
                metrics.declarationsReused = metrics.functions
                metrics.functionsReused = metrics.functions
                return (object, metrics)
            }
            // A signature, argument label, export slot or target base change
            // invalidates encoded calls even if all client sources are identical.
            let result = try session.compileWasmTarget(input, reuseBodies: unchanged, prepared: prepared)
            environment = input
            object = result
            return (result, result.artifact.metrics)
        }
    }
}

struct WasmExport: Sendable, Equatable {
    let name: String
    let labels: [String]
    let signature: Signature
    let slot: Int
}

typealias WasmImports = [String: [WasmExport]]

struct WasmObject: Sendable {
    let definitions: [Declaration]
    let exports: [WasmExport]
    let artifact: Artifact
    let command: WasmCommand?
    var text: BundleTextModule? = nil
}

struct WasmEnvironment: Equatable, Sendable {
    let sdkIdentity = WasmPackageSession.sdkIdentity
    let module: String
    let first: Int
    let imports: WasmImports
    let snapshot: Bool
    let command: Bool
    var isTextProvider = false
    var origin: PackageOrigin?
    var textModules: [BundleTextModule] = []

    func resolve(_ trees: [FileTree], _ index: Index) throws -> ([WasmExport], [Int]) {
        guard let source = trees.first?.file else {
            throw SourceFile(name: "<package>", source: "").error(0, "no Swift sources in target '\(module)'")
        }
        for tree in trees {
            if tree.importsFoundation {
                throw tree.file.error(0, "Wasm packages do not support Foundation host imports")
            }
            if let offset = tree.publicTypeOffset ??
                tree.records.first(where: { tree.publicNominals.contains($0.name) })?.offset ??
                tree.enumerations.first(where: { tree.publicNominals.contains(tree.text($0)) }).map({ Int(tree[$0].offset) }) {
                throw tree.file.error(offset, "public types in Wasm packages are unsupported")
            }
        }
        var exports: [WasmExport] = []
        let values = index.values!
        for (slot, decl) in index.declarations.enumerated() {
            let fn = decl.function, info = values.functions[slot]
            // FTV3 accepts only its two existing i32 function shapes,
            // even for internal functions that a host cannot call.
            let signature = decl.signature
            if snapshot {
                guard signature.parameters.count <= 1, signature.parameters.allSatisfy({ $0.wasm == 0x7f }),
                      signature.resultCount == 1, signature.result.wasm == 0x7f else {
                    throw info.tree.file.error(fn.offset, "snapshot helpers must lower to () -> i32 or (i32) -> i32")
                }
            }
            guard fn.isPublic else { continue }
            // Require exact Swift spellings. A record lowered to one lane is
            // not interchangeable with a public parameter of that scalar type.
            guard fn.kind == .free, !fn.isThrowing, fn.name == decl.symbol,
                  info.parameters.allSatisfy({ $0.defaultValue == nil }),
                  (try? info.tree.signature(of: fn, for: .wasm)) == decl.signature else {
                throw info.tree.file.error(fn.offset, "expected a non-overloaded public scalar Wasm function without defaults")
            }
            exports.append(WasmExport(name: fn.name, labels: info.parameters.map(\.label),
                                      signature: decl.signature, slot: first + slot))
        }
        // The IR numbers local definitions first, then imported functions.
        guard values.wasmImportSlots.count == values.imports.count else {
            throw source.error(0, "unsupported Wasm host import")
        }
        let calls = Array(first..<(first + index.declarations.count)) + values.wasmImportSlots
        return (exports, calls)
    }
}

extension ImportedFunction {
    init(wasmModule: String, export: WasmExport) {
        module = wasmModule
        name = export.name
        symbol = wasmModule + "." + export.name
        labels = export.labels
        signature = export.signature
        stringParameters = []
    }
}

import FTLS

// One synchronous caller per Worker. The host allocates the source bytes
// in this instance and copies the result before the next compile.
@_cdecl("ftls_alloc")
public func allocate(_ count: Int32) -> UnsafeMutablePointer<UInt8> {
    .allocate(capacity: Int(count))
}

@MainActor @_cdecl("ftls_compile")
public func compile(_ source: UnsafeMutablePointer<UInt8>, _ count: Int32,
                    _ contractSize: Int32, _ fuel: UInt32) -> Int32 {
    defer { source.deallocate() }
    let bytes = UnsafeBufferPointer(start: source, count: Int(count))
    do {
        var configuration = Configuration(wasmFuel: fuel)
        var plugins: [any CompilerPlugin] = []
        // Three leading NUL bytes request standalone per-call metering.
        // Scalar signatures cannot contain NUL. Batch and modifier contracts
        // have one and two leading empty fields respectively.
        let perCall = contractSize >= 3 && source[Int(count)] == 0 &&
            source[Int(count) + 1] == 0 && source[Int(count) + 2] == 0
        configuration.wasmFuelPerCall = perCall
        let prefix = perCall ? 3 : 0
        if Int(contractSize) > prefix {
            // Host contract follows the exact source bytes in the same allocation.
            let contract = UnsafeBufferPointer(start: source + Int(count) + prefix, count: Int(contractSize) - prefix)
            var fields = String(decoding: contract, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false)
            if fields.count >= 2, fields[0].isEmpty, fields[1].isEmpty {
                let surface = try modifiers(fields.dropFirst(2))
                let input = SourceFile(name: "Input.swift", source: String(decoding: bytes, as: UTF8.self))
                let wasm = try surface.compile(input, fuel: fuel)
                wasm.withUnsafeBufferPointer { send($0.baseAddress!, Int32($0.count)) }
                return 0
            }
            let batch = fields.first?.isEmpty == true
            if batch { fields.removeFirst() }
            guard fields.count >= 2, !fields[0].isEmpty else { throw ContractError.invalid }
            func type(_ field: Substring) throws -> WasmEntryPoint.Value {
                guard let value = WasmEntryPoint.Value(rawValue: String(field)) else { throw ContractError.invalid }
                return value
            }
            let result = fields[1] == "Void" ? nil : try type(fields[1])
            let entry = WasmEntryPoint(String(fields[0]), parameters: try fields.dropFirst(2).map(type), result: result)
            if batch { configuration.wasmFloatBatch = entry }
            else { plugins.append(entry) }
        }
        if contractSize == -5 || contractSize == -6 {
            var request = try ProductFields(bytes)
            let result = try request.read(describe: contractSize == -5, fuel: fuel)
            result.bytes.withUnsafeBufferPointer { send($0.baseAddress!, Int32($0.count)) }
            // A negative status carries the bitwise complement of the offset.
            return result.offset.map { ~Int32($0) } ?? 0
        }
        if contractSize == -4 {
            let wasm = try compilePackage(bytes, fuel)
            wasm.withUnsafeBufferPointer { send($0.baseAddress!, Int32($0.count)) }
            return 0
        }
        let compiler: Compiler
        switch contractSize {
        case -3: compiler = .snapshotView(configuration: configuration)
        case -2:
            configuration.wasmFuelPerCall = true
            compiler = .sharedView(configuration: configuration)
        case -1: compiler = .liveView(configuration: configuration)
        default: compiler = Compiler(configuration: configuration, plugins: plugins)
        }
        let wasm = try compiler.compile(String(decoding: bytes, as: UTF8.self), to: .wasm)
        wasm.withUnsafeBufferPointer { send($0.baseAddress!, Int32($0.count)) }
        return 0
    } catch {
        var message = String(describing: error)
        message.withUTF8 { send($0.baseAddress!, Int32($0.count)) }
        return 1
    }
}

// Two empty fields distinguish a host modifier schema from the scalar
// and batch contracts. Only the trusted host supplies this description.
private func modifiers(_ fields: ArraySlice<Substring>) throws -> WasmModifierInterface {
    var rest = fields
    func next() throws -> String {
        guard let field = rest.popFirst(), !field.isEmpty else { throw ContractError.invalid }
        return String(field)
    }
    guard let version = UInt32(try next()) else { throw ContractError.invalid }
    let module = try next(), receiver = try next(), entry = try next()
    var floatInputs: [String] = []
    if rest.first == "$inputs" {
        _ = rest.popFirst()
        guard let count = Int(try next()), (1...16).contains(count) else { throw ContractError.invalid }
        for _ in 0..<count { floatInputs.append(try next()) }
    }
    var methods: [WasmModifierInterface.Method] = []
    while !rest.isEmpty {
        let owner = try next(), name = try next()
        guard methods.count < 128, let count = Int(try next()), (0...6).contains(count) else {
            throw ContractError.invalid
        }
        var parameters: [WasmModifierInterface.Parameter] = []
        for _ in 0..<count {
            let label = try next()
            guard let kind = WasmModifierInterface.Parameter.Kind(rawValue: try next()),
                  let optional = Bool(try next()) else { throw ContractError.invalid }
            parameters.append(.init(label, kind, hasDefault: optional))
        }
        methods.append(.init(owner, name, parameters))
    }
    return .init(version: version, module: module, receiver: receiver, entry: entry, methods: methods,
                 floatInputs: floatInputs)
}

private enum ContractError: Error { case invalid }

// One last graph per compiler Worker. Resolve target IDs in the host. The
// wire form carries Swift module names, project-relative paths and source
// contents. Only text changes in an otherwise identical graph reuse sessions.
private final class PackageCache {
    let shape: [[UInt8]]
    var files: [String: String]
    var session: WasmPackageSession

    init(shape: [[UInt8]], files: [String: String], product: WasmPackageSession.Product,
         targets: [WasmPackageSession.Target], checking: Configuration.TypeChecking, fuel: UInt32) throws {
        self.shape = shape
        self.files = files
        session = try WasmPackageSession(product: product, targets: targets,
                                         configuration: .init(typeChecking: checking, wasmFuel: fuel))
    }
}

@MainActor private var packageCache: PackageCache?

@MainActor
private func compilePackage(_ bytes: UnsafeBufferPointer<UInt8>, _ fuel: UInt32) throws -> [UInt8] {
    guard bytes.count <= 262144, let input = String(validating: bytes, as: UTF8.self) else {
        throw ContractError.invalid
    }
    var fields = input.split(separator: "\0", maxSplits: 1024, omittingEmptySubsequences: false)[...]
    var shape = [Array(WasmPackageSession.sdkIdentity.utf8), Array(String(fuel).utf8)]
    func next() throws -> String {
        guard let field = fields.popFirst(), !field.isEmpty else { throw ContractError.invalid }
        shape.append(Array(field.utf8))
        return String(field)
    }
    func count(_ allowed: ClosedRange<Int>) throws -> Int {
        guard let n = Int(try next()), allowed.contains(n) else { throw ContractError.invalid }
        return n
    }
    var files = [String: String]()
    func readFiles() throws -> [SourceFile] {
        var sources = [SourceFile]()
        for _ in 0..<(try count(1...128)) {
            let path = try next()
            guard files.count < 128, files[path] == nil,
                  let source = fields.popFirst(), !source.contains("\0") else { throw ContractError.invalid }
            let text = String(source)
            files[path] = text
            sources.append(SourceFile(name: path, source: text))
        }
        return sources
    }
    guard try next() == "1", let checking = Configuration.TypeChecking(rawValue: try next()),
          checking == .explicit || checking == .fast else { throw ContractError.invalid }
    let product = try WasmPackageSession.Product(package: next(), name: next(), target: next(), kind: .snapshotView)
    var targets = [WasmPackageSession.Target]()
    for _ in 0..<(try count(1...32)) {
        let module = try next()
        var dependencies = [String]()
        for _ in 0..<(try count(0...31)) { dependencies.append(try next()) }
        targets.append(try .init(module, dependencies: dependencies, sources: readFiles()))
    }
    guard fields.isEmpty else { throw ContractError.invalid }
    let current: PackageCache
    if let cache = packageCache, cache.shape == shape {
        current = cache
        for target in targets {
            for source in target.sources {
                if cache.files[source.name]?.utf8.elementsEqual(source.source.utf8) != true {
                    try cache.session.update(source, in: target.name)
                    cache.files[source.name] = source.source
                }
            }
        }
    } else {
        current = try PackageCache(shape: shape, files: files, product: product, targets: targets,
                                   checking: checking, fuel: fuel)
    }
    let result = try current.session.compile()
    packageCache = current
    return result.bytes
}

// Product v1 uses one complete request. A description grants no files.
// Compiling rechecks the current inventory against the supplied selection.
private struct ProductFields {
    typealias Session = WasmPackageSession
    typealias Selection = Session.Selection
    private var fields: ArraySlice<Substring>
    private var copies = [(input: Session.ResourceInput, root: String, destination: String)]()

    init(_ bytes: UnsafeBufferPointer<UInt8>) throws {
        var body = bytes[...]
        if bytes.first == 0 {
            guard bytes.count >= 9 else { throw ContractError.invalid }
            let frame = UnsafeRawBufferPointer(bytes)
            let request = UInt32(littleEndian: frame.loadUnaligned(fromByteOffset: 1, as: UInt32.self))
            let names = UInt32(littleEndian: frame.loadUnaligned(fromByteOffset: 5, as: UInt32.self))
            guard request <= 524_288, names <= 524_288 else { throw ContractError.invalid }
            let start = 9 + Int(request)
            var cursor = start + Int(names)
            guard cursor <= bytes.count, bytes.count - cursor <= 2_097_152,
                  let text = String(validating: bytes[start..<cursor], as: UTF8.self) else { throw ContractError.invalid }
            let items = text.split(separator: "\0", maxSplits: 640, omittingEmptySubsequences: false)
            guard (1...640).contains(items.count), items.count % 5 == 0 else { throw ContractError.invalid }
            for i in stride(from: 0, to: items.count, by: 5) {
                guard let n = Int(items[i + 4]), n >= 0, n <= bytes.count - cursor else { throw ContractError.invalid }
                let input = Session.ResourceInput(target: String(items[i]), path: String(items[i + 2]),
                                                  bytes: Array(bytes[cursor..<(cursor + n)]))
                copies.append((input, String(items[i + 1]), String(items[i + 3])))
                cursor += n
            }
            guard cursor == bytes.count else { throw ContractError.invalid }
            body = bytes[9..<start]
        }
        guard body.count <= 524_288, let input = String(validating: body, as: UTF8.self) else {
            throw ContractError.invalid
        }
        // The selection can echo up to 1,024 unused names in addition to
        // the initial inventory. The existing 512 KiB byte cap still applies.
        fields = input.split(separator: "\0", maxSplits: 2816, omittingEmptySubsequences: false)[...]
    }

    private mutating func next(empty: Bool = false) throws -> String {
        guard let field = fields.popFirst(), empty || !field.isEmpty, !field.utf8.contains(0) else {
            throw ContractError.invalid
        }
        return String(field)
    }

    private mutating func count(_ range: ClosedRange<Int>) throws -> Int {
        guard let n = Int(try next()), range.contains(n) else { throw ContractError.invalid }
        return n
    }

    private mutating func list(_ range: ClosedRange<Int>) throws -> [String] {
        var result = [String]()
        for _ in 0..<(try count(range)) { result.append(try next()) }
        return result
    }

    private mutating func header() throws -> (String, String, Session.Product.Kind) {
        guard try next() == "1" else { throw ContractError.invalid }
        let identity = try next(), name = try next()
        switch try next() {
        case "library": return (identity, name, .library)
        case "snapshot": return (identity, name, .snapshotView)
        case "command": return (identity, name, .command)
        default: throw ContractError.invalid
        }
    }

    private mutating func expected() throws -> Selection {
        let (identity, name, kind) = try header()
        var targets = [Selection.Target]()
        for _ in 0..<(try count(1...8)) {
            try targets.append(.init(name: next(), dependencies: list(0...7), paths: list(1...64)))
        }
        guard let last = targets.last?.name else { throw ContractError.invalid }
        var roots = [last]
        if fields.first == "roots" {
            fields.removeFirst()
            roots = try list(1...8)
        }
        guard kind == .library || roots.count == 1 else { throw ContractError.invalid }
        let product = kind == .library
            ? try Session.Product(package: identity, name: name, libraryTargets: roots)
            : Session.Product(package: identity, name: name, target: roots[0], kind: kind)
        return try Selection(product: product, targets: targets)
    }

    mutating func read(describe: Bool, fuel: UInt32) throws -> (bytes: [UInt8], offset: Int?) {
        let (identity, name, kind) = try header()
        let file = try SourceFile(name: "Package.swift", source: next(empty: true))
        let paths = try list(1...64)
        let description: Session.Manifest
        if fields.first == "inventory" {
            fields.removeFirst()
            description = try Session.Manifest(file, paths: paths, withheldPaths: list(0...1),
                                               resourcePaths: list(0...1024))
        } else {
            description = try Session.Manifest(file, paths: paths)
        }
        let selected = try description.selection(package: identity, product: name, kind: kind)
        if describe {
            guard fields.isEmpty, copies.isEmpty else { throw ContractError.invalid }
            let output: String
            switch kind {
            case .library: output = "library"
            case .snapshotView: output = "snapshot"
            case .command: output = "command"
            }
            var result = ["1", identity, name, output, String(selected.targets.count)]
            for target in selected.targets {
                result += [target.name, String(target.dependencies.count)] + target.dependencies
                result += [String(target.paths.count)] + target.paths
            }
            // Preserve the original description for a single root.
            if selected.product.roots.count > 1 {
                result += ["roots", String(selected.product.roots.count)] + selected.product.roots
            }
            if !description.platforms.isEmpty {
                result.append(String(description.platforms.count))
                for platform in description.platforms { result += [platform.name.rawValue, platform.version] }
            }
            if !description.unassignedPaths.isEmpty {
                result += ["unassigned", String(description.unassignedPaths.count)] + description.unassignedPaths
            }
            if !description.unclaimedPaths.isEmpty {
                result += ["unclaimed", String(description.unclaimedPaths.count)] + description.unclaimedPaths
            }
            if !selected.resources.isEmpty {
                result += ["copies", String(selected.resources.count)]
                for item in selected.resources {
                    result += [item.target, item.root, item.path, item.destination]
                }
            }
            return (Array(result.joined(separator: "\0").utf8), nil)
        }
        guard let mode = Configuration.TypeChecking(rawValue: try next()),
              mode == .explicit || mode == .fast else { throw ContractError.invalid }
        let prior = try expected()
        let graph = try Selection(product: selected.product, targets: selected.targets)
        guard prior == graph else { throw file.error(0, "package selections disagree") }
        guard copies.count == selected.resources.count else { throw file.error(0, "resource count changed") }
        for (grant, fileCopy) in zip(copies, selected.resources) {
            guard grant.input.target.utf8.elementsEqual(fileCopy.target.utf8),
                  grant.input.path.utf8.elementsEqual(fileCopy.path.utf8),
                  grant.root.utf8.elementsEqual(fileCopy.root.utf8),
                  grant.destination.utf8.elementsEqual(fileCopy.destination.utf8) else {
                throw file.error(0, "resource selection changed")
            }
        }
        var files = [SourceFile]()
        for _ in 0..<(try count(1...64)) {
            try files.append(.init(name: next(), source: next(empty: true)))
        }
        // The Swift Selection describes the Wasm graph only. Compare
        // native metadata separately when the host echoes a description.
        let stale = file.error(0, "platform metadata changed since product selection")
        if !description.platforms.isEmpty ||
            (!fields.isEmpty && fields.first != "unassigned" && fields.first != "unclaimed") {
            guard !fields.isEmpty, try count(1...2) == description.platforms.count else { throw stale }
            for platform in description.platforms {
                guard try next() == platform.name.rawValue, try next() == platform.version else { throw stale }
            }
        }
        // Excluded and unclaimed files are names only. They cannot be
        // granted as sources. A changed inventory requires rediscovery.
        if !description.unassignedPaths.isEmpty || fields.first == "unassigned" {
            guard fields.popFirst() == "unassigned",
                  try list(1...64) == description.unassignedPaths else {
                throw file.error(0, "unassigned paths changed since product selection")
            }
        }
        if !description.unclaimedPaths.isEmpty || fields.first == "unclaimed" {
            guard fields.popFirst() == "unclaimed",
                  try list(1...1024).elementsEqual(description.unclaimedPaths, by: { $0.utf8.elementsEqual($1.utf8) }) else {
                throw file.error(0, "unclaimed paths changed since product selection")
            }
        }
        guard fields.isEmpty else { throw ContractError.invalid }
        let settings = Configuration(typeChecking: mode, wasmFuel: fuel, wasmFuelPerCall: kind == .library)
        var session = try selected.makeSession(sources: files, resources: copies.map(\.input), configuration: settings)
        let built = try session.compile()
        return (built.bytes, built.commandStatusOffset)
    }
}

@_extern(wasm, module: "ftls", name: "output")
private func send(_ bytes: UnsafePointer<UInt8>, _ count: Int32)

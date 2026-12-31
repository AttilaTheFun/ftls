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
    var shape = [Array(String(fuel).utf8)]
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

@_extern(wasm, module: "ftls", name: "output")
private func send(_ bytes: UnsafePointer<UInt8>, _ count: Int32)

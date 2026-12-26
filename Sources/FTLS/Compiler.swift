import FTLSCore

public typealias SourceFile = FTLSCore.SourceFile
public typealias CompilerDiagnostic = FTLSCore.CompilerDiagnostic
public typealias FileTree = FTLSCore.FileTree
public typealias NodeID = FTLSCore.NodeID
public typealias Function = FTLSCore.Function
public typealias SourceParser = FTLSCore.SourceParser
public typealias NativeParser = FTLSCore.NativeParser

public enum ARM64Platform: Sendable, Hashable {
    case macOS, linux
}

public enum Target: Sendable, Hashable {
    case wasm
    case arm64(ARM64Platform)
}

public struct Configuration: Sendable {
    /// Future inference policies belong at the checker boundary.
    public enum TypeChecking: Sendable { case explicit }
    public var typeChecking: TypeChecking
    public var optimize: Bool

    public init(typeChecking: TypeChecking = .explicit, optimize: Bool = true) {
        self.typeChecking = typeChecking
        self.optimize = optimize
    }
}

public struct Metrics: Codable, Sendable {
    public internal(set) var parsingNS = 0
    public internal(set) var indexingNS = 0
    public internal(set) var checkingAndIRNS = 0
    public internal(set) var encodingNS = 0
    public internal(set) var filesParsed = 0
    public internal(set) var functions = 0
    public internal(set) var functionsReused = 0
}

public struct Artifact: Sendable {
    public let bytes: [UInt8]
    public let metrics: Metrics
}

private func elapsed(_ start: ContinuousClock.Instant) -> Int {
    let d = start.duration(to: .now).components
    return Int(d.seconds * 1_000_000_000 + d.attoseconds / 1_000_000_000)
}

public struct Compiler: Sendable {
    public let configuration: Configuration
    public let parser: any SourceParser

    public init(configuration: Configuration = .init(), parser: any SourceParser = NativeParser()) {
        self.configuration = configuration
        self.parser = parser
    }

    public func compile(_ source: String, to target: Target = .wasm) throws -> [UInt8] {
        try compile(sources: [SourceFile(name: "Input.swift", source: source)], to: target).bytes
    }

    public func compile(sources: [SourceFile], to target: Target = .wasm) throws -> Artifact {
        var session = CompilationSession(compiler: self, reusable: false)
        for source in sources {
            guard !session.contains(source.name) else {
                throw source.error(0, "duplicate source file name")
            }
            session.update(source)
        }
        return try session.compile(to: target)
    }

    public func makeSession() -> CompilationSession { CompilationSession(compiler: self) }
}

/// Single-owner cache. Input order determines export order and function IDs.
public struct CompilationSession: ~Copyable {
    private struct Symbol: Equatable {
        let name: String
        let signature: Signature
    }

    private let compiler: Compiler
    private let reusable: Bool
    private var symbols: [Symbol] = []
    private var encoded: [String: EncodedFile] = [:]
    private var lastTarget: Target?
    private var names: [String] = []
    private var sources: [String: SourceFile] = [:]
    private var parsed: [String: FileTree] = [:]

    fileprivate init(compiler: Compiler, reusable: Bool = true) {
        self.compiler = compiler
        self.reusable = reusable
    }
    fileprivate func contains(_ name: String) -> Bool { sources[name] != nil }

    public mutating func update(_ source: SourceFile) {
        if let old = sources[source.name] {
            if old.source.utf8.elementsEqual(source.source.utf8) { return }
        } else {
            names.append(source.name)
        }
        sources[source.name] = source
        parsed[source.name] = nil
        encoded[source.name] = nil
    }

    public mutating func remove(_ name: String) {
        sources[name] = nil
        parsed[name] = nil
        encoded[name] = nil
        names.removeAll { $0 == name }
    }

    public mutating func compile(to target: Target = .wasm) throws -> Artifact {
        var metrics = Metrics()
        var start = ContinuousClock.now
        var trees: [FileTree] = []
        for name in names {
            try Task.checkCancellation()
            if let tree = parsed[name] {
                trees.append(tree)
            } else {
                let tree = try compiler.parser.parse(sources[name]!)
                parsed[name] = tree
                trees.append(tree)
                metrics.filesParsed += 1
            }
        }
        metrics.parsingNS = elapsed(start)
        start = .now
        let index = try Index(trees, target: target)
        // Calls encode function indices. Only reuse code when every exported
        // name, slot and signature is unchanged. File edits evict their bodies.
        if reusable {
            let current = index.declarations.map { Symbol(name: $0.function.name, signature: $0.signature) }
            if lastTarget != target || symbols != current {
                lastTarget = target
                encoded.removeAll(keepingCapacity: true)
                symbols = current
            }
        }
        metrics.indexingNS = elapsed(start)
        metrics.functions = index.declarations.count
        start = .now
        var encoder = ModuleEncoder(index)
        metrics.encodingNS = elapsed(start)
        var cursor = 0
        for tree in trees {
            let name = tree.file.name
            let end = cursor + tree.functions.count
            if let bytes = encoded[name] {
                start = .now
                encoder.reuse(bytes)
                metrics.encodingNS += elapsed(start)
                metrics.functionsReused += tree.functions.count
            } else {
                let offset = encoder.codeOffset
                for decl in index.declarations[cursor..<end] {
                    try Task.checkCancellation()
                    start = .now
                    let body: Body
                    switch compiler.configuration.typeChecking {
                    case .explicit:
                        body = try Checker(tree: tree, index: index, declaration: decl,
                                           optimize: compiler.configuration.optimize).check()
                    }
                    metrics.checkingAndIRNS += elapsed(start)
                    start = .now
                    try encoder.append(body, declaration: decl, file: tree.file)
                    metrics.encodingNS += elapsed(start)
                }
                if reusable {
                    start = .now
                    encoded[name] = encoder.copyBodies(from: offset)
                    metrics.encodingNS += elapsed(start)
                }
            }
            cursor = end
        }
        start = .now
        let bytes = try encoder.finish()
        metrics.encodingNS += elapsed(start)
        return Artifact(bytes: bytes, metrics: metrics)
    }
}

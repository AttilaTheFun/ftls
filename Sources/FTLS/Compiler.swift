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
    public enum TypeChecking: String, Sendable { case explicit, fast }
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
    private var aggregateArtifact: Artifact?
    private var valueModule = false
    private var dirty = true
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

    public mutating func update(_ source: SourceFile) {
        if let old = sources[source.name] {
            if old.source.utf8.elementsEqual(source.source.utf8) { return }
        } else {
            names.append(source.name)
        }
        dirty = true
        aggregateArtifact = nil
        sources[source.name] = source
        parsed[source.name] = nil
        encoded[source.name]?.stale = true
    }

    public mutating func remove(_ name: String) {
        dirty = true
        aggregateArtifact = nil
        sources[name] = nil
        parsed[name] = nil
        encoded[name] = nil
        names.removeAll { $0 == name }
    }

    public mutating func compile(to target: Target = .wasm) throws -> Artifact {
        var metrics = Metrics()
        try Task.checkCancellation()
        if let aggregateArtifact, lastTarget == target {
            metrics.functions = aggregateArtifact.metrics.functions
            metrics.functionsReused = metrics.functions
            return Artifact(bytes: aggregateArtifact.bytes, metrics: metrics)
        }
        aggregateArtifact = nil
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
        // name, slot and signature is unchanged.
        if reusable {
            let current = index.declarations.map { Symbol(name: $0.symbol, signature: $0.signature) }
            // Layouts, defaults and overloads can change without changing the
            // flattened signature. Invalidate value modules on any source edit.
            let values = index.values != nil
            if lastTarget != target || symbols != current || (dirty && (values || valueModule)) {
                lastTarget = target
                encoded.removeAll(keepingCapacity: true)
                symbols = current
            }
            valueModule = values
            dirty = false
        }
        metrics.indexingNS = elapsed(start)
        return try assemble(trees, index, metrics)
    }

    mutating func assemble(_ trees: [FileTree], _ index: Index, _ initial: Metrics) throws -> Artifact {
        var metrics = initial
        metrics.functions = index.declarations.count
        let target = index.target
        var start = ContinuousClock.now
        var encoder = ModuleEncoder(index)
        metrics.encodingNS = elapsed(start)
        var cursor = 0
        var optimizer = ValueOptimizer()
        for tree in trees {
            let name = tree.file.name
            let end = cursor + tree.functions.count
            let cache = encoded[name]
            if let cache, !cache.stale {
                start = .now
                encoder.reuse(cache.code)
                metrics.encodingNS += elapsed(start)
                metrics.functionsReused += tree.functions.count
            } else {
                let offset = encoder.codeOffset
                let partial = reusable && index.values == nil
                start = .now
                let unchanged = cache?.unchanged(in: tree) ?? []
                var entries: [CachedFile.Entry] = []
                if partial { entries.reserveCapacity(tree.functions.count) }
                metrics.indexingNS += elapsed(start)
                for slot in cursor..<end {
                    let decl = index.declarations[slot]
                    try Task.checkCancellation()
                    let first = encoder.codeOffset - offset
                    defer {
                        if partial {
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
                    let body: Body
                    if let values = index.values {
                        let checked = try ValueChecker(values, slot, compiler.configuration).check()
                        if compiler.configuration.optimize {
                            body = optimizer.optimize(checked, parameters: decl.signature.parameters.count,
                                                      slot: slot, target: target)
                        } else { body = checked }
                    } else {
                        body = try Checker(tree: tree, index: index, declaration: decl,
                                           configuration: compiler.configuration).check()
                    }
                    metrics.checkingAndIRNS += elapsed(start)
                    start = .now
                    try encoder.append(body, declaration: decl, file: tree.file)
                    metrics.encodingNS += elapsed(start)
                }
                if partial {
                    start = .now
                    encoded[name] = CachedFile(code: encoder.copyBodies(from: offset),
                                               source: tree.file.source, entries: entries)
                    metrics.encodingNS += elapsed(start)
                }
            }
            cursor = end
        }
        start = .now
        let bytes = try encoder.finish()
        metrics.encodingNS += elapsed(start)
        let artifact = Artifact(bytes: bytes, metrics: metrics)
        if reusable && valueModule { aggregateArtifact = artifact }
        return artifact
    }
}

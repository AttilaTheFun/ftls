import FTLSCore

/// Submit contiguous ranges and collect their results in source order.
/// Workers own their buffers. Diagnostics are ordered by source position,
/// independent of scheduling, even if two files fail concurrently.
private func batches<T: Sendable>(count: Int, jobs: Int,
                                  _ work: @escaping @Sendable (Range<Int>) throws -> T) async throws -> [T] {
    let size = max(1, (count + jobs - 1) / jobs)
    let results = await withTaskGroup(of: (Int, Result<T, any Error>).self) { group in
        var output: [(Int, Result<T, any Error>)] = []
        for start in stride(from: 0, to: count, by: size) {
            group.addTask {
                (start, Result { try work(start..<min(start + size, count)) })
            }
        }
        for await result in group { output.append(result) }
        return output
    }
    try Task.checkCancellation()
    return try results.sorted { $0.0 < $1.0 }.map { try $0.1.get() }
}

private struct Chunk: Sendable {
    let code: EncodedFile
    let checking: Int
    let encoding: Int
}

extension Compiler {
    /// Parallel one-shot compilation. Parsed trees and the immutable index
    /// are shared. Numeric bodies have no dependencies beyond the index.
    /// Value lowering retains its deterministic source-order inline policy.
    public func compileConcurrently(sources: [SourceFile], to target: Target = .wasm,
                                    parallelism: Int = 4) async throws -> Artifact {
        let jobs = min(64, max(1, parallelism))
        guard jobs > 1, !sources.isEmpty else { return try compile(sources: sources, to: target) }
        var names = Set<String>()
        for file in sources where !names.insert(file.name).inserted {
            throw file.error(0, "duplicate source file name")
        }
        var metrics = Metrics()
        var start = ContinuousClock.now
        let files = try await batches(count: sources.count, jobs: jobs) { range in
            try sources[range].map { file in
                try Task.checkCancellation()
                return try parser.parse(file)
            }
        }
        let trees = files.flatMap { $0 }
        metrics.parsingNS = elapsed(start)
        metrics.filesParsed = trees.count
        start = .now
        let index = try Index(trees, target: target, module: module,
                              checking: configuration.typeChecking)
        let count = index.declarations.count
        metrics.functions = count
        metrics.indexingNS = elapsed(start)
        try validate(trees, index, &metrics)
        guard index.values == nil, count > 1 else {
            var session = makeSession()
            return try session.assemble(trees, index, metrics)
        }
        start = .now
        let chunks = try await batches(count: count, jobs: jobs) { range -> Chunk in
            var encoder = ModuleEncoder(index, wasmFuel: configuration.wasmFuel, chunkSize: range.count)
            var first = 0, checking = 0, encoding = 0
            for tree in trees {
                let end = first + tree.functions.count
                for slot in (first..<end).clamped(to: range) {
                    try Task.checkCancellation()
                    let decl = index.declarations[slot]
                    let check = ContinuousClock.now
                    let body = try Checker(tree: tree, index: index, declaration: decl,
                                           configuration: configuration).check()
                    checking += elapsed(check)
                    let encode = ContinuousClock.now
                    try encoder.append(body, declaration: decl, file: tree.file)
                    encoding += elapsed(encode)
                }
                if end >= range.upperBound { break }
                first = end
            }
            return Chunk(code: encoder.finishChunk(), checking: checking, encoding: encoding)
        }
        metrics.parallelBodyWallNS = elapsed(start)
        start = .now
        var output = ModuleEncoder(index, wasmFuel: configuration.wasmFuel)
        for chunk in chunks {
            output.reuse(chunk.code)
            metrics.checkingAndIRNS += chunk.checking
            metrics.encodingNS += chunk.encoding
        }
        let bytes = try output.finish()
        metrics.encodingNS += elapsed(start)
        return Artifact(bytes: bytes, metrics: metrics)
    }
}

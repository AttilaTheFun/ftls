import FTLSCore

/// In-process, read-only validation. Plugins are explicitly registered by
/// the host and must be deterministic for the given sources and target.
/// Throw a CompilerDiagnostic to stop compilation before code generation.
public protocol CompilerPlugin: Sendable {
    func validate(_ context: PluginContext) throws -> Int
}

public struct PluginContext: Sendable {
    public let trees: [FileTree]
    public let configuration: Configuration
    public var target: Target { index.target }
    let index: Index
}

extension Compiler {
    func validate(_ trees: [FileTree], _ index: Index, _ metrics: inout Metrics) throws {
        guard !plugins.isEmpty || configuration.wasmFloatBatch != nil else { return }
        let start = ContinuousClock.now
        let context = PluginContext(trees: trees, configuration: configuration, index: index)
        if let entry = configuration.wasmFloatBatch {
            metrics.pluginChecks += try entry.validateBatch(context)
        }
        for plugin in plugins {
            try Task.checkCancellation()
            metrics.pluginChecks += try plugin.validate(context)
        }
        metrics.pluginNS = elapsed(start)
    }
}

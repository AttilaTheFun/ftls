import FTLSCore

extension WasmPackageSession {
    /// SHA-256 of the compiler build and of the runtime with its SDK.
    /// The host supplies both from trusted build inputs.
    public struct ToolchainDigests: Sendable, Equatable {
        let sdk = WasmPackageSession.sdkIdentity
        let compiler: [UInt8]
        let runtime: [UInt8]

        public init(compiler: [UInt8], runtime: [UInt8]) throws {
            guard compiler.count == 32, runtime.count == 32 else {
                throw SourceFile(name: "<toolchain>", source: "").error(0, "expected two 32-byte toolchain digests")
            }
            self.compiler = compiler
            self.runtime = runtime
        }
    }

    /// An opaque, immutable view of a successful build's library objects.
    /// It retains source bytes. Discard it when the project or grant closes.
    /// Only the host can offer it to a new, independently checked selection.
    public struct DependencyCache: Sendable {
        let package: String
        let toolchain: ToolchainDigests
        let flags: Configuration
        var entries: [String: Entry] = [:]

        func matches(_ name: String, _ digests: ToolchainDigests, _ configuration: Configuration) -> Bool {
            // Batch adapters are rejected by the session initializer.
            package.utf8.elementsEqual(name.utf8) && toolchain == digests &&
                flags.typeChecking == configuration.typeChecking && flags.optimize == configuration.optimize &&
                flags.inferenceLimit == configuration.inferenceLimit && flags.wasmFuel == configuration.wasmFuel &&
                flags.wasmFuelPerCall == configuration.wasmFuelPerCall
        }

        struct Entry: Sendable {
            let edges: [String]
            let files: [SourceFile]
            let resources: [BundledResource]
            let environment: WasmEnvironment
            let object: WasmObject

            func matches(_ dependencies: [String], _ sources: [SourceFile], _ input: WasmEnvironment,
                         _ copies: [BundledResource]) -> Bool {
                // Selection only accepts ASCII module names. Check the direct
                // edges in order, as well as imports, signatures and link slots.
                guard edges == dependencies, environment == input, files.count == sources.count,
                      resources == copies else { return false }
                // Swift String equality is too permissive here. Even two
                // canonically equivalent strings can have different bytes.
                return zip(files, sources).allSatisfy { first, second in
                    first.name.utf8.elementsEqual(second.name.utf8) &&
                        first.source.utf8.elementsEqual(second.source.utf8)
                }
            }
        }
    }
}

extension WasmPackageSession.Selection {
    /// Opt in to retaining library objects. A cache is considered only
    /// on the first compile. The ordinary session handles later edits.
    public func makeSession(sources: [SourceFile], matching expected: Self? = nil,
                            configuration: Configuration = .init(),
                            toolchain: WasmPackageSession.ToolchainDigests,
                            reusing cache: WasmPackageSession.DependencyCache? = nil) throws -> WasmPackageSession {
        try makeSession(sources: sources, resources: [], matching: expected, configuration: configuration,
                        toolchain: toolchain, reusing: cache)
    }

    public func makeSession(sources: [SourceFile], resources: [WasmPackageSession.ResourceInput],
                            matching expected: Self? = nil, configuration: Configuration = .init(),
                            toolchain: WasmPackageSession.ToolchainDigests,
                            reusing cache: WasmPackageSession.DependencyCache? = nil) throws -> WasmPackageSession {
        var session = try makeSession(sources: sources, resources: resources,
                                      matching: expected, configuration: configuration)
        session.offer(cache, for: toolchain)
        return session
    }
}

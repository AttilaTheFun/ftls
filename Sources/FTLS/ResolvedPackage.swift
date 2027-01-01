import FTLSCore

extension WasmPackageSession {
    /// The host resolves dependencies and computes both digests. A revision
    /// or a digest alone never supplies permission to read a file.
    public struct SourcePackage: Sendable {
        public let identity: String
        public let revision: String
        public let inputDigest: [UInt8]
        public let manifest: SourceFile
        public let manifestDigest: [UInt8]
        public let paths: [String]

        public init(identity: String, revision: String, inputDigest: [UInt8],
                    manifest: SourceFile, manifestDigest: [UInt8], paths: [String]) throws {
            guard (1...128).contains(identity.utf8.count), identity == identity.lowercased(),
                  identity.first != ".", identity.last != ".",
                  identity.utf8.allSatisfy({ isNameByte($0) || $0 == 45 || $0 == 46 }),
                  (1...256).contains(revision.utf8.count),
                  revision.utf8.allSatisfy({ (33...126).contains($0) }),
                  inputDigest.count == 32, manifestDigest.count == 32 else {
                throw Selection.invalid("expected canonical package identity, revision and two 32-byte digests")
            }
            guard manifest.source.utf8.count <= 65_536, manifest.name.utf8.count <= 1024,
                  (1...64).contains(paths.count), paths.allSatisfy({ $0.utf8.count <= 1024 }) else {
                throw Selection.invalid("expected a manifest up to 64 KiB and 1 to 64 source paths")
            }
            self.identity = identity
            self.revision = revision
            self.inputDigest = inputDigest
            self.manifest = manifest
            self.manifestDigest = manifestDigest
            self.paths = paths
        }
    }

    /// A single resolved release. Product names map to the ordered module
    /// roots exposed by that product. Each module has an exact list of
    /// direct imports and package-relative Swift paths approved by the host.
    public struct LibraryGrant: Sendable {
        public let package: SourcePackage
        public let location: String
        public let version: String
        public let products: [String: [String]]
        public let targets: [Selection.Target]

        public init(package: SourcePackage, location: String, version: String,
                    products: [String: [String]], targets: [Selection.Target]) throws {
            guard ManifestReader.identity(of: location) == package.identity,
                  ManifestReader.Version(version) != nil else {
                throw Selection.invalid("expected an HTTPS location and stable version for '\(package.identity)'")
            }
            guard (1...32).contains(products.count), products.allSatisfy({ name, roots in
                (1...128).contains(name.utf8.count) && name.utf8.allSatisfy { isNameByte($0) || $0 == 45 } &&
                (1...8).contains(roots.count) &&
                roots.allSatisfy { $0.utf8.count <= 128 && isIdentifier($0) }
            }), (1...32).contains(targets.count), targets.allSatisfy({
                $0.name.utf8.count <= 128 && isIdentifier($0.name) &&
                $0.dependencies.count <= 8 && $0.dependencies.allSatisfy { $0.utf8.count <= 128 && isIdentifier($0) } &&
                (1...64).contains($0.paths.count) && $0.paths.allSatisfy { $0.utf8.count <= 1024 }
            }), Set(targets.map(\.name)).count == targets.count else {
                throw Selection.invalid("invalid product or target grant for '\(package.identity)'")
            }
            self.package = package
            self.location = location
            self.version = version
            self.products = products
            self.targets = targets
        }
    }

    /// A new selection is required after any change to a revision or input
    /// digest. The host checks the current revision and exact bytes before
    /// delivery and again before activating a successful build.
    public struct ResolvedSelection: Sendable {
        public struct Module: Sendable, Equatable {
            public let package: String
            public let target: Selection.Target
        }

        public struct Delivery: Sendable {
            public let package: String
            public let revision: String
            public let inputDigest: [UInt8]
            public let sources: [SourceFile]

            public init(package: String, revision: String, inputDigest: [UInt8], sources: [SourceFile]) {
                self.package = package
                self.revision = revision
                self.inputDigest = inputDigest
                self.sources = sources
            }
        }

        public let product: Product
        public let modules: [Module]
        private let scoped: Selection
        private let origins: [String: PackageOrigin]

        public init(root: SourcePackage, product: String, libraries: [LibraryGrant]) throws {
            var graph = try SourceGraph(root: root, libraries: libraries)
            let selected = try graph.select(product)
            self.product = selected
            modules = graph.modules
            origins = graph.origins
            // Keep the host grant package-relative. Internally each package
            // owns a virtual directory, even if two inputs have the same path.
            scoped = try Selection(product: selected, targets: modules.map { module in
                let target = module.target
                return .init(name: target.name, dependencies: target.dependencies,
                             paths: target.paths.map { module.package + "/" + $0 })
            })
        }

        public func compile(_ deliveries: [Delivery], configuration: Configuration = .init(),
                            toolchain: ToolchainDigests, reusing cache: DependencyCache? = nil) throws -> Build {
            try Task.checkCancellation()
            guard deliveries.count == origins.count else { throw Selection.invalid("expected one delivery per package") }
            var pending = origins
            var sources = [SourceFile]()
            for delivery in deliveries {
                guard delivery.package.utf8.count <= 128, delivery.revision.utf8.count <= 256,
                      let binding = pending.removeValue(forKey: delivery.package),
                      binding.identity.utf8.elementsEqual(delivery.package.utf8),
                      binding.revision.utf8.elementsEqual(delivery.revision.utf8),
                      delivery.inputDigest.count == 32, binding.inputDigest == delivery.inputDigest else {
                    throw Selection.invalid("unexpected package or stale input revision or digest")
                }
                guard delivery.sources.count <= 64 - sources.count else {
                    throw Selection.invalid("expected at most 64 selected files")
                }
                for file in delivery.sources {
                    guard file.name.utf8.count <= 1024 else { throw Selection.invalid("oversized package path") }
                    sources.append(SourceFile(name: binding.identity + "/" + file.name, source: file.source))
                }
            }
            var session = try scoped.makeSession(sources: sources, configuration: configuration,
                                                 toolchain: toolchain, reusing: cache)
            for module in modules { session.origins[module.target.name] = origins[module.package] }
            return try session.compile()
        }
    }
}

/// Per-module provenance augments exact source comparisons and the existing
/// compiler, runtime, SDK and option keys. Only Swift 6 is accepted for now.
struct PackageOrigin: Equatable, Sendable {
    let identity: String
    let revision: String
    let inputDigest: [UInt8]
    let manifestDigest: [UInt8]
    let manifest: String
    let location: String?
    let version: String?
    let products: [String: [String]]
    let languageMode = 6
}

import FTLSCore

extension WasmPackageSession {
    /// A single local product already selected by a host. This API never
    /// opens files, parses a manifest or decides which files a host may read.
    public struct Selection: Sendable, Equatable {
        /// Paths are project relative. Edges are direct dependencies in
        /// declaration order, even when a module is also reachable indirectly.
        public struct Target: Sendable, Equatable {
            public let name: String
            public let dependencies: [String]
            public let paths: [String]

            public init(name: String, dependencies: [String] = [], paths: [String]) {
                self.name = name
                self.dependencies = dependencies
                self.paths = paths
            }

            public static func == (lhs: Self, rhs: Self) -> Bool {
                lhs.name.utf8.elementsEqual(rhs.name.utf8)
                    && lhs.dependencies.elementsEqual(rhs.dependencies) { $0.utf8.elementsEqual($1.utf8) }
                    && lhs.paths.elementsEqual(rhs.paths) { $0.utf8.elementsEqual($1.utf8) }
            }
        }

        public let product: Product
        public let targets: [Target]
        /// Only the selected targets' copies, sorted by target and bundle path.
        public let resources: [Copy]

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.product.package.utf8.elementsEqual(rhs.product.package.utf8)
                && lhs.product.name.utf8.elementsEqual(rhs.product.name.utf8)
                && lhs.product.roots == rhs.product.roots && lhs.product.kind == rhs.product.kind
                && lhs.targets == rhs.targets
                && lhs.resources == rhs.resources
        }

        public init(product: Product, targets: [Target]) throws {
            try self.init(product: product, targets: targets, resources: [])
        }

        init(product: Product, targets: [Target], resources: [Copy]) throws {
            for label in [product.package, product.name] {
                guard (1...256).contains(label.utf8.count), label != ".", label != "..",
                      label.utf8.allSatisfy({ $0 >= 32 && $0 != 127 && $0 != 47 && $0 != 92 && $0 != 58 })
                else { throw Self.invalid("expected a package identity and a product name") }
            }
            let checked = try Self.checkedTargets(targets, roots: product.roots)
            if product.kind == .snapshotView,
               let conflict = checked.first(where: { ["SwiftUI", "Isomer"].contains($0.name) }) {
                throw Self.invalid("conflicting snapshot SDK module '\(conflict.name)'")
            }
            self.product = product
            self.targets = checked
            self.resources = resources
        }

        /// Compare selections before requesting contents, even for a product
        /// kind the compiler cannot yet run. Require dependency-first order,
        /// a single root and exactly its closure. Only paths are sorted.
        public static func checkedTargets(_ targets: [Target], root: String) throws -> [Target] {
            try checkedTargets(targets, roots: [root])
        }

        /// Validate just the union of the requested closures. A root may
        /// precede another in dependency order even when listed after it.
        public static func checkedTargets(_ targets: [Target], roots: [String]) throws -> [Target] {
            guard (1...targetLimit).contains(targets.count), (1...targets.count).contains(roots.count),
                  roots.allSatisfy({ $0.utf8.count <= 128 && isIdentifier($0) }),
                  Set(roots).count == roots.count else {
                throw invalid("expected 1 to \(targetLimit) selected targets and distinct product roots")
            }
            var checked = [Target]()
            var seen = [String: [String]]()
            var names = Set<String>()
            var inventory = Paths()
            var remaining = 64
            for target in targets {
                let name = target.name
                guard name.utf8.count <= 128, isIdentifier(name), !["_", "Swift", "Builtin"].contains(name),
                      names.insert(name.lowercased()).inserted else {
                    throw invalid("invalid or duplicate selected module")
                }
                if let conflict = WasmPackageSession.sdkConflict(name) { throw invalid(conflict) }
                var imports = Set<String>()
                guard target.dependencies.count < targets.count,
                      target.dependencies.allSatisfy({
                          $0.utf8.count <= 128 && isIdentifier($0) && seen[$0] != nil && imports.insert($0).inserted
                      }) else {
                    throw invalid("expected distinct, already selected dependencies of '\(name)'")
                }
                seen[name] = target.dependencies
                guard !target.paths.isEmpty, target.paths.count <= remaining else {
                    throw invalid("expected at least one file per target and at most 64 files")
                }
                remaining -= target.paths.count
                var basenames = Set<String>()
                for path in target.paths {
                    let forms = try inventory.register(path)
                    guard basenames.isDisjoint(with: forms) else {
                        throw invalid("duplicate Swift filename in '\(name)'")
                    }
                    basenames.formUnion(forms)
                }
                checked.append(Target(name: name, dependencies: target.dependencies,
                                      paths: target.paths.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }))
            }

            var visited = Set<String>()
            var order = [String]()
            func visit(_ name: String) {
                guard visited.insert(name).inserted else { return }
                for dependency in seen[name] ?? [] { visit(dependency) }
                order.append(name)
            }
            for name in roots { visit(name) }
            guard order == checked.map(\.name) else {
                throw invalid("selected targets do not match the product's dependency order")
            }
            return checked
        }

        /// Bind each selected path once in arbitrary delivery order. For a
        /// second resolver, pass its independently calculated description.
        /// A new selection is required to add, remove or move a file.
        public func makeSession(sources: [SourceFile], matching expected: Self? = nil,
                                configuration: Configuration = .init()) throws -> WasmPackageSession {
            try makeSession(sources: sources, resources: [], matching: expected, configuration: configuration)
        }

        /// The host checks the snapshot identity before loading and before
        /// publishing. A resource edit requires binding a new session.
        public func makeSession(sources: [SourceFile], resources: [ResourceInput], matching expected: Self? = nil,
                                configuration: Configuration = .init()) throws -> WasmPackageSession {
            if let expected, expected != self {
                throw Self.invalid("package selections disagree")
            }
            let bundled = try bind(resources)
            let paths = targets.flatMap(\.paths)
            guard sources.count == paths.count else {
                throw Self.invalid("expected exactly \(paths.count) selected Swift files")
            }
            var remaining = Self.byteLimit
            var inputs = [String: SourceFile]()
            for file in sources {
                guard file.name.utf8.count <= 1024,
                      inputs.updateValue(file, forKey: file.name) == nil else {
                    throw Self.invalid("duplicate or oversized source path")
                }
                let count = file.source.utf8.count
                guard count <= remaining else { throw Self.invalid("selected sources exceed 128 KiB") }
                remaining -= count
            }
            let units = try targets.map { target in
                let files = try target.paths.map { path in
                    guard let file = inputs[path], file.name.utf8.elementsEqual(path.utf8) else {
                        throw Self.invalid("expected exact path '\(path)' in '\(target.name)'")
                    }
                    return file
                }
                return WasmPackageSession.Target(target.name, dependencies: target.dependencies, sources: files)
            }
            var session = try WasmPackageSession(product: product, targets: units, configuration: configuration)
            session.selectedSizes = inputs.mapValues { $0.source.utf8.count }
            session.resources = bundled
            return session
        }

        static let targetLimit = 8
        static let byteLimit = 128 * 1024

        static func invalid(_ message: String) -> CompilerDiagnostic {
            SourceFile(name: "<selection>", source: "").error(0, message)
        }

        // Compare each spelling, including shared parent directories. A
        // Swift dictionary alone merges canonically equivalent Unicode keys.
        struct Paths {
            struct Component: Hashable {
                let parent: Int
                let spelling: String
            }
            var names: [Component: (index: Int, original: String, file: Bool)] = [:]

            mutating func register(_ path: String, resource: Bool = false) throws -> Set<String> {
                guard path.utf8.count <= 1024, resource || path.hasSuffix(".swift"),
                      path.utf8.allSatisfy({ $0 >= 32 && $0 != 127 && $0 != 92 && $0 != 58 && $0 != 37 })
                else { throw invalid(resource ? "invalid resource path" : "expected a project-relative Swift source path") }
                // Split bytes, so a combining character cannot hide a slash.
                let pieces = path.utf8.split(separator: 47, omittingEmptySubsequences: false)
                guard pieces.count <= 32 else { throw invalid("too many path components") }
                var parent = 0
                var basename = Set<String>()
                for (i, bytes) in pieces.enumerated() {
                    guard !bytes.isEmpty, bytes.first != 46, bytes.last != 32,
                          bytes.last != 46, bytes.count <= 255 else {
                        throw invalid(resource ? "invalid resource path component" : "invalid or empty Swift path component")
                    }
                    let name = String(decoding: bytes, as: UTF8.self)
                    // Check canonical equality before changing case too.
                    // Uppercasing U+0345 can change combining mark order.
                    let upper = name.uppercased()
                    let forms: Set = [name, name.lowercased(), upper, upper.lowercased()]
                    if resource && forms.contains(where: { $0.hasSuffix(".swift") || $0.hasSuffix(".lproj") }) {
                        throw invalid("Swift and localized resources are unsupported")
                    }
                    guard !forms.contains("package.swift") else {
                        throw invalid("a package manifest cannot be a source")
                    }
                    let file = i + 1 == pieces.count
                    let keys = forms.map { Component(parent: parent, spelling: $0) }
                    if let existing = keys.compactMap({ names[$0] }).first {
                        guard !existing.file, !file, existing.original.utf8.elementsEqual(bytes) else {
                            throw invalid(resource ? "duplicate or aliased resource path '\(path)'"
                                                   : "duplicate or aliased Swift path '\(path)'")
                        }
                        parent = existing.index
                    } else {
                        parent = names.count + 1
                        for key in keys { names[key] = (parent, name, file) }
                    }
                    if file { basename = forms }
                }
                return basename
            }
        }
    }
}

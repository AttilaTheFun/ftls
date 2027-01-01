import FTLSCore

/// Resolve metadata without requesting source bytes. Each package is
/// parsed independently. Only a product edge crosses a package boundary.
struct SourceGraph {
    typealias Package = WasmPackageSession
    typealias Target = Package.Selection.Target
    typealias Item = Package.Manifest.Item
    typealias Selection = Package.Selection

    private struct Parsed {
        let input: Package.SourcePackage
        let grant: Package.LibraryGrant?
        let requirements: [String: ManifestReader.PackageRequirement]
        let edges: [String: [ManifestReader.Edge]]
        let products: [Item]
        let unassigned: [String]
        let platforms: [Package.Manifest.Platform]
        let withheld: [Package.Manifest.Withheld]

        init(_ input: Package.SourcePackage, grant: Package.LibraryGrant?) throws {
            var reader = ManifestReader(file: input.manifest, bytes: Array(input.manifest.source.utf8),
                                        withheld: input.withheldPaths, resources: nil, resolvePackages: true)
            let (_, platforms, products, unassigned, _) = try reader.read(paths: input.paths + input.withheldPaths)
            self.unassigned = unassigned
            self.platforms = platforms
            self.input = input
            self.grant = grant
            self.products = products
            withheld = reader.withheldProducts
            requirements = reader.requirements
            edges = reader.edges
        }

        func product(_ name: String, kind: Package.Product.Kind = .library) throws -> Item {
            guard let item = products.first(where: { $0.name.utf8.elementsEqual(name.utf8) }),
                  (item.kind == .library) == (kind == .library) else {
                if let failure = withheld.first(where: { $0.name.utf8.elementsEqual(name.utf8) }) {
                    throw failure.diagnostic
                }
                throw input.manifest.error(0, "no matching product '\(name)' in '\(input.identity)' for this output kind")
            }
            if let grant, grant.products[name] != item.roots {
                throw input.manifest.error(0, "no matching product grant for '\(input.identity).\(name)'")
            }
            return item
        }
    }

    private let root: Parsed
    var unassignedPaths: [String] { root.unassigned }
    var platforms: [Package.Manifest.Platform] { root.platforms }
    private var packages: [String: Parsed] = [:]
    private var owners: [String: String] = [:]
    private var active = Set<String>()
    private(set) var modules = [Package.ResolvedSelection.Module]()
    private(set) var origins = [String: PackageOrigin]()

    init(root input: Package.SourcePackage, libraries: [Package.LibraryGrant]) throws {
        guard libraries.count <= 3 else { throw Selection.invalid("expected at most four packages including the root") }
        var budget = 512 * 1024
        func charge(_ text: String) throws {
            guard text.utf8.count <= budget else { throw Selection.invalid("package metadata exceeds 512 KiB") }
            budget -= text.utf8.count
        }
        for record in [input] + libraries.map(\.package) {
            try charge(record.manifest.source)
            try charge(record.manifest.name)
            try charge(record.identity)
            try charge(record.revision)
            budget -= record.inputDigest.count + record.manifestDigest.count
            for path in record.paths { try charge(path) }
            for path in record.withheldPaths { try charge(path) }
        }
        for grant in libraries {
            try charge(grant.location)
            try charge(grant.version)
            for (name, roots) in grant.products {
                try charge(name)
                for root in roots { try charge(root) }
            }
            for target in grant.targets {
                try charge(target.name)
                for path in target.paths { try charge(path) }
                for name in target.dependencies { try charge(name) }
            }
        }
        root = try Parsed(input, grant: nil)
        packages[input.identity] = root
        for grant in libraries {
            let id = grant.package.identity
            guard packages[id] == nil else { throw Selection.invalid("duplicate package '\(id)'") }
            packages[id] = try Parsed(grant.package, grant: grant)
        }
        try checkVersions()
    }

    private func checkVersions() throws {
        var locations = [String: String]()
        let ids = packages.keys.sorted()
        // At most four known packages. Validate even unused edges between
        // these packages without requiring grants for unselected packages.
        var active = Set<String>(), checked = Set<String>()
        func visit(_ id: String) throws {
            guard !checked.contains(id), let package = packages[id] else { return }
            guard active.insert(id).inserted else { throw Selection.invalid("cyclic package dependency on '\(id)'") }
            for next in package.requirements.keys.sorted() { try visit(next) }
            active.remove(id)
            checked.insert(id)
        }
        for id in ids {
            try visit(id)
            guard let package = packages[id] else { continue }
            for edge in package.requirements.values.sorted(by: { $0.offset < $1.offset }) {
                if let prior = locations.updateValue(edge.location, forKey: edge.identity), prior != edge.location {
                    throw package.input.manifest.error(edge.offset, "conflicting locations for '\(edge.identity)'")
                }
            }
        }
        for id in ids {
            guard let grant = packages[id]?.grant, let release = ManifestReader.Version(grant.version) else { continue }
            let requests = ids.compactMap { caller in
                packages[caller]?.requirements[id].map { (caller, $0) }
            }
            guard requests.allSatisfy({ $0.1.location == grant.location }) else {
                throw Selection.invalid("resolved location differs from the declaration of '\(id)'")
            }
            if requests.contains(where: { !$0.1.accepts(release) }) {
                let reasons = requests.map { "\($0.0) requires \(id) \($0.1.constraint)" }
                throw Selection.invalid(reasons.joined(separator: ". ") + ". The selected version is \(release)")
            }
        }
    }

    mutating func select(_ name: String, kind: Package.Product.Kind) throws -> Package.Product {
        guard (1...128).contains(name.utf8.count) else { throw Selection.invalid("invalid root product") }
        let item = try root.product(name, kind: kind)
        try visit(item, in: root)
        guard origins.count == packages.count else { throw Selection.invalid("unused package grant") }
        if kind == .library {
            return try Package.Product(package: root.input.identity, name: name, libraryTargets: item.roots)
        }
        guard item.roots.count == 1, let entry = item.roots.first else {
            throw Selection.invalid("expected one executable target for '\(name)'")
        }
        return Package.Product(package: root.input.identity, name: name, target: entry, kind: kind)
    }

    private mutating func visit(_ item: Item, in package: Parsed) throws {
        let input = package.input
        let id = input.identity
        let grant = package.grant
        origins[id] = PackageOrigin(identity: id, revision: input.revision, inputDigest: input.inputDigest,
                                    manifestDigest: input.manifestDigest, manifest: input.manifest.source,
                                    location: grant?.location, version: grant?.version,
                                    products: grant?.products ?? [item.name: item.roots])
        for module in item.roots {
            try visit(module, in: package, product: item)
        }
    }

    private mutating func visit(_ name: String, in package: Parsed, product: Item) throws {
        try Task.checkCancellation()
        let id = package.input.identity
        guard let target = product.targets.first(where: { $0.name == name }) else {
            throw Selection.invalid("missing local target '\(id).\(name)'")
        }
        if let prior = owners[name] {
            guard prior == id else { throw Selection.invalid("module '\(name)' occurs in '\(prior)' and '\(id)'") }
            return
        }
        guard active.insert(name).inserted else { throw Selection.invalid("repeated active module '\(name)'") }
        guard active.count + modules.count <= Package.Selection.targetLimit else {
            throw Selection.invalid("more than eight modules needed at '\(id).\(name)'")
        }
        var imports = [String]()
        for edge in package.edges[name] ?? [] {
            switch edge {
            case .local(let dependency):
                try visit(dependency, in: package, product: product)
                imports.append(dependency)
            case .product(let library, let owner):
                guard let child = packages[owner], child.grant != nil else {
                    throw Selection.invalid("'\(id).\(name)' needs a host grant for '\(owner).\(library)'")
                }
                let exposed = try child.product(library)
                try visit(exposed, in: child)
                imports.append(contentsOf: exposed.roots)
            }
        }
        let resolved = Target(name: name, dependencies: imports, paths: target.paths)
        if let grant = package.grant, !grant.targets.contains(resolved) {
            throw Selection.invalid("module grant differs for '\(id).\(name)'")
        }
        modules.append(.init(package: id, target: resolved))
        owners[name] = id
        active.remove(name)
    }
}

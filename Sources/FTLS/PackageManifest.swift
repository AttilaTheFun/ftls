import FTLSCore

extension WasmPackageSession {
    /// An in-memory description of a literal, local Package.swift. The host
    /// supplies the complete project inventory of Swift sources, excluding Package.swift.
    /// No manifest execution, file access or package discovery.
    public struct Manifest: Sendable {
        /// Deployment metadata for native builds. These do not affect
        /// Wasm target selection, availability or code generation.
        public struct Platform: Equatable, Sendable {
            public enum Name: String, Sendable { case macOS = "macos", iOS = "ios" }
            public let name: Name
            public let major: Int
            public var version: String { "\(major).0" }
        }

        public struct Item: Sendable {
            public enum Kind: Sendable { case library, executable }

            public let name: String
            public let kind: Kind
            /// The target list on the product, in its original order.
            public let roots: [String]
            /// Exactly the selected closure in dependency-first order.
            public let targets: [Selection.Target]
            public let resources: [Copy]
        }

        /// Metadata only. A withheld declaration never grants source or resource reads.
        public struct Withheld: Sendable {
            public let name: String
            public let diagnostic: CompilerDiagnostic
        }

        public let name: String
        /// Selectable products in declaration order.
        public let products: [Item]
        public let withheldTargets: [Withheld]
        public let withheldProducts: [Withheld]
        private let testNames: Set<String>
        public let platforms: [Platform]
        /// All Swift files outside every declared target, including exclusions.
        /// Sorted for display. A host never grants their contents to a product.
        public let unassignedPaths: [String]
        /// Non-Swift names outside every copy rule, in UTF-8 order.
        /// Never read these files on behalf of a product.
        public let unclaimedPaths: [String]

        public init(_ source: SourceFile, paths: [String]) throws {
            try self.init(source, paths: paths, withheldPaths: [], inventory: nil)
        }

        /// Supply verified file names from one immutable project snapshot.
        /// The host checks file kinds and symlinks. Only a root Editor.swift
        /// can be withheld and it must be excluded by any enclosing target.
        public init(_ source: SourceFile, paths: [String], withheldPaths: [String] = [],
                    resourcePaths: [String]) throws {
            try self.init(source, paths: paths, withheldPaths: withheldPaths, inventory: resourcePaths)
        }

        private init(_ source: SourceFile, paths: [String], withheldPaths: [String], inventory: [String]?) throws {
            guard source.source.utf8.count <= 65_536 else {
                throw source.error(65_536, "manifest exceeds 64 KiB")
            }
            guard withheldPaths.isEmpty || withheldPaths == ["Editor.swift"] else {
                throw source.error(0, "only Editor.swift may be withheld")
            }
            guard !paths.isEmpty, paths.count <= 64 - withheldPaths.count else {
                throw source.error(0, "expected 1 to 64 source paths")
            }
            if let inventory, inventory.count > 1024 {
                throw source.error(0, CopyInventory.excess(inventory))
            }
            var reader = ManifestReader(file: source, bytes: Array(source.source.utf8),
                                        withheld: withheldPaths, resources: inventory)
            let (name, platforms, items, unassigned, unclaimed) = try reader.read(paths: paths + withheldPaths)
            unassignedPaths = unassigned
            unclaimedPaths = unclaimed
            self.name = name
            self.platforms = platforms
            products = items
            withheldTargets = reader.withheldTargets
            withheldProducts = reader.withheldProducts
            testNames = reader.testNames
        }

        /// Supply the host's package identity separately from the display
        /// name. Choose a command or SwiftUI preview for an executable.
        /// Its source and entry point are still checked by the compiler.
        public func selection(package: String, product: String, kind: Product.Kind) throws -> Selection {
            if let withheld = withheldProducts.first(where: { $0.name.utf8.elementsEqual(product.utf8) }) {
                throw withheld.diagnostic
            }
            if testNames.contains(product), !products.contains(where: { $0.name == product }) {
                throw SourceFile(name: "Package.swift", source: "").error(
                    0, "'\(product)' is a test target. FTLS cannot run tests yet")
            }
            guard let item = products.first(where: { $0.name.utf8.elementsEqual(product.utf8) }),
                  let first = item.roots.first,
                  (item.kind == .library) == (kind == .library) else {
                throw SourceFile(name: "Package.swift", source: "").error(0, "no matching product for this output kind")
            }
            let selected = kind == .library
                ? try Product(package: package, name: item.name, libraryTargets: item.roots)
                : Product(package: package, name: item.name, target: first, kind: kind)
            return try Selection(product: selected, targets: item.targets, resources: item.resources)
        }
    }
}

// A fixed-depth grammar for literal names, paths and declarations.
// There is no general expression or recovery path.
struct ManifestReader {
    // A package can offer many independent products. Each selection
    // still fits the same bounded graph on both sides of the Worker.
    static let declarationLimit = 32
    typealias Selection = WasmPackageSession.Selection
    typealias Item = WasmPackageSession.Manifest.Item
    typealias Withheld = WasmPackageSession.Manifest.Withheld
    typealias Platform = WasmPackageSession.Manifest.Platform
    enum Role { case library, executable, test }
    struct Module {
        let offset: Int
        let name: String
        let role: Role
        var dependencies = [String]()
        var path: String
        var exclude = [String]()
        var sources: [String]?
        var paths = [String]()
        var copyRoots = [String]()
        var copies = [WasmPackageSession.Copy]()
    }
    struct Export {
        let offset: Int
        let name: String
        let kind: Item.Kind
        let roots: [String]
    }

    let file: SourceFile
    let bytes: [UInt8]
    let withheld: [String]
    let resources: [String]?
    // Only the host-resolved API consumes external edges. A local
    // selection must never silently drop an external dependency.
    var resolvePackages = false
    var requirements = [String: PackageRequirement]()
    var edges = [String: [Edge]]()
    private(set) var testNames = Set<String>()
    private(set) var withheldTargets = [Withheld]()
    private(set) var withheldProducts = [Withheld]()
    var cursor = 0

    mutating func read(paths: [String]) throws -> (String, [Platform], [Item], [String], [String]) {
        guard let lineEnd = bytes.firstIndex(of: 10),
              bytes[..<lineEnd].dropLast(lineEnd > 0 && bytes[lineEnd - 1] == 13 ? 1 : 0)
                .elementsEqual("// swift-tools-version: 6.2".utf8) else {
            throw file.error(0, "expected a Swift tools version 6.2 header")
        }
        for (i, b) in bytes.enumerated() {
            if b == 13 && i + 1 < bytes.count && bytes[i + 1] == 10 { continue }
            guard b == 9 || b == 10 || (32...126).contains(b) else {
                throw file.error(i, "expected ASCII manifest text with LF or CRLF")
            }
        }
        cursor = lineEnd + 1
        try require("import")
        try require("PackageDescription")
        let end = cursor
        skip()
        guard bytes[end..<cursor].contains(10) else {
            throw file.error(cursor, "expected a new line after import PackageDescription")
        }
        try require("let")
        try require("package")
        let left = cursor
        try require("=")
        let spaced = left != cursor - 1
        let right = cursor
        skip()
        guard spaced == (right != cursor) else {
            throw file.error(right - 1, "expected consistent whitespace around '='")
        }
        try require("Package(")
        try label("name")
        let package = try literal()
        try require(",")
        var platforms = [Platform]()
        if take("platforms") {
            try require(":")
            var seen = Set<Platform.Name>()
            platforms = try list("platforms") { reader in
                let start = reader.cursor
                let value = try reader.platform()
                guard seen.insert(value.name).inserted else {
                    throw reader.file.error(start, "duplicate platform '\(value.name.rawValue)'")
                }
                return value
            }
            guard !platforms.isEmpty else { throw file.error(cursor - 1, "expected a nonempty platforms array") }
            try require(",")
        }
        try label("products")
        let exports = try list("products", limit: Self.declarationLimit) { try $0.export() }
        try require(",")
        if resolvePackages, take("dependencies") {
            try require(":")
            let packages = try list("packages", limit: 3) { try $0.packageRequirement() }
            for package in packages {
                guard requirements.updateValue(package, forKey: package.identity) == nil else {
                    throw file.error(package.offset, "duplicate package identity '\(package.identity)'")
                }
            }
            try require(",")
        }
        try label("targets")
        let modules = try list("targets", limit: Self.declarationLimit) { try $0.module() }
        if resolvePackages, take(",") {
            try label("swiftLanguageModes")
            try require("[")
            guard take(".v6") else { throw file.error(cursor, "expected Swift 6 language mode") }
            try require("]")
        }
        for module in modules where module.role == .test { testNames.insert(module.name) }
        try require(")")
        skip()
        guard cursor == bytes.count else { throw file.error(cursor, "unexpected text after Package declaration") }
        let (graph, unused, unclaimed) = try assigned(modules, paths)
        return (package, platforms, try resolve(modules, exports, graph), unused, unclaimed)
    }

    mutating func platform() throws -> Platform {
        let os: Platform.Name
        if take(".macOS(") { os = .macOS }
        else if take(".iOS(") { os = .iOS }
        else { throw file.error(cursor, "expected a literal macOS or iOS minimum") }
        // Integer version members available in PackageDescription 6.2.
        // macOS v16 and iOS v19 are unavailable aliases for v26.
        let versions = os == .macOS ? 11...15 : 8...18
        guard let major = (Array(versions) + [26]).first(where: { take(".v\($0)") }) else {
            throw file.error(cursor, "expected an integer platform version member supported by tools 6.2")
        }
        try require(")")
        return Platform(name: os, major: major)
    }

    mutating func skip() {
        while cursor < bytes.count {
            switch bytes[cursor] {
            case 9, 10, 13, 32: cursor += 1
            case 47 where bytes[cursor...].starts(with: [47, 47]):
                while cursor < bytes.count && bytes[cursor] != 10 { cursor += 1 }
            default: return
            }
        }
    }

    mutating func take(_ text: String) -> Bool {
        skip()
        let end = cursor + text.utf8.count
        guard bytes[cursor...].starts(with: text.utf8) else { return false }
        if let last = text.utf8.last, isNameByte(last), end < bytes.count, isNameByte(bytes[end]) { return false }
        cursor = end
        return true
    }

    mutating func require(_ text: String) throws {
        if take(text) { return }
        if bytes[cursor...].first == 35 {
            throw file.error(cursor, "unsupported directive in a literal Package declaration")
        }
        throw file.error(cursor, "expected '\(text)' in a literal Package declaration")
    }

    mutating func label(_ name: String) throws {
        skip()
        let token = bytes[cursor...].prefix(while: isNameByte)
        if !token.isEmpty && !token.elementsEqual(name.utf8) {
            let field = String(decoding: token.prefix(128), as: UTF8.self)
            throw file.error(cursor, "unsupported argument '\(field)' here, expected '\(name)'")
        }
        try require(name)
        try require(":")
    }

    mutating func literal() throws -> String {
        try require("\"")
        let start = cursor
        while cursor < bytes.count && (isNameByte(bytes[cursor]) || bytes[cursor] == 45) { cursor += 1 }
        guard cursor > start, cursor - start <= 128, cursor < bytes.count, bytes[cursor] == 34 else {
            throw file.error(cursor, "expected a literal name of 1 to 128 letters, digits, underscores or hyphens")
        }
        let value = String(decoding: bytes[start..<cursor], as: UTF8.self)
        cursor += 1
        return value
    }

    mutating func list<T>(_ what: String, limit: Int = 8, _ item: (inout Self) throws -> T) throws -> [T] {
        try require("[")
        var values = [T]()
        while !take("]") {
            guard values.count < limit else { throw file.error(cursor, "expected at most \(limit) \(what)") }
            values.append(try item(&self))
            if take("]") { break }
            try require(",")
        }
        return values
    }

    mutating func export() throws -> Export {
        let at = cursor
        let kind: Item.Kind
        if take(".library(") { kind = .library }
        else if take(".executable(") { kind = .executable }
        else { throw file.error(at, "expected a literal .library or .executable product") }
        try label("name")
        let name = try literal()
        try require(",")
        try label("targets")
        let roots = try list("product targets") { try $0.literal() }
        guard !roots.isEmpty, Set(roots).count == roots.count, kind == .library || roots.count == 1 else {
            throw file.error(at, "expected distinct library targets or a single executable target for '\(name)'")
        }
        try require(")")
        return Export(offset: at, name: name, kind: kind, roots: roots)
    }

    mutating func module() throws -> Module {
        let at = cursor
        let role: Role
        if take(".target(") { role = .library }
        else if take(".executableTarget(") { role = .executable }
        else if take(".testTarget(") { role = .test }
        else { throw file.error(at, "expected a local Swift target") }
        try label("name")
        let name = try literal()
        if resolvePackages {
            try WasmPackageSession.checkSourceModule(name, in: file, at: at)
        }
        let conventional = (role == .test ? "Tests/" : "Sources/") + name
        var module = Module(offset: at, name: name, role: role, path: conventional)
        do {
            try arguments(&module)
        } catch let error as CompilerDiagnostic {
            throw file.error(error.offset, "target '\(name)' at '\(module.path)', \(error.message)")
        }
        return module
    }

    private mutating func arguments(_ module: inout Module) throws {
        var position = 0
        while take(",") {
            skip()
            if position == 0, take("dependencies") {
                try require(":")
                if resolvePackages {
                    let dependencies = try list("dependencies") { try $0.edge() }
                    guard Set(dependencies).count == dependencies.count else {
                        throw file.error(module.offset, "duplicate dependency of '\(module.name)'")
                    }
                    edges[module.name] = dependencies
                    module.dependencies = dependencies.compactMap {
                        if case .local(let name) = $0 { return name }
                        return nil
                    }
                } else {
                    module.dependencies = try list("dependencies") { try $0.literal() }
                }
                position = 1
            } else if position <= 1, take("path") {
                try require(":")
                module.path = try path(directory: true)
                position = 2
            } else if position <= 2, take("exclude") {
                try require(":")
                module.exclude = try list("exclusions", limit: 64) { try $0.path() }
                position = 3
            } else if position <= 3, take("sources") {
                try require(":")
                let values = try list("sources", limit: 64) { try $0.path() }
                guard !values.isEmpty else {
                    throw file.error(cursor - 1, "expected a nonempty sources list")
                }
                module.sources = values
                position = 4
            } else if position <= 4, resources != nil, take("resources") {
                try require(":")
                module.copyRoots = try list("resource copies", limit: 128) { reader in
                    try reader.require(".copy(")
                    let root = try reader.path(copy: true)
                    try reader.require(")")
                    return root
                }
                guard !module.copyRoots.isEmpty else {
                    throw file.error(cursor - 1, "expected a nonempty array of resource copies")
                }
                position = 5
            } else {
                let token = bytes[cursor...].prefix(while: isNameByte)
                let label = String(decoding: token.prefix(128), as: UTF8.self)
                throw file.error(cursor, "unsupported or misplaced argument '\(label)'")
            }
        }
        try require(")")
    }

    // A dot may stand for the containing directory, never a component
    // in a longer path. No escaping, expansion or host path normalization.
    mutating func path(directory: Bool = false, copy: Bool = false) throws -> String {
        skip()
        let start = cursor
        guard take("\"") else { throw file.error(start, "expected a literal path") }
        let first = cursor
        while cursor < bytes.count, bytes[cursor] != 34, bytes[cursor] != 10 { cursor += 1 }
        let text = String(decoding: bytes[first..<cursor].prefix(1024), as: UTF8.self)
        guard cursor - first <= 1024, cursor < bytes.count, bytes[cursor] == 34 else {
            throw file.error(start, "unsupported path '\(text)'")
        }
        if copy {
            var check = Selection.Paths()
            do { _ = try check.register(text, resource: true) }
            catch { throw file.error(start, "unsupported copy path '\(text)'") }
        } else if text != "." && !validPath(text, directory: directory) {
            throw file.error(start, "unsupported path '\(text)'")
        }
        cursor += 1
        return text
    }

    private func validPath(_ path: String, directory: Bool = false) -> Bool {
        let pieces = path.utf8.split(separator: 47, omittingEmptySubsequences: false)
        guard !pieces.isEmpty, pieces.count <= 32, pieces.allSatisfy({ (1...255).contains($0.count) }) else {
            return false
        }
        let source = !directory && path.hasSuffix(".swift")
        for part in pieces.dropLast(source ? 1 : 0) {
            guard isIdentifier(String(decoding: part, as: UTF8.self)) else { return false }
        }
        guard source, let last = pieces.last else { return true }
        let base = last.dropLast(6)
        return !base.isEmpty && base.allSatisfy { isNameByte($0) || $0 == 45 || $0 == 43 }
    }

    /// Always resolve against the full, validated inventory. Each target
    /// has its own include and exclude sets. Disjoint owners may nest.
    private func assigned(_ modules: [Module], _ paths: [String]) throws -> ([String: Module], [String], [String]) {
        var graph = [String: Module]()
        var keys = Set<String>()
        for module in modules {
            guard isIdentifier(module.name), keys.insert(module.name.lowercased()).inserted else {
                throw file.error(module.offset, "invalid or duplicate target '\(module.name)'")
            }
        }
        func under(_ file: String, _ path: String) -> Bool {
            path == "." || file == path || file.hasPrefix(path + "/")
        }
        var inventory = Selection.Paths()
        for path in paths {
            do {
                _ = try inventory.register(path)
                if validPath(path) { continue }
            } catch is CompilerDiagnostic {}
            let owners = modules.filter { under(path, $0.path) }
            let names = (owners.isEmpty ? modules : owners).map(\.name).joined(separator: ", ")
            throw file.error(owners.first?.offset ?? 0,
                             "invalid or aliased inventory path '\(path)' for targets [\(names)]")
        }
        var copies = CopyInventory(paths: resources ?? [])
        var listed = Set<[UInt8]>()
        for path in copies.paths {
            // Require only well-formed relative names in the inventory.
            // Bundle spelling and alias checks apply exclusively to copies.
            let bytes = path.utf8
            guard !bytes.isEmpty, bytes.count <= 1024, !bytes.contains(0),
                  !path.hasSuffix(".swift"),
                  bytes.split(separator: 47, omittingEmptySubsequences: false).allSatisfy({
                      !$0.isEmpty && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8)
                  }), listed.insert(Array(bytes)).inserted else {
                throw file.error(0, "expected distinct project-relative non-Swift file names")
            }
        }
        var claimed = [String: String]()
        for var module in modules {
            if let conflict = WasmPackageSession.sdkConflict(module.name) {
                throw file.error(module.offset, conflict)
            }
            let root = module.path
            func failure(_ path: String, _ reason: String) -> CompilerDiagnostic {
                file.error(module.offset, "target '\(module.name)' at '\(root)', '\(path)' \(reason)")
            }
            let available = paths.filter { under($0, root) }
            guard !available.isEmpty else { throw failure(root, "has no Swift files") }
            func entries(_ list: [String]) throws -> Set<String> {
                var set = Set<String>()
                for entry in list {
                    let path = entry == "." ? root : (root == "." ? entry : root + "/" + entry)
                    let matches = available.filter { under($0, path) }
                    guard !matches.isEmpty else { throw failure(path, "is absent from the Swift inventory") }
                    guard set.isDisjoint(with: matches) else { throw failure(path, "overlaps an earlier entry") }
                    set.formUnion(matches)
                }
                return set
            }
            let included = try module.sources.map(entries) ?? Set(available)
            let excluded = try entries(module.exclude)
            for path in withheld where under(path, root) && !excluded.contains(path) {
                throw failure(path, "must be explicitly excluded")
            }
            module.copies = try copies.assign(module.copyRoots, in: root, target: module.name,
                                              swift: paths, failure: failure)
            for copy in module.copies {
                do { _ = try inventory.register(copy.path, resource: true) }
                catch { throw failure(copy.path, "is an invalid or aliased resource path") }
                for entry in module.exclude where under(copy.path, root == "." ? entry : root + "/" + entry) {
                    throw failure(copy.path, "is both copied and excluded")
                }
            }
            var basenames = Set<String>()
            for path in available where included.contains(path) && !excluded.contains(path) {
                let last = path.split(separator: "/").last!.lowercased()
                guard module.role == .executable || last != "main.swift" else {
                    throw failure(path, "requires an explicit executable target")
                }
                guard basenames.insert(last).inserted else { throw failure(path, "repeats a Swift filename") }
                if let first = claimed.updateValue(module.name, forKey: path) {
                    throw failure(path, "also belongs to target '\(first)'")
                }
                module.paths.append(path)
            }
            guard !module.paths.isEmpty else { throw failure(root, "has no selected Swift files") }
            let target = Selection.Target(name: module.name, paths: module.paths)
            do { _ = try Selection.checkedTargets([target], root: module.name) }
            catch let error as CompilerDiagnostic { throw failure(root, error.message) }
            graph[module.name] = module
        }
        let unclaimed = copies.paths.filter { !copies.owners.keys.contains(Array($0.utf8)) }
            .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        return (graph, paths.filter { claimed[$0] == nil }.sorted(), unclaimed)
    }

    mutating func resolve(_ modules: [Module], _ exports: [Export], _ graph: [String: Module]) throws -> [Item] {
        // Check each declaration where it occurs, even if an earlier root
        // reaches it first.
        for module in modules {
            guard Set(module.dependencies).count == module.dependencies.count else {
                throw file.error(module.offset, "duplicate dependency of '\(module.name)'")
            }
        }

        // Check every edge even after crossing the selection limit. An
        // explicit stack bounds work by the manifest's declarations and
        // edges without recursing through a potentially deep unused chain.
        var closures = [String: [Selection.Target]]()
        enum Visit {
            case enter(String, from: Int)
            case leave(Module)
        }
        for root in modules {
            var active = Set<String>(), done = Set<String>()
            var result = [Selection.Target]()
            var pending = [Visit.enter(root.name, from: root.offset)]
            while let next = pending.popLast() {
                switch next {
                case .leave(let module):
                    active.remove(module.name)
                    done.insert(module.name)
                    result.append(.init(name: module.name, dependencies: module.dependencies, paths: module.paths))
                case .enter(let name, let at):
                    // Only a test may directly import an executable. Check
                    // each edge even if we visited the destination before.
                    guard let module = graph[name], name == root.name || module.role == .library ||
                            (root.role == .test && active.count == 1 && module.role == .executable) else {
                        throw file.error(at, "expected a local library dependency '\(name)'")
                    }
                    if done.contains(name) { continue }
                    guard active.insert(name).inserted else { throw file.error(at, "cyclic dependency on '\(name)'") }
                    pending.append(.leave(module))
                    for edge in module.dependencies.reversed() {
                        pending.append(.enter(edge, from: module.offset))
                    }
                }
            }
            if result.count > Selection.targetLimit {
                let issue = file.error(root.offset, "more than \(Selection.targetLimit) targets needed by '\(root.name)'")
                withheldTargets.append(Withheld(name: root.name, diagnostic: issue))
                continue
            }
            do { closures[root.name] = try Selection.checkedTargets(result, root: root.name) }
            catch let diagnostic as CompilerDiagnostic { throw file.error(root.offset, diagnostic.message) }
        }
        guard !exports.isEmpty else { throw file.error(0, "expected at least one explicit product") }
        var names = Set<String>(), claimed = Set<String>()
        var products = [Item]()
        for product in exports {
            guard names.insert(product.name.lowercased()).inserted else {
                throw file.error(product.offset, "duplicate product name '\(product.name)'")
            }
            var seen = Set<String>()
            var targets = [Selection.Target]()
            var unavailable: CompilerDiagnostic?
            for root in product.roots {
                guard let role = graph[root]?.role,
                      role == (product.kind == .library ? .library : .executable),
                      role == .library || claimed.insert(root).inserted else {
                    let path = graph[root]?.path ?? "unknown"
                    throw file.error(product.offset,
                        "target '\(root)' at '\(path)' does not match product '\(product.name)'")
                }
                guard let closure = closures[root] else {
                    unavailable = unavailable ?? file.error(product.offset,
                        "product '\(product.name)' needs '\(root)', which requires more than \(Selection.targetLimit) targets")
                    continue
                }
                for target in closure where seen.insert(target.name).inserted {
                    targets.append(target)
                }
            }
            if targets.count > Selection.targetLimit && unavailable == nil {
                unavailable = file.error(product.offset, "more than \(Selection.targetLimit) targets in product '\(product.name)'")
            }
            if let unavailable {
                withheldProducts.append(Withheld(name: product.name, diagnostic: unavailable))
                continue
            }
            let resources = targets.flatMap { graph[$0.name]!.copies }.sorted(by: WasmPackageSession.Copy.ordered)
            products.append(Item(name: product.name, kind: product.kind, roots: product.roots,
                                 targets: targets, resources: resources))
        }
        for module in modules where module.role == .executable && !claimed.contains(module.name) {
            throw file.error(module.offset, "expected an explicit product for '\(module.name)'")
        }
        return products
    }
}

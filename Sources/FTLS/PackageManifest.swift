import FTLSCore

extension WasmPackageSession {
    /// An in-memory description of a literal, local Package.swift. The host
    /// supplies the complete project inventory under Sources and Tests.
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
            /// Exactly the selected closure in dependency-first order.
            public let targets: [Selection.Target]
        }

        public let name: String
        public let products: [Item]
        public let platforms: [Platform]

        public init(_ source: SourceFile, paths: [String]) throws {
            guard source.source.utf8.count <= 65_536 else {
                throw source.error(65_536, "manifest exceeds 64 KiB")
            }
            guard (1...64).contains(paths.count) else {
                throw source.error(0, "expected 1 to 64 source paths")
            }
            var reader = ManifestReader(file: source, bytes: Array(source.source.utf8))
            let (name, platforms, items) = try reader.read(paths: paths)
            self.name = name
            self.platforms = platforms
            products = items
        }

        /// Supply the host's package identity separately from the display
        /// name. Choose a command or SwiftUI preview for an executable.
        /// Its source and entry point are still checked by the compiler.
        public func selection(package: String, product: String, kind: Product.Kind) throws -> Selection {
            guard let item = products.first(where: { $0.name == product }),
                  let root = item.targets.last,
                  (item.kind == .library) == (kind == .library) else {
                throw SourceFile(name: "Package.swift", source: "").error(0, "no matching product for this output kind")
            }
            let selected = Product(package: package, name: item.name, target: root.name, kind: kind)
            return try Selection(product: selected, targets: item.targets)
        }
    }
}

// A fixed-depth grammar. Strings contain only name bytes, lists only
// declarations or names. There is no general expression or recovery path.
private struct ManifestReader {
    typealias Selection = WasmPackageSession.Selection
    typealias Item = WasmPackageSession.Manifest.Item
    typealias Platform = WasmPackageSession.Manifest.Platform
    enum Role { case library, executable, test }
    struct Module {
        let offset: Int
        let name: String
        let role: Role
        let dependencies: [String]
        var paths = [String]()
    }
    struct Export {
        let offset: Int
        let name: String
        let kind: Item.Kind
        let root: String
    }

    let file: SourceFile
    let bytes: [UInt8]
    var cursor = 0

    mutating func read(paths: [String]) throws -> (String, [Platform], [Item]) {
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
        let exports = try list("products") { try $0.export() }
        try require(",")
        try label("targets")
        let modules = try list("targets") { try $0.module() }
        try require(")")
        skip()
        guard cursor == bytes.count else { throw file.error(cursor, "unexpected text after Package declaration") }
        return (package, platforms, try resolve(modules, exports, paths))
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

    mutating func list<T>(_ what: String, _ item: (inout Self) throws -> T) throws -> [T] {
        try require("[")
        var values = [T]()
        while !take("]") {
            guard values.count < 8 else { throw file.error(cursor, "expected at most 8 \(what)") }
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
        try require("[")
        let target = try literal()
        _ = take(",")
        try require("]")
        try require(")")
        return Export(offset: at, name: name, kind: kind, root: target)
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
        var dependencies = [String]()
        if take(",") {
            try label("dependencies")
            dependencies = try list("dependencies") { try $0.literal() }
        }
        try require(")")
        return Module(offset: at, name: name, role: role, dependencies: dependencies)
    }

    func resolve(_ modules: [Module], _ exports: [Export], _ paths: [String]) throws -> [Item] {
        var graph = [String: Module]()
        var keys = Set<String>()
        for module in modules {
            guard isIdentifier(module.name), keys.insert(module.name.lowercased()).inserted else {
                throw file.error(module.offset, "invalid or duplicate target '\(module.name)'")
            }
            graph[module.name] = module
        }
        for path in paths {
            guard path.utf8.count <= 1024, path.hasSuffix(".swift") else {
                throw file.error(0, "expected a Swift source path of at most 1024 bytes")
            }
            // Conventional ASCII folders only. In particular don't treat
            // contents of resources, plugin directories or bundles as code.
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count >= 3, let last = parts.last, let module = graph[String(parts[1])],
                  parts[0] == (module.role == .test ? "Tests" : "Sources"),
                  parts.dropLast().allSatisfy({ isIdentifier(String($0)) }),
                  !last.dropLast(6).isEmpty,
                  last.dropLast(6).utf8.allSatisfy({ isNameByte($0) || $0 == 45 || $0 == 43 }) else {
                throw file.error(0, "expected a source under a declared conventional target directory")
            }
            guard module.role == .executable || last.lowercased() != "main.swift" else {
                throw file.error(module.offset, "only explicit executable targets can contain main.swift")
            }
            graph[module.name]?.paths.append(path)
        }

        // Check each declaration where it occurs, even if an earlier root
        // reaches it first. Each conventional target owns a separate folder.
        for module in modules {
            guard Set(module.dependencies).count == module.dependencies.count else {
                throw file.error(module.offset, "duplicate dependency of '\(module.name)'")
            }
            let target = Selection.Target(name: module.name, paths: graph[module.name]?.paths ?? [])
            do { _ = try Selection.checkedTargets([target], root: module.name) }
            catch let diagnostic as CompilerDiagnostic { throw file.error(module.offset, diagnostic.message) }
        }

        // Bound recursion by the declaration count and reject cycles even
        // in targets outside the requested product (including the tests).
        var closures = [String: [Selection.Target]]()
        for root in modules {
            var active = Set<String>(), done = Set<String>()
            var result = [Selection.Target]()
            func visit(_ name: String, from at: Int) throws {
                guard let module = graph[name], name == root.name || module.role == .library else {
                    throw file.error(at, "expected a local library dependency '\(name)'")
                }
                if done.contains(name) { return }
                guard active.insert(name).inserted else { throw file.error(at, "cyclic dependency on '\(name)'") }
                for edge in module.dependencies { try visit(edge, from: module.offset) }
                active.remove(name)
                done.insert(name)
                result.append(.init(name: name, dependencies: module.dependencies, paths: module.paths))
            }
            try visit(root.name, from: root.offset)
            do { closures[root.name] = try Selection.checkedTargets(result, root: root.name) }
            catch let diagnostic as CompilerDiagnostic { throw file.error(root.offset, diagnostic.message) }
        }
        guard !exports.isEmpty else { throw file.error(0, "expected at least one explicit product") }
        var names = Set<String>(), claimed = Set<String>()
        var products = [Item]()
        for product in exports {
            guard names.insert(product.name.lowercased()).inserted, claimed.insert(product.root).inserted else {
                throw file.error(product.offset, "duplicate product name or product root")
            }
            guard let role = graph[product.root]?.role, let targets = closures[product.root],
                  role == (product.kind == .library ? .library : .executable) else {
                throw file.error(product.offset, "expected one matching target for '\(product.name)'")
            }
            products.append(Item(name: product.name, kind: product.kind, targets: targets))
        }
        for module in modules where module.role == .executable && !claimed.contains(module.name) {
            throw file.error(module.offset, "expected an explicit product for '\(module.name)'")
        }
        return products
    }
}

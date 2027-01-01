import FTLSCore

extension WasmPackageSession {
    /// A file from the same immutable snapshot as the selected Swift sources.
    /// The host supplies its original project-relative name and exact bytes.
    public struct ResourceInput: Sendable {
        public let target: String
        public let path: String
        public let bytes: [UInt8]

        public init(target: String, path: String, bytes: [UInt8]) {
            self.target = target
            self.path = path
            self.bytes = bytes
        }
    }

    /// Host-owned companion data. A guest gains no filesystem access.
    public struct BundledResource: Sendable, Equatable {
        public let package: String
        public let copy: Copy
        public let bytes: [UInt8]

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.package.utf8.elementsEqual(rhs.package.utf8) && lhs.copy == rhs.copy && lhs.bytes == rhs.bytes
        }
    }

    /// A single file discovered by a literal .copy rule. The root and path
    /// are project relative. The destination is relative to this target's
    /// bundle. The package identity belongs to the enclosing selection.
    public struct Copy: Sendable, Equatable {
        public let target: String
        public let root: String
        public let path: String
        public let destination: String

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.target.utf8.elementsEqual(rhs.target.utf8) && lhs.root.utf8.elementsEqual(rhs.root.utf8)
                && lhs.path.utf8.elementsEqual(rhs.path.utf8) && lhs.destination.utf8.elementsEqual(rhs.destination.utf8)
        }

        static func ordered(_ lhs: Self, _ rhs: Self) -> Bool {
            if lhs.target != rhs.target { return lhs.target.utf8.lexicographicallyPrecedes(rhs.target.utf8) }
            return lhs.destination.utf8.lexicographicallyPrecedes(rhs.destination.utf8)
        }
    }
}

extension WasmPackageSession.Selection {
    func bind(_ inputs: [WasmPackageSession.ResourceInput]) throws -> [WasmPackageSession.BundledResource] {
        let limit = 2 * 1024 * 1024
        guard inputs.count <= 128 else { throw Self.invalid("expected at most 128 resource files") }
        // The manifest checks ownership across all targets, so an original
        // path uniquely identifies a copy. Also compare the exact spelling
        // and the target before granting any file.
        var remaining = limit
        var supplied = [String: WasmPackageSession.ResourceInput]()
        for input in inputs {
            guard input.bytes.count <= limit else { throw Self.invalid("resource file exceeds 2 MiB") }
            guard input.bytes.count <= remaining else { throw Self.invalid("resources exceed 2 MiB in total") }
            remaining -= input.bytes.count
            guard input.path.utf8.count <= 1024, input.target.utf8.count <= 128,
                  supplied.updateValue(input, forKey: input.path) == nil else {
                throw Self.invalid("duplicate or oversized resource name")
            }
        }
        let result = try resources.map { copy in
            guard let input = supplied.removeValue(forKey: copy.path),
                  copy.target.utf8.elementsEqual(input.target.utf8),
                  copy.path.utf8.elementsEqual(input.path.utf8) else {
                throw Self.invalid("target '\(copy.target)' needs copied resource bytes for '\(copy.path)'")
            }
            return WasmPackageSession.BundledResource(package: product.package, copy: copy, bytes: input.bytes)
        }
        guard supplied.isEmpty else { throw Self.invalid("unexpected resource outside the selected product") }
        return result
    }
}

/// Resolve names in the host's snapshot. Never walk the working directory
/// or infer a source or resource from an unverified string.
struct CopyInventory {
    typealias Paths = WasmPackageSession.Selection.Paths
    let paths: [String]
    var owners = [[UInt8]: String]()

    static func excess(_ paths: [String]) -> String {
        var folders = [[UInt8]: Int]()
        var largest = [UInt8](), high = 0
        for path in paths {
            let bytes = path.utf8.prefix(1024)
            let key = bytes.contains(47) ? Array(bytes.prefix(while: { $0 != 47 })) : [46]
            folders[key, default: 0] += 1
            if let count = folders[key], count > high {
                high = count
                largest = key
            }
        }
        let name = String(decoding: largest, as: UTF8.self)
        return "received \(paths.count) non-Swift names, limit 1024. '\(name)' accounts for \(high)"
    }

    mutating func assign(_ roots: [String], in directory: String, target: String, swift: [String],
                         failure: (String, String) -> CompilerDiagnostic) throws -> [WasmPackageSession.Copy] {
        var result = [WasmPackageSession.Copy]()
        var destinations = Paths()
        var bundles = Paths()
        _ = try bundles.register("Info.plist", resource: true)
        for entry in roots {
            let root = directory == "." ? entry : directory + "/" + entry
            func matches(_ path: String) -> Bool {
                path.utf8.elementsEqual(root.utf8) || path.utf8.starts(with: (root + "/").utf8)
            }
            if let code = swift.first(where: matches) {
                throw failure(root, "would copy Swift source '\(code)'")
            }
            let files = paths.filter(matches)
            guard !files.isEmpty else { throw failure(root, "is absent from the resource inventory") }
            // Manifest names are ASCII. The subtree may contain Unicode.
            // Two copies may not claim the same top-level bundle entry,
            // even when disjoint subtrees would produce different leaves.
            let name = String(root.split(separator: "/").last!)
            do { _ = try bundles.register(name, resource: true) }
            catch { throw failure(root, "conflicts with bundle entry '\(name)'") }
            let prefix = root.utf8.count - name.utf8.count
            for path in files {
                if let owner = owners.updateValue(target, forKey: Array(path.utf8)) {
                    throw failure(path, "is already copied by '\(owner)'")
                }
                guard owners.count <= 128 else { throw failure(path, "exceeds 128 resource files per package") }
                let tail = String(decoding: path.utf8.dropFirst(prefix), as: UTF8.self)
                do { _ = try destinations.register(tail, resource: true) }
                catch { throw failure(path, "has invalid or conflicting destination '\(tail)'") }
                result.append(.init(target: target, root: root, path: path, destination: tail))
            }
        }
        return result
    }
}

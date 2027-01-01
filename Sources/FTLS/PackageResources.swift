import FTLSCore

extension WasmPackageSession {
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

/// Resolve names in the host's snapshot. Never walk the working directory
/// or infer a source or resource from an unverified string.
struct CopyInventory {
    typealias Paths = WasmPackageSession.Selection.Paths
    let paths: [String]
    var owners = [String: String]()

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
                if let owner = owners.updateValue(target, forKey: path) {
                    throw failure(path, "is already copied by '\(owner)'")
                }
                let tail = String(decoding: path.utf8.dropFirst(prefix), as: UTF8.self)
                do { _ = try destinations.register(tail, resource: true) }
                catch { throw failure(path, "has invalid or conflicting destination '\(tail)'") }
                result.append(.init(target: target, root: root, path: path, destination: tail))
            }
        }
        return result
    }
}

import FTLSCore

extension ManifestReader {
    enum Edge: Hashable {
        case local(String)
        case product(name: String, package: String)
    }

    /// Restricted to stable three-component versions representable on wasm32.
    struct Version: CustomStringConvertible {
        let major: Int32, minor: Int32, patch: Int32
        var description: String { "\(major).\(minor).\(patch)" }

        init?(_ text: String) {
            guard text.utf8.count <= 32 else { return nil }
            func part(_ digits: Substring) -> Int32? {
                guard (1...10).contains(digits.utf8.count),
                      digits.utf8.count == 1 || digits.first != "0",
                      digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
                return Int32(digits)
            }
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3, let major = part(parts[0]),
                  let minor = part(parts[1]), let patch = part(parts[2]) else { return nil }
            self.major = major
            self.minor = minor
            self.patch = patch
        }
    }

    struct PackageRequirement {
        let offset: Int
        let location: String
        let identity: String
        let lower: Version
        let exact: Bool

        func accepts(_ v: Version) -> Bool {
            guard v.major == lower.major else { return false }
            if exact { return (v.minor, v.patch) == (lower.minor, lower.patch) }
            return (v.minor, v.patch) >= (lower.minor, lower.patch)
        }

        var constraint: String {
            exact ? "exactly \(lower)" : "\(lower) or later, below \(Int64(lower.major) + 1).0.0"
        }
    }

    // Check the literal spelling, without URL normalization or resolution.
    static func identity(of location: String) -> String? {
        guard location.utf8.count <= 1024, location.hasPrefix("https://") else { return nil }
        var parts = location.dropFirst(8).split(separator: "/", omittingEmptySubsequences: false)
        if parts.last?.isEmpty == true { parts.removeLast() }
        guard parts.count >= 2, parts[0].utf8.count <= 253 else { return nil }
        for label in parts[0].split(separator: ".", omittingEmptySubsequences: false) {
            guard (1...63).contains(label.utf8.count), label.first != "-", label.last != "-",
                  label.utf8.allSatisfy({ (isNameByte($0) && $0 != 95) || $0 == 45 }) else { return nil }
        }
        for component in parts.dropFirst() {
            guard (1...128).contains(component.utf8.count), component.first != ".", component.last != ".",
                  component.utf8.allSatisfy({ isNameByte($0) || $0 == 45 || $0 == 46 }) else { return nil }
        }
        var name = parts[parts.count - 1]
        if name.hasSuffix(".git") { name = name.dropLast(4) }
        guard !name.isEmpty, name.last != "." else { return nil }
        return name.lowercased()
    }

    private mutating func quoted(_ field: String, limit: Int) throws -> String {
        try require("\"")
        let start = cursor
        while cursor < bytes.count, bytes[cursor] != 34 {
            guard cursor - start < limit, bytes[cursor] > 32, bytes[cursor] != 92 else {
                throw file.error(cursor, "expected a short literal \(field)")
            }
            cursor += 1
        }
        let value = String(decoding: bytes[start..<cursor], as: UTF8.self)
        try require("\"")
        return value
    }

    mutating func packageRequirement() throws -> PackageRequirement {
        let at = cursor
        try require(".package(")
        try label("url")
        let url = try quoted("package URL", limit: 1024)
        guard let identity = Self.identity(of: url) else {
            throw file.error(at, "expected a literal HTTPS package URL with a simple path")
        }
        try require(",")
        let exact = take("exact")
        guard exact || take("from") else {
            throw file.error(cursor, "expected an exact: or from: package version")
        }
        try require(":")
        let version = try quoted("version", limit: 32)
        guard let lower = Version(version) else {
            throw file.error(at, "expected a stable three-component version for '\(identity)'")
        }
        try require(")")
        return PackageRequirement(offset: at, location: url, identity: identity, lower: lower, exact: exact)
    }

    mutating func edge() throws -> Edge {
        guard take(".product(") else { return .local(try literal()) }
        try label("name")
        let product = try literal()
        try require(",")
        try label("package")
        let identity = try quoted("package identity", limit: 128)
        guard requirements[identity] != nil else {
            throw file.error(cursor, "unknown package '\(identity)' for product '\(product)'")
        }
        try require(")")
        return .product(name: product, package: identity)
    }
}

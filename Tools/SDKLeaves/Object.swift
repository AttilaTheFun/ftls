// Build-time reader for pinned, relocatable wasm32 archive members.
// The app receives only selected code and a checked interface.
struct InvalidObject: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private struct Reader {
    var bytes: ArraySlice<UInt8>

    mutating func byte() throws -> UInt8 {
        guard let b = bytes.popFirst() else { throw InvalidObject("truncated object") }
        return b
    }

    mutating func unsigned() throws -> Int {
        var value = 0
        for shift in stride(from: 0, through: 28, by: 7) {
            let b = try byte()
            if shift == 28 && b > 15 { throw InvalidObject("invalid u32") }
            value |= Int(b & 127) << shift
            if b < 128 { return value }
        }
        throw InvalidObject("invalid u32")
    }

    mutating func vector() throws -> ArraySlice<UInt8> {
        let n = try unsigned()
        guard n <= bytes.count else { throw InvalidObject("truncated vector") }
        defer { bytes = bytes.dropFirst(n) }
        return bytes.prefix(n)
    }

    mutating func name() throws -> String {
        guard let text = try String(validating: vector(), as: UTF8.self) else {
            throw InvalidObject("invalid name")
        }
        return text
    }

    func finish() throws {
        guard bytes.isEmpty else { throw InvalidObject("trailing bytes") }
    }
}

struct SDKObject {
    struct Function {
        let parameters: [UInt8]
        let results: [UInt8]
        let body: ArraySlice<UInt8>
        let hasRelocation: Bool
    }

    let features: [String]
    private let imports: Int
    private let symbols: [String: Int]
    private let functions: [Function]

    func leaf(_ symbol: String) throws -> Function {
        guard let index = symbols[symbol], functions.indices.contains(index - imports) else {
            throw InvalidObject("missing defined function \(symbol)")
        }
        let fn = functions[index - imports]
        guard !fn.hasRelocation else { throw InvalidObject("relocation in \(symbol)") }
        return fn
    }

    init(_ object: [UInt8]) throws {
        guard object.starts(with: [0,97,115,109,1,0,0,0]) else { throw InvalidObject("expected Wasm 1") }
        var reader = Reader(bytes: object.dropFirst(8))
        var sections: [String: Reader] = [:]
        var codeIndex: Int?
        while !reader.bytes.isEmpty {
            let id = try reader.byte()
            var section = try Reader(bytes: reader.vector())
            if id == 10 { codeIndex = sections.count }
            let key = try id == 0 ? section.name() : "#\(id)"
            guard (id != 0 || !key.hasPrefix("#")), sections.updateValue(section, forKey: key) == nil
            else { throw InvalidObject("ambiguous section \(key)") }
        }
        func section(_ key: String) throws -> Reader {
            guard let value = sections[key] else { throw InvalidObject("missing section \(key)") }
            return value
        }

        var target = try section("target_features")
        var features: [String] = []
        var names = Set<String>()
        for _ in 0..<(try target.unsigned()) {
            let prefix = try target.byte(), name = try target.name()
            guard (prefix == 43 || prefix == 45), !name.isEmpty, names.insert(name).inserted else {
                throw InvalidObject("invalid target feature")
            }
            features.append((prefix == 43 ? "+" : "-") + name)
        }
        try target.finish()
        guard !features.isEmpty else { throw InvalidObject("empty target features") }
        self.features = features.sorted()
        imports = try Self.functionImports(sections["#2"])
        symbols = try Self.definitions(section("linking"))

        var types = try section("#1")
        var signatures: [([UInt8], [UInt8])] = []
        for _ in 0..<(try types.unsigned()) {
            guard try types.byte() == 0x60 else { throw InvalidObject("expected function type") }
            try signatures.append((Array(types.vector()), Array(types.vector())))
        }
        try types.finish()
        var code = try section("#10"), declarations = try section("#3")
        let codeStart = code.bytes.startIndex
        let count = try code.unsigned()
        guard try declarations.unsigned() == count else { throw InvalidObject("inconsistent code count") }
        var relocations = try Self.relocations(sections["reloc.CODE"], codeIndex: codeIndex)[...]
        var functions: [Function] = []
        for _ in 0..<count {
            let type = try declarations.unsigned()
            guard signatures.indices.contains(type) else { throw InvalidObject("invalid type index") }
            let body = try code.vector()
            var relocated = false
            while let offset = relocations.first, offset < body.endIndex - codeStart {
                guard offset >= body.startIndex - codeStart else { throw InvalidObject("relocation outside body") }
                relocated = true
                relocations.removeFirst()
            }
            let (parameters, results) = signatures[type]
            functions.append(Function(parameters: parameters, results: results, body: body, hasRelocation: relocated))
        }
        guard relocations.isEmpty else { throw InvalidObject("relocation past end of code") }
        try code.finish()
        try declarations.finish()
        self.functions = functions
    }

    private static func functionImports(_ section: Reader?) throws -> Int {
        guard var reader = section else { return 0 }
        var count = 0
        for _ in 0..<(try reader.unsigned()) {
            _ = try reader.name()
            _ = try reader.name()
            let kind = try reader.byte()
            switch kind {
            case 0:
                _ = try reader.unsigned()
                count += 1
            case 1, 2:
                if kind == 1 { _ = try reader.byte() }
                let flags = try reader.unsigned()
                guard flags <= 1 else { throw InvalidObject("unsupported limits") }
                _ = try reader.unsigned()
                if flags == 1 { _ = try reader.unsigned() }
            case 3:
                _ = try reader.byte()
                _ = try reader.byte()
            default: throw InvalidObject("unsupported import")
            }
        }
        try reader.finish()
        return count
    }

    private static func definitions(_ section: Reader) throws -> [String: Int] {
        var reader = section
        guard try reader.unsigned() == 2 else { throw InvalidObject("expected linking v2") }
        var found = false
        var result: [String: Int] = [:]
        while !reader.bytes.isEmpty {
            let id = try reader.byte()
            var entries = try Reader(bytes: reader.vector())
            guard id == 8 else { continue } // WASM_SYMBOL_TABLE
            guard !found else { throw InvalidObject("duplicate symbol table") }
            found = true
            for _ in 0..<(try entries.unsigned()) {
                let kind = try entries.byte(), flags = try entries.unsigned()
                let defined = flags & 0x10 == 0
                switch kind {
                case 0, 2, 4, 5: // function, global, tag, table
                    let index = try entries.unsigned()
                    if defined || flags & 0x40 != 0 {
                        let name = try entries.name()
                        if kind == 0 && defined && flags & 3 == 0 {
                            guard result.updateValue(index, forKey: name) == nil else {
                                throw InvalidObject("duplicate definition \(name)")
                            }
                        }
                    }
                case 1: // data
                    _ = try entries.name()
                    if defined { for _ in 0..<3 { _ = try entries.unsigned() } }
                case 3: _ = try entries.unsigned() // section
                default: throw InvalidObject("unsupported symbol")
                }
            }
            try entries.finish()
        }
        guard found else { throw InvalidObject("missing symbol table") }
        return result
    }

    // Only discover which bodies need relocation. Never apply one.
    private static func relocations(_ section: Reader?, codeIndex: Int?) throws -> [Int] {
        guard var reader = section else { return [] }
        guard try reader.unsigned() == codeIndex else { throw InvalidObject("wrong relocation target") }
        var offsets: [Int] = []
        for _ in 0..<(try reader.unsigned()) {
            let kind = try reader.byte()
            offsets.append(try reader.unsigned())
            _ = try reader.unsigned() // symbol or type index
            switch kind {
            case 0, 6, 7, 12, 20: break // function, type, global and table references
            case 11: // wasm32 memory-relative address with a signed addend
                for i in 0..<5 {
                    if try reader.byte() < 128 { break }
                    if i == 4 { throw InvalidObject("invalid addend") }
                }
            default: throw InvalidObject("unsupported relocation \(kind)")
            }
        }
        try reader.finish()
        return offsets.sorted()
    }
}

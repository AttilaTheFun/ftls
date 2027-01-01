#if !os(WASI)
/// Read just the binding surface of a pinned, engine-validated Wasm base.
/// A client never gets to choose its own provider or its own memory limit.
struct SDKBaseExports {
    struct Signature: Equatable, Sendable {
        let parameters, results: [UInt8]
    }

    enum Problem: Error, Equatable {
        case malformed, imports, start, memory, table, export(String)
    }

    let pages, maximumPages, tableStart: Int
    let functions: [String: Signature]
    let globals: [String: Int]
    let names: Set<String>
    let memoryName, tableName: String

    init(_ bytes: [UInt8]) throws {
        var input = Cursor(bytes[...])
        guard try input.take(8).elementsEqual([0, 97, 115, 109, 1, 0, 0, 0]) else { throw Problem.malformed }
        var signatures: [Signature] = [], definitions: [Int] = []
        var memory: (Int, Int)?, table: Int?
        var memoryExport: String?, tableExport: String?
        var exports: [String: Signature] = [:], globals: [String: Int] = [:]
        var names = Set<String>(), seen = Set<UInt8>()
        while !input.rest.isEmpty {
            let tag = try input.byte()
            let size = try input.number()
            var section = Cursor(try input.take(size))
            guard tag == 0 || seen.insert(tag).inserted else { throw Problem.malformed }
            switch tag {
            case 1:
                for _ in 0..<(try section.count()) {
                    guard try section.byte() == 0x60 else { throw Problem.malformed }
                    signatures.append(try Signature(parameters: section.lanes(), results: section.lanes()))
                }
            case 2:
                guard try section.number() == 0 else { throw Problem.imports }
            case 3:
                for _ in 0..<(try section.count()) {
                    let type = try section.number()
                    guard signatures.indices.contains(type) else { throw Problem.malformed }
                    definitions.append(type)
                }
            case 4:
                guard try section.number() == 1, try section.byte() == 0x70 else { throw Problem.table }
                let flags = try section.byte()
                guard flags <= 1 else { throw Problem.table }
                table = try section.number()
                if flags == 1 { _ = try section.number() }
            case 5:
                guard try section.number() == 1, try section.byte() == 1 else { throw Problem.memory }
                let low = try section.number(), high = try section.number()
                guard low > 0, low <= high, high <= 65536 else { throw Problem.memory }
                memory = (low, high)
            case 7:
                for _ in 0..<(try section.count()) {
                    let name = try section.name(), kind = try section.byte(), index = try section.number()
                    guard names.insert(name).inserted else { throw Problem.export(name) }
                    switch kind {
                    case 0:
                        guard definitions.indices.contains(index) else { throw Problem.export(name) }
                        exports[name] = signatures[definitions[index]]
                    case 1:
                        guard index == 0, tableExport == nil else { throw Problem.table }
                        tableExport = name
                    case 2:
                        guard index == 0, memoryExport == nil else { throw Problem.memory }
                        memoryExport = name
                    case 3: globals[name] = index
                    default: throw Problem.export(name)
                    }
                }
            case 8: throw Problem.start
            default: continue // The runtime validates bodies and other sections before use.
            }
            guard section.rest.isEmpty else { throw Problem.malformed }
        }
        guard let memoryExport, let memory else { throw Problem.memory }
        guard let tableExport, let table else { throw Problem.table }
        memoryName = memoryExport
        tableName = tableExport
        pages = memory.0
        maximumPages = memory.1
        tableStart = table
        functions = exports
        self.globals = globals
        self.names = names
    }

    private struct Cursor {
        var rest: ArraySlice<UInt8>
        init(_ bytes: ArraySlice<UInt8>) { rest = bytes }

        mutating func byte() throws -> UInt8 {
            guard let b = rest.popFirst() else { throw Problem.malformed }
            return b
        }

        mutating func number() throws -> Int {
            var n: UInt32 = 0
            for shift in stride(from: 0, through: 28, by: 7) {
                let b = try byte()
                guard shift < 28 || b < 16 else { throw Problem.malformed }
                n |= UInt32(b & 127) << shift
                if b < 128 {
                    guard let value = Int(exactly: n) else { throw Problem.malformed }
                    return value
                }
            }
            throw Problem.malformed
        }

        mutating func count() throws -> Int {
            let n = try number()
            guard n <= rest.count, n <= 250_000 else { throw Problem.malformed }
            return n
        }

        mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
            guard n <= rest.count else { throw Problem.malformed }
            defer { rest = rest.dropFirst(n) }
            return rest.prefix(n)
        }

        mutating func lanes() throws -> [UInt8] {
            let n = try count()
            guard n <= 512 else { throw Problem.malformed }
            return Array(try take(n))
        }

        mutating func name() throws -> String {
            let n = try number()
            guard n <= 8192, let s = try String(validating: take(n), as: UTF8.self) else {
                throw Problem.malformed
            }
            return s
        }
    }
}
#endif

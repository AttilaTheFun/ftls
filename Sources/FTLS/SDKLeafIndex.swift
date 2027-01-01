#if !os(WASI)
// Private v1 input shared with the offline description tool. A consumer
// must authenticate the exact encoded index and each selected body.
struct SDKLeafIndex: Codable, Equatable, Sendable {
    struct Identity: Codable, Equatable, Sendable {
        let target, swiftRelease, ownerRelease, ownerRevision: String
        let moduleSHA256, archiveSHA256: String
        let features: [String]
    }
    struct Field: Codable, Equatable, Sendable {
        let name, type: String
        let offset: Int
    }
    struct Record: Codable, Equatable, Sendable {
        let name: String
        let size, stride, alignment: Int
        var fields: [Field]
    }
    struct Parameter: Codable, Equatable, Sendable {
        let label, type: String
    }
    struct Lane: Codable, Equatable, Sendable {
        enum Role: String, Codable { case argument, receiver, resultAddress, context, error }
        let role: Role
        let argument: Int?
        let path: [String]?
        let used: Bool?
        let type: String
        init(role: Role, argument: Int? = nil, path: [String]? = nil, used: Bool? = nil) {
            self.role = role
            self.argument = argument
            self.path = path
            self.used = used
            type = role == .argument || role == .receiver ? "f64" : "i32"
        }
    }
    struct Result: Codable, Equatable, Sendable {
        enum Kind: String, Codable { case direct, lowered, sret }
        let kind: Kind
        let type: String
        let offsets: [Int]
    }
    struct Function: Codable, Equatable, Sendable {
        let id, name: String
        let receiver: String?
        let parameters: [Parameter]
        let symbol, member, bodySHA256: String
        let arguments: [Lane]
        let result: Result
    }
    let format: Int
    let module: String
    let identity: Identity
    let records: [Record]
    let functions: [Function]
}
extension SDKLeafIndex {
    enum Failure: Error {
        case identity, owner, layout, function, signature, body, result, duplicate
    }

    func position(_ type: String, _ path: [String]?) throws -> Int {
        guard let path, (1...4).contains(path.count) else { throw Failure.layout }
        var type = type
        var offset = 0
        for name in path {
            guard let record = records.first(where: { $0.name == type }),
                  let field = record.fields.first(where: { $0.name == name }),
                  (0..<64).contains(field.offset), field.offset % 8 == 0 else { throw Failure.layout }
            type = field.type
            offset += field.offset
        }
        guard type == "Swift.Double" else { throw Failure.layout }
        return offset / 8
    }

    private func width(_ type: String, _ depth: Int = 0) throws -> Int {
        if type == "Swift.Double" { return 1 }
        guard depth < 4, let record = records.first(where: { $0.name == type }),
              record.size == record.stride, record.alignment == 8, (8...64).contains(record.size),
              (1...8).contains(record.fields.count) else { throw Failure.layout }
        var count = 0
        var names = Set<String>()
        for field in record.fields {
            guard 8 * count == field.offset, !field.name.isEmpty, names.insert(field.name).inserted else {
                throw Failure.layout
            }
            count += try width(field.type, depth + 1)
        }
        guard record.size == 8 * count else { throw Failure.layout }
        return count
    }

    func validate(identity expected: Identity) throws {
        guard identity == expected, format == 1, identity.target == "wasm32-unknown-wasip1",
              !identity.features.isEmpty else { throw Failure.identity }
        guard !module.isEmpty, (1...32).contains(records.count), (1...64).contains(functions.count)
        else { throw Failure.owner }
        var owners = Set<String>()
        for record in records {
            guard record.name.hasPrefix(module + "."), owners.insert(record.name).inserted else { throw Failure.owner }
            _ = try width(record.name)
        }
        var symbols = Set<String>()
        for fn in functions {
            guard symbols.insert(fn.symbol).inserted else { throw Failure.duplicate }
            guard fn.id.hasPrefix("s:"), fn.symbol == "$s" + fn.id.dropFirst(2),
                  !fn.name.isEmpty, !fn.member.isEmpty, fn.bodySHA256.count == 64,
                  fn.bodySHA256.allSatisfy(\.isHexDigit), fn.parameters.count <= 16 else { throw Failure.function }
            var parameters = fn.parameters.map(\.type)
            if let receiver = fn.receiver { parameters.append(receiver) }
            guard parameters.allSatisfy(owners.contains) else { throw Failure.owner }
            let inputs = try parameters.reduce(0) { try $0 + width($1) }
            guard (1...16).contains(inputs) else { throw Failure.signature }
            var lanes = fn.arguments[...]
            guard lanes.popLast() == Lane(role: .error, used: false),
                  lanes.popLast() == Lane(role: .context, used: false) else { throw Failure.signature }
            switch fn.result.kind {
            case .direct:
                guard fn.result.type == "Swift.Bool", fn.result.offsets.isEmpty else { throw Failure.result }
            case .lowered:
                let n = try width(fn.result.type)
                guard n > 1, fn.result.offsets == (0..<n).map({ $0 * 8 }),
                      lanes.popFirst() == Lane(role: .resultAddress) else { throw Failure.result }
            case .sret: throw Failure.result
            }
            guard lanes.count == inputs else { throw Failure.signature }
            var seen = Set<Int>()
            for lane in lanes {
                let slot: Int
                if lane.role == .receiver, fn.receiver != nil, lane.argument == nil {
                    slot = fn.parameters.count
                } else if lane.role == .argument, let arg = lane.argument, fn.parameters.indices.contains(arg) {
                    slot = arg
                } else { throw Failure.signature }
                let field = try position(parameters[slot], lane.path)
                guard lane.type == "f64", lane.used == nil, seen.insert(8 * slot + field).inserted else {
                    throw Failure.signature
                }
            }
        }
    }
}
#endif

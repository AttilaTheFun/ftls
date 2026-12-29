import FTLSCore

struct UnionEntry: Sendable, Codable, Equatable {
    enum Form: String, Sendable, Codable { case getter, method, index, key, parse, initializer, payloadInitializer, storedList }
    enum Result: String, Sendable, Codable {
        case value, optional, string, flag, maybeString, maybeDouble, maybeInt, maybeWide, maybeBool, maybeList, maybeMap

        var suffix: String {
            switch self {
            case .flag: "Sb"
            case .string: "SS"
            case .maybeString: "SSSg"
            case .maybeDouble: "SdSg"
            case .maybeInt: "SiSg"
            case .maybeWide: "s5Int64VSg"
            case .maybeBool: "SbSg"
            case .maybeList: "SayACGSg"
            case .maybeMap: "SDySSACGSg"
            case .value: "AC"
            case .optional: "ACSg"
            }
        }

        func spelling(_ owner: String) -> String {
            switch self {
            case .flag: "Swift.Bool"
            case .string: "Swift.String"
            case .maybeString: "Swift.String?"
            case .maybeDouble: "Swift.Double?"
            case .maybeInt: "Swift.Int?"
            case .maybeWide: "Swift.Int64?"
            case .maybeBool: "Swift.Bool?"
            case .maybeList: "[\(owner)]?"
            case .maybeMap: "[Swift.String: \(owner)]?"
            case .value: owner
            case .optional: owner + "?"
            }
        }
    }
    let form: Form
    let name: String
    let result: Result
    var element: String?

    init?(_ info: Callable, owner: String) {
        if info.function.kind == .initializer, info.result == .optional(.record(owner)),
           info.parameters.count == 1, let argument = info.parameters.first, argument.defaultValue == nil,
           argument.label != "_", case .record(let type) = argument.type, type != owner {
            name = argument.label
            element = type
            form = .payloadInitializer
            result = .optional
            return
        }
        name = info.function.name
        guard info.parameters.allSatisfy({ $0.defaultValue == nil && $0.label == "_" }) else { return nil }
        switch info.function.kind {
        case .initializer where info.parameters.map(\.type) == [.string] && info.result == .optional(.record(owner)):
            form = .initializer
            result = .optional
        case .typeGetter where info.tree.storedGetterOffsets.contains(info.function.offset):
            guard case .collection(let type, false) = info.result else { return nil }
            form = .storedList
            result = .value
            element = type
        case .free where info.parameters.map(\.type) == [.string] && info.result == .optional(.record(owner)):
            form = .parse
            result = .optional
        case .subscriptGetter where info.parameters.count == 1 && info.result == .record(owner):
            switch info.parameters[0].type {
            case .string: form = .key
            case .scalar(.nativeInt): form = .index
            default: return nil
            }
            result = .value
        case .getter, .method:
            guard info.parameters.isEmpty else { return nil }
            form = info.function.kind == .getter ? .getter : .method
            switch info.result {
            case .record(let type) where owner.contains(".") && form == .getter:
                element = type
                result = .value
            case .string: result = .string
            case .bool: result = .flag
            case .optional(.string): result = .maybeString
            case .optional(.scalar(.f64)): result = .maybeDouble
            case .optional(.scalar(.nativeInt)): result = .maybeInt
            case .optional(.scalar(.i64)): result = .maybeWide
            case .optional(.scalar(.bool)): result = .maybeBool
            case .optional(.collection(let type, let keyed)) where type == owner:
                result = keyed ? .maybeMap : .maybeList
            default: return nil
            }
        default: return nil
        }
    }

    func symbol(module: String, owner: String) -> String? {
        guard isIdentifier(name), name != "_", let prefix = SwiftSymbol.enumContext(module: module, name: owner) else { return nil }
        switch form {
        case .payloadInitializer:
            guard result == .optional, let element, element != owner, isIdentifier(element),
                  let base = SwiftSymbol.enumProperty(module: module, name: owner, property: name),
                  let type = SwiftSymbol.enumPayload(module: module, owner: owner, member: name, type: element) else { return nil }
            return base + "ACSg" + type + "_tcfC"
        case .initializer: return result == .optional ? prefix + "yACSgSScfC" : nil
        case .storedList:
            guard result == .value, let element, isIdentifier(element) else { return nil }
            return SwiftSymbol.enumList(module: module, name: owner, property: name, element: element)
        case .parse:
            guard result == .optional else { return nil }
            return SwiftSymbol.enumParser(module: module, name: name, owner: owner)
        case .index, .key:
            guard name == "subscript", result == .value else { return nil }
            return prefix + (form == .key ? "yACSScig" : "yACSicig")
        case .getter, .method:
            if let element, form == .getter, result == .value, isIdentifier(element), owner.contains("."),
               let base = SwiftSymbol.enumProperty(module: module, name: owner, property: name),
               let value = SwiftSymbol.enumPayload(module: module, owner: owner, member: name, type: element) {
                return base + value + "vg"
            }
            guard result != .value && result != .optional,
                  let base = SwiftSymbol.enumProperty(module: module, name: owner, property: name) else { return nil }
            return base + result.suffix + (form == .getter ? "vg" : "yF")
        }
    }

    func declaration(owner: String) -> String {
        let type = form == .getter ? element ?? result.spelling(owner) : result.spelling(owner)
        switch form {
        case .payloadInitializer: return "  public init?(`\(name)`: `\(element ?? "")`)\n"
        case .initializer: return "  public init?(_ text: Swift.String)\n"
        case .storedList: return "  public static let `\(name)`: [`\(element ?? "")`]\n"
        case .getter: return "  public var `\(name)`: \(type) { get }\n"
        case .method: return "  public func `\(name)`() -> \(type)\n"
        case .index: return "  public subscript(index: Swift.Int) -> \(type) { get }\n"
        case .key: return "  public subscript(key: Swift.String) -> \(type) { get }\n"
        case .parse: return "public func `\(name)`(_ text: Swift.String) -> \(type)\n"
        }
    }
}

/// Unresolved source spelling and UTF-8 positions of @ and class/var.
public struct ObservationAttribute: Sendable, Equatable {
    public let spelling: String
    public let offset: Int
    public let declaration: Int
    public let owner: String
    public let property: String?

    public init(_ spelling: String, at offset: Int, declaration: Int, owner: String, property: String? = nil) {
        self.spelling = spelling
        self.offset = offset
        self.declaration = declaration
        self.owner = owner
        self.property = property
    }
}

/// Shared structural checks only. Never infer macro identity from an
/// import or treat ignored storage as exempt from the field restrictions.
public struct ObservationFields {
    private var names: Set<String> = ["_$observationRegistrar", "access", "withMutation", "shouldNotifyObservers"]

    public init() {}

    public static func attribute(_ spelling: String, at offset: Int, file: SourceFile,
                                 previous: String?) throws {
        guard ["ObservationIgnored", "ObservationTracked", "Observation.ObservationIgnored",
               "Observation.ObservationTracked"].contains(spelling) else {
            throw file.error(offset, "unsupported property attribute '@\(spelling)'")
        }
        if let previous {
            throw file.error(offset, "conflicting attributes '@\(previous)' and '@\(spelling)'")
        }
    }

    public mutating func check(_ name: String, at offset: Int, mutable: Bool, attribute: String?,
                               type: String?, value: NodeID?, computed: Bool, tree: FileTree) throws {
        func error(_ message: String) -> CompilerDiagnostic {
            tree.file.error(offset, "property '\(name)': \(message)")
        }
        guard names.insert(name).inserted else { throw error("duplicate or reserved observation name") }
        if let attribute, !mutable || computed {
            throw error("@\(attribute) requires a stored var")
        }
        if let type, !["Bool", "Int", "Float", "Double"].contains(type) {
            throw error("unsupported observation field type '\(type)'")
        }
        if computed { return }
        if mutable, attribute != "ObservationIgnored", attribute != "Observation.ObservationIgnored",
           !names.insert("_" + name).inserted {
            throw error("observation backing name '_\(name)' collides with another declaration")
        }
        guard var value else { throw error("missing literal default") }
        let negative = tree[value].kind == .prefix && tree.text(value) == "-"
        if negative, let operand = tree.children(value).first { value = operand }
        switch tree[value].kind {
        case .boolean where !negative && (type == nil || type == "Bool"): return
        case .integer where type != "Bool": return
        case .floating where type == nil || type == "Float" || type == "Double": return
        default: throw error("expected a compatible scalar literal default")
        }
    }
}

extension Parser {
    mutating func attributeSpelling(_ first: String) throws -> String {
        var name = first
        while try take(".") { name += "." + (try self.name().text) }
        if token.text == "(" { throw error("unsupported arguments on '@\(name)'") }
        return name
    }

    mutating func observationClass(_ attribute: (String, Int), mainActor: Int?) throws {
        var final = false
        while ["private", "fileprivate", "internal", "public", "final"].contains(token.text) {
            if token.text == "final" { final = true }
            try advance()
        }
        guard final, token.text == "class" else { throw error("@Observable requires a supported final class") }
        let keyword = token.offset
        if let mainActor { tree.recordMainActor(at: mainActor, declaration: keyword) }
        try advance()
        let owner = try name().text
        tree.recordObservation(.init(attribute.0, at: attribute.1, declaration: keyword, owner: owner))
        if token.text == "<" { throw error("unsupported generic @Observable class") }
        if token.text == ":" { throw error("unsupported inheritance or conformance on @Observable class") }
        try require("{")
        var fields = ObservationFields()
        while try !take("}") {
            var marker: (String, Int)?
            while token.text == "@" {
                let offset = token.offset
                try advance()
                let first = try name()
                let spelling = try attributeSpelling(first.text)
                try ObservationFields.attribute(spelling, at: offset, file: tree.file, previous: marker?.0)
                marker = (spelling, offset)
            }
            while ["private", "fileprivate", "internal", "public"].contains(token.text) {
                try advance()
                if try take("(") { try require("set"); try require(")") }
            }
            guard token.text == "var" || token.text == "let" else {
                throw error("unsupported @Observable member '\(token.text)'")
            }
            let declaration = token.offset
            let mutable = token.text == "var"
            try advance()
            let field = try name()
            if let marker {
                tree.recordObservation(.init(marker.0, at: marker.1, declaration: declaration,
                                             owner: owner, property: field.text))
            }
            let type = try take(":") ? try typeName() : nil
            let value = try take("=") ? try expression().id : nil
            if token.text == "," { throw error("unsupported multiple observation bindings") }
            let computed = token.text == "{"
            if computed {
                let brace = token.offset
                try advance()
                guard value == nil, mutable, !["didSet", "willSet", "get", "set", "_read", "_modify"].contains(token.text)
                else { throw tree.file.error(brace, "unsupported accessors or observers on '\(field.text)'") }
                _ = try block(opened: true)
            }
            try fields.check(field.text, at: field.offset, mutable: mutable, attribute: marker?.0,
                             type: type, value: value, computed: computed, tree: tree)
            try separator()
        }
    }
}

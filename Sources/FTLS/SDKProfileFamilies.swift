#if !os(WASI)
/// Data produced offline from the pinned SDK. Names select overload
/// families. Declaration IDs and specializations select actual calls.
struct SDKProfileFamilies: Codable, Equatable, Sendable {
    /// Keep source identifiers such as asyncLoad out of effect diagnostics.
    static func modifier(kind: String, spelling: String) -> String? {
        let word = String(spelling.filter { !$0.isWhitespace })
        if kind == "keyword" && ["async", "throws", "rethrows", "mutating", "inout"].contains(word) {
            return word
        }
        if kind == "attribute" && ["@escaping", "@autoclosure", "@Sendable", "@MainActor"].contains(word) {
            return word
        }
        return nil
    }

    struct Layout: Codable, Equatable, Sendable {
        let size, stride, alignment: Int
    }
    struct Value: Codable, Equatable, Sendable {
        let name: String
        let id: String
        var layout: Layout?
    }
    struct Parameter: Codable, Equatable, Sendable {
        let label, type: String
        let hasDefault: Bool
    }
    struct Entry: Codable, Equatable, Sendable {
        let module, owner, id, name, kind: String
        let receiver: String?
        let parameters: [Parameter]
        let result, symbol: String
    }
    let graph: String
    var values: [Value]
    let entries: [Entry]
}
#endif

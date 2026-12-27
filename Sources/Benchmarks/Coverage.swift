import Foundation

struct LinkedBody {
    let module: String
    let file: String
    let name: String
    let symbol: String
}

private struct Original: Decodable {
    let source: String
    let module: String
    let library: String
    let generated: String
    let function: String
    let firstLine: Int
    let lastLine: Int
    let implementation: String?
}

private func lineCount(_ records: [Original]) -> Int {
    // Merge overlapping ranges without expanding them into individual lines.
    var end = 0, total = 0
    for item in records.sorted(by: { $0.firstLine < $1.firstLine }) {
        total += max(0, item.lastLine - max(end, item.firstLine - 1))
        end = max(end, item.lastLine)
    }
    return total
}

/// Join a pinned extraction map to the declaration names supplied by
/// the compiler. Call this only after nm has verified every definition.
func reportCoverage(_ path: String, _ definitions: [LinkedBody]) throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let records = try JSONDecoder().decode([Original].self, from: data)
    guard !records.isEmpty else { throw Failure("empty extraction map") }
    var claimed = Set<String>()
    var rows: [String] = []
    for item in records {
        let name = item.implementation ?? item.function
        let matches = definitions.filter { body in
            body.module == item.library && body.name == name &&
                (body.file == item.generated || body.file.hasSuffix("/" + item.generated))
        }
        guard matches.count == 1, let match = matches.first, claimed.insert(match.symbol).inserted,
              item.firstLine > 0, item.lastLine >= item.firstLine, item.lastLine <= Int32.max else {
            throw Failure("invalid range or missing, duplicate or ambiguous definition for \(item.library).\(name)")
        }
        rows.append("original \(item.module) \(item.source):\(item.firstLine)-\(item.lastLine) \(item.function) \(match.symbol)")
    }
    for row in rows.sorted() { print(row) }
    let modules = Dictionary(grouping: records, by: \.module)
    for name in modules.keys.sorted() {
        let inputs = modules[name]!
        let files = Dictionary(grouping: inputs, by: \.source)
        let lines = files.values.reduce(0) { $0 + lineCount($1) }
        print("coverage module=\(name) files=\(files.count) declarations=\(inputs.count) lines=\(lines)")
    }
    print("coverage original_declarations=\(records.count) unmapped_definitions=\(definitions.count - claimed.count)")
}

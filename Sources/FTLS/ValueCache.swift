import FTLSCore

/// The symbol table alone cannot detect a change to a stored property,
/// overload, default argument, enum tag or math import. Only body edits
/// qualify. Compare UTF-8 directly to avoid hashes and Unicode normalization.
struct ValueCache {
    struct Entry {
        let range: Range<Int>
        let calls: [Int]
        let budget: Int
    }

    struct File {
        let name: String
        let text: String
        let bodies: [Range<Int>]

        init(_ tree: FileTree) {
            name = tree.file.name
            text = tree.file.source
            bodies = tree.functions.map {
                // A view's private string literals are embedded only in
                // its own getter. Include their values in the edit range.
                let first = tree.viewStrings[$0.body]?.values.map { tree[$0].offset }.min()
                let start = Int(first ?? tree[$0.body].offset)
                return start..<max(start, $0.endOffset)
            }
        }

        func compare(_ other: File, into same: inout [Bool]) -> Bool {
            guard name == other.name, bodies.count == other.bodies.count else { return false }
            var lhs = text, rhs = other.text
            return lhs.withUTF8 { a in
                rhs.withUTF8 { b in
                    var x = 0, y = 0
                    for (old, new) in zip(bodies, other.bodies) {
                        guard !old.isEmpty, !new.isEmpty, old.lowerBound >= x, new.lowerBound >= y,
                              old.upperBound <= a.count, new.upperBound <= b.count,
                              a[x..<old.lowerBound].elementsEqual(b[y..<new.lowerBound]) else { return false }
                        same.append(a[old].elementsEqual(b[new]))
                        x = old.upperBound
                        y = new.upperBound
                    }
                    return a[x...].elementsEqual(b[y...])
                }
            }
        }
    }

    let files: [File]
    let imports: [String]
    let code: EncodedFile
    let entries: [Entry]
    let optimizer: ValueOptimizer

    func compare(_ files: [File], imports: [String]) -> [Bool] {
        guard self.imports == imports else { return [] }
        return Self.compare(self.files, files, count: entries.count)
    }

    static func compare(_ previous: [File], _ files: [File], count: Int) -> [Bool] {
        guard previous.count == files.count else { return [] }
        var same: [Bool] = []
        same.reserveCapacity(count)
        for (old, new) in zip(previous, files) {
            guard old.compare(new, into: &same) else { return [] }
        }
        return same.count == count ? same : []
    }
}

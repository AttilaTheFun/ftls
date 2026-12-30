// Both parsers supply expression spans in original UTF-8 coordinates.
// Normalize only the literal segments, after the closing indentation is
// known. The existing lowering expects single-line, quoted spellings.
extension FileTree {
    public mutating func appendDelimitedString(in range: Range<Int>, pounds: Int, multiline: Bool,
                                               holes: [(range: Range<Int>, value: NodeID)]) throws -> NodeID {
        var source = file.source
        return try source.withUTF8 { bytes in
            guard range.lowerBound >= 0, range.upperBound <= bytes.count,
                  pounds >= 0, pounds <= range.count / 2 else { throw file.error(0, "invalid string range") }
            let width = pounds + (multiline ? 3 : 1)
            let start = range.lowerBound
            guard range.count >= 2 * width else { throw file.error(start, "missing string delimiter") }
            var i = start + width
            var end = range.upperBound - width
            func newline(_ p: Int) -> Bool { bytes[p] == 10 || bytes[p] == 13 }
            func space(_ p: Int) -> Bool { bytes[p] == 32 || bytes[p] == 9 }
            func afterNewline(_ p: Int) -> Int {
                p + (bytes[p] == 13 && bytes[p + 1] == 10 ? 2 : 1)
            }

            var indent = end..<end
            if multiline {
                guard i < end, newline(i) else {
                    throw file.error(i, "multiline string content must begin on a new line")
                }
                i = afterNewline(i)
                var line = end
                while line > i && space(line - 1) { line -= 1 }
                guard newline(line - 1) else {
                    throw file.error(end, "multiline string closing delimiter must begin on a new line")
                }
                indent = line..<end
                end = line == i ? i : line - 1
                if end > i && bytes[end] == 10 && bytes[end - 1] == 13 { end -= 1 }
            }

            var parts = [NodeID]()
            var text: [UInt8] = [34]
            var segment = i
            var next = 0
            var lineStart = multiline
            while i < end {
                if lineStart {
                    // A completely empty line has no indentation requirement.
                    // A whitespace-only line must still include the full prefix.
                    if !newline(i) {
                        for j in indent {
                            guard i < end, bytes[i] == bytes[j] else {
                                throw file.error(i, "indentation does not match multiline string closing delimiter")
                            }
                            i += 1
                        }
                    }
                    lineStart = false
                    if i == end { break }
                }
                if next < holes.count && holes[next].range.lowerBound == i {
                    let hole = holes[next]
                    guard hole.range.upperBound <= end, !hole.range.isEmpty else {
                        throw file.error(i, "invalid interpolation range")
                    }
                    if text.count > 1 {
                        text.append(34)
                        parts.append(append(.string, at: segment, text: String(decoding: text, as: UTF8.self)))
                        text = [34]
                    }
                    guard parts.count < 256 else { throw file.error(i, "too many interpolation segments") }
                    parts.append(append(.argument, at: i, children: [hole.value]))
                    next += 1
                    i = hole.range.upperBound
                    segment = i
                } else if newline(i) {
                    text += [92, 110] // \n
                    i = afterNewline(i)
                    lineStart = true
                } else if bytes[i] == 92 {
                    i += 1
                    var hashes = 0
                    while hashes < pounds && i + hashes < end && bytes[i + hashes] == 35 { hashes += 1 }
                    if hashes < pounds {
                        text += [92, 92]
                        continue
                    }
                    i += hashes
                    if multiline {
                        let escape = i
                        while i < end && space(i) { i += 1 }
                        if i < end && newline(i) {
                            i = afterNewline(i)
                            lineStart = true
                            continue
                        }
                        guard i == escape else { throw file.error(escape, "expected newline after escaped whitespace") }
                    }
                    guard i < end, [48, 110, 114, 116, 92, 34, 39, 117].contains(bytes[i]) else {
                        throw file.error(i, "invalid string escape")
                    }
                    text += [92, bytes[i]]
                    i += 1
                } else {
                    if bytes[i] == 34 { text.append(92) }
                    text.append(bytes[i])
                    i += 1
                }
            }
            guard next == holes.count else { throw file.error(start, "invalid interpolation range") }
            text.append(34)
            if holes.isEmpty { return append(.string, at: start, text: String(decoding: text, as: UTF8.self)) }
            if text.count > 2 { parts.append(append(.string, at: segment, text: String(decoding: text, as: UTF8.self))) }
            return append(.interpolation, at: start, children: parts)
        }
    }
}

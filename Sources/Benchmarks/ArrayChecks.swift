import Foundation

/// Exercise both sides of the Swift calling convention, including the
/// two- and three-register results of removeFirst and cleanup on nonlocal exits.
func verifyNativeArrays(_ root: URL, _ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("ArrayABI")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    let dependency = """
        @_silgen_name("ftls_test_rhs") func mark()
        public func markedMask() -> UInt8 { mark(); return 255 }
        public func stockText(_ value: String?) -> String? { value?.uppercased() }
        public func stockWords(_ values: [String]?) -> [String]? { values.map { Array($0.reversed()) } }
        public func stockBytes(_ value: [UInt8]?) -> [UInt8]? { value.map { Array($0.reversed()) } }
        public func bounced(_ value: [UInt8]) -> [UInt8] { value }
        public func mirrored(_ flags: [Bool]) -> [Bool] { Array(flags.reversed()) }
        """
    let library = """
        import StockBuffers
        struct Detail { let text: String }
        enum Element: Equatable {
            case null
            case string(String)
            case strings([String])
            case number(Int)
            var string: String? {
                if case .string(let s) = self { return s }
                return nil
            }
        }
        enum Wrapper { case detail(Detail), element(Element) }
        func element(_ value: String, _ tag: Int) -> Element {
            if tag == 0 { return .null }
            if tag == 1 { return .string(value + "!") }
            if tag == 2 { return .strings([value, value]) }
            return .number(tag)
        }
        public func sameElement(_ a: String, _ b: String, _ x: Int, _ y: Int) -> Bool {
            element(a, x) == element(b, y)
        }
        public func describe(_ value: String, _ tag: Int) -> String {
            switch element(value, tag) {
            case .null: "nil"
            case .string(let s): s
            case let .strings(names): names.joined(separator: "/")
            case .number(let n): String(n)
            }
        }
        public func elementText(_ text: String, _ tag: Int) -> String? {
            element(text, tag).string
        }
        public func nestedText(_ text: String, _ tag: Int) -> String? {
            let first = Wrapper.detail(Detail(text: text + "!"))
            let second = Wrapper.element(element(text, tag))
            guard case .detail(let record) = first, case .element(let value) = second else { return nil }
            return value.string.map { $0 + record.text }
        }
        public func capturePayload(_ text: String, _ tag: Int) -> String? {
            var input = element(text, tag)
            guard tag != 0, case let .strings(words) = input, !words.isEmpty else { return nil }
            input = .string("overwritten")
            return words[0]
        }
        public func selectPayload(_ text: String, _ tag: Int) -> String? {
            if tag > 0, case .string(let value) = element(text, tag) { return value }
            return nil
        }
        public func reverseWords(_ words: [String]?) -> [String]? { stockWords(words) }
        public func editWords(_ words: [String]) -> [String] {
            var result = words
            if result.isEmpty { return ["x"] }
            let first = result.removeFirst()
            result.append(first)
            result.insert(first + "!", at: 0)
            result[0] += first
            result[1] = result[0]
            return result
        }
        public func copies(_ value: String, _ count: Int) -> [String] {
            let prefix = ["a", "β"]
            return prefix + [String](repeating: value, count: count)
        }
        public func sameWords(_ a: [String], _ b: [String]) -> Bool { a == b }
        public func lengths(_ words: [String]) -> [Int] { words.map(\\.count) }
        public func nonempty(_ words: [String]) -> [String] {
            words.filter { !$0.isEmpty }.map(\\.self)
        }
        public func suffixed(_ words: [String]) -> [String] {
            words.compactMap { $0.isEmpty ? nil : $0 + "!" }
        }
        public func emptyCount(_ words: [String]) -> Int {
            if words.allSatisfy(\\.isEmpty) { return words.count }
            if words.contains(where: \\.isEmpty) { return words.filter(\\.isEmpty).count }
            return 0
        }
        public func formatReadings(_ values: [Int]) -> String {
            values.map { String($0) }.joined(separator: ", ")
        }
        public func combined(_ words: [String]) -> String { words.joined() }
        public func firstMatch(_ words: [String]) -> String? {
            for word in words {
                if word.isEmpty { continue }
                if word == "stop" { break }
                if word.hasPrefix("λ") { return word }
            }
            return nil
        }
        public func pair(_ input: String, _ flag: Bool, _ divisor: Int) -> String {
            let (word, n) = flag ? (input + "!", 2) : (input, 9 / divisor)
            let (_, result) = (word + input, word)
            return "\\(result) \\(n)"
        }
        public func firstPart(_ text: String, _ omit: Bool) -> String {
            String(text.split(separator: "/", omittingEmptySubsequences: omit).first ?? "fallback")
        }
        public func maybeText(_ value: String?, or backup: String?) -> String? {
            if value == nil { return stockText(backup) }
            return stockText(value)
        }
        public func maybeBytes(_ value: [UInt8]?) -> [UInt8]? {
            if value == nil { return nil }
            return stockBytes(value)
        }
        public func maybeCount(_ a: Int, _ input: [UInt8]?, _ b: String?, _ delta: Int) -> Int {
            if maybeText(b, or: nil) == nil { return a }
            let bytes = maybeBytes(input) ?? [1, 2]
            return bytes.count + delta
        }
        public func both(_ input: [UInt8]?, _ tag: String?) -> Bool {
            input != nil && tag != nil
        }
        public func copyInput(_ value: [UInt8]) -> [UInt8] { bounced(value) }
        public func reorder(_ input: [Bool]) -> [Bool] {
            var flags = mirrored(input)
            if flags.isEmpty { return [] }
            let flag = flags.removeFirst()
            flags.append(!flag)
            return flags
        }
        public func invalidUpdate(_ input: [UInt8], _ index: Int) -> [UInt8] {
            var copy = input
            copy[index] ^= markedMask()
            return copy
        }
        public func combineBytes(_ input: [UInt8], _ index: Int, _ mask: UInt8) -> [UInt8] {
            var copy = input
            copy[index] ^= mask
            return copy
        }
        public func combineWords(_ input: [Int]) -> [Int] {
            var copy = input
            copy[copy.removeFirst()] ^= input[0]
            return copy
        }
        public func mix(_ input: [UInt8], _ count: Int) -> [UInt8] {
            var a = copyInput(input)
            var b = [UInt8](repeating: 1, count: count)
            guard !a.isEmpty else { return b }
            for byte in a {
                let first = a.removeFirst()
                a.append(first ^ 1)
                for i in 0..<count {
                    var scratch = b
                    scratch[i] ^= first
                    if byte == 5 { continue }
                    if byte == 7 { break }
                    if byte == 9 { return scratch }
                    b[i] = scratch[i]
                }
            }
            if b.isEmpty { return a }
            return b
        }
        struct Envelope {
            var value: String
            var previous: String?
            init(_ text: String) {
                self.value = text + "-discarded"
                self.previous = nil
                self.value = text + "-initial"
            }
            mutating func replace(_ next: String) -> String {
                let old = value
                previous = old
                value = next
                return old
            }
            mutating func combine(_ next: String) {
                value = value + next
            }
        }
        struct Details { let name: String }
        struct Row { let details: Details; let note: String? }
        public func chainedName(_ text: String?, _ present: Bool) -> String? {
            let row: Row? = present ? Row(details: Details(name: text ?? "empty"), note: text) : nil
            return row?.note?.uppercased().lowercased()
        }
        public func chainedWords(_ words: [String]?, _ fallback: String?) -> String? {
            words?.filter { !$0.isEmpty }.joined(separator: fallback?.uppercased() ?? ",")
        }
        public func chainedItem(_ words: [String]?, _ index: Int) -> String? {
            words?[index].uppercased()
        }
        extension String {
            var nonemptyName: String? { self.isEmpty ? nil : self }
        }
        public func cleanNames(_ words: [String]?) -> [String] {
            words?.compactMap(\\.nonemptyName) ?? []
        }
        public func chainedProjection(_ words: [String]?) -> [Int] {
            words?.map(\\.count) ?? []
        }
        public func flattened(_ text: String?, _ present: Bool) -> String? {
            let row: Row? = present ? Row(details: Details(name: "fallback"), note: text) : nil
            return row?.note
        }
        public func project(_ text: String?, _ present: Bool) -> String? {
            let row: Row? = present ? Row(details: Details(name: text ?? "empty"), note: text) : nil
            return row.map(\\.details.name)
        }
        public func extractNote(_ text: String?, _ present: Bool) -> String? {
            let row: Row? = present ? Row(details: Details(name: "row"), note: text) : nil
            return row.flatMap(\\.note)
        }
        public func snapshotFilter(_ input: [Int]) -> [Int] {
            var working = input
            return working.filter({ working.removeFirst() == $0 })
        }
        public func selected(_ input: [Int], _ threshold: Int) -> [Int] {
            input.filter { value in value > threshold }.map(\\.self)
        }
        public func truth(_ flags: [Bool]) -> Int {
            let all = flags.allSatisfy(\\.self)
            let some = flags.contains(where: \\.self)
            return flags.filter(\\.self).count + (all ? 1000 : 0) + (some ? 100 : 0)
        }
        public func positive(_ bytes: [UInt8]) -> [Int] {
            bytes.compactMap({ $0 > 0 ? Int($0) : nil })
        }
        enum RouteKind: String {
            case local
            case hosted = "remote-💻-connection"
            init?(wire: String) {
                switch wire {
                case "here": self = .local
                case "there": self = .hosted
                default: self.init(rawValue: wire)
                }
            }
        }
        struct Request {
            let payload: Payload
            struct Payload {
                let name: String
                let data: [String]
                init?(text: String, accept: Bool) {
                    self.name = text + "!"
                    guard accept else { return nil }
                    self.data = [text]
                    if text.isEmpty { return nil }
                }
            }
        }
        extension Request.Payload {
            init?(_ text: String) { self.init(text: text, accept: text != "skip") }
        }
        public func parseRoute(_ text: String) -> String? {
            guard let kind = RouteKind(wire: text) else { return nil }
            return kind.rawValue
        }
        public func parseName(_ text: String) -> String? {
            Request.Payload(text)?.name
        }
        public func walk(_ words: [String]) -> String {
            var pending = words
            var result = ""
            while let item = pending.first, !item.isEmpty {
                pending.removeFirst()
                if item == "stop" { break }
                else if item == "skip" { continue }
                result += item
            }
            return result
        }
        struct Contact {
            private let raw: String
            init(_ text: String) { raw = text }
            private static func head(_ text: String) -> String {
                switch text {
                case "é":
                    let result = "matched"
                    return result
                default:
                    return text
                }
            }
        }
        extension Contact {
            func parts() -> String? {
                guard let at = raw.firstIndex(of: "@") else { return nil }
                if at == raw.startIndex { return String(raw[...at]) }
                let left = Contact.head(String(raw[..<at]))
                return left + ":" + String(raw[raw.index(after: at)...])
            }
        }
        public func separate(_ text: String) -> String? { Contact(text).parts() }
        struct Catalog {
            static let base = 11
            static let prefix: String = "marker"
            var names: [String] = []
            var revision: Int = 3
            let seed: Int = 8
            init(_ list: [String]) {
                self.names = list
                revision += seed
            }
        }
        public func match(_ names: [String], for minimum: Int) -> String? {
            let catalog = Catalog(names)
            if catalog.revision != Catalog.base || Catalog.prefix.isEmpty { return nil }
            return catalog.names.first { $0.count >= minimum }
        }
        func labels(_ value: String) -> (name: String, extra: String?) {
            if value.isEmpty { return (value, nil) }
            return (value + "!", value)
        }
        func labelPair(_ value: String) -> (first: String, last: String)? {
            guard !value.isEmpty else { return nil }
            let (name, extra) = labels(value)
            return (name, extra ?? "unused")
        }
        public func combineLabels(_ value: String) -> String {
            guard let result = labelPair(value) else { return "empty" }
            return result.first + result.1
        }
        public func wordLength(_ input: [String], _ seed: Int) -> Int {
            input.reduce(seed) { $0 + $1.count }
        }
        public func lastWord(_ input: [String]) -> String? {
            var found: String?
            for word in input where !word.isEmpty { found = word }
            return found
        }
        public func firstWord(_ input: [String]) -> Int {
            input.firstIndex(where: { !$0.isEmpty }) ?? -1
        }
        public func firstSmall(_ input: [Int]) -> Int {
            input.first(where: { value in 12 / value > 3 }) ?? -1
        }
        public func firstTrue(_ input: [Bool]) -> Bool {
            input.first(where: \\.self) ?? false
        }
        public func hasSmall(_ input: [Int]) -> Bool {
            if input.contains(where: { value in 12 / value > 3 }) { return true }
            return false
        }
        public func allLarge(_ input: [Int]) -> Bool {
            input.allSatisfy { 12 / $0 <= 3 }
        }
        public func keepUnicode(_ input: [UInt8], _ suffix: String) -> [UInt8] {
            input.filter { ("λ" + suffix).count == Int($0) }
        }
        public func nestedMutation(_ text: String) -> String? {
            var box = Envelope(text)
            box.combine(box.replace(text + "-next"))
            return box.previous.map { $0 + box.value }
        }
        public func mapped(_ a: String?, _ suffix: String) -> String? {
            a.map { $0 + suffix }.flatMap { value in value.isEmpty ? nil : value }
        }
        public func bumped(_ a: [UInt8], _ delta: Int) -> [Int] {
            a.map { Int($0) + delta }
        }
        public func readOrder(_ input: [Int], _ i: Int) -> Int {
            var a = input
            let x = a[0] + a[i] + a.count
            let y = a[a.removeFirst()]
            return x + y + a.count
        }
        public func rotate(_ input: [Int]) -> [Int] {
            var output = input
            if output.isEmpty { return output }
            let first = output.removeFirst()
            output.append(first)
            return output
        }
        public func equal(_ a: [UInt8], _ b: [UInt8]) -> Bool { a == b }
        public func forward(_ input: [Int]) -> [Int] { rotate(input) }
        public func advanced(_ a: [Int], _ flag: Bool) -> [Int] {
            var b = flag ? forward(a) : a
            b = Array(b.dropFirst()) + [a.count]
            b.insert(7, at: 0)
            return b
        }
        public func choose(_ n: Int, _ a: [Int]) -> [Int] {
            switch n {
            case 0: []
            case 1: a
            default: advanced(advanced(a, true), false)
            }
        }
        public func inspect(_ input: [UInt8]) -> Int {
            if !equal(copyInput(input), copyInput(input)) { return -1 }
            if input.isEmpty || copyInput(input).count == 0 { return 0 }
            let alias = input
            for byte in input {
                let temporary = alias
                if byte == 9 { return temporary.count }
            }
            return 0
        }
        """
    let host = """
        import Buffers
        import Foundation
        @_silgen_name("ftls_test_rhs")
        public func mark() { FileHandle.standardOutput.write(Data("rhs".utf8)) }
        if CommandLine.arguments.count == 2 {
            print(invalidUpdate([1], Int(CommandLine.arguments[1])!))
            exit(1)
        }
        let long = String(repeating: "λ📱", count: 128)
        for text in ["", "abc", "📱", long] {
            for tag in 0...4 {
                let expected = ["nil", text + "!", text + "/" + text, "3", "4"]
                precondition(describe(text, tag) == expected[tag])
                let result: String? = tag == 1 ? text + "!" : nil
                precondition(elementText(text, tag) == result)
                precondition(selectPayload(text, tag) == result)
                precondition(nestedText(text, tag) == result.map { $0 + $0 })
                precondition(capturePayload(text, tag) == (tag == 2 ? text : nil))
                for other in 0...4 {
                    precondition(sameElement(text, text, tag, other) == (tag == other))
                    let equal = tag == other && tag != 1 && tag != 2
                    precondition(sameElement(text, text + "x", tag, other) == equal)
                }
            }
        }
        precondition(chainedItem(nil, -1) == nil)
        precondition(chainedWords(nil, long) == nil)
        precondition(chainedProjection(nil) == [] && cleanNames(nil) == [])
        precondition(reverseWords(nil) == nil)
        precondition(copies(long, 3) == ["a", "β", long, long, long])
        for words in [[], [""], [long], ["", long, ""], ["é", "", "λ", long], ["stop", long], ["a", "b"]] {
            precondition(chainedProjection(words) == words.map(\\.count))
            for i in words.indices {
                precondition(chainedItem(words, i) == words[i].uppercased())
            }
            for fallback: String? in [nil, "", "ß", long] {
                let expected = words.filter { !$0.isEmpty }.joined(separator: fallback?.uppercased() ?? ",")
                precondition(chainedWords(words, fallback) == expected)
            }
            let saved = words.map { $0 }
            precondition(reverseWords(words) == Array(words.reversed()))
            precondition(sameWords(words, saved) && !sameWords(words, words + [""]))
            precondition(combined(words) == words.joined())
            precondition(cleanNames(words) == words.filter { !$0.isEmpty })
            precondition(nonempty(words) == words.filter { !$0.isEmpty })
            precondition(lengths(words) == words.map(\\.count))
            precondition(suffixed(words) == words.compactMap { $0.isEmpty ? nil : $0 + "!" })
            precondition(emptyCount(words) == words.filter(\\.isEmpty).count)
            precondition(firstMatch(words) == words.prefix { $0 != "stop" }.first { $0.hasPrefix("λ") })
            var expected = saved
            if expected.isEmpty { expected = ["x"] }
            else {
                let first = expected.removeFirst()
                expected.append(first)
                expected.insert(first + "!" + first, at: 0)
                expected[1] = expected[0]
            }
            precondition(editWords(words) == expected && words == saved)
        }
        for input in [[], [1, 2], Array(-32...32), [Int.min, Int.max]] {
            precondition(formatReadings(input) == input.map { String($0) }.joined(separator: ", "))
            precondition(snapshotFilter(input) == input)
            precondition(selected(input, 1) == input.filter { $0 > 1 })
        }
        for flags in [[], [true], [false], [true, false, true]] {
            let all = flags.allSatisfy(\\.self)
            let some = flags.contains(where: \\.self)
            let count = flags.filter(\\.self).count
            precondition(truth(flags) == count + (all ? 1000 : 0) + (some ? 100 : 0))
        }
        precondition(positive([0, 1, 0, 2, 255, 0]) == [1, 2, 255])
        precondition(positive([]).isEmpty && positive([0, 0]).isEmpty)
        precondition(separate("") == nil && separate("missing") == nil)
        precondition(separate("@host") == "@" && separate("user@") == "user:")
        precondition(separate("e\\u{301}@host") == "matched:host")
        precondition(separate("é@host") == "matched:host")
        precondition(separate("🧑🏽‍💻@" + long) == "🧑🏽‍💻:" + long)
        precondition(parseRoute("local") == "local" && parseRoute("here") == "local")
        precondition(parseRoute("there") == "remote-💻-connection")
        precondition(parseRoute("remote-💻-connection") == "remote-💻-connection")
        precondition(parseRoute("wrong") == nil && parseRoute("") == nil)
        precondition(parseName("skip") == nil && parseName("") == nil && parseName(long) == long + "!")
        precondition(walk([]) == "" && walk(["", long]) == "")
        precondition(walk([long, "skip", long, "stop", "trailing"]) == long + long)
        precondition(combineLabels("") == "empty" && combineLabels(long) == long + "!" + long)
        precondition(wordLength(["abc", "🇺🇸", long], 11) == long.count + 15 && wordLength([], 2) == 2)
        precondition(lastWord(["abc", "", long, ""]) == long && lastWord([""]) == nil)
        precondition(firstWord(["", "", long, "more"]) == 2 && firstWord([""]) == -1)
        precondition(firstSmall([4, 2, 0]) == 2 && firstSmall([6, 4]) == -1 && firstSmall([]) == -1)
        precondition(firstTrue([false, true]) && !firstTrue([]) && !firstTrue([false]))
        let longName = String(repeating: "台", count: 130)
        precondition(match(["", "short", longName, "other"], for: 7) == longName)
        precondition(match([], for: 0) == nil && match(["short"], for: 6) == nil)
        precondition(hasSmall([4, 2, 0]) && !hasSmall([6, 4]) && !hasSmall([]))
        precondition(!allLarge([4, 2, 0]) && allLarge([6, 4]) && allLarge([]))
        precondition(keepUnicode([0, 1, 2, 1], "") == [1, 1])
        precondition(keepUnicode([0, 129, 2, 129], String(repeating: "📱", count: 128)) == [129, 129])
        for text: String? in [nil, "", String(repeating: "📱", count: 128)] {
            precondition(chainedName(text, false) == nil)
            precondition(chainedName(text, true) == text?.uppercased().lowercased())
            precondition(flattened(text, true) == text && flattened(text, false) == nil)
            precondition(project(text, true) == (text ?? "empty"))
            precondition(project(text, false) == nil)
            precondition(extractNote(text, true) == text)
            precondition(extractNote(text, false) == nil)
        }
        @inline(never) func address(_ input: [UInt8]) -> UInt {
            input.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress!) }
        }
        for input in ["", "/", "//", "📱/é", "//β/γ", String(repeating: "ßλ", count: 79)] {
            precondition(pair(input, true, 0) == input + "! 2")
            precondition(pair(input, false, 3) == input + " 3")
            for omit in [true, false] {
                let first = input.split(separator: "/", omittingEmptySubsequences: omit).first
                precondition(firstPart(input, omit) == String(first ?? "fallback"))
            }
        }
        for text: String? in [nil, "", "👍", String(repeating: "ßλ", count: 79)] {
            if let text {
                precondition(nestedMutation(text) == text + "-initial" + text + "-next" + text + "-initial")
            }
            for suffix in ["", "📱"] {
                precondition(mapped(text, suffix) == text.map { $0 + suffix }.flatMap { $0.isEmpty ? nil : $0 })
            }
            for bytes: [UInt8]? in [nil, [], [0], Array(0...255)] {
                precondition(maybeBytes(bytes) == bytes.map { Array($0.reversed()) })
                precondition(maybeText(text, or: nil) == text?.uppercased())
                precondition(maybeText(nil, or: text) == text?.uppercased())
                precondition(both(bytes, text) == (bytes != nil && text != nil))
                precondition(maybeCount(41, bytes, text, 4) == (text == nil ? 41 : (bytes?.count ?? 2) + 4))
            }
        }
        for k in 0..<32 {
            let input = (0..<k).map { UInt8(truncatingIfNeeded: $0 * (k + 1)) }
            precondition(bumped(input, k) == input.map { Int($0) + k })
            let flags = input.map { $0 % 5 == 2 }
            print(reorder(flags))
            let original = input.map { $0 }
            for count in 0..<12 {
                let output = mix(input, count)
                precondition(input == original)
                print(output)
            }
            let words = [Int.min, -k, Int.max] + Array(0..<k)
            print(choose(k, words), advanced(words, false), advanced([], true))
            precondition(forward(words) == Array(words.dropFirst()) + [.min])
            precondition(equal(input, original) && !equal(input, input + [1]))
        }
        let shared: [UInt8] = [0, 1, 254, 255]
        for i in shared.indices {
            for mask in UInt8.min...UInt8.max {
                var expected = shared
                expected[i] ^= mask
                precondition(combineBytes(shared, i, mask) == expected)
                precondition(shared == [0, 1, 254, 255])
            }
        }
        precondition(combineWords([1, 7, Int.min]) == [7, Int.min ^ 1])
        precondition(readOrder([1, 7, 9], 2) == 24)
        precondition(forward([]).isEmpty)
        // With no outstanding borrows, Swift should keep the backing
        // storage when mutating a uniquely owned, nonempty native array.
        var buffer = [UInt8](repeating: 9, count: 1024)
        let initial = address(buffer)
        for _ in 0..<10000 { precondition(inspect(buffer) == 1024) }
        buffer[0] = 42
        precondition(address(buffer) == initial)
        #if os(Linux)
        // A leaked 32 KiB buffer per pass retains at least 32 MiB.
        // Warm the allocator and touch the results before sampling RSS.
        func residentKiB() throws -> Int {
            let status = try String(contentsOfFile: "/proc/self/status", encoding: .utf8)
            let row = status.split(separator: "\\n").first { $0.hasPrefix("VmRSS:") }!
            return Int(row.split(whereSeparator: { $0.isWhitespace })[1])!
        }
        @inline(never) func stress(_ n: Int) -> Int {
            var sum = 0
            let large = String(repeating: "x", count: 32768)
            for i in 0..<n {
                let item = "λ" + large + String(i)
                let texts = ["", item, "stop"]
                sum &+= chainedWords(texts, item)!.utf8.count
                sum &+= flattened(item, true)!.utf8.count
                sum &+= describe(item, 1).utf8.count
                sum &+= capturePayload(item, 2)!.utf8.count
                sum &+= selectPayload(item, 1)!.utf8.count
                sum &+= nestedText(item, 1)!.utf8.count
                sum &+= firstMatch(texts)!.utf8.count
                sum &+= parseName(item)!.utf8.count
                sum &+= walk([item, "stop"]).utf8.count
                sum &+= match(texts, for: 100)!.utf8.count
                sum &+= match(texts, for: 65536)?.utf8.count ?? 0
                sum &+= editWords(texts)[0].count
                sum &+= suffixed(texts)[0].count
                sum &+= cleanNames(texts)[0].utf8.count
                sum &+= nonempty(texts)[0].count
                sum &+= emptyCount(texts)
                sum &+= nestedMutation(large)!.utf8.count
                let words = [Int](repeating: i, count: 4096)
                let x = choose(i % 2 + 1, words)
                let y = advanced(words, i % 2 == 0)
                let z = mix([9], 32768)
                sum &+= x[0] &+ y[0] &+ Int(z[0])
            }
            return sum
        }
        print(stress(128))
        let before = try residentKiB()
        print(stress(1024))
        let growth = try residentKiB() - before
        precondition(growth < 16 * 1024, "array stress RSS grew by \\(growth) KiB")
        #endif
        """
    try dependency.write(toFile: path("StockBuffers.swift"), atomically: true, encoding: .utf8)
    try library.write(toFile: path("Buffers.swift"), atomically: true, encoding: .utf8)
    try host.write(toFile: path("main.swift"), atomically: true, encoding: .utf8)
    let app = path("app")
    try run(["swiftc", "-parse-as-library", "-module-name", "StockBuffers", "-swift-version", "6", "-enable-library-evolution",
             "-emit-module-path", path("StockBuffers.swiftmodule"),
             "-emit-module-interface-path", path("StockBuffers.swiftinterface"),
             "-c", path("StockBuffers.swift"), "-o", path("StockBuffers.o")])
    try run(["swiftc", "-parse-as-library", "-I", dir.path, "-module-name", "Buffers",
             "-emit-module-path", path("Buffers.swiftmodule"), "-c", path("Buffers.swift"), "-o", path("Stock.o")])
    // One stock binary interface serves both the reference and FTLS object.
    let hostArgs = ["-I", dir.path, path("StockBuffers.o"), path("main.swift"), "-o", app]
    try linkNative(["swiftc", path("Stock.o")] + hostArgs)
    // A bad index must trap, but only after the right operand runs.
    // A separate process lets the test observe the write and the trap.
    func checkTraps() throws {
        for index in ["-1", "1"] {
            let child = Process(), output = Pipe()
            child.executableURL = URL(fileURLWithPath: app)
            child.arguments = [index]
            child.environment = ProcessInfo.processInfo.environment.merging(["SWIFT_BACKTRACE": "disable"]) { _, v in v }
            child.standardOutput = output
            child.standardError = FileHandle.nullDevice
            try child.run()
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            guard bytes == Data("rhs".utf8), child.terminationReason == .uncaughtSignal,
                  [SIGILL, SIGTRAP].contains(child.terminationStatus) else {
                throw Failure("expected one RHS evaluation then a bounds trap for index \(index)")
            }
        }
    }
    try checkTraps()
    let reference = try run([app])
    for mode in ["-Onone", "-O"] {
        try run([driver, "-module-name", "Buffers", "--ftls-runtime", "--fast", mode,
                 "--ftls-import", path("StockBuffers.swiftinterface"),
                 "-c", path("Buffers.swift"), "-o", path("Buffers.o")])
        // The symbol table lists every declared runtime import. Inspect
        // actual call relocations to distinguish the selected operations.
        #if os(macOS)
        let relocations = try run(["xcrun", "llvm-objdump", "-r", path("Buffers.o")])
        #else
        let relocations = try run(["objdump", "-r", path("Buffers.o")])
        #endif
        for helper in ["ftls1_bytes_xor", "ftls1_ints_xor"] {
            guard relocations.contains(helper) == (mode == "-O") else {
                throw Failure("unexpected array helper selection for \(helper) in \(mode)")
            }
        }
        try linkNative(["swiftc", mode, root.appendingPathComponent("Sources/FTLSRuntime/Arrays.swift").path,
                 root.appendingPathComponent("Sources/FTLSRuntime/Strings.swift").path,
                 path("Buffers.o")] + hostArgs)
        try checkTraps()
        guard try run([app]) == reference else { throw Failure("array result differs in \(mode)") }
    }
    print("Array ABI, iteration, copy-on-write and cleanup checks passed")
}

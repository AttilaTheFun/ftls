import Measurements
import Report
import Testing

@Test func mixedModules() {
    #expect(distance(4, speed: 3) == 720)
    #expect(reached(600, after: 2))
    #expect(!reached(601, after: 2))
}

@Test func mixedArrays() {
    let input = Array(-64...64)
    #expect(samples(input, offset: 3) == Array(-61...67))
    #expect(shifted(input) == Array(-60...67) + [-61])
    #expect(shifted([]).isEmpty)
    #expect(input == Array(-64...64))
}

@Test func roundTripThroughStockDependency() {
    #expect(summary([]) == "")
    let values = Array(-64...64)
    #expect(summary(values) == (-63...65).map { String($0) }.joined(separator: ", "))
    #expect(values == Array(-64...64))
}

@Test func importedStringArray() {
    for values in [[], [0], [Int.min, -1, Int.max], Array(-64...64)] {
        #expect(readingNames(values) == values.map { String($0) })
        #expect(joinedReadings(values) == render(values, offset: 0))
    }
}

@Test func importedNamespace() {
    #if os(Linux)
    #expect(String(reflecting: DisplayName.self) == "Measurements.DisplayName")
    #expect(_typeByName(_mangledTypeName(DisplayName.self)!) == DisplayName.self)
    #endif
    let long = String(repeating: "Swift 🛰", count: 10)
    for suffix: String? in [nil, "", "2", long] {
        let expected = suffix.map { $0.isEmpty ? long : "\(long) (\($0))" } ?? long
        #expect(DisplayName.format(title: long, suffix: suffix) == expected)
        #expect(caption(long, extra: suffix) == expected)
    }
}

#if os(Linux)
import Foundation
import WireValues

@Test func importedEnumWitnesses() throws {
    let sources = Array(ReadingSource.allCases)
    #expect(sources == [.local, .remote, .archive])
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    let wire = try encoder.encode(sources)
    #expect(String(decoding: wire, as: UTF8.self) == #"["local","other-device","archive"]"#)
    let decoded = try decoder.decode([ReadingSource].self, from: wire)
    #expect(Set(sources + decoded).count == 3)
    let labels = [ReadingSource.remote: "device"]
    #expect(labels[decoded[1]] == "device")
    do {
        _ = try decoder.decode([String: [ReadingSource]].self, from: Data(#"{"items":["bad"]}"#.utf8))
        Issue.record("invalid enum case decoded")
    } catch DecodingError.dataCorrupted(let context) {
        #expect(context.codingPath.count == 2)
        #expect(context.codingPath.first?.stringValue == "items")
        #expect(context.codingPath.last?.intValue == 0)
    }
}
#endif

#if os(Linux)
@Test func importedKeyedRecords() throws {
    @inline(never) func check<T: Codable & Equatable>(_ value: T, _ wire: String, _ count: Int) throws {
        #expect(MemoryLayout<T>.size == count * 8)
        #expect(MemoryLayout<T>.alignment == 8)
        #expect(MemoryLayout<T?>.size == count * 8 + 1)
        #expect(Mirror(reflecting: value).children.count == count)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(value)
        #expect(String(decoding: encoded, as: UTF8.self) == wire)
        let copy = try JSONDecoder().decode(T.self, from: encoded)
        #expect(copy == value)
        let items: [T??] = [nil, .some(nil), .some(.some(copy))]
        guard case .none = items[0], case .some(.none) = items[1], case .some(.some(let last)) = items[2] else {
            Issue.record("nested Optional layout")
            return
        }
        #expect(last == value)
    }
    try check(Count(value: -2), #"{"value":-2}"#, 1)
    var size = Dimensions(columns: 6, rows: 10)
    let original = size
    size.rows += 3
    #expect(size.rows == 13 && original.rows == 10)
    #expect(size != original)
    #expect(Set([size, original, size]).count == 2)
    #expect([size: 1][Dimensions(columns: 6, rows: 13)] == 1)
    try check(size, #"{"columns":6,"rows":13}"#, 2)
    try check(Triple(a: 1, b: 2, c: 3), #"{"a":1,"b":2,"c":3}"#, 3)
    let bounds = Bounds(left: -2, top: 5, right: 20, bottom: 4)
    try check(bounds, #"{"bottom":4,"left":-2,"right":20,"top":5}"#, 4)
    #expect(bounds != Bounds(left: -2, top: 5, right: 20, bottom: 7))
    do {
        _ = try JSONDecoder().decode([Dimensions].self, from: Data(#"[{"columns":6}]"#.utf8))
        Issue.record("missing key accepted")
    } catch DecodingError.keyNotFound(let key, let context) {
        #expect(key.stringValue == "rows")
        #expect(context.codingPath.last?.intValue == 0)
    }
}
#endif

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

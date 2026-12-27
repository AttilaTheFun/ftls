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

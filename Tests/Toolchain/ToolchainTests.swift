import Measurements
import Report
import Testing

@Test func mixedModules() {
    #expect(distance(4, speed: 3) == 720)
    #expect(reached(600, after: 2))
    #expect(!reached(601, after: 2))
}

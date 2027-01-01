@testable import FTLS
import Testing

#if !os(WASI)
private func direct(_ bytes: [UInt8]) throws {
    try SDKLeafCheck.check(bytes[...], inputs: 2, resultFields: 0)
}

private func record(_ bytes: [UInt8]) throws {
    try SDKLeafCheck.check(bytes[...], inputs: 2, resultFields: 2)
}

private let first: [UInt8] = [0x20, 0, 0x20, 1, 0x39, 3, 0]
private let second: [UInt8] = [0x20, 0, 0x20, 2, 0x39, 3, 8]

@Test func sdkLeafControlFlow() throws {
    let compare: [UInt8] = [0x20, 0, 0x20, 1, 0x61]
    try direct([0] + compare + [0x0b])
    try direct([0, 2, 0x40] + compare + [0x0d, 0, 0, 0x0b, 0x41, 0, 0x0b])
    try record([0, 2, 0x40, 0x41, 0, 0x0d, 0, 0x0b] + second + first + [0x0b])
    let invalid: [[UInt8]] = [
        [0x10, 0], [0x11, 0, 0], [0x23, 0], [0x24, 0], [3, 0x40, 0x0b],
        [0x41, 0, 0x0d, 0], [0x41, 0, 0x2b, 3, 0], [0x41, 0, 0x20, 0, 0x39, 3, 0],
        [0x20, 2, 0x21, 3], [0x20, 4], [0x20, 0, 0x45], [0x61], [0x44, 0],
    ]
    for prefix in invalid {
        #expect(throws: SDKLeafCheck.Failure.self) { try direct([0] + prefix + compare + [0x0b]) }
    }
    for lane: UInt8 in [2, 3] {
        #expect(throws: SDKLeafCheck.Failure.self) { try direct([0, 0x20, lane, 0x0b]) }
    }
}

@Test func sdkLeafResultStorage() throws {
    let valid = [0] + first + second + [0x0b]
    try record(valid)
    for n in valid.indices {
        #expect(throws: SDKLeafCheck.Failure.self) { try record(Array(valid.prefix(n))) }
    }
    let invalid: [[UInt8]] = [
        first, first + first, first + second + second,
        first + [0x20, 0, 0x20, 1, 0x39, 3, 16],
        first + [0x20, 0, 0x20, 1, 0x39, 3, 7],
        first + [0x20, 0, 0x20, 1, 0x39, 2, 8],
        first + [0x20, 0, 0x20, 1, 0x36, 3, 8],
        first + [0x20, 1, 0x20, 2, 0x39, 3, 8],
        [0x41, 0, 0x21, 0] + first + second,
        [0x0f] + first + second, [0x00] + first + second,
        [2, 0x40, 0x41, 0, 0x0d, 0] + first + second + [0x0b],
        first + [0x0f] + second, first + second + [0x00],
    ]
    for body in invalid {
        #expect(throws: SDKLeafCheck.Failure.self) { try record([0] + body + [0x0b]) }
    }
}
#endif

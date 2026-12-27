// Link with the generated declarations and FTLS object for ControlsBodies.swift.
// This recording host tests the native body without building the Isomer graph.
@MainActor final class Recorder {
    var bits = 0
    var bytes: [UInt8] = []
    var titles: [String] = []
    var slots: [Int] = []
    var disabled: [Bool] = []
    var key = ""
    var parts: [String] = []
    var operations: [String] = []

    func consume() -> String {
        defer { bytes.removeAll(keepingCapacity: true) }
        return String(decoding: bytes, as: UTF8.self)
    }

    func toggle(_ index: Int) {
        if !disabled[index] { bits ^= 1 << slots[index] }
    }

    func render() {
        titles = []
        slots = []
        disabled = []
        key = ""
        parts = []
        operations = []
        ftlsBodyToggleStory(1)
        precondition(slots == [0, 1, 2] && disabled == [false, false, true])
        precondition(titles == ["Wi-Fi", "Bluetooth", "Airplane mode (disabled)"])
        let wifi = bits & 1 != 0 ? "on" : "off"
        let bluetooth = bits & 2 != 0 ? "on" : "off"
        precondition(key == "Wi-Fi \(wifi), Bluetooth \(bluetooth)" && parts == [wifi, bluetooth])
        precondition(bytes.isEmpty && operations == ["stack", "begin", "endKey", "font", "color", "end"])
    }
}

let recorder = Recorder()
@MainActor func host(_ id: UInt) -> Recorder {
    precondition(id == 1)
    return recorder
}

@MainActor @_silgen_name("ftls_view1_bytes")
public func bytes(_ id: UInt, _ a: UInt64, _ b: UInt64, _ count: Int) {
    precondition((1...16).contains(count))
    for i in 0..<count {
        host(id).bytes.append(UInt8(truncatingIfNeeded: (i < 8 ? a : b) >> ((i % 8) * 8)))
    }
}

@MainActor @_silgen_name("ftls_view1_stack")
public func stack(_ id: UInt, _ horizontal: Bool, _ alignment: Int, _ spaced: Bool, _ spacing: Double) {
    precondition(!horizontal && alignment == 1 && spaced && spacing == 12)
    host(id).operations.append("stack")
}
@MainActor @_silgen_name("ftls_view1_end")
public func end(_ id: UInt) { host(id).operations.append("end") }

@MainActor @_silgen_name("ftls_view1_toggleTitle")
public func toggleTitle(_ id: UInt, _ slot: Int) {
    title(id)
    toggleLabel(id, slot)
}
@MainActor @_silgen_name("ftls_view1_labelTitle")
public func title(_ id: UInt) {
    let r = host(id)
    r.titles.append(r.consume())
}
@MainActor @_silgen_name("ftls_view1_label")
public func label(_ id: UInt) { precondition(host(id).consume() == "antenna.radiowaves.left.and.right") }
@MainActor @_silgen_name("ftls_view1_toggleLabel")
public func toggleLabel(_ id: UInt, _ slot: Int) {
    host(id).slots.append(slot)
    host(id).disabled.append(false)
}
@MainActor @_silgen_name("ftls_view1_disabled")
public func disabled(_ id: UInt, _ value: Bool) {
    let r = host(id)
    r.disabled[r.slots.count - 1] = value
}
@MainActor @_silgen_name("ftls_view1_readBool")
public func readBool(_ id: UInt, _ slot: Int) -> Bool { host(id).bits & (1 << slot) != 0 }

@MainActor @_silgen_name("ftls_view1_beginKey")
public func begin(_ id: UInt) { host(id).operations.append("begin") }
@MainActor @_silgen_name("ftls_view1_keyLiteral")
public func literal(_ id: UInt) {
    let r = host(id)
    r.key += r.consume()
}
@MainActor @_silgen_name("ftls_view1_keyString")
public func value(_ id: UInt) {
    let r = host(id)
    let value = r.consume()
    r.parts.append(value)
    r.key += value
}
@MainActor @_silgen_name("ftls_view1_endKey")
public func endKey(_ id: UInt) { host(id).operations.append("endKey") }
@MainActor @_silgen_name("ftls_view1_font")
public func font(_ id: UInt, _ tag: Int) {
    precondition(tag == 8)
    host(id).operations.append("font")
}
@MainActor @_silgen_name("ftls_view1_color")
public func color(_ id: UInt, _ tag: Int) {
    precondition(tag == 1)
    host(id).operations.append("color")
}

for initial in 0..<8 {
    recorder.bits = initial
    recorder.render()
    for index in 0..<3 {
        recorder.toggle(index)
        precondition(recorder.bits == initial ^ (index == 2 ? 0 : 1 << index))
        recorder.render()
        recorder.toggle(index)
        precondition(recorder.bits == initial)
    }
}
print("ToggleStory recording host passed 8 states and 24 simulated actions")

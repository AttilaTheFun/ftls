infix operator <+>

struct Counter: Equatable {
    var value: Int32
    let delta: Int32

    mutating func advance() -> Int32 {
        value += delta
        return value
    }
}

extension Counter {
    static var unit: Self { Self(value: 0, delta: 1) }

    static func <+> (a: Self, b: Self) -> Self {
        Self(value: a.value + b.value, delta: a.delta + b.delta)
    }

    static func doubled(_ x: Int32) -> Int32 { x * 2 }
    func adding(_ x: Int32) -> Self { Self(value: value + x, delta: delta) }
}

struct Box {
    var counter: Counter
    let weight: Double

    init(_ counter: Counter, weight: Double = 0.5) {
        self.counter = counter
        self.weight = weight
    }
}

func selectValue(_ x: Int32) -> Int32 { x }
func selectValue(_ x: Counter) -> Int32 { x.value }

func valueProbe(_ n: Int32) -> Int32 {
    var box = Box(Counter(value: n, delta: 3))
    let before = box
    let next = box.counter.advance()
    let sum = box.counter <+> Counter.unit
    if before.counter == sum || box.weight != 0.5 { return -1 }
    let another = sum.adding(Counter.doubled(next))
    var lanes = SIMD4<Int32>(repeating: n) &+ [1, 2, 3, 4]
    lanes[2] = before.counter.value
    return selectValue(another) + selectValue(lanes.z) + box.counter.value
}

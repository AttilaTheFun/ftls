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

// A custom witness must also apply inside synthesized and optional equality.
struct Key: Equatable {
    var a, b: Int32
    static func == (l: Key, r: Key) -> Bool { l.a == r.a }
}

struct Holder: Equatable {
    var key: Key
}

struct State {
    var value: Int32
    mutating func up() -> Int32 { value += 10; return 1 }
    mutating func add(_ n: Int32) -> Int32 { value += n; return value }
    func plus(_ n: Int32) -> Int32 { value + n }
}

struct Replacement {
    let amount: Int32
    mutating func replace() -> Int32 {
        self = Replacement(amount: amount + 10)
        return 1
    }
}

func semanticsProbe(_ test: Int32, _ n: Int32) -> Int32 {
    let a = Key(a: n, b: 2)
    let b = Key(a: n, b: 3)
    if test == 0 { return a != b ? 1 : 0 }
    if test == 1 { return Holder(key: a) == Holder(key: b) ? 1 : 0 }
    let x: Key? = a
    let y: Key? = b
    if test == 2 { return x == y ? 1 : 0 }
    let z: Key? = nil
    if test == 3 { return x != z ? 1 : 0 }
    if test == 4 { return z == z ? 1 : 0 }
    var c = State(value: n)
    if test == 5 { c.value += c.up(); return c.value }
    if test == 6 { return c.plus(c.up()) }
    if test == 7 {
        var v = Replacement(amount: n)
        return v.amount + v.replace()
    }
    if test == 8 { return c.add(c.add(1)) }
    if test == 10 { return localLoop(n) }
    if test == 11 { return nestedLocals(n) }
    if test == 12 { return delayedVector(n) }
    if test == 13 { return delayedVector(-n) }
    if !optionalLoop() { return -1 }
    let uncomparable: State? = c
    return uncomparable == nil ? 1 : 0
}

// A saved optional must survive a write to the original and a call.
func observed(_ x: SIMD4<Float>?) -> Float {
    if x == nil { return -1 }
    return x!.sum()
}

func optionalLoop() -> Bool {
    var a: SIMD4<Float>? = nil
    var i: Int32 = 0
    var expected: Float = -1
    while i < 8 {
        let b = a
        a = SIMD4<Float>(repeating: Float(i)) + [1, 2, 3, 4]
        if observed(b) != expected { return false }
        expected = Float(i) * 4 + 10
        i += 1
    }
    return true
}

// Exercises full vectors, scalar broadcasts, register and stack parameters,
// and a chain of packed results observed through a dynamic lane.
func packedMath(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ c: SIMD4<Float>, _ scale: Float) -> SIMD4<Float> {
    let product = a * b
    let scaled = scale * c
    return (product + scaled - b) / (a + 2)
}

func packedProbe(_ n: Float, _ i: Int) -> Float {
    let a = SIMD4(n, n * n, 1, 0.5)
    let b = SIMD4(3, 1, n, n * 0.5)
    return packedMath(a, b, b - a, n * 0.75)[i]
}

// A single static write inside a loop executes on every iteration.
// Neither the local parameter nor its return slot may alias the next value.
func localLoop(_ n: Int32) -> Int32 {
    func preserve(_ input: Int32) -> Int32 { return input }
    var current = n
    var sum: Int32 = 0
    var i: Int32 = 0
    while i < 5 {
        let before = preserve(current)
        current += 3
        sum += before
        i += 1
    }
    return sum
}

func nestedLocals(_ n: Int32) -> Int32 {
    func combine(_ x: Int32, _ y: Int32) -> Int32 { return 3 * x - y }
    return combine(n, combine(n + 1, 2))
}

func delayedVector(_ n: Int32) -> Int32 {
    let saved: SIMD4<Int32>
    if n < 0 { return n } else { saved = [n, n + 1, n + 2, n + 3] }
    let noise = localLoop(n)
    return saved.z + noise - saved.w
}

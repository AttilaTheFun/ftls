func manyIntegers(_ a: Int64, _ b: Int64, _ c: Int64, _ d: Int64, _ e: Int64, _ f: Int64,
                  _ g: Int64, _ h: Int64, _ i: Int8, _ j: UInt16, _ k: Int32, _ l: Int64) -> Int64 {
    if i != -9 || j != 513 || k != -65536 { return 0 }
    return a + b + c + d + e + f + g + h - 9 + 513 - 65536 + l
}
func manyFloats(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double,
                _ g: Double, _ h: Double, _ i: Float, _ j: Double) -> Double {
    a + b + c + d + e + f + g + h + Double(i) + j
}
func mixed(_ a: Int32, _ b: Double, _ c: Int32, _ d: Double, _ e: Float, _ f: Int32) -> Double {
    Double(a) + b + Double(c) + d + Double(e) + Double(f)
}
func outer() -> Int64 {
    if manyIntegers(1,2,3,4,5,6,7,8,-9,513,-65536,10000000000) != 9999935004 { return 0 }
    if manyFloats(1,2,3,4,5,6,7,8,9.25,10.5) != 55.75 { return 0 }
    return 55
}
func nested(_ x: Double) -> Double {
    x + (x + (x + (x + (x + (x + (x + (x + (x + mixed(0,x,0,x,0,0)))))))))
}
func triple(_ x: Int64) -> Int64 { x * 3 }
func across(_ x: Int64) -> Int64 { x + triple(x) + triple(x + 7) }
func unsignedDouble(_ n: UInt64) -> Double { Double(n) }
func signedFloat(_ n: Int64) -> Float { Float(n) }
func narrowFloat(_ n: Double) -> Float { Float(n) }
func negated(_ n: Int64) -> Int64 { -n }
func negatedFloat(_ n: Float) -> Float { -n }
func word(_ n: Int) -> Int { n + 4294967296 }
func compareFloat(_ x: Double, _ y: Double) -> Int32 {
    var flags: Int32 = 0
    if x == y { flags = flags + 1 }
    if x != y { flags = flags + 2 }
    if x < y { flags = flags + 4 }
    if x <= y { flags = flags + 8 }
    if x > y { flags = flags + 16 }
    if x >= y { flags = flags + 32 }
    return flags
}
func invertFlag(_ flag: Bool) -> Bool { !flag }

func compareSingle(_ x: Float, _ y: Float) -> Int32 {
    var flags: Int32 = 0
    if x == y { flags = flags + 1 }
    if x != y { flags = flags + 2 }
    if x < y { flags = flags + 4 }
    if x <= y { flags = flags + 8 }
    if x > y { flags = flags + 16 }
    if x >= y { flags = flags + 32 }
    return flags
}

// Eight permanent argument homes leave just x8 for disjoint locals.
func leafEight(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ f: Int, _ g: Int, _ h: Int) -> Int {
    let first: Int = a &* b
    let second: Int = first &- c
    let third: Int = second &* d
    return third &+ e &- f &+ g &- h
}

// The ninth argument arrives on the stack.
func leafNine(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ f: Int, _ g: Int, _ h: Int, _ i: Int) -> Int {
    let first: Int = a &* b
    return first &- c &+ d &- e &+ f &- g &+ h &- i
}

// Both products must survive until the return, exceeding nine homes.
func leafSpill(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ f: Int, _ g: Int, _ h: Int) -> Int {
    let left: Int = a &* b
    let right: Int = c &* d
    return left &- right &+ e &* f &- g &* h
}

func leafLoop(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ count: Int) -> Int {
    let saved: Int = a &* b
    var sum: Int = c
    var i: Int = 0
    while i < count {
        let product: Int = sum &* d
        let step: Int = product &+ a
        sum = step &- b
        i = i &+ 1
    }
    return saved &- sum
}

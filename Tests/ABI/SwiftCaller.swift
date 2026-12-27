// An official Swift caller with Swift calling conventions and explicit
// linkage names. Native.swift appends the same fixture as a stock Swift
// oracle. Swift mangles its definitions separately from the FTLS exports.
@_silgen_name("fibonacci") func fib(_ n: Int32) -> Int32
@_silgen_name("across") func acrossCalls(_ x: Int64) -> Int64
@_silgen_name("word") func incrementHighWord(_ x: Int) -> Int
@_silgen_name("mixed") func combine(_ a: Int32, _ b: Double, _ c: Int32,
                                    _ d: Double, _ e: Float, _ f: Int32) -> Double
@_silgen_name("blend") func blendFloats(_ x: Float, _ y: Float) -> Float
@_silgen_name("signedFloat") func convert(_ n: Int64) -> Float
@_silgen_name("compareFloat") func nativeDouble(_ x: Double, _ y: Double) -> Int32
@_silgen_name("compareSingle") func nativeSingle(_ x: Float, _ y: Float) -> Int32
@_silgen_name("leafEight") func nativeEight(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ f: Int, _ g: Int, _ h: Int) -> Int
@_silgen_name("leafNine") func nativeNine(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ f: Int, _ g: Int, _ h: Int, _ i: Int) -> Int
@_silgen_name("leafSpill") func nativeSpill(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ e: Int, _ f: Int, _ g: Int, _ h: Int) -> Int
@_silgen_name("leafLoop") func nativeLoop(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ count: Int) -> Int

precondition(fib(20) == 6765)
precondition(acrossCalls(3) == 42)
precondition(incrementHighWord(1) == 4294967297)
precondition(combine(1, 2, 3, 4, 5, 6) == 21)
precondition(blendFloats(4, 8) == 7)
precondition(convert(-1234567890123) == Float(-1234567890123))

let operands: [Double] = [.nan, -.infinity, -1, -0.0, 0, 1, .infinity]
for x in operands {
    for y in operands {
        precondition(nativeDouble(x, y) == compareFloat(x, y))
        precondition(nativeSingle(Float(x), Float(y)) == compareSingle(Float(x), Float(y)))
    }
}
for x in [Int.min, -17, 0, 43, Int.max] {
    precondition(nativeEight(x, 3, 5, 7, 11, 13, 17, 19) == leafEight(x, 3, 5, 7, 11, 13, 17, 19))
    precondition(nativeNine(2, 3, 5, 7, 11, 13, 17, 19, x) == leafNine(2, 3, 5, 7, 11, 13, 17, 19, x))
    precondition(nativeSpill(x, 3, 5, 7, 11, 13, 17, 19) == leafSpill(x, 3, 5, 7, 11, 13, 17, 19))
    for count in [0, 1, 13] {
        precondition(nativeLoop(x, 3, 5, 7, count) == leafLoop(x, 3, 5, 7, count))
    }
}
print("Swift scalar calls passed")

// An official Swift caller with Swift calling conventions and explicit
// linkage names. Only the declarations are compiled by official Swift.
// Keep this probe restricted to register-passed scalar values.
@_silgen_name("fibonacci") func fib(_ n: Int32) -> Int32
@_silgen_name("across") func acrossCalls(_ x: Int64) -> Int64
@_silgen_name("word") func incrementHighWord(_ x: Int) -> Int
@_silgen_name("mixed") func combine(_ a: Int32, _ b: Double, _ c: Int32,
                                    _ d: Double, _ e: Float, _ f: Int32) -> Double
@_silgen_name("blend") func blendFloats(_ x: Float, _ y: Float) -> Float
@_silgen_name("signedFloat") func convert(_ n: Int64) -> Float

precondition(fib(20) == 6765)
precondition(acrossCalls(3) == 42)
precondition(incrementHighWord(1) == 4294967297)
precondition(combine(1, 2, 3, 4, 5, 6) == 21)
precondition(blendFloats(4, 8) == 7)
precondition(convert(-1234567890123) == Float(-1234567890123))
print("Swift scalar calls passed")

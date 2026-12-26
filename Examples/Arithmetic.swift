func combination(_ n: Int32) -> Int32 {
    fibonacci(n) + factorial(n) + primeCount(n)
}

func shortCircuit(_ n: Int32) -> Bool {
    n == 0 || 12 / n > 0
}

func blend(_ x: Float, _ y: Float) -> Float {
    x * 0.25 + y * 0.75
}

func rotateCounter(_ n: UInt8) -> UInt8 {
    n &+ 1
}

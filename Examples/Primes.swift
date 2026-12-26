func isPrime(_ n: Int32) -> Bool {
    if n < 2 { return false }
    var divisor: Int32 = 2
    while divisor <= n / divisor {
        if n % divisor == 0 { return false }
        divisor = divisor + 1
    }
    return true
}

func primeCount(_ limit: Int32) -> Int32 {
    var n: Int32 = 1
    var count: Int32 = 0
    while n < limit {
        n = n + 1
        if isPrime(n) { count = count + 1 }
    }
    return count
}

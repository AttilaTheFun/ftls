func fibonacci(_ n: Int32) -> Int32 {
    if n < 2 { return n }
    return fibonacci(n - 1) + fibonacci(n - 2)
}

func factorial(_ n: Int32) -> Int32 {
    if n < 2 { return 1 }
    return n * factorial(n - 1)
}

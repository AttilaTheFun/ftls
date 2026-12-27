public func distance(_ minutes: Int, speed: Int) -> Int {
    seconds(minutes) * speed
}

public func samples(_ input: [Int], offset: Int) -> [Int] {
    var output = input
    for i in 0..<output.count { output[i] += offset }
    return output
}

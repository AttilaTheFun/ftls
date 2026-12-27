import Measurements

public func reached(_ meters: Int, after minutes: Int) -> Bool {
    Measurements.distance(minutes, speed: 5) >= meters
}

public func shifted(_ input: [Int]) -> [Int] {
    var output = Measurements.samples(input, offset: 3)
    if output.isEmpty { return output }
    let head = output.removeFirst()
    output.append(head)
    return output
}

public func summary(_ input: [Int]) -> String {
    Measurements.render(input, offset: 1)
}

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

func adjustment() -> Int { 1 }
func adjustment() -> Bool { true }

public func summary(_ input: [Int]) -> String {
    let delta: Int = adjustment()
    return Measurements.render(input, offset: delta)
}

public func joinedReadings(_ values: [Int]) -> String {
    Measurements.readingNames(values).joined(separator: ", ")
}

public func caption(_ input: String, extra: String?) -> String {
    Measurements.DisplayName.format(title: input, suffix: extra)
}

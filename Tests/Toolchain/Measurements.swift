import HostUnits

public func distance(_ minutes: Int, speed: Int) -> Int {
    seconds(minutes) * speed
}

public func samples(_ input: [Int], offset: Int) -> [Int] {
    var output: [Int] = input
    for i in 0..<output.count { output[i] += offset }
    return output
}

public func render(_ input: [Int], offset: Int) -> String {
    HostUnits.formatReadings(samples(input, offset: offset))
}

public func readingNames(_ values: [Int]) -> [String] {
    values.map { String($0) }
}

public enum DisplayName {
    public static func format(title: String, suffix: String?) -> String {
        guard let suffix, !suffix.isEmpty else { return title }
        return "\(title) (\(suffix))"
    }
}

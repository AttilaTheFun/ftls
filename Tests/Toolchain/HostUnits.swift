// Intentionally built with stock Swift to verify the module boundary.
public func formatReadings(_ values: [Int]) -> String {
    values.map { String($0) }.joined(separator: ", ")
}

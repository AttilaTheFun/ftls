// Kept with stock Swift in both builds. The implementation uses
// generic sequence operations outside the FTLS language subset.
public func formatReadings(_ values: [Int]) -> String {
    values.map { String($0) }.joined(separator: ", ")
}

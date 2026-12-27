import Measurements

public func reached(_ meters: Int, after minutes: Int) -> Bool {
    distance(minutes, speed: 5) >= meters
}

public struct Ray: Sendable {
    public var origin, direction: Vector3

    public init(origin: Vector3 = .zero, direction: Vector3 = [0, 0, -1]) {
        self.origin = origin
        self.direction = normalized(direction)
    }
}

struct GeometryData {
    let minimum, maximum: Vector3
}

struct BoundsQuery {
    let near, far: Float

    func intersectsBounds(_ data: GeometryData, origin: Vector3, direction: Vector3) -> Bool {
        var entry = max(near, 0), exit = far
        for axis in 0..<3 {
            let low = data.minimum[axis] - origin[axis]
            let high = data.maximum[axis] - origin[axis]
            if direction[axis] == 0 {
                if low > 0 || high < 0 { return false }
            } else {
                let t0 = low / direction[axis], t1 = high / direction[axis]
                entry = max(entry, min(t0, t1))
                exit = min(exit, max(t0, t1))
                if entry > exit { return false }
            }
        }
        return true
    }
}

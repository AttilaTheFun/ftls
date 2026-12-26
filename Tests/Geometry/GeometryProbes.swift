public func geometryProbe(_ test: Int32, _ x: Float) -> Float {
    let box = GeometryData(minimum: [-1, -1, -1], maximum: [1, 1, 1])
    let query = BoundsQuery(near: 0, far: 4)
    if test == 0 {
        let ray = Ray(origin: [x, 0, 3])
        return query.intersectsBounds(box, origin: ray.origin, direction: ray.direction) ? 1 : 0
    }
    if test == 1 {
        let ray = Ray(origin: [0, 0, 3], direction: [x, 0, -1])
        return query.intersectsBounds(box, origin: ray.origin, direction: ray.direction) ? 1 : 0
    }
    if test == 2 {
        let ray = Ray(origin: [0, -3, 0], direction: [0, x, 0])
        return query.intersectsBounds(box, origin: ray.origin, direction: ray.direction) ? 1 : 0
    }
    if test == 3 { return Vertex([x, 0, 0], uv: [x, 3]).uv1.x }
    if test == 4 { return Vertex(.zero, uv: [0, 2], uv1: [4, x]).uv1.y }
    if test == 5 { return Vertex(Ray().direction).normal.z }

    if test == 8 { return nestedLoopProbe(x) }
    if test >= 9 { return triangleProbe(test, x) }

    let missing: Float? = nil
    let some: Float? = x
    if test == 6 { return missing ?? some ?? missing! }
    var upper: Int = 4
    var sum: Float = 0
    for i in 1..<upper {
        upper = 0
        sum += Float(i) * x
    }
    for i in upper..<upper { sum += Float(i) + 1 }
    return sum
}

func nestedLoopProbe(_ x: Float) -> Float {
    var sum: Float = 0
    var visits = 0
    for i in 0..<6 {
        visits += 1
        // Turn a missed increment on continue into a mismatch, not a hang.
        if visits > 6 { return -1000 }
        if i == 1 { continue }
        var j = 0
        while j < 6 {
            j += 1
            if j < 4 {
                if j == 2 { continue }
            } else {
                if i == 4 { break }
            }
            sum += Float(i + j) * x
        }
        if i == 4 { break }
    }
    return sum
}

// Raycaster.intersect with two fixed triangles. The degenerate first
// triangle must take the continue edge before the regular triangle.
func triangleProbe(_ test: Int32, _ x: Float) -> Float {
    let origin = Vector3(x, 0, 2)
    let direction = Vector3(0, 0, test == 9 ? 1 : -1)
    let near: Float = 0
    let far: Float = test == 10 ? 1 : 4
    var visits = 0
    for index in 0..<2 {
        visits += 1
        if visits > 2 { return -1000 }
        let a = Vector3(-1, -1, 0)
        let ab = Vector3(1, -1, 0) - a
        let ac = index == 0 ? ab : Vector3(0, 1, 0) - a
        let p = cross(direction, ac)
        let det = dot(ab, p)
        guard det != 0 else { continue }
        let s = origin - a
        let u = dot(s, p) / det
        guard u >= 0, u <= 1 else { continue }
        let q = cross(s, ab)
        let v = dot(direction, q) / det
        guard v >= 0, u + v <= 1 else { continue }
        let t = dot(ac, q) / det
        guard t >= 0, t >= near, t <= far else { continue }
        let uv0 = SIMD2<Float>(0, 0)
        let uv1 = SIMD2<Float>(1, 0)
        let uv2 = SIMD2<Float>(0, 1)
        let interpolated = uv0 * (1 - u - v) + uv1 * u + uv2 * v
        if test == 11 { return t }
        if test == 12 { return interpolated.x }
        return interpolated.y
    }
    return -1
}

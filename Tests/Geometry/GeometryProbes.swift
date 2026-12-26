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

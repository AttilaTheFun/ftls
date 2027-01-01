import ShakerGeometry
public func turn(_ axis: Vector3, _ angle: Float, _ point: Vector3) -> Vector3 {
    Quaternion(axis: axis, radians: -angle).rotate(point)
}

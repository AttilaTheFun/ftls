import ShakerGeometry

@_cdecl("control")
public func control(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32,
                    _ x: UInt32, _ y: UInt32, _ z: UInt32, _ component: Int32) -> UInt32 {
    let p = Vector3(Float(bitPattern: x), Float(bitPattern: y), Float(bitPattern: z))
    let v = Vector3(Float(bitPattern: a), Float(bitPattern: b), Float(bitPattern: c))
    #if RAW
    var q = Quaternion.identity
    q.vector = v
    q.scalar = Float(bitPattern: d)
    let value = turn(q, p)
    #else
    let value = turn(v, Float(bitPattern: d), p)
    #endif
    return value[Int(component)].bitPattern
}

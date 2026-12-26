func orderForProbe(_ n: Int32) -> Euler.Order {
    switch n {
    case 0: .xyz
    case 1: .yzx
    case 2: .zxy
    case 3: .xzy
    case 4: .yxz
    default: .zyx
    }
}

func rotationProbe(_ permutation: Int32, _ t: Float, _ channel: Int) -> Float {
    let order = orderForProbe(permutation)
    let angles = Euler(t, -0.625 * t, t * t - 0.25, order: order)
    let q = Quaternion(angles)
    if channel < 4 { return SIMD4(q.x, q.y, q.z, q.w)[channel] }
    let recovered = Euler(q, order: order)
    if channel < 7 { return Vector3(recovered.x, recovered.y, recovered.z)[channel - 4] }
    let other = Quaternion(0.5, -0.25, 0.75, t).normalized()
    if channel < 11 {
        let r = q.slerp(to: other, t: 0.35)
        return SIMD4(r.x, r.y, r.z, r.w)[channel - 7]
    }
    let close = q.slerp(to: q, t: 0.5)
    return SIMD4(close.x, close.y, close.z, close.w)[channel - 11]
}

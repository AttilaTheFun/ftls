// Scalar entry points shared by FTLS and the official Swift oracle.
func threeProbe(_ test: Int32, _ t: Float, _ row: Int, _ column: Int) -> Float {
    let p = Vector3(t, -2 * t, t + 1)
    let q = Quaternion(0.2, -t, 0.75, t - 0.5).normalized()
    let r = Quaternion(0.5, t, 0, -0.25).normalized()
    let s = Vector3(2, t * t + 1, -0.25)
    let m = Matrix4(position: p, quaternion: q, scale: s)
    if test == 0 { return m[row: row, column: column] }
    if test == 1 { return (m * r.matrix)[row: row, column: column] }
    if test == 2 { return (m * SIMD4(p, 1))[row] }
    if test == 3 { return m.determinant3 }
    if test == 4 { return m.invertedAffine()![row: row, column: column] }
    if test == 5 { return (m * m.invertedAffine()!)[row: row, column: column] }
    if test == 6 {
        let a = Matrix4.perspective(left: -2, right: 1, bottom: -1, top: 3, near: 0.1, far: 100)
        return (a * m)[row: row, column: column]
    }
    if test == 7 {
        let a = Matrix4.orthographic(left: -1, right: 2, bottom: -3, top: 4, near: 1, far: 100)
        return a[row: row, column: column]
    }
    if test == 8 { return (q * r).matrix[row: row, column: column] }
    if test == 9 { return Quaternion(rotationMatrix: q.matrix).matrix[row: row, column: column] }
    if test == 10 { return normalized(cross(p, s))[row % 3] }
    if test == 11 {
        let singular = Matrix4(position: p, quaternion: r, scale: [1, 0, 1])
        return singular.invertedAffine() == nil ? 1 : 0
    }
    var a = Matrix4()
    let b = a
    a.w[row] = t
    return (a * b)[row: row, column: column]
}

func threeKernel(_ n: Int32, _ x: Float) -> Float {
    let m = Quaternion(0.25, x, 0.5, -0.375).normalized().matrix
    var v = SIMD4<Float>(x, 0, -1, 1)
    var i: Int32 = 0
    while i < n {
        v = m * v
        i += 1
    }
    return v.x + v.y + v.z
}

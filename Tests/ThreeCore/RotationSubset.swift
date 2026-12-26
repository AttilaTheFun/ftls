public typealias Vector3 = SIMD3<Float>

public func dot(_ a: Vector3, _ b: Vector3) -> Float {
    let p = a * b
    return p.x + p.y + p.z
}

public func cross(_ a: Vector3, _ b: Vector3) -> Vector3 {
    [a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x]
}

public func normalized(_ v: Vector3) -> Vector3 {
    let length = dot(v, v).squareRoot()
    return length == 0 ? .zero : v / length
}

public struct Quaternion: Sendable, Equatable {
    public var x, y, z, w: Float

    public init(_ x: Float = 0, _ y: Float = 0, _ z: Float = 0, _ w: Float = 1) {
        self.x = x
        self.y = y
        self.z = z
        self.w = w
    }

    public static func * (a: Self, b: Self) -> Self {
        let u = Vector3(a.x, a.y, a.z), v = Vector3(b.x, b.y, b.z)
        let p = u * b.w + v * a.w + cross(u, v)
        return Self(p.x, p.y, p.z, a.w * b.w - dot(u, v))
    }

    public func normalized() -> Self {
        let v = SIMD4(x, y, z, w)
        let length = (v * v).sum().squareRoot()
        guard length > 0 else { return Self() }
        let n = v / length
        return Self(n.x, n.y, n.z, n.w)
    }

    public var matrix: Matrix4 {
        let xx = x*x, yy = y*y, zz = z*z
        let xy = x*y, xz = x*z, yz = y*z, wx = w*x, wy = w*y, wz = w*z
        return Matrix4([1 - 2*(yy + zz), 2*(xy + wz), 2*(xz - wy), 0],
                       [2*(xy - wz), 1 - 2*(xx + zz), 2*(yz + wx), 0],
                       [2*(xz + wy), 2*(yz - wx), 1 - 2*(xx + yy), 0])
    }
}

extension Quaternion {
    /// The three columns must be a right-handed orthonormal basis.
    public init(rotationMatrix m: Matrix4) {
        let trace = m.x.x + m.y.y + m.z.z
        if trace > 0 {
            let s = 2 * (trace + 1).squareRoot()
            self.init((m.y.z - m.z.y) / s, (m.z.x - m.x.z) / s, (m.x.y - m.y.x) / s, s / 4)
        } else {
            let i = m.x.x > m.y.y ? (m.x.x > m.z.z ? 0 : 2) : (m.y.y > m.z.z ? 1 : 2)
            let j = (i + 1) % 3, k = (i + 2) % 3
            let s = 2 * (1 + m[row: i, column: i] - m[row: j, column: j] - m[row: k, column: k]).squareRoot()
            var q = Vector3.zero
            q[i] = s / 4
            q[j] = (m[row: i, column: j] + m[row: j, column: i]) / s
            q[k] = (m[row: i, column: k] + m[row: k, column: i]) / s
            self.init(q.x, q.y, q.z, (m[row: k, column: j] - m[row: j, column: k]) / s)
        }
    }
}

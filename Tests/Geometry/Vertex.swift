public struct Vertex: Equatable, Sendable {
    public var position: Vector3
    public var normal: Vector3
    public var uv: SIMD2<Float>
    public var uv1: SIMD2<Float>

    public init(_ position: Vector3, normal: Vector3 = [0, 0, 1],
                uv: SIMD2<Float> = .zero, uv1: SIMD2<Float>? = nil) {
        self.position = position
        self.normal = normal
        self.uv = uv
        self.uv1 = uv1 ?? uv
    }
}

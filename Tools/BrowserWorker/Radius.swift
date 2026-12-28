public func radiusV1(_ t: Float, _ base: Float, _ neck: Float, _ bulge: Float) -> Float {
    base + (neck - base) * t + bulge * 4 * t * (1 - t)
}

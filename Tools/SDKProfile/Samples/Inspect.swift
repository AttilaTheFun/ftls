import ShakerMaterials
import ShakerGeometry

// Test-only observer. Both the separately compiled stock caller and the
// client host compare the same public fields without reading representation.
private func word(_ m: borrowing Material, _ i: Int32) -> UInt32 {
    switch i {
    case 0: return UInt32(m.name.utf8.count)
    case 1: return UInt32(m.layers.count)
    case 2...10:
        let s = m.sample(at: Vector3(0.5, -0.25, 0.125), normal: Vector3(0, 1, 0))
        switch i {
        case 2...4: return s.color[Int(i - 2)].bitPattern
        case 5: return s.metallic.bitPattern
        case 6: return s.roughness.bitPattern
        case 7...9: return s.emission[Int(i - 7)].bitPattern
        default: return s.opacity.bitPattern
        }
    default:
        let bytes = m.name.utf8
        return UInt32(bytes[bytes.index(bytes.startIndex, offsetBy: Int(i - 11))])
    }
}

#if STOCK
@_cdecl("control")
public func control(_ i: Int32) -> UInt32 { word(palette(), i) }
#else
@_cdecl("inspect")
public func inspect(_ address: UnsafeRawPointer, _ i: Int32) -> UInt32 {
    word(address.assumingMemoryBound(to: Material.self).pointee, i)
}
#endif

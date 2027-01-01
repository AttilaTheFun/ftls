import ShakerMaterials
import ShakerGeometry

// Test-only observer. Both the separately compiled stock caller and the
// client host compare the same public fields without reading representation.
func word(_ m: borrowing Material, _ i: Int32) -> UInt32 {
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
        let index = Int(i - 11)
        if index < bytes.count {
            return UInt32(bytes[bytes.index(bytes.startIndex, offsetBy: index)])
        }
        var offset = index - bytes.count
        for layer in m.layers {
            let name = layer.finish.rawValue.utf8
            if offset == 0 { return UInt32(name.count) }
            if offset <= name.count {
                return UInt32(name[name.index(name.startIndex, offsetBy: offset - 1)])
            }
            if offset == name.count + 1 { return layer.amount.bitPattern }
            offset -= name.count + 2
        }
        preconditionFailure()
    }
}

func seed(_ long: Int32) -> Material {
    var value = Material.walnut
    if long != 0 { value.name = String(repeating: "oak🍂", count: 8) }
    return value
}

#if CALLBACK_CONTROL
// The stock callback caller supplies control.
#elseif STOCK
#if COAT
@_cdecl("control")
public func control(_ long: Int32, _ depth: Int32, _ first: Float, _ second: Float, _ i: Int32) -> UInt32 {
    let original = seed(long)
    if depth == 0 { return word(original, i) }
    let one = coat(original, first)
    return depth == 1 ? word(one, i) : word(coat(one, second), i)
}
#elseif LITERAL
@_cdecl("control")
public func control(_ i: Int32) -> UInt32 { word(coat(), i) }
#else
@_cdecl("control")
public func control(_ i: Int32) -> UInt32 { word(palette(), i) }
#endif
#else
@_cdecl("prepareInput")
public func prepareInput(_ address: UnsafeMutableRawPointer, _ long: Int32) {
    address.initializeMemory(as: Material.self, repeating: seed(long), count: 1)
}

@_cdecl("inspect")
public func inspect(_ address: UnsafeRawPointer, _ i: Int32) -> UInt32 {
    word(address.assumingMemoryBound(to: Material.self).pointee, i)
}
#endif

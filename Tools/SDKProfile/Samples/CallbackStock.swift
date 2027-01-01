import CallbackProbe
import ShakerMaterials
import ShakerScene

// Separate stock caller. No use of the adapter or client frame layout.
@_cdecl("control")
public func control(_ kind: Int32, _ long: Int32, _ index: Int32, _ i: Int32) -> UInt32 {
    let m = seed(long)
    let nodes: [Node]
    switch kind {
    case 0: nodes = zero { [Node("leaf", material: m)] }
    case 1: nodes = once { [Node("leaf", material: m)] }
    case 2: nodes = twice { [Node("leaf", material: m)] }
    default: nodes = once { twice { [Node("leaf", material: m)] } }
    }
    if index < 0 { return UInt32(nodes.count) }
    let node = nodes[Int(index)]
    precondition(node.id == "leaf")
    return word(node.material, i)
}

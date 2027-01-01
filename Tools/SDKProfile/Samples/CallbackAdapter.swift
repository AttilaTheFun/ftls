import CallbackProbe
import ShakerMaterials
import ShakerScene

// Stock Swift owns its native closure representation. Only a Wasm table
// index and an opaque invocation token cross the client boundary.
public typealias Callback = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Void

private func adapt(_ out: UnsafeMutableRawPointer, _ callback: Callback, _ token: UInt32,
                   _ apply: (() -> [Node]) -> [Node]) {
    let result = apply {
        withUnsafeTemporaryAllocation(of: [Node].self, capacity: 1) { storage in
            let p = storage.baseAddress!
            callback(p, token)
            return p.move()
        }
    }
    out.initializeMemory(as: [Node].self, repeating: result, count: 1)
}

@_cdecl("probe_zero")
public func skip(_ out: UnsafeMutableRawPointer, _ fn: Callback, _ token: UInt32) {
    adapt(out, fn, token, zero)
}

@_cdecl("probe_once")
public func single(_ out: UnsafeMutableRawPointer, _ fn: Callback, _ token: UInt32) {
    adapt(out, fn, token, once)
}

@_cdecl("probe_twice")
public func repeated(_ out: UnsafeMutableRawPointer, _ fn: Callback, _ token: UInt32) {
    adapt(out, fn, token, twice)
}

// The probe's leaf conversion and typed cleanup are in the test SDK.
@_cdecl("probe_leaf")
public func leaf(_ out: UnsafeMutableRawPointer, _ capture: UnsafeRawPointer) {
    let material = capture.assumingMemoryBound(to: Material.self).pointee
    let nodes = SceneBuilder.buildExpression(Node("leaf", material: material))
    out.initializeMemory(as: [Node].self, repeating: nodes, count: 1)
}

@_cdecl("probe_drop")
public func drop(_ address: UnsafeMutableRawPointer) {
    address.assumingMemoryBound(to: [Node].self).deinitialize(count: 1)
}

@_cdecl("probe_stride")
public func strideOfNodes() -> Int { MemoryLayout<[Node]>.stride }

@_cdecl("probe_read")
public func read(_ address: UnsafeRawPointer, _ index: Int32, _ i: Int32) -> UInt32 {
    let nodes = address.assumingMemoryBound(to: [Node].self).pointee
    if index < 0 { return UInt32(nodes.count) }
    let node = nodes[Int(index)]
    precondition(node.id == "leaf")
    return word(node.material, i)
}

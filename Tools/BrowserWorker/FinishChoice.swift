import ShakerScene
import Physics

public func weathered(_ node: Node, weight: Float, weathering: Float) -> Node {
    if weathering >= 0.5 && weight > 1 {
        node.steel().rusty(amount: weathering).physical(mass: weight * 0.65)
    } else {
        node.oak().physical(mass: weight)
    }
}

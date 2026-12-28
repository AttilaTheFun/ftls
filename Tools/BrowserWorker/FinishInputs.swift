import ShakerScene
import Physics

public func finish(_ node: Node, weight: Float, weathering: Float) -> Node {
    node.steel()
        .rusty(amount: weathering)
        .physical(mass: weight * 0.65)
}

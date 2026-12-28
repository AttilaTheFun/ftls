import ShakerScene
import Physics
import Destruction

public func finish(_ node: Node) -> Node {
    node.steel().dirty().wet()
        .physical(mass: 0.65)
        .destructible(energy: 0.8, pieces: 7)
}

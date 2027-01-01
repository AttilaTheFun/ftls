import ShakerScene

// Test SDK declarations. Node.init owns the real SceneBuilder parameter.
@inline(never) public func zero(_ body: () -> [Node]) -> [Node] { [] }
@inline(never) public func once(_ body: () -> [Node]) -> [Node] {
    Node("parent", children: body).children
}
@inline(never) public func twice(_ body: () -> [Node]) -> [Node] { body() + body() }

// Even unused parameters with these types must be refused.
public func escaping(_ body: @escaping () -> [Node]) -> [Node] { [] }
public func delayed(_ body: @autoclosure () -> [Node]) -> [Node] { [] }
public func throwing(_ body: () throws -> [Node]) rethrows -> [Node] { [] }
public func concurrent(_ body: @Sendable () -> [Node]) -> [Node] { [] }
public func suspended(_ body: () async -> [Node]) async -> [Node] { [] }

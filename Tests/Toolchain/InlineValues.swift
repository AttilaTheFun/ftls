public struct Maybe: Codable, Hashable {
    public var value: Int?
    public init(value: Int?) { self.value = value }
}

public struct Trailing: Codable, Hashable {
    public var index: Int
    public var value: Int?
    public init(index: Int, value: Int?) { self.index = index; self.value = value }
}

public struct Leading: Codable, Hashable {
    public var value: Int?
    public var index: Int
    public init(value: Int?, index: Int) { self.value = value; self.index = index }
}

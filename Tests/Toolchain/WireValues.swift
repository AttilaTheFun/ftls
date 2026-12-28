public enum ReadingSource: String, CaseIterable, Codable, Hashable, Sendable {
    case local
    case remote = "other-device"
    case archive
}

public struct Count: Codable, Sendable, Equatable {
    public let value: Int
    public init(value: Int) { self.value = value }
}

public struct Dimensions: Codable, Hashable, Sendable {
    public var columns: Int
    public var rows: Int
    public init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
    }
}

public struct Triple: Codable, Hashable {
    public let a: Int
    public let b: Int
    public let c: Int
    public init(a: Int, b: Int, c: Int) {
        self.a = a
        self.b = b
        self.c = c
    }
}

public struct Bounds: Codable, Hashable, Sendable {
    public let left: Int
    public let top: Int
    public let right: Int
    public let bottom: Int
    public init(left: Int, top: Int, right: Int, bottom: Int) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }
}

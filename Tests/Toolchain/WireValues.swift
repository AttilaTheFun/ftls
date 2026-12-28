public enum ReadingSource: String, CaseIterable, Codable, Hashable, Sendable {
    case local
    case remote = "other-device"
    case archive

    public var title: String {
        switch self {
        case .local: "Here"
        case .remote: "Somewhere else on the network"
        case .archive: "Past"
        }
    }

    public var distance: Int? {
        switch self {
        case .local: 0
        case .remote: 5000000000
        case .archive: nil
        }
    }

    public func pick(_ a: String, _ b: String, _ c: String, enabled: Bool) -> String {
        if !enabled { return "" }
        switch self {
        case .local: return a
        case .remote: return b
        case .archive: return c
        }
    }

    public func matches(_ value: String) -> Bool { value == self.title }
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

public struct Snapshot: Codable, Hashable, Sendable {
    public let revision: Int = 7
    public var count: Int = 4
    public var limit: Int?
    public init(count: Int, limit: Int?) {
        self.count = count
        self.limit = limit
    }
}

public struct Mapping: Codable, Hashable {
    public var count: Int
    public var hidden: Int = -9
    public var size: Int?
    private enum CodingKeys: String, CodingKey {
        case size = "s"
        case count = "n"
    }
    public init(count: Int, size: Int?) {
        self.count = count
        self.size = size
    }
}

public struct RangePair: Codable, Hashable {
    public var start: Int?
    public var end: Int?
    public init(start: Int?, end: Int?) {
        self.start = start
        self.end = end
    }
}

public struct Entry: Codable, Hashable, Sendable {
    public var index: Int
    public var title: String
    public var body: String
    public init(index: Int, title: String, body: String = "") {
        self.index = index
        self.title = title
        self.body = body
    }
}

public struct Message: Codable, Hashable, Sendable {
    public var sender: String
    public var title: String
    public var body: String
    public init(sender: String, title: String = "", body: String = "") {
        self.sender = sender
        self.title = title
        self.body = body
    }
}

public struct Attachment: Codable, Hashable {
    public var title: String
    public var location: String
    public var count: Int
    public var visible: Bool
    public init(title: String, location: String, count: Int, visible: Bool = true) {
        self.title = title
        self.location = location
        self.count = count
        self.visible = visible
    }
}

public struct Header: Codable, Hashable {
    public var active: Bool
    public var key: String
    public var value: String
    public init(active: Bool = false, key: String, value: String) {
        self.active = active
        self.key = key
        self.value = value
    }
}

public func attachmentFlag(_ value: Bool) -> Bool {
    let item = Attachment(title: "note", location: "inbox", count: 7, visible: value)
    return item.visible
}

import HostUnits
import Measurements
import Synchronization

public struct ServiceValue: Equatable, Sendable {
    public var message: String
    public var attempts: Int

    public init(message: String, attempts: Int) {
        self.message = message
        self.attempts = attempts
    }
}

public struct ProgressValue: Equatable, Sendable {
    public var path: String
    public var bytes: UInt64

    public init(path: String, bytes: UInt64) {
        self.path = path
        self.bytes = bytes
    }
}

public struct Selection: Hashable {
    public var serverID: String
    public var sessionID: String
}

// The parameter order differs from storage order.
public struct Labels: Equatable, Sendable {
    public var detail: String
    public var label: String
    public var ending: String

    public init(label: String = "", detail: String = "First paragraph, second paragraph", ending: String = "Done") {
        self.detail = detail
        self.label = label
        self.ending = ending
    }
}

public enum Packet: Equatable {
    case empty, count(Int), text(String), rejected(String)
}

extension Labels {
    var packet: Packet { .text(label) }

    init?(packet: Packet) {
        guard case .text(let value) = packet else { return nil }
        self.init(label: value, detail: "decoded", ending: value)
    }
}

extension String {
    var edgeTrimmed: String {
        var text = Substring(self)
        while let first = text.first, first.isWhitespace || first.isNewline {
            text = text.dropFirst()
        }
        while let last = text.last, last.isWhitespace || last.isNewline {
            text = text.dropLast()
        }
        return String(text)
    }
}

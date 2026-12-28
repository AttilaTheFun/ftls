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

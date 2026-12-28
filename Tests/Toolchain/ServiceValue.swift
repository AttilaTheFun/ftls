public struct ServiceValue: Equatable, Sendable {
    public var message: String
    public var attempts: Int

    public init(message: String, attempts: Int) {
        self.message = message
        self.attempts = attempts
    }
}

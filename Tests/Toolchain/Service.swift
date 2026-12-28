@MainActor
public protocol Service: AnyObject {
    func next() -> ServiceValue
}

public func selection(_ server: String, _ session: String) -> Selection {
    Selection(serverID: server, sessionID: session)
}

@MainActor
public protocol Service: AnyObject {
    func next() -> ServiceValue
}

public func selection(_ server: String, _ session: String) -> Selection {
    Selection(serverID: server, sessionID: session)
}

public func defaultLabels(_ override: String?) -> Labels {
    if let override { return Labels(detail: override) }
    return Labels()
}

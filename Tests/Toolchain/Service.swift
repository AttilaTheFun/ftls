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

// The stock Swift primary sees the internal getter through the module.
// Its definition must come from the FTLS object for ServiceValue.swift.
public func trimLabel(_ value: String) -> String {
    value.edgeTrimmed
}

public func decodeLabels(_ value: Packet) -> Labels? {
    Labels(packet: value)
}

public func encodeLabels(_ value: Labels) -> Packet {
    value.packet
}

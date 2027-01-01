#if os(Linux)
import MailboxAPI
import Testing

@MainActor @Test func forwardedOptionalText() {
    enum Done: Error { case stop }
    func change(_ value: inout String?, to text: String?, throwing: Bool) throws {
        value = text
        if throwing { throw Done.stop }
    }
    defer { Relay.text = nil }
    #expect(Relay.text == nil)
    let long = String(repeating: "e\u{301} 🐦\0", count: 64)
    Relay.text = long
    let copy = Relay.text
    do {
        try change(&Relay.text, to: "", throwing: false)
        #expect(Relay.text == "")
        try change(&Relay.text, to: nil, throwing: true)
        Issue.record("expected an error after modifying the property")
    } catch Done.stop {
        #expect(Relay.text == nil)
        #expect(copy == long)
    } catch {
        Issue.record(error)
    }
}
#endif

#if os(Linux)
import Mixed
import Testing

@MainActor @Test func mixedService() {
    let message = String(repeating: "Long message ", count: 10)
    let concrete = Provider(message)
    let provider: any Service = concrete
    let first = provider.next()
    let second = provider.next()
    #expect(concrete.summary() == "12")
    #expect(first == ServiceValue(message: message, attempts: 1))
    #expect(second == ServiceValue(message: message, attempts: 2))
    #expect(String(reflecting: ServiceValue.self) == "Mixed.ServiceValue")
}

@Test func mixedProgressValue() throws {
    let path = String(repeating: "root/", count: 12)
    let original = ProgressValue(path: path, bytes: .max)
    var copy = original
    #expect(copy == original)
    copy.bytes = 1 << 63
    #expect(copy != original)
    #expect(copy.path == path)
    #expect(original.bytes == .max)
    let reflected = try #require(Mirror(reflecting: copy).descendant("bytes") as? UInt64)
    #expect(reflected == 1 << 63)
}

@Test func mixedInternalInitializer() {
    let path = String(repeating: "session ", count: 10)
    let choice = selection("A", path)
    var copy = choice
    #expect(choice.sessionID == path)
    #expect(choice.serverID == "A")
    #expect(Set([choice, selection("A", path)]).count == 1)
    copy.sessionID += "2"
    #expect(Set([choice, copy]).count == 2)
    #expect(choice.sessionID == path)
}

@Test func mixedPayloadProjections() throws {
    let long = String(repeating: "🍐 Éclair ", count: 48)
    for label in ["", "a", long] {
        let packet = Packet.text(label)
        var value = try #require(decodeLabels(packet))
        #expect(value == Labels(label: label, detail: "decoded", ending: label))
        let encoded = encodeLabels(value)
        value.label = "updated"
        #expect(encoded == packet)
        #expect(encodeLabels(value) == .text("updated"))
    }
    for rejected in [Packet.empty, .count(1), .rejected(long)] {
        #expect(decodeLabels(rejected) == nil)
    }
}

@Test func mixedStringGetter() {
    let long = String(repeating: "🌿 Title ", count: 20) + "end"
    for text in ["", "Title", "a b", "e\u{301}", long] {
        for edges in ["", " ", "\t", "\r\n", "\u{2003}\n"] {
            let result = trimLabel(edges + text + edges)
            #expect(result.utf8.elementsEqual(text.utf8))
        }
    }
}

@Test func mixedStringDefaults() {
    let value = defaultLabels(nil)
    #expect(value.label == "")
    #expect(value.detail == "First paragraph, second paragraph")
    #expect(value.ending == "Done")
    let detail = String(repeating: "override ", count: 10)
    #expect(defaultLabels(detail) == Labels(label: "", detail: detail, ending: "Done"))
}
#endif

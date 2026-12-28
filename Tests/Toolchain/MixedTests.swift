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
#endif

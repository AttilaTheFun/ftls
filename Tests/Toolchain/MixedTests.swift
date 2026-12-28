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
#endif

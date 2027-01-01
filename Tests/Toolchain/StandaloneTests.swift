#if os(Linux)
import PreferencesAPI
import Testing

// Reduced from VisorHeadless's LaunchSettingsService. The stock conformer
// supplies two requirements and uses the other two defaults from FTLS.
// A resilient import asks the linker for four missing method descriptors.
@MainActor
private final class LaunchPreferences: Preferences {
    private var values: [String: String] = [:]

    func get(key: String) -> String { values[key] ?? "" }
    func set(key: String, value: String) {
        if value.isEmpty { values[key] = nil } else { values[key] = value }
    }
}

@MainActor @inline(never)
private func exercise(_ service: any Preferences) {
    let name = String(repeating: "theme", count: 8)
    service.set(key: "name", value: "plain")
    service.setSecret(key: "name", value: name)
    #expect(service.secret(key: "name") == name)
    #expect(service.get(key: "private.name") == name)
    service.setSecret(key: "name", value: "")
    #expect(service.secret(key: "name") == "")
    #expect(service.get(key: "name") == "plain")
}

@MainActor @Test func stockConformanceToFTLSProtocol() {
    exercise(LaunchPreferences())
}
#endif

@MainActor
public protocol Preferences {
    func get(key: String) -> String
    func set(key: String, value: String)
    func secret(key: String) -> String
    func setSecret(key: String, value: String)
}

public extension Preferences {
    func secret(key: String) -> String { get(key: "private." + key) }
    func setSecret(key: String, value: String) { set(key: "private." + key, value: value) }
}

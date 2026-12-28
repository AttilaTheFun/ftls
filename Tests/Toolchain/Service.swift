@MainActor
public protocol Service: AnyObject {
    func next() -> ServiceValue
}

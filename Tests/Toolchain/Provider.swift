import Measurements
import Observation

@Observable @MainActor
public final class Provider: Service {
    private var value: ServiceValue

    public init(_ message: String) {
        value = ServiceValue(message: message, attempts: 0)
    }

    public func summary() -> String {
        Measurements.render([value.attempts], offset: 10)
    }

    public func next() -> ServiceValue {
        value.attempts += 1
        return value
    }
}

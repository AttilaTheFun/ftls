import Foundation

public enum Greeting {
    public static var message: String {
        guard let url = Bundle.module.url(forResource: "Message", withExtension: "txt", subdirectory: "ProjectLibrary"),
              let message = try? String(contentsOf: url, encoding: .utf8) else { return "Welcome" }
        return message
    }
}

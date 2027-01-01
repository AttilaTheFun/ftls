import Testing
@testable import ProjectLibrary

@Test func greetingUsesTheBundledMessage() {
    #expect(Greeting.message == "Hello")
}

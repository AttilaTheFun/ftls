import MailboxBackend

public enum Relay {
    @MainActor public static var text: String? {
        get { Mailbox.message }
        set { Mailbox.message = newValue }
    }
}

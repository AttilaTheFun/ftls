@MainActor public enum Mailbox {
    public static var message: String? {
        get { Storage.message }
        set { Storage.message = newValue }
    }
}

public enum ReadingSource: String, CaseIterable, Codable, Hashable, Sendable {
    case local
    case remote = "other-device"
    case archive
}

#if os(Linux) && arch(arm64)
import Foundation
import Glibc
import Testing
import WireValues

// On this Linux ABI, a dynamically constructed native long String's second
// word points to the owner. Check before/after all work in an opaque function.
@inline(never) private func ownerCount(_ string: String) -> Int {
    let bits = unsafeBitCast(string, to: (UInt, UInt).self)
    precondition(string.utf8.count > 100 && bits.1 >> 60 == 0)
    let rc = unsafeBitCast(dlsym(nil, "swift_retainCount")!, to: (@convention(c) (UnsafeRawPointer) -> Int).self)
    return withExtendedLifetime(string) { rc(UnsafeRawPointer(bitPattern: bits.1)!) }
}

private struct PartialDecoder: Decoder {
    let text: String
    var codingPath: [any CodingKey] { [] }
    var userInfo: [CodingUserInfoKey: Any] { [:] }
    func unkeyedContainer() throws -> any UnkeyedDecodingContainer { fatalError() }
    func singleValueContainer() throws -> any SingleValueDecodingContainer { fatalError() }
    func container<K: CodingKey>(keyedBy type: K.Type) throws -> KeyedDecodingContainer<K> {
        KeyedDecodingContainer(Fields<K>(text: text))
    }
    struct Fields<K: CodingKey>: KeyedDecodingContainerProtocol {
        typealias Key = K
        let text: String
        var codingPath: [any CodingKey] { [] }
        var allKeys: [K] { [] }
        func contains(_ key: K) -> Bool { true }
        func decodeNil(forKey key: K) throws -> Bool { false }
        func decode(_ type: String.Type, forKey key: K) throws -> String {
            if key.stringValue == "sender" { return text }
            throw DecodingError.keyNotFound(key, .init(codingPath: [], debugDescription: "intentional"))
        }
        func decode<T: Decodable>(_ type: T.Type, forKey key: K) throws -> T {
            throw DecodingError.keyNotFound(key, .init(codingPath: [], debugDescription: "intentional"))
        }
        func nestedContainer<N: CodingKey>(keyedBy: N.Type, forKey: K) throws -> KeyedDecodingContainer<N> { fatalError() }
        func nestedUnkeyedContainer(forKey: K) throws -> any UnkeyedDecodingContainer { fatalError() }
        func superDecoder() throws -> any Decoder { fatalError() }
        func superDecoder(forKey: K) throws -> any Decoder { fatalError() }
        func decode(_ type: Bool.Type, forKey key: K) throws -> Bool { fatalError() }
        func decode(_ type: Int.Type, forKey key: K) throws -> Int { fatalError() }
        func decode(_ type: Int8.Type, forKey key: K) throws -> Int8 { fatalError() }
        func decode(_ type: Int16.Type, forKey key: K) throws -> Int16 { fatalError() }
        func decode(_ type: Int32.Type, forKey key: K) throws -> Int32 { fatalError() }
        func decode(_ type: Int64.Type, forKey key: K) throws -> Int64 { fatalError() }
        func decode(_ type: UInt.Type, forKey key: K) throws -> UInt { fatalError() }
        func decode(_ type: UInt8.Type, forKey key: K) throws -> UInt8 { fatalError() }
        func decode(_ type: UInt16.Type, forKey key: K) throws -> UInt16 { fatalError() }
        func decode(_ type: UInt32.Type, forKey key: K) throws -> UInt32 { fatalError() }
        func decode(_ type: UInt64.Type, forKey key: K) throws -> UInt64 { fatalError() }
        func decode(_ type: Float.Type, forKey key: K) throws -> Float { fatalError() }
        func decode(_ type: Double.Type, forKey key: K) throws -> Double { fatalError() }
    }
}

@inline(never) private func failedDecode(_ text: String) throws {
    do {
        _ = try Message(from: PartialDecoder(text: text))
        fatalError()
    } catch DecodingError.keyNotFound(let k, _) { precondition(k.stringValue == "title") }
    do {
        _ = try NotificationItem(from: PartialDecoder(text: text))
        fatalError()
    } catch DecodingError.keyNotFound(let k, _) { precondition(k.stringValue == "state") }
}

// Instantiate through generic code so the test reaches value witnesses
// even when its caller imports a frozen layout.
@inline(never) private func exerciseWitnesses<T: Equatable>(_ a: T, _ b: T) {
    let slots = UnsafeMutablePointer<T>.allocate(capacity: 3)
    defer { slots.deallocate() }
    let second = slots + 1
    let third = slots + 2
    slots.initialize(to: a)
    second.initialize(from: slots, count: 1)
    precondition(second.pointee == a)
    second.pointee = b
    precondition(second.pointee == b && slots.pointee == a)
    third.moveInitialize(from: second, count: 1)
    precondition(third.pointee == b)
    slots.moveUpdate(from: third, count: 1)
    precondition(slots.pointee == b)
    slots.deinitialize(count: 1)
}

@inline(never) private func exerciseOwnership(_ text: String) {
    let item = NotificationItem(sender: text, state: .ready)
    var sent = item
    sent.state = .delivered
    exerciseWitnesses(item, sent)
    let inline: Any = item
    let copiesOfInline = Array(repeating: inline, count: 4)
    precondition(copiesOfInline[3] as? NotificationItem == item)
    let named = NamedValue(name: text, state: .known, value: text)
    exerciseWitnesses(named, NamedValue(name: text, state: .hidden))
    let pair = ShortPair(key: text, value: text)
    exerciseWitnesses(pair, ShortPair(key: text, value: ""))
    let original = Message(sender: text, body: text)
    var changed = original
    changed.title = text
    changed.body.append("!")
    precondition(original.body == text && changed.body == text + "!")
    exerciseWitnesses(original, changed)
    let values = [original, changed]
    let byID = [0: original, 1: changed]
    let copies: [Any] = [original, byID[1]!]
    precondition(copies[1] as? Message == values[1])
    precondition(Set(values).count == 2)
}

@Test func managedRecordOwnership() throws {
    let text = String(repeating: "a long string 🐋", count: 24 + CommandLine.arguments.count)
    let before = ownerCount(text)
    for _ in 0..<256 { try failedDecode(text) }
    let afterFailure = ownerCount(text)
    #expect(afterFailure == before)
    for _ in 0..<256 { exerciseOwnership(text) }
    let afterCopies = ownerCount(text)
    #expect(afterCopies == before)
}
#endif

import Measurements
import Report
import Testing

@Test func mixedModules() {
    #expect(distance(4, speed: 3) == 720)
    #expect(reached(600, after: 2))
    #expect(!reached(601, after: 2))
}

@Test func mixedArrays() {
    let input = Array(-64...64)
    #expect(samples(input, offset: 3) == Array(-61...67))
    #expect(shifted(input) == Array(-60...67) + [-61])
    #expect(shifted([]).isEmpty)
    #expect(input == Array(-64...64))
}

@Test func roundTripThroughStockDependency() {
    #expect(summary([]) == "")
    let values = Array(-64...64)
    #expect(summary(values) == (-63...65).map { String($0) }.joined(separator: ", "))
    #expect(values == Array(-64...64))
}

@Test func importedStringArray() {
    for values in [[], [0], [Int.min, -1, Int.max], Array(-64...64)] {
        #expect(readingNames(values) == values.map { String($0) })
        #expect(joinedReadings(values) == render(values, offset: 0))
    }
}

@Test func importedNamespace() {
    #if os(Linux)
    #expect(String(reflecting: DisplayName.self) == "Measurements.DisplayName")
    #expect(_typeByName(_mangledTypeName(DisplayName.self)!) == DisplayName.self)
    #endif
    let long = String(repeating: "Swift 🛰", count: 10)
    for suffix: String? in [nil, "", "2", long] {
        let expected = suffix.map { $0.isEmpty ? long : "\(long) (\($0))" } ?? long
        #expect(DisplayName.format(title: long, suffix: suffix) == expected)
        #expect(caption(long, extra: suffix) == expected)
    }
}

#if os(Linux)
import Foundation
import WireValues

@inline(never) private func checkID<T: Identifiable>(_ value: T, expected: String) {
    let key = value.id
    precondition(T.ID.self == String.self)
    precondition(key as? String == expected)
    let labels = [key: 42]
    precondition(labels[value.id] == 42)
    precondition(value[keyPath: \.id] == key)
}

@inline(never) private func erasedID(_ value: Any) -> String? {
    (value as? any Identifiable)?.id as? String
}

@Test func importedStringIdentity() throws {
    let key = String(repeating: "long id 🙌", count: 40)
    let item = Selector(key: key, active: true)
    checkID(item, expected: key)
    checkID(Selector(key: key, active: false), expected: "inactive")
    #expect(item.id == key && erasedID(item) == key)
    #expect(item[keyPath: \.id] == key)
    let stored = Inventory(serial: 3, id: key, title: "hardware")
    checkID(stored, expected: key)
    #expect(stored.id == key && erasedID(stored) == key)
    let decoder = JSONDecoder()
    let data = try JSONEncoder().encode(item)
    let fields = try JSONSerialization.jsonObject(with: data) as? [String:Any]
    #expect(fields?["id"] == nil)
    let copy = try decoder.decode(Selector.self, from: data)
    #expect(copy == item && copy.id == key)
    checkID(Ticket(id: key), expected: key)
    #expect(erasedID(42) == nil)
}

@Test func optionalDoubleField() throws {
    #expect(MemoryLayout<Bill>.size == 33 && MemoryLayout<Bill>.stride == 40)
    #expect(Bill() == Bill(count: 0, units: 0, balance: 0, price: nil))
    let usage = Bill(count: Int64.max, units: Int64.min, balance: 1 << 40, price: 1.25)
    let encoder = JSONEncoder(), decoder = JSONDecoder()
    var changed = usage
    changed.count = -1
    changed.price = nil
    let list = [usage, changed, Bill()]
    let copies = try decoder.decode([Bill].self, from: encoder.encode(list))
    #expect(copies == list && Set(copies).count == 3)
    #expect((copies as Any) as? [Bill] == list)
    #expect(usage.price == 1.25 && usage.count == Int64.max)
    #expect(changed.price == nil && changed.count == -1)
    let positive = Bill(price: 0.0)
    let negative = Bill(price: -0.0)
    #expect(positive == negative && positive.hashValue == negative.hashValue)
    #expect(negative.price?.bitPattern == Double(-0.0).bitPattern)
    #expect(Set([positive, negative]).count == 1)
    let nan = Bill(price: .nan)
    #expect(nan != nan)
    #expect(Bill(price: .infinity).price == .infinity)
    let omitted = try encoder.encode(Bill())
    #expect(!String(decoding: omitted, as: UTF8.self).contains("price"))
    do {
        _ = try decoder.decode(Bill.self, from: Data(#"{"count":1,"units":2,"balance":3,"price":"bad"}"#.utf8))
        Issue.record("accepted String as Double")
    } catch DecodingError.typeMismatch(_, let context) {
        #expect(context.codingPath.map(\.stringValue) == ["price"])
    }
}

@Test func importedNestedEnums() throws {
    let encoder = JSONEncoder(), decoder = JSONDecoder()
    encoder.outputFormatting = [.sortedKeys]
    #expect(MemoryLayout<NotificationItem>.size == 17)
    #expect(MemoryLayout<NotificationItem?>.size == 17)
    #expect(MemoryLayout<NamedValue>.size == 40)
    #expect(MemoryLayout<ShortPair>.size == 32)
    #expect(MemoryLayout<Stamp>.size == 24)
    let item = NotificationItem(sender: "m", state: .delivered)
    #expect(NotificationItem.State(rawValue: "sent-out") == .delivered)
    #expect(NotificationItem.State(rawValue: "delivered") == nil)
    #expect(item.state.rawValue == "sent-out")
    let wire = try encoder.encode(item)
    #expect(String(decoding: wire, as: UTF8.self) == #"{"sender":"m","state":"sent-out"}"#)
    let copy = try decoder.decode(NotificationItem.self, from: wire)
    #expect(copy == item && copy.hashValue == item.hashValue)
    #expect([item: true][copy] == true)
    #expect(Mirror(reflecting: copy).children.first(where: { $0.label == "state" })?.value as? NotificationItem.State == .delivered)
    let raw = try encoder.encode([item.state])
    #expect(try decoder.decode([NotificationItem.State].self, from: raw) == [.delivered])
    do {
        _ = try decoder.decode(NotificationItem.self, from: Data(#"{"sender":"m","state":"bad"}"#.utf8))
        Issue.record("invalid nested tag decoded")
    } catch DecodingError.dataCorrupted(let context) {
        #expect(context.codingPath.map(\.stringValue) == ["state"])
    }
    let text = String(repeating: "long string 🦊", count: 40)
    let original = NamedValue(name: text, state: .other)
    var changed = original
    changed.value = text
    changed.state = .hidden
    #expect(original.state == .other && changed != original)
    let array = [original, changed]
    #expect(try decoder.decode([NamedValue].self, from: encoder.encode(array)) == array)
    let pair = ShortPair(key: text, value: "xyz")
    #expect(pair.key == text && pair.value == "xyz")
    #expect(try decoder.decode(ShortPair.self, from: encoder.encode(pair)) == pair)
    let stamp = Stamp(number: 42, text: text)
    #expect(stamp.number == 42 && stamp.text == text)
    #expect(try decoder.decode(Stamp.self, from: encoder.encode(stamp)) == stamp)
}

private protocol HasBoundary { var boundary: Int { get } }
extension Channel: HasBoundary {}

@inline(never) private func viaWitness<T: HasBoundary>(_ value: T) -> Int { value.boundary }

@Test func importedEnumMembers() throws {
    let all = Array(Channel.allCases)
    #expect(all.count == 256)
    for (i, channel) in all.enumerated() {
        let expected = [0, 128, 255].contains(i) ? i : -1
        #expect(channel.boundary == expected)
        #expect(viaWitness(channel) == expected)
    }
    #expect(Channel(rawValue: "c255")?.boundary == 255)
    #expect(Channel(rawValue: "missing") == nil)
    let values = Array(ReadingSource.allCases)
    #expect(values.map(\.distance) == [0, 5000000000, nil])
    let titles = ["Here", "Somewhere else on the network", "Past"]
    for (i, value) in values.enumerated() {
        #expect(value.title == titles[i])
        #expect(value.pick(titles[0], titles[1], titles[2], enabled: true) == titles[i])
        #expect(value.pick(titles[0], titles[1], titles[2], enabled: false).isEmpty)
        #expect(value.matches(titles[i]))
        #expect(!value.matches(titles[(i + 1) % titles.count]))
    }
}

@Test func importedEnumWitnesses() throws {
    let sources = Array(ReadingSource.allCases)
    #expect(sources == [.local, .remote, .archive])
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    let wire = try encoder.encode(sources)
    #expect(String(decoding: wire, as: UTF8.self) == #"["local","other-device","archive"]"#)
    let decoded = try decoder.decode([ReadingSource].self, from: wire)
    #expect(Set(sources + decoded).count == 3)
    let labels = [ReadingSource.remote: "device"]
    #expect(labels[decoded[1]] == "device")
    do {
        _ = try decoder.decode([String: [ReadingSource]].self, from: Data(#"{"items":["bad"]}"#.utf8))
        Issue.record("invalid enum case decoded")
    } catch DecodingError.dataCorrupted(let context) {
        #expect(context.codingPath.count == 2)
        #expect(context.codingPath.first?.stringValue == "items")
        #expect(context.codingPath.last?.intValue == 0)
    }
}
#endif

#if os(Linux)
@Test func importedKeyedRecords() throws {
    @inline(never) func check<T: Codable & Equatable>(_ value: T, _ wire: String, _ count: Int) throws {
        #expect(MemoryLayout<T>.size == count * 8)
        #expect(MemoryLayout<T>.alignment == 8)
        #expect(MemoryLayout<T?>.size == count * 8 + 1)
        #expect(Mirror(reflecting: value).children.count == count)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(value)
        #expect(String(decoding: encoded, as: UTF8.self) == wire)
        let copy = try JSONDecoder().decode(T.self, from: encoded)
        #expect(copy == value)
        @inline(never) func box(_ item: Any) -> [Any] { [item, item] }
        let copies = box(value)
        #expect((copies[1] as? T) == value)
        let items: [T??] = [nil, .some(nil), .some(.some(copy))]
        guard case .none = items[0], case .some(.none) = items[1], case .some(.some(let last)) = items[2] else {
            Issue.record("nested Optional layout")
            return
        }
        #expect(last == value)
    }
    try check(Count(value: -2), #"{"value":-2}"#, 1)
    var size = Dimensions(columns: 6, rows: 10)
    let original = size
    size.rows += 3
    #expect(size.rows == 13 && original.rows == 10)
    #expect(size != original)
    #expect(Set([size, original, size]).count == 2)
    #expect([size: 1][Dimensions(columns: 6, rows: 13)] == 1)
    try check(size, #"{"columns":6,"rows":13}"#, 2)
    try check(Triple(a: 1, b: 2, c: 3), #"{"a":1,"b":2,"c":3}"#, 3)
    let bounds = Bounds(left: -2, top: 5, right: 20, bottom: 4)
    try check(bounds, #"{"bottom":4,"left":-2,"right":20,"top":5}"#, 4)
    #expect(bounds != Bounds(left: -2, top: 5, right: 20, bottom: 7))
    do {
        _ = try JSONDecoder().decode([Dimensions].self, from: Data(#"[{"columns":6}]"#.utf8))
        Issue.record("missing key accepted")
    } catch DecodingError.keyNotFound(let key, let context) {
        #expect(key.stringValue == "rows")
        #expect(context.codingPath.last?.intValue == 0)
    }
}

@Test func importedOptionalRecords() throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let decoder = JSONDecoder()
    let empty = Snapshot(count: 3, limit: nil)
    #expect(MemoryLayout<Snapshot>.size == 25)
    #expect(MemoryLayout<Snapshot>.stride == 32)
    #expect(empty.revision == 7 && empty.count == 3 && empty.limit == nil)
    let encoded = try encoder.encode(empty)
    #expect(String(decoding: encoded, as: UTF8.self) == #"{"count":3,"revision":7}"#)
    for text in [#"{"count":3}"#, #"{"count":3,"limit":null,"revision":"ignored"}"#] {
        let copy = try decoder.decode(Snapshot.self, from: Data(text.utf8))
        #expect(copy == empty)
        #expect([empty: 8][copy] == 8)
    }
    do {
        _ = try decoder.decode([Snapshot].self, from: Data("[{}]".utf8))
        Issue.record("defaulted var decoded without required key")
    } catch DecodingError.keyNotFound(let key, let context) {
        #expect(key.stringValue == "count")
        #expect(context.codingPath.last?.intValue == 0)
    }
    let mapping = Mapping(count: 3, size: 0)
    let wire = try encoder.encode(mapping)
    #expect(String(decoding: wire, as: UTF8.self) == #"{"n":3,"s":0}"#)
    let restored = try decoder.decode(Mapping.self, from: wire)
    #expect(restored.hidden == -9 && restored == mapping)
    do {
        _ = try decoder.decode([Mapping].self, from: Data(#"[{"s":false}]"#.utf8))
        Issue.record("invalid optional value decoded")
    } catch DecodingError.typeMismatch(_, let context) {
        #expect(context.codingPath.first?.intValue == 0)
        #expect(context.codingPath.last?.stringValue == "s")
    }
    var ranges = [RangePair]()
    for first: Int? in [nil, 0, Int.min] {
        for last: Int? in [nil, 0, Int.max] {
            let pair = RangePair(start: first, end: last)
            #expect(pair.start == first && pair.end == last)
            ranges.append(pair)
        }
    }
    let copies = try decoder.decode([RangePair].self, from: encoder.encode(ranges))
    #expect(copies == ranges)
    #expect(Set(copies + ranges).count == 9)
    ranges[8].start = nil
    ranges[8].end = nil
    #expect(ranges[8] == ranges[0])
    #expect(ranges[8].hashValue == ranges[0].hashValue)
    var other = mapping
    other.hidden = 0
    #expect(other != mapping)
}

@inline(never) func checkInline<T: Codable & Hashable>(_ a: T, _ b: T, _ size: Int, _ stride: Int) throws {
    precondition(MemoryLayout<T>.size == size && MemoryLayout<T>.stride == stride)
    precondition(MemoryLayout<T?>.size == size + 1)
    let items: [T] = [a, b, a]
    let optional: [T?] = [a, nil, b]
    let nested: [T??] = [.some(.some(a)), nil, .some(nil), .some(.some(b))]
    let erased: [Any] = [a, b, a]
    let copy = try JSONDecoder().decode([T].self, from: JSONEncoder().encode(items))
    precondition(copy == items && Set(copy).count == 2)
    precondition((erased[1] as? T) == b && (erased[2] as? T) == a)
    precondition(optional[1] == nil && optional[2] == b)
    guard case .some(.some(let first)) = nested[0], case .none = nested[1],
          case .some(.none) = nested[2], case .some(.some(let last)) = nested[3],
          first == a, last == b else { fatalError("nested optional tags") }
}

@Test func inlineRecordStorage() throws {
    try checkInline(Maybe(value: nil), Maybe(value: 0), 9, 16)
    try checkInline(Trailing(index: 3, value: nil), Trailing(index: 3, value: Int.max), 17, 24)
    try checkInline(Leading(value: nil, index: 4), Leading(value: Int.min, index: 4), 24, 24)
}

@Test func managedRecordStorage() throws {
    let long = String(repeating: "café 🐳", count: 16)
    let original = Entry(index: -3, title: long)
    #expect(original.body.isEmpty)
    var changed = original
    changed.body = long
    changed.title.append("!")
    changed.index = 8
    #expect(original.title == long && changed.title == long + "!")
    #expect(changed.body == long && original.index == -3)
    let bytes = try JSONEncoder().encode([original, changed])
    let decoded = try JSONDecoder().decode([Entry].self, from: bytes)
    #expect(decoded == [original, changed])
    #expect(Set(decoded + [original]).count == 2)
    let message = Message(sender: long, body: long)
    let erased: Any = message
    #expect((erased as? Message) == message)
    #expect(message.title.isEmpty && message.sender == long && message.body == long)
    do {
        _ = try JSONDecoder().decode(Message.self, from: Data(("{\"sender\":\"" + long + "\"}").utf8))
        Issue.record("missing required String")
    } catch DecodingError.keyNotFound(let key, _) {
        #expect(key.stringValue == "title")
    }
}

@Test func recordBooleanStorage() throws {
    #expect(attachmentFlag(true) && !attachmentFlag(false))
    struct Envelope {
        var value: WireValues.Attachment
        var marker: UInt8
    }
    @inline(never) func replace<T>(_ old: inout T, _ value: T) { old = value }
    let long = String(repeating: "item", count: 10)
    let item = WireValues.Attachment(title: long, location: long, count: 37, visible: true)
    #expect(WireValues.Attachment(title: long, location: long, count: 37) == item)
    #expect(!Header(key: "a", value: "b").active)
    var envelope = Envelope(value: item, marker: 0xc3)
    #expect(MemoryLayout<WireValues.Attachment>.size == 41 && MemoryLayout<WireValues.Attachment>.stride == 48)
    #expect(MemoryLayout<Envelope>.offset(of: \.marker) == 41)
    envelope.value.visible = false
    #expect(envelope.marker == 0xc3 && !envelope.value.visible)
    let hidden = envelope.value
    #expect(Set([hidden, item]).count == 2)
    replace(&envelope.value, item)
    #expect(envelope.marker == 0xc3 && envelope.value == item)
    let data = try JSONEncoder().encode([item, hidden])
    #expect(try JSONDecoder().decode([WireValues.Attachment].self, from: data) == [item, hidden])
    let header = Header(active: true, key: long, value: "value")
    #expect(MemoryLayout<Header>.size == 40)
    let encoded = try JSONEncoder().encode(header)
    #expect(try JSONDecoder().decode(Header.self, from: encoded) == header)
    #expect(header.active && header.key == long)
}

@Test func importedNullableStrings() throws {
    let long = String(repeating: "count 🥝", count: 40)
    var values: [DispatchNote] = []
    for a in [nil, "", long] as [String?] {
        for b in [nil, "", long] as [String?] {
            var item = DispatchNote(owner: long, name: "item", stage: .active, path: a, message: b)
            #expect(item.path == a && item.message == b && item.owner == long)
            #expect(item[keyPath: \.message] == b)
            values.append(item)
            item.path = b
            item.message = nil
            #expect(item.path == b && item.message == nil)
        }
    }
    #expect(Set(values).count == 9)
    #expect(MemoryLayout<DispatchNote>.size == 72)
    let data = try JSONEncoder().encode(values)
    #expect(try JSONDecoder().decode([DispatchNote].self, from: data) == values)
    let first = try JSONEncoder().encode(DispatchNote(owner: long, name: "item", stage: .active))
    let object = try JSONSerialization.jsonObject(with: first) as? [String: Any]
    #expect(object?["path"] == nil && object?["message"] == nil)
}
#endif

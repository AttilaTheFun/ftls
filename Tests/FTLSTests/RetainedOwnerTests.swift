// Stock Swift control for the retained callback ABI. The same file runs
// under Swift Testing and as an offline wasm32 reactor with no host imports.
private typealias Callback = @MainActor () throws -> [Int32]

@MainActor
private struct Owner {
    private var callback: Callback

    init(_ callback: @escaping Callback) { self.callback = callback }

    mutating func replace(_ new: @escaping Callback) { callback = new }

    func read() throws -> [Int32] { try callback() }
}

private enum Refusal: String, Error, CustomStringConvertible {
    var description: String { rawValue }

    case signature = "expected @MainActor () throws -> [Int32]"
    case nonthrowing = "nonthrowing closure cannot signal retirement"
    case stale = "retired callback"
    case recursion = "recursive callback"
    case depth = "limit of 8 nested callbacks"
    case capacity = "limit of 64 live boxes"
    case size = "limit of 256 capture bytes"
    case exhausted = "generation exhausted"
    case revision = "limit of 1 revision per guest"
}

private struct Mismatch: Error {
    let line: UInt
}

private func verify(_ condition: Bool, line: UInt = #line) throws {
    guard condition else { throw Mismatch(line: line) }
}

private final class Domain {}

private struct Ticket {
    let domain: Domain
    let slot: Int
    let generation: UInt64
}

@MainActor
private final class Box {
    let ticket: Ticket
    let body: Callback
    var retired = false
    var busy = false

    init(_ ticket: Ticket, _ body: @escaping Callback) {
        self.ticket = ticket
        self.body = body
    }
}

private struct Slot {
    weak var box: Box?
}

// A guest owns one immutable revision. The only strong reference to a
// published box is in the Swift closure and its copies, never in the table.
@MainActor
private final class Guest {
    private let domain = Domain()
    private var slots = Array(repeating: Slot(), count: 64)
    private var generation: UInt64
    private var depth = 0
    private(set) var dispatched = 0
    private var closed = false
    var live: Int { slots.count { $0.box != nil } }

    init(generation: UInt64 = 0) { self.generation = generation }

    // Test the declared parameter before Swift can promote a nonthrowing
    // expression to a throwing function. No symbol names select this ABI.
    private static func check(_ parameter: Any.Type) throws {
        if parameter == (@MainActor () -> [Int32]).self { throw Refusal.nonthrowing }
        guard parameter == Callback.self else { throw Refusal.signature }
    }

    func make<C>(parameter: Any.Type = Callback.self, _ capture: () throws -> C,
                 call: @escaping @MainActor (Guest, Ticket, C) throws -> [Int32]) throws -> (Ticket, Callback) {
        try Self.check(parameter)
        guard MemoryLayout<C>.stride <= 256 else { throw Refusal.size }
        guard !closed else { throw Refusal.revision }
        // Capture evaluation can throw or reenter. Only publish after it
        // returns, and recheck the guest before assigning a fresh ticket.
        let value = try capture()
        guard !closed else { throw Refusal.revision }
        guard generation < .max else { throw Refusal.exhausted }
        guard let slot = slots.firstIndex(where: { $0.box == nil }) else { throw Refusal.capacity }
        generation += 1
        let ticket = Ticket(domain: domain, slot: slot, generation: generation)
        let box = Box(ticket) { try call(self, ticket, value) }
        slots[slot].box = box
        return (ticket, { [box] in
            try withExtendedLifetime(box) { try self.invoke(ticket) }
        })
    }

    func retire(_ ticket: Ticket) throws { try lookup(ticket).retired = true }

    func discard() { closed = true }

    private func lookup(_ ticket: Ticket) throws -> Box {
        guard !closed, ticket.domain === domain, slots.indices.contains(ticket.slot),
              let box = slots[ticket.slot].box, box.ticket.generation == ticket.generation,
              !box.retired else { throw Refusal.stale }
        return box
    }

    func invoke(_ ticket: Ticket) throws -> [Int32] {
        let box = try lookup(ticket)
        guard !box.busy else { throw Refusal.recursion }
        guard depth < 8 else { throw Refusal.depth }
        dispatched += 1
        box.busy = true
        depth += 1
        defer {
            depth -= 1
            box.busy = false
        }
        return try box.body()
    }
}

@MainActor
private func refused<T>(_ reason: Refusal, _ attempt: () throws -> T) throws {
    do {
        _ = try attempt()
        throw Mismatch(line: #line)
    } catch let actual as Refusal {
        try verify(actual == reason)
    }
}

private final class Fault: Error {}
private final class Lifetime {}

@MainActor
private func makeOwner(_ guest: Guest, _ source: [Int32]) throws -> (Ticket, Owner) {
    let (ticket, callback) = try guest.make({ (source, Int32(11)) }) { _, _, pair in
        pair.0 + [pair.1]
    }
    return (ticket, Owner(callback))
}

@MainActor
private func ownership(_ guest: Guest) throws -> Ticket {
    var source: [Int32] = [2, 5, -7]
    let (ticket, stored) = try makeOwner(guest, source)
    var owner = stored
    source[0] = 99
    let fault = Fault()
    let (_, failure) = try guest.make({ fault }) { _, _, error in throw error }
    owner.replace(failure)
    for _ in 0..<2 {
        do {
            _ = try owner.read()
            throw Mismatch(line: #line)
        } catch let error as Fault {
            try verify(error === fault)
        }
    }
    let value = try stored.read()
    try verify(value == [2, 5, -7, 11] && source[0] == 99)
    try withExtendedLifetime(owner) { try verify(guest.live == 2) }
    let before = guest.dispatched
    try guest.retire(ticket)
    try refused(.stale) { try stored.read() }
    try verify(guest.dispatched == before)
    return ticket
}

@MainActor
private func partial(_ guest: Guest) throws {
    weak var witness: Lifetime?
    func first() -> Lifetime {
        let field = Lifetime()
        witness = field
        return field
    }
    func second() throws -> Int {
        try verify(witness != nil)
        throw Fault()
    }
    do {
        _ = try guest.make({ (first(), try second()) }) { _, _, _ in [] }
        throw Mismatch(line: #line)
    } catch is Fault {
        try verify(witness == nil && guest.live == 0)
    }
}

@MainActor
private func nesting(_ guest: Guest, _ stale: Ticket) throws {
    var chain: [Callback] = []
    var (ticket, leaf) = try guest.make({ () }) { _, _, _ in [42] }
    try verify(ticket.slot == stale.slot && ticket.generation != stale.generation)
    try refused(.stale) { try guest.invoke(stale) }
    let other = Guest(generation: ticket.generation - 1)
    let (foreign, held) = try other.make({ () }) { _, _, _ in [] }
    try verify(ticket.generation == foreign.generation && ticket.slot == foreign.slot)
    try withExtendedLifetime(held) { try refused(.stale) { try other.invoke(ticket) } }
    chain.append(leaf)
    for _ in 2...9 {
        (ticket, leaf) = try guest.make({ ticket }) { guest, _, previous in try guest.invoke(previous) }
        chain.append(leaf)
    }
    try refused(.depth) { try chain[8]() }
    let value = try chain[7]()
    try verify(value == [42])

    // A second invocation must reach the body again after unwinding.
    let before = guest.dispatched
    let (_, recursive) = try guest.make({ () }) { guest, id, _ in try guest.invoke(id) }
    for _ in 0..<2 { try refused(.recursion) { try recursive() } }
    try verify(guest.dispatched == before + 2)
}

@MainActor
private func limits(_ guest: Guest) throws {
    typealias Full = SIMD64<Int32>
    try verify(MemoryLayout<Full>.stride == 256)
    var owners: [Owner] = []
    for i in 0..<64 {
        let (_, callback) = try guest.make({ Full(repeating: Int32(i)) }) { _, _, value in [value[63]] }
        owners.append(Owner(callback))
    }
    try refused(.capacity) {
        let (_, next) = try guest.make({ () }) { _, _, _ in [] }
        owners[0].replace(next)
    }
    try verify(guest.live == 64)
    for (i, owner) in owners.enumerated() {
        let value = try owner.read()
        try verify(value == [Int32(i)])
    }
    owners.removeAll()
    try verify(guest.live == 0)
    try refused(.size) {
        try guest.make({ (Full(repeating: 0), UInt8(0)) }) { _, _, _ in [] }
    }
    let last = Guest(generation: .max - 1)
    let (id, final) = try last.make({ () }) { _, _, _ in [1] }
    try verify(id.generation == .max)
    for _ in 0..<2 { try refused(.exhausted) { try last.make({ () }) { _, _, _ in [] } } }
    let value = try final()
    try verify(value == [1])
    last.discard()
    try refused(.stale) { try final() }
    try refused(.revision) { try last.make({ () }) { _, _, _ in [] } }
}

@MainActor
private func checkOwner() throws {
    let guest = Guest()
    try refused(.nonthrowing) {
        try guest.make(parameter: (@MainActor () -> [Int32]).self, { () }) { _, _, _ in [] }
    }
    try refused(.signature) {
        try guest.make(parameter: (@MainActor () async throws -> [Int32]).self, { () }) { _, _, _ in [] }
    }
    try refused(.signature) {
        try guest.make(parameter: (() throws -> [Int32]).self, { () }) { _, _, _ in [] }
    }
    let stale = try ownership(guest)
    try verify(guest.live == 0)
    try partial(guest)
    try nesting(guest, stale)
    try verify(guest.live == 0)
    try limits(guest)
    try verify(guest.live == 0)
}

#if os(WASI)
@MainActor @_cdecl("check")
public func checkRetained() -> Int32 {
    do { try checkOwner(); return 1 } catch { return 0 }
}
#else
import Testing
@Test @MainActor func retainedOwnerControl() throws { try checkOwner() }
#endif

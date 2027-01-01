// Optional independent host. Build this file alone against WasmKit.
import Foundation
import WasmKit

let engine = Engine()
let pairs = [("client.wasm", "stock.txt"), ("edited.wasm", "edited-stock.txt")]
for (name, reference) in pairs {
    let guest = try parseWasm(bytes: Array(Data(contentsOf: URL(fileURLWithPath: name))))
    precondition(guest.imports.isEmpty)
    let lines = try String(contentsOfFile: reference, encoding: .utf8)
        .split(separator: "\n").filter { $0.hasPrefix("sample ") }
    precondition(lines.count == 484)
    for fresh in [true, false] {
        let loaded = try guest.instantiate(store: Store(engine: engine))
        for line in lines {
            let fields = line.split(separator: " ")
            let bits: [Value] = fields.dropFirst(3).map { .f64(UInt64($0, radix: 16)!) }
            let instance = fresh ? try guest.instantiate(store: Store(engine: engine)) : loaded
            let hit = try instance.exports[function: "hit"]!.invoke(Array(bits[0..<6]))
            let equal = try instance.exports[function: "sameSize"]!.invoke(Array(bits[2..<6]))
            let moved = try instance.exports[function: "move"]!.invoke(Array(bits[0..<6]))
            precondition(hit == [.i32(UInt32(fields[1])!)])
            precondition(equal == [.i32(UInt32(fields[2])!)])
            precondition(moved == Array(bits[6..<10]))
        }
        print("PASS WasmKit", name, fresh ? "fresh" : "reused", lines.count, "rows")
    }
}

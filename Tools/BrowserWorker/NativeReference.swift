// Cross-check the Swift host against a real browser guest, independently
// of the Shaker application and its stock Swift oracle.
import Foundation
import FTLS

private struct Sample: Decodable {
    let header: String
    let bytes: [UInt8]
}

private struct Expected: Decodable {
    let module: String
    let name: String
    let arguments: [String: Float]
}

@main
struct NativeReference {
    static func main() throws {
        typealias Schema = WasmModifierInterface
        var methods = [Schema.Method("ShakerScene", "oak"), .init("ShakerScene", "steel")]
        for name in ["varnished", "scratched", "dusty", "dirty", "rusty", "wet"] {
            methods.append(.init("ShakerScene", name, [.init("amount", .float, hasDefault: true)]))
        }
        methods.append(.init("Physics", "physical", [
            .init("mass", .float), .init("bounce", .float, hasDefault: true),
            .init("friction", .float, hasDefault: true),
        ]))
        methods.append(.init("Destruction", "destructible", [
            .init("energy", .float, hasDefault: true), .init("pieces", .int, hasDefault: true),
        ]))
        let schema = Schema(version: 2, module: "ShakerScene", receiver: "Node", entry: "weathered",
                            methods: methods, floatInputs: ["weight", "weathering"])
        func file(_ name: String) throws -> Data {
            try Data(contentsOf: URL(fileURLWithPath: name))
        }
        let source = try String(contentsOfFile: "FinishChoice.swift", encoding: .utf8)
        let generated = try schema.compile(SourceFile(name: "FinishChoice.swift", source: source), fuel: 3)
        let browser = try file("choice.wasm")
        precondition(browser.elementsEqual(generated))
        let samples = try JSONDecoder().decode([Sample].self, from: file("samples.json"))
        let expected = try JSONDecoder().decode([[Expected]].self, from: file("choices.json"))
        precondition(samples.count == 3 && expected.count == 5)
        for (sample, index) in zip(samples, [1, 0, 1]) {
            let decoded = try sample.bytes.withUnsafeBytes {
                try schema.decode(header: UInt64(sample.header)!, memory: $0)
            }
            precondition(decoded.count == expected[index].count)
            for (op, reference) in zip(decoded, expected[index]) {
                precondition(op.method.module == reference.module && op.method.name == reference.name)
                for field in op.method.parameters {
                    precondition(op[field.label] == reference.arguments[field.label].map(Schema.Argument.float))
                }
            }
        }
        print("Native Swift matched the Worker module byte for byte and decoded three Chromium buffers.")
    }
}

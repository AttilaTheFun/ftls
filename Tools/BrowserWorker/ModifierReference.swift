// Optional stock Swift oracle for Finish.swift. Replay the actual browser
// result on a copy, then compare the entire value to direct Swift execution.
import Foundation
import ShakerScene
import Physics
import Destruction

private struct Operation: Decodable {
    let module: String
    let name: String
    let arguments: [String: Float]
}

@main
struct ModifierReference {
    static func main() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: "operations.json"))
        let operations = try JSONDecoder().decode([Operation].self, from: data)
        let original = Node("vase")
        var candidate = original
        for op in operations {
            let args = op.arguments
            switch (op.module, op.name) {
            case ("ShakerScene", "steel"): candidate = candidate.steel()
            case ("ShakerScene", "dirty"): candidate = candidate.dirty()
            case ("ShakerScene", "wet"): candidate = candidate.wet()
            case ("Physics", "physical"): candidate = candidate.physical(mass: args["mass"]!)
            case ("Destruction", "destructible"):
                candidate = candidate.destructible(energy: args["energy"]!, pieces: Int(exactly: args["pieces"]!)!)
            default: fatalError("unexpected operation")
            }
        }
        precondition(original.components.isEmpty && original.id == candidate.id)
        precondition(candidate.components.count == 2 && candidate == finish(original))
        print("Replaying the browser commands matched the complete Shaker node built by Swift.")
    }
}

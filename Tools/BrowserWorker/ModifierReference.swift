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
        let edits = try Data(contentsOf: URL(fileURLWithPath: "snapshots.json"))
        let snapshots = try JSONDecoder().decode([[Operation]].self, from: edits)
        let inputs: [(Float, Float)] = [(1, 0.25), (1.75, 0.7), (1, 0.25)]
        precondition(inputs.count == snapshots.count)
        for (commands, input) in zip(snapshots, inputs) {
            precondition(commands.map(\.name) == ["steel", "rusty", "physical"])
            let edited = original.steel().rusty(amount: commands[1].arguments["amount"]!)
                .physical(mass: commands[2].arguments["mass"]!)
            precondition(edited == finish(original, weight: input.0, weathering: input.1))
        }
        let selections = try Data(contentsOf: URL(fileURLWithPath: "choices.json"))
        let choices = try JSONDecoder().decode([[Operation]].self, from: selections)
        let changes: [(Float, Float)] = [(1, 0.25), (1.75, 0.7), (1.75, 0.5), (1, 0.7), (1, 0.25)]
        precondition(changes.count == choices.count)
        for (commands, input) in zip(choices, changes) {
            var value = original
            for command in commands {
                switch (command.module, command.name) {
                case ("ShakerScene", "steel"): value = value.steel()
                case ("ShakerScene", "oak"): value = value.oak()
                case ("ShakerScene", "rusty"): value = value.rusty(amount: command.arguments["amount"]!)
                case ("Physics", "physical"): value = value.physical(mass: command.arguments["mass"]!)
                default: fatalError("unexpected conditional modifier")
                }
            }
            precondition(value.id == original.id && value == weathered(original, weight: input.0, weathering: input.1))
        }
        print("Five conditional modifier results matched stock Swift.")
        print("Three inspector snapshots matched stock Swift.")
        print("Replaying the browser commands matched the complete Shaker node built by Swift.")
    }
}

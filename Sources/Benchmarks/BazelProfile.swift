import ArgumentParser
import Foundation

/// Action wall intervals overlap. The summed duration measures aggregate
/// work. Its union measures how long at least one action was in progress.
struct BazelProfile: ParsableCommand {
    @Argument(help: "Uncompressed Bazel --profile JSON file.") var path: String
    @Option(help: "Elapsed seconds printed by Bazel for this invocation.") var elapsed: Double
    @Option(help: "Include action details for matching label fragments.") var matching: [String] = []

    struct Trace: Decodable {
        let traceEvents: [Event]
        struct Event: Decodable {
            let cat: String?
            let name: String?
            let ph: String?
            let ts: Double?
            let dur: Double?
            let args: Details?
            struct Details: Decodable { let mnemonic: String? }
        }
    }

    struct Action {
        let name: String
        let kind: String
        let start: Double
        let end: Double
    }

    static func union(_ actions: [Action]) -> Double {
        var end = -Double.infinity, total = 0.0
        for item in actions.sorted(by: { $0.start < $1.start }) {
            total += max(0, item.end - max(item.start, end))
            end = max(end, item.end)
        }
        return total
    }

    func run() throws {
        guard elapsed.isFinite, elapsed > 0 else { throw ValidationError("expected positive elapsed seconds") }
        let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        let trace = try JSONDecoder().decode(Trace.self, from: data)
        let actions = trace.traceEvents.compactMap { event -> Action? in
            guard event.cat == "action processing", event.ph == "X", let start = event.ts,
                  let duration = event.dur, duration >= 0 else { return nil }
            return Action(name: event.name ?? "", kind: event.args?.mnemonic ?? "unknown",
                          start: start, end: start + duration)
        }
        let compile = actions.filter { ["SwiftCompile", "FTLSCompile"].contains($0.kind) }
        let wall = elapsed * 1000, active = Self.union(actions) / 1000
        guard active <= wall + 1 else { throw Failure("check that elapsed seconds match this profile") }
        print("elapsed_ms=\(wall) action_union_ms=\(active) outside_actions_ms=\(max(0, wall - active))")
        print("compile_union_ms=\(Self.union(compile) / 1000) total_action_count=\(actions.count)")
        for (kind, group) in Dictionary(grouping: actions, by: \.kind).sorted(by: { $0.key < $1.key }) {
            let sum = group.reduce(0.0) { $0 + ($1.end - $1.start) }
            print("\(kind) count=\(group.count) sum_ms=\(sum / 1000) union_ms=\(Self.union(group) / 1000)")
        }
        for item in actions where matching.contains(where: { item.name.contains($0) }) {
            print("\(item.kind) ms=\((item.end - item.start) / 1000) \(item.name)")
        }
    }
}

func checkProfileIntervals() throws {
    let spans = [(8.0, 12.0), (5.0, 6.0), (1.0, 9.0), (20.0, 25.0), (21.0, 25.0)]
    let actions = spans.map { BazelProfile.Action(name: "", kind: "", start: $0.0, end: $0.1) }
    guard BazelProfile.union(actions) == 16, BazelProfile.union([]) == 0 else {
        throw Failure("incorrect Bazel trace interval union")
    }
}

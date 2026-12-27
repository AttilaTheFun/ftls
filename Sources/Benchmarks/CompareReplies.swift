import ArgumentParser
import Foundation

func canonicalReply(_ bytes: Data) throws -> Data {
    let object = try JSONSerialization.jsonObject(with: bytes)
    return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

/// Compare matching launches and requests, even after the first mismatch.
/// A second comparison against the stock run's first follow-up reply
/// exposes variability shared by both binaries.
struct CompareReplies: ParsableCommand {
    @Argument(help: "Stock --replies directory for one fixture.") var stock: String
    @Argument(help: "Mixed --replies directory for the same fixture.") var mixed: String
    @Option(help: "Expected launches per binary.") var runs = 5
    @Option(help: "Expected additional requests per launch.") var requests = 10

    private func checkedDirectory(_ path: String) throws -> URL {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(atPath: path)
        guard files.filter({ $0.hasSuffix(".json") }).count == runs * (requests + 1) else {
            throw Failure("unexpected reply count in \(path)")
        }
        return url
    }

    private func read(_ directory: URL, _ file: String) throws -> Data {
        let url = directory.appendingPathComponent(file)
        let data = try Data(contentsOf: url)
        let reply = try JSONDecoder().decode(Headless.Answer.self, from: data)
        guard reply.ok == true, let screen = reply.screen,
              screen.texts?.isEmpty == false || screen.elements?.contains(where: { $0.label != nil }) == true else {
            throw Failure("invalid screen in \(url.path)")
        }
        return try canonicalReply(data)
    }

    struct Counts: Equatable {
        var pairs = 0
        var different = 0
        var stockVariations = 0
        var mixedVariations = 0
    }

    func compare(report: (String) -> Void) throws -> [Counts] {
        guard (1...100).contains(runs), (1...1000).contains(requests) else {
            throw ValidationError("invalid sample count")
        }
        let left = try checkedDirectory(stock), right = try checkedDirectory(mixed)
        guard left.resolvingSymlinksInPath() != right.resolvingSymlinksInPath() else {
            throw ValidationError("use distinct reply directories")
        }
        let baseline = try read(left, "1-2.json")
        var groups = [Counts(), Counts()]
        for launch in 1...runs {
            for request in 1...(requests + 1) {
                let file = "\(launch)-\(request).json"
                let a = try read(left, file), b = try read(right, file)
                let index = request == 1 ? 0 : 1
                groups[index].pairs += 1
                if a != baseline { groups[index].stockVariations += 1 }
                if b != baseline { groups[index].mixedVariations += 1 }
                if a != b {
                    groups[index].different += 1
                    report("mismatch \(file)")
                }
            }
        }
        return groups
    }

    func run() throws {
        let groups = try compare { print($0) }
        for (phase, g) in zip(["first", "later"], groups) {
            print("\(phase) pairs=\(g.pairs) different=\(g.different) stock_variations=\(g.stockVariations) mixed_variations=\(g.mixedVariations)")
        }
        guard groups.allSatisfy({ $0.different == 0 }) else { throw Failure("headless replies differ") }
    }
}

func checkReplyComparison() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
    let normal = Data(#"{"ok":true,"screen":{"texts":["a","b"]}}"#.utf8)
    let reordered = Data(#"{"screen":{"texts":["a","b"]},"ok":true}"#.utf8)
    let changed = Data(#"{"screen":{"texts":["b","a"]},"ok":true}"#.utf8)
    for dir in [a, b] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try normal.write(to: dir.appendingPathComponent("1-1.json"))
        try reordered.write(to: dir.appendingPathComponent("1-2.json"))
    }
    let command = try CompareReplies.parse([a.path, b.path, "--runs", "1", "--requests", "1"])
    try changed.write(to: b.appendingPathComponent("1-1.json"))
    let groups = try command.compare { _ in }
    guard groups == [.init(pairs: 1, different: 1, mixedVariations: 1), .init(pairs: 1)] else {
        throw Failure("incorrect headless reply comparison")
    }
    try normal.write(to: b.appendingPathComponent("1-2.json"))
    try reordered.write(to: b.appendingPathComponent("1-1.json"))
    guard try command.compare(report: { _ in }) == [.init(pairs: 1), .init(pairs: 1)] else {
        throw Failure("object key order affected comparison")
    }
    try FileManager.default.removeItem(at: b.appendingPathComponent("1-2.json"))
    guard (try? command.compare(report: { _ in })) == nil else { throw Failure("accepted incomplete capture") }
}

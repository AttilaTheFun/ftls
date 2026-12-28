import Foundation
import FTLS

/// Singleplex transport shared by the timed and correctness-only replays.
final class EditWorker {
    private struct Request: Encodable { let requestId: Int, arguments: [String] }
    struct Reply: Decodable { let requestId: Int, exitCode: Int, output: String }
    private let process = Process(), input = Pipe(), output = Pipe()
    private var id = 0

    init(driver: String) throws {
        process.executableURL = URL(fileURLWithPath: driver)
        process.arguments = ["--persistent_worker"]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
    }

    deinit {
        if process.isRunning { process.terminate() }
    }

    func finish() throws {
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure("worker failed at shutdown") }
    }

    func send(_ args: [String], timed: Bool = false) throws -> (reply: Reply, ms: Double) {
        id += 1
        let request = try JSONEncoder().encode(Request(requestId: id, arguments: args)) + Data([10])
        let start = timed ? ContinuousClock.now : nil
        try input.fileHandleForWriting.write(contentsOf: request)
        var data = Data()
        repeat {
            let piece = output.fileHandleForReading.availableData
            guard !piece.isEmpty, data.count + piece.count < 1_048_576 else {
                throw Failure("incomplete or oversized worker reply")
            }
            data.append(piece)
        } while data.last != 10
        let elapsed = start.map(milliseconds) ?? 0
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.requestId == id else { throw Failure("worker returned the wrong request ID") }
        return (reply, elapsed)
    }
}

/// Replay the same interleaved edits in a single worker, alternating
/// between a fresh session and a persistent one on each round.
func measureWorkerEdits(_ sources: URL, driver: String, runs: Int) throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: temp) }
    let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
    struct Module {
        let name: String
        let inputs: [URL]
        let original: String
        let output: URL
    }
    let modules = try ["SymbolLayout", "TextHelpers", "DigitParsing"].map { name -> Module in
        let paths = files.filter {
            $0.lastPathComponent.hasPrefix(name + "_") && $0.pathExtension == "swift"
        }.sorted { $0.path < $1.path }
        let inputs = try paths.map { source in
            let copy = temp.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: copy)
            return copy
        }
        guard let first = inputs.first else { throw Failure("missing \(name) sources") }
        return Module(name: name, inputs: inputs, original: try String(contentsOf: first, encoding: .utf8),
                      output: temp.appendingPathComponent(name + ".o"))
    }
    let worker = try EditWorker(driver: driver)
    var reference = [String: Data]()
    var samples = [String: [Double]]()
    for trial in 0...runs {
        for module in modules {
            var text = module.original
            guard let brace = text.firstIndex(of: "{") else { throw Failure("missing function body") }
            text.insert(contentsOf: " /* edit \(trial) */ ", at: text.index(after: brace))
            try text.write(to: module.inputs[0], atomically: true, encoding: .utf8)
        }
        for incremental in [trial.isMultiple(of: 2), !trial.isMultiple(of: 2)] {
            var elapsed = 0.0
            var parsed = 0, reused = 0
            for module in modules {
                var args = ["-module-name", module.name, "-Onone", "--fast", "--ftls-runtime", "--timings",
                            "-c", "-o", module.output.path]
                if incremental { args.append("-incremental") }
                args += module.inputs.map(\.path)
                if FileManager.default.fileExists(atPath: module.output.path) {
                    try FileManager.default.removeItem(at: module.output)
                }
                let (reply, sample) = try worker.send(args, timed: true)
                elapsed += sample
                guard reply.exitCode == 0 else { throw Failure(reply.output) }
                let metrics = try JSONDecoder().decode(Metrics.self, from: Data(reply.output.utf8))
                parsed += metrics.filesParsed
                reused += metrics.functionsReused
                let object = try Data(contentsOf: module.output)
                if let old = reference[module.name], old != object { throw Failure("object changed after comment edit") }
                reference[module.name] = object
            }
            if trial > 0 {
                let mode = incremental ? "incremental" : "fresh"
                samples[mode, default: []].append(elapsed)
                print("run \(trial) \(mode) ms \(elapsed) filesParsed \(parsed) functionsReused \(reused)")
            }
        }
    }
    try worker.finish()
    for mode in samples.keys.sorted() {
        let values = samples[mode]!.sorted()
        print("median \(mode) ms \((values[(runs-1)/2] + values[runs/2]) / 2)")
    }
}

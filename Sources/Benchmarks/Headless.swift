import ArgumentParser
import Foundation

/// Measure the same observable boundary for each binary. Start before
/// process launch and stop at the newline of a complete ls response.
struct Headless: ParsableCommand {
    @Argument(help: "Isomer headless executable.") var binary: String
    @Option(help: "Independent launches.") var runs = 5
    @Option(help: "Additional ls round trips per launch.") var requests = 10
    @Option(help: "Required visible text fragment. Repeat for multiple checks.") var expect: [String] = []
    @Option(help: "Verify each FTLS definition in these manifests against nm.") var manifest: [String] = []
    @Flag(help: "Verify linked definitions without launching the application.")
    var symbolsOnly = false
    @Option(help: "Check the overlay Sources.json against linked declarations and summarize original ranges.")
    var sourceMap: String?
    @Option(help: "Save the first ls reply for structural comparison.") var screen: String?

    @Option(help: "Require each ls result to match this stock JSON reply.") var compareScreen: String?
    @Option(help: "Record each JSON response for diagnosing startup differences.") var replies: String?

    private struct Answer: Decodable {
        let ok: Bool?
        let screen: Screen?
        struct Screen: Decodable {
            let texts: [String]?
            let elements: [Element]?
        }
        struct Element: Decodable { let label: String? }
    }

    private struct Manifest: Decodable {
        let compiler: String
        let module: String
        let sources: [Input]
        struct Input: Decodable {
            let path: String
            let symbols: [String]
            let declarations: [String]?
            let lines: Int
            let object: String?
        }
    }

    private func definitions() throws {
        guard !manifest.isEmpty else {
            if sourceMap != nil { throw ValidationError("--source-map requires --manifest") }
            return
        }
        var implementations: [LinkedBody] = []
        var symbols = Set<String>()
        var sources: [String] = []
        for path in manifest {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
            let report = try JSONDecoder().decode(Manifest.self, from: bytes)
            guard report.compiler == "FTLS", !report.sources.isEmpty else { throw Failure("invalid FTLS report \(path)") }
            for file in report.sources {
                guard file.object != nil else { throw Failure("no object for \(file.path)") }
                if sourceMap != nil {
                    guard let names = file.declarations, names.count == file.symbols.count else {
                        throw Failure("missing declaration map for " + file.path)
                    }
                    for (name, symbol) in zip(names, file.symbols) {
                        implementations.append(LinkedBody(module: report.module, file: file.path, name: name, symbol: symbol))
                    }
                }
                for name in file.symbols {
                    #if os(macOS)
                    let symbol = "_" + name
                    #else
                    let symbol = name
                    #endif
                    guard symbols.insert(symbol).inserted else {
                        throw Failure("duplicate manifest definition \(symbol)")
                    }
                }
                sources.append("linked module=\(report.module) source=\(file.path) lines=\(file.lines) symbols=\(file.symbols)")
            }
        }
        guard !symbols.isEmpty else { throw Failure("no definitions in supplied manifests") }

        // Consume nm incrementally. Keeping all of a large app's Swift
        // symbols as Strings would dwarf the report we're checking.
        let initials = Set(symbols.compactMap { $0.utf8.first })
        let reader = Process(), output = Pipe()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        #if os(Linux)
        reader.arguments = ["nm", "--defined-only", binary]
        #else
        reader.arguments = ["nm", "-U", binary]
        #endif
        reader.standardOutput = output
        try reader.run()
        var bytes = Data()
        while true {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            if symbols.isEmpty { continue }
            bytes.append(chunk)
            guard let end = bytes.lastIndex(of: 10) else { continue }
            for line in bytes[..<end].split(whereSeparator: { $0 == 10 }) {
                if let space = line.lastIndex(of: 32) {
                    let name = line[(space + 1)...]
                    if let first = name.first, initials.contains(first) {
                        symbols.remove(String(decoding: name, as: UTF8.self))
                    }
                }
            }
            bytes.removeSubrange(...end)
        }
        reader.waitUntilExit()
        guard reader.terminationStatus == 0 else { throw Failure("nm failed") }
        guard symbols.isEmpty else { throw Failure("missing linked definitions \(symbols.sorted())") }
        for source in sources { print(source) }
        if let sourceMap { try reportCoverage(sourceMap, implementations) }
    }

    private func canonicalReply(_ bytes: Data) throws -> Data {
        let object = try JSONSerialization.jsonObject(with: bytes)
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    func run() throws {
        guard (1...100).contains(runs), (1...1000).contains(requests) else { throw ValidationError("invalid sample count") }
        let directory = replies.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        let reference = try compareScreen.map { try canonicalReply(Data(contentsOf: URL(fileURLWithPath: $0))) }
        let url = URL(fileURLWithPath: binary).resolvingSymlinksInPath()
        print("headless executable_bytes=\(try fileSize(url))")
        if symbolsOnly && manifest.isEmpty { throw ValidationError("--symbols-only requires a manifest") }
        try definitions()
        if symbolsOnly { return }
        let measureRSS = FileManager.default.isExecutableFile(atPath: "/usr/bin/time")
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        for sample in 0..<runs {
            var command = [url.path]
            #if os(Linux)
            if measureRSS { command = ["/usr/bin/time", "-f", "%M", "-o", scratch.path] + command }
            if available("timeout") { command = ["timeout", "120"] + command }
            #endif
            let child = Process(), input = Pipe(), output = Pipe()
            child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            child.arguments = command
            child.standardInput = input
            child.standardOutput = output
            let request = Data("{\"cmd\":\"ls\"}\n".utf8)
            var times: [Double] = []
            var first = Data()
            let start = ContinuousClock.now
            try child.run()
            defer {
                try? input.fileHandleForWriting.close()
                if child.isRunning { child.terminate() }
            }
            for i in 0...requests {
                let before = i == 0 ? start : ContinuousClock.now
                try input.fileHandleForWriting.write(contentsOf: request)
                var data = Data()
                repeat {
                    let piece = output.fileHandleForReading.availableData
                    guard !piece.isEmpty, data.count + piece.count <= 32 * 1024 * 1024 else {
                        throw Failure("incomplete or oversized headless reply")
                    }
                    data.append(piece)
                } while data.last != 10
                times.append(milliseconds(before))
                if let directory {
                    try data.write(to: directory.appendingPathComponent("\(sample + 1)-\(i + 1).json"), options: .atomic)
                }
                let answer = try JSONDecoder().decode(Answer.self, from: data)
                guard answer.ok == true, let view = answer.screen else { throw Failure("ls failed") }
                let texts = (view.texts ?? []) + (view.elements ?? []).compactMap(\.label)
                guard !texts.isEmpty, expect.allSatisfy({ item in texts.contains { $0.contains(item) } }) else {
                    throw Failure("unexpected screen from \(binary)")
                }
                if let reference, try canonicalReply(data) != reference {
                    if let screen {
                        let mismatch = URL(fileURLWithPath: screen).appendingPathExtension("mismatch")
                        try data.write(to: mismatch, options: .atomic)
                    }
                    throw Failure("headless response differs from stock on launch \(sample + 1), request \(i + 1)")
                }
                if i == 0 { first = data }
            }
            try input.fileHandleForWriting.close()
            _ = output.fileHandleForReading.readDataToEndOfFile()
            child.waitUntilExit()
            guard child.terminationStatus == 0 else { throw Failure("headless process failed") }
            if sample == 0, let screen { try first.write(to: URL(fileURLWithPath: screen), options: .atomic) }
            var rss = "unavailable"
            #if os(Linux)
            if measureRSS { rss = try String(contentsOf: scratch, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) }
            #endif
            let launch = times.removeFirst()
            print("sample=\(sample) startup_ms=\(launch) peak_kib=\(rss) ls_ms=\(times) response_bytes=\(first.count)")
        }
    }
}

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
    @Option(help: "Save the first ls reply for structural comparison.") var screen: String?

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
            let lines: Int
            let object: String?
        }
    }

    private func definitions() throws {
        guard !manifest.isEmpty else { return }
        #if os(Linux)
        let output = try inspectSymbols(["nm", "--defined-only", binary])
        #else
        let output = try inspectSymbols(["nm", "-U", binary])
        #endif
        let symbols = Set(output.split(separator: "\n").compactMap {
            $0.split(whereSeparator: \.isWhitespace).last.map(String.init)
        })
        var seen = Set<String>()
        for path in manifest {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
            let report = try JSONDecoder().decode(Manifest.self, from: bytes)
            guard report.compiler == "FTLS", !report.sources.isEmpty else { throw Failure("invalid FTLS report \(path)") }
            for file in report.sources {
                guard file.object != nil else { throw Failure("no object for \(file.path)") }
                for name in file.symbols {
                    #if os(macOS)
                    let symbol = "_" + name
                    #else
                    let symbol = name
                    #endif
                    guard seen.insert(symbol).inserted, symbols.contains(symbol) else {
                        throw Failure("duplicate or missing linked definition \(symbol)")
                    }
                }
                print("linked module=\(report.module) source=\(file.path) lines=\(file.lines) symbols=\(file.symbols)")
            }
        }
        guard !seen.isEmpty else { throw Failure("no definitions in supplied manifests") }
    }

    func run() throws {
        guard (1...100).contains(runs), (1...1000).contains(requests) else { throw ValidationError("invalid sample count") }
        let url = URL(fileURLWithPath: binary).resolvingSymlinksInPath()
        print("headless executable_bytes=\(try fileSize(url))")
        try definitions()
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
                let answer = try JSONDecoder().decode(Answer.self, from: data)
                guard answer.ok == true, let view = answer.screen else { throw Failure("ls failed") }
                let texts = (view.texts ?? []) + (view.elements ?? []).compactMap(\.label)
                guard !texts.isEmpty, expect.allSatisfy({ item in texts.contains { $0.contains(item) } }) else {
                    throw Failure("unexpected screen from \(binary)")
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

private func inspectSymbols(_ args: [String]) throws -> String {
    try run(args)
}

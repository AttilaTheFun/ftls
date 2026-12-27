import ArgumentParser
import Foundation
import FTLS

/// Isolate compilation of the exact lifted files from Bazel analysis,
/// interface materialization, archiving, application linking and UI tests.
struct ApplicationModule: ParsableCommand {
    @Option var module: String
    @Flag var runtime = false
    @Option var driver: String
    @Option var runs = 5
    @Argument var sources: [String]

    func run() throws {
        guard let platform = hostPlatform, (1...100).contains(runs), !sources.isEmpty else {
            throw ValidationError("expected 1 to 100 runs and Swift files on an ARM64 host")
        }
        let files = try sources.map {
            SourceFile(name: $0, source: try String(contentsOfFile: $0, encoding: .utf8))
        }
        let lines = files.reduce(0) { sum, file in
            sum + file.source.utf8.count(where: { $0 == 10 }) + (file.source.hasSuffix("\n") ? 0 : 1)
        }
        let target = Target.arm64(platform)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let output = temp.appendingPathComponent("Module.o")
        for optimize in [false, true] {
            let mode = optimize ? "-O" : "-Onone"
            let common = [mode, "-parse-as-library", "-module-name", module, "-swift-version", "6",
                          "-whole-module-optimization", "-c", "-o", output.path] + sources
            let commands = [["swiftc"] + common, [driver, "--fast"] + (runtime ? ["--ftls-runtime"] : []) + common]
            let compiler = Compiler(configuration: .init(typeChecking: .fast, optimize: optimize),
                                    module: NativeModule(module, runtime: runtime))
            var session = compiler.makeSession()
            for input in files { session.update(input) }
            let baseline = try session.compile(to: target)
            for i in 0..<runs {
                let start = ContinuousClock.now
                let clean = try compiler.compile(sources: files, to: target)
                try report(module + mode + ".clean", start, clean, lines)
                // Preserve semantics but invalidate one body. The application
                // edit test separately measures a change to generated code.
                let first = files[0]
                guard let brace = first.source.firstIndex(of: "{") else { throw Failure("missing function body") }
                var text = first.source
                text.insert(contentsOf: " /* sample \(i) */ ", at: text.index(after: brace))
                let input = SourceFile(name: first.name, source: text)
                let edit = ContinuousClock.now
                session.update(input)
                let updated = try session.compile(to: target)
                try report(module + mode + ".comment", edit, updated, lines)
                guard baseline.bytes == clean.bytes, updated.bytes == clean.bytes, updated.metrics.filesParsed == 1 else {
                    throw Failure("edited and original objects differ after comment-only edit")
                }
            }
            // Warm both drivers before alternating their order.
            for i in 0...runs {
                for n in [i % 2, 1 - (i % 2)] {
                    try measureCommand(module + (i == 0 ? ".warmup" : ".cli"), commands[n], mode: mode,
                                       output: output, platform: platform, runs: 1)
                }
            }
        }
    }
}

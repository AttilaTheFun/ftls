import ArgumentParser
import Foundation
import FTLS

struct Failure: Error, CustomStringConvertible {
    var description: String
    init(_ message: String) { description = message }
}

@discardableResult
func run(_ command: [String], input: String? = nil) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = command
    let output = Pipe()
    process.standardOutput = output
    let pipe = Pipe()
    if input != nil { process.standardInput = pipe }
    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    try process.run()
    if let input {
        pipe.fileHandleForWriting.write(Data(input.utf8))
        pipe.fileHandleForWriting.closeFile()
    }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    done.wait()
    guard process.terminationStatus == 0 else { throw Failure("\(command[0]) failed") }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

func available(_ name: String) -> Bool {
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    return path.split(separator: ":").contains {
        FileManager.default.isExecutableFile(atPath: "\($0)/\(name)")
    }
}

func milliseconds(_ start: ContinuousClock.Instant) -> Double {
    let delta = start.duration(to: .now).components
    return Double(delta.seconds) * 1000 + Double(delta.attoseconds) / 1e15
}

struct Benchmarks: AsyncParsableCommand {
    @Option(help: "Path to the FTLS swiftc product for CLI and server checks.")
    var driver: String?
    @Option(help: "Number of generated functions.") var functions = 1000
    @Option(help: "Include a parallel clean build with this many tasks.") var jobs = 1
    @Option(help: "Timed builds per workload.") var runs = 3
    @Flag(help: "Include native object compilation by available toolchains.")
    var compare = false
    @Flag(help: "Check ARM64 execution without requiring Node.") var nativeOnly = false
    @Flag(help: "Measure only the generated workloads.") var generatedOnly = false
    @Flag(help: "Compare resident, mapped and buffered linking on a balanced call tree.") var linkOnly = false

    func run() async throws {
        guard (1...64).contains(jobs) else { throw ValidationError("use 1...64 jobs") }
        guard (1...100_000).contains(functions), (1...100).contains(runs) else {
            throw ValidationError("use 1...100000 functions and 1...100 runs")
        }
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BUILD_WORKSPACE_DIRECTORY"]
                       ?? FileManager.default.currentDirectoryPath)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        if linkOnly {
            try measureCallTree(count: functions, runs: runs, temp: temp)
            return
        }
        if !generatedOnly {
            try verify(root, temp, driver: driver, nativeOnly: nativeOnly)
            try verifyThree(root, temp, driver: driver, nativeOnly: nativeOnly)
            if compare, let platform = hostPlatform {
                try threeBuilds(root, temp, driver: driver, runs: runs, platform: platform)
                try compareExecution(temp, driver: driver, runs: runs, platform: platform)
            }
        }
        if !nativeOnly { try await measure(temp, count: functions, runs: runs, target: .wasm, driver: driver, compare: compare, jobs: jobs) }
        if let platform = hostPlatform {
            try await measure(temp, count: functions, runs: runs, target: .arm64(platform), driver: driver, compare: compare, jobs: jobs)
        } else if nativeOnly { throw Failure("native measurements require ARM64 macOS or Linux") }
    }
}

do {
    switch CommandLine.arguments.dropFirst().first {
    #if os(Linux)
    case "_bazel": try launchBazelClient()
    #endif
    case "compare-replies": CompareReplies.main(Array(CommandLine.arguments.dropFirst(2)))
    case "applications": ApplicationRounds.main(Array(CommandLine.arguments.dropFirst(2)))
    case "profile": BazelProfile.main(Array(CommandLine.arguments.dropFirst(2)))
    case "headless": Headless.main(Array(CommandLine.arguments.dropFirst(2)))
    case "visor": VisorWorkloads.main(Array(CommandLine.arguments.dropFirst(2)))
    case "module": ApplicationModule.main(Array(CommandLine.arguments.dropFirst(2)))
    default:
        try checkProfileIntervals()
        try checkReplyComparison()
        try checkApplicationRounds()
        let command = try await Benchmarks.asyncParse()
        try await command.run()
    }
} catch {
    Benchmarks.exit(withError: error)
}

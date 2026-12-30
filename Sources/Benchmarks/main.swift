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

/// Use the same final link policy for the reference and FTLS clients.
/// Do not pass linker options to compilation or interface import actions.
func linkNative(_ command: [String], input: String? = nil) throws {
    #if os(Linux)
    guard let i = command.lastIndex(of: "-o"), i + 1 < command.count else {
        throw Failure("expected an explicit native output path")
    }
    for path in command where path.hasSuffix(".o") { try checkMetadataRelocations(path) }
    // Swift distributions can default to gold, which rejects separate-code.
    let linker = command.first == "swiftc" ? "-use-ld=bfd" : "-fuse-ld=bfd"
    try run(command + [linker, "-Xlinker", "-z", "-Xlinker", "separate-code"], input: input)
    try checkLoadSegments(command[i + 1])
    #else
    try run(command, input: input)
    #endif
}

#if os(Linux)
/// Check each input independently. A static executable can satisfy an
/// unsafe reference using a definition in a different object. Swift
/// metadata symbols end in N. Allow a definition anywhere in this object
/// since the symbol table may also contain a forward declaration.
func checkMetadataRelocations(_ path: String) throws {
    let output = try run(["LC_ALL=C", "readelf", "--wide", "--relocs", "--symbols", path])
    var references = Set<Substring>()
    var definitions = Set<Substring>()
    var sawSymbols = false
    for line in output.split(separator: "\n") {
        guard line.contains("R_AARCH64_PREL32") || line.contains(":") else { continue }
        let fields = line.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 5 else { continue }
        if fields[2] == "R_AARCH64_PREL32" {
            let name = fields[4]
            if name.hasPrefix("$s"), name.hasSuffix("N") { references.insert(name) }
        } else if fields.count >= 8, fields[0].last == ":", Int(fields[0].dropLast()) != nil {
            sawSymbols = true
            if fields[6] != "UND" { definitions.insert(fields[7]) }
        }
    }
    guard sawSymbols else { throw Failure("missing ELF symbols in \(path)") }
    if let missing = references.subtracting(definitions).min() {
        throw Failure("R_AARCH64_PREL32 references external metadata \(missing) in \(path)")
    }
}

/// Inspect ELF64 program headers before executing the client. Section
/// permissions on individual input objects cannot establish this property.
func checkLoadSegments(_ path: String) throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped)
    let invalid = Failure("invalid Linux ELF64 program headers in \(path)")
    guard data.count >= 64, data.prefix(6).elementsEqual([127, 69, 76, 70, 2, 1]) else { throw invalid }
    try data.withUnsafeBytes { bytes in
        let offset = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: 32, as: UInt64.self))
        let stride = Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: 54, as: UInt16.self)))
        let count = Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: 56, as: UInt16.self)))
        guard stride >= 56, offset <= bytes.count, count <= (bytes.count - Int(offset)) / stride else { throw invalid }
        var executable = false
        for i in 0..<count {
            let start = Int(offset) + stride * i
            guard UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: start, as: UInt32.self)) == 1 else { continue }
            let flags = bytes[start + 4]
            if flags & 1 == 0 { continue }
            guard flags & 2 == 0 else { throw Failure("writable executable PT_LOAD in \(path)") }
            executable = true
        }
        guard executable else { throw invalid }
    }
}
#endif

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
    @Flag(help: "Verify linked Wasm packages against Swift and Node without running benchmarks.")
    var wasmPackageOnly = false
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
        if wasmPackageOnly {
            try verifyWasmPackage(root, temp)
            return
        }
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

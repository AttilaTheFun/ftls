import ArgumentParser
import Foundation

struct VisorWorkloads: ParsableCommand {
    @Option(help: "VisorProtocol Sources for --protocol-edits, otherwise the generated Visor ftls_extracted directory.") var sources: String
    @Flag(help: "Check untimed VisorProtocol edits against fresh outputs and a Swift client.") var protocolEdits = false
    @Option var driver: String
    @Flag(help: "Time interleaved worker edits instead of execution.") var worker = false
    @Flag(help: "Cross-link QR multiplication and the remaining functions to isolate their cost.")
    var isolateQR = false
    @Option var runs = 9

    func run() throws {
        guard hostPlatform != nil, (1...100).contains(runs) else {
            throw ValidationError("expected 1 to 100 runs on an ARM64 host")
        }
        if protocolEdits {
            guard hostPlatform == .linux, !worker, !isolateQR else {
                throw ValidationError("--protocol-edits requires Linux ARM64 and no other experiment")
            }
            try replayProtocolEdits(sources: URL(fileURLWithPath: sources), driver: driver)
            return
        }
        if isolateQR {
            guard !worker else { throw ValidationError("choose one Visor experiment") }
            try isolateRemainder(URL(fileURLWithPath: sources), driver: driver, runs: runs)
            return
        }
        if worker {
            try measureWorkerEdits(URL(fileURLWithPath: sources), driver: driver, runs: runs)
            return
        }
        try compareVisor(URL(fileURLWithPath: sources), driver: driver, runs: runs)
    }
}

// Compile the caller once against real stock binary modules. Only the
// implementation objects and the FTLS runtime change between links.
private func compareVisor(_ sources: URL, driver: String, runs: Int) throws {
    let manager = FileManager.default
    let temp = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(at: temp, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: temp) }
    func path(_ name: String) -> String { temp.appendingPathComponent(name).path }
    let files = try manager.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
    let names = ["SymbolLayout", "TextHelpers", "DigitParsing"]
    let implementations = ["stock", "ftls"]
    for name in names {
        let inputs = files.filter {
            $0.lastPathComponent.hasPrefix(name + "_") && $0.pathExtension == "swift"
        }.map(\.path).sorted()
        guard !inputs.isEmpty else { throw Failure("missing extracted sources for \(name)") }
        let options = ["-swift-version", "6", "-parse-as-library", "-module-name", name,
                       "-whole-module-optimization", "-O", "-c"] + inputs
        try run(["swiftc", "-emit-module-path", path(name + ".swiftmodule")] + options
                + ["-o", path(name + ".stock.o")])
        try run([driver, "--fast", "--ftls-runtime"] + options + ["-o", path(name + ".ftls.o")])
        let symbols = try implementations.map { implementation in
            try run(["nm", "-g", path("\(name).\(implementation).o")])
                .split(separator: "\n").compactMap { row -> String? in
                    let parts = row.split(whereSeparator: \.isWhitespace)
                    guard parts.count == 3, parts[1] == "T", parts[2].contains("$s") else { return nil }
                    return String(parts[2])
                }.sorted()
        }
        guard !symbols[0].isEmpty, symbols[0] == symbols[1] else {
            throw Failure("\(name) exported different Swift symbols \(symbols)")
        }
        print("\(name) matched \(symbols[0].count) public Swift functions")
    }
    try visorCaller.write(toFile: path("main.swift"), atomically: true, encoding: .utf8)
    try run(["swiftc", "-O", "-I", temp.path, "-c", path("main.swift"), "-o", path("caller.o")])
    let root = ProcessInfo.processInfo.environment["BUILD_WORKSPACE_DIRECTORY"] ?? manager.currentDirectoryPath
    let runtime = ["Arrays", "Strings"].map { "\(root)/Sources/FTLSRuntime/\($0).swift" }
    for implementation in implementations {
        let objects = names.map { path("\($0).\(implementation).o") }
        try linkNative(["swiftc", "-O", path("caller.o")] + objects + (implementation == "stock" ? [] : runtime)
                + ["-o", path(implementation)])
    }

    var reference = [String: Int]()
    var samples = [String: [Double]]()
    for trial in 0...runs {
        for index in [trial % 2, 1 - trial % 2] {
            let implementation = implementations[index]
            let output = try run([path(implementation)])
            var checks = [String: Int]()
            for line in output.split(separator: "\n") {
                let fields = line.split(separator: " ")
                guard fields.count == 3, let ms = Double(fields[1]), ms > 0,
                      let checksum = Int(fields[2]), checks[String(fields[0])] == nil else {
                    throw Failure("invalid workload result \(line)")
                }
                let name = String(fields[0])
                checks[name] = checksum
                if trial > 0 {
                    samples[name + "." + implementation, default: []].append(ms)
                    print("run \(trial) \(implementation) \(line)")
                }
            }
            if trial == 0 && index == 0 { reference = checks }
            guard checks.count == 5, checks == reference else {
                throw Failure("workload checksum mismatch \(checks) vs \(reference)")
            }
        }
    }
    for key in samples.keys.sorted() {
        let values = samples[key]!.sorted()
        print("median \(key) ms \((values[(runs-1)/2] + values[runs/2]) / 2)")
    }
}

private let visorCaller = #"""
import SymbolLayout
import TextHelpers
import DigitParsing

func measure(_ name: String, _ body: () -> Int) {
    let start = ContinuousClock.now
    let checksum = body()
    let d = start.duration(to: .now).components
    print(name, Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15, checksum)
}

measure("multiply") {
    var sum = 0
    for x in UInt8.min...UInt8.max {
        for y in UInt8.min...UInt8.max {
            sum = sum &* 31 &+ Int(multiply(x, y))
        }
    }
    return sum
}
let payload = (0..<48).map { UInt8(truncatingIfNeeded: $0 * 19) }
measure("remainder") {
    var sum = 0
    for degree in 1...30 {
        for byte in remainder(payload, degree: degree) { sum = sum &* 31 &+ Int(byte) }
    }
    return sum
}
let flags = (0..<(177 * 177)).map { ($0 * 19) % 11 < 5 }
measure("grid") {
    var sum = 0
    for v in 1...40 {
        let size = 17 + v * 4
        for y in 0..<size {
            for x in 0..<size {
                sum = sum &* 31 &+ (isDark(size: size, modules: flags, x: x, y: y) ? 1 : 0)
            }
        }
    }
    return sum
}
let body = String(repeating: "λ👩‍💻", count: 24)
measure("text") {
    var sum = 0
    for i in 0..<10000 {
        let title = TextHelpers.of(version: "1.2.3", build: i % 2 == 0 ? nil : "42")
        let text = outboundText(outboundMarker: "@@to ", separator: " on ", to: title, on: "Mac", body: body)
        sum = sum &* 31 &+ text.utf8.count
        let path = rest(of: "/📱/session/subpath/", under: "/📱") ?? ""
        sum = sum &* 31 &+ trimmed(path).utf8.count
    }
    return sum
}
measure("digits") {
    var sum = 0
    for i in 0..<100000 {
        sum = sum &* 31 &+ Int(hexValue(UInt8(truncatingIfNeeded: i)) ?? 0)
    }
    return sum
}
"""#

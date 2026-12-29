import Foundation

/// Keep the calling convention and the caller constant. Force the same
/// compilation boundary on both compilers, then change one side at a time.
func isolateRemainder(_ sources: URL, driver: String, runs: Int) throws {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: temp, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: temp) }
    func path(_ file: String) -> String { temp.appendingPathComponent(file).path }
    let source = try String(contentsOf: sources.appendingPathComponent("SymbolLayout_QRCode.swift"), encoding: .utf8)
    // ApplicationOverlay separates its public declarations by blank lines.
    let pieces = source.components(separatedBy: "\n\npublic func ")
    let functions = pieces.enumerated().map { $0 == 0 ? $1 : "public func " + $1 }
    let multiply = functions.filter { $0.hasPrefix("public func multiply(") }
    let rest = functions.filter { !$0.hasPrefix("public func multiply(") }
    guard multiply.count == 1, rest.contains(where: { $0.hasPrefix("public func remainder(") }) else {
        throw Failure("expected the Visor QR extraction")
    }
    let a = path("Loops.swift"), b = path("Multiply.swift")
    try rest.joined(separator: "\n\n").write(toFile: a, atomically: true, encoding: .utf8)
    try multiply[0].write(toFile: b, atomically: true, encoding: .utf8)
    let options = ["-O", "-swift-version", "6", "-parse-as-library", "-module-name", "SymbolLayout", a, b]
    try run(["swiftc", "-emit-module", "-emit-module-path", path("SymbolLayout.swiftmodule")] + options)
    for compiler in ["stock", "ftls"] {
        let map = [a: ["object": path("loops.\(compiler).o")], b: ["object": path("mul.\(compiler).o")]]
        try JSONEncoder().encode(map).write(to: temp.appendingPathComponent("map.json"))
        let command = compiler == "stock" ? ["swiftc"] : [driver, "--fast", "--ftls-runtime"]
        try run(command + options + ["-c", "-output-file-map", path("map.json")])
        let undefined = try run(["nm", "-u", path("loops.\(compiler).o")])
        guard undefined.contains("multiply") else { throw Failure("missing external multiply in \(compiler)") }
    }
    let root = ProcessInfo.processInfo.environment["BUILD_WORKSPACE_DIRECTORY"] ?? fm.currentDirectoryPath
    try qrCaller.write(toFile: path("main.swift"), atomically: true, encoding: .utf8)
    try run(["swiftc", "-O", "-I", temp.path, "-c", path("main.swift"), "-o", path("caller.o")])
    try run(["swiftc", "-O", "-parse-as-library", "-c", root + "/Sources/FTLSRuntime/Arrays.swift",
             "-o", path("arrays.o")])
    var names: [String] = []
    for loops in ["stock", "ftls"] {
        for mul in ["stock", "ftls"] {
            let name = "loops-\(loops)-multiply-\(mul)"
            names.append(name)
            try linkNative(["swiftc", path("caller.o"), path("loops.\(loops).o"), path("mul.\(mul).o"),
                     path("arrays.o"), "-o", path(name)])
        }
    }
    var reference: String?
    var samples = [[Double]](repeating: [], count: names.count)
    for round in 0...runs {
        // Rotate starting positions and reverse the sequence every four rounds.
        for i in names.indices {
            let index = (round + (round / 4 % 2 == 0 ? i : names.count - i)) % names.count
            let output = try run([path(names[index])]).split(separator: "\n")
            guard output.count == 2, let ms = Double(output[0]), ms > 0 else {
                throw Failure("invalid QR timing from \(names[index])")
            }
            if reference == nil { reference = String(output[1]) }
            guard String(output[1]) == reference else { throw Failure("QR result mismatch \(names[index])") }
            if round > 0 {
                samples[index].append(ms)
                print("round \(round) \(names[index]) ms=\(ms)")
            }
        }
    }
    for index in names.indices {
        let values = samples[index].sorted()
        print("median \(names[index]) ms=\((values[(runs-1)/2] + values[runs/2]) / 2)")
    }
}

private let qrCaller = #"""
import SymbolLayout
let payload = (0..<48).map { UInt8(truncatingIfNeeded: $0 * 19) }
var checksum = 0
let start = ContinuousClock.now
for _ in 0..<32 {
    for degree in 1...30 {
        for byte in remainder(payload, degree: degree) { checksum = checksum &* 31 &+ Int(byte) }
    }
}
let d = start.duration(to: .now).components
print((Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15) / 32)
let bytes = (1...30).flatMap { remainder(payload, degree: $0) }
precondition(bytes.count == 465)
print(checksum, bytes)
"""#

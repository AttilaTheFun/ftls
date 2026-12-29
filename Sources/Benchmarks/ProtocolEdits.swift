import Foundation

/// Use the Bazel worker protocol but keep Bazel's action cache out of the
/// comparison. A fresh request bypasses the worker's retained sessions.
func replayProtocolEdits(sources: URL, driver: String) throws {
    let manager = FileManager.default
    let temp = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(at: temp, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: temp) }
    func path(_ name: String) -> String { temp.appendingPathComponent(name).path }

    let names = try manager.contentsOfDirectory(atPath: sources.path).filter { $0.hasSuffix(".swift") }.sorted()
    guard names.count == 123 else { throw Failure("expected the 123 original VisorProtocol sources") }
    for name in names {
        // Copy the bytes, never a link to an original that might then be edited.
        try Data(contentsOf: sources.appendingPathComponent(name)).write(to: temp.appendingPathComponent(name))
    }
    func edit(_ file: String, _ before: String, _ after: String) throws {
        let text = try String(contentsOfFile: path(file), encoding: .utf8)
        let parts = text.components(separatedBy: before)
        guard parts.count == 2 else { throw Failure("expected one occurrence of \(before) in \(file)") }
        try parts.joined(separator: after).write(toFile: path(file), atomically: true, encoding: .utf8)
    }

    let root = ProcessInfo.processInfo.environment["BUILD_WORKSPACE_DIRECTORY"] ?? manager.currentDirectoryPath
    let runtime = root + "/Sources/FTLSRuntime"
    let files = try manager.contentsOfDirectory(atPath: runtime).filter { $0.hasSuffix(".swift") }.sorted()
    try run(["swiftc", "-j4", "-whole-module-optimization", "-parse-as-library", "-module-name", "FTLSRuntime",
             "-c", "-o", path("Runtime.o")] + files.map { runtime + "/" + $0 })
    let client = #"""
        import VisorProtocol
        let size = ImageSize(width: 5, height: 9)
        print(size.width, size.height, MemoryLayout<ImageSize>.offset(of: \.width)!,
              ServerControls.Settings().authentication, ServerControls().settings.authentication)
        """#
    try client.write(toFile: path("main.swift"), atomically: true, encoding: .utf8)

    let worker = try EditWorker(driver: driver)
    let module = "VisorProtocol"
    let suffixes = ["o", "ftlsmodule", "swiftinterface", "json"]
    let outputs = suffixes.map { path(module + "." + $0) }
    let args = ["-target", "aarch64-unknown-linux-gnu", "-module-name", module, "-swift-version", "6",
                "-parse-as-library", "-Onone", "--ftls-runtime", "--compatible", "-c", "-o", outputs[0],
                "-emit-module-path", outputs[1], "-emit-module-interface-path", outputs[2],
                "--ftls-manifest", outputs[3]] + names.map(path)

    func build(incremental: Bool, valid: Bool) throws -> [Data] {
        for file in outputs where manager.fileExists(atPath: file) { try manager.removeItem(atPath: file) }
        let reply = try worker.send(args + (incremental ? ["-incremental"] : [])).reply
        if !valid {
            guard reply.exitCode == 1, reply.output.contains("ImageSize.swift"),
                  !outputs.contains(where: manager.fileExists(atPath:)) else {
                throw Failure("expected a diagnostic without artifacts, got \(reply.output)")
            }
            return [Data(reply.output.utf8)]
        }
        guard reply.exitCode == 0 else { throw Failure(reply.output) }
        return try outputs.map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
    }

    @discardableResult
    func check(_ step: String, _ expected: String?) throws -> [Data] {
        let fresh = try build(incremental: false, valid: expected != nil)
        let warm = try build(incremental: true, valid: expected != nil)
        for i in fresh.indices where fresh[i] != warm[i] {
            let kind = expected == nil ? "diagnostic" : suffixes[i]
            throw Failure("\(step) incremental \(kind) differs from fresh output")
        }
        if let expected {
            let cache = path(step + "-cache")
            try run(["swiftc", "-frontend", "-compile-module-from-interface", outputs[2], "-module-name", module,
                     "-module-cache-path", cache, "-o", path(module + ".swiftmodule")])
            try linkNative(["swiftc", "-j4", "-module-cache-path", cache, "-I", temp.path, path("main.swift"),
                     outputs[0], path("Runtime.o"), "-o", path("client")])
            let actual = try run([path("client")])
            guard actual == expected else { throw Failure("\(step) expected \(expected), got \(actual)") }
        }
        print("\(step) matched fresh build and \(expected == nil ? "diagnostic" : "Swift client")")
        return warm
    }

    let image = "ImageSize.swift", controls = "ServerControls.swift"
    let body = "self.width = width", changed = body + " + 1"
    let fields = "public var width: Int\n    public var height: Int"
    let reversed = "public var height: Int\n    public var width: Int"
    let original = "authentication: String = \"password\"", replacement = "authentication: String = \"none\""
    let baseline = try check("baseline", "5 9 0 password password")
    try edit(image, body, changed)
    try check("body", "6 9 0 password password")
    try edit(controls, original, replacement)
    try check("default", "6 9 0 none none")
    try edit(image, fields, reversed)
    try check("layout", "6 9 8 none none")
    try edit(image, changed, "self.width = missingValue")
    try check("invalid", nil)
    try edit(image, "self.width = missingValue", changed)
    try check("recovery", "6 9 8 none none")
    try edit(image, reversed, fields)
    try edit(controls, replacement, original)
    try edit(image, changed, body)
    let restored = try check("restore", "5 9 0 password password")
    guard restored == baseline else { throw Failure("restoring sources changed the baseline artifacts") }
    try worker.finish()
}

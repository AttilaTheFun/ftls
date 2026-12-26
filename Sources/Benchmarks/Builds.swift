import Foundation
import FTLS

private func executable(_ name: String) -> URL? {
    if name.contains("/") { return URL(fileURLWithPath: name).resolvingSymlinksInPath() }
    for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
        let url = URL(fileURLWithPath: String(dir)).appendingPathComponent(name)
        if FileManager.default.isExecutableFile(atPath: url.path) { return url.resolvingSymlinksInPath() }
    }
    return nil
}

// URL can cache resource values across unlink/recreate on Darwin.
func fileSize(_ url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard let size = attributes[.size] as? NSNumber else { throw Failure("missing file size") }
    return size.intValue
}

private func modificationDate(_ url: URL) throws -> Date {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard let date = attributes[.modificationDate] as? Date else { throw Failure("missing file date") }
    return date
}

private func timeCommand(_ command: [String], platform: ARM64Platform, temp: URL) throws -> (Double, String) {
    let useTime = platform == .linux && FileManager.default.isExecutableFile(atPath: "/usr/bin/time")
    let file = temp.appendingPathComponent("rss.txt")
    let args = useTime ? ["/usr/bin/time", "-f", "%M", "-o", file.path] + command : command
    let start = ContinuousClock.now
    try run(args)
    let elapsed = milliseconds(start)
    let peak = useTime ? try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        : "unavailable"
    return (elapsed, peak)
}

func measureCommand(_ workload: String, _ command: [String], mode: String, output: URL,
                    platform: ARM64Platform, runs: Int) throws {
    let temp = output.deletingLastPathComponent()
    let name = command[0]
    if let tool = executable(name) {
        print("compiler=\(name) executable=\(tool.lastPathComponent) file_bytes=\(try fileSize(tool))")
    }
    for _ in 0..<runs {
        let (elapsed, peak) = try timeCommand(command, platform: platform, temp: temp)
        print("\(workload) \(name) \(mode) ms=\(elapsed) object_bytes=\(try fileSize(output)) peak_kib=\(peak)")
        try FileManager.default.removeItem(at: output)
    }
}

/// A measured edit is in a function body in Probes.swift. No generated
/// arithmetic functions are added to the real-source workload.
func threeBuilds(_ root: URL, _ temp: URL, driver: String?, runs: Int, platform: ARM64Platform) throws {
    let directory = root.appendingPathComponent("Tests/ThreeCore")
    let names = ["Matrix4.swift", "RotationSubset.swift", "Probes.swift"]
    let files = try names.map { name in
        SourceFile(name: name, source: try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8))
    }
    let combined = files.map(\.source).joined(separator: "\n")
    let lines = files.reduce(0) { $0 + $1.source.utf8.count(where: { $0 == 10 }) }
    let compiler = Compiler(configuration: .init(typeChecking: .fast))
    let target = Target.arm64(platform)
    var session = compiler.makeSession()
    for file in files { session.update(file) }
    let baseline = try session.compile(to: target)
    var edits: [SourceFile] = []
    for i in 0..<runs {
        let file = files[2]
        let source = file.source.replacingOccurrences(of: "let s = Vector3(2,", with: "let s = Vector3(\(3 + i),")
        guard source != file.source else { throw Failure("missing ThreeCore edit point") }
        let edited = SourceFile(name: file.name, source: source)
        edits.append(edited)
        let start = ContinuousClock.now
        let clean = try compiler.compile(sources: files, to: target)
        try report("ThreeCore.clean", start, clean, lines)
        let editStart = ContinuousClock.now
        session.update(edited)
        let update = try session.compile(to: target)
        try report("ThreeCore.edit", editStart, update, lines)
        let rebuilt = try compiler.compile(sources: [files[0], files[1], edited], to: target)
        guard clean.bytes == baseline.bytes, update.bytes == rebuilt.bytes, update.bytes != baseline.bytes,
              update.metrics.filesParsed == 1,
              update.metrics.functionsReused == update.metrics.functions - 1 else { throw Failure("ThreeCore edit mismatch") }
    }
    let source = temp.appendingPathComponent("ThreeBench.swift")
    let output = temp.appendingPathComponent("ThreeBench.o")
    try combined.write(to: source, atomically: true, encoding: .utf8)
    if let driver {
        try measureCommand("ThreeCore", [driver, "--fast", "--target", platform.flag, "-o", output.path, source.path],
                           mode: "--fast optimized", output: output, platform: platform, runs: runs)
    }
    try measureCommand("ThreeCore", ["swiftc", "-parse-as-library", "-Onone", "-c", "-o", output.path, source.path],
                       mode: "-Onone", output: output, platform: platform, runs: runs)
    try incrementalSwift(temp, files: files, edits: edits, platform: platform)
}

/// Let the official driver track dependencies. An edit timing includes
/// process launch and output I/O. Report which objects were actually touched.
private func incrementalSwift(_ temp: URL, files: [SourceFile], edits: [SourceFile],
                              platform: ARM64Platform) throws {
    let dir = temp.appendingPathComponent("Incremental")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var outputMap = ["": ["swift-dependencies": dir.appendingPathComponent("master.swiftdeps").path]]
    var inputs: [String] = []
    var objects: [URL] = []
    for file in files {
        let input = dir.appendingPathComponent(file.name)
        try file.source.write(to: input, atomically: true, encoding: .utf8)
        let object = input.appendingPathExtension("o")
        inputs.append(input.path)
        objects.append(object)
        outputMap[input.path] = ["object": object.path,
                                 "swift-dependencies": input.appendingPathExtension("swiftdeps").path,
                                 "dependencies": input.appendingPathExtension("d").path]
    }
    let map = dir.appendingPathComponent("outputs.json")
    try JSONEncoder().encode(outputMap).write(to: map)
    let command = ["swiftc", "-c", "-Onone", "-parse-as-library", "-incremental", "-j", "1",
                   "-module-name", "ThreeBench", "-output-file-map", map.path] + inputs
    let (elapsed, peak) = try timeCommand(command, platform: platform, temp: dir)
    print("ThreeCore.swiftc.incremental.initial ms=\(elapsed) peak_kib=\(peak)")
    for edited in edits {
        let before = try objects.map(modificationDate)
        let previous = try Data(contentsOf: objects[2])
        // Leave a full timestamp tick between edits on hosts and drivers
        // with second-resolution change detection, outside the timed run.
        Thread.sleep(forTimeInterval: 1.05)
        try edited.source.write(to: dir.appendingPathComponent(edited.name), atomically: true, encoding: .utf8)
        let (elapsed, peak) = try timeCommand(command, platform: platform, temp: dir)
        var touched: [String] = []
        for (i, object) in objects.enumerated() {
            let time = try modificationDate(object)
            if time != before[i] { touched.append(object.lastPathComponent) }
        }
        guard touched.contains(objects[2].lastPathComponent), try Data(contentsOf: objects[2]) != previous else { throw Failure("swiftc ignored source edit") }
        print("ThreeCore.swiftc.incremental.edit ms=\(elapsed) peak_kib=\(peak) touched=\(touched)")
    }
}

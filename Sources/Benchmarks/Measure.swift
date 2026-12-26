import Foundation
import FTLS

func measure(_ temp: URL, count: Int, runs: Int, target: FTLS.Target, driver: String?,
             compare: Bool, jobs: Int) async throws {
    var files: [SourceFile] = []
    for start in stride(from: 0, to: count, by: 100) {
        var source = ""
        for i in start..<min(count, start + 100) {
            source += """
            public func f\(i)(_ x: UInt32) -> UInt32 {
                let y: UInt32 = x &* 3
                return y &+ \(i)
            }

            """
        }
        files.append(SourceFile(name: "F\(start).swift", source: source))
    }
    let compiler = Compiler()
    let lines = count * 4
    print("target=\(target) functions=\(count) lines=\(lines) files=\(files.count) runs=\(runs)")
    var session = compiler.makeSession()
    for file in files { session.update(file) }
    for i in 0..<runs {
        let start = ContinuousClock.now
        let artifact = try compiler.compile(sources: files, to: target)
        try report("clean", start, artifact, lines)
        if jobs > 1 {
            let parallel = ContinuousClock.now
            let result = try await compiler.compileConcurrently(sources: files, to: target, parallelism: jobs)
            try report("parallel(\(jobs))", parallel, result, lines)
            guard artifact.bytes == result.bytes else { throw Failure("parallel output differs") }
        }
        if i == 0 {
            let baseline = try session.compile(to: target)
            guard baseline.bytes == artifact.bytes else { throw Failure("session differs") }
            if target == .wasm && compare {
                let module = temp.appendingPathComponent("generated.wasm")
                try Data(artifact.bytes).write(to: module)
                try run(["node", "-e", """
                const e=new WebAssembly.Instance(new WebAssembly.Module(require('fs').readFileSync(process.argv[1]))).exports;
                if(e.f\(count - 1)(3)!==\(count + 8))throw Error('generated result');
                """, module.path])
            } else if case .arm64 = target {
                let object = temp.appendingPathComponent("Generated.o")
                let executable = temp.appendingPathComponent("probe")
                try Data(artifact.bytes).write(to: object)
                let symbol = "f\(count - 1)"
                let caller = "unsigned \(symbol)(unsigned); int main(void) { return \(symbol)(3) != \(count + 8); }"
                try run(["clang", object.path, "-x", "c", "-", "-o", executable.path], input: caller)
                try run([executable.path])
            }
        }
        let original = files[0]
        let changed = original.source.replacingOccurrences(of: "y &+ 0\n", with: "y &+ \(count + i)\n")
        let edit = ContinuousClock.now
        session.update(SourceFile(name: original.name, source: changed))
        let updated = try session.compile(to: target)
        try report("edit", edit, updated, lines)
        guard updated.metrics.filesParsed == 1, updated.metrics.functionsReused == count - 1,
              updated.bytes != artifact.bytes else {
            throw Failure("edit ignored")
        }
    }
    if compare, case .arm64(let platform) = target {
        try nativeBuilds(temp, files: files, count: count, runs: runs, platform: platform, driver: driver)
    }
}

private func report(_ mode: String, _ start: ContinuousClock.Instant, _ artifact: Artifact, _ lines: Int) throws {
    let ms = milliseconds(start)
    let timing = String(decoding: try JSONEncoder().encode(artifact.metrics), as: UTF8.self)
    print("\(mode) ms=\(ms) lines/s=\(Int(Double(lines) * 1000 / ms)) bytes=\(artifact.bytes.count) \(timing)")
}

/// Native object builds include process startup and disk I/O. No linking.
private func nativeBuilds(_ temp: URL, files: [SourceFile], count: Int, runs: Int,
                          platform: ARM64Platform, driver: String?) throws {
    let swift = files.map(\.source).joined()
    let c = (0..<count).map { "unsigned f\($0)(unsigned x) { unsigned y=x*3; return y+\($0); }\n" }.joined()
    var languages: [(String, String, [String])] = [
        ("swift", swift, ["swiftc", "-parse-as-library", "-Onone", "-c"]),
        ("c", c, ["clang", "-O0", "-c"]),
        ("cpp", c, ["ftlc", "-O0", "-c"]),
        ("go", "package bench\n" + (0..<count).map {
            "func F\($0)(x uint32) uint32 { y:=x*3; return y+\($0) }\n"
        }.joined(), ["go", "tool", "compile", "-N", "-l"]),
        ("rs", (0..<count).map {
            "#[no_mangle] pub fn f\($0)(x:u32)->u32 { let y=x*3; y+\($0) }\n"
        }.joined(), ["rustc", "--crate-type=lib", "--emit=obj", "-C", "overflow-checks=off"]),
        ("zig", (0..<count).map {
            "export fn bench\($0)(x:u32) u32 { const y=x*%3; return y+%\($0); }\n"
        }.joined(), ["zig", "build-obj", "-O", "Debug"]),
    ]
    if let driver {
        languages.insert(("swift", swift, [driver, "--target", platform.flag]), at: 0)
    }
    for (ext, source, command) in languages {
        let name = command[0]
        guard name == driver || available(name) else { print("unavailable: \(name)"); continue }
        let input = temp.appendingPathComponent("generated." + ext)
        let object = temp.appendingPathComponent("generated.o")
        try source.write(to: input, atomically: true, encoding: .utf8)
        let args = ext == "zig" ? [input.path, "-femit-bin=" + object.path] : ["-o", object.path, input.path]
        for _ in 0..<runs {
            let rss = temp.appendingPathComponent("rss.txt")
            let start = ContinuousClock.now
            if platform == .linux && FileManager.default.isExecutableFile(atPath: "/usr/bin/time") {
                try run(["/usr/bin/time", "-f", "%M", "-o", rss.path] + command + args)
            } else {
                try run(command + args)
            }
            let elapsed = milliseconds(start)
            let size = try object.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let peak = (try? String(contentsOf: rss, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) ?? "unavailable"
            print("\(name) ms=\(elapsed) object_bytes=\(size) peak_kib=\(peak)")
            try FileManager.default.removeItem(at: object)
        }
    }
}

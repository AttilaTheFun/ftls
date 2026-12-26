import FTLS
import Foundation

/// Execute an image without a system link. Make the exit status sensitive
/// to call direction, recursion and the result of an edited callee.
func verifyLinks(_ temp: URL, _ driver: String?) throws {
    guard hostPlatform == .linux else { return }
    let entry = SourceFile(name: "Entry", source: """
        func after(_ n: Int32) -> Int32 { fib(n) }
        func entry() -> Int32 { after(10) - 55 }
        """)
    let fib = SourceFile(name: "Fib", source: """
        func fib(_ n: Int32) -> Int32 {
            if n < 2 { return n }
            return fib(n - 1) + fib(n - 2)
        }
        """)
    let exe = temp.appendingPathComponent("Standalone")
    let compiler = Compiler()
    let artifact = try compiler.link(sources: [entry, fib], entry: "entry")
    try execute(artifact, as: exe)
    if let driver {
        let cli = temp.appendingPathComponent("LinkedCLI")
        try run([driver, "--target", "arm64-linux", "--link-entry", "entry", "-", "-o", cli.path],
                input: entry.source + "\n" + fib.source)
        guard try Data(contentsOf: cli) == Data(artifact.bytes) else { throw Failure("link output differs") }
        try run([cli.path])
        let intermediate = temp.appendingPathComponent("Module.ftli")
        try run([driver, "--target", "arm64-linux", "--emit-link-input", "-", "-o", intermediate.path],
                input: entry.source + "\n" + fib.source)
        try run([driver, "--target", "arm64-linux", "--from-link-input", intermediate.path,
                 "--link-entry", "entry", "-o", cli.path])
        guard try Data(contentsOf: cli) == Data(artifact.bytes) else { throw Failure("mapped output differs") }
        try run([cli.path])
        let input = try [1, 2].map { n in
            let code = "func f() -> Int32 { \(n) }\nfunc entry() -> Int32 { f() - \(n) }"
            let obj: [String: Any] = ["target": "arm64-linux", "linkEntry": "entry", "sources": ["A": code]]
            return String(decoding: try JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
        }.joined(separator: "\n")
        let replies = try run([driver, "--server"], input: input + "\n").split(separator: "\n")
        struct Linked: Decodable { let executable: Data }
        guard replies.count == 2 else { throw Failure("missing link response") }
        var previous: Data?
        for line in replies {
            let bytes = try JSONDecoder().decode(Linked.self, from: Data(line.utf8)).executable
            guard bytes != previous else { throw Failure("linker ignored edit") }
            try bytes.write(to: exe, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: exe.path)
            try run([exe.path])
            previous = bytes
        }
    }
    print("Freestanding ELF bytes=\(artifact.bytes.count) relocations=\(artifact.metrics.relocationsApplied)")
}

private func execute(_ artifact: Artifact, as url: URL) throws {
    try Data(artifact.bytes).write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    try run([url.path])
}

func measureLinks(_ files: [SourceFile], count: Int, runs: Int, temp: URL) throws {
    let entry = SourceFile(name: "main.swift", source: """
        func main() -> Int32 {
            if f\(count - 1)(3) != \(count + 8) { return 1 }
            if f0(3) < 9 { return 2 }
            return 0
        }
        """)
    let sources = files + [entry]
    let compiler = Compiler()
    var session = compiler.makeSession()
    for file in sources { session.update(file) }
    let base = try session.link()
    let file = temp.appendingPathComponent("Generated.ftli")
    let input = try compiler.compileLinkInput(sources: sources)
    try Data(input.bytes).write(to: file)
    print("link input bytes=\(input.bytes.count)")
    let exe = temp.appendingPathComponent("Generated")
    try execute(base, as: exe)
    for i in 0..<runs {
        let start = ContinuousClock.now
        let clean = try compiler.link(sources: sources)
        try report("link.clean", start, clean, count * 4)
        let mapStart = ContinuousClock.now
        let data = try Data(contentsOf: file, options: .alwaysMapped)
        let mapped = try data.withUnsafeBytes { try LinkInput.link($0) }
        try report("link.mapped", mapStart, mapped, count * 4)
        guard mapped.bytes == base.bytes else { throw Failure("mapped input mismatch") }
        var edited = sources
        let code = files[0].source.replacingOccurrences(of: "y &+ 0\n", with: "y &+ \(i + 1)\n")
        edited[0] = SourceFile(name: files[0].name, source: code)
        let edit = ContinuousClock.now
        session.update(edited[0])
        let result = try session.link()
        try report("link.edit", edit, result, count * 4)
        guard clean.bytes == base.bytes, result.bytes != base.bytes,
              try compiler.link(sources: edited).bytes == result.bytes else {
            throw Failure("incremental link mismatch")
        }
        try execute(result, as: exe)
    }
}

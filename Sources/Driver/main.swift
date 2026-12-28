import ArgumentParser
import Foundation
import FTLS

enum OutputTarget: String, ExpressibleByArgument, Decodable {
    case wasm
    case macOS = "arm64-macos"
    case linux = "arm64-linux"

    var backend: FTLS.Target {
        switch self {
        case .wasm: .wasm
        case .macOS: .arm64(.macOS)
        case .linux: .arm64(.linux)
        }
    }
}

struct Driver: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "swiftc",
        abstract: "Compile the FTLS subset to WebAssembly or an ARM64 object.")

    @Argument(help: "Swift source paths, or - for stdin.") var files: [String] = []
    @Option(name: .short, help: "Output path, or - for stdout.") var o: String?
    @Option(help: "Output target.") var target: OutputTarget = .wasm
    @Option(name: .shortAndLong, help: "Maximum concurrent tasks for a one-shot build.") var jobs = 1
    @Flag(help: "Save Linux ARM64 instructions with unresolved calls.") var emitLinkInput = false
    @Flag(help: "Link a trusted FTLI file with --link-entry.") var fromLinkInput = false
    @Option(help: "Link a Linux ARM64 executable using this () -> Int32 function.") var linkEntry: String?
    @Flag(help: "Read one JSON request per line on stdin.") var server = false
    @Flag(help: "Print phase metrics as JSON on stderr.") var timings = false
    @OptionGroup var checking: TypeCheckingOptions
    @Flag(help: "Require and check ftls:prove integer range contracts.") var prove = false
    @Option(help: "Check reviewed typed contracts from this file before inline contracts.") var proofPolicy: String?
    @Option(help: "Limit function entries and loop headers per Wasm instance.") var wasmFuel: UInt32?
    @Flag(help: "Disable IR optimizations.") var noOptimize = false

    func run() async throws {
        guard (1...64).contains(jobs) else { throw ValidationError("use 1...64 jobs") }
        if wasmFuel != nil && target != .wasm { throw ValidationError("--wasm-fuel requires Wasm output") }
        var plugins: [any CompilerPlugin] = []
        if let path = proofPolicy {
            let source = try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
            plugins.append(RangeProofs(policy: SourceFile(name: path, source: source)))
        } else if prove { plugins.append(RangeProofs()) }
        let compiler = Compiler(configuration: .init(typeChecking: checking.profile, optimize: !noOptimize,
                                                     inferenceLimit: checking.inferenceLimit ?? 256, wasmFuel: wasmFuel),
                                plugins: plugins)
        if (linkEntry != nil || emitLinkInput || fromLinkInput) && (target != .linux || jobs != 1 || server) {
            throw ValidationError("link options require a one-shot --target arm64-linux build with one job")
        }
        if emitLinkInput && linkEntry != nil { throw ValidationError("choose either --emit-link-input or --link-entry") }
        if fromLinkInput {
            guard let linkEntry, files.count == 1, files[0] != "-", plugins.isEmpty, checking.profile == .explicit, !noOptimize else {
                throw ValidationError("--from-link-input requires one trusted file, --link-entry and no frontend flags")
            }
            let input = try Data(contentsOf: URL(fileURLWithPath: files[0]), options: .alwaysMapped)
            try write(input.withUnsafeBytes { try LinkInput.link($0, entry: linkEntry) })
            return
        }
        if server {
            guard jobs == 1 else { throw ValidationError("--server requires one job") }
            guard files.isEmpty else { throw ValidationError("--server takes no source paths") }
            try serve(compiler, defaultTarget: target)
            return
        }
        guard !files.isEmpty else { throw ValidationError("provide at least one source path") }
        let inputs = try files.map { path -> SourceFile in
            let data = try path == "-" ? FileHandle.standardInput.readDataToEndOfFile()
                                        : Data(contentsOf: URL(fileURLWithPath: path))
            guard let source = String(data: data, encoding: .utf8) else {
                throw ValidationError("invalid UTF-8 in \(path)")
            }
            return SourceFile(name: path, source: source)
        }
        let artifact: Artifact
        if emitLinkInput { artifact = try compiler.compileLinkInput(sources: inputs) }
        else if let linkEntry { artifact = try compiler.link(sources: inputs, entry: linkEntry) }
        else { artifact = try await compiler.compileConcurrently(sources: inputs, to: target.backend, parallelism: jobs) }
        try write(artifact)
    }

    private func write(_ artifact: Artifact) throws {
        if timings {
            FileHandle.standardError.write(try JSONEncoder().encode(artifact.metrics) + Data([10]))
        }
        let bytes = Data(artifact.bytes)
        let o = o ?? (emitLinkInput ? "a.ftli" : linkEntry != nil ? "a.out" : target == .wasm ? "a.wasm" : "a.o")
        if o == "-" { FileHandle.standardOutput.write(bytes) }
        else {
            try bytes.write(to: URL(fileURLWithPath: o), options: .atomic)
            if linkEntry != nil {
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: o)
            }
        }
    }
}

private struct Request: Decodable {
    let id: String?
    let target: OutputTarget?
    let linkEntry: String?
    let reset: Bool?
    let remove: [String]?
    let sources: [String: String]?
}

private struct Response: Encodable {
    var id: String?
    var wasm: Data?
    var object: Data?
    var executable: Data?
    var metrics: Metrics?
    var diagnostic: CompilerDiagnostic?
    var error: String?
}

private func serve(_ compiler: Compiler, defaultTarget: OutputTarget) throws {
    var session = compiler.makeSession()
    while let line = readLine() {
        var response = Response()
        do {
            let request = try JSONDecoder().decode(Request.self, from: Data(line.utf8))
            response.id = request.id
            if request.reset == true { session = compiler.makeSession() }
            for name in request.remove ?? [] { session.remove(name) }
            if let sources = request.sources {
                for name in sources.keys.sorted() {
                    session.update(SourceFile(name: name, source: sources[name]!))
                }
            }
            let target = request.target ?? defaultTarget
            if compiler.configuration.wasmFuel != nil && target != .wasm {
                throw ValidationError("--wasm-fuel requires Wasm output")
            }
            let artifact: Artifact
            if let entry = request.linkEntry {
                guard target == .linux else { throw ValidationError("linkEntry requires arm64-linux") }
                artifact = try session.link(entry: entry)
                response.executable = Data(artifact.bytes)
            } else {
                artifact = try session.compile(to: target.backend)
                if target == .wasm { response.wasm = Data(artifact.bytes) }
                else { response.object = Data(artifact.bytes) }
            }
            response.metrics = artifact.metrics
        } catch let diagnostic as CompilerDiagnostic {
            response.diagnostic = diagnostic
        } catch {
            response.error = String(describing: error)
        }
        FileHandle.standardOutput.write(try JSONEncoder().encode(response) + Data([10]))
    }
}

do {
    let raw = Array(CommandLine.arguments.dropFirst())
    let arguments: [String]
    if raw.first == "--ftls-multiline" {
        // Bazel expands the same param file itself for WorkRequest.arguments.
        guard raw.count == 2 else { throw ValidationError("expected one Bazel param file") }
        if raw[1] == "--persistent_worker" { arguments = [raw[1]] }
        else {
            guard raw[1].hasPrefix("@") else { throw ValidationError("expected @path") }
            let contents = try String(contentsOfFile: String(raw[1].dropFirst()), encoding: .utf8)
            arguments = contents.split(whereSeparator: \.isNewline).map(String.init)
        }
    } else {
        arguments = try ResponseFiles.expand(raw)
    }
    if arguments == ["--persistent_worker"] {
        try NativeWorker().serve()
    } else if NativeAction.matches(arguments) {
        do {
            let action = try NativeAction.parse(arguments)
            try action.run()
        } catch let issue as CompilerDiagnostic {
            FileHandle.standardError.write(Data(NativeWorker.diagnostic(issue).utf8))
            throw ExitCode.failure
        } catch {
            NativeAction.exit(withError: error)
        }
    } else {
        let command = try await Driver.asyncParse(arguments)
        try await command.run()
    }
} catch {
    Driver.exit(withError: error)
}

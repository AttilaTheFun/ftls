import ArgumentParser
import Foundation
import FTLS

struct Driver: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "swiftc",
        abstract: "Compile the FTLS Explicit subset to WebAssembly.")

    @Argument(help: "Swift source paths, or - for stdin.") var files: [String] = []
    @Option(name: .short, help: "Output path, or - for stdout.") var o = "a.wasm"
    @Flag(help: "Read one JSON request per line on stdin.") var server = false
    @Flag(help: "Print phase metrics as JSON on stderr.") var timings = false
    @Flag(help: "Disable IR optimizations.") var noOptimize = false

    func run() throws {
        let compiler = Compiler(configuration: .init(optimize: !noOptimize))
        if server {
            guard files.isEmpty else { throw ValidationError("--server takes no source paths") }
            try serve(compiler)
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
        let artifact = try compiler.compile(sources: inputs)
        if timings {
            FileHandle.standardError.write(try JSONEncoder().encode(artifact.metrics) + Data([10]))
        }
        let bytes = Data(artifact.bytes)
        if o == "-" { FileHandle.standardOutput.write(bytes) }
        else { try bytes.write(to: URL(fileURLWithPath: o), options: .atomic) }
    }
}

private struct Request: Decodable {
    let id: String?
    let reset: Bool?
    let remove: [String]?
    let sources: [String: String]?
}

private struct Response: Encodable {
    var id: String?
    var wasm: Data?
    var metrics: Metrics?
    var diagnostic: CompilerDiagnostic?
    var error: String?
}

private func serve(_ compiler: Compiler) throws {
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
            let artifact = try session.compile()
            response.wasm = Data(artifact.bytes)
            response.metrics = artifact.metrics
        } catch let diagnostic as CompilerDiagnostic {
            response.diagnostic = diagnostic
        } catch {
            response.error = String(describing: error)
        }
        FileHandle.standardOutput.write(try JSONEncoder().encode(response) + Data([10]))
    }
}

Driver.main()

import Foundation
import FTLS

/// Compile the selected Swift sources with native FTLS. Pass only the
/// requested inputs to the Worker and compare its output in the Node host.
@main enum NotebookReference {
    typealias Project = WasmPackageSession
    struct File: Encodable {
        let path: String
        let source: String
    }
    struct Edit: Encodable {
        let data: Data
        let typeChecking: String
        let wasm: Data
    }
    struct Fixture: Encodable {
        let manifest: String
        let paths: [String]
        let files: [File]
        let resource: String
        let edits: [Edit]
    }

    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        func read(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        let manifest = try read("Package.swift")
        let paths = ["Sources/MyApp/App.swift", "Sources/MyCLI/main.swift",
                     "Sources/ProjectLibrary/Greeting.swift", "Tests/ProjectLibrary/GreetingTests.swift"]
        let path = "Resources/ProjectLibrary/Message.txt"
        let project = try Project.Manifest(.init(name: "Package.swift", source: manifest),
                                           paths: paths, withheldPaths: ["Editor.swift"], resourcePaths: [path])
        let grant = try project.selection(package: "notebook", product: "MyApp", kind: .snapshotView)
        let files = try grant.targets.flatMap(\.paths).map { File(path: $0, source: try read($0)) }
        precondition(files.map(\.path) == [paths[2], paths[0]])
        let original = try Data(contentsOf: root.appendingPathComponent(path))
        let values = [original, Data("☃ é e\u{301}".utf8), Data([0,10,13,65]), Data([195,120]), Data(), original]
        var edits = [Edit]()
        for mode in [Configuration.TypeChecking.explicit, .fast] {
            for data in values {
                var session = try grant.makeSession(
                    sources: files.map { SourceFile(name: $0.path, source: $0.source) },
                    resources: [.init(target: "ProjectLibrary", path: path, bytes: Array(data))],
                    configuration: .init(typeChecking: mode))
                let build = try session.compile()
                edits.append(Edit(data: data, typeChecking: mode.rawValue, wasm: Data(build.bytes)))
            }
        }
        let packet = Fixture(manifest: manifest, paths: paths, files: files, resource: path, edits: edits)
        try JSONEncoder().encode(packet).write(to: URL(fileURLWithPath: "notebook.json"))
    }
}

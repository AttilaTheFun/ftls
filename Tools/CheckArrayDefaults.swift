// Linux ARM64. From the root run
// swift Tools/CheckArrayDefaults.swift .build/debug/swiftc
//
// A stock primary from the defining module refers to the provider's
// hidden generators. An external client would synthesize its own.
import Foundation

struct Failure: Error, CustomStringConvertible {
    var description: String
    init(_ message: String) { description = message }
}

let fm = FileManager.default
let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

@discardableResult
func run(_ args: [String]) throws -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = args
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure(output) }
    return output
}

func check(_ driver: String) throws {
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: dir) }
    let source = path("Examples.swift"), main = path("main.swift")
    try """
        public struct Selection: Equatable, Sendable {
            public let enabled: Bool
            public let elements: [String]
            public let name: String
            public init(enabled: Bool = false, elements: [String] = [], name: String) {
                self.enabled = enabled
                self.elements = elements
                self.name = name
            }
        }
        public struct Batch: Equatable {
            public var icons: [String]
            public var visible: Bool
            public var label: String
            public init(icons: [String] = ["", "first", "", "a longer default value", ""], visible: Bool, label: String) {
                self.icons = icons
                self.visible = visible
                self.label = label
            }
        }
        """.write(toFile: source, atomically: true, encoding: .utf8)
    try """
        let item = Selection(name: "d")
        precondition(item.elements.isEmpty && !item.enabled)
        for i in 1...4096 {
            var batch = Batch(visible: i % 2 == 0, label: "a")
            precondition(batch.icons == ["", "first", "", "a longer default value", ""])
            batch.icons.append(String(i))
            precondition(batch.icons.count == 6)
        }
        print("array defaults")
        """.write(toFile: main, atomically: true, encoding: .utf8)
    let runtime = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Sources/FTLSRuntime")
    let files = try fm.contentsOfDirectory(atPath: runtime.path).filter { $0.hasSuffix(".swift") }.sorted()
    try run(["swiftc", "-j", "1", "-whole-module-optimization", "-parse-as-library", "-c",
             "-module-name", "Support", "-o", path("Support.o")] + files.map { runtime.appendingPathComponent($0).path })
    let defaults: Set<String> = [
        "$s5Model9SelectionV7enabled8elements4nameACSb_SaySSGSStcfcfA0_",
        "$s5Model5BatchV5icons7visible5labelACSaySSG_SbSStcfcfA_"
    ]
    for mode in ["5", "6"] {
        for opt in ["-Onone", "-O"] {
            let flags = ["-c", "-swift-version", mode, opt, "-module-name", "Model"]
            let primary = ["swiftc", "-frontend"] + flags + ["-primary-file"]
            try run(primary + [source, main, "-o", path("stock.o")])
            try run(primary + [main, source, "-o", path("client.o")])
            try run([driver, "--compatible", "--ftls-runtime", "-parse-as-library"] + flags + [source, "-o", path("ftls.o")])
            let calls = try run(["nm", "-u", path("client.o")])
            guard defaults.allSatisfy({ calls.contains($0) }) else { throw Failure("no references to array defaults") }
            for provider in ["stock", "ftls"] {
                let link = ["swiftc", "-j", "1", path("client.o"), path(provider + ".o"), path("Support.o"),
                            "-use-ld=bfd", "-Xlinker", "-z", "-Xlinker", "separate-code", "-o", path("check")]
                if provider == "ftls" {
                    let symbols = try run(["readelf", "-Ws", path("ftls.o")]).split(separator: "\n")
                    for name in defaults {
                        guard symbols.contains(where: { row in
                            let fields = row.split(separator: " ")
                            return fields.count == 8 && fields[3] == "FUNC" && fields[4] == "WEAK"
                                && fields[5] == "HIDDEN" && fields[6] != "UND" && fields[7] == name
                        }) else { throw Failure("missing weak hidden definition of \(name)") }
                    }
                }
                try run(link)
                guard try run([path("check")]) == "array defaults\n" else { throw Failure("wrong array value") }
                print("Swift \(mode) \(opt) \(provider) array defaults passed")
            }
        }
    }
}

guard CommandLine.arguments.count == 2 else { throw Failure("expected the path to the FTLS driver") }
try check(CommandLine.arguments[1])

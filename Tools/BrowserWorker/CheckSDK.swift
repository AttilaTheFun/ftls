// Validate the Shaker source checkout used by the optional host tests.
// Read the Isomer release named by Shaker, independent of the working tree.
import Foundation
import FTLS

@main enum CheckSDK {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ message: String) { description = message }
    }

    static func main() {
        do { try check() }
        catch {
            FileHandle.standardError.write(Data("SDK check failed. \(error)\n".utf8))
            exit(1)
        }
    }

    static func check() throws {
        guard CommandLine.arguments.count == 3 else {
            throw Failure("expected paths to Shaker and Isomer")
        }
        let shaker = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let isomer = CommandLine.arguments[2]
        let manifest = try String(contentsOf: shaker.appendingPathComponent("MODULE.bazel"), encoding: .utf8)
        let pins = manifest.split(separator: "\n").filter { $0.hasPrefix("bazel_dep(name = \"isomer\",") }
        guard pins.count == 1,
              let match = pins[0].wholeMatch(of: /bazel_dep\(name = "isomer", version = "([0-9]+\.[0-9]+\.[0-9]+)"\)/) else {
            throw Failure("expected one exact Isomer release in Shaker's MODULE.bazel")
        }
        let release = "v" + match.1
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        git.arguments = ["git", "-C", isomer, "show", "refs/tags/\(release):MODULE.bazel"]
        let output = Pipe()
        git.standardOutput = output
        try git.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        git.waitUntilExit()
        guard git.terminationStatus == 0 else {
            throw Failure("Isomer \(release) must be present in the local checkout")
        }
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let prefix = "url = \"https://github.com/AttilaTheFun/isomer_hermetic_toolchains/releases/download/"
        let matches = lines.indices.filter {
            lines[$0].hasPrefix(prefix) && lines[$0].hasSuffix("_wasm-i18n.artifactbundle.tar.gz\",")
        }
        guard matches.count == 1, let index = matches.first, index > 0,
              lines[index - 1] == "swift.wasm_sdk(", index + 1 < lines.count,
              let tag = lines[index].dropFirst(prefix.count).split(separator: "/").first,
              let hash = lines[index + 1].wholeMatch(of: /sha256 = "([0-9a-f]{64})",/) else {
            throw Failure("cannot identify Isomer \(release)'s single-threaded WASI SDK")
        }
        let actual = "\(tag)/\(hash.1)"
        guard actual == WasmPackageSession.sdkIdentity else {
            throw Failure("Shaker pins Isomer \(release) with SDK \(actual), FTLS expects \(WasmPackageSession.sdkIdentity)")
        }
        print("Shaker's Isomer \(release) matches FTLS SDK \(actual)")
    }
}

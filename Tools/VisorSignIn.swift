// Usage from the repository root on Linux with jq and sha256sum
// swift Tools/VisorSignIn.swift first.json [next.json ...]
//
// Each argument is one complete, ordered ls reply from the sign-in-code
// fixture in a single launch of Visor a382febf. Stop at the first alert.
import Foundation

struct Refusal: Error, CustomStringConvertible {
    let description: String
    init(_ reason: String) { description = reason }
}

func digest(_ path: String) throws -> String {
    let input = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    defer { try? input.close() }
    let canonical = Process(), hash = Process()
    canonical.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    canonical.arguments = ["jq", "-eS", "."]
    canonical.standardInput = input
    let bytes = Pipe(), output = Pipe()
    canonical.standardOutput = bytes
    hash.executableURL = canonical.executableURL
    hash.arguments = ["sha256sum"]
    hash.standardInput = bytes
    hash.standardOutput = output
    try hash.run()
    do { try canonical.run() }
    catch {
        hash.terminate()
        throw error
    }
    let value = try output.fileHandleForReading.readToEnd() ?? Data()
    canonical.waitUntilExit()
    hash.waitUntilExit()
    guard canonical.terminationStatus == 0, hash.terminationStatus == 0, value.count >= 64 else {
        throw Refusal("Cannot read a complete screen from \(path)")
    }
    return String(decoding: value.prefix(64), as: UTF8.self)
}

func check(_ paths: ArraySlice<String>) throws {
    let chat = "2c09397e1f4f6ff2f8890067f181b5764352b795e77b4004683f7e205f24aabe"
    let alert = "46a609885c9c0448f54fd319009cce5baaba539a296318af2ec19661786e6863"
    guard (1...24).contains(paths.count) else { throw Refusal("Expected 1 to 24 sign-in replies") }
    for (i, path) in paths.enumerated() {
        let observed = try digest(path)
        guard observed == (i == paths.count - 1 ? alert : chat) else {
            throw Refusal("Unexpected sign-in reply \(i+1) in \(path) (\(observed))")
        }
    }
    print("First screen \(paths.count == 1 ? "alert" : "chat"), alert on read \(paths.count)")
}

do { try check(CommandLine.arguments.dropFirst()) }
catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}

import ArgumentParser
import Foundation

#if os(Linux)
import Glibc

// Re-exec only the Bazel client. A newly started server otherwise inherits
// Foundation.Process's completion socket and waitUntilExit can hang even
// after timeout exits. Keep stdin and both log descriptors, and let the
// supervising timeout process own the completion socket until client exit.
func launchBazelClient() throws -> Never {
    guard CommandLine.arguments.dropFirst(2).first == "bazel" else {
        throw Failure("expected Bazel client")
    }
    let descriptors = try FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd")
    for name in descriptors {
        guard let fd = Int32(name), fd > 2 else { continue }
        // The directory handle may already have been closed.
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) != -1 || errno == EBADF else {
            throw Failure("cannot mark descriptor \(fd) close-on-exec")
        }
    }
    let args = CommandLine.unsafeArgv.advanced(by: 2)
    execvp("bazel", args)
    throw Failure("cannot start Bazel client (errno \(errno))")
}
#endif

/// Run in a disposable Linux checkout after ApplicationOverlay --apply.
/// Keep the output outside the workspace so it never enters Bazel's inputs.
struct ApplicationRounds: ParsableCommand {
    enum App: String, ExpressibleByArgument { case storybook, visor }
    @Argument var app: App
    @Option(help: "Isomer examples or Visor checkout with an applied overlay.") var workspace: String
    @Option(help: "New results directory, outside the checkout.") var output: String
    @Option(help: "Number of paired edit rounds.") var rounds = 4
    @Option(help: "Wall budget for this invocation, including initial builds.") var seconds = 540
    @Flag(help: "Begin with FTLS. Reverse this on the next fresh lease.") var mixedFirst = false

    var story: Bool { app == .storybook }
    var target: String {
        story ? "//isomer/headless/storybook_headless_application" : "//applications/visor_headless"
    }
    var editFile: String {
        story ? "HighlightPredicates_SwiftHighlighter.swift" : "DigitParsing_SocketFileURL.swift"
    }
    var modules: [String] {
        story ? ["HighlightPredicates", "StoryBodies"] :
            ["DigitParsing", "SymbolLayout", "PathBodies", "TextHelpers", "AppearanceBodies", "ClientHelpers", "InterfaceHelpers"]
    }
    func options(mixed: Bool) -> [String] {
        var args = story ? ["--@isomer//headless", "--symlink_prefix=/"] : ["--config=headless"]
        args += ["--jobs=6", "--strategy=SwiftCompile=local", "--remote_cache=", "--remote_upload_local_results=false"]
        if mixed {
            args += ["--@ftls//Toolchain:enabled", "--strategy=FTLSCompile=worker", "--@ftls//Toolchain:timings"]
        }
        return args
    }

    var declaration: String { story ? "isDigit" : "hexValue" }

    func edit(_ original: String, round: Int) throws -> String {
        let old = story ? #"isDigit(_ c: Unicode.Scalar) -> Bool { ("0"..."9""# : "48...57"
        let new = story ? #"isDigit(_ c: Unicode.Scalar) -> Bool { ("0"..."8""# : "48...56"
        guard original.components(separatedBy: old).count == 2,
              original.components(separatedBy: "func \(declaration)(").count == 2,
              story || original.hasPrefix("public func hexValue(") else {
            throw Failure("expected one original digit bound in \(editFile)")
        }
        // Identical inputs for the pair. A distinct comment prevents reuse
        // of an earlier round's edited file by a content-addressed cache.
        return original.replacingOccurrences(of: old, with: new) + "\n// round \(round)\n"
    }

    func order(round: Int) -> [Bool] {
        let first = round.isMultiple(of: 2) ? !mixedFirst : mixedFirst
        return [first, !first]
    }

    func run() throws {
        guard (1...20).contains(rounds), (30...3600).contains(seconds) else {
            throw ValidationError("use 1...20 rounds and 30...3600 seconds")
        }
        let root = URL(fileURLWithPath: workspace, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let results = URL(fileURLWithPath: output, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let fm = FileManager.default
        let extracted = root.appendingPathComponent("ftls_extracted")
        let file = extracted.appendingPathComponent(editFile)
        let sourceMap = extracted.appendingPathComponent("Sources.json")
        guard !results.pathComponents.starts(with: root.pathComponents),
              !fm.fileExists(atPath: results.path),
              fm.fileExists(atPath: sourceMap.path),
              file.resolvingSymlinksInPath().path == file.path else {
            throw ValidationError("use a fresh output directory outside the overlaid workspace")
        }
        let original = try String(contentsOf: file, encoding: .utf8)
        _ = try edit(original, round: 1)
        try fm.createDirectory(at: results, withIntermediateDirectories: true)
        try fm.copyItem(at: file, to: results.appendingPathComponent(editFile))
        try fm.copyItem(at: sourceMap, to: results.appendingPathComponent("Sources.json"))
        let start = ContinuousClock.now
        let tool = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath().path
        func path(_ name: String) -> String { results.appendingPathComponent(name).path }
        func save(_ name: String, _ contents: String) throws {
            try contents.write(toFile: path(name), atomically: true, encoding: .utf8)
        }
        func recordLoad(_ name: String) throws {
            let load = try String(contentsOfFile: "/proc/loadavg", encoding: .utf8)
            let cpu = try String(contentsOfFile: "/proc/stat", encoding: .utf8).split(separator: "\n").first ?? ""
            let memory = try String(contentsOfFile: "/proc/meminfo", encoding: .utf8)
                .split(separator: "\n").filter { $0.hasPrefix("MemAvailable:") || $0.hasPrefix("MemTotal:") }
            var cgroup = ""
            if let stats = try? String(contentsOfFile: "/sys/fs/cgroup/memory.stat", encoding: .utf8) {
                for line in stats.split(separator: "\n") where line.hasPrefix("anon ") || line.hasPrefix("file ") {
                    cgroup += "cgroup_bytes \(line)\n"
                }
            }
            try save(name + ".load", "\(Date().timeIntervalSince1970)\n" + load + cpu + "\n" +
                     memory.joined(separator: "\n") + "\n" + cgroup)
        }
        struct TimedOut: Error { let step: String }
        func execute(_ name: String, _ args: [String], env: [String: String] = [:],
                     limit: Int = 45) throws -> String {
            let remaining = seconds - Int(start.duration(to: .now).components.seconds) - 5
            guard remaining > 0 else { throw Failure("measurement deadline before \(name)") }
            try save("status", "running \(name)\n")
            try JSONEncoder().encode(args).write(to: results.appendingPathComponent(name + ".args.json"), options: .atomic)
            let log = path(name + ".log")
            guard fm.createFile(atPath: log, contents: nil) else { throw Failure("cannot create \(log)") }
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: log))
            let child = Process()
            child.currentDirectoryURL = root
            child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            let launcher = args.first == "bazel" ? [tool, "_bazel"] : []
            let budget = min(remaining, limit)
            try save(name + ".limit", "\(budget)\n")
            child.arguments = ["timeout", "--kill-after=2", "\(budget)"] + launcher + args
            child.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new }
            child.standardOutput = handle
            child.standardError = handle
            try child.run()
            child.waitUntilExit()
            try handle.close()
            try save(name + ".exit", "\(child.terminationStatus)\n")
            guard child.terminationStatus == 0 else {
                try save("status", "failed \(name) exit \(child.terminationStatus)\n")
                if [124, 137].contains(child.terminationStatus) || child.terminationReason == .uncaughtSignal {
                    throw TimedOut(step: name)
                }
                throw Failure("command failed, see \(log)")
            }
            return try String(contentsOfFile: log, encoding: .utf8)
        }

        var report = ""
        var firstBuild = true
        func build(_ name: String, mixed: Bool, edited: Bool = false) throws {
            try recordLoad(name + ".start")
            let trace = path(name + ".json")
            let actions = path(name + ".actions")
            var command = ["bazel", "build"] + options(mixed: mixed) + ["--profile=" + trace]
            if edited { command.append("--execution_log_json_file=" + actions) }
            let budget = firstBuild ? 405 : 75
            firstBuild = false
            let log = try execute(name, command + [target], limit: budget)
            try recordLoad(name + ".end")
            guard let tail = log.components(separatedBy: "Elapsed time: ").dropFirst().last,
                  let number = tail.split(separator: "s").first, let elapsed = Double(number) else {
                throw Failure("missing Bazel elapsed time in \(name)")
            }
            let profile = try execute(name + ".profile", [tool, "profile", trace, "--elapsed",
                                                           String(elapsed), "--matching", "ftls_extracted"])
            if edited {
                let kind = mixed ? "FTLSCompile" : "SwiftCompile"
                let label = "//ftls_extracted:" + modules[0] + (mixed ? "_native" : "_stock")
                let runner = mixed ? "worker" : "local"
                let query = #"select(.targetLabel==$label and .mnemonic==$kind and .runner==$runner and .cacheHit==false) | .targetLabel"#
                let matches = try execute(name + ".verify", ["jq", "-r", "--arg", "label", label,
                    "--arg", "kind", kind, "--arg", "runner", runner, query, actions])
                guard matches.split(separator: "\n") == [Substring(label)] else {
                    throw Failure("expected one uncached \(runner) \(kind) for \(label) in \(name)")
                }
            }
            report += name + "\n" + profile
            for line in log.split(separator: "\n") where line.contains("checkingAndIRNS") {
                report += line + "\n"
            }
            try save("builds.txt", report)
        }

        func sample(_ name: String, mixed: Bool) throws {
            let prefix = story ? ["--symlink_prefix=/"] : []
            let info = try execute(name + ".bin", ["bazel", "info", "bazel-bin"] + prefix)
            guard let bin = info.split(separator: "\n").last(where: { $0.hasPrefix("/") }) else {
                throw Failure("cannot locate bazel-bin")
            }
            let binary = String(bin) + "/" + String(target.dropFirst(2)) + (story ? "/storybook_headless_application" : "/visor_headless")
            if mixed {
                let manifests = modules.flatMap { ["--manifest", "\(bin)/ftls_extracted/\($0)_native/\($0).json"] }
                _ = try execute(name + ".coverage", [tool, "headless", binary, "--symbols-only",
                    "--source-map", sourceMap.path] + manifests)
            }
            let env = story ? ["ISO_STORYBOOK_STORY": "text.styles"] : ["fixture": "snapshot", "fixture.screen": "chat"]
            try recordLoad(name + ".runtime.start")
            _ = try execute(name + ".runtime", [tool, "headless", binary, "--runs", "3", "--requests", "2",
                "--replies", path(name + ".replies")], env: env)
            try recordLoad(name + ".runtime.end")
        }

        func measurePair(_ round: Int) throws {
            for mixed in order(round: round) {
                let name = "\(round)." + (mixed ? "mixed" : "stock")
                try build(name + ".prepare", mixed: mixed)
                try sample(name, mixed: mixed)
                try build(name + ".noop", mixed: mixed)
                guard try Data(contentsOf: file) == Data(original.utf8) else {
                    throw Failure("source changed before \(name)")
                }
                let source = try edit(original, round: round)
                try save(name + ".edit.source", "\(editFile) \(declaration)\n" + source)
                try source.write(to: file, atomically: true, encoding: .utf8)
                do {
                    try build(name + ".edit", mixed: mixed, edited: true)
                } catch {
                    try original.write(to: file, atomically: true, encoding: .utf8)
                    throw error
                }
                try original.write(to: file, atomically: true, encoding: .utf8)
                try build(name + ".restore", mixed: mixed)
            }
            _ = try execute("\(round).compare", [tool, "compare-replies", path("\(round).stock.replies"),
                path("\(round).mixed.replies"), "--runs", "3", "--requests", "2"])
        }

        do {
            let prefix = story ? ["--symlink_prefix=/"] : []
            _ = try execute("server", ["bazel", "info", "server_pid"] + prefix, limit: 60)
            var completed = "", timeouts = ""
            for round in 1...rounds {
                do {
                    try measurePair(round)
                    completed += "\(round)\n"
                    try save("completed", completed)
                } catch let failure as TimedOut {
                    timeouts += failure.step + "\n"
                    try save("timeouts", timeouts)
                }
            }
            guard timeouts.isEmpty else { throw Failure("incomplete pairs, see \(path("timeouts"))") }
            try save("status", "complete\n")
        } catch {
            try save("status", "failed \(error)\n")
            throw error
        }
    }
}

func checkApplicationRounds() throws {
    let args = ["--workspace", ".", "--output", "out"]
    let story = try ApplicationRounds.parse(["storybook", "--mixed-first"] + args)
    let visor = try ApplicationRounds.parse(["visor"] + args)
    let ident = #"public func isIdent(_ c: Unicode.Scalar) -> Bool { isIdentStart(c) || ("0"..."9").contains(c) }"#
    let digit = #"public func isDigit(_ c: Unicode.Scalar) -> Bool { ("0"..."9").contains(c) }"#
    let source = ident + "\n" + digit
    let hex = "public func hexValue(_ byte: UInt8) -> UInt8? { switch byte { case 48...57: byte - 48 } }"
    guard story.order(round: 1) == [true, false], story.order(round: 2) == [false, true],
          story.order(round: 3) == story.order(round: 1), visor.order(round: 1) == [false, true],
          try story.edit(source, round: 1) == ident + "\n" + digit.replacingOccurrences(of: "9", with: "8") + "\n// round 1\n",
          try visor.edit(hex, round: 2) == hex.replacingOccurrences(of: "57", with: "56") + "\n// round 2\n",
          (try? story.edit(ident, round: 1)) == nil,
          (try? story.edit(source + digit, round: 1)) == nil,
          (try? visor.edit(hex + "48...57", round: 1)) == nil else {
        throw Failure("incorrect application benchmark ordering or source edit")
    }
}

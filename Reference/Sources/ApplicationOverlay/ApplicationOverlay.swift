import ArgumentParser
import Foundation
import Inventory
import SwiftParser
import SwiftSyntax

enum Application: String, ExpressibleByArgument {
    case storybook, visor

    var revision: String {
        switch self {
        case .storybook: "66fcdc2fdf8b26561874a2d35164efa8038107ed"
        case .visor: "158df38166e31433bd1bf235f0cb855191659a2c"
        }
    }

    var prefix: String { self == .storybook ? "examples/" : "" }

    struct Group {
        let module: String
        let target: String
        let library: String
        let selections: [(path: String, names: [String])]
    }

    var groups: [Group] {
        switch self {
        case .storybook:
            [.init(module: "Storybook", target: "isomer/storybook", library: "HighlightPredicates",
                   selections: [("shared/swift_highlighter/SwiftHighlighter.swift", ["isIdentStart", "isIdent", "isDigit"])])]
        case .visor:
            [.init(module: "VisorProtocol", target: "libraries/visor_protocol", library: "DigitParsing",
                   selections: [("libraries/visor_protocol/Sources/JSONValue.swift", ["hexDigit"]),
                                ("libraries/visor_protocol/Sources/SocketFileURL.swift", ["hexValue"])]),
             .init(module: "VisorUI", target: "libraries/visor_ui", library: "SymbolLayout",
                   selections: [("libraries/visor_ui/Sources/QRCode.swift", ["dataLength", "rawDataModules"])])]
        }
    }

    var probes: String {
        switch self {
        case .storybook:
            """
            for i in 0...0x10ffff {
                guard let c = Unicode.Scalar(i) else { continue }
                let start = i == 95 || (65...90).contains(i) || (97...122).contains(i)
                let digit = (48...57).contains(i)
                guard isIdentStart(c) == start, isIdent(c) == (start || digit), isDigit(c) == digit else {
                    Issue.record("bad classification at \\(i)")
                    return
                }
            }
            """
        case .visor:
            """
            for i in UInt8.min...UInt8.max {
                let c = Unicode.Scalar(i)
                let expected = UInt8(String(c), radix: 16)
                #expect(hexValue(i) == expected)
                #expect(hexDigit(c) == expected.map { UInt32($0) })
            }
            #expect(hexDigit("λ") == nil)
            #expect(dataLength(10, version: 9) == 92)
            #expect(dataLength(10, version: 10) == 100)
            #expect(rawDataModules(version: 1) == 208)
            #expect(rawDataModules(version: 7) == 1568)
            #expect(rawDataModules(version: 40) == 29648)
            """
        }
    }
}

private struct Extraction: Encodable {
    let source: String
    let module: String
    let library: String
    let generated: String
    let function: String
    let firstLine: Int
    let lastLine: Int
}

private struct Overlay {
    let root: URL
    let app: Application
    var changes: [String: String] = [:]
    var records: [Extraction] = []

    func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    // Lift only the access and enclosing scope. Preserve every byte from
    // the func keyword through the right brace, including the entire body.
    mutating func extract(_ path: String, _ names: [String], for group: Application.Group) throws -> String {
        let input = try read(path)
        let tree = Parser.parse(source: input)
        guard !tree.hasError else { throw ValidationError("SwiftSyntax failed to parse \(path)") }
        let converter = SourceLocationConverter(fileName: path, tree: tree)
        var nodes = [Syntax(tree)]
        var matches: [String: FunctionDeclSyntax] = [:]
        while let node = nodes.popLast() {
            if let fn = node.as(FunctionDeclSyntax.self), names.contains(fn.name.text) {
                guard matches.updateValue(fn, forKey: fn.name.text) == nil else {
                    throw ValidationError("ambiguous selection \(path) \(fn.name.text)")
                }
            }
            nodes.append(contentsOf: node.children(viewMode: .sourceAccurate).filter { !$0.is(TokenSyntax.self) })
        }
        guard matches.count == names.count else { throw ValidationError("missing function(s) in \(path)") }
        let filename = group.library + "_" + URL(fileURLWithPath: path).lastPathComponent
        var bytes = Array(input.utf8)
        var lifted: [String] = []
        for fn in matches.values.sorted(by: { $0.position.utf8Offset > $1.position.utf8Offset }) {
            guard let body = fn.body, fn.attributes.isEmpty, fn.signature.effectSpecifiers == nil,
                  fn.genericParameterClause == nil else { throw ValidationError("unsupported declaration \(fn.name.text)") }
            let first = fn.funcKeyword.positionAfterSkippingLeadingTrivia
            let last = body.endPositionBeforeTrailingTrivia
            let text = String(decoding: bytes[first.utf8Offset..<last.utf8Offset], as: UTF8.self)
            lifted.append("public " + text)
            let args = fn.signature.parameterClause.parameters.map { p in
                let local = (p.secondName ?? p.firstName).text
                return p.firstName.text == "_" ? local : "\(p.firstName.text): \(local)"
            }.joined(separator: ", ")
            let call = "{ return \(group.library).\(fn.name.text)(\(args)) }"
            bytes.replaceSubrange(body.positionAfterSkippingLeadingTrivia.utf8Offset..<last.utf8Offset, with: call.utf8)
            records.append(.init(source: path, module: group.module, library: group.library,
                                 generated: "ftls_extracted/" + filename, function: fn.name.text,
                                 firstLine: converter.location(for: first).line, lastLine: converter.location(for: last).line))
        }
        changes[path] = "import \(group.library)\n" + String(decoding: bytes, as: UTF8.self)
        let generated = lifted.reversed().joined(separator: "\n\n") + "\n"
        guard !SourceCounts(source: generated).syntaxErrors else { throw ValidationError("invalid extraction \(path)") }
        changes[app.prefix + "ftls_extracted/" + filename] = generated
        return filename
    }

    // Preserve the source used to generate the Storybook's code listings.
    // Only the mixed library substitutes a file containing the host witnesses.
    mutating func views(_ build: inout String) throws {
        let package = "examples/isomer/storybook/"
        let file = package + "stories/Text.swift"
        let original = try read(file)
        let tree = Parser.parse(source: original)
        let locations = SourceLocationConverter(fileName: file, tree: tree)
        let names = ["TextStylesStory", "TextWeightsStory", "TextTrackingStory", "TextMarkdownStory"]
        let declarations = tree.statements.compactMap { $0.item.as(StructDeclSyntax.self) }
            .filter { names.contains($0.name.text) }
        guard !tree.hasError, Set(declarations.map { $0.name.text }) == Set(names) else {
            throw ValidationError("missing or invalid view declarations")
        }
        var bytes = Array(original.utf8)
        var selected: [String] = []
        for decl in declarations.reversed() {
            let first = decl.positionAfterSkippingLeadingTrivia
            let last = decl.endPositionBeforeTrailingTrivia
            let range = first.utf8Offset..<last.utf8Offset
            selected.append(String(decoding: bytes[range], as: UTF8.self))
            let name = decl.name.text
            let wrapper = """
                struct \(name): View {
                    var body: some View { renderFTLSBody(ftlsBody\(name)) }
                }
                """
            bytes.replaceSubrange(range, with: wrapper.utf8)
            records.append(.init(source: file, module: "Storybook", library: "StoryBodies",
                                 generated: "ftls_extracted/Bodies.swift", function: name + ".body",
                                 firstLine: locations.location(for: first).line, lastLine: locations.location(for: last).line))
        }
        changes[app.prefix + "ftls_extracted/Bodies.swift"] = "import SwiftUI\n\n" +
            selected.reversed().joined(separator: "\n\n") + "\n"
        let host = "import StoryBodies\nimport FTLSViewRuntime\n" + String(decoding: bytes, as: UTF8.self)
        changes[app.prefix + "ftls_extracted/Text.swift"] = host
        let originalBuild = changes[package + "BUILD.bazel"]!
        let sources = "    name = \"storybook\",\n    srcs = _CATALOG,"
        let deps = "        \"//ftls_extracted:HighlightPredicates\","
        guard originalBuild.contains(sources), originalBuild.contains(deps) else {
            throw ValidationError("missing Storybook library anchors")
        }
        let mixed = """
                name = "storybook",
                srcs = [src for src in _CATALOG if src != "stories/Text.swift"] + select({
                    "@ftls//Toolchain:use_ftls": ["//ftls_extracted:Text.swift"],
                    "//conditions:default": ["stories/Text.swift"],
                }),
            """
        let end = "        \"@isomer//:swift_ui\",\n    ],\n)"
        let replacement = """
                    "@isomer//:swift_ui",
                ] + select({
                    "@ftls//Toolchain:use_ftls": ["//ftls_extracted:StoryBodies", "//ftls_extracted:ViewRuntime"],
                    "//conditions:default": [],
                }),
            )
            """
        guard originalBuild.components(separatedBy: end).count == 2 else { throw ValidationError("missing SwiftUI edge") }
        changes[package + "BUILD.bazel"] = originalBuild.replacingOccurrences(of: sources, with: mixed)
            .replacingOccurrences(of: end, with: replacement)
        build = build.replacingOccurrences(of: "\"ftls_swift_library\")", with: "\"ftls_swift_library\", \"ftls_view_bodies\")")
            .replacingOccurrences(of: "\"swift_test\")", with: "\"swift_library\", \"swift_test\")")
        build += """

            exports_files(["Text.swift"])

            ftls_view_bodies(
                name = "StoryBodies",
                module_name = "StoryBodies",
                srcs = ["Bodies.swift"],
                tags = ["manual"],
            )

            swift_library(
                name = "ViewRuntime",
                module_name = "FTLSViewRuntime",
                features = ["swift.enable_v6"],
                srcs = ["@ftls//Toolchain/Isomer:ViewRuntime.swift"],
                deps = ["@isomer//:swift_ui", "@isomer//:foundation"],
                tags = ["manual"],
            )

            """
    }

    // Compile an original, complete enum source. The stock target still
    // declares the type, synthesizes conformances and translates the tag.
    mutating func paths(_ build: inout String) throws {
        let package = "libraries/visor_protocol/"
        let path = package + "Sources/ConnectionPath.swift"
        let original = try read(path)
        let tree = Parser.parse(source: original)
        guard !tree.hasError, let type = tree.statements.first?.item.as(EnumDeclSyntax.self),
              type.name.text == "ConnectionPath" else { throw ValidationError("expected ConnectionPath") }
        let locations = SourceLocationConverter(fileName: path, tree: tree)
        var host = Array(original.utf8)
        let tag = "Int32(Self.allCases.firstIndex(of: self)!)"
        var lifted = 0
        for item in type.memberBlock.members.reversed() {
            let name: String, body: Syntax, args: String
            if let fn = item.decl.as(FunctionDeclSyntax.self), let implementation = fn.body, fn.name.text == "matches" {
                name = fn.name.text
                body = Syntax(implementation)
                args = tag + ", address"
            } else if let property = item.decl.as(VariableDeclSyntax.self),
                      let first = property.bindings.first, first.pattern.trimmedDescription == "title",
                      let implementation = first.accessorBlock {
                name = "title"
                body = Syntax(implementation)
                args = tag
            } else if item.decl.is(EnumCaseDeclSyntax.self) { continue }
            else { throw ValidationError("unrecognized ConnectionPath member") }
            let call = "{ PathBodies.ftls_ConnectionPath_\(name)(\(args)) }"
            host.replaceSubrange(body.positionAfterSkippingLeadingTrivia.utf8Offset..<body.endPositionBeforeTrailingTrivia.utf8Offset,
                                 with: call.utf8)
            records.append(.init(source: path, module: "VisorProtocol", library: "PathBodies", generated: path,
                                 function: "ConnectionPath." + name,
                                 firstLine: locations.location(for: item.positionAfterSkippingLeadingTrivia).line,
                                 lastLine: locations.location(for: item.endPositionBeforeTrailingTrivia).line))
            lifted += 1
        }
        guard lifted == 2 else { throw ValidationError("missing ConnectionPath members") }
        changes["ftls_extracted/ConnectionPath.swift"] = "import PathBodies\n" + String(decoding: host, as: UTF8.self)
        let previous = changes[package + "BUILD.bazel"]!
        let input = "    srcs = glob([\"Sources/*.swift\"]),"
        let deps = "    deps = [\"//ftls_extracted:DigitParsing\"],"
        guard previous.contains(input), previous.contains(deps) else { throw ValidationError("missing VisorProtocol anchors") }
        let sources = """
                srcs = glob(["Sources/*.swift"], exclude = ["Sources/ConnectionPath.swift"]) + select({
                    "@ftls//Toolchain:use_ftls": ["//ftls_extracted:ConnectionPath.swift"],
                    "//conditions:default": ["Sources/ConnectionPath.swift"],
                }),
            """
        let dependencies = """
                deps = ["//ftls_extracted:DigitParsing"] + select({
                    "@ftls//Toolchain:use_ftls": ["//ftls_extracted:PathBodies"],
                    "//conditions:default": [],
                }),
            """
        changes[package + "BUILD.bazel"] = previous.replacingOccurrences(of: input, with: sources)
            .replacingOccurrences(of: deps, with: dependencies) + "\nexports_files([\"Sources/ConnectionPath.swift\"])\n"
        build = build.replacingOccurrences(of: "\"ftls_swift_library\")", with: "\"ftls_swift_library\", \"ftls_enum_bodies\")")
        build += """

            exports_files(["ConnectionPath.swift"])

            ftls_enum_bodies(
                name = "PathBodies",
                module_name = "PathBodies",
                srcs = ["//libraries/visor_protocol:Sources/ConnectionPath.swift"],
                tags = ["manual"],
            )

            """
    }

    mutating func prepare(ftls: String, includeViews: Bool, includePaths: Bool) throws {
        let module = app.prefix + "MODULE.bazel"
        let temporary = app.prefix + "ftls_extracted/"
        guard !FileManager.default.fileExists(atPath: root.appendingPathComponent(temporary).path) else {
            throw ValidationError("overlay directory already exists")
        }
        var dependencies = try read(module)
        if app == .visor {
            dependencies += "\nsingle_version_override(module_name = \"rules_swift\", version = \"4.4.0.isomer.5\")\n"
        }
        dependencies += """

        bazel_dep(name = "ftls", version = "0.0.0")
        local_path_override(module_name = "ftls", path = \(String(reflecting: ftls)))

        """
        changes[module] = dependencies
        var build = """
            load("@ftls//Toolchain:defs.bzl", "ftls_swift_library")
            load("@rules_swift//swift:swift.bzl", "swift_test")

            package(default_visibility = ["//visibility:public"])

            """
        for group in app.groups {
            var files: [String] = []
            for (path, names) in group.selections {
                files.append(try extract(path, names, for: group))
            }
            build += """

                ftls_swift_library(
                    name = "\(group.library)",
                    module_name = "\(group.library)",
                    srcs = \(files),
                )

                """
            let label = "//ftls_extracted:" + group.library
            let path = app.prefix + group.target + "/BUILD.bazel"
            let original = try read(path)
            let anchor = "    module_name = \"\(group.module)\",\n"
            let needle = anchor + (group.module == "VisorProtocol" ? "" : "    deps = [\n")
            let replacement = anchor + (group.module == "VisorProtocol" ? "    deps = [\"\(label)\"],\n"
                                                                      : "    deps = [\n        \"\(label)\",\n")
            guard original.components(separatedBy: needle).count == 2 else {
                throw ValidationError("cannot uniquely find \(group.module) in \(path)")
            }
            changes[path] = original.replacingOccurrences(of: needle, with: replacement)
        }
        if includeViews { try views(&build) }
        if includePaths { try paths(&build) }
        let libraries = app.groups.map(\.library)
        var deps = libraries.map { ":" + $0 }
        if includePaths { deps.append("//libraries/visor_protocol") }
        build += """

            swift_test(
                name = "ExtractionTests",
                srcs = ["Tests.swift"],
                features = ["swift.enable_v6"],
                deps = \(deps),
            )

            """
        changes[temporary + "BUILD.bazel"] = build
        changes[temporary + "Tests.swift"] = libraries.map { "import " + $0 + "\n" }.joined() +
            "import Testing\n@Test func extractedFunctions() {\n" + app.probes + "\n}\n"
        if includePaths {
            changes[temporary + "Tests.swift"]! += """

                import VisorProtocol
                @Test func checkPaths() {
                    #expect(ConnectionPath.allCases.map { $0.title } == ["HTTP", "HTTPS", "SSH"])
                    let examples: [(String, ConnectionPath)] = [
                        ("host", .https), ("user@host", .ssh), ("http://example.org", .http),
                        ("ssh://host", .ssh), ("https://name@example.org", .https),
                        (String(repeating: "abc", count: 100), .https),
                    ]
                    for (address, kind) in examples {
                        #expect(ConnectionPath.allCases.filter { $0.matches(address) } == [kind])
                    }
                }

                """
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        changes[temporary + "Sources.json"] = String(decoding: try encoder.encode(records), as: UTF8.self) + "\n"
    }
}

@main
struct ApplicationOverlay: ParsableCommand {
    @Argument(help: "storybook or visor.") var application: Application
    @Option(help: "Disposable clean checkout of the pinned app revision.") var checkout: String
    @Option(help: "Path to the FTLS checkout.") var ftls: String
    @Flag(help: "Also compile the original ConnectionPath.swift in Visor.") var paths = false
    @Flag(help: "Also compile four stateless Storybook view bodies.") var views = false
    @Flag(help: "Write changes to the disposable checkout. The default prints the plan.") var apply = false

    func run() throws {
        let root = URL(fileURLWithPath: checkout, isDirectory: true).standardizedFileURL
        let compiler = URL(fileURLWithPath: ftls, isDirectory: true).standardizedFileURL
        func git(_ arguments: String...) throws -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git", "-C", root.path] + arguments
            process.standardOutput = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw ValidationError("cannot inspect checkout") }
            return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard try git("rev-parse", "HEAD") == application.revision,
              try git("status", "--porcelain").isEmpty,
              FileManager.default.fileExists(atPath: compiler.appendingPathComponent("Toolchain/defs.bzl").path) else {
            throw ValidationError("expected clean revision \(application.revision) and FTLS with Toolchain/defs.bzl")
        }
        var overlay = Overlay(root: root, app: application)
        guard !views || application == .storybook else { throw ValidationError("--views requires storybook") }
        guard !paths || application == .visor else { throw ValidationError("--paths requires visor") }
        try overlay.prepare(ftls: compiler.path, includeViews: views, includePaths: paths)
        for path in overlay.changes.keys.sorted() {
            print(path)
            if apply {
                let url = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try overlay.changes[path]!.write(to: url, atomically: true, encoding: .utf8)
            }
        }
        print("\(overlay.records.count) original declarations. \(apply ? "Applied." : "Dry run.")")
    }
}

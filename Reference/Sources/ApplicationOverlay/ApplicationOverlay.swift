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
        var runtime = false
        var captures: [String: [(name: String, type: String)]] = [:]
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
             .init(module: "VisorProtocol", target: "libraries/visor_protocol", library: "TextHelpers", runtime: true,
                   captures: [
                       "encode": [("alphabet", "[UInt8]")],
                       "inboundText": [("inboundMarker", "String"), ("separator", "String")],
                       "outboundText": [("outboundMarker", "String"), ("separator", "String")],
                   ],
                   selections: [("libraries/visor_protocol/Sources/AgentMessageMarkers.swift", ["inboundText", "outboundText"]),
                                ("libraries/visor_protocol/Sources/Base64URL.swift", ["encode", "decode"]),
                                ("libraries/visor_protocol/Sources/SharedFolder.swift", ["trimmed", "rest", "host", "guest"]),
                                ("libraries/visor_protocol/Sources/VersionTitle.swift", ["of"])]),
             .init(module: "VisorClient", target: "libraries/visor_client", library: "ClientHelpers", runtime: true,
                   selections: [("libraries/visor_client/Sources/AgentServerConnection.swift", ["retryDelay"]),
                                ("libraries/visor_client/Sources/SavedDrafts.swift", ["key"]),
                                ("libraries/visor_client/Sources/RelayCourier.swift", ["said"])]),
             .init(module: "VisorUI", target: "libraries/visor_ui", library: "InterfaceHelpers", runtime: true,
                   selections: [("libraries/visor_ui/Sources/FolderPicker.swift", ["join"]),
                                ("libraries/visor_ui/Sources/BackupSection.swift", ["megabytes"]),
                                ("libraries/visor_ui/Sources/MigrationSheet.swift", ["size"]),
                                ("libraries/visor_ui/Sources/SubSessionList.swift", ["line"])]),
             .init(module: "VisorUI", target: "libraries/visor_ui", library: "SymbolLayout", runtime: true,
                   captures: [
                       "alignmentPositions": [("version", "Int"), ("size", "Int")],
                       "dark": [("size", "Int"), ("modules", "[Bool]")],
                       "isDark": [("size", "Int"), ("modules", "[Bool]")],
                   ],
                   selections: [("libraries/visor_ui/Sources/QRCode.swift", [
                       "dataLength", "rawDataModules", "multiply", "divisor", "remainder",
                       "finderPenalty", "finderHistory", "alignmentPositions", "dark", "isDark",
                   ])])]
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
            let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)
            #expect(TextHelpers.encode(alphabet: alphabet, Array("foo".utf8)) == "Zm9v")
            #expect(TextHelpers.decode("+/8=") == [251, 255])
            #expect(TextHelpers.decode("-_8") == [251, 255])
            #expect(TextHelpers.decode("?") == nil)
            #expect(TextHelpers.decode("ABCλ") == nil)
            #expect(TextHelpers.decode("A") == nil)
            for n in 0...256 {
                let input = (0..<n).map { UInt8(truncatingIfNeeded: $0 * 19 + n) }
                #expect(TextHelpers.decode(TextHelpers.encode(alphabet: alphabet, input)) == input)
            }
            #expect(TextHelpers.host("/mac", "/guest", forGuest: "/guest/sub") == "/mac/sub")
            #expect(TextHelpers.guest("/mac", "/guest", forHost: "/mac") == "/guest")
            #expect(TextHelpers.host("/mac", "/guest", forGuest: "/guests") == nil)
            #expect(TextHelpers.guest("/mac", "/guest", forHost: "/mac/../sub") == nil)
            #expect(trimmed("////") == "/")
            #expect(trimmed("/folder/😊///") == "/folder/😊")
            #expect(trimmed("") == "")
            #expect(rest(of: "/dir", under: "/dir") == "")
            #expect(rest(of: "/dir/sub/", under: "/dir") == "/sub")
            #expect(rest(of: "/dir/sub/../x", under: "/dir") == nil)
            #expect(rest(of: "/directory", under: "/dir") == nil)
            #expect(rest(of: "/📱/é", under: "/📱") == "/é")
            #expect(TextHelpers.of(version: "0.35", build: "21") == "0.35 (21)")
            #expect(TextHelpers.of(version: "0.35", build: nil) == "0.35")
            #expect(TextHelpers.of(version: "0.35", build: "") == "0.35")
            #expect(TextHelpers.of(version: "0.38.7", build: "1") == "0.38.7")
            #expect(ClientHelpers.key("📱", "test") == "draft.📱.test")
            #expect(ClientHelpers.said("") == nil)
            #expect(ClientHelpers.said("long string from the server") == "long string from the server")
            #expect([-1, 0, 1, 2, 3, 4, 5, Int.max].map { ClientHelpers.retryDelay(afterAttempt: $0) }
                == [2, 2, 2, 4, 8, 16, 30, 30])
            #expect(InterfaceHelpers.join("/", "file") == "/file")
            #expect(InterfaceHelpers.join("remote", "📱") == "remote/📱")
            #expect(InterfaceHelpers.line("\\n\\nHello 📱\\nBye") == "Hello 📱")
            #expect(InterfaceHelpers.line("\\n") == "")
            for (bytes, expected) in [(0, "1 KB"), (1_048_575, "1023 KB"), (1 << 20, "1.0 MB"),
                                      (3 << 19, "1.5 MB"), (1 << 30, "1.0 GB"), (5 << 29, "2.5 GB")] {
                #expect(InterfaceHelpers.size(bytes) == expected)
                #expect(InterfaceHelpers.megabytes(bytes) == expected)
            }
            let name = "compiler on Mac"
            for n in [0, 1, 15, 1024] {
                let body = String(repeating: "Hello λ! ", count: n)
                let sent = outboundText(outboundMarker: "@@to ", separator: " on ", to: name, on: "Mac", body: body)
                let received = inboundText(inboundMarker: "@@from ", separator: " on ", from: name, on: "Mac", body: body)
                #expect(sent == "@@to compiler on Mac on Mac\\n\\n" + body)
                #expect(received == "@@from compiler on Mac on Mac\\n\\n" + body)
            }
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
    var captures: [String]? = nil
    var implementation: String? = nil
}

private struct Overlay {
    let root: URL
    let app: Application
    var changes: [String: String] = [:]
    var records: [Extraction] = []
    var stockQR: [String] = []

    func read(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    // Preserve the body byte for byte. When a read-only method uses
    // stored state, pass those fields explicitly at the host boundary.
    mutating func extract(_ path: String, _ names: [String], for group: Application.Group) throws -> String {
        let input = try read(path)
        let tree = Parser.parse(source: input)
        guard !tree.hasError else { throw ValidationError("SwiftSyntax failed to parse \(path)") }
        let converter = SourceLocationConverter(fileName: path, tree: tree)
        // A stored-field projection preserves Self references inside
        // methods and excludes the unrelated extension on Array.
        let folder = path.hasSuffix("/SharedFolder.swift")
        var nodes = [Syntax(tree)]
        if folder {
            guard let owner = tree.statements.first?.item.as(StructDeclSyntax.self),
                  owner.name.text == "SharedFolder" else { throw ValidationError("missing SharedFolder") }
            nodes = [Syntax(owner)]
        }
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
        var methods: [String] = []
        for fn in matches.values.sorted(by: { $0.position.utf8Offset > $1.position.utf8Offset }) {
            guard let body = fn.body, fn.attributes.isEmpty, fn.signature.effectSpecifiers == nil,
                  fn.genericParameterClause == nil else { throw ValidationError("unsupported declaration \(fn.name.text)") }
            let first = fn.funcKeyword.positionAfterSkippingLeadingTrivia
            let last = body.endPositionBeforeTrailingTrivia
            let fields = group.captures[fn.name.text] ?? []
            var declaration = Array(bytes[first.utf8Offset..<last.utf8Offset])
            let parameters = fn.signature.parameterClause
            if !fields.isEmpty {
                let insertion = parameters.leftParen.endPositionBeforeTrailingTrivia.utf8Offset - first.utf8Offset
                let prefix = fields.map { "\($0.name): \($0.type)" }.joined(separator: ", ")
                    + (parameters.parameters.isEmpty ? "" : ", ")
                declaration.insert(contentsOf: prefix.utf8, at: insertion)
            }
            let text = String(decoding: declaration, as: UTF8.self)
            let instance = folder && ["host", "guest"].contains(fn.name.text)
            if folder {
                methods.append((instance ? "" : "static ") + text)
            } else { lifted.append("public " + text) }
            if group.library == "SymbolLayout" { stockQR.append("static " + text) }
            let args = (fields.map { "\($0.name): self.\($0.name)" } + parameters.parameters.map { p in
                let local = (p.secondName ?? p.firstName).text
                return p.firstName.text == "_" ? local : "\(p.firstName.text): \(local)"
            }).joined(separator: ", ")
            let capture = instance ? "self.host, self.guest, " : ""
            let call = "{ return \(group.library).\(fn.name.text)(\(capture)\(args)) }"
            bytes.replaceSubrange(body.positionAfterSkippingLeadingTrivia.utf8Offset..<last.utf8Offset, with: call.utf8)
            records.append(.init(source: path, module: group.module, library: group.library,
                                 generated: "ftls_extracted/" + filename, function: fn.name.text,
                                 firstLine: converter.location(for: first).line, lastLine: converter.location(for: last).line,
                                 captures: instance ? ["host", "guest"] : (fields.isEmpty ? nil : fields.map(\.name)),
                                 implementation: folder ? "FolderProjection." + fn.name.text : nil))
        }
        changes[path] = "import \(group.library)\n" + String(decoding: bytes, as: UTF8.self)
        if folder {
            lifted.append("""
                struct FolderProjection {
                    var host: String
                    var guest: String
                    \(methods.reversed().joined(separator: "\n"))
                }
                public func host(_ host: String, _ guest: String, forGuest path: String) -> String? {
                    FolderProjection(host: host, guest: guest).host(forGuest: path)
                }
                public func guest(_ host: String, _ guest: String, forHost path: String) -> String? {
                    FolderProjection(host: host, guest: guest).guest(forHost: path)
                }
                public func trimmed(_ path: String) -> String { FolderProjection.trimmed(path) }
                public func rest(of path: String, under folder: String) -> String? {
                    FolderProjection.rest(of: path, under: folder)
                }
                """)
        }
        let generated = lifted.reversed().joined(separator: "\n\n") + "\n"
        guard !SourceCounts(source: generated).syntaxErrors else { throw ValidationError("invalid extraction \(path)") }
        changes[app.prefix + "ftls_extracted/" + filename] = generated
        return filename
    }

    // Preserve the source used to generate the Storybook's code listings.
    // Only the mixed library substitutes a file containing the host witnesses.
    mutating func extractViews(_ filename: String, names: Set<String>) throws {
        let file = "examples/isomer/storybook/stories/" + filename
        let input = "ftls_extracted/" + (filename == "Text.swift" ? "Bodies.swift" : String(filename.dropLast(6)) + "Bodies.swift")
        let original = try read(file)
        let tree = Parser.parse(source: original)
        let locations = SourceLocationConverter(fileName: file, tree: tree)
        let declarations = tree.statements.compactMap { $0.item.as(StructDeclSyntax.self) }
            .filter { names.contains($0.name.text) }
        guard !tree.hasError, declarations.count == names.count, Set(declarations.map { $0.name.text }) == names else {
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
            // Keep the actual property wrappers on the conforming type.
            // FTLS and SwiftSyntax both enumerate these in source order.
            var properties = [String]()
            var bindings = [String]()
            for member in decl.memberBlock.members {
                guard let variable = member.decl.as(VariableDeclSyntax.self),
                      variable.attributes.contains(where: { $0.trimmedDescription == "@State" }) else { continue }
                guard variable.bindings.count == 1,
                      let identifier = variable.bindings.first?.pattern.as(IdentifierPatternSyntax.self)?.identifier else {
                    throw ValidationError("invalid State declaration in \(name)")
                }
                properties.append(variable.trimmedDescription)
                bindings.append("$" + identifier.text)
            }
            let arguments = bindings.isEmpty ? "" : ", bindings: [" + bindings.joined(separator: ", ") + "]"
            let witness = "var body: some View { renderFTLSBody(ftlsBody\(name)\(arguments)) }"
            let members = (properties + [witness]).joined(separator: "\n    ")
            let wrapper = "struct \(name): View {\n    \(members)\n}"
            bytes.replaceSubrange(range, with: wrapper.utf8)
            records.append(.init(source: file, module: "Storybook", library: "StoryBodies",
                                 generated: input, function: name + ".body",
                                 firstLine: locations.location(for: first).line, lastLine: locations.location(for: last).line,
                                 captures: bindings.isEmpty ? nil : bindings, implementation: "ftlsBody" + name))
        }
        changes[app.prefix + input] = "import SwiftUI\n\n" +
            selected.reversed().joined(separator: "\n\n") + "\n"
        let host = "import StoryBodies\nimport FTLSViewRuntime\n" + String(decoding: bytes, as: UTF8.self)
        changes[app.prefix + "ftls_extracted/" + filename] = host
    }

    mutating func views(_ build: inout String, controls: Bool) throws {
        let package = "examples/isomer/storybook/"
        try extractViews("Text.swift", names: [
            "TextStylesStory", "TextWeightsStory", "TextTrackingStory", "TextMarkdownStory",
            "TextDecorationStory", "TextLinesStory", "TextCustomFontStory", "TextFitStory", "LabelStory",
        ])
        try extractViews("Layout.swift", names: ["FramesStory", "LayoutPriorityStory", "StacksStory", "GridStory"])
        try extractViews("Shapes.swift", names: ["BasicShapesStory"])
        var files = ["Text.swift", "Layout.swift", "Shapes.swift"]
        var bodies = ["Bodies.swift", "LayoutBodies.swift", "ShapesBodies.swift"]
        if controls {
            try extractViews("Controls.swift", names: ["ToggleStory"])
            files.append("Controls.swift")
            bodies.append("ControlsBodies.swift")
        }
        let originals = files.map { "stories/" + $0 }
        let hosts = files.map { "//ftls_extracted:" + $0 }
        let originalBuild = changes[package + "BUILD.bazel"]!
        let sources = "    name = \"storybook\",\n    srcs = _CATALOG,"
        let deps = "        \"//ftls_extracted:HighlightPredicates\","
        guard originalBuild.contains(sources), originalBuild.contains(deps) else {
            throw ValidationError("missing Storybook library anchors")
        }
        let mixed = """
                name = "storybook",
                srcs = [src for src in _CATALOG if src not in \(originals)] + select({
                    "@ftls//Toolchain:use_ftls": \(hosts),
                    "//conditions:default": \(originals),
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

            exports_files(\(files))

            ftls_view_bodies(
                name = "StoryBodies",
                module_name = "StoryBodies",
                srcs = \(bodies),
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

    // The original Swift toolchain owns metadata, conformances and enum
    // representation. The bridge maps self to a tag without allocating
    // allCases or depending on its order or presence.
    mutating func enumSource(_ path: String, typeName: String, module: String, library: String,
                             selecting getters: Set<String>?) throws -> String {
        let original = try read(path)
        let tree = Parser.parse(source: original)
        let candidates: [EnumDeclSyntax]
        let owner: String
        if let parent = tree.statements.first?.item.as(StructDeclSyntax.self) {
            candidates = parent.memberBlock.members.compactMap { $0.decl.as(EnumDeclSyntax.self) }
            owner = parent.name.text + "."
        } else {
            candidates = tree.statements.compactMap { $0.item.as(EnumDeclSyntax.self) }
            owner = ""
        }
        let matches = candidates.filter { $0.name.text == typeName }
        guard !tree.hasError, matches.count == 1, let type = matches.first else {
            throw ValidationError("expected a single \(typeName) in \(path)")
        }
        let locations = SourceLocationConverter(fileName: path, tree: tree)
        var host = Array(original.utf8)
        var input = path
        if !owner.isEmpty {
            let range = type.positionAfterSkippingLeadingTrivia.utf8Offset..<type.endPositionBeforeTrailingTrivia.utf8Offset
            input = "ftls_extracted/" + typeName + ".swift"
            changes[input] = String(decoding: host[range], as: UTF8.self) + "\n"
        }
        let cases = type.memberBlock.members.compactMap { $0.decl.as(EnumCaseDeclSyntax.self) }
            .flatMap { $0.elements.map { $0.name.text } }
        let arms = cases.enumerated().map { "case .\($0.element): \($0.offset)" }.joined(separator: " ")
        // When the host owns additional conformances or initializers,
        // keep those members in the original file. The projected enum
        // needs all cases in source order, even ones absent from allCases.
        var selected = Set<String>()
        var projected: [String] = []
        if let getters {
            guard owner.isEmpty, !getters.isEmpty,
                  type.inheritanceClause?.inheritedTypes.first?.type.trimmedDescription == "String" else {
                throw ValidationError("expected a top-level String enum for projection")
            }
            input = "ftls_extracted/" + typeName + "Projection.swift"
        }
        var lifted = 0
        for item in type.memberBlock.members.reversed() {
            if let getters {
                if item.decl.is(EnumCaseDeclSyntax.self) {
                    projected.append(item.decl.trimmedDescription)
                    continue
                }
                guard let property = item.decl.as(VariableDeclSyntax.self),
                      let binding = property.bindings.first,
                      getters.contains(binding.pattern.trimmedDescription) else { continue }
                guard !property.modifiers.contains(where: { $0.name.text == "static" }),
                      selected.insert(binding.pattern.trimmedDescription).inserted else {
                    throw ValidationError("expected a unique instance property")
                }
                projected.append(item.decl.trimmedDescription)
            }
            let name: String, body: Syntax, args: [String]
            if let fn = item.decl.as(FunctionDeclSyntax.self), let implementation = fn.body,
               fn.modifiers.contains(where: { $0.name.text == "public" }) {
                name = fn.name.text
                body = Syntax(implementation)
                args = fn.signature.parameterClause.parameters.map {
                    let local = ($0.secondName ?? $0.firstName).text
                    return $0.firstName.text == "_" ? local : "\($0.firstName.text): \(local)"
                }
            } else if let property = item.decl.as(VariableDeclSyntax.self),
                      property.modifiers.contains(where: { $0.name.text == "public" }),
                      property.bindings.count == 1, let first = property.bindings.first,
                      let implementation = first.accessorBlock {
                name = first.pattern.trimmedDescription
                body = Syntax(implementation)
                args = []
            } else if item.decl.is(EnumCaseDeclSyntax.self) { continue }
            else { throw ValidationError("unrecognized \(typeName) member") }
            let params = (["tag"] + args).joined(separator: ", ")
            let call = """
                {
                    let tag: Int32 = switch self { \(arms) }
                    return \(library).ftls_\(typeName)_\(name)(\(params))
                }
                """
            host.replaceSubrange(body.positionAfterSkippingLeadingTrivia.utf8Offset..<body.endPositionBeforeTrailingTrivia.utf8Offset,
                                 with: call.utf8)
            records.append(.init(source: path, module: module, library: library, generated: input,
                                 function: owner + typeName + "." + name,
                                 firstLine: locations.location(for: item.positionAfterSkippingLeadingTrivia).line,
                                 lastLine: locations.location(for: item.endPositionBeforeTrailingTrivia).line,
                                 implementation: typeName + "." + name))
            lifted += 1
        }
        guard lifted > 0, !cases.isEmpty else { throw ValidationError("empty enum selection for \(typeName)") }
        if let getters {
            guard getters == selected else { throw ValidationError("missing projected getter") }
            changes[input] = "public enum " + typeName + ": String {\n" +
                projected.reversed().joined(separator: "\n") + "\n}\n"
        }
        let filename = URL(fileURLWithPath: path).lastPathComponent
        let wrapper = "import \(library)\n" + String(decoding: host, as: UTF8.self)
        guard !SourceCounts(source: wrapper).syntaxErrors else { throw ValidationError("invalid \(filename) wrapper") }
        changes["ftls_extracted/" + filename] = wrapper
        return input
    }

    mutating func enums(_ build: inout String, package: String, module: String, library: String,
                        types: [(file: String, type: String)], getters: [String: Set<String>] = [:]) throws {
        let files = types.map { $0.file + ".swift" }
        let original = files.map { "Sources/" + $0 }
        let wrappers = files.map { "//ftls_extracted:" + $0 }
        var exported: [String] = []
        var inputs: [String] = []
        for (i, item) in types.enumerated() {
            let path = package + "/" + original[i]
            let source = try enumSource(path, typeName: item.type, module: module, library: library,
                                        selecting: getters[item.type])
            if source == path {
                exported.append(original[i])
                inputs.append("//" + package + ":" + original[i])
            } else { inputs.append(URL(fileURLWithPath: source).lastPathComponent) }
        }
        let buildPath = package + "/BUILD.bazel"
        let previous = try changes[buildPath] ?? read(buildPath)
        let input = "    srcs = glob([\"Sources/*.swift\"]),"
        let deps = "    deps = ["
        guard previous.components(separatedBy: input).count == 2, previous.components(separatedBy: deps).count == 2 else {
            throw ValidationError("missing or ambiguous \(module) source or dependency list")
        }
        let sources = """
                srcs = glob(["Sources/*.swift"], exclude = \(original)) + select({
                    "@ftls//Toolchain:use_ftls": \(wrappers),
                    "//conditions:default": \(original),
                }),
            """
        let dependencies = """
                deps = select({
                    "@ftls//Toolchain:use_ftls": ["//ftls_extracted:\(library)"],
                    "//conditions:default": [],
                }) + [
            """
        changes[buildPath] = previous.replacingOccurrences(of: input, with: sources)
            .replacingOccurrences(of: deps, with: dependencies) + "\nexports_files(\(exported))\n"
        build += """

            exports_files(\(files))

            ftls_enum_bodies(
                name = "\(library)",
                module_name = "\(library)",
                srcs = \(inputs),
                tags = ["manual"],
            )

            """
    }

    mutating func paths(_ build: inout String) throws {
        build = build.replacingOccurrences(of: "\"ftls_swift_library\")", with: "\"ftls_swift_library\", \"ftls_enum_bodies\")")
        try enums(&build, package: "libraries/visor_protocol", module: "VisorProtocol", library: "PathBodies",
                  types: [("ConnectionPath", "ConnectionPath"), ("ContainerState", "ContainerState"),
                          ("SuperCompactStatus", "Phase"), ("AgentKind", "AgentKind"), ("PushKind", "PushKind")],
                  getters: ["AgentKind": ["title", "startable", "tool"], "PushKind": ["title"]])
        try enums(&build, package: "libraries/visor_client", module: "VisorClient", library: "AppearanceBodies",
                  types: [("VisorAppearance", "VisorAppearance")])
    }

    /// Keep the measured, older extraction overlays independent of this build.
    /// Only Bazel configuration changes. No source is copied or rewritten.
    mutating func wholeProtocol(ftls: String, swiftVersion: String = "6") throws {
        let path = "libraries/visor_protocol/BUILD.bazel"
        let original = try read(path)
        let inputs = #"srcs = glob(["Sources/*.swift"])"#
        guard original.components(separatedBy: inputs).count == 2,
              original.contains(#"module_name = "VisorProtocol""#),
              original.contains("copts = STRICT_SWIFT,") else {
            throw ValidationError("unexpected VisorProtocol build rule")
        }
        changes[path] = """
            load("@ftls//Toolchain:defs.bzl", "ftls_native_library")

            package(default_visibility = ["//visibility:public"])

            ftls_native_library(
                name = "visor_protocol",
                \(inputs),
                module_name = "VisorProtocol",
                swift_version = "\(swiftVersion)",
                runtime = True,
            )
            """ + "\n"
        changes["MODULE.bazel"] = try read("MODULE.bazel") + """

            single_version_override(module_name = "rules_swift", version = "4.4.0.isomer.5")
            bazel_dep(name = "ftls", version = "0.0.0")
            local_path_override(module_name = "ftls", path = \(String(reflecting: ftls)))

            """
    }

    mutating func mixedUI(includeGeometry: Bool) throws {
        let path = "libraries/visor_ui/BUILD.bazel"
        let original = try read(path)
        guard original.contains(#"module_name = "VisorUI""#),
              let deps = original.range(of: "    deps = ["),
              original.hasSuffix("    }),\n)\n") else {
            throw ValidationError("unexpected VisorUI build rule")
        }
        var values = ["SessionSelection", "String+Trimmed"]
        if includeGeometry { values += ["OutlineMetrics", "SubSessionRoute", "TrailingPane"] }
        let paths = values.sorted().map { "\"Sources/\($0).swift\"" }.joined(separator: ", ")
        changes[path] = """
            load("@ftls//Toolchain:defs.bzl", "ftls_mixed_library")

            package(default_visibility = ["//visibility:public"])

            VALUES = [\(paths)]

            ftls_mixed_library(
                name = "visor_ui",
                module_name = "VisorUI",
                swift_version = "5",
                ftls_srcs = VALUES,
                stock_srcs = glob(["Sources/*.swift"], exclude = VALUES),
                imports = [
                    "//libraries/visor_client:visor_client_metadata",
                    "//libraries/visor_protocol:visor_protocol_metadata",
                ],
                mixed_imports = ["AgentUI", "NavigationUI", "SwiftUI"],
            """ + "\n" + original[deps.lowerBound...]
    }

    mutating func mixedCache(extended: Bool) throws {
        let path = "libraries/message_cache/BUILD.bazel"
        let original = try read(path)
        guard original.contains(#"module_name = "MessageCache""#),
              let deps = original.range(of: "    deps = ["),
              original.hasSuffix("    ],\n)\n") else {
            throw ValidationError("unexpected MessageCache build rule")
        }
        var values = ["SourceNode", "SourceState", "SyncState"]
        if extended { values += ["MessageHit", "PlacedMessage"] }
        let paths = values.sorted().map { "\"Sources/\($0).swift\"," }.joined(separator: "\n    ")
        changes[path] = """
            load("@ftls//Toolchain:defs.bzl", "ftls_mixed_library")

            package(default_visibility = ["//visibility:public"])

            VALUES = [
                \(paths)
            ]

            ftls_mixed_library(
                name = "message_cache",
                module_name = "MessageCache",
                swift_version = "5",
                ftls_srcs = VALUES,
                stock_srcs = glob(["Sources/*.swift"], exclude = VALUES),
                imports = ["//libraries/visor_protocol:visor_protocol_metadata"],
            """ + "\n" + original[deps.lowerBound...]
    }

    mutating func mixedClient(currentClient: Bool = false) throws {
        let path = "libraries/visor_client/BUILD.bazel"
        let original = try read(path)
        guard original.contains(#"module_name = "VisorClient""#),
              let deps = original.range(of: "    deps = ["),
              original.hasSuffix("    ],\n)\n") else {
            throw ValidationError("unexpected VisorClient build rule")
        }
        var values = ["DictatedText", "SearchHit", "ServerIdentity", "StartChoice", "VisorAppearance"]
        if currentClient {
            values += ["SessionStarting", "FolderListing", "AgentServerError", "String+LeftPadded",
                       "ThreadChange", "TranscriptEntry+ToolCall"]
        }
        let imports = currentClient
            ? #"    mixed_imports = ["SwiftUI", "MessageCache", "VisorServices"],"# + "\n"
                + #"    imports = ["//libraries/visor_protocol:visor_protocol_metadata"],"# + "\n"
            : ""
        let paths = values.sorted().map { "\"Sources/\($0).swift\"," }.joined(separator: "\n    ")
        changes[path] = """
            load("@ftls//Toolchain:defs.bzl", "ftls_mixed_library")

            package(default_visibility = ["//visibility:public"])

            VALUES = [
                \(paths)
            ]

            ftls_mixed_library(
                name = "visor_client",
                module_name = "VisorClient",
                swift_version = "5",
                ftls_srcs = VALUES,
                stock_srcs = glob(["Sources/*.swift"], exclude = VALUES),
            """ + "\n" + imports + original[deps.lowerBound...]
    }

    // The pinned Linux target has no platform service implementations.
    // Keep its source filegroup for the separate portable host targets.
    mutating func wholeServices() throws {
        let path = "libraries/visor_services/BUILD.bazel"
        let original = try read(path)
        guard original.contains(#"module_name = "VisorServices""#),
              original.contains(#"srcs = glob(["Sources/*.swift"]) + select({"#),
              let native = original.range(of: "# The portable implementations as sources"),
              original[native.lowerBound...].contains(#"name = "native_srcs""#) else {
            throw ValidationError("unexpected VisorServices build rule")
        }
        changes[path] = """
            load("@ftls//Toolchain:defs.bzl", "ftls_native_library")

            package(default_visibility = ["//visibility:public"])

            ftls_native_library(
                name = "visor_services",
                srcs = glob(["Sources/*.swift"]),
                module_name = "VisorServices",
                swift_version = "5",
                runtime = True,
            )
            """ + "\n\n" + original[native.lowerBound...]
    }

    mutating func wholePasteboard() throws {
        let path = "libraries/visor_pasteboard_isomer/BUILD.bazel"
        let original = try read(path)
        guard original.contains(#"name = "isomer_pasteboard""#),
              original.contains(#"module_name = "VisorPasteboard""#),
              original.contains(#"srcs = glob(["*.swift"])"#),
              original.contains(#""@isomer//:isomer""#),
              let seam = original.range(of: "# The seam's library:"),
              original[seam.lowerBound...].contains(#""@platforms//os:linux": ":isomer_pasteboard""#) else {
            throw ValidationError("unexpected VisorPasteboard build rule")
        }
        changes[path] = """
            load("@ftls//Toolchain:defs.bzl", "ftls_native_library")

            package(default_visibility = ["//visibility:public"])

            ftls_native_library(
                name = "isomer_pasteboard",
                srcs = glob(["*.swift"]),
                module_name = "VisorPasteboard",
                swift_version = "5",
                runtime = True,
                source_deps = ["@isomer//:isomer"],
                follow_reexport = True,
            )
            """ + "\n\n" + original[seam.lowerBound...]
    }

    mutating func mixedServices() throws {
        let path = "libraries/visor_services/BUILD.bazel"
        let original = try read(path)
        guard original.contains(#"module_name = "VisorServices""#),
              let native = original.range(of: "# The portable implementations as sources"),
              original[native.lowerBound...].contains(#"name = "native_srcs""#) else {
            throw ValidationError("unexpected VisorServices build rule")
        }
        changes[path] = """
            load("@ftls//Toolchain:defs.bzl", "ftls_mixed_library")

            package(default_visibility = ["//visibility:public"])

            VALUES = [
                "Sources/NotificationTarget.swift",
                "Sources/VisorDictationDownload.swift",
                "Sources/VisorDictationReadiness.swift",
                "Sources/VisorDictationRefused.swift",
                "Sources/VisorDictationResult.swift",
                "Sources/VisorDictationService.swift",
                "Sources/VisorLaunchSettings.swift",
                "Sources/VisorMicrophone.swift",
                "Sources/VisorNetworkService.swift",
                "Sources/VisorNotificationHandler.swift",
                "Sources/VisorNotificationID.swift",
                "Sources/VisorNotificationService.swift",
                "Sources/VisorHTTPService.swift",
                "Sources/VisorSSHHop.swift",
                "Sources/VisorSSHService.swift",
                "Sources/VisorSettingsService.swift",
                "Sources/VisorSocketService.swift",
                "Sources/VisorTextCleanup.swift",
                "Sources/VisorWidgetService.swift",
            ]

            ftls_mixed_library(
                name = "visor_services",
                ftls_srcs = VALUES,
                stock_srcs = glob(["Sources/*.swift"], exclude = VALUES),
                module_name = "VisorServices",
                swift_version = "5",
            )
            """ + "\n\n" + original[native.lowerBound...]
    }

    mutating func prepare(ftls: String, includeViews: Bool, includeControls: Bool, includePaths: Bool) throws {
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
        var modifiedModules = Set<String>()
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
                    runtime = \(group.runtime ? "True" : "False"),
                )

                """
            guard modifiedModules.insert(group.module).inserted else { continue }
            let labels = app.groups.filter { $0.module == group.module }.map { "//ftls_extracted:" + $0.library }
            let path = app.prefix + group.target + "/BUILD.bazel"
            let original = try read(path)
            let anchor = "    module_name = \"\(group.module)\",\n"
            let needle = anchor + (group.module == "VisorProtocol" ? "" : "    deps = [\n")
            let additions = labels.map { "        \"\($0)\",\n" }.joined()
            let replacement = anchor + "    deps = [\n" + additions + (group.module == "VisorProtocol" ? "    ],\n" : "")
            guard original.components(separatedBy: needle).count == 2 else {
                throw ValidationError("cannot uniquely find \(group.module) in \(path)")
            }
            changes[path] = original.replacingOccurrences(of: needle, with: replacement)
        }
        if includeViews { try views(&build, controls: includeControls) }
        if includePaths { try paths(&build) }
        let libraries = app.groups.map(\.library)
        var deps = libraries.map { ":" + $0 }
        if includePaths { deps += ["//libraries/visor_protocol", "//libraries/visor_client"] }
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
        if app == .visor {
            // Compile the original bodies a second time only in the test
            // binary. Keep its Swift symbols outside the application.
            changes[temporary + "Tests.swift"]! += """

                private enum StockQR {
                \(stockQR.reversed().joined(separator: "\n"))
                }

                @Test func qrArithmetic() {
                    for a in UInt8.min...UInt8.max {
                        for b in UInt8.min...UInt8.max {
                            if multiply(a, b) != StockQR.multiply(a, b) {
                                Issue.record("multiply mismatch at \\(a), \\(b)")
                                return
                            }
                        }
                    }
                    for degree in 1...30 {
                        #expect(divisor(degree: degree) == StockQR.divisor(degree: degree))
                        for length in [0, 1, 17, 127, 255] {
                            let bytes = (0..<length).map { UInt8(truncatingIfNeeded: $0 * 57 + degree) }
                            let output = remainder(bytes, degree: degree)
                            #expect(output == StockQR.remainder(bytes, degree: degree))
                        }
                    }
                    for version in 1...40 {
                        let size = version * 4 + 17
                        let positions = alignmentPositions(version: version, size: size)
                        #expect(positions == StockQR.alignmentPositions(version: version, size: size))
                        let grid = (0..<(size * size)).map { ($0 * 19) % 11 < 5 }
                        for i in grid.indices {
                            let x = i % size, y = i / size
                            if isDark(size: size, modules: grid, x: x, y: y) != grid[i]
                                || dark(size: size, modules: grid, x, y) != grid[i] {
                                Issue.record("QR grid lookup mismatch")
                                return
                            }
                        }
                    }
                    for left in 0...10 {
                        for right in 0...10 {
                            for n in 0...9 {
                                let h = [left, 2, 2, n, 2, 2, right]
                                #expect(finderPenalty(h) == StockQR.finderPenalty(h))
                                #expect(finderHistory(h, n) == StockQR.finderHistory(h, n))
                            }
                        }
                    }
                }

                """
        }
        if includePaths {
            changes[temporary + "Tests.swift"]! += """

                import VisorProtocol
                import VisorClient
                @Test func checkPaths() {
                    let kinds: [AgentKind] = [.claude, .codex, .unavailable]
                    #expect(kinds.map { $0.title } == ["Claude Code", "Codex", "Agent no longer available"])
                    #expect(kinds.map { $0.tool } == ["claude", "codex", "unavailable"])
                    #expect(kinds.filter { $0.startable } == AgentKind.allCases)
                    #expect(PushKind.allCases.map { $0.title } == [
                        "Completed a turn", "Goal achieved", "Stopped with an error",
                        "Blocked on permissions", "Has a question", "Custom",
                    ])
                    #expect(ConnectionPath.allCases.map { $0.title } == ["HTTP", "HTTPS", "SSH"])
                    #expect(ContainerState.allCases.map { $0.label } == ["Off", "Starting", "Running", "No egress", "Stopped"])
                    #expect(ContainerState.noEgress.rawValue == "no-egress")
                    #expect(VisorAppearance.allCases.map { $0.title } == ["System", "Light", "Dark"])
                    let phases: [SuperCompactStatus.Phase] = [.prefilter, .map, .merge, .final, .done, .failed, .cancelled]
                    #expect(phases.filter { $0.ended } == [.done, .failed, .cancelled])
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
    @Flag(help: "Compile VisorUI helpers and supported layout constants alongside --mixed-cache.") var mixedUI = false
    @Flag(help: "Compile the pinned MessageCache subset alongside --mixed-client.") var mixedCache = false
    @Flag(help: "Compile the pinned VisorClient subset with FTLS alongside --whole-services or --mixed-services.") var mixedClient = false
    @Flag(help: "Compile the complete pinned Linux VisorServices target with FTLS.") var wholeServices = false
    @Flag(help: "Build the Isomer pasteboard against its configured stock re-export.") var wholePasteboard = false
    @Flag(help: "Compile fifteen VisorServices implementations and four protocol-only files alongside --whole-protocol.") var mixedServices = false
    @Flag(help: "Replace the full VisorProtocol Bazel rule. No extractions or stock fallback.") var wholeProtocol = false
    @Flag(help: "Also compile Visor path, status and appearance enum members.") var paths = false
    @Flag(help: "Also compile selected stateless Storybook views from Text, Layout and Shapes.") var views = false
    @Flag(help: "With --views, also project Storybook ToggleStory's Bool bindings.") var controls = false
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
        guard !wholeProtocol || (application == .visor && !views && !paths && !controls) else {
            throw ValidationError("--whole-protocol requires visor without extraction options")
        }
        guard !wholePasteboard || wholeServices else {
            throw ValidationError("--whole-pasteboard requires --whole-services")
        }
        guard !wholeServices || (wholeProtocol && !mixedServices) else {
            throw ValidationError("--whole-services requires --whole-protocol and excludes --mixed-services")
        }
        guard !mixedServices || wholeProtocol else {
            throw ValidationError("--mixed-services requires --whole-protocol")
        }
        guard !mixedUI || mixedCache else {
            throw ValidationError("--mixed-ui requires --mixed-cache")
        }
        guard !mixedCache || mixedClient else {
            throw ValidationError("--mixed-cache requires --mixed-client")
        }
        guard !mixedClient || mixedServices || wholeServices else {
            throw ValidationError("--mixed-client requires --mixed-services or --whole-services")
        }
        let revision = try git("rev-parse", "HEAD")
        let previous = mixedClient ? "77c7f89ea209a24296f7d2c0de771d211fdb4ba3" : "e9b66cf2ae4278640605328dca39d8d7459c1d3e"
        let current = "9087f9d6393a58445e96975a73317c3e080135f8"
        let boxes = "a382febf8c9dd18020d855c6acbb7d0dacce948a"
        let supported = wholeServices ? [boxes] : wholeProtocol ? [previous, current, boxes] : [application.revision]
        guard supported.contains(revision),
              try git("status", "--porcelain").isEmpty,
              FileManager.default.fileExists(atPath: compiler.appendingPathComponent("Toolchain/defs.bzl").path) else {
            throw ValidationError("expected clean revision \(supported.joined(separator: " or ")) and FTLS with Toolchain/defs.bzl")
        }
        var overlay = Overlay(root: root, app: application)
        guard !views || application == .storybook else { throw ValidationError("--views requires storybook") }
        guard !controls || views else { throw ValidationError("--controls requires --views") }
        guard !paths || application == .visor else { throw ValidationError("--paths requires visor") }
        if wholeProtocol {
            func verifyInputs(_ folder: String, count: Int) throws {
                let tracked = try git("ls-tree", "--name-only", "HEAD:" + folder)
                    .split(separator: "\n").map(String.init).filter { $0.hasSuffix(".swift") }.sorted()
                let disk = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)
                    .filter { $0.hasSuffix(".swift") }.sorted()
                guard disk == tracked, tracked.count == count else {
                    throw ValidationError("expected exactly the \(count) original Swift files under \(folder)")
                }
                print("\(folder) input tree \(try git("rev-parse", "HEAD:" + folder)), \(count) Swift files")
            }
            let protocolCount = revision == boxes ? 135 : revision == current ? 126 : 123
            try verifyInputs("libraries/visor_protocol/Sources", count: protocolCount)
            try overlay.wholeProtocol(ftls: compiler.path, swiftVersion: revision == boxes ? "5" : "6")
            if wholeServices {
                try verifyInputs("libraries/visor_services/Sources", count: 20)
                try overlay.wholeServices()
                print("VisorServices uses FTLS for all 20 Swift files. Stock Swift imports the generated interface.")
            } else if mixedServices {
                try verifyInputs("libraries/visor_services/Sources", count: 20)
                try overlay.mixedServices()
                print("VisorServices uses FTLS for fifteen implementations (including one synthesized) and four protocol-only files, with 1 stock primary file.")
            }
            if wholePasteboard {
                try verifyInputs("libraries/visor_pasteboard_isomer", count: 1)
                try overlay.wholePasteboard()
                print("VisorPasteboard uses FTLS with the configured Isomer facade and its stock dependency.")
            }
            if mixedUI {
                try verifyInputs("libraries/visor_ui/Sources", count: 103)
                let uiCount = revision == boxes ? 5 : 2
                try overlay.mixedUI(includeGeometry: revision == boxes)
                print("VisorUI implementations split between FTLS (\(uiCount)) and official Swift (\(103 - uiCount)).")
            }
            if mixedCache {
                try verifyInputs("libraries/message_cache/Sources", count: 10)
                let cacheCount = revision == boxes ? 5 : 3
                try overlay.mixedCache(extended: revision == boxes)
                print("MessageCache implementations split between FTLS (\(cacheCount)) and official Swift (\(10 - cacheCount)).")
            }
            if mixedClient {
                try verifyInputs("libraries/visor_client/Sources", count: 69)
                let clientCount = revision == boxes ? 11 : 5
                try overlay.mixedClient(currentClient: revision == boxes)
                print("VisorClient implementations split between FTLS (\(clientCount)) and official Swift (\(69 - clientCount)).")
            }
        } else {
            try overlay.prepare(ftls: compiler.path, includeViews: views, includeControls: controls, includePaths: paths)
        }
        for path in overlay.changes.keys.sorted() {
            print(path)
            if apply {
                let url = root.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try overlay.changes[path]!.write(to: url, atomically: true, encoding: .utf8)
            }
        }
        let scope = wholeProtocol ? "Whole VisorProtocol." : "\(overlay.records.count) original declarations."
        print("\(scope) \(apply ? "Applied." : "Dry run.")")
    }
}

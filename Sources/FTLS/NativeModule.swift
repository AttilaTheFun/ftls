import FTLSCore

/// A whole-module ARM64 compilation. Dependency interfaces are immutable
/// for the session lifetime. Changing one requires a new session.
public struct NativeModule: Sendable {
    public let name: String
    public let dependencies: [ModuleInterface]
    public let runtime: Bool
    public let enumBodies: Bool
    public let swiftVersion: Int
    public let stockGraph: StockModuleGraph?

    public init(_ name: String, dependencies: [ModuleInterface] = [], runtime: Bool = false,
                enumBodies: Bool = false, swiftVersion: Int = 6, stockGraph: StockModuleGraph? = nil) {
        self.stockGraph = stockGraph
        self.swiftVersion = swiftVersion
        self.enumBodies = enumBodies
        self.runtime = runtime
        self.name = name
        self.dependencies = dependencies
    }
}

/// A projection of configured Swift actions. Module edges use the producing
/// artifact, never a spelling supplied as an alias for another module.
public struct StockModuleGraph: Sendable {
    public struct Action: Sendable, Codable, Equatable {
        let name, output, configuration, target: String
        let swiftVersion: Int
        let sources, moduleInputs: [String]

        @_spi(Driver) public var module: String { name }
        @_spi(Driver) public var inputs: [String] { sources }
        @_spi(Driver) public var artifact: String { output }

        public init(name: String, output: String, configuration: String, target: String, swiftVersion: Int,
                    sources: [String], moduleInputs: [String]) {
            self.name = name
            self.output = output
            self.configuration = configuration
            self.target = target
            self.swiftVersion = swiftVersion
            self.sources = sources
            self.moduleInputs = moduleInputs
        }
    }

    let consumer: Action
    let producers: [Action]
    let files: [SourceFile]

    public init(consumer: Action, producers: [Action], files: [SourceFile]) {
        self.consumer = consumer
        self.producers = producers
        self.files = files
    }

    func validate(_ module: NativeModule, trees: [FileTree], target: Target) throws {
        let actions = producers + [consumer]
        let paths = actions.flatMap(\.sources)
        func validPath(_ path: String, suffix: String) -> Bool {
            path.hasSuffix(suffix) && !path.contains("//") && !path.utf8.contains(0) &&
                !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        }
        func validInput(_ path: String) -> Bool {
            guard validPath(path, suffix: ".swiftmodule"), let filename = path.split(separator: "/").last else {
                return false
            }
            if let producer = actions.first(where: { $0.name + ".swiftmodule" == filename }) {
                return producer.output == path
            }
            return true
        }
        guard target == .arm64(.linux), module.runtime, !module.enumBodies,
              trees.contains(where: { !$0.textForwards.isEmpty }),
              paths.allSatisfy({ validPath($0, suffix: ".swift") }),
              consumer.name == module.name, consumer.swiftVersion == module.swiftVersion,
              consumer.target == "aarch64-unknown-linux-gnu", !consumer.configuration.isEmpty,
              Set(consumer.sources) == Set(trees.map { $0.file.name }),
              !producers.isEmpty, Set(actions.map(\.name)).count == actions.count,
              Set(actions.map(\.output)).count == actions.count,
              actions.allSatisfy({ action in
                  let inputs = action.moduleInputs.map { $0.split(separator: "/").last }
                  return action.configuration == consumer.configuration && action.target == consumer.target &&
                      (validPath(action.output, suffix: ".swiftmodule") ||
                       (action == consumer && validPath(action.output, suffix: ".ftlsmodule"))) &&
                      Set(inputs).count == inputs.count &&
                      action.moduleInputs.allSatisfy(validInput) &&
                      [5, 6].contains(action.swiftVersion) && isIdentifier(action.name) &&
                      action.output.split(separator: "/").last.map(String.init) ==
                        action.name + (action.output.hasSuffix(".ftlsmodule") ? ".ftlsmodule" : ".swiftmodule") &&
                      !action.sources.isEmpty && !action.moduleInputs.contains(action.output) &&
                      !module.dependencies.contains(where: { $0.name == action.name })
              }),
              paths.count == files.count, Set(paths).count == paths.count, Set(files.map(\.name)) == Set(paths),
              trees.allSatisfy({ tree in files.contains {
                  $0.name.utf8.elementsEqual(tree.file.name.utf8) && $0.source.utf8.elementsEqual(tree.file.source.utf8)
              } }) else {
            throw SourceFile(name: module.name, source: "").error(0, "incompatible or incomplete stock module graph")
        }
        var pending = Set(actions.map(\.output))
        while !pending.isEmpty {
            let ready = actions.filter { pending.contains($0.output) && pending.isDisjoint(with: $0.moduleInputs) }
            guard !ready.isEmpty else {
                throw SourceFile(name: module.name, source: "").error(0, "cyclic stock module graph")
            }
            pending.subtract(ready.map(\.output))
        }
    }

    /// Search a direct import or a one-file re-export. Unrelated files in
    /// a producer can also extend or shadow the owner. Refuse a second
    /// occurrence instead of binding to the first matching declaration.
    func origin(importing name: String, property: FileTree.TextForward, file: SourceFile) throws -> String? {
        func edge(_ parent: Action, _ child: String) throws -> Action {
            guard let action = producers.first(where: { $0.name == child }),
                  parent.moduleInputs.contains(action.output) else {
                throw file.error(property.offset, "missing stock producer for '\(child)'")
            }
            return action
        }
        var action = try edge(consumer, name)
        if action.sources.count == 1, let facade = files.first(where: { $0.name == action.sources.first }),
           let exported = try StockDeclaration.reexport(facade) {
            action = try edge(action, exported)
        }
        let candidates = try files.filter { source in
            guard action.sources.contains(source.name) else { return false }
            return try StockDeclaration.mentions(property.sourceOwner, in: source)
        }
        if candidates.isEmpty { return nil }
        guard candidates.count == 1, let source = candidates.first else {
            throw file.error(property.offset, "ambiguous stock owner '\(property.sourceOwner)'")
        }
        try StockDeclaration.isolatedText(source, owner: property.sourceOwner, name: property.sourceName)
        return action.name
    }
}

/// A MainActor function whose body assigns its arguments to static
/// properties, in order. The namespace supplies the concrete field types.
struct ActorInstaller: Codable, Equatable, Sendable {
    struct Input: Codable, Equatable, Sendable {
        let label: String
        let property: String
        let inject: Bool   // nonoptional existential assigned to Optional
        let defaulted: Bool
    }
    let name: String
    let owner: String
    let inputs: [Input]

    func fields(in item: ActorNamespace) -> [ActorNamespace.Property]? {
        guard owner == item.name, !inputs.isEmpty,
              Set(inputs.map(\.property)).count == inputs.count else { return nil }
        var fields: [ActorNamespace.Property] = []
        for input in inputs {
            guard let field = item.properties.first(where: { $0.name == input.property }) else { return nil }
            switch field.kind {
            case .existential: if input.inject && input.defaulted { return nil }
            case .string: if input.inject { return nil }
            case .boolean, .callback: return nil
            }
            fields.append(field)
        }
        return fields
    }
}

/// A versioned description of callable native symbols, not a serialized
/// swiftmodule. Namespace methods keep their owning type in the interface.
public struct ModuleInterface: Sendable, Codable, Equatable {
    public struct Export: Sendable, Codable, Equatable {
        public let name: String
        public let labels: [String]
        public let parameters: [String]
        public let result: String
        public let symbol: String
        public let enumOwner: String?
        var isolatedText: Bool?
        var storedText: Bool?
        var mainActor: Bool?
        var classBound: Bool?
        var classModules: [String: String]?
        var throwing: Bool?
        var classOwner: String?
        var qualifiedName: String { (enumOwner ?? classOwner).map { $0 + "." + name } ?? name }
        var usesStringDictionary: Bool { result == "[String:String]" || parameters.contains("[String:String]") }

        public init(name: String, labels: [String], parameters: [String], result: String, symbol: String,
                    enumOwner: String? = nil) {
            self.enumOwner = enumOwner
            self.name = name
            self.labels = labels
            self.parameters = parameters
            self.result = result
            self.symbol = symbol
        }

        var borrowedProtocol: String? {
            guard classModules == nil, parameters.count == 1, parameters[0].hasPrefix("any ") else { return nil }
            return String(parameters[0].dropFirst(4))
        }

        func signature(on platform: ARM64Platform) -> Signature? {
            if let isolatedText {
                guard isolatedText, platform == .linux, enumOwner != nil, isIdentifier(name), RootClass.accepts(name),
                      labels.isEmpty, parameters.isEmpty, result == "String?", mainActor == true,
                      storedText == nil, classBound == nil, classModules == nil, throwing == nil, classOwner == nil
                else { return nil }
                return Signature(parameters: [], result: .bool, moreResults: [.u64, .u64], nullableResult: true)
            }
            if let classes = classModules {
                guard platform == .linux, !classes.isEmpty, enumOwner == nil, labels.count == parameters.count,
                      parameters.count <= 8, throwing != false, throwing == nil || classes[result] != nil,
                      result != "any Error", parameters.count(where: { $0 == "any Error" }) <= 1 else { return nil }
                func lane(_ type: String) -> Scalar? {
                    if classes[type] != nil || type == "any Error" { return .nativeUInt }
                    if type == "Bool" { return .bool }
                    if type == "Int" { return .nativeInt }
                    return nil
                }
                var inputs: [Scalar] = []
                for parameter in parameters {
                    if parameter == "[String:String]", classOwner != nil, parameters.count == 1 {
                        inputs.append(.nativeUInt)
                    } else if parameter == "String", classOwner != nil {
                        inputs += [.u64, .u64]
                    } else if let value = lane(parameter) {
                        inputs.append(value)
                    } else { return nil }
                }
                // Self is in x20. Do not split a String across x7 and the stack.
                guard inputs.count <= 8,
                      let output = result == "Void" && classOwner != nil ? Scalar.void : lane(result) else { return nil }
                if let classOwner {
                    guard classes[classOwner] != nil, throwing == nil else { return nil }
                    inputs.insert(.nativeUInt, at: 0)
                }
                var signature = Signature(parameters: inputs, result: output, moreResults: throwing == true ? [.nativeUInt] : [],
                                          swiftError: throwing == true)
                if classOwner != nil { signature.context = .method }
                return signature
            }
            guard throwing == nil, classOwner == nil, !usesStringDictionary || platform == .linux else { return nil }
            if borrowedProtocol != nil {
                guard platform == .linux, labels == ["_"], result == "Bool", enumOwner == nil,
                      name != "_", isIdentifier(name) else { return nil }
                return classBound == true ? BorrowedLayout.classBound.getterSignature : BorrowedLayout.opaque.getterSignature
            }
            let target = Target.arm64(platform)
            let optional = result.hasSuffix("?")
            let payload = optional ? String(result.dropLast()) : result
            var args: [Scalar] = []
            var tags: UInt32 = 0
            for spelling in parameters {
                let nullable = spelling.hasSuffix("?")
                let parameter = nullable ? String(spelling.dropLast()) : spelling
                if nullable {
                    guard args.count < 32, parameter == "String" || ArrayElement(rawValue: parameter) != nil else { return nil }
                    tags |= 1 << args.count
                    args.append(.bool)
                }
                if ValueType.nativeCollection(parameter) != nil { args.append(.nativeUInt) }
                else if parameter == "String" { args += [.u64, .u64] }
                else {
                    guard let scalar = Scalar.resolve(parameter, target), scalar.spelling == parameter,
                          scalar != .void else { return nil }
                    args.append(scalar)
                }
            }
            guard isIdentifier(name), name != "_", labels.count == parameters.count,
                  labels.allSatisfy(isIdentifier),
                  !symbol.isEmpty, symbol.utf8.allSatisfy({ isNameByte($0) || $0 == 36 }),
                  args.count(where: \.floating) <= 8 else { return nil }
            // Additional whole String arguments occupy aligned pairs of
            // words on the stack. Avoid split aggregates or mixed spills.
            if args.count(where: { !$0.floating }) - tags.nonzeroBitCount > 8 {
                guard parameters.count <= 8, parameters.allSatisfy({ $0 == "String" }) else { return nil }
            }
            if platform == .linux, parameters == ["String"], labels == ["_"], SwiftSymbol.optionalStringPair(result) != nil {
                return Signature(parameters: args, result: .bool, moreResults: [.u64, .u64, .u64, .u64], nullableResult: true)
            }
            if payload == "String" || ArrayElement(rawValue: payload) != nil || result == "[String:String]" {
                let words: [Scalar] = payload == "String" ? [.u64, .u64] : [.nativeUInt]
                if optional {
                    return Signature(parameters: args, result: .bool, moreResults: words,
                                     nullableTags: tags, nullableResult: true)
                }
                return Signature(parameters: args, result: words[0], moreResults: Array(words.dropFirst()),
                                 swiftString: payload == "String", nullableTags: tags)
            }
            guard let output = Scalar.resolve(payload, target), output.spelling == payload else { return nil }
            if optional {
                guard output.integer, !output.signed, output.bits <= 32 else { return nil }
                return Signature(parameters: args, result: .bool, moreResults: [output],
                                 swiftOptional: true, nullableTags: tags)
            }
            return Signature(parameters: args, result: output, nullableTags: tags)
        }
    }

    /// Keep the wire spellings in FTLS metadata. The Swift interface
    /// declares the accessor and initializer, just as a stock module does.
    struct RawEnum: Sendable, Equatable, Codable {
        let name: String
        let cases: [String]
        let values: [String]
        let iterable: Bool
        let codable: Bool
        let sendable: Bool
        var members: [Member]?
        var stringInitializers: [String]?
        var customDecoder: Bool?

        struct Member: Sendable, Equatable, Codable {
            let name: String
            let getter: Bool
            let labels: [String]
            let parameters: [String]
            let result: String

            enum StaticProperty: String, Codable, Sendable { case stored, computed }
            var typeProperty: StaticProperty?
            var typeMethod: Bool?

            var arguments: [Scalar] {
                parameters.flatMap { type -> [Scalar] in
                    switch type {
                    case "String": [.u64, .u64]
                    case "Bool": [.bool]
                    default: [.nativeInt]
                    }
                }
            }

            func symbol(module: String, owner: String) -> String? {
                guard isIdentifier(name), name != "_",
                      !["rawValue", "allCases", "hash", "hashValue", "_rawHashValue", "encode"].contains(name),
                      labels.count == parameters.count, parameters.count <= 7,
                      parameters.allSatisfy({ ["String", "Bool", "Int"].contains($0) }),
                      arguments.count <= 7 else { return nil }
                if typeMethod == true {
                    guard typeProperty == nil, !getter, parameters == ["String"], result == "Bool" else { return nil }
                }
                if let typeProperty {
                    guard getter, parameters.isEmpty,
                          let stem = SwiftSymbol.enumProperty(module: module, name: owner, property: name) else { return nil }
                    switch (typeProperty, result) {
                    case (.stored, "String"): return stem + "SSvgZ"
                    case (.computed, "[String]"): return stem + "SaySSGvgZ"
                    default: return nil
                    }
                }
                guard ["String", "Bool", "Int", "Int?"].contains(result) else { return nil }
                if getter {
                    guard parameters.isEmpty,
                          let stem = SwiftSymbol.enumProperty(module: module, name: owner, property: name) else { return nil }
                    let type = ["String": "SS", "Bool": "Sb", "Int": "Si", "Int?": "SiSg"][result]!
                    return stem + type + "vg"
                }
                return SwiftSymbol.encode(module: module, enumOwner: owner, name: name, labels: labels,
                                          parameters: parameters, result: result, instance: typeMethod != true)
            }
        }
    }
    let rawEnums: [RawEnum]?
    let wordRecords: [WordRecord]?
    let unions: [UnionLayout]?
    let protocols: [ProtocolDecl]?
    let integerLabels: [String]?
    let rootClasses: [RootClass]?
    let actorNamespaces: [ActorNamespace]?
    let actorInstallers: [ActorInstaller]?

    public let version: Int
    public let name: String
    public let platform: ARM64Platform
    public let exports: [Export]

    /// Names supplied by a dependency can shadow unqualified attributes.
    func declaresType(_ type: String) -> Bool {
        if actorNamespaces?.contains(where: { $0.name == type }) == true { return true }
        if rootClasses?.contains(where: { $0.name == type }) == true { return true }
        if protocols?.contains(where: { $0.name == type }) == true { return true }
        if rawEnums?.contains(where: { $0.name == type }) == true { return true }
        if wordRecords?.contains(where: { $0.name == type }) == true { return true }
        if unions?.contains(where: { $0.name == type }) == true { return true }
        return exports.contains { $0.enumOwner == type }
    }

    public init(name: String, platform: ARM64Platform, exports: [Export]) {
        self.init(name: name, platform: platform, exports: exports, rawEnums: [])
    }

    init(name: String, platform: ARM64Platform, exports: [Export], rawEnums: [RawEnum], wordRecords: [WordRecord] = [],
         integerLabels: [String] = [], unions: [UnionLayout] = [], protocols: [ProtocolDecl] = [],
         rootClasses: [RootClass] = [], actorNamespaces: [ActorNamespace] = [], actorInstallers: [ActorInstaller] = []) {
        self.actorInstallers = actorInstallers.isEmpty ? nil : actorInstallers
        self.actorNamespaces = actorNamespaces.isEmpty ? nil : actorNamespaces
        self.rootClasses = rootClasses.isEmpty ? nil : rootClasses
        self.protocols = protocols.isEmpty ? nil : protocols
        self.unions = unions.isEmpty ? nil : unions
        self.integerLabels = integerLabels.isEmpty ? nil : integerLabels
        self.wordRecords = wordRecords.isEmpty ? nil : wordRecords
        self.rawEnums = rawEnums.isEmpty ? nil : rawEnums
        self.version = Self.format(exports: exports, enums: self.rawEnums, records: self.wordRecords,
                                   integers: self.integerLabels, unions: self.unions, protocols: self.protocols,
                                   classes: self.rootClasses, actorNamespaces: self.actorNamespaces,
                                   actorInstallers: self.actorInstallers)
        self.name = name
        self.platform = platform
        self.exports = exports
    }

    private static func format(exports: [Export], enums: [RawEnum]?, records: [WordRecord]?,
                               integers: [String]?, unions: [UnionLayout]?, protocols: [ProtocolDecl]?,
                               classes: [RootClass]?, actorNamespaces: [ActorNamespace]?,
                               actorInstallers: [ActorInstaller]?) -> Int {
        if exports.contains(where: { $0.isolatedText != nil }) { return 143 }
        if records?.contains(where: { $0.children.contains { $0.definingModule != nil } }) == true { return 141 }
        if unions?.contains(where: \.stringArrayError) == true { return 140 }
        if records?.contains(where: \.directStringListFlag) == true { return 139 }
        if records?.contains(where: { $0.tags.contains { $0.definingModule != nil } }) == true { return 138 }
        if actorInstallers != nil { return 137 }
        if actorNamespaces != nil { return 136 }
        if classes?.contains(where: { $0.observedField != nil }) == true { return 135 }
        if classes?.contains(where: { $0.privateFields != nil }) == true { return 134 }
        if classes?.contains(where: { $0.fields.contains { $0.callbackInput != nil } }) == true { return 132 }
        if exports.contains(where: { $0.classOwner != nil && $0.usesStringDictionary }) { return 131 }
        if protocols?.contains(where: { $0.asyncMethods != nil }) == true { return 130 }
        if classes?.contains(where: { $0.fields.contains { $0.optionalRecord != nil } }) == true { return 129 }
        if protocols?.contains(where: { $0.errorMethods != nil }) == true { return 128 }
        if classes?.contains(where: { $0.fields.contains(where: \.isCallback) }) == true { return 127 }
        if exports.contains(where: { $0.classOwner != nil && $0.parameters.contains("String") }) { return 126 }
        if unions?.contains(where: { $0.stringError != nil }) == true ||
            protocols?.contains(where: { decl in
                decl.requirements.contains { req in
                    req.result.hasPrefix("any ") || req.parameters.contains { $0.type.hasSuffix("?]") }
                }
            }) == true { return 125 }
        if classes?.contains(where: { $0.fields.contains(where: \.isText) }) == true { return 124 }
        if classes?.contains(where: { $0.privateSetters != nil }) == true { return 123 }
        if protocols?.contains(where: { $0.stringMethods != nil }) == true { return 122 }
        if records?.contains(where: { record in
            record.members?.contains { member in
                if case .optionalStringPair = member.form { return true }
                return false
            } == true
        }) == true { return 121 }
        if classes?.contains(where: { $0.staticInstances != nil }) == true { return 120 }
        if classes?.contains(where: \.hasDefaults) == true { return 119 }
        if exports.contains(where: { $0.usesStringDictionary || ($0.storedText == true && $0.result == "[String]") }) {
            return 118
        }
        if classes?.contains(where: { $0.mainActor == true }) == true { return 117 }
        if classes?.contains(where: \.hasLayout) == true { return 116 }
        if exports.contains(where: { $0.classOwner != nil }) { return 115 }
        if classes?.contains(where: { $0.mutable == true }) == true { return 114 }
        if exports.contains(where: { $0.classModules != nil }) { return 113 }
        if classes != nil { return 112 }
        if protocols?.contains(where: { decl in
            decl.forwardingMethods != nil || decl.requirements.contains { req in
                req.parameters.contains { $0.type == "[String:String]" }
            }
        }) == true { return 111 }
        if protocols?.contains(where: { decl in
            decl.defaultMethods?.contains { decl.defaultRequirement($0)?.getter == true } == true
        }) == true { return 110 }
        if records?.contains(where: { record in
            record.members?.contains { member in
                if case .integerText = member.form { return true }
                return false
            } == true
        }) == true { return 109 }
        if records?.contains(where: { record in
            record.children.contains { $0.required == nil && $0.table != nil && $0.type.contains(".") }
        }) == true { return 108 }
        if records?.contains(where: { $0.children.contains { $0.directLists != nil } }) == true { return 107 }
        if records?.contains(where: { $0.children.contains(where: \.flagSpare) }) == true { return 106 }
        if records?.contains(where: { $0.projections?.contains(where: { $0.listLabel != nil }) == true }) == true {
            return 105
        }
        if records?.contains(where: { record in
            record.embedded != nil && (record.identity == .computed ||
                record.members?.contains(where: { $0.form == .optionalText }) == true)
        }) == true { return 104 }
        if records?.contains(where: { record in
            record.children.contains { child in
                child.spareOffset != nil || (!record.hasCoders && child.required == true &&
                    !child.type.contains(".") && record.parameters.contains(child.index))
            }
        }) == true { return 103 }
        if records?.contains(where: { $0.projections != nil && $0.directStringLists }) == true { return 102 }
        if records?.contains(where: { record in
            record.directStringLists && record.members?.contains(where: { $0.form == .optionalText }) == true
        }) == true { return 101 }
        if records?.contains(where: { $0.coding.contains(where: { $0.storedFallback != nil }) }) == true { return 100 }
        if records?.contains(where: { $0.storedArguments != nil }) == true { return 99 }
        if records?.contains(where: { $0.directStringLists }) == true { return 98 }
        if records?.contains(where: { record in
            record.coding.contains { entry in
                (entry.fallback != nil || entry.read != nil) && record.fields.indices.contains(entry.index) &&
                    entry.key != record.fields[entry.index]
            }
        }) == true { return 97 }
        if records?.contains(where: { $0.members?.contains(where: { $0.form == .staticStrings }) == true }) == true { return 96 }
        if records?.contains(where: { $0.scalarFlags != nil && $0.projections != nil }) == true { return 95 }
        if records?.contains(where: {
            $0.embedded != nil && $0.projections != nil && $0.internalWords > 248
        }) == true { return 94 }
        if records?.contains(where: { $0.nullableSpareField != nil }) == true { return 93 }
        if records?.contains(where: { record in
            record.members?.contains { member in
                if case .stringFunction = member.form { return true }
                return member.form == .recordText && record.compactTextReceiver
            } == true
        }) == true { return 92 }
        if records?.contains(where: { $0.scalarFlags != nil }) == true { return 91 }
        if records?.contains(where: { $0.boolPair != nil }) == true { return 90 }
        if exports.contains(where: { $0.classBound != nil }) { return 89 }
        if exports.contains(where: { $0.mainActor != nil }) { return 88 }
        if exports.contains(where: { $0.borrowedProtocol != nil }) { return 87 }
        if let protocols {
            if protocols.contains(where: { $0.defaultMethods != nil }) { return 86 }
            return protocols.contains(where: \.hasCallbacks) ? 85 : 84
        }
        if records?.contains(where: { $0.hasPayload && $0.list != nil }) == true { return 83 }
        if records?.contains(where: { $0.hasPayload && $0.additionalEmbedded != nil }) == true { return 82 }
        if records?.contains(where: { record in
            record.members?.contains(where: { $0.form == .optionalText }) == true && !record.stringLayout
        }) == true { return 81 }
        if unions?.contains(where: { $0.sharedEmptyTag != nil }) == true { return 78 }
        if records?.contains(where: {
            $0.errorConformance != nil || $0.customDescription != nil || ($0.singleString && $0.initializerLabels == ["_"])
        }) == true { return 77 }
        if records?.contains(where: { $0.hasPayload && $0.embedded != nil }) == true { return 76 }
        if records?.contains(where: { record in
            record.children.contains { child in
                child.required == true && !child.type.contains(".") && record.fields.indices.contains(child.index) &&
                    (record.storedDefaults ?? 0) & (1 << child.index) != 0
            }
        }) == true { return 75 }
        if records?.contains(where: {
            ($0.parsingOnly == true && $0.indirect) || $0.members?.contains(where: {
                $0.form == .optionalTextTransform || $0.form == .selfValue || $0.form == .optionalText
            }) == true
        }) == true { return 74 }
        if unions?.contains(where: {
            $0.labels != nil || $0.twoPayloads || $0.entries?.contains(where: { $0.form == .payloadInitializer }) == true
        }) == true { return 73 }
        if records?.contains(where: { $0.internalMemberwise != nil }) == true { return 72 }
        if records?.contains(where: { $0.unsigned64Mask != nil }) == true { return 71 }
        if records?.contains(where: { record in
            record.members?.contains { member in
                member.returnsRecord || member.factoryArguments?.contains { $0.packedTag && !$0.nullable } == true
            } == true
        }) == true { return 70 }
        if unions?.contains(where: { $0.nestedType != nil }) == true { return 69 }
        if records?.contains(where: { $0.defaultStrings != nil || $0.otherIntegers != nil ||
            $0.projections?.contains(where: { $0.infallible != nil }) == true }) == true { return 68 }
        if records?.contains(where: { $0.lists.contains(where: \.arrayValues) }) == true { return 67 }
        if records?.contains(where: { $0.hasRequiredNested || ($0.nestedParser && $0.members != nil) }) == true { return 66 }
        if unions?.contains(where: { $0.optionalTexts }) == true { return 65 }
        if records?.contains(where: { $0.stringPair && $0.members?.contains(where: {
            if case .stringLookup = $0.form { return true }
            return $0.form == .pairInit
        }) == true }) == true { return 64 }
        if records?.contains(where: { $0.parsingOnly == true }) == true { return 63 }
        if exports.contains(where: { SwiftSymbol.optionalStringPair($0.result) != nil }) { return 62 }
        if records?.contains(where: { record in
            record.optionalDoubleParameter != nil || record.tags.contains { $0.flags != nil } ||
                record.members?.contains { $0.form == .recordDouble } == true
        }) == true { return 61 }
        if exports.contains(where: { $0.storedText != nil }) { return 60 }
        if records?.contains(where: { record in
            (record.dateMask ?? 0) & record.optional != 0 || record.tags.contains { $0.initialCase != nil }
        }) == true { return 59 }
        for record in records ?? [] {
            for member in record.members ?? [] {
                if case .datedPredicate = member.form { return 59 }
                if case .maybeFactory = member.form { return 58 }
                if member.form == .renderText || (record.directTagList && member.factoryArguments != nil) { return 58 }
            }
        }
        if records?.contains(where: { ($0.members ?? []).contains(where: \.typeMember) || $0.internalWords > 256 }) == true { return 57 }
        if records?.contains(where: { $0.children.contains { $0.table != nil } }) == true { return 56 }
        if records?.contains(where: { $0.embedded != nil && $0.projections != nil }) == true { return 55 }
        for record in records ?? [] {
            for member in record.members ?? [] {
                if case .recordQuery = member.form { return 54 }
            }
        }
        if records?.contains(where: { $0.presenceFlag != nil || $0.storedDefaults != nil ||
            ($0.usesTable && $0.tags.contains(where: { $0.nullable == true })) }) == true { return 53 }
        if records?.contains(where: { $0.optionalInt64Mask != nil || $0.children.contains(where: { $0.needsStoredInitialization }) }) == true { return 52 }
        if records?.contains(where: { $0.coding.contains { $0.read != nil } }) == true { return 51 }
        if enums?.contains(where: { $0.members?.contains(where: { $0.typeMethod == true }) == true }) == true { return 50 }
        if records?.contains(where: { $0.enumParent == true }) == true { return 49 }
        if records?.contains(where: { $0.internalWords > 128 }) == true { return 48 }
        if records?.contains(where: { $0.additionalEmbedded != nil || ($0.embedded != nil && $0.usesTable) }) == true { return 47 }
        if records?.contains(where: { $0.directTagList }) == true { return 46 }
        if enums?.contains(where: { $0.members?.contains(where: { $0.typeProperty != nil }) == true }) == true { return 45 }
        for record in records ?? [] {
            for list in record.lists where list.dictionary == true || list.enumeration == true { return 44 }
        }
        if records?.contains(where: { $0.stringFields != nil || $0.literalDefault != nil }) == true { return 43 }
        if records?.contains(where: { $0.embedded?.direct == true }) == true { return 42 }
        if records?.contains(where: { $0.coding.contains { $0.fallback != nil } }) == true { return 41 }
        for record in records ?? [] {
            for tag in record.tags where tag.external == true {
                if tag.nullable == true || tag.name.utf8.contains(46) { return 40 }
            }
        }
        if records?.contains(where: { $0.usesTable || $0.internalWords > 28 }) == true { return 39 }
        if records?.contains(where: { $0.directStringTag || $0.tags.contains { $0.plain == true } }) == true { return 38 }
        if records?.contains(where: { $0.singleString && $0.members != nil }) == true { return 37 }
        if records?.contains(where: { $0.members?.contains(where: { $0.staticWords != nil }) == true }) == true { return 36 }
        if records?.contains(where: { $0.members?.contains(where: { $0.usesStringLayout }) == true }) == true { return 35 }
        if records?.contains(where: { $0.tags.contains { $0.codable == false } }) == true { return 34 }
        if records?.contains(where: { $0.lists.contains { $0.nullable == true } }) == true { return 33 }
        if records?.contains(where: { $0.dateMask != nil }) == true { return 32 }
        if records?.contains(where: { $0.optionalBooleans != nil || ($0.additionalTags != nil && $0.nested?.external != true) }) == true { return 31 }
        if records?.contains(where: { $0.parentName != nil }) == true { return 30 }
        if records?.contains(where: { $0.arrayDefault != nil || ($0.indirect && $0.identity == .computed) }) == true { return 29 }
        if records?.contains(where: { $0.integerDefault != nil }) == true { return 28 }
        if records?.contains(where: { $0.additionalTags != nil || ($0.extended && $0.parameters != $0.parameters.sorted()) }) == true { return 27 }
        if records?.contains(where: { $0.embedded != nil && $0.members != nil }) == true { return 26 }
        if records?.contains(where: { $0.embedded != nil }) == true { return 25 }
        if records?.contains(where: { $0.nested?.external == true && !$0.directPair }) == true { return 24 }
        if records?.contains(where: { $0.additionalLists != nil }) == true { return 23 }
        if records?.contains(where: { $0.directPair }) == true { return 22 }
        if records?.contains(where: { !$0.hasCoders }) == true { return 21 }
        if records?.contains(where: { $0.wrapper != nil }) == true { return 20 }
        if records?.contains(where: { $0.rawString == true }) == true { return 19 }
        if enums?.contains(where: { $0.stringInitializers != nil || $0.customDecoder == true }) == true { return 18 }
        if records?.contains(where: { $0.list != nil }) == true { return 17 }
        if records?.contains(where: { $0.nested?.nullable == true }) == true { return 16 }
        if records?.contains(where: { $0.packed || $0.flagGetters != nil }) == true { return 15 }
        if records?.contains(where: { $0.realMask != nil || $0.projections != nil }) == true { return 14 }
        if unions?.contains(where: { $0.entries != nil }) == true { return 13 }
        if unions != nil { return 12 }
        if integers != nil { return 11 }
        if records?.contains(where: { $0.extended }) == true { return 10 }
        if records?.contains(where: { $0.identity != nil }) == true { return 9 }
        if records?.contains(where: { $0.numeric != nil }) == true { return 8 }
        if records?.contains(where: { $0.nested != nil }) == true { return 7 }
        if enums?.contains(where: { $0.members != nil }) == true { return 6 }
        // Version 4 readers would discard managed layout information and
        // interpret an owning String field as an Int.
        if let records { return records.contains { $0.managed != nil } ? 5 : 4 }
        if enums != nil { return 3 }
        return exports.contains { $0.enumOwner != nil } ? 2 : 1
    }

    func validate() throws {
        let file = SourceFile(name: "<module interface>", source: "")
        guard wordRecords?.contains(where: { $0.fields.count > 127 }) != true else {
            throw file.error(0, "record exceeds 127 stored fields")
        }
        // Format selection reads aggregate lane counts. Reject invalid
        // constituent sizes before summing any untrusted interface values.
        for record in wordRecords ?? [] {
            guard record.children.count <= record.fields.count,
                  record.children.allSatisfy({ (1...240).contains($0.lanes) && (1...2048).contains($0.size) }),
                  (record.stringFields ?? []).count <= record.fields.count,
                  (record.stringFields ?? []).allSatisfy({ (3...14).contains($0.count) }) else {
                throw file.error(0, "invalid nested layout")
            }
        }
        let expected = Self.format(exports: exports, enums: rawEnums, records: wordRecords,
                                   integers: integerLabels, unions: unions, protocols: protocols, classes: rootClasses,
                                   actorNamespaces: actorNamespaces, actorInstallers: actorInstallers)
        if let integerLabels {
            guard platform == .linux, !integerLabels.isEmpty, Set(integerLabels).count == integerLabels.count,
                  integerLabels.allSatisfy({ $0 != "exactly" && SwiftSymbol.integerInitializer(module: name, label: $0) != nil }) else {
                throw file.error(0, "invalid integer extension")
            }
        }
        guard version == expected, isIdentifier(name), name != "_", !["Swift", "Foundation"].contains(name) else {
            throw file.error(0, "invalid native module name or interface version")
        }
        var names = Set<String>(), symbols = Set<String>()
        var owners = Set(exports.compactMap(\.enumOwner))
        if let actorNamespaces {
            guard platform == .linux, !actorNamespaces.isEmpty,
                  !["MainActor", "String", "Bool", "Void"].contains(where: declaresType) else {
                throw file.error(0, "invalid main actor namespace")
            }
            for item in actorNamespaces {
                guard isIdentifier(item.name), RootClass.accepts(item.name), owners.insert(item.name).inserted,
                      !item.properties.isEmpty, Set(item.properties.map(\.name)).count == item.properties.count,
                      item.properties.contains(where: { $0.kind == .callback }) == (item.sendableCallbacks != nil) else {
                    throw file.error(0, "invalid isolated storage in '\(item.name)'")
                }
                for property in item.properties {
                    guard let symbol = SwiftSymbol.actorProperty(module: name, owner: item, property: property),
                          symbols.insert(symbol + "gZ").inserted else {
                        throw file.error(0, "invalid isolated static property")
                    }
                    if case .existential(let type) = property.kind,
                       protocols?.contains(where: { $0.name == type }) != true {
                        throw file.error(0, "expected a local protocol '\(type)'")
                    }
                }
            }
        }
        if let actorInstallers {
            guard !actorInstallers.isEmpty else { throw file.error(0, "empty isolated function list") }
            for fn in actorInstallers {
                guard let owner = actorNamespaces?.first(where: { $0.name == fn.owner }),
                      let symbol = SwiftSymbol.actorInstaller(module: name, fn, owner: owner),
                      names.insert(fn.name).inserted, symbols.insert(symbol).inserted else {
                    throw file.error(0, "invalid isolated assignment function")
                }
            }
        }
        if let rootClasses {
            let classes = Set(rootClasses.map(\.name))
            guard platform == .linux, !classes.isEmpty, classes.count == rootClasses.count else {
                throw file.error(0, "invalid class list")
            }
            for item in rootClasses {
                guard owners.insert(item.name).inserted,
                      item.fields.allSatisfy({ field in
                          if let type = field.optionalRecord ?? field.callbackInput {
                              return wordRecords?.contains { $0.name == type && $0.stringPair } == true
                          }
                          return field.isPair || field.type == "Int" || classes.contains(field.type)
                      }),
                      SwiftSymbol.rootClass(module: name, item) != nil else {
                    throw file.error(0, "invalid final class '\(item.name)'")
                }
            }
        }
        if let unions {
            guard platform == .linux, !unions.isEmpty else { throw file.error(0, "invalid payload enum interface") }
            for item in unions {
                guard item.valid, owners.insert(item.name).inserted else {
                    throw file.error(0, "invalid or duplicate payload enum")
                }
                if let payload = item.nestedType {
                    guard unions.contains(where: { $0.name == payload && $0.kinds == [.empty, .flag, .real, .text, .list, .map] }),
                          wordRecords?.contains(where: { record in
                              record.tags.contains { record.name + "." + $0.name == item.name && $0.payload == payload && $0.cases == item.cases }
                          }) == true else { throw file.error(0, "invalid nested payload") }
                }
                for entry in item.entries ?? [] {
                    if let payload = item.nestedType {
                        guard entry.form == .getter, entry.result == .value, entry.element == payload else {
                            throw file.error(0, "unsupported packed enum member")
                        }
                    } else if entry.form == .payloadInitializer {
                        guard let input = unions.first(where: { $0.name == entry.element }),
                              input.nestedType == nil, !input.optionalTexts, input.stringError == nil else {
                            throw file.error(0, "invalid payload initializer input")
                        }
                    } else if entry.form == .storedList {
                        guard let element = entry.element, wordRecords?.contains(where: { $0.name == element }) == true else {
                            throw file.error(0, "invalid stored list element")
                        }
                    } else if entry.element != nil { throw file.error(0, "unexpected enum entry element") }
                    guard item.optionalTexts == (entry.form == .initializer || entry.form == .storedList),
                          let symbol = entry.symbol(module: name, owner: item.name), symbols.insert(symbol).inserted else {
                        throw file.error(0, "invalid payload enum entry")
                    }
                }
            }
        }
        if let wordRecords {
            guard platform == .linux, !wordRecords.isEmpty else { throw file.error(0, "invalid record interface") }
            for record in wordRecords {
                guard record.valid(module: name), owners.insert(record.name).inserted else {
                    throw file.error(0, "invalid or duplicate record '\(record.name)' in \(name)")
                }
                if let parent = record.parentName, record.enumParent == true {
                    guard exports.contains(where: { $0.enumOwner == parent }) else { throw file.error(0, "missing namespace") }
                    for method in record.factories ?? [] {
                        guard isIdentifier(method), method != "_",
                              let symbol = SwiftSymbol.namespaceFactory(module: name, record: record, method: method),
                              symbols.insert(symbol).inserted else { throw file.error(0, "invalid namespace factory") }
                    }
                } else if let parent = record.parentName, !wordRecords.contains(where: { $0.name == parent }) {
                    throw file.error(0, "missing enclosing record")
                }
                if let wrapper = record.wrapper {
                    guard let child = wordRecords.first(where: { $0.name == wrapper.type }), child.rawString == true,
                          !record.sendable || child.sendable, !record.equatable || child.equatable,
                          !record.hashable || child.hashable else {
                        throw file.error(0, "missing or incompatible String wrapper")
                    }
                }
                for group in record.stringFields ?? [] {
                    guard let child = wordRecords.first(where: { $0.name == group.type }),
                          child.asGroup(at: group.index) == group,
                          !record.sendable || child.sendable, !record.equatable || child.equatable,
                          !record.hashable || child.hashable else {
                        throw file.error(0, "missing or incompatible stored String aggregate")
                    }
                }
                for field in record.children {
                    if let origin = field.definingModule {
                        guard !declaresType(origin), !declaresType(field.type) else {
                            throw file.error(0, "shadowed imported record field")
                        }
                        continue
                    }
                    guard let child = wordRecords.first(where: { $0.name == field.type }),
                          child.embedding(at: field.index, required: field.required == true) == field, !record.hasCoders || child.hasCoders,
                          !record.sendable || child.sendable, !record.equatable || child.equatable,
                          !record.hashable || child.hashable else {
                        throw file.error(0, "missing or incompatible optional record field")
                    }
                }
                for list in record.lists where list.element != "String" {
                    if list.enumeration == true {
                        guard let element = rawEnums?.first(where: { $0.name == list.element }),
                              element.codable, !record.sendable || element.sendable else {
                            throw file.error(0, "missing or incompatible enum element")
                        }
                        continue
                    }
                    guard let element = wordRecords.first(where: { $0.name == list.element }),
                          !record.hasCoders || element.hasCoders,
                          !record.sendable || element.sendable, !record.equatable || element.equatable,
                          !record.hashable || element.hashable else {
                        throw file.error(0, "missing or incompatible record array element")
                    }
                }
                for flag in record.flagGetters ?? [] {
                    guard record.indirect || record.directTagList || record.singleString, record.embedded == nil, isIdentifier(flag), flag != "_", !record.fields.contains(flag),
                          let base = SwiftSymbol.recordContext(module: name, name: record.name, member: flag),
                          symbols.insert(base + "Sbvg").inserted else { throw file.error(0, "invalid record getter") }
                }
                for tag in record.tags where tag.payload != nil {
                    guard unions?.contains(where: { $0.name == record.name + "." + tag.name && $0.nestedType == tag.payload }) == true else {
                        throw file.error(0, "missing nested payload")
                    }
                }
                for tag in record.tags where tag.external == true {
                    if let dot = tag.name.firstIndex(of: ".") {
                        let owner = String(tag.name[..<dot])
                        let child = String(tag.name[tag.name.index(after: dot)...])
                        if let origin = tag.definingModule {
                            guard !declaresType(owner), !declaresType(origin) else {
                                throw file.error(0, "shadowed imported enum field")
                            }
                            continue
                        }
                        guard owner != record.name, wordRecords.first(where: { $0.name == owner })?.tags.contains(where: {
                            $0.name == child && $0.external != true && $0.codable != false &&
                            $0.values == tag.values && $0.cases == tag.cases && $0.sendable == tag.sendable
                        }) == true else { throw file.error(0, "incompatible nested enum field") }
                        continue
                    }
                    guard rawEnums?.contains(where: {
                        $0.name == tag.name && $0.values == tag.values && $0.cases == tag.cases && $0.sendable == tag.sendable &&
                        (!record.hasCoders || $0.codable)
                    }) == true else { throw file.error(0, "incompatible enum field") }
                }
                if let key = record.integerDefault, record.members?.contains(.init(constant: key)) != true {
                    throw file.error(0, "missing integer default getter")
                }
                func checkStoredGetter(_ i: Int, _ key: String) throws {
                    guard record.fields.indices.contains(i), record.members?.contains(where: {
                        $0.name == key && $0.form == (record.isString(i) ? .staticString : .staticStrings)
                    }) == true else { throw file.error(0, "missing or mismatched static default getter") }
                }
                for (i, key) in record.storedArguments ?? [:] { try checkStoredGetter(i, key) }
                for entry in record.coding {
                    if let key = entry.storedFallback { try checkStoredGetter(entry.index, key) }
                }
                if record.customDescription == true, !record.fields.contains("description"),
                   record.members?.contains(where: { $0.name == "description" && $0.form == .directText }) != true {
                    throw file.error(0, "missing description witness")
                }
                for member in record.members ?? [] {
                    guard member.valid(owner: record, records: wordRecords, enums: rawEnums ?? []),
                          member.enumType.map({ type in rawEnums?.contains { $0.name == type } == true }) ?? true,
                          let symbol = SwiftSymbol.recordMember(module: name, owner: record.name, member: member),
                          symbols.insert(symbol).inserted else { throw file.error(0, "invalid raw record member") }
                }
                for entry in record.projections ?? [] {
                    guard unions?.contains(where: { $0.name == entry.type && $0.stringError == nil }) == true,
                          let symbol = SwiftSymbol.projection(module: name, owner: record.name, entry: entry),
                          symbols.insert(symbol).inserted else { throw file.error(0, "invalid record projection") }
                }
            }
        }
        if let rawEnums {
            guard platform == .linux, !rawEnums.isEmpty else {
                throw file.error(0, "invalid enum interface")
            }
            for item in rawEnums {
                guard isIdentifier(item.name), item.name != "_", owners.insert(item.name).inserted,
                      (2...256).contains(item.cases.count), item.values.count == item.cases.count,
                      item.cases.allSatisfy({ isIdentifier($0) && $0 != "_" }),
                      Set(item.cases).count == item.cases.count, Set(item.values).count == item.values.count else {
                    throw file.error(0, "invalid or duplicate raw enum in \(name)")
                }
                if item.customDecoder == true && !item.codable { throw file.error(0, "expected Codable") }
                for label in item.stringInitializers ?? [] {
                    guard label != "rawValue", isIdentifier(label), label != "_",
                          let stem = SwiftSymbol.enumProperty(module: name, name: item.name, property: label),
                          symbols.insert(stem + "ACSgSS_tcfC").inserted else {
                        throw file.error(0, "invalid enum initializer")
                    }
                }
                var members = Set(item.cases)
                for member in item.members ?? [] {
                    guard members.insert(member.name).inserted,
                          let symbol = member.symbol(module: name, owner: item.name),
                          symbols.insert(symbol).inserted else {
                        throw file.error(0, "invalid or duplicate enum member in \(item.name)")
                    }
                }
            }
        }
        if let protocols {
            guard platform == .linux, !protocols.isEmpty else { throw file.error(0, "invalid protocol list") }
            let nominalTypes = Set((wordRecords ?? []).map(\.name) + (rawEnums ?? []).map(\.name) + (unions ?? []).map(\.name))
            let protocolNames = Set(protocols.map(\.name))
            for item in protocols {
                guard owners.insert(item.name).inserted, item.valid(types: nominalTypes, protocols: protocolNames),
                      SwiftSymbol.protocolContext(module: name, name: item.name) != nil else {
                    throw file.error(0, "unsupported or duplicate protocol '\(item.name)'")
                }
                if let methods = item.asyncMethods {
                    guard !methods.isEmpty, !item.mainActor, item.bases == ["Sendable"],
                          !declaresType("Sendable"), !declaresType("String") else {
                        throw file.error(0, "invalid async protocol defaults")
                    }
                    for ordinal in methods {
                        guard item.requirements.indices.contains(ordinal),
                              let symbol = item.requirements[ordinal].asyncSymbol(module: name, owner: item.name),
                              symbols.insert(symbol).inserted else {
                            throw file.error(0, "invalid or duplicate async protocol default")
                        }
                    }
                }
                if let methods = item.errorMethods {
                    guard !methods.isEmpty, !declaresType("Error"), !item.bases.contains("AnyObject") else {
                        throw file.error(0, "invalid Error method list")
                    }
                    for ordinal in methods {
                        guard item.requirements.indices.contains(ordinal),
                              let symbol = item.requirements[ordinal].errorSymbol(module: name, owner: item.name),
                              symbols.insert(symbol).inserted else {
                            throw file.error(0, "invalid or duplicate protocol Error method")
                        }
                    }
                }
                if let methods = item.stringMethods {
                    guard !methods.isEmpty else { throw file.error(0, "empty protocol String method list") }
                    for method in methods {
                        guard let symbol = item.stringSymbol(method, module: name),
                              symbols.insert(symbol).inserted else {
                            throw file.error(0, "invalid or duplicate protocol String method")
                        }
                    }
                }
                if let ordinals = item.forwardingMethods {
                    guard !ordinals.isEmpty, !item.bases.contains("AnyObject") else {
                        throw file.error(0, "invalid protocol forwarding defaults")
                    }
                    for ordinal in ordinals {
                        guard item.requirements.indices.contains(ordinal),
                              let symbol = item.requirements[ordinal].forwardSymbol(module: name, owner: item.name),
                              symbols.insert(symbol).inserted else {
                            throw file.error(0, "invalid or duplicate protocol forwarding default")
                        }
                    }
                }
                if let methods = item.defaultMethods {
                    guard !methods.isEmpty else { throw file.error(0, "empty protocol default list") }
                    for method in methods {
                        guard let req = item.defaultRequirement(method),
                              let symbol = SwiftSymbol.protocolDefault(module: name, owner: item.name,
                                                                      method: method, result: req.result, getter: req.getter),
                              symbols.insert(symbol).inserted else {
                            throw file.error(0, "invalid or duplicate protocol default '\(method)'")
                        }
                    }
                }
            }
        }
        var classOrigins = Dictionary(uniqueKeysWithValues: (rootClasses ?? []).map { ($0.name, name) })
        for fn in exports {
            if let classes = fn.classModules {
                if let owner = fn.classOwner {
                    guard let item = rootClasses?.first(where: { $0.name == owner }),
                          item.staticInstances?.contains(fn.name) != true,
                          !item.fields.contains(where: { $0.name == fn.name }),
                          classes[owner] == name, RootClass.accepts(fn.name) else {
                        throw file.error(0, "invalid class method '\(fn.qualifiedName)'")
                    }
                }
                for (type, origin) in classes {
                    guard isIdentifier(origin), isIdentifier(type), origin != "Swift", origin != "_", origin != type,
                          !["String", "Optional", "Array", "Dictionary", "Swift"].contains(type),
                          RootClass.accepts(type), Scalar.resolve(type, .arm64(.linux)) == nil,
                          fn.parameters.contains(type) || fn.result == type || fn.classOwner == type,
                          classOrigins[type] == origin || (origin != name && classOrigins[type] == nil && !owners.contains(type))
                    else { throw file.error(0, "invalid class origin '\(type)'") }
                    classOrigins[type] = origin
                }
                guard SwiftSymbol.encode(module: name, enumOwner: nil, name: fn.name, labels: fn.labels,
                                         parameters: fn.parameters, result: fn.result, instance: fn.classOwner != nil,
                                         classes: classes, throwing: fn.throwing == true, classOwner: fn.classOwner) == fn.symbol else {
                    throw file.error(0, "invalid class function symbol '\(fn.name)'")
                }
            }
            if let bound = fn.classBound, !bound || fn.borrowedProtocol == nil {
                throw file.error(0, "invalid class-bound export '\(fn.name)'")
            }
            if let isolated = fn.mainActor, !isolated || (fn.borrowedProtocol == nil && fn.isolatedText != true) {
                throw file.error(0, "invalid @MainActor export '\(fn.name)'")
            }
            if let owner = fn.borrowedProtocol {
                guard let decl = protocols?.first(where: { $0.name == owner }),
                      !decl.mainActor || fn.mainActor == true,
                      decl.bases.contains("AnyObject") == (fn.classBound == true),
                      decl.requirements.contains(where: { $0.getter && $0.result == "Bool" }),
                      SwiftSymbol.function(module: name, name: fn.name, labels: fn.labels,
                                           parameters: fn.parameters, result: fn.result) == fn.symbol else {
                    throw file.error(0, "invalid borrowed protocol export '\(fn.name)'")
                }
            }
            if fn.isolatedText != nil {
                guard let owner = fn.enumOwner, RootClass.accepts(owner),
                      !["MainActor", "_Concurrency", "String", "Optional"].contains(where: declaresType),
                      let stem = SwiftSymbol.enumProperty(module: name, name: owner, property: fn.name),
                      fn.symbol == stem + "SSSgvgZ", symbols.insert(stem + "SSSgvsZ").inserted else {
                    throw file.error(0, "invalid isolated String? property")
                }
            }
            if let stored = fn.storedText {
                guard stored, platform == .linux, let owner = fn.enumOwner, fn.parameters.isEmpty, fn.labels.isEmpty,
                      fn.symbol == SwiftSymbol.storedText(module: name, owner: owner, property: fn.name, result: fn.result)
                else { throw file.error(0, "invalid stored String or [String] export") }
            }
            guard fn.signature(on: platform) != nil, names.insert(fn.qualifiedName).inserted,
                  fn.enumOwner.map({ isIdentifier($0) && $0 != "_" }) ?? true,
                  symbols.insert(fn.symbol).inserted else {
                throw file.error(0, "invalid or duplicate scalar export '\(fn.name)' in \(name)")
            }
        }
    }

    /// Declarations for a stock Swift consumer. No implementation or thunk
    /// is generated by that compiler. Calls resolve to the FTLS object.
    public func swiftDeclarations() throws -> String {
        try validate()
        let classes = Set(exports.flatMap { $0.classModules?.keys.map { $0 } ?? [] })
        func spelling(_ type: String) -> String {
            if type == "any Error" && !classes.isEmpty { return "any Swift.Error" }
            if classes.contains(type) { return "`\(type)`" }
            if type.hasPrefix("any ") { return "any `\(type.dropFirst(4))`" }
            if let (first, second) = SwiftSymbol.optionalStringPair(type) {
                return "(`\(first)`: Swift.String, `\(second)`: Swift.String)?"
            }
            if type.hasSuffix("?") { return spelling(String(type.dropLast())) + "?" }
            if type == "[String:String]" { return "[Swift.String: Swift.String]" }
            if let element = ArrayElement(rawValue: type) { return "[Swift." + element.type.name + "]" }
            return "Swift." + type
        }
        var text = "// FTLS scalar declarations for \(name)\n"
        let origins = Set(exports.flatMap { $0.classModules?.values.map { $0 } ?? [] })
            .union((wordRecords ?? []).flatMap { $0.tags.compactMap(\.definingModule) })
            .union((wordRecords ?? []).flatMap { $0.children.compactMap(\.definingModule) })
        for origin in origins.sorted() where origin != name { text += "import \(origin)\n" }
        if wordRecords?.contains(where: { $0.dateMask != nil }) == true { text += "import FoundationEssentials\n" }
        for label in integerLabels ?? [] {
            text += "extension Swift.FixedWidthInteger { public init(`\(label)` value: Swift.Double) }\n"
        }
        if actorNamespaces != nil || rootClasses?.contains(where: { $0.mainActor == true }) == true ||
            exports.contains(where: { $0.mainActor == true }) ||
            protocols?.contains(where: { $0.mainActor || $0.hasCallbacks || $0.requirements.contains(where: \.isAsync) }) == true {
            text += "import _Concurrency\n"
        }
        for item in protocols ?? [] { text += item.declaration }
        for item in actorNamespaces ?? [] {
            text += "@_Concurrency.MainActor public enum `\(item.name)` {\n"
            for property in item.properties {
                let type: String
                switch property.kind {
                case .string: type = "Swift.String"
                case .boolean: type = "Swift.Bool"
                case .existential(let name): type = "(any `\(name)`)?"
                case .callback:
                    let sendable = item.sendableCallbacks == true ? "@Sendable " : ""
                    type = "(@_Concurrency.MainActor \(sendable)() -> Swift.Void)?"
                }
                // This is stored. Printing a computed property here makes
                // clients materialize a temporary for inout, losing the
                // access that must stay live across the call.
                text += "  @_hasInitialValue public static var `\(property.name)`: \(type)\n"
            }
            text += "}\n"
            // Stock Swift serializes the inferred global-actor conformance.
            // Interface imports do not infer it again.
            text += "extension `\(item.name)` : Swift.Sendable {}\n"
        }
        for fn in actorInstallers ?? [] {
            guard let owner = actorNamespaces?.first(where: { $0.name == fn.owner }),
                  let fields = fn.fields(in: owner) else {
                throw SourceFile(name: name, source: "").error(0, "unknown isolated function owner")
            }
            var arguments: [String] = []
            for (i, input) in fn.inputs.enumerated() {
                let label = input.label == "_" ? "_" : "`\(input.label)`"
                let type: String
                switch fields[i].kind {
                case .string: type = "Swift.String" + (input.defaulted ? " = \"\"" : "")
                case .existential(let name):
                    type = input.inject ? "any `\(name)`" : "(any `\(name)`)?" + (input.defaulted ? " = nil" : "")
                default: throw SourceFile(name: name, source: "").error(0, "invalid isolated assignment")
                }
                arguments.append("\(label) p\(i): \(type)")
            }
            text += "@_Concurrency.MainActor public func `\(fn.name)`(\(arguments.joined(separator: ", ")))\n"
        }
        for item in rootClasses ?? [] {
            if item.mainActor == true { text += "@_Concurrency.MainActor " }
            let storage = item.fields
            let types = storage.map {
                if let type = $0.callbackInput { return "((`\(type)`) -> Swift.Void)?" }
                if $0.isCallback { return "(() -> Swift.Void)?" }
                if let type = $0.optionalRecord { return "`\(type)`?" }
                return $0.type == "Int" || $0.isText ? "Swift.\($0.type)" : "`\($0.type)`" }
            text += "final public class `\(item.name)` {\n"
            for name in item.staticInstances ?? [] {
                text += "  public static let `\(name)`: `\(item.name)`\n"
            }
            for (i, field) in storage.enumerated() {
                let binding = field.mutable ? "var" : "let"
                let accessLevel = item.privateFields?.contains(field.name) == true ? "private" : "public"
                // A get-only declaration alone describes a computed property.
                // Stock clients need the slot when addressing later fields.
                let restricted = item.privateSetters?.contains(field.name) == true
                let observed = item.observedField == field.name
                let storage = restricted || observed ? "@_hasStorage " : ""
                let access = restricted ? " { get }" : observed ? " { get set }" : ""
                text += "  \(storage)final \(accessLevel) \(binding) `\(field.name)`: \(types[i])\(access)\n"
            }
            let params = item.parameters.enumerated().map { i, param in
                let label = param.label == "_" ? "_" : "`\(param.label)`"
                let name = item.hasLayout ? "p\(i)" : "value"
                return "\(label) \(name): \(types[param.field])"
            }
            text += "  public init(\(params.joined(separator: ", ")))\n"
            for method in exports where method.classOwner == item.name { text += declaration(method, member: true) }
            text += "  deinit\n}\n"
            if item.mainActor == true { text += "extension `\(item.name)` : Swift.Sendable {}\n" }
        }
        for item in unions ?? [] { text += item.declarations }
        for record in wordRecords ?? [] {
            text += record.declarations
            for member in record.members ?? [] where member.arrayExtension {
                text += "extension Swift.Array where Element == `\(record.name)` {\n"
                text += member.declaration(owner: record.name) + "}\n"
            }
        }
        for item in rawEnums ?? [] {
            // Interface-only clients can import resiliently. Concrete
            // entry points require a direct byte receiver in either mode.
            text += "@frozen public enum `\(item.name)` : Swift.String, Swift.Hashable"
            if item.sendable { text += ", Swift.Sendable" }
            if item.codable { text += ", Swift.Codable" }
            if item.iterable { text += ", Swift.CaseIterable" }
            text += " {\n"
            for name in item.cases { text += "  case `\(name)`\n" }
            text += "  public init?(rawValue: Swift.String)\n"
            for label in item.stringInitializers ?? [] {
                text += "  public init?(`\(label)`: Swift.String)\n"
            }
            if item.customDecoder == true { text += "  public init(from decoder: any Swift.Decoder) throws\n" }
            text += "  public typealias RawValue = Swift.String\n"
            if item.iterable {
                text += "  public typealias AllCases = [`\(item.name)`]\n"
                text += "  public static var allCases: [`\(item.name)`] { get }\n"
            }
            text += "  public var rawValue: Swift.String { get }\n"
            for member in item.members ?? [] {
                if member.typeProperty == .stored {
                    text += "  public static let `\(member.name)`: Swift.String\n"
                } else if member.typeProperty == .computed {
                    text += "  public static var `\(member.name)`: [Swift.String] { get }\n"
                } else if member.getter {
                    text += "  public var `\(member.name)`: \(spelling(member.result)) { get }\n"
                } else {
                    let args = member.parameters.enumerated().map { i, type in
                        let label = member.labels[i] == "_" ? "_" : "`\(member.labels[i])`"
                        return "\(label) p\(i): \(spelling(type))"
                    }.joined(separator: ", ")
                    let modifier = member.typeMethod == true ? "static " : ""
                    text += "  public \(modifier)func `\(member.name)`(\(args)) -> \(spelling(member.result))\n"
                }
            }
            text += "}\n"
            text += "extension `\(item.name)` : Swift.RawRepresentable {}\n"
        }
        var emitted: Set<String> = []
        func declaration(_ fn: Export, member: Bool) -> String {
            if fn.isolatedText == true {
                return "  @_Concurrency.MainActor public static var `\(fn.name)`: Swift.String? { get set }\n"
            }
            if fn.storedText == true { return "  public static let `\(fn.name)`: \(spelling(fn.result))\n" }
            let args = fn.parameters.enumerated().map { i, type in
                let label = fn.labels[i] == "_" ? "_" : "`\(fn.labels[i])`"
                return "\(label) p\(i): \(spelling(type))"
            }.joined(separator: ", ")
            let prefix = member ? "  " : ""
            let modifier = fn.classOwner != nil ? "final " : member ? "static " : ""
            let isolation = fn.mainActor == true ? "@_Concurrency.MainActor " : ""
            let effect = fn.throwing == true ? " throws" : ""
            let symbol = fn.classOwner == nil ? prefix + "@_silgen_name(\"\(fn.symbol)\")\n" : ""
            return symbol +
                prefix + isolation + "public \(modifier)func `\(fn.name)`(\(args))\(effect) -> \(spelling(fn.result))\n"
        }
        for fn in exports where fn.classOwner == nil {
            if let owner = fn.enumOwner {
                guard emitted.insert(owner).inserted else { continue }
                text += "public enum `\(owner)` {\n"
                for method in exports where method.enumOwner == owner { text += declaration(method, member: true) }
                text += "}\n"
            } else {
                text += declaration(fn, member: false)
            }
        }
        return text
    }
}

func isNameByte(_ b: UInt8) -> Bool {
    b == 95 || (65...90).contains(b) || (97...122).contains(b) || (48...57).contains(b)
}

func isIdentifier(_ name: String) -> Bool {
    guard let b = name.utf8.first, !(48...57).contains(b) else { return false }
    return name.utf8.allSatisfy(isNameByte)
}

extension ProtocolDecl.Requirement {
    var asyncStringMethod: Bool {
        !getter && isAsync && isThrowing && callbackProperty == nil && result == "String" &&
            (1...4).contains(parameters.count) && parameters.allSatisfy { $0.callback == nil } &&
            parameters.dropLast().allSatisfy { $0.type == "String" } &&
            (parameters.last?.type == "String" || parameters.last?.type == "[String:String]")
    }

    func asyncSymbol(module: String, owner: String) -> String? {
        guard asyncStringMethod else { return nil }
        return SwiftSymbol.encode(module: module, enumOwner: nil, name: name, labels: parameters.map(\.label),
                                  parameters: parameters.map(\.type), result: result, instance: true,
                                  protocolOwner: owner, throwing: true, asynchronous: true)
    }

    var errorMethod: Bool {
        !getter && !isAsync && !isThrowing && callbackProperty == nil &&
            (result == "Int?" || result == "String?") && parameters.count == 1 &&
            parameters[0].callback == nil && (parameters[0].type == "Error" || parameters[0].type == "any Error")
    }

    func errorSymbol(module: String, owner: String) -> String? {
        guard errorMethod else { return nil }
        return SwiftSymbol.encode(module: module, enumOwner: nil, name: name, labels: [parameters[0].label],
                                  parameters: ["any Error"], result: result, instance: true, protocolOwner: owner)
    }

    var stringMethod: Bool {
        !getter && !isAsync && !isThrowing && callbackProperty == nil &&
            (result == "String" || result == "Void") && (1...3).contains(parameters.count) &&
            parameters.allSatisfy { $0.callback == nil && $0.type == "String" }
    }

    // No stack, indirect, floating or owned parameters. Reserve the last
    // two argument registers for the metadata and witness table.
    var forwardWords: Int? {
        guard !getter, !isAsync, !isThrowing, !parameters.isEmpty,
              ["Int", "Bool", "Int32"].contains(result) else { return nil }
        var words = 0
        for p in parameters {
            guard p.callback == nil else { return nil }
            switch p.type {
            case "String": words += 2
            case "Int", "Bool", "[String:String]": words += 1
            default: return nil
            }
        }
        return words <= 6 ? words : nil
    }

    func forwardSymbol(module: String, owner: String) -> String? {
        guard forwardWords != nil, parameters.count > 1 else { return nil }
        return SwiftSymbol.encode(module: module, enumOwner: nil, name: name, labels: parameters.map(\.label),
                                  parameters: parameters.map(\.type), result: result, instance: true, protocolOwner: owner)
    }
}

extension ProtocolDecl {
    /// The two generic context words follow up to three borrowed Strings.
    /// Keep extension-only methods separate from the protocol descriptor.
    func stringSymbol(_ method: Requirement, module: String) -> String? {
        guard !bases.contains("AnyObject"), method.stringMethod,
              method.parameters.allSatisfy({ isIdentifier($0.name) && $0.name != "_" && $0.name != "self" }),
              Set(method.parameters.map(\.name)).count == method.parameters.count else { return nil }
        let labels = method.parameters.map(\.label)
        for req in requirements where req.name == method.name && req.parameters.map(\.label) == labels {
            guard req.stringMethod && req.result == method.result else { return nil }
        }
        return SwiftSymbol.encode(module: module, enumOwner: nil, name: method.name, labels: labels,
                                  parameters: method.parameters.map(\.type), result: method.result,
                                  instance: true, protocolOwner: name)
    }
}

private extension ProtocolDecl {
    func defaultRequirement(_ method: String) -> Requirement? {
        requirements.first {
            $0.name == method && $0.parameters.isEmpty && $0.callbackProperty == nil && !$0.isAsync && !$0.isThrowing
        }
    }

    static let builtins: Set<String> = ["Bool", "String", "Double", "Float", "Int", "Int32", "Int64", "UInt", "UInt32", "UInt64"]

    /// Check decoded interfaces as well as parsed declarations. Only known
    /// types and validated identifiers reach a textual Swift interface.
    func valid(types: Set<String>, protocols: Set<String>) -> Bool {
        func identifier(_ value: String) -> Bool { value != "_" && isIdentifier(value) }
        func declared(_ type: String) -> Bool {
            Self.builtins.contains(type) || (identifier(type) && types.contains(type))
        }
        func known(_ type: String) -> Bool {
            let base = type.hasSuffix("?") ? String(type.dropLast()) : type
            let element = base.hasPrefix("[") && base.hasSuffix("]") ? String(base.dropFirst().dropLast()) : base
            return declared(element)
        }
        guard identifier(name), !requirements.isEmpty, Set(bases).count == bases.count,
              bases.allSatisfy({ $0 == "Sendable" || $0 == "AnyObject" }) else { return false }
        var signatures = Set<String>()
        for req in requirements {
            let existential = req.result.hasPrefix("any ") && protocols.contains(String(req.result.dropFirst(4)))
            guard identifier(req.name), req.result == "Void" || known(req.result) || existential,
                  !req.getter || (req.parameters.isEmpty && !req.isAsync && !req.isThrowing),
                  Set(req.parameters.map(\.name)).count == req.parameters.count else { return false }
            if let property = req.callbackProperty {
                let callback = property.callback
                guard req.getter, req.result == "Void", callback.mainActor || callback.sendable,
                      callback.inputs.allSatisfy(known) else { return false }
            } else if req.getter && req.result == "Void" { return false }
            var signature = req.name
            for p in req.parameters {
                guard isIdentifier(p.label), identifier(p.name) else { return false }
                signature += "/" + p.label + ":"
                if let callback = p.callback {
                    guard p.type == "Void", callback.sendable, callback.inputs.allSatisfy(known) else { return false }
                    signature += "(" + callback.inputs.joined(separator: ",") + ")->"
                } else if p.type.hasPrefix("[") && p.type.hasSuffix("?]") {
                    guard declared(String(p.type.dropFirst().dropLast(2))) else { return false }
                } else if errorMethods != nil && req.errorMethod {
                    signature += "any Error"
                    continue
                } else if p.type != "[String:String]" && !known(p.type) { return false }
                signature += p.type
            }
            guard signatures.insert(signature).inserted else { return false }
        }
        return true
    }

    var declaration: String {
        func type(_ name: String) -> String {
            if errorMethods != nil, name == "Error" || name == "any Error" { return "any Swift.Error" }
            if name.hasPrefix("any ") { return "any `\(name.dropFirst(4))`" }
            if name == "[String:String]" { return "[Swift.String: Swift.String]" }
            if name.hasSuffix("?") { return type(String(name.dropLast())) + "?" }
            if name.first == "[" { return "[" + type(String(name.dropFirst().dropLast())) + "]" }
            return Self.builtins.contains(name) ? "Swift." + name : "`\(name)`"
        }
        func signature(_ callback: Callback) -> String {
            let actor = callback.mainActor ? "@_Concurrency.MainActor " : ""
            let sendable = callback.sendable ? "@Sendable " : ""
            let inputs = callback.inputs.map(type).joined(separator: ", ")
            return actor + sendable + "(" + inputs + ") -> Swift.Void"
        }
        let isolation = mainActor ? "@_Concurrency.MainActor " : ""
        var text = isolation + "public protocol `\(name)`"
        if !bases.isEmpty { text += " : " + bases.map { $0 == "AnyObject" ? $0 : "Swift.Sendable" }.joined(separator: ", ") }
        text += " {\n"
        for req in requirements {
            text += "  " + isolation
            if let property = req.callbackProperty {
                let access = property.settable ? "get set" : "get"
                text += "var `\(req.name)`: (\(signature(property.callback)))? { \(access) }\n"
                continue
            }
            if req.getter {
                text += "var `\(req.name)`: \(type(req.result)) { get }\n"
                continue
            }
            let parameters = req.parameters.map { p in
                let label = p.label == "_" ? "_" : "`\(p.label)`"
                let local = p.label == p.name ? "" : " `\(p.name)`"
                if let callback = p.callback {
                    return label + local + ": @escaping " + signature(callback)
                }
                return label + local + ": " + type(p.type)
            }
            text += "func `\(req.name)`(" + parameters.joined(separator: ", ") + ")"
            if req.isAsync { text += " async" }
            if req.isThrowing { text += " throws" }
            if req.result != "Void" { text += " -> " + type(req.result) }
            text += "\n"
        }
        text += "}\n"
        let ordinals = (forwardingMethods ?? []) + (errorMethods ?? []) + (asyncMethods ?? [])
        let methods = ordinals.map { requirements[$0] } + (stringMethods ?? [])
        if !methods.isEmpty {
            text += "extension `\(name)` {\n"
            for req in methods {
                let parameters = req.parameters.map { p in
                    let label = p.label == "_" ? "_" : "`\(p.label)`"
                    let local = p.label == p.name ? "" : " `\(p.name)`"
                    return label + local + ": " + type(p.type)
                }
                text += "  " + isolation + "public func `\(req.name)`(" + parameters.joined(separator: ", ") + ")"
                if req.isAsync { text += " async throws" }
                if req.result != "Void" { text += " -> " + type(req.result) }
                text += "\n"
            }
            text += "}\n"
        }
        if let methods = defaultMethods {
            text += "extension `\(name)` {\n"
            for method in methods {
                guard let req = defaultRequirement(method) else { continue }
                if req.getter {
                    text += "  " + isolation + "public var `\(method)`: \(type(req.result)) { get }\n"
                    continue
                }
                text += "  " + isolation + "public func `\(method)`()"
                if req.result != "Void" { text += " -> " + type(req.result) }
                text += "\n"
            }
            text += "}\n"
        }
        return text
    }
}

extension FileTree {
    /// Collect the literal value without treating a CGFloat as a Double
    /// in general expressions. Only the native ABI knows its representation.
    mutating func collectNamespaceConstants() throws {
        for id in enumerations where children(id).isEmpty {
            let owner = text(id)
            guard !owner.contains("."), !publicNominals.contains(owner), !privateNominals.contains(owner),
                  !inheritances.contains(where: { text($0) == owner }) else { continue }
            var fields = staticProperties.filter { $0.owner == owner }
            let members = functions.filter { $0.owner == owner }
            guard fields.contains(where: { $0.type == "CGFloat" || $0.type == "Double" }) ||
                members.contains(where: { storedGetterOffsets.contains($0.offset) &&
                    ($0.result == "CGFloat" || $0.result == "Double") }) else { continue }
            guard members.allSatisfy({ $0.kind == .typeGetter && storedGetterOffsets.contains($0.offset)
                && children($0.body).count == 1 }) else {
                throw file.error(Int(self[id].offset), "expected an enum with only stored scalar constants")
            }
            for fn in members {
                fields.append(.init(owner: owner, name: fn.name, isPublic: fn.isPublic, type: fn.result,
                                    offset: fn.offset, value: children(fn.body).first!))
            }
            guard !fields.isEmpty, fields.allSatisfy({
                !$0.isPublic && restrictions[$0.offset] == nil &&
                    ($0.type == "Double" || $0.type == "CGFloat") &&
                    (self[$0.value].kind == .integer || self[$0.value].kind == .floating)
            }) else {
                throw file.error(Int(self[id].offset), "expected internal Double or CGFloat literal constants")
            }
            constantNamespaces[owner] = fields.sorted { $0.offset < $1.offset }
            functions.removeAll { $0.owner == owner }
            staticProperties.removeAll { $0.owner == owner }
        }
    }
}

extension Index {
    private func constants(_ fields: [FileTree.StaticProperty], in tree: FileTree,
                           module: NativeModule, trees: [FileTree]) throws -> [EnumDescriptor.Constant] {
        let imports = Set(tree.moduleImports.map(tree.text))
        var used = Set<String>()
        return try fields.map { field in
            guard target == .arm64(.linux), module.runtime, !module.enumBodies,
                  !trees.contains(where: { $0.functions.contains(where: { $0.owner == field.owner }) }),
                  let type = field.type, isIdentifier(field.name), field.name != "_",
                  used.insert(field.name).inserted,
                  let stem = SwiftSymbol.namespaceConstant(module: module.name, owner: field.owner,
                                                           property: field.name, type: type) else {
                throw tree.file.error(field.offset, "unsupported or duplicate namespace constant '\(field.name)'")
            }
            let localType = trees.contains { source in
                source.records.contains { $0.name == type } || source.enumerations.contains { source.text($0) == type } ||
                source.aliases.contains { source.text($0) == type } || source.rootClasses.contains { $0.name == type } ||
                source.protocols.contains { $0.name == type }
            }
            guard !localType, !module.dependencies.contains(where: { imports.contains($0.name) && $0.declaresType(type) }),
                  type == "Double" || tree.importsFoundation || imports.contains("SwiftUI") else {
                throw tree.file.error(field.offset, "expected an unshadowed imported '\(type)'")
            }
            let literal = tree.text(field.value)
            guard literal.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
                  let value = Double(literal), value.isFinite, value <= 9_007_199_254_740_991 else {
                throw tree.file.error(Int(tree[field.value].offset), "expected a bounded decimal constant")
            }
            return EnumDescriptor.Constant(stem: stem, bits: value.bitPattern)
        }
    }

    mutating func publish(_ module: NativeModule, trees: [FileTree]) throws {
        guard case .arm64(let platform) = target else {
            throw SourceFile(name: module.name, source: "").error(0, "native modules require ARM64")
        }
        let prefix = "ftls1_\(module.name.utf8.count)_\(module.name)_"
        var exports: [ModuleInterface.Export] = []
        if let values { exports += values.textForwards.map(\.item) }
        var rawEnums: [ModuleInterface.RawEnum] = []
        var unions: [UnionLayout] = []
        var wordRecords: [WordRecord] = []
        var factories: [String: [String]] = [:]
        var flagGetters: [String: [String]] = [:]
        var recordMembers: [String: [WordRecord.Member]] = [:]
        var projections: [String: [WordRecord.Projection]] = [:]
        var unionMembers: [String: [UnionEntry]] = [:]
        var constructors: [String: [String]] = [:]
        var decoders = Set<String>()
        var enumMembers: [String: [ModuleInterface.RawEnum.Member]] = [:]
        var initializers: Set<String> = []
        var slot = 0
        var protocols = trees.flatMap(\.protocols)
        let protocolIndices = Dictionary(uniqueKeysWithValues: protocols.indices.map { (protocols[$0].name, $0) })
        let namespaces = Set(trees.flatMap(\.publicNamespaces))
        var actorNamespaces: [ActorNamespace] = []
        var actorInstallers: [ActorInstaller] = []
        let isolated = Set(trees.flatMap { $0.actorNamespaces.map(\.name) })
        for tree in trees {
            if !isolated.isEmpty, let member = tree.functions.first(where: { isolated.contains($0.owner) }) {
                throw tree.file.error(member.offset, "unsupported extension of an isolated namespace")
            }
            for var item in tree.actorNamespaces {
                guard platform == .linux, module.runtime, !module.enumBodies,
                      values?.resolve("MainActor", file: tree.file.name) == nil,
                      !module.dependencies.contains(where: { dep in
                          tree.moduleImports.contains { tree.text($0) == dep.name } &&
                              ["MainActor", "String", "Bool", "Void"].contains(where: dep.declaresType)
                      }) else {
                    throw tree.file.error(0, "isolated namespaces require unshadowed Swift types and the Linux runtime")
                }
                if item.properties.contains(where: { $0.kind == .callback }) {
                    item.sendableCallbacks = module.swiftVersion == 6
                }
                actorNamespaces.append(item)
                byteEnums.append(EnumDescriptor(name: item.name, cases: [], source: tree.file.name, exported: true))
            }
            if module.enumBodies {
                let owners = Set(tree.enumerations.map(tree.text))
                guard !owners.isEmpty, tree.records.isEmpty, tree.aliases.isEmpty,
                      tree.functions.allSatisfy({ owners.contains($0.owner)
                          && [.method, .getter, .typeGetter].contains($0.kind) }) else {
                    throw tree.file.error(0, "expected enum methods and getters only")
                }
            } else if let offset = tree.publicTypeOffset {
                throw tree.file.error(offset, "exporting nominal types and aliases is unsupported")
            }
            if !module.enumBodies {
                for record in tree.records where tree.publicNominals.contains(record.name) {
                    guard let abi = values?.wordRecords[record.name] else {
                        throw tree.file.error(record.offset, "unsupported public struct '\(record.name)'")
                    }
                    wordRecords.append(abi)
                }
                for id in tree.enumerations {
                    let name = tree.text(id)
                    guard !namespaces.contains(name) else { continue }
                    if let pair = values?.pairEnums[name] {
                        byteEnums.append(EnumDescriptor(name: name, cases: tree.children(id).map(tree.text),
                                                        source: tree.file.name, pair: pair))
                        continue
                    }
                    if let strings = values?.stringCases[name] {
                        byteEnums.append(EnumDescriptor(name: name, cases: tree.children(id).map(tree.text),
                                                        source: tree.file.name, strings: strings))
                        continue
                    }
                    if let fields = tree.constantNamespaces[name] {
                        let storage = try constants(fields, in: tree, module: module, trees: trees)
                        byteEnums.append(EnumDescriptor(name: name, cases: [], source: tree.file.name, constants: storage))
                        continue
                    }
                    let cases = tree.children(id)
                    let nested = values?.isNestedFieldType(name) == true
                    let visible = tree.publicNominals.contains(name) && (nested || !name.contains("."))
                    if visible, let layout = values?.nativeUnions[name]?.layout ?? values?.stringErrors[name] {
                        unions.append(layout)
                        byteEnums.append(EnumDescriptor(name: name, cases: layout.cases, source: tree.file.name,
                                                        exported: true, union: layout))
                        continue
                    }
                    let raw = tree.stringRawValues[id]
                    guard platform == .linux, module.runtime,
                          (nested || isIdentifier(name)), SwiftSymbol.enumContext(module: module.name, name: name) != nil,
                          (2...256).contains(cases.count), cases.allSatisfy({ tree.children($0).isEmpty }),
                          !visible || raw != nil || nested else {
                        if visible { throw tree.file.error(Int(tree[id].offset), "unsupported public enum '\(name)'") }
                        continue
                    }
                    let bases = tree.inheritances.first { tree.text($0) == name }.map { tree.children($0).map(tree.text) } ?? []
                    if raw != nil, bases.first != "String" ||
                        SwiftSymbol.enumProperty(module: module.name, name: name, property: "rawValue") == nil {
                        throw tree.file.error(Int(tree[id].offset), "unsupported String enum declaration '\(name)'")
                    }
                    let iterable = tree.caseIterableEnums.contains(id)
                    if iterable, SwiftSymbol.enumProperty(module: module.name, name: name, property: "allCases") == nil {
                        throw tree.file.error(Int(tree[id].offset), "unsupported allCases symbol for '\(name)'")
                    }
                    let codable = bases.contains("Codable")
                    let labels = cases.map(tree.text)
                    byteEnums.append(EnumDescriptor(name: name, cases: labels, rawValues: raw, iterable: iterable,
                                                    source: tree.file.name, exported: visible, codable: codable))
                    if visible, !nested, let raw {
                        rawEnums.append(.init(name: name, cases: labels, values: raw, iterable: iterable,
                                              codable: codable, sendable: bases.contains("Sendable")))
                    }
                }
            }
            for fn in tree.functions {
                defer { slot += 1 }
                if fn.kind == .finalMethod, fn.name == "didSet.body" {
                    declarations[slot].linkName = prefix + "observer_\(fn.owner)"
                    declarations[slot].hidden = true
                    continue
                }
                if let predicate = values?.functions[slot].importedPredicate {
                    declarations[slot].linkName = predicate.symbol
                    declarations[slot].hidden = true
                    continue
                }
                if let plan = values?.functions[slot].installer {
                    declarations[slot].linkName = plan.symbol
                    actorInstallers.append(plan.declaration)
                    continue
                }
                if fn.kind == .deinitializer {
                    declarations[slot].linkName = prefix + "deinit_\(fn.owner)"
                    declarations[slot].hidden = true
                    continue
                }
                if let i = protocolIndices[fn.owner] {
                    if let plan = values?.functions[slot].asyncForward {
                        let req = protocols[i].requirements[plan.requirement]
                        guard let symbol = req.asyncSymbol(module: module.name, owner: fn.owner) else {
                            throw tree.file.error(fn.offset, "unsupported async protocol default")
                        }
                        declarations[slot].linkName = symbol
                        if protocols[i].asyncMethods == nil { protocols[i].asyncMethods = [] }
                        protocols[i].asyncMethods?.append(plan.requirement)
                        continue
                    }
                    if let ordinal = values?.functions[slot].errorRequirement {
                        let requirement = protocols[i].requirements[ordinal]
                        guard let symbol = requirement.errorSymbol(module: module.name, owner: fn.owner) else {
                            throw tree.file.error(fn.offset, "unsupported protocol Error method")
                        }
                        declarations[slot].linkName = symbol
                        if protocols[i].errorMethods == nil { protocols[i].errorMethods = [] }
                        protocols[i].errorMethods?.append(ordinal)
                        continue
                    }
                    if let method = values?.functions[slot].stringExtension?.method {
                        guard let symbol = protocols[i].stringSymbol(method, module: module.name) else {
                            throw tree.file.error(fn.offset, "unsupported protocol String method '\(fn.name)'")
                        }
                        declarations[slot].linkName = symbol
                        if protocols[i].stringMethods == nil { protocols[i].stringMethods = [] }
                        protocols[i].stringMethods?.append(method)
                        continue
                    }
                    if let forward = values?.functions[slot].forward {
                        let req = protocols[i].requirements[forward.requirement]
                        guard let symbol = req.forwardSymbol(module: module.name, owner: fn.owner) else {
                            throw tree.file.error(fn.offset, "unsupported protocol forwarding symbol")
                        }
                        declarations[slot].linkName = symbol
                        if protocols[i].forwardingMethods == nil { protocols[i].forwardingMethods = [] }
                        protocols[i].forwardingMethods?.append(forward.requirement)
                        continue
                    }
                    guard let requirement = protocols[i].defaultRequirement(fn.name),
                          requirement.result == fn.result, requirement.getter == (fn.kind == .getter),
                          let symbol = SwiftSymbol.protocolDefault(module: module.name, owner: fn.owner,
                                                                  method: fn.name, result: fn.result, getter: requirement.getter) else {
                        throw tree.file.error(fn.offset, "unsupported or unmatched protocol default '\(fn.name)'")
                    }
                    declarations[slot].linkName = symbol
                    if protocols[i].defaultMethods == nil { protocols[i].defaultMethods = [] }
                    protocols[i].defaultMethods?.append(fn.name)
                    continue
                }
                if fn.name == "==", let info = values?.functions[slot], let type = info.parameters.first?.type,
                   info.parameters.map(\.type) == [type, type],
                   values?.nativeUnions[type.name] != nil || values?.stringErrors[type.name] != nil {
                    throw tree.file.error(fn.offset, "custom equality on a public payload enum is unsupported")
                }
                if let callable = values?.functions[slot], callable.owner == .fixedInteger {
                    guard let label = callable.parameters.first?.label,
                          let symbol = SwiftSymbol.integerInitializer(module: module.name, label: label) else {
                        throw tree.file.error(fn.offset, "unsupported integer initializer symbol")
                    }
                    declarations[slot].linkName = symbol + "_ftls"
                    continue
                }
                if let values, let owner = values.functions[slot].owner {
                    let item: String
                    if case .collection(let element, false) = owner { item = element }
                    else { item = fn.owner }
                    if values.wordRecords[item]?.stringPair == true,
                       let member = WordRecord.Member(pair: values.functions[slot], array: item != fn.owner),
                       let symbol = SwiftSymbol.recordMember(module: module.name, owner: item, member: member) {
                        recordMembers[item, default: []].append(member)
                        declarations[slot].recordMember = member
                        declarations[slot].linkName = symbol + "_ftls"
                        declarations[slot].signature.swiftTuple = member.form == .pairInit
                        declarations[slot].signature.nullableResult = member.form != .pairInit
                        continue
                    }
                }
                if let record = values?.wordRecords[fn.owner] {
                    let labels = fn.parameters.map { tree.children($0).dropFirst().first.map(tree.text) ?? "_" }
                    let signature = declarations[slot].signature
                    if fn.kind == .typeGetter, fn.isPublic, fn.result == "Int", record.integerDefault == fn.name,
                       tree.storedGetterOffsets.contains(fn.offset),
                       let base = SwiftSymbol.recordContext(module: module.name, name: fn.owner, member: fn.name) {
                        let member = WordRecord.Member(constant: fn.name)
                        recordMembers[record.name, default: []].append(member)
                        declarations[slot].linkName = base + "SivgZ_ftls"
                        declarations[slot].recordMember = member
                        continue
                    }
                    if let values, let member = WordRecord.Member(integerGetter: values.functions[slot], owner: record),
                       let symbol = SwiftSymbol.recordMember(module: module.name, owner: record.name, member: member) {
                        recordMembers[record.name, default: []].append(member)
                        declarations[slot].signature.swiftTuple = signature.resultCount > 1
                        declarations[slot].linkName = symbol + "_ftls"
                        declarations[slot].recordMember = member
                        continue
                    }
                    if let values, let member = WordRecord.Member(indirect: values.functions[slot], owner: record, records: values.wordRecords),
                       let symbol = SwiftSymbol.recordMember(module: module.name, owner: record.name, member: member) {
                        recordMembers[record.name, default: []].append(member)
                        if member.form == .directText {
                            declarations[slot].signature.swiftTuple = true
                            declarations[slot].linkName = symbol
                            continue
                        }
                        if member.form == .optionalText && record.directStringLists {
                            // The borrowed receiver already occupies x0...x3 in
                            // field order. Return nil with a zero object word.
                            declarations[slot].signature.nullableResult = true
                            declarations[slot].linkName = symbol
                            continue
                        }
                        declarations[slot].signature.swiftTuple = member.form == .staticString
                        declarations[slot].linkName = member.storedLiteral ? symbol : symbol + "_ftls"
                        declarations[slot].recordMember = member
                        continue
                    }
                    if fn.isPublic, let values,
                       let member = WordRecord.Member(values.functions[slot], record: record, records: values.wordRecords),
                       let symbol = SwiftSymbol.recordMember(module: module.name, owner: record.name, member: member) {
                        recordMembers[record.name, default: []].append(member)
                        if member.storedLiteral {
                            // Other primaries call the once-initialized getter.
                            declarations[slot].signature.swiftTuple = member.form == .staticString
                            declarations[slot].linkName = symbol
                            declarations[slot].recordMember = member
                        } else if member.directOptionalText {
                            declarations[slot].signature.nullableResult = true
                            declarations[slot].linkName = symbol
                        } else if member.wrapsReceiver || member.typeMember {
                            if member.form == .recordText || member.form == .renderText { declarations[slot].signature.swiftTuple = true }
                            if case .nestedText = member.form { declarations[slot].signature.swiftTuple = true }
                            declarations[slot].linkName = symbol + "_ftls"
                            declarations[slot].recordMember = member
                        } else {
                            declarations[slot].signature.swiftTuple = signature.resultCount > 1
                            declarations[slot].linkName = symbol
                        }
                        continue
                    }
                    if record.rawString == true || record.directPair || (record.directTagList && fn.kind == .typeGetter && tree.storedGetterOffsets.contains(fn.offset)), fn.isPublic, let info = values?.functions[slot],
                       let member = WordRecord.Member(info, owner: record.name),
                       let symbol = SwiftSymbol.recordMember(module: module.name, owner: record.name, member: member) {
                        recordMembers[record.name, default: []].append(member)
                        declarations[slot].signature.swiftTuple = signature.resultCount > 1
                        if !member.takesPair && member.enumType == nil && !tree.storedGetterOffsets.contains(fn.offset) {
                            declarations[slot].linkName = symbol
                        } else {
                            declarations[slot].linkName = symbol + "_ftls"
                            declarations[slot].recordMember = member
                        }
                        continue
                    }
                    if fn.isPublic, fn.kind == .typeMethod, !fn.isThrowing, record.parentName == nil,
                       record.supportsPayloadProjection, let info = values?.functions[slot],
                       info.result == .optional(.collection(fn.owner, keyed: false)), info.parameters.count == 1,
                       let argument = info.parameters.first, argument.defaultValue == nil, argument.label != "_",
                       case .record(let type) = argument.type, values?.nativeUnions[type] != nil {
                        let entry = WordRecord.Projection(name: fn.name, type: type, initializer: false, listLabel: argument.label)
                        guard let symbol = SwiftSymbol.projection(module: module.name, owner: fn.owner, entry: entry) else {
                            throw tree.file.error(fn.offset, "unsupported enum argument for array factory")
                        }
                        projections[fn.owner, default: []].append(entry)
                        declarations[slot].linkName = symbol + "_ftls"
                        declarations[slot].projection = entry
                        continue
                    }
                    if fn.isPublic || tree.restrictions[fn.offset] == nil,
                       let info = values?.functions[slot], record.supportsPayloadProjection, !fn.isThrowing,
                       fn.kind == .getter || (fn.kind == .initializer && labels.count == 1 &&
                           (fn.result == "Self?" || (fn.isPublic && fn.result == "Self" && record.usesTable)) &&
                           labels[0] != "_" && info.parameters[0].defaultValue == nil),
                       case .record(let type) = fn.kind == .getter ? info.result : info.parameters[0].type,
                       values?.nativeUnions[type] != nil {
                        let entry = WordRecord.Projection(name: fn.kind == .getter ? fn.name : labels[0],
                                                          type: type, initializer: fn.kind == .initializer,
                                                          infallible: fn.kind == .initializer && fn.result == "Self" ? true : nil)
                        guard let symbol = SwiftSymbol.projection(module: module.name, owner: fn.owner, entry: entry) else {
                            throw tree.file.error(fn.offset, "unsupported enum projection symbol")
                        }
                        if fn.isPublic {
                            if entry.initializer && entry.infallible != true && record.nullableSpareField != nil {
                                throw tree.file.error(fn.offset, "failable initializer needs a required reference to represent failure")
                            }
                            projections[fn.owner, default: []].append(entry)
                        } else {
                            // Stock primaries need a Swift entry point, but the
                            // member must stay out of the public interface. Check
                            // the wrapper's layout just as for an exported member.
                            var candidate = record
                            candidate.projections = [entry]
                            guard candidate.valid(module: module.name),
                                  !entry.initializer || record.hasProjectionSpare else {
                                // Still callable from FTLS. No Swift entry point
                                // exists for this layout, so a stock caller that
                                // requires it will fail to link.
                                let member = entry.initializer ? "init(\(entry.name):)" : entry.name
                                entryPointNotes.append(tree.file.error(fn.offset,
                                    "\(fn.owner).\(member) has no Swift entry point for this layout. " +
                                    "A stock Swift caller cannot link to \(symbol)."))
                                declarations[slot].linkName = prefix + "local_\(slot)"
                                continue
                            }
                            declarations[slot].hidden = true
                        }
                        declarations[slot].linkName = symbol + "_ftls"
                        declarations[slot].projection = entry
                        continue
                    }
                    // Nonpublic members use the module's calling convention. The
                    // value checker enforces private and fileprivate access.
                    if !fn.isPublic && (fn.kind == .getter || fn.kind == .typeGetter || fn.kind == .typeMethod ||
                                       fn.kind == .method || (fn.kind == .initializer && fn.result == "Self?")) {
                        declarations[slot].linkName = prefix + "local_\(slot)"
                        continue
                    }
                    if record.indirect || record.directTagList || record.singleString, record.embedded == nil, fn.kind == .getter, fn.isPublic, fn.result == "Bool",
                       let base = SwiftSymbol.recordContext(module: module.name, name: fn.owner, member: fn.name) {
                        if record.singleString { declarations[slot].linkName = base + "Sbvg" }
                        else {
                            declarations[slot].recordFlag = base + "Sbvg"
                            declarations[slot].linkName = base + "Sbvg_ftls"
                        }
                        flagGetters[fn.owner, default: []].append(fn.name)
                        continue
                    }
                    if record.identity == .computed, fn.kind == .getter, fn.isPublic,
                       fn.name == "id", fn.result == "String", signature.parameters.count == record.internalWords,
                       signature.result == .u64, signature.moreResults == [.u64],
                       let member = SwiftSymbol.recordContext(module: module.name, name: record.name, member: "id") {
                        declarations[slot].signature.swiftTuple = true
                        declarations[slot].linkName = member + (record.indirect ? "SSvg_ftls" : "SSvg")
                        continue
                    }
                    if fn.isPublic, fn.kind == .method || fn.kind == .typeMethod {
                        let arguments = zip(labels, fn.parameters).map { label, parameter in
                            label + ": " + tree.text(tree.children(parameter).first!)
                        }.joined(separator: ", ")
                        let method = "\(fn.owner).\(fn.name)(\(arguments))\(fn.isThrowing ? " throws" : "") -> \(fn.result)"
                        throw tree.file.error(fn.offset, "unsupported Swift ABI for record method '\(method)'")
                    }
                    guard fn.isPublic, fn.kind == .initializer, fn.result == "Self",
                          labels == record.labels,
                          signature.resultCount == record.internalWords,
                          let symbol = SwiftSymbol.recordInitializer(module: module.name, type: record),
                          initializers.insert(record.name).inserted else {
                        throw tree.file.error(fn.offset, "expected one supported public record initializer")
                    }
                    // Swift initializers consume arguments. FTLS borrows them.
                    // Swift and FTLS also use different optional layouts.
                    declarations[slot].signature.swiftRecord = record.managed != nil
                    if record.directPair || record.boolPair != nil { declarations[slot].signature.swiftTuple = true }
                    if record.needsWrapper {
                        declarations[slot].linkName = symbol + "_ftls"
                    } else {
                        declarations[slot].linkName = symbol
                        declarations[slot].signature.swiftTuple = signature.resultCount > 1
                    }
                    continue
                }
                // Internal String extension members are visible to other
                // primaries in the same module. Keep them out of its API.
                if platform == .linux, !fn.isPublic, fn.owner == "String", tree.restrictions[fn.offset] == nil,
                   let info = values?.functions[slot], info.receiver == .string,
                   info.directStringMethod || (fn.kind == .getter && [.string, .scalar(.nativeInt), .bool].contains(info.result)) {
                    let symbol = info.directStringMethod
                        ? SwiftSymbol.stringMethod(module: module.name, name: fn.name, label: info.parameters[0].label)
                        : SwiftSymbol.stringGetter(module: module.name, name: fn.name, result: info.result.name)
                    guard let symbol else {
                        throw tree.file.error(fn.offset, "unsupported String extension symbol")
                    }
                    declarations[slot].linkName = symbol
                    declarations[slot].hidden = true
                    declarations[slot].signature.swiftString = info.result == .string
                    continue
                }
                guard fn.isPublic else {
                    declarations[slot].linkName = prefix + "local_\(slot)"
                    continue
                }
                if let info = values?.functions[slot],
                   case .record(let owner) = (fn.kind == .typeGetter ? info.owner : info.receiver) ?? info.result.payload,
                   values?.nativeUnions[owner] != nil {
                    guard let entry = UnionEntry(info, owner: owner),
                          let symbol = entry.symbol(module: module.name, owner: owner) else {
                        throw tree.file.error(fn.offset, "unsupported public payload enum entry")
                    }
                    declarations[slot].linkName = symbol + "_ftls"
                    declarations[slot].unionEntry = (owner, entry)
                    unionMembers[owner, default: []].append(entry)
                    continue
                }
                let lowered = declarations[slot].signature
                var labels = fn.parameters.map { p in
                    tree.children(p).dropFirst().first.map(tree.text) ?? "_"
                }
                var types = fn.parameters.map { tree.text(tree.children($0).first!) }
                if !module.enumBodies, let owner = values?.functions[slot].owner,
                   values?.stringRawValues[owner] != nil, !fn.owner.contains("."),
                   let stem = SwiftSymbol.enumContext(module: module.name, name: fn.owner) {
                    if fn.kind == .typeMethod, fn.isPublic {
                        let member = ModuleInterface.RawEnum.Member(name: fn.name, getter: false, labels: labels,
                            parameters: types, result: fn.result, typeMethod: true)
                        guard fn.parameters.allSatisfy({ tree.children($0).count <= 2 }),
                              let symbol = member.symbol(module: module.name, owner: fn.owner),
                              lowered.parameters == member.arguments else {
                            throw tree.file.error(fn.offset, "unsupported raw enum static method")
                        }
                        declarations[slot].linkName = symbol
                        enumMembers[fn.owner, default: []].append(member)
                        continue
                    }
                    if fn.kind == .typeGetter, fn.name == "allCases", values?.enumAccessors[fn.owner] != nil {
                        declarations[slot].linkName = stem + "_ftls_cases"
                        continue
                    }
                    if fn.kind == .typeGetter && fn.isPublic && fn.name != "allCases" {
                        let stored = tree.storedGetterOffsets.contains(fn.offset)
                        let member = ModuleInterface.RawEnum.Member(name: fn.name, getter: true, labels: labels,
                            parameters: types, result: fn.result, typeProperty: stored ? .stored : .computed)
                        guard lowered.parameters.isEmpty,
                              let symbol = member.symbol(module: module.name, owner: fn.owner) else {
                            throw tree.file.error(fn.offset, "unsupported public enum type property")
                        }
                        declarations[slot].linkName = symbol
                        if stored {
                            declarations[slot].enumEntry = symbol
                            declarations[slot].signature.swiftTuple = true
                        }
                        enumMembers[fn.owner, default: []].append(member)
                        continue
                    }
                    if fn.kind == .initializer && fn.isThrowing {
                        decoders.insert(fn.owner)
                        declarations[slot].linkName = stem + "_ftls_decode"
                        continue
                    }
                    if fn.kind == .initializer, fn.result == "Self?", types == ["String"], labels[0] != "_",
                       tree.children(fn.parameters[0]).count == 2,
                       let base = SwiftSymbol.enumProperty(module: module.name, name: fn.owner, property: labels[0]) {
                        constructors[fn.owner, default: []].append(labels[0])
                        declarations[slot].linkName = base + "ACSgSS_tcfC_ftls"
                        declarations[slot].signature.swiftTuple = true
                        continue
                    }
                }
                if !module.enumBodies, fn.kind == .method || fn.kind == .getter {
                    let member = ModuleInterface.RawEnum.Member(name: fn.name, getter: fn.kind == .getter,
                                                               labels: labels, parameters: types, result: fn.result)
                    guard fn.parameters.allSatisfy({ tree.children($0).count <= 2 }),
                          let symbol = member.symbol(module: module.name, owner: fn.owner),
                          lowered.parameters == [.i32] + member.arguments else {
                        throw tree.file.error(fn.offset, "unsupported public enum member '\(fn.name)'")
                    }
                    declarations[slot].linkName = symbol + "_ftls"
                    declarations[slot].signature.swiftTuple = lowered.resultCount > 1
                    declarations[slot].enumEntry = symbol
                    if values?.isNestedFieldType(fn.owner) != true { enumMembers[fn.owner, default: []].append(member) }
                    continue
                }
                var name = fn.name
                if module.enumBodies {
                    // Host metadata and the enum representation stay with
                    // Swift. Only instance members take a declaration-order tag.
                    if fn.kind != .typeGetter {
                        // The host supplies a separate value even for
                        // empty cases. Never expose the enum layout.
                        if let fields = values?.payloads[.record(fn.owner)] {
                            let payloads = Set(fields.compactMap { $0?.type })
                            guard payloads.count == 1, let payload = payloads.first, payload == payload.payload else {
                                throw tree.file.error(fn.offset, "enum bridge requires a single nonoptional payload type")
                            }
                            types.insert(payload.name, at: 0)
                            labels.insert("_", at: 0)
                        }
                        types.insert("Int32", at: 0)
                        labels.insert("_", at: 0)
                    }
                    name = "ftls_" + fn.owner + "_" + name
                }
                if fn.kind == .typeMethod, namespaces.contains(fn.owner), labels == ["_"], types == ["String"],
                   tree.children(fn.parameters[0]).count <= 2, let info = values?.functions[slot],
                   case .optional(.record(let type)) = info.result, let record = values?.wordRecords[type],
                   record.enumParent == true, record.parentName == fn.owner,
                   let symbol = SwiftSymbol.namespaceFactory(module: module.name, record: record, method: fn.name) {
                    declarations[slot].namespaceFactory = (type, symbol)
                    declarations[slot].linkName = symbol + "_ftls"
                    factories[type, default: []].append(fn.name)
                    continue
                }
                if fn.kind == .typeGetter, namespaces.contains(fn.owner),
                   tree.storedGetterOffsets.contains(fn.offset), module.runtime, platform == .linux,
                   let symbol = SwiftSymbol.storedText(module: module.name, owner: fn.owner,
                                                       property: fn.name, result: fn.result) {
                    var item = ModuleInterface.Export(name: fn.name, labels: [], parameters: [], result: fn.result,
                                                      symbol: symbol, enumOwner: fn.owner)
                    item.storedText = true
                    declarations[slot].linkName = symbol
                    declarations[slot].enumEntry = symbol
                    declarations[slot].signature.swiftTuple = fn.result == "String"
                    exports.append(item)
                    continue
                }
                let owner = fn.kind == .typeMethod && namespaces.contains(fn.owner) ? fn.owner : nil
                let classOwner = fn.kind == .finalMethod ? fn.owner : nil
                var classes: [String: String] = [:]
                if let classOwner {
                    guard let entry = values?.classes[classOwner], entry.module == module.name,
                          entry.fields[name] == nil, entry.item.staticInstances?.contains(name) != true,
                          RootClass.accepts(name) else {
                        throw tree.file.error(fn.offset, "invalid class method '\(fn.name)'")
                    }
                    classes[classOwner] = module.name
                }
                for type in types + [fn.result] {
                    if let entry = values?.classes[type] { classes[type] = entry.module }
                }
                let mangled = SwiftSymbol.encode(module: module.name, enumOwner: owner, name: name,
                                                 labels: labels, parameters: types, result: fn.result,
                                                 instance: classOwner != nil, classes: classes,
                                                 throwing: fn.isThrowing, classOwner: classOwner)
                if owner != nil && mangled == nil {
                    throw tree.file.error(fn.offset, "unsupported Swift static method symbol")
                }
                let symbol = mangled ?? prefix + "func_" + name
                var item = ModuleInterface.Export(name: name, labels: labels, parameters: types,
                                                  result: fn.result, symbol: symbol, enumOwner: owner)
                if fn.mainActorOffset != nil { item.mainActor = true }
                if !classes.isEmpty {
                    guard mangled != nil else { throw tree.file.error(fn.offset, "unsupported class function name") }
                    item.classModules = classes
                    item.classOwner = classOwner
                    item.throwing = fn.isThrowing ? true : nil
                }
                if values?.functions[slot].borrowedGetter?.layout == .classBound { item.classBound = true }
                let managed = (types + [fn.result]).contains { $0 == "String" || $0 == "String?" || $0.first == "[" }
                guard module.runtime || !managed,
                      module.enumBodies || fn.kind == .free || owner != nil || classOwner != nil,
                      fn.parameters.allSatisfy({ tree.children($0).count <= 2 }),
                      let signature = item.signature(on: platform), signature.parameters == lowered.parameters,
                      signature.result == lowered.result, signature.moreResults == lowered.moreResults else {
                    throw tree.file.error(fn.offset, "expected a supported native function signature and no default arguments")
                }
                declarations[slot].signature = signature
                declarations[slot].linkName = symbol
                exports.append(item)
            }
        }
        if !byteEnums.isEmpty {
            let rawOwners = Set(byteEnums.filter { $0.rawValues != nil }.map(\.name))
            for tree in trees {
                for fn in tree.functions where rawOwners.contains(fn.owner) {
                    if ["hash", "hashValue", "_rawHashValue", "==", "encode"].contains(fn.name) ||
                        (fn.kind == .initializer && !fn.isThrowing && fn.parameters.contains { parameter in
                            tree.children(parameter).dropFirst().first.map(tree.text) == "from"
                        }) {
                        throw tree.file.error(fn.offset, "custom String enum protocol witnesses are unsupported")
                    }
                }
            }
        }
        // Extensions may precede the file containing the type.
        for i in wordRecords.indices {
            wordRecords[i].factories = factories[wordRecords[i].name]
            wordRecords[i].members = recordMembers[wordRecords[i].name]
            wordRecords[i].projections = projections[wordRecords[i].name]
            wordRecords[i].flagGetters = flagGetters[wordRecords[i].name]
        }
        for i in unions.indices { unions[i].entries = unionMembers[unions[i].name] }
        for i in byteEnums.indices {
            let owner = byteEnums[i].name
            byteEnums[i].customCases = values?.enumAccessors[owner] != nil
            byteEnums[i].customDecoder = decoders.contains(owner)
            byteEnums[i].constructors = constructors[owner] ?? []
        }
        for i in rawEnums.indices {
            rawEnums[i].stringInitializers = constructors[rawEnums[i].name]
            rawEnums[i].customDecoder = decoders.contains(rawEnums[i].name) ? true : nil
            rawEnums[i].members = enumMembers.removeValue(forKey: rawEnums[i].name)
        }
        guard enumMembers.isEmpty else {
            throw SourceFile(name: module.name, source: "").error(0, "expected a public String enum for exported member")
        }
        guard wordRecords.count(where: { $0.parsingOnly != true && $0.internalMemberwise != true }) == initializers.count else {
            throw SourceFile(name: module.name, source: "").error(0, "missing public record initializer")
        }
        let result = ModuleInterface(name: module.name, platform: platform, exports: exports,
                                     rawEnums: rawEnums, wordRecords: wordRecords,
                                     integerLabels: values?.integerInitializers.keys.sorted() ?? [], unions: unions,
                                     protocols: protocols, rootClasses: trees.flatMap(\.rootClasses),
                                     actorNamespaces: actorNamespaces, actorInstallers: actorInstallers)
        try result.validate()
        if let values {
            let localSymbols = Set(declarations.map(\.symbol))
            if let clash = values.imports.first(where: { localSymbols.contains($0.symbol) }) {
                throw SourceFile(name: module.name, source: "").error(0, "import conflicts with local symbol '\(clash.symbol)'")
            }
        }
        interface = result
    }
}

struct ImportedFunction: Sendable {
    var referenceAPI: ModuleInterface.Export?
    let module: String
    let name: String
    let symbol: String
    let labels: [String]
    var collectionParameters: [Int: ValueType] = [:]
    var collectionResult: ValueType?
    var storedGetter = false
    var isolatedText = false
    var textSetter: Int?
    let stringParameters: Set<Int>
    let signature: Signature

    init(math name: String) {
        stringParameters = []
        module = "Foundation"
        self.name = name
        symbol = name + "f"
        signature = Signature(parameters: name == "atan2" ? [.f32, .f32] : [.f32], result: .f32)
        labels = Array(repeating: "_", count: signature.parameters.count)
    }

    init(module: String, export: ModuleInterface.Export, signature: Signature) {
        self.module = module
        if export.classModules != nil { referenceAPI = export }
        isolatedText = export.isolatedText == true
        storedGetter = export.storedText == true || isolatedText
        stringParameters = Set(export.parameters.indices.filter { ["String", "String?"].contains(export.parameters[$0]) })
        for (i, type) in export.parameters.enumerated() {
            collectionParameters[i] = ValueType.nativeCollection(type.hasSuffix("?") ? String(type.dropLast()) : type)
        }
        collectionResult = ValueType.nativeCollection(signature.nullableResult ? String(export.result.dropLast()) : export.result)
        name = export.qualifiedName
        symbol = export.symbol
        labels = export.labels
        self.signature = signature
    }

    func visible(in tree: FileTree) -> Bool {
        if module == "Foundation" { return tree.importsFoundation }
        return tree.moduleImports.contains { tree.text($0) == module }
    }
}

extension ModuleInterface {
    /// Read a whole supported function interface. Reject an unsupported declaration
    /// rather than dropping it and accidentally changing overload resolution.
    public init(swiftInterface file: SourceFile, platform: ARM64Platform) throws {
        let lines = file.source.split(whereSeparator: \.isNewline)
        let prefix = "// swift-module-flags:"
        let headers = lines.filter { $0.hasPrefix(prefix) }
        guard lines.first == "// swift-interface-format-version: 1.0", headers.count == 1 else {
            throw file.error(0, "expected a Swift 1.0 text interface header")
        }
        let flags = headers[0].dropFirst(prefix.count).split(whereSeparator: \.isWhitespace)
        func value(_ flag: Substring) -> String? {
            let indices = flags.indices.filter { flags[$0] == flag }
            guard indices.count == 1, let i = indices.first, i + 1 < flags.count else { return nil }
            return String(flags[i + 1])
        }
        guard let name = value("-module-name"), let triple = value("-target") else {
            throw file.error(0, "expected interface module name and target")
        }
        let linux = ["aarch64-unknown-linux-gnu", "arm64-unknown-linux-gnu"].contains(triple)
        let mac = triple.hasPrefix("arm64-apple-macosx") &&
            triple.dropFirst("arm64-apple-macosx".count).allSatisfy { $0.isNumber || $0 == "." }
        guard platform == .linux ? linux : mac else { throw file.error(0, "incompatible interface target") }
        let exports = try FunctionPrototype.parse(file).map { fn -> Export in
            if fn.stored, let owner = fn.enumOwner {
                guard let symbol = SwiftSymbol.storedText(module: name, owner: owner, property: fn.name,
                                                          result: fn.result) else {
                    throw file.error(fn.offset, "unsupported stored property '\(fn.name)'")
                }
                var item = Export(name: fn.name, labels: [], parameters: [], result: fn.result,
                                  symbol: symbol, enumOwner: owner)
                item.storedText = true
                return item
            }
            guard let symbol = fn.symbol ?? SwiftSymbol.encode(module: name, enumOwner: fn.enumOwner, name: fn.name, labels: fn.labels,
                                                                parameters: fn.parameters, result: fn.result) else {
                throw file.error(fn.offset, "unsupported Swift symbol for '\(fn.name)'")
            }
            return Export(name: fn.name, labels: fn.labels, parameters: fn.parameters, result: fn.result, symbol: symbol, enumOwner: fn.enumOwner)
        }
        self.init(name: name, platform: platform, exports: exports)
        try validate()
    }
}

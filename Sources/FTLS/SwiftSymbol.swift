import FTLSCore

/// A subset of the Swift 5 stable mangling grammar for ordinary global
/// functions. A nil result means the symbol must be supplied explicitly.
/// See swiftlang/swift docs/ABI/Mangling.rst, Identifiers and Entities.
public enum SwiftSymbol {
    struct ClassSymbols {
        let owner, initializer: String
        let fields: [(property: String, fieldType: String)]
        let instances: [String]
    }

    static func rootClass(module: String, _ item: RootClass) -> ClassSymbols? {
        var words = Words()
        let name = item.name
        guard item.validLayout, isIdentifier(name), module != "Swift", RootClass.accepts(name),
              Scalar.resolve(name, .arm64(.linux)) == nil,
              !["Swift", "String", "Optional", "Array", "Dictionary", "SIMD2", "SIMD3", "SIMD4"].contains(name),
              name != module, let context = words.encode(module), let owner = words.encode(name) else { return nil }
        let prefix = "$s" + context + owner + "C"
        let storage = item.fields
        var properties: [(String, String)] = []
        var classes: [String: String] = [:]
        for field in storage {
            var getter = words
            guard isIdentifier(field.name), field.isPair || field.optionalRecord != nil || isIdentifier(field.type), name != field.type,
                  RootClass.accepts(field.name), RootClass.accepts(field.type),
                  let property = getter.encode(field.name) else { return nil }
            if field.type == "Int" { properties.append((prefix + property + "Siv", "Si")) }
            else if field.isCallback && field.callbackInput == nil { properties.append((prefix + property + "yycSgv", "yycSg")) }
            else if field.isText {
                let type = field.type == "String" ? "SS" : "SSSg"
                properties.append((prefix + property + type + "v", type))
            } else if let record = field.optionalRecord ?? field.callbackInput {
                var typeWords = Words()
                guard isIdentifier(record), RootClass.accepts(record), record != name,
                      record != "String", Scalar.resolve(record, .arm64(.linux)) == nil,
                      let ref = getter.encode(record), let mod = typeWords.encode(module),
                      let child = typeWords.encode(record) else { return nil }
                if field.callbackInput != nil {
                    properties.append((prefix + property + "yAA" + ref + "VcSgv", "$sy" + mod + child + "VcSg"))
                } else {
                    let local = item.privateFields?.contains(field.name) == true
                    let symbol = local ? "_ftls_private_" + prefix + property : prefix + property
                    properties.append((symbol + "AA" + ref + "VSgv", "$s" + mod + child + "VSg"))
                }
            } else {
                var typeWords = Words()
                guard let ref = getter.encode(field.type), let mod = typeWords.encode(module),
                      let child = typeWords.encode(field.type) else { return nil }
                properties.append((prefix + property + "AA" + ref + "Cv", "$s" + mod + child + "C"))
                classes[field.type] = module
            }
        }
        let args = item.parameters
        if args.isEmpty {
            var instances = [String]()
            for name in item.staticInstances ?? [] {
                var getter = words
                guard isIdentifier(name), let property = getter.encode(name) else { return nil }
                instances.append(prefix + property + "ACv")
            }
            return ClassSymbols(owner: prefix, initializer: prefix + "ACycf", fields: properties, instances: instances)
        }
        var symbol = prefix
        if args.allSatisfy({ $0.label == "_" }) { symbol += "y" }
        else {
            for arg in args {
                if arg.label == "_" { symbol += "_" }
                else if isIdentifier(arg.label), let label = words.encode(arg.label) { symbol += label }
                else { return nil }
            }
        }
        var encoder = Types(words: words, next: words.seen.count + 1)
        encoder.classes = classes
        encoder.modules[module] = 0
        encoder.positions[name] = 2
        guard encoder.append(name) else { return nil }
        for (i, arg) in args.enumerated() {
            guard encoder.append(storage[arg.field].type) else { return nil }
            if i == 0 && (args.count > 1 || arg.label != "_") { encoder.tokens.append(.literal("_")) }
        }
        if args.count > 1 || args[0].label != "_" { encoder.tokens.append(.literal("t")) }
        return ClassSymbols(owner: prefix, initializer: symbol + encoder.render() + "cf", fields: properties, instances: [])
    }

    public static func function(module: String, name: String, labels: [String],
                                parameters: [String], result: String) -> String? {
        encode(module: module, enumOwner: nil, name: name, labels: labels, parameters: parameters, result: result)
    }

    static func enumParser(module: String, name: String, owner: String) -> String? {
        var words = Words()
        guard let parent = words.encode(module), let function = words.encode(name),
              let type = words.encode(owner) else { return nil }
        return "$s" + parent + function + "yAA" + type + "OSgSSF"
    }

    static func stringGetter(module: String, name: String, result: String) -> String? {
        var words = Words()
        guard isIdentifier(module), isIdentifier(name), name != "_",
              let parent = words.encode(module), let property = words.encode(name) else { return nil }
        let code: String
        switch result {
        case "String": code = "SS"
        case "Int": code = "Si"
        case "Bool": code = "Sb"
        default: return nil
        }
        return "$sSS" + parent + "E" + property + code + "vg"
    }

    static func stringMethod(module: String, name: String, label: String) -> String? {
        var words = Words()
        guard isIdentifier(module), isIdentifier(name), name != "_",
              let context = words.encode(module),
              let method = name == module ? "AA" : words.encode(name) else { return nil }
        let prefix = "$sSS" + context + "E"
        if label == "_" { return prefix + method + "ySSSiF" }
        // The module and method identifiers occupy substitution slots A
        // and B. Two adjacent references to A compress to A2A.
        let identifiers: String
        if label == module { identifiers = name == module ? "A2A" : method + "AA" }
        else if label == name { identifiers = method + "AB" }
        else if isIdentifier(label), let argument = words.encode(label) { identifiers = method + argument }
        else { return nil }
        return prefix + identifiers + "SSSi_tF"
    }

    static func integerInitializer(module: String, label: String) -> String? {
        var words = Words()
        guard isIdentifier(module), isIdentifier(label), label != "_",
              let context = words.encode(module), let argument = words.encode(label) else { return nil }
        return "$ss17FixedWidthIntegerP" + context + "E" + argument + "xSd_tcfC"
    }

    static func recordContext(module: String, name: String, member: String? = nil, enumParent: Bool = false) -> String? {
        var words = Words()
        guard let parent = words.encode(module) else { return nil }
        var symbol = "$s" + parent
        for (i, part) in name.split(separator: ".").enumerated() {
            guard let type = words.encode(String(part)) else { return nil }
            symbol += type + (enumParent && i == 0 ? "O" : "V")
        }
        if let member {
            guard let suffix = words.encode(member) else { return nil }
            symbol += suffix
        }
        return symbol
    }

    static func importedBoolGetter(origin: String, owner: String, module: String, name: String) -> String? {
        var words = Words()
        guard origin != module, [origin, owner, module, name].allSatisfy({ isIdentifier($0) && $0 != "_" }),
              let defining = words.encode(origin), let record = words.encode(owner),
              let extending = words.encode(module), let property = words.encode(name) else { return nil }
        return "$s" + defining + record + "V" + extending + "E" + property + "Sbvg"
    }

    static func recordMember(module: String, owner: String, member: WordRecord.Member) -> String? {
        let owner = member.arrayExtension && owner.hasPrefix("Array<") ? String(owner.dropFirst(6).dropLast()) : owner
        var words = Words()
        func valid(_ name: String) -> Bool { isIdentifier(name) && name != "_" }
        guard valid(member.name), let parent = words.encode(module) else { return nil }
        var context = "$s" + parent
        for part in owner.split(separator: ".") {
            guard let encoded = words.encode(String(part)) else { return nil }
            context += encoded + "V"
        }
        guard let name = words.encode(member.name) else { return nil }
        let stem = context + name
        switch member.form {
        case .testText: return stem + "ySbSSF"
        case .testWrapped(let label, let type):
            guard let arg = words.encode(label), let item = words.encode(type) else { return nil }
            return stem + "_" + arg + "SbSS_AA" + item + "VSgtF"
        case .lookupWrapped(let label, let type, let result):
            guard let arg = words.encode(label), let output = words.encode(result), let item = words.encode(type) else { return nil }
            return stem + "_" + arg + "AA" + output + "VSgAA" + item + "VSg_SStF"
        case .recordGetter(let type):
            guard let item = words.encode(type) else { return nil }
            return stem + "AA" + item + "Vvg"
        case .listGetter(let type) where !type.contains("."):
            guard let item = words.encode(type) else { return nil }
            return stem + "SayAA" + item + "VGvg"
        case .sliceInit: return context + "yAESgSscfC"
        case .integerText(let labels):
            var prefix = stem
            let unlabeled = labels.allSatisfy { $0 == "_" }
            if unlabeled { prefix += "y" }
            else {
                for label in labels {
                    if label == "_" { prefix += "_"; continue }
                    guard valid(label), let part = words.encode(label) else { return nil }
                    prefix += part
                }
            }
            return prefix + "SSSg" + (labels.count == 2 ? "Si_SitFZ" : unlabeled ? "SiFZ" : "Si_tFZ")
        case .optionalTextTransform: return stem + "ySSSgSSFZ"
        case .optionalStringPair(let label, let first, let second):
            return encode(module: module, enumOwner: nil, name: member.name, labels: [label], parameters: ["String"],
                          result: "(\(first):String,\(second):String)?", recordOwner: owner)
        case .textTransform: return stem + "yS2SFZ"
        case .nestedText(let type), .listGetter(let type):
            guard type.hasPrefix(owner + "."), let leaf = words.encode(String(type.dropFirst(owner.count + 1))) else { return nil }
            if case .nestedText = member.form { return stem + "ySSAC" + leaf + "VFZ" }
            return stem + "SayAC" + leaf + "VGvg"
        case .pairInit: return context + "yACSScfC"
        case .stringLookup(let label, let array):
            guard valid(label), let argument = words.encode(label) else { return nil }
            let base = array ? "$sSa" + parent + "AA" + context.dropFirst(parent.count + 2) + "RszlE" + name : stem
            return base + argument + "SSSgSS_tF"
        case .staticString: return stem + "SSvgZ"
        case .staticStrings: return stem + "SaySSGvgZ"
        case .staticUInt16: return stem + "s6UInt16VvgZ"
        case .renderText: return stem + "SSyF"
        case .factory(let args), .maybeFactory(let args):
            let unlabeled = !args.isEmpty && args.allSatisfy { $0.label == "_" }
            var prefix = stem
            if unlabeled { prefix += "y" }
            else {
                for arg in args {
                    if arg.label == "_" { prefix += "_"; continue }
                    guard valid(arg.label), let label = words.encode(arg.label) else { return nil }
                    prefix += label
                }
            }
            let nullable = member.form == .maybeFactory(args)
            if args.isEmpty { return prefix + (nullable ? "ACSgyFZ" : "ACyFZ") }
            var encoder = Types(words: words, next: words.seen.count + 1)
            encoder.tokens.append(.reference(2))
            if nullable { encoder.tokens.append(.literal("Sg")); encoder.next += 1 }
            let single = unlabeled && args.count == 1
            for (i, arg) in args.enumerated() {
                switch arg.kind {
                case .tag(let type), .record(let type), .array(let type):
                    if encoder.positions[arg.spelling] != nil {
                        guard encoder.append(arg.spelling) else { return nil }
                        break
                    }
                    let local = arg.kind == .tag(type) && type.hasPrefix(owner + ".")
                    let leaf = local ? String(type.dropFirst(owner.count + 1)) : type
                    guard valid(leaf), let name = encoder.words.encode(leaf) else { return nil }
                    let array = arg.kind == .array(type)
                    if array { encoder.tokens.append(.literal("Say")) }
                    encoder.tokens.append(.reference(local ? 2 : 0))
                    encoder.tokens.append(.literal(name + (arg.kind == .tag(type) ? "O" : "V")))
                    encoder.next += 2
                    if array { encoder.tokens.append(.literal("G")); encoder.next += 1 }
                    if arg.nullable { encoder.tokens.append(.literal("Sg")); encoder.next += 1 }
                    encoder.positions[arg.spelling] = encoder.next - 1
                default: guard encoder.append(arg.spelling) else { return nil }
                }
                if i == 0 && !single { encoder.tokens.append(.literal("_")) }
            }
            return prefix + encoder.render() + (single ? "FZ" : "tFZ")
        case .datedPredicate(let first, let type, let second):
            guard valid(first), valid(second), valid(type), let a = words.encode(first),
                  let b = words.encode(second), let input = words.encode(type),
                  let foundation = words.encode("FoundationEssentials"), let date = words.encode("Date") else { return nil }
            return stem + a + b + "SbAA" + input + "V_" + foundation + date + "VtF"
        case .recordQuery(let first, let type, let second):
            guard valid(first), valid(second), valid(type), let a = words.encode(first),
                  let b = words.encode(second), let input = words.encode(type) else { return nil }
            return stem + a + b + "SSSgAA" + input + "V_SStF"
        case .recordDouble: return stem + "Sdvg"
        case .recordInt: return stem + "Sivg"
        case .recordBool: return stem + "Sbvg"
        case .predicate(let type):
            guard valid(type), let item = words.encode(type) else { return nil }
            return stem + "ySbAA" + item + "OF"
        case .recordText, .indirectText, .directText: return stem + "SSvg"
        case .optionalText: return stem + "SSSgvg"
        case .selfValue: return stem + "ACvg"
        case .optionalSelf: return stem + "ACSgvg"
        case .parse("_"): return context + "yACSgSScfC"
        case .parse(let label):
            guard valid(label), let part = words.encode(label) else { return nil }
            return context + part + "ACSgSS_tcfC"
        case .convert(let type):
            guard let child = words.encode(type) else { return nil }
            return context + "yAcA" + child + "VcfC"
        case .select(let label, let type, let text):
            guard label == "_" || valid(label), let part = label == "_" ? "y" : words.encode(label),
                  let item = words.encode(type) else { return nil }
            return stem + part + (text ? "SSSgAA" : "ACSgAA") + item + (label == "_" ? "OF" : "O_tF")
        case .staticInt64: return stem + "s5Int64VvgZ"
        case .staticIntegers, .staticBoolPair: return stem + "ACvgZ"
        case .constant: return stem + "SivgZ"
        case .staticText: return stem + "yS2SFZ"
        case .stringFunction(let labels, let predicate):
            return encode(module: module, enumOwner: nil, name: member.name, labels: labels,
                          parameters: Array(repeating: "String", count: labels.count),
                          result: predicate ? "Bool" : "String", recordOwner: owner)
        case .transform(let label, let item, let tag):
            guard valid(label), let parameter = words.encode(label), let type = words.encode(item) else { return nil }
            return stem + parameter + "SayAA" + type + (tag ? "O" : "V") + "GSayACG_tFZ"
        case .applying(let type):
            guard let child = words.encode(type) else { return nil }
            return stem + "yAcA" + child + "VSgF"
        case .query(let labels, let result):
            guard (1...2).contains(labels.count) else { return nil }
            var text = stem
            let labeled = !labels.allSatisfy { $0 == "_" }
            if !labeled { text += "y" }
            else {
                for label in labels {
                    if label == "_" { text += "_" }
                    else if valid(label), let part = words.encode(label) { text += part }
                    else { return nil }
                }
            }
            var encoder = Types(words: words, next: words.seen.count + 1)
            if result == "String" || result == "Bool" {
                guard encoder.append(result + "?") else { return nil }
            } else {
                guard let child = encoder.words.encode(result) else { return nil }
                encoder.tokens.append(.literal("AA" + child + "VSg"))
                encoder.next += 3
            }
            guard encoder.append("String?") else { return nil }
            if labeled || labels.count > 1 {
                encoder.tokens.append(.literal("_"))
                if labels.count > 1, !encoder.append("String?") { return nil }
                encoder.tokens.append(.literal("t"))
            }
            return text + encoder.render() + "F"
        case .textGetter: return stem + "SSvg"
        case .textMethod(let label):
            guard valid(label), let parameter = words.encode(label) else { return nil }
            return stem + parameter + "SSSayACG_tF"
        case .value: return stem + "ACvgZ"
        case .list: return stem + "SayACGvgZ"
        case .string(let label, let argument):
            guard valid(label), let parameter = words.encode(label), let type = words.encode(argument) else { return nil }
            return stem + parameter + "SSAA" + type + "O_tF"
        case .pair(let label, let type, let first, let second):
            guard valid(label), valid(first), valid(second),
                  let parameter = words.encode(label), let tag = words.encode(type),
                  let left = words.encode(first), let right = words.encode(second) else { return nil }
            let tuple = "AA" + tag + "O" + left + "_ACSg" + right + "t"
            return stem + parameter + tuple + "SS_tFZ"
        }
    }

    static func projection(module: String, owner: String, entry: WordRecord.Projection) -> String? {
        var words = Words()
        guard let parent = words.encode(module) else { return nil }
        var stem = "$s" + parent
        for part in owner.split(separator: ".") {
            guard let name = words.encode(String(part)) else { return nil }
            stem += name + "V"
        }
        guard let label = words.encode(entry.name) else { return nil }
        stem += label
        if let argument = entry.listLabel {
            guard !owner.contains("."), let key = words.encode(argument), let type = words.encode(entry.type) else { return nil }
            return stem + key + "SayACGSgAA" + type + "O_tFZ"
        }
        guard let type = words.encode(entry.type) else { return nil }
        if !entry.initializer { return stem + "AA" + type + "Ovg" }
        let nested = owner.contains(".")
        let prefix = entry.infallible == true ? (nested ? "AeA" : "AcA") : (nested ? "AESgAA" : "ACSgAA")
        return stem + prefix + type + "O_tcfC"
    }

    static func namespaceFactory(module: String, record: WordRecord, method: String) -> String? {
        var words = Words()
        guard let parent = record.parentName, let module = words.encode(module),
              let owner = words.encode(parent), let name = words.encode(method),
              let result = words.encode(record.leafName) else { return nil }
        return "$s" + module + owner + "O" + name + "yAC" + result + "VSgSSFZ"
    }

    // Default argument generators name the initializing (cfc) entry,
    // derived from the allocating (cfC) entry of a value constructor.
    static func initializerDefault(_ initializer: String, position: Int) -> String {
        precondition(initializer.hasSuffix("cfC") && position >= 0)
        return initializer.dropLast() + "cfA" + (position == 0 ? "" : String(position - 1)) + "_"
    }

    static func integerPair(_ spelling: String, context: [String] = []) -> String? {
        guard spelling.first == "(", spelling.last == ")" else { return nil }
        let fields = spelling.dropFirst().dropLast().split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count == 2 else { return nil }
        var words = Words()
        for name in context where words.encode(name) == nil { return nil }
        var parts: [String] = []
        for field in fields {
            if field == "Int" { parts.append("Si"); continue }
            guard field.hasSuffix(":Int") else { return nil }
            let label = String(field.dropLast(4))
            guard isIdentifier(label), label != "_", let suffix = words.encode(label) else { return nil }
            parts.append("Si" + suffix)
        }
        return parts.joined(separator: "_") + "t"
    }

    static func indirectInitializer(module: String, owner: String, labels: [String], types: [String]) -> String? {
        var words = Words()
        guard let parent = words.encode(module), let name = words.encode(owner) else { return nil }
        var symbol = "$s" + parent + name + "V"
        if labels.allSatisfy({ $0 == "_" }) { symbol += "y" }
        else {
            for label in labels {
                if label == "_" { symbol += "_"; continue }
                guard let field = words.encode(label) else { return nil }
                symbol += field
            }
        }
        // The nominal type and its Optional both enter the substitution
        // table before the first argument. Tuples are never substituted.
        var encoder = Types(words: words, next: words.seen.count + 2)
        let direct = labels == ["_"] && types.first != "(Int,Int)"
        for (i, type) in types.enumerated() {
            if type == "(Int,Int)" {
                guard encoder.append("Int") else { return nil }
                encoder.tokens.append(.literal("_"))
                guard encoder.append("Int") else { return nil }
                encoder.tokens.append(.literal("t"))
            } else if !encoder.append(type) { return nil }
            if i == 0 && !direct { encoder.tokens.append(.literal("_")) }
        }
        return symbol + "ACSg" + encoder.render() + (direct ? "cfC" : "tcfC")
    }

    static func recordInitializer(module: String, type: WordRecord) -> String? {
        var words = Words()
        guard let context = words.encode(module) else { return nil }
        var symbol = "$s" + context
        if let parent = type.parentName {
            guard let name = words.encode(parent) else { return nil }
            symbol += name + (type.enumParent == true ? "O" : "V")
        }
        guard let leaf = words.encode(type.leafName) else { return nil }
        symbol += leaf + "V"
        let position = type.parentName == nil ? 2 : 4
        // A completely unlabeled initializer uses the empty label list.
        let labels = type.labels
        if !labels.isEmpty, labels.allSatisfy({ $0 == "_" }) {
            symbol += "y"
        } else {
            for label in labels {
                if label == "_" { symbol += "_"; continue }
                guard let suffix = words.encode(label) else { return nil }
                symbol += suffix
            }
        }
        guard let first = type.parameters.first else { return symbol + (position == 2 ? "ACycfC" : "AEycfC") }
        var encoder = Types(words: words, next: words.seen.count + position / 2)
        func parameter(_ i: Int, to encoder: inout Types) -> Bool {
            if let group = type.group(i) {
                if encoder.positions[group.type] != nil { return encoder.append(group.type) }
                guard let name = encoder.words.encode(group.type) else { return false }
                encoder.tokens.append(.reference(0))
                encoder.tokens.append(.literal(name + "V"))
                encoder.positions[group.type] = encoder.next + 1
                encoder.next += 2
                return true
            }
            if let child = type.embeddedField(i) {
                if child.required == true {
                    if encoder.positions[child.type] != nil { return encoder.append(child.type) }
                    if let origin = child.definingModule {
                        guard let provider = encoder.words.encode(origin),
                              let name = encoder.words.encode(child.type) else { return false }
                        encoder.tokens.append(.literal(provider + name + "V"))
                        encoder.positions[child.type] = encoder.next + 2
                        encoder.next += 3
                        return true
                    }
                    let local = child.type.hasPrefix(type.name + ".")
                    let leaf = local ? String(child.type.dropFirst(type.name.count + 1)) : child.type
                    guard let name = encoder.words.encode(leaf) else { return false }
                    encoder.tokens.append(.reference(local ? 2 : 0))
                    encoder.positions[child.type] = encoder.next + 1
                    encoder.tokens.append(.literal(name + "V"))
                    encoder.next += 2
                    return true
                }
                let spelling = child.type + "?"
                if encoder.positions[spelling] != nil { return encoder.append(spelling) }
                if encoder.positions[child.type] != nil {
                    guard encoder.append(child.type) else { return false }
                    encoder.positions[spelling] = encoder.next
                    encoder.tokens.append(.literal("Sg"))
                    encoder.next += 1
                    return true
                }
                guard let name = encoder.words.encode(child.type) else { return false }
                encoder.tokens.append(.reference(0))
                encoder.positions[child.type] = encoder.next + 1
                encoder.positions[spelling] = encoder.next + 2
                encoder.tokens.append(.literal(name + "VSg"))
                encoder.next += 3
                return true
            }
            if let wrapper = type.wrapper, wrapper.index == i {
                guard let name = encoder.words.encode(wrapper.type) else { return false }
                encoder.tokens.append(.reference(0))
                encoder.tokens.append(.literal(name + (type.isNullableString(i) ? "VSg" : "V")))
                encoder.next += type.isNullableString(i) ? 3 : 2
                return true
            }
            if let list = type.arrayField(i), list.element != "String" {
                let spelling = type.spelling(i)
                if encoder.positions[spelling] != nil { return encoder.append(spelling) }
                let array = "[" + list.element + "]"
                if encoder.positions[array] != nil {
                    guard encoder.append(array) else { return false }
                } else if encoder.positions[list.element] != nil {
                    encoder.tokens.append(.literal("Say"))
                    guard encoder.append(list.element) else { return false }
                    encoder.tokens.append(.literal("G"))
                    encoder.positions[array] = encoder.next
                    encoder.next += 1
                } else {
                    let local = list.element.hasPrefix(type.name + ".")
                    let item = local ? String(list.element.dropFirst(type.name.count + 1)) : list.element
                    guard let name = encoder.words.encode(item) else { return false }
                    encoder.tokens.append(.literal((local ? "SayAC" : "SayAA") + name + (list.enumeration == true ? "OG" : "VG")))
                    encoder.positions[list.element] = encoder.next + 1
                    encoder.positions[array] = encoder.next + 2
                    encoder.next += 3 // element identifier, nominal type and specialized array
                }
                if list.nullable == true {
                    encoder.tokens.append(.literal("Sg"))
                    encoder.positions[spelling] = encoder.next
                    encoder.next += 1
                }
                return true
            }
            if type.optionalDoubleParameter == i { return encoder.append("Double?") }
            if let nested = type.tagField(i) {
                let key = "enum:" + nested.name
                if nested.nullable == true, encoder.positions[key + "?"] != nil { return encoder.append(key + "?") }
                if encoder.positions[key] != nil {
                    guard encoder.append(key) else { return false }
                    if nested.nullable == true { encoder.tokens.append(.literal("Sg")); encoder.next += 1 }
                    return true
                }
                if let origin = nested.definingModule {
                    guard let identifier = encoder.words.encode(origin) else { return false }
                    encoder.tokens.append(.literal(identifier))
                    encoder.next += 1
                } else {
                    encoder.tokens.append(.reference(nested.external == true ? 0 : 2))
                }
                let parts = nested.name.split(separator: ".")
                if parts.count == 2 {
                    guard let parent = encoder.words.encode(String(parts[0])) else { return false }
                    encoder.tokens.append(.literal(parent + "V"))
                    encoder.next += 2
                }
                guard let leaf = parts.last else { return false }
                let identifier = "." + String(leaf)
                if encoder.positions[identifier] != nil {
                    guard encoder.append(identifier) else { return false }
                } else {
                    guard let child = encoder.words.encode(String(leaf)) else { return false }
                    encoder.tokens.append(.literal(child))
                    encoder.positions[identifier] = encoder.next
                    encoder.next += 1
                }
                encoder.positions[key] = encoder.next
                if nested.nullable == true { encoder.positions[key + "?"] = encoder.next + 1 }
                encoder.tokens.append(.literal(nested.nullable == true ? "OSg" : "O"))
                encoder.next += nested.nullable == true ? 2 : 1
                return true
            }
            return encoder.append(type.spelling(i))
        }
        encoder.tokens.append(.reference(position)) // constructed struct
        guard parameter(first, to: &encoder) else { return nil }
        if labels == ["_"] { return symbol + encoder.render() + "cfC" }
        encoder.tokens.append(.literal("_"))
        for i in type.parameters.dropFirst() {
            guard parameter(i, to: &encoder) else { return nil }
        }
        return symbol + encoder.render() + "tcfC"
    }

    static func protocolContext(module: String, name: String) -> String? {
        var words = Words()
        guard let owner = words.encode(module), let identifier = words.encode(name) else { return nil }
        return "$s" + owner + identifier
    }

    static func protocolDefault(module: String, owner: String, method: String, result: String, getter: Bool) -> String? {
        var words = Words()
        guard let context = words.encode(module), let type = words.encode(owner),
              let name = words.encode(method) else { return nil }
        let suffix: String
        switch result {
        case "Void": suffix = "y"
        case "Bool", "Int": suffix = "S" + standard(result)!
        default: return nil
        }
        return "$s" + context + type + "PAAE" + name + suffix + (getter ? "vg" : "yF")
    }

    static func standardProtocol(module: String, owner: String, name: String) -> String? {
        var words = Words()
        guard words.encode(module) != nil else { return nil }
        for part in owner.split(separator: ".") {
            guard words.encode(String(part)) != nil else { return nil }
        }
        return words.encode(name).map { "s" + $0 }
    }

    static func enumContext(module: String, name: String) -> String? {
        var words = Words()
        return enumContext(module: module, name: name, words: &words)
    }

    private static func enumContext(module: String, name: String, words: inout Words) -> String? {
        guard let context = words.encode(module) else { return nil }
        var stem = "$s" + context
        var owner = name
        if let dot = name.firstIndex(of: ".") {
            guard let parent = words.encode(String(name[..<dot])) else { return nil }
            stem += parent + "V"
            owner = String(name[name.index(after: dot)...])
        }
        guard let identifier = words.encode(owner) else { return nil }
        return stem + identifier + "O"
    }

    static func enumPayload(module: String, owner: String, member: String, type: String) -> String? {
        var words = Words()
        guard enumContext(module: module, name: owner, words: &words) != nil,
              words.encode(member) != nil, let label = words.encode(type) else { return nil }
        return "AA" + label + "O"
    }

    static func enumList(module: String, name: String, property: String, element: String) -> String? {
        var words = Words()
        guard let context = enumContext(module: module, name: name, words: &words),
              let property = words.encode(property), let item = words.encode(element) else { return nil }
        return context + property + "SayAA" + item + "VGvgZ"
    }

    static func actorInstaller(module: String, _ fn: ActorInstaller, owner: ActorNamespace) -> String? {
        guard RootClass.accepts(fn.name), let fields = fn.fields(in: owner) else { return nil }
        var parameters: [String] = []
        for (input, field) in zip(fn.inputs, fields) {
            guard input.label == "_" || RootClass.accepts(input.label) else { return nil }
            switch field.kind {
            case .string: parameters.append("String")
            case .existential(let type):
                parameters.append(input.inject ? "any " + type : "(any " + type + ")?")
            default: return nil
            }
        }
        return encode(module: module, enumOwner: nil, name: fn.name, labels: fn.inputs.map(\.label),
                      parameters: parameters, result: "Void", localProtocols: true)
    }

    static func actorProperty(module: String, owner: ActorNamespace, property: ActorNamespace.Property) -> String? {
        var words = Words()
        guard let context = enumContext(module: module, name: owner.name, words: &words),
              isIdentifier(property.name), RootClass.accepts(property.name),
              let name = words.encode(property.name) else { return nil }
        let suffix: String
        switch property.kind {
        case .boolean: suffix = "Sb"
        case .string: suffix = "SS"
        case .callback:
            guard let sendable = owner.sendableCallbacks else { return nil }
            suffix = sendable ? "yyYbScMYccSg" : "yyScMYccSg"
        case .existential(let type):
            guard isIdentifier(type), let protocolName = words.encode(type) else { return nil }
            suffix = "AA" + protocolName + "_pSg"
        }
        return context + name + suffix + "v"
    }

    static func enumProperty(module: String, name: String, property: String) -> String? {
        var words = Words()
        guard let context = enumContext(module: module, name: name, words: &words),
              let property = words.encode(property) else { return nil }
        return context + property
    }

    static func namespaceConstant(module: String, owner: String, property: String, type: String) -> String? {
        var words = Words()
        guard let context = enumContext(module: module, name: owner, words: &words),
              let member = words.encode(property) else { return nil }
        if type == "Double" { return context + member + "Sdv" }
        guard type == "CGFloat", let foundation = words.encode("Foundation"),
              let scalar = words.encode("CGFloat") else { return nil }
        return context + member + foundation + scalar + "Vv"
    }

    static func storedText(module: String, owner: String, property: String, result: String) -> String? {
        guard let stem = enumProperty(module: module, name: owner, property: property) else { return nil }
        switch result {
        case "String": return stem + "SSvgZ"
        case "[String]": return stem + "SaySSGvgZ"
        default: return nil
        }
    }

    static func wrappedField(module: String, record: String, field: String, type: String,
                             enumeration: Bool = false, origin: String? = nil) -> String? {
        var words = Words()
        guard let module = words.encode(module) else { return nil }
        var symbol = "$s" + module
        for part in record.split(separator: ".") {
            guard let owner = words.encode(String(part)) else { return nil }
            symbol += owner + "V"
        }
        guard let member = words.encode(field) else { return nil }
        symbol += member
        if let origin {
            guard let identifier = words.encode(origin) else { return nil }
            symbol += identifier
        } else {
            symbol += "AA"
        }
        let parts = type.split(separator: ".")
        if !enumeration && parts.count == 2 && parts[0] == record {
            symbol = String(symbol.dropLast(2)) + "AC"
        } else if enumeration && parts.count == 2 {
            guard let owner = words.encode(String(parts[0])) else { return nil }
            symbol += owner + "V"
        } else if parts.count != 1 { return nil }
        guard let leaf = words.encode(String(parts.last!)) else { return nil }
        return symbol + leaf + (enumeration ? "O" : "V")
    }

    static func listField(module: String, record: String, field: String, element: String, enumeration: Bool = false, arrayValues: Bool = false) -> String? {
        var words = Words()
        guard let module = words.encode(module), let parent = words.encode(record),
              let member = words.encode(field) else { return nil }
        let local = element.hasPrefix(record + ".")
        let item = local ? String(element.dropFirst(record.count + 1)) : element
        guard let type = words.encode(item) else { return nil }
        let list = (local ? "SayAC" : "SayAA") + type + (enumeration ? "OG" : "VG")
        return "$s" + module + parent + "V" + member + (arrayValues ? "SDySS" + list + "G" : list)
    }

    static func nestedField(module: String, record: String, field: String, child: String) -> String? {
        var words = Words()
        guard let module = words.encode(module), let parent = words.encode(record),
              let member = words.encode(field), let type = words.encode(child) else { return nil }
        return "$s" + module + parent + "V" + member + "AC" + type + "O"
    }

    static func optionalStringPair(_ result: String) -> (String, String)? {
        guard result.hasPrefix("("), result.hasSuffix(")?") else { return nil }
        let parts = result.dropFirst().dropLast(2).split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ $0.hasSuffix(":String") }) else { return nil }
        let names = parts.map { String($0.dropLast(7)) }
        guard names[0] != names[1], names.allSatisfy({ isIdentifier($0) && $0 != "_" }) else { return nil }
        return (names[0], names[1])
    }

    static func encode(module: String, enumOwner: String?, name: String, labels: [String],
                       parameters: [String], result: String, instance: Bool = false, recordOwner: String? = nil,
                       protocolOwner: String? = nil, classes: [String: String] = [:], throwing: Bool = false,
                       classOwner: String? = nil, asynchronous: Bool = false, localProtocols: Bool = false) -> String? {
        guard labels.count == parameters.count, parameters.count <= 16,
              isIdentifier(module), isIdentifier(name), module != "Swift", module != "_", name != "_",
              labels.allSatisfy(isIdentifier) else { return nil }
        var words = Words()
        guard let context = words.encode(module) else { return nil }
        var text = "$s" + context
        let owner = enumOwner ?? recordOwner ?? protocolOwner ?? classOwner
        if let owner {
            guard [enumOwner, recordOwner, protocolOwner, classOwner].compactMap({ $0 }).count == 1,
                  isIdentifier(owner), let type = words.encode(owner) else { return nil }
            text += type + (classOwner != nil ? "C" : protocolOwner != nil ? "PAAE" : recordOwner == nil ? "O" : "V")
        }
        guard let identifier = words.encode(name) else { return nil }
        text += identifier
        if !parameters.isEmpty {
            if labels.allSatisfy({ $0 == "_" }) { text += "y" }
            else {
                for label in labels {
                    if label == "_" { text += "_" }
                    else if let encoded = words.encode(label) { text += encoded }
                    else { return nil }
                }
            }
        }
        if !localProtocols, parameters.count == 1, parameters[0].hasPrefix("any "), classes.isEmpty,
           protocolOwner == nil || parameters[0] != "any Error" {
            let protocolName = String(parameters[0].dropFirst(4))
            guard owner == nil, !instance, labels == ["_"], result == "Bool",
                  isIdentifier(protocolName), let type = words.encode(protocolName) else { return nil }
            return text + "SbAA" + type + "_pF"
        }
        var encoder = Types(words: words, next: words.seen.count + (owner == nil ? 0 : 1))
        if !classes.isEmpty {
            encoder.classes = classes
            encoder.modules[module] = 0
            // The context already introduced the class after its module
            // and identifier. Reuse the nominal substitution for self.
            if let classOwner { encoder.positions[classOwner] = 2 }
        }
        if let (first, second) = optionalStringPair(result) {
            guard parameters == ["String"], let a = words.encode(first),
                  let b = words.encode(second) else { return nil }
            let argument = labels[0] == "_" ? "SS" : "SS_t"
            return text + "SS" + a + "_SS" + b + "tSg" + argument + (owner == nil ? "F" : "FZ")
        }
        if result == "Void" { text += "y" }
        else if !encoder.append(result) { return nil }
        if let first = parameters.first {
            guard encoder.argument(first, localProtocols: localProtocols) else { return nil }
            // Swift encodes a single labeled argument as a one-element tuple.
            if parameters.count > 1 || labels[0] != "_" {
                encoder.tokens.append(.literal("_"))
                for type in parameters.dropFirst() {
                    guard encoder.argument(type, localProtocols: localProtocols) else { return nil }
                }
                encoder.tokens.append(.literal("t"))
            }
        } else { encoder.tokens.append(.literal("y")) }
        if asynchronous { encoder.tokens.append(.literal("Ya")) }
        return text + encoder.render() + (throwing ? "K" : "") + (owner == nil || instance ? "F" : "FZ")
    }

    private static func standard(_ type: String) -> String? {
        switch type {
        case "Int": "i"
        case "UInt": "u"
        case "Float": "f"
        case "Double": "d"
        case "Bool": "b"
        case "String": "S"
        default: nil
        }
    }

    /// Standard substitutions (Si, SS, ...) and positional substitutions
    /// (AC, AD, ...) have separate run-length encodings. The latter share
    /// a table with the module, function and non-wildcard labels.
    private struct Types {
        enum Token: Equatable {
            case literal(String), standard(String), reference(Int)
        }

        var words: Words
        var next: Int
        var positions: [String: Int] = [:]
        var tokens: [Token] = []
        var classes: [String: String] = [:]
        var modules: [String: Int] = [:]

        /// A local protocol contributes its identifier to the substitution
        /// table. The existential itself is repeated, but Optional adds a
        /// substitution for the whole wrapped type.
        mutating func argument(_ type: String, localProtocols: Bool) -> Bool {
            guard localProtocols, positions[type] == nil else { return append(type) }
            let optional = type.hasPrefix("(any ") && type.hasSuffix(")?")
            guard optional || type.hasPrefix("any ") else { return append(type) }
            let name = optional ? String(type.dropFirst(5).dropLast(2)) : String(type.dropFirst(4))
            guard isIdentifier(name) else { return false }
            tokens.append(.reference(0))
            let identifier = "protocol " + name
            if positions[identifier] != nil {
                guard append(identifier) else { return false }
            } else {
                guard let spelling = words.encode(name) else { return false }
                tokens.append(.literal(spelling))
                positions[identifier] = next
                next += 1
            }
            tokens.append(.literal(optional ? "_pSg" : "_p"))
            if optional {
                positions[type] = next
                next += 1
            }
            return true
        }

        mutating func append(_ type: String) -> Bool {
            if let code = standard(type) {
                tokens.append(.standard(code))
                return true
            }
            if let position = positions[type] {
                if position < 26 { tokens.append(.reference(position)) }
                else {
                    // Extended substitutions are standalone A<index>_
                    // productions. The first index has no decimal digits.
                    tokens.append(.literal(position == 26 ? "A_" : "A" + String(position - 27) + "_"))
                }
                return true
            }
            if let module = classes[type] {
                if let index = modules[module] {
                    guard index < 26 else { return false }
                    tokens.append(.reference(index))
                } else {
                    guard let encoded = words.encode(module) else { return false }
                    tokens.append(.literal(encoded))
                    modules[module] = next
                    next += 1
                }
                guard let encoded = words.encode(type) else { return false }
                tokens.append(.literal(encoded + "C"))
                positions[type] = next + 1
                next += 2
                return true
            }
            switch type {
            case "any Error":
                guard let encoded = words.encode("Error") else { return false }
                tokens.append(.literal("s" + encoded + "_p"))
                next += 1
            case "Date":
                guard let module = words.encode("FoundationEssentials"), let date = words.encode("Date") else { return false }
                tokens.append(.literal(module + date + "V"))
                next += 2
            case "[String:String]": tokens.append(.literal("SDyS2SG"))
            case "[Int]", "[UInt8]", "[Bool]", "[String]", "[Unicode.Scalar]":
                tokens.append(.literal("Say"))
                guard append(String(type.dropFirst().dropLast())) else { return false }
                tokens.append(.literal("G"))
            case "Date?", "[String:String]?", "Bool?", "Double?", "Int?", "UInt8?", "UInt16?", "UInt32?", "String?", "[UInt8]?", "[Bool]?", "[Int]?", "[String]?", "[Unicode.Scalar]?":
                guard append(String(type.dropLast())) else { return false }
                tokens.append(.literal("Sg"))
            case "Unicode.Scalar":
                guard let unicode = words.encode("Unicode"), let scalar = words.encode("Scalar") else { return false }
                tokens.append(.literal("s" + unicode + "O" + scalar + "V"))
                next += 3 // Unicode identifier and enum, Scalar identifier
            case "Int8", "Int16", "Int32", "Int64", "UInt8", "UInt16", "UInt32", "UInt64":
                guard let spelling = words.encode(type) else { return false }
                tokens.append(.literal("s" + spelling + "V"))
                next += 1 // identifier precedes the nominal type
            default: return false
            }
            positions[type] = next
            next += 1
            return true
        }

        func render() -> String {
            var text = ""
            var i = 0
            var inReferences = false
            while i < tokens.count {
                let token = tokens[i]
                i += 1
                if case .literal(let spelling) = token {
                    text += spelling
                    continue
                }
                let start = i - 1
                while i < tokens.count && tokens[i] == token { i += 1 }
                let count = i == start + 1 ? "" : String(i - start)
                switch token {
                case .standard(let code): text += "S" + count + code
                case .reference(let index):
                    if !inReferences { text += "A" }
                    if i < tokens.count, case .reference = tokens[i] { inReferences = true }
                    else { inReferences = false }
                    text += count
                    text.unicodeScalars.append(Unicode.Scalar(UInt8((inReferences ? 97 : 65) + index)))
                case .literal: break
                }
            }
            return text
        }
    }

    private struct Words {
        var seen = Set<String>()
        var words: [String: Int] = [:]

        mutating func encode(_ identifier: String) -> String? {
            // Complete identifier substitutions use a different table.
            guard seen.insert(identifier).inserted else { return nil }
            let bytes = Array(identifier.utf8)
            var references: [(Range<Int>, Int)] = []
            var i = 0
            func upper(_ c: UInt8) -> Bool { (65...90).contains(c) }
            while i < bytes.count {
                guard bytes[i] != 95, !(48...57).contains(bytes[i]) else { i += 1; continue }
                let start = i
                i += 1
                while i < bytes.count && bytes[i] != 95 && (!upper(bytes[i]) || upper(bytes[i - 1])) { i += 1 }
                guard i - start >= 2 else { continue }
                let word = String(decoding: bytes[start..<i], as: UTF8.self)
                if let known = words[word] { references.append((start..<i, known)) }
                else if words.count < 26 { words[word] = words.count }
            }
            var output = references.isEmpty ? "" : "0"
            var start = 0
            func literal(_ range: Range<Int>) -> String {
                range.isEmpty ? "" : String(range.count) + String(decoding: bytes[range], as: UTF8.self)
            }
            for (n, replacement) in references.enumerated() {
                output += literal(start..<replacement.0.lowerBound)
                let offset = n == references.count - 1 ? 65 : 97
                output.unicodeScalars.append(Unicode.Scalar(UInt8(offset + replacement.1)))
                start = replacement.0.upperBound
            }
            return output + (start == bytes.count ? "0" : literal(start..<bytes.count))
        }
    }
}

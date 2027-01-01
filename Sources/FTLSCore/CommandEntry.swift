extension Parser {
    // Only the executable root opts in. Keep the original expression nodes
    // and positions so ordinary lookup and type checking see each call.
    mutating func parseCommandOutput() throws {
        guard tree.file.name.split(separator: "/").last == "main.swift" else {
            throw error("top-level command statements require main.swift")
        }
        let first = tree.functions.count
        var remaining = 128
        while token.kind != .end {
            if token.text == "if" {
                guard remaining > 0 else { throw error("command exceeds 128 statements") }
                remaining -= 1
                tree.commandOutput.append(.readLine(token.offset))
                try advance()
                try require("let")
                let binding = try name()
                guard !["print", "readLine", "Swift", "self", "Self", "super", "default",
                        "protocol", "enum", "typealias", "static", "private", "internal", "fileprivate", "open",
                        "init", "deinit", "subscript", "associatedtype", "operator", "precedencegroup", "fallthrough",
                        "repeat", "where", "catch", "throws", "rethrows", "try", "any", "some", "inout", "await",
                        "actor", "isolated", "Any"].contains(binding.text), !binding.text.hasPrefix("$") else {
                    throw tree.file.error(binding.offset, "choose a simple input name")
                }
                for part in ["=", "readLine", "(", ")"] { try require(part) }
                try commandArm(binding.text, first: first, remaining: &remaining)
                if try take("else") {
                    tree.commandOutput.append(.otherwise)
                    try commandArm(nil, first: first, remaining: &remaining)
                }
                tree.commandOutput.append(.endRead)
            } else {
                try commandPrint(nil, first: first, remaining: &remaining)
            }
            try separator(atTopLevel: true)
        }
        tree.restrict(.file, from: first)
    }

    private mutating func commandArm(_ name: String?, first: Int, remaining: inout Int) throws {
        try require("{")
        while token.text == "print" {
            try commandPrint(name, first: first, remaining: &remaining)
            try separator()
        }
        guard token.text == "}" else { throw error("only print calls are supported inside a command block") }
        try advance()
    }

    private mutating func commandPrint(_ binding: String?, first: Int, remaining: inout Int) throws {
        let start = token.offset
        guard token.text == "print", remaining > 0 else {
            throw error("expected at most 128 print or input statements at the end of main.swift")
        }
        remaining -= 1
        let call = try expression().id
        let arguments = tree.children(call)
        guard tree[call].kind == .call, tree.text(call) == "print",
              arguments.count == 1, let value = arguments.first, tree[value].kind != .argument else {
            throw tree.file.error(start, "expected print of one unlabeled Int or String")
        }
        func importedText(_ id: NodeID, in tree: FileTree, owners: Set<String>) -> Bool {
            guard tree[id].kind == .member, let base = tree.children(id).first,
                  tree[base].kind == .reference, tree.text(base) != binding else { return false }
            return owners.contains(tree.text(base))
        }
        var pending = [value]
        var string = false
        while let id = pending.popLast() {
            let kind = tree[id].kind
            if kind == .string || (kind == .reference && tree.text(id) == binding) ||
                importedText(id, in: tree, owners: commandTextOwners) {
                string = true
            } else if kind == .call && tree.text(id) == binding {
                throw tree.file.error(Int(tree[id].offset), "cannot call a bound String")
            }
            pending.append(contentsOf: tree.children(id))
        }
        if string {
            pending = [value]
            while let id = pending.popLast() {
                switch tree[id].kind {
                case .string:
                    tree.commandOutput.append(.literal(id))
                case .member where importedText(id, in: tree, owners: commandTextOwners):
                    tree.commandOutput.append(.textProperty(id))
                case .reference where tree.text(id) == binding:
                    tree.commandOutput.append(.input)
                case .binary where tree.text(id) == "+":
                    pending.append(contentsOf: tree.children(id).reversed())
                default:
                    throw tree.file.error(Int(tree[id].offset), "expected literals or the current input joined by '+'")
                }
            }
            tree.commandOutput.append(.lineBreak)
        } else {
            let result = tree.append(.exit, at: start, children: [value])
            let body = tree.append(.block, at: start, children: [result])
            let slot = tree.functions.count
            tree.commandOutput.append(.integer(slot))
            tree.functions.append(Function(name: "$output\(slot - first)", offset: start, parameters: [],
                                           result: "Int", body: body, endOffset: token.offset))
        }
    }
}

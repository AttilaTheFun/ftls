extension Parser {
    // Only the executable root opts in. Keep the original expression nodes
    // and positions so ordinary lookup and type checking see each call.
    mutating func parseCommandOutput() throws {
        guard tree.file.name.split(separator: "/").last == "main.swift" else {
            throw error("top-level command output requires main.swift")
        }
        let first = tree.functions.count
        while token.kind != .end {
            let start = token.offset
            guard token.text == "print", tree.commandOutput.count < 128 else {
                throw error("expected at most 128 print statements at the end of main.swift")
            }
            let call = try expression().id
            let arguments = tree.children(call)
            guard tree[call].kind == .call, tree.text(call) == "print",
                  arguments.count == 1, let value = arguments.first, tree[value].kind != .argument else {
                throw tree.file.error(start, "expected print of one unlabeled Int or String literal")
            }
            if tree[value].kind == .string {
                tree.commandOutput.append(.literal(value))
            } else {
                let result = tree.append(.exit, at: start, children: [value])
                let body = tree.append(.block, at: start, children: [result])
                let slot = tree.functions.count
                tree.commandOutput.append(.integer(slot))
                tree.functions.append(Function(name: "$output\(slot - first)", offset: start, parameters: [],
                                               result: "Int", body: body, endOffset: token.offset))
            }
            try separator(atTopLevel: true)
        }
        tree.restrict(.file, from: first)
    }
}

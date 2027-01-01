@_spi(PackageCommands) import FTLSCore

/// A WASI Preview 1 command. Only include the streams used in main.swift.
/// When both are needed fd_write precedes fd_read.
struct WasmCommand {
    static let textLimit = 65_536 - 32
    private enum Output {
        // A nil span is the line just read by readLine().
        case line([Range<Int>?], fixed: Int, copies: Int)
        case integer(Int)
        case read, otherwise, endRead
    }
    private var outputs = [Output]()
    private var text = [UInt8]()
    private var hasIntegers = false
    private let readsInput, writesOutput: Bool
    var statusOffset: Int? { readsInput ? Int(CommandInput.status) : nil }
    var importCount: Int { (readsInput ? 1 : 0) + (writesOutput ? 1 : 0) }

    private static func streams(_ trees: [FileTree]) -> (read: Bool, write: Bool) {
        var read = false, write = false
        for tree in trees {
            for piece in tree.commandOutput {
                switch piece {
                case .readLine: read = true
                case .integer, .lineBreak: write = true
                case .otherwise, .endRead, .literal, .input, .textProperty: break
                }
            }
        }
        return (read, write)
    }

    static func importCount(_ trees: [FileTree]) -> Int {
        let use = streams(trees)
        return (use.read ? 1 : 0) + (use.write ? 1 : 0)
    }

    init(_ trees: [FileTree], _ index: Index, _ environment: WasmEnvironment) throws {
        let entries = trees.filter { $0.file.name.split(separator: "/").last == "main.swift" }
        guard let entry = entries.first else {
            let file = trees.first?.file ?? SourceFile(name: "<command>", source: "")
            throw file.error(0, "command requires main.swift")
        }
        guard entries.count == 1 else { throw entries[1].file.error(0, "multiple command entries") }
        (readsInput, writesOutput) = Self.streams(trees)
        let names = (writesOutput ? ["print"] : []) + (readsInput ? ["readLine"] : [])
        for name in names {
            let shadows = entry.moduleImports.contains { id in
                environment.imports[entry.text(id)]?.contains { $0.name == name } == true
            }
            guard !shadows, environment.imports[name] == nil, index.values?.overloads[name] == nil else {
                throw entry.file.error(0, "cannot use a shadowed \(name) in a command")
            }
        }

        var remaining = Self.textLimit
        let imported = Set(entry.moduleImports.map(entry.text))
        let textModules = environment.textModules.filter { imported.contains($0.target) }
        let prefix = trees.prefix { $0.file.name != entry.file.name }.reduce(0) { $0 + $1.functions.count }
        var pending = 32, first = 32, copies = 0
        var pieces = [Range<Int>?]()
        for output in entry.commandOutput {
            // Keep neighboring literals together, including the newline.
            switch output {
            case .textProperty(let id):
                let offset = Int(entry[id].offset)
                guard let base = entry.children(id).first else {
                    throw entry.file.error(offset, "expected a text namespace")
                }
                let owner = entry.text(base), name = entry.text(id)
                let matches = textModules.filter { $0.members.contains { $0.owner == owner } }
                if !matches.isEmpty, index.values?.resolve(owner, file: entry.file.name) != nil {
                    let imports = matches.map(\.target).joined(separator: ", ")
                    throw entry.file.error(offset,
                        "local type '\(owner)' shadows a text namespace from \(imports), not supported yet")
                }
                guard matches.count == 1, index.values?.overloads[owner] == nil,
                      !imported.contains(owner),
                      !imported.contains(where: { environment.imports[$0]?.contains { $0.name == owner } == true }),
                      let member = matches[0].members.first(where: { $0.owner == owner && $0.name == name }) else {
                    throw entry.file.error(offset, "expected one directly imported text property '\(owner).\(name)'")
                }
                guard member.bytes.count < remaining else { throw Self.limit(entry, offset) }
                remaining -= member.bytes.count
                text += member.bytes
                continue
            case .literal(let id):
                let bytes = try entry.stringLiteralValue(id).utf8
                guard bytes.count < remaining else { throw Self.limit(entry, Int(entry[id].offset)) }
                remaining -= bytes.count
                text += bytes
                continue
            default: break
            }
            if case .lineBreak = output {
                guard remaining > 0 else { throw Self.limit(entry, 0) }
                remaining -= 1
                text.append(10)
            }
            let end = 32 + text.count
            if pending < end {
                pieces.append(pending..<end)
                pending = end
            }
            switch output {
            case .literal, .textProperty: break
            case .lineBreak:
                outputs.append(.line(pieces, fixed: end - first, copies: copies))
                pieces = []
                first = end
                copies = 0
            case .readLine: outputs.append(.read)
            case .input:
                pieces.append(nil)
                copies += 1
            case .otherwise: outputs.append(.otherwise)
            case .endRead: outputs.append(.endRead)
            case .integer(let slot):
                let function = entry.functions[slot]
                let local = prefix + slot
                guard index.declarations.indices.contains(local),
                      index.declarations[local].function.name == function.name else {
                    throw entry.file.error(function.offset, "unsupported command function layout")
                }
                // Worst case is the eleven characters in -2147483648 plus LF.
                guard remaining >= 12 else { throw Self.limit(entry, function.offset) }
                remaining -= 12
                hasIntegers = true
                outputs.append(.integer(environment.first + local))
            }
        }
    }

    private static func limit(_ tree: FileTree, _ offset: Int) -> CompilerDiagnostic {
        tree.file.error(offset, "command output could exceed 65504 UTF-8 bytes")
    }

    func image(_ declarations: [Declaration], _ chunks: [[UInt8]], _ configuration: Configuration) -> [UInt8] {
        let writer = declarations.count + importCount
        let formatter = writer + (writesOutput ? 1 : 0)
        let reader = formatter + (hasIntegers ? 1 : 0)
        let start = reader + (readsInput ? 2 : 0)
        var module = WasmBuffer()
        module.bytes = [0,97,115,109,1,0,0,0]
        var types = WasmBuffer(), imports = WasmBuffer(), functions = WasmBuffer()
        var signatures: [Signature: Int] = [:]
        let write = Signature(parameters: [.i32, .i32, .i32, .i32], result: .i32)
        imports.unsigned(importCount)
        let streams = (writesOutput ? ["fd_write"] : []) + (readsInput ? ["fd_read"] : [])
        for name in streams {
            imports.name("wasi_snapshot_preview1")
            imports.name(name)
            imports.byte(0)
            imports.unsigned(types.register(write, in: &signatures))
        }
        let defined = start + 1 - importCount
        functions.unsigned(defined)
        for declaration in declarations {
            functions.unsigned(types.register(declaration.signature, in: &signatures))
        }
        if writesOutput {
            functions.unsigned(types.register(Signature(parameters: [.i32, .i32], result: .void), in: &signatures))
        }
        if hasIntegers {
            functions.unsigned(types.register(Signature(parameters: [.i32], result: .void), in: &signatures))
        }
        if readsInput {
            functions.unsigned(types.register(Signature(parameters: [], result: .i32), in: &signatures))
            functions.unsigned(types.register(Signature(parameters: [.i32], result: .i32), in: &signatures))
        }
        functions.unsigned(types.register(Signature(parameters: [], result: .void), in: &signatures))
        var table = WasmBuffer()
        table.unsigned(signatures.count)
        table.bytes += types.bytes
        module.section(1, table)
        if importCount > 0 { module.section(2, imports) }
        module.section(3, functions)
        var memory = WasmBuffer()
        let pages = readsInput ? CommandInput.pages : 1
        memory.bytes = [1,1,pages,pages]
        module.section(5, memory)
        var globals = WasmBuffer()
        globals.bytes = [readsInput ? 4 : 2,0x7f,1]
        globals.literal(.i32, UInt64(configuration.wasmFuel ?? 0))
        // A command can run only once, including during a host write.
        globals.bytes += [0x0b,0x7f,1,0x41,0,0x0b]
        if readsInput {
            for bound in [65_504, CommandInput.inputLimit] {
                globals.bytes += [0x7f,1]
                globals.literal(.i32, bound)
                globals.byte(0x0b)
            }
        }
        module.section(6, globals)
        var exports = WasmBuffer()
        exports.byte(2)
        exports.name("memory")
        exports.bytes += [2,0]
        exports.name("_start")
        exports.byte(0)
        exports.unsigned(start)
        module.section(7, exports)

        var code = WasmBuffer()
        code.unsigned(defined)
        for chunk in chunks { code.bytes += chunk }
        if writesOutput { code.chunk(Self.writer(meterOutput: readsInput)) }
        if hasIntegers { code.chunk(Self.formatter(writer: writer)) }
        if readsInput {
            code.chunk(CommandInput.read(decode: reader + 1, importIndex: writesOutput ? 1 : 0))
            code.chunk(CommandInput.decode())
        }
        var body = WasmBuffer()
        body.bytes = readsInput ? [1,1,0x7f] : [0]
        if readsInput {
            body.literal(.i32, CommandInput.status)
            body.bytes += [0x41,0, 0x3a,0,0] // clear even before refusing a second start
        }
        body.bytes += [0x23,1]
        body.trapIf()
        body.bytes += [0x41,1,0x24,1]
        for output in outputs {
            switch output {
            case .otherwise: body.byte(0x05)
            case .endRead: body.byte(0x0b)
            case .read:
                body.consumeFuel()
                body.local(0x10, reader)
                body.bytes += [0x22,0, 0x04,0x40] // end pointer is zero only for EOF
            case .line(let pieces, let fixed, let copies):
                body.consumeFuel()
                if copies != 0 { body.checkLine(fixed: fixed, copies: copies) }
                for piece in pieces {
                    if let span = piece {
                        body.literal(.i32, UInt64(span.lowerBound))
                        body.literal(.i32, UInt64(span.upperBound))
                        body.local(0x10, writer)
                    } else {
                        body.bytes += [0x20,0]
                        body.literal(.i32, CommandInput.text)
                        body.bytes += [0x4b, 0x04,0x40] // nonempty line
                        body.literal(.i32, CommandInput.text)
                        body.bytes += [0x20,0]
                        body.local(0x10, writer)
                        body.byte(0x0b)
                    }
                }
            case .integer(let slot):
                body.consumeFuel()
                body.local(0x10, slot)
                body.local(0x10, formatter)
            }
        }
        body.byte(0x0b)
        code.chunk(body)
        module.section(10, code)
        if !text.isEmpty {
            var data = WasmBuffer()
            data.bytes = [1,0]
            data.literal(.i32, 32)
            data.byte(0x0b)
            data.unsigned(text.count)
            data.bytes += text
            module.section(11, data)
        }
        return module.bytes
    }

    /// Memory [0, 8) is a single WASI ciovec, [8, 12) the byte count,
    /// [20, 32) the longest signed wasm32 Int line including its newline.
    private static func formatter(writer: Int) -> WasmBuffer {
        var b = WasmBuffer()
        // Local 0 is the input. Locals 1 and 2 are magnitude and cursor.
        b.bytes = [1,2,0x7f]
        b.bytes += [0x41,31, 0x41,10, 0x3a,0,0] // LF at offset 31
        b.bytes += [0x41,31, 0x21,2]
        b.bytes += [0x20,0, 0x21,1]
        b.bytes += [0x20,0, 0x41,0, 0x48, 0x04,0x40] // if input < 0
        b.bytes += [0x41,0, 0x20,0, 0x6b, 0x21,1, 0x0b] // 0 - input, including Int.min
        b.bytes += [0x03,0x40] // do at least one digit, including zero
        b.bytes += [0x20,2, 0x41,1, 0x6b, 0x22,2] // --cursor
        b.bytes += [0x20,1, 0x41,10, 0x70, 0x41,48, 0x6a, 0x3a,0,0] // '0' + magnitude % 10
        b.bytes += [0x20,1, 0x41,10, 0x6e, 0x22,1, 0x0d,0, 0x0b] // repeat while magnitude /= 10
        b.bytes += [0x20,0, 0x41,0, 0x48, 0x04,0x40]
        b.bytes += [0x20,2, 0x41,1, 0x6b, 0x22,2, 0x41,45, 0x3a,0,0, 0x0b] // '-'
        b.bytes += [0x20,2, 0x41,32]
        b.local(0x10, writer)
        b.byte(0x0b)
        return b
    }

    /// Write exactly [cursor, end) using a single ciovec. Keep both bounds
    /// in locals across the host call. A short write can split a UTF-8
    /// scalar, but cannot expose a byte from the next literal.
    private static func writer(meterOutput: Bool) -> WasmBuffer {
        var b = WasmBuffer()
        b.bytes = [1,1,0x7f] // parameters cursor, end and local 2 = written
        if meterOutput {
            // Each occurrence of the line counts, even when printed twice.
            b.bytes += [0x20,1, 0x20,0, 0x6b, 0x23,2, 0x4b]
            b.commandLimit(2)
            b.bytes += [0x23,2, 0x20,1, 0x20,0, 0x6b, 0x6b, 0x24,2]
        }
        b.bytes += [0x03,0x40]
        b.bytes += [0x41,0, 0x20,0, 0x36,2,0] // iov.buf = cursor
        b.bytes += [0x41,4, 0x20,1, 0x20,0, 0x6b, 0x36,2,0] // iov.len = end - cursor
        b.bytes += [0x41,8, 0x41,0, 0x36,2,0] // nwritten = 0
        b.bytes += [0x41,1, 0x41,0, 0x41,1, 0x41,8, 0x10,0] // fd_write(1, 0, 1, 8)
        b.trapIf()
        b.bytes += [0x41,8, 0x28,2,0, 0x22,2, 0x45] // nwritten == 0
        b.trapIf()
        b.bytes += [0x20,2, 0x20,1, 0x20,0, 0x6b, 0x4b] // nwritten > remaining (unsigned)
        b.trapIf()
        b.bytes += [0x20,0, 0x20,2, 0x6a, 0x22,0, 0x20,1, 0x49, 0x0d,0, 0x0b]
        b.byte(0x0b)
        return b
    }
}

private extension WasmBuffer {
    mutating func name(_ value: String) {
        unsigned(value.utf8.count)
        bytes += value.utf8
    }
}

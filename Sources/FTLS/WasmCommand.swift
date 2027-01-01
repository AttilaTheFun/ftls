@_spi(PackageCommands) import FTLSCore

/// A WASI Preview 1 command. Only commands with print import fd_write.
struct WasmCommand {
    private enum Output {
        case literal(Range<Int>)
        case integer(Int)
    }
    private var outputs = [Output]()
    private var text = [UInt8]()
    private var hasIntegers = false
    var importCount: Int { writesOutput ? 1 : 0 }
    private var writesOutput: Bool { !outputs.isEmpty }

    static func importCount(_ trees: [FileTree]) -> Int {
        trees.contains { !$0.commandOutput.isEmpty } ? 1 : 0
    }

    init(_ trees: [FileTree], _ index: Index, _ environment: WasmEnvironment) throws {
        let entries = trees.filter { $0.file.name.split(separator: "/").last == "main.swift" }
        guard let entry = entries.first else {
            let file = trees.first?.file ?? SourceFile(name: "<command>", source: "")
            throw file.error(0, "command requires main.swift")
        }
        guard entries.count == 1 else { throw entries[1].file.error(0, "multiple command entries") }
        if entry.commandOutput.isEmpty { return }
        let shadows = entry.moduleImports.contains { id in
            environment.imports[entry.text(id)]?.contains { $0.name == "print" } == true
        }
        guard !shadows, environment.imports["print"] == nil, index.values?.overloads["print"] == nil else {
            throw entry.file.error(0, "cannot use a shadowed print in a command")
        }

        var remaining = 65_536 - 32
        let prefix = trees.prefix { $0.file.name != entry.file.name }.reduce(0) { $0 + $1.functions.count }
        for output in entry.commandOutput {
            switch output {
            case .literal(let id):
                let bytes = try entry.stringLiteralValue(id).utf8
                guard bytes.count < remaining else { throw Self.limit(entry, Int(entry[id].offset)) }
                remaining -= bytes.count + 1
                let start = text.count + 32
                text += bytes
                text.append(10)
                outputs.append(.literal(start..<(text.count + 32)))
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
        let start = formatter + (hasIntegers ? 1 : 0)
        var module = WasmBuffer()
        module.bytes = [0,97,115,109,1,0,0,0]
        var types = WasmBuffer(), imports = WasmBuffer(), functions = WasmBuffer()
        var signatures: [Signature: Int] = [:]
        let write = Signature(parameters: [.i32, .i32, .i32, .i32], result: .i32)
        imports.unsigned(importCount)
        if writesOutput {
            imports.name("wasi_snapshot_preview1")
            imports.name("fd_write")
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
        functions.unsigned(types.register(Signature(parameters: [], result: .void), in: &signatures))
        var table = WasmBuffer()
        table.unsigned(signatures.count)
        table.bytes += types.bytes
        module.section(1, table)
        if importCount > 0 { module.section(2, imports) }
        module.section(3, functions)
        var memory = WasmBuffer()
        memory.bytes = [1,1,1,1]
        module.section(5, memory)
        var globals = WasmBuffer()
        globals.bytes = [2,0x7f,1]
        globals.literal(.i32, UInt64(configuration.wasmFuel ?? 0))
        // A command can run only once, including during a host write.
        globals.bytes += [0x0b,0x7f,1,0x41,0,0x0b]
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
        if writesOutput { code.chunk(Self.writer()) }
        if hasIntegers { code.chunk(Self.formatter(writer: writer)) }
        var body = WasmBuffer()
        body.bytes = [0,0x23,1]
        body.trapIf()
        body.bytes += [0x41,1,0x24,1]
        for output in outputs {
            body.consumeFuel()
            switch output {
            case .integer(let slot):
                body.local(0x10, slot)
                body.local(0x10, formatter)
            case .literal(let span):
                body.literal(.i32, UInt64(span.lowerBound))
                body.literal(.i32, UInt64(span.upperBound))
                body.local(0x10, writer)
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
    private static func writer() -> WasmBuffer {
        var b = WasmBuffer()
        b.bytes = [1,1,0x7f] // parameters cursor, end and local 2 = written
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

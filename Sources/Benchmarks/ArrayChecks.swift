import Foundation

/// Exercise both sides of the Swift calling convention, including the
/// two-register result of removeFirst and cleanup on nonlocal exits.
func verifyNativeArrays(_ root: URL, _ temp: URL, _ driver: String) throws {
    let dir = temp.appendingPathComponent("ArrayABI")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }
    let library = """
        public func copyInput(_ value: [UInt8]) -> [UInt8] { value }
        public func mix(_ input: [UInt8], _ count: Int) -> [UInt8] {
            var a = copyInput(input)
            var b = [UInt8](repeating: 1, count: count)
            guard !a.isEmpty else { return b }
            for byte in a {
                let first = a.removeFirst()
                a.append(first ^ 1)
                for i in 0..<count {
                    var scratch = b
                    scratch[i] ^= first
                    if byte == 5 { continue }
                    if byte == 7 { break }
                    if byte == 9 { return scratch }
                    b[i] = scratch[i]
                }
            }
            if b.isEmpty { return a }
            return b
        }
        public func rotate(_ input: [Int]) -> [Int] {
            var output = input
            if output.isEmpty { return output }
            let first = output.removeFirst()
            output.append(first)
            return output
        }
        public func equal(_ a: [UInt8], _ b: [UInt8]) -> Bool { a == b }
        public func forward(_ input: [Int]) -> [Int] { rotate(input) }
        public func advanced(_ a: [Int], _ flag: Bool) -> [Int] {
            var b = flag ? forward(a) : a
            b = Array(b.dropFirst()) + [a.count]
            b.insert(7, at: 0)
            return b
        }
        public func choose(_ n: Int, _ a: [Int]) -> [Int] {
            switch n {
            case 0: []
            case 1: a
            default: advanced(advanced(a, true), false)
            }
        }
        public func inspect(_ input: [UInt8]) -> Int {
            if !equal(copyInput(input), copyInput(input)) { return -1 }
            if input.isEmpty || copyInput(input).count == 0 { return 0 }
            let alias = input
            for byte in input {
                let temporary = alias
                if byte == 9 { return temporary.count }
            }
            return 0
        }
        """
    let host = """
        @inline(never) func address(_ input: [UInt8]) -> UInt {
            input.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress!) }
        }
        for k in 0..<32 {
            let input = (0..<k).map { UInt8(truncatingIfNeeded: $0 * (k + 1)) }
            let original = input.map { $0 }
            for count in 0..<12 {
                let output = mix(input, count)
                precondition(input == original)
                print(output)
            }
            let words = [Int.min, -k, Int.max] + Array(0..<k)
            print(choose(k, words), advanced(words, false), advanced([], true))
            precondition(forward(words) == Array(words.dropFirst()) + [.min])
            precondition(equal(input, original) && !equal(input, input + [1]))
        }
        precondition(forward([]).isEmpty)
        // With no outstanding borrows, Swift should keep the backing
        // storage when mutating a uniquely owned, nonempty native array.
        var buffer = [UInt8](repeating: 9, count: 1024)
        let initial = address(buffer)
        for _ in 0..<10000 { precondition(inspect(buffer) == 1024) }
        buffer[0] = 42
        precondition(address(buffer) == initial)
        """
    try library.write(toFile: path("Buffers.swift"), atomically: true, encoding: .utf8)
    try host.write(toFile: path("main.swift"), atomically: true, encoding: .utf8)
    let app = path("app")
    try run(["swiftc", path("Buffers.swift"), path("main.swift"), "-o", app])
    let reference = try run([app])
    for mode in ["-Onone", "-O"] {
        try run([driver, "-module-name", "Buffers", "--ftls-runtime", "--fast", mode,
                 "--ftls-declarations", path("API.swift"), "-c", path("Buffers.swift"), "-o", path("Buffers.o")])
        try run(["swiftc", mode, root.appendingPathComponent("Sources/FTLSRuntime/Arrays.swift").path,
                 path("Buffers.o"), path("API.swift"), path("main.swift"), "-o", app])
        guard try run([app]) == reference else { throw Failure("array result differs in \(mode)") }
    }
    print("Array ABI, iteration, copy-on-write and cleanup checks passed")
}

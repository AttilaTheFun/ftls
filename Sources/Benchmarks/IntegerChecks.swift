import Foundation
import FTLS

/// Compare identical programs on the official Swift toolchain, the native
/// emitter and an independent Wasm engine. Include count and value types
/// of different widths. An extremal negative count cannot be negated.
func verifyIntegerOperations(_ temp: URL, nativeOnly: Bool) throws {
    let directory = temp.appendingPathComponent("IntegerChecks")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    func path(_ file: String) -> URL { directory.appendingPathComponent(file) }
    try verifyInlineArrays(directory, nativeOnly: nativeOnly)
    let source = """
        enum Reading: Equatable {
            case missing, value(Int32), enabled(Bool)
        }
        func reading(_ n: Int32) -> Reading {
            if n == 0 { return .missing }
            if n < 0 { return .enabled(n == -1) }
            return Reading.value(n)
        }
        public func payload(_ n: Int32) -> Int32 {
            let sample: Reading = reading(n)
            if case .missing = sample { return 70 }
            if case let .value(x) = sample, x > 10 { return x }
            return switch sample {
            case .missing: -1
            case .value(let x): x + 3
            case let .enabled(flag): flag ? 25 : 9
            }
        }
        public func compareReadings(_ m: Int32, _ n: Int32) -> Bool {
            reading(m) == reading(n)
        }
        struct Panel {
            let base: Int32
            let border: Int32 = 2
            var width: Int32? = nil
            var height: Int32?
            var visible = true

            func area(_ scale: Int32) -> Int32 {
                if !visible { return 0 }
                let w = width ?? base
                let h = height ?? base
                return (w + border) * (h + border) * scale
            }
        }

        public func measure(_ x: Int32) -> Int32 {
            let a = Panel(base: x)
            let b = Panel(base: 5, height: x)
            let c = Panel(base: x, width: x + 1, visible: false)
            return a.area(2) + b.area(3) + c.area(4)
        }
        struct Dimensions { let height: Int32 }
        struct Frame { let size: Dimensions }
        public func projected(_ n: Int32, _ present: Bool) -> Int32 {
            let frame: Frame? = present ? Frame(size: Dimensions(height: n)) : nil
            return frame.map(\\.size.height) ?? -1
        }
        struct Packet {
            let frame: Frame?
            func divided(_ scale: Int32) -> Int32? {
                if let frame { return frame.size.height * scale }
                return nil
            }
        }
        public func chained(_ n: Int32, _ present: Bool) -> Int32 {
            let frame: Frame? = n > 0 ? Frame(size: Dimensions(height: n)) : nil
            let packet: Packet? = present ? Packet(frame: frame) : nil
            let height = packet?.frame?.size.height ?? -2
            return height + (packet?.divided(42 / n) ?? -1)
        }
        public func mapped(_ n: Int32, _ present: Bool) -> Int32 {
            let candidate: Int32? = present ? n : nil
            return candidate.map { 42 / $0 }.flatMap { value in value > 0 ? value : nil } ?? -1
        }
        public func choosePair(_ a: Bool, _ b: Bool, _ enabled: Bool) -> Int32 {
            let result: Int32 = switch (a, b) {
            case (false, false) where enabled: 14
            case (false, false): 10
            case (true, false), (false, true): 20
            case (true, true): 30
            }
            return result
        }
        public func grouped(_ n: Int32) -> Int32 {
            var result: Int32 = 0
            for i in 0..<n {
                switch i {
                case 0, 1: continue
                case 2...3: break
                default: return result + i
                }
                result += 10
            }
            return result
        }
        public func implicit(_ n: UInt8) -> Int32 {
            switch n {
            case 1, 2, 3...5: 5
            default: 7
            }
        }
        public func classify(_ n: UInt8) -> Int32 {
            switch n {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): return 1
            case 48..<58: return 2
            case 95, 45: return 3
            default: return 4
            }
        }
        public func signedByte(_ n: Int32) -> Int8 { Int8(n) }
        public func unsignedWord(_ n: UInt32) -> Int16 { Int16(n) }
        public func narrow(_ n: Int64) -> UInt8 { UInt8(n) }
        public func extend(_ n: Int8) -> Int64 { Int64(n) }
        public func signed(_ n: Int64) -> Int8 { Int8(n) }
        public func byte(_ x: UInt8, _ n: Int64) -> UInt8 {
            var y: UInt8 = x
            y <<= n
            y ^= (x >> n) | (x & 3)
            return ~y
        }
        public func tiny(_ x: Int8, _ n: Int64) -> Int8 { (x >> n) ^ (x << n) }
        public func wide(_ x: Int64, _ n: Int64) -> Int64 { (x << n) ^ (x >> n) }
        public func small(_ x: UInt16, _ n: UInt64) -> UInt16 { x >> n | x << 3 }
        public func exactMask(_ x: UInt8, _ y: UInt8) -> UInt8 { (x & 15) * (y & 17) }
        public func signedMask(_ x: Int8, _ y: Int8) -> Int8 { (x & 16) * (y & 8) }
        public func wideMask(_ x: UInt64) -> UInt64 { (x & 4294967296) * (x & 4294967296) }
        public func changedMask(_ x: UInt8, _ y: UInt8) -> UInt8 {
            var v: UInt8 = x & 1
            if y > 0 { v = x }
            return v * y
        }
        public func gfProduct(_ x: UInt8, _ y: UInt8) -> UInt8 {
            var z = 0
            for shift in stride(from: 7, through: 0, by: -1) {
                z = (z << 1) ^ ((z >> 7) * 285)
                z ^= Int((y >> shift) & 1) * Int(x)
            }
            return UInt8(z & 255)
        }
        public func shifts(_ x: UInt8, _ y: UInt8) -> UInt8 {
            var bits = gfProduct(x, y)
            for shift in 0..<8 { bits ^= x << shift }
            for shift in 0...8 { bits ^= y >> shift }
            for shift in stride(from: 7, through: -1, by: -1) { bits ^= x >> shift }
            return bits
        }
        public func reverse(_ x: UInt8) -> UInt8 {
            var y: UInt8 = 0
            for j in stride(from: 7, through: 0, by: -1) {
                if x >> j & 1 == 0 { continue }
                y |= 1 << (7 - j)
            }
            return y
        }
        public func inclusive(_ start: Int8, _ end: Int8) -> Int32 {
            var count: Int32 = 0
            for i in start...end {
                count += 1
                if i == end { continue }
            }
            for _ in stride(from: end, through: start, by: -1) { count += 1 }
            return count
        }
        """
    let host = """
        for a in [false, true] { for b in [false, true] { for flag in [false, true] {
            print(choosePair(a, b, flag))
        } } }
        for i in 0...6 { print(grouped(Int32(i))) }
        for i in 0..<256 { print(classify(UInt8(i)), implicit(UInt8(i))) }
        for x in Int32(-2048)...2048 { print(measure(x)) }
        print(projected(0, false), projected(-2, true), projected(6, true))
        for m: Int32 in [-2, -1, 0, 1, 2, 55] {
            print(payload(m))
            for n: Int32 in [-2, -1, 0, 1, 2, 55] { print(compareReadings(m, n) ? 1 : 0) }
        }
        print(chained(0, false), chained(-2, true), chained(6, true))
        print(mapped(0, false), mapped(-2, true), mapped(6, true))
        print(signedByte(-128), signedByte(127), unsignedWord(0), unsignedWord(32767))
        let counts: [Int64] = [.min, -129, -65, -64, -63, -32, -16, -8, -7, -1, 0, 1, 7, 8, 15, 16, 32, 63, 64, 65, .max]
        for n in counts {
            for i in 0..<256 {
                print(narrow(Int64(i)), extend(Int8(i-128)), signed(Int64(i-128)), byte(UInt8(i), n), tiny(Int8(i-128), n), small(UInt16(60000 + i), UInt64(bitPattern: n)))
            }
            for x: Int64 in [.min, -5, -1, 0, 3, .max] { print(wide(x, n)) }
        }
        for i in 0..<256 { print(reverse(UInt8(i)), shifts(UInt8(i), UInt8(255-i))) }
        for x in UInt8.min...UInt8.max {
            print((UInt8.min...UInt8.max).map { String(gfProduct(x, $0)) }.joined(separator: ","))
        }
        print(exactMask(255, 255), signedMask(0, 8), wideMask(0), changedMask(255, 1))
        print(inclusive(-128, 127))
        """
    let wasmHost = """
        const {exports: f} = new WebAssembly.Instance(new WebAssembly.Module(require("fs").readFileSync(process.argv[1])));
        for (const [fn,input] of [[f.narrow,256n],[f.narrow,-1n],[f.signed,-129n],[f.signed,128n],
            [f.signedByte,-129],[f.signedByte,128],[f.signedByte,-2147483648],
            [f.unsignedWord,32768],[f.unsignedWord,4294967295]]) {
            try { fn(input); throw Error("invalid conversion accepted"); }
            catch(e) { if (!(e instanceof WebAssembly.RuntimeError)) throw e; }
        }
        for (let a=0; a<=1; ++a) for (let b=0; b<=1; ++b) for (let flag=0; flag<=1; ++flag) {
            console.log(f.choosePair(a,b,flag));
        }
        for (let i=0; i<=6; ++i) console.log(f.grouped(i));
        for (let i=0; i<256; ++i) console.log(f.classify(i), f.implicit(i));
        for (let x=-2048; x<=2048; x++) console.log(f.measure(x));
        console.log(f.projected(0,0), f.projected(-2,1), f.projected(6,1));
        for (const m of [-2, -1, 0, 1, 2, 55]) {
            console.log(f.payload(m));
            for (const n of [-2, -1, 0, 1, 2, 55]) console.log(f.compareReadings(m, n));
        }
        console.log(f.chained(0,0), f.chained(-2,1), f.chained(6,1));
        console.log(f.mapped(0,0), f.mapped(-2,1), f.mapped(6,1));
        console.log(f.signedByte(-128), f.signedByte(127), f.unsignedWord(0), f.unsignedWord(32767));
        const min = -(1n<<63n), max = -min - 1n;
        for (const n of [min,-129n,-65n,-64n,-63n,-32n,-16n,-8n,-7n,-1n,0n,1n,7n,8n,15n,16n,32n,63n,64n,65n,max]) {
            for (let i=0; i<256; ++i) console.log(f.narrow(BigInt(i)), f.extend(i-128).toString(), f.signed(BigInt(i-128)), f.byte(i,n), f.tiny(i-128,n), f.small(60000+i,n));
            for (const x of [min,-5n,-1n,0n,3n,max]) console.log(f.wide(x,n).toString());
        }
        for (let i=0; i<256; ++i) console.log(f.reverse(i), f.shifts(i,255-i));
        for (let x=0; x<256; ++x) console.log(Array.from({length:256}, (_,y) => f.gfProduct(x,y)).join(","));
        console.log(f.exactMask(255,255), f.signedMask(0,8), f.wideMask(0n).toString(), f.changedMask(255,1));
        for (const call of [()=>f.signedMask(16,8), ()=>f.wideMask(4294967296n), ()=>f.changedMask(255,2)]) {
            try { call(); throw Error("invalid product accepted"); }
            catch(e) { if (!(e instanceof WebAssembly.RuntimeError)) throw e; }
        }
        console.log(f.inclusive(-128,127));
        """
    try host.write(to: path("main.swift"), atomically: true, encoding: .utf8)
    try source.write(to: path("Bits.swift"), atomically: true, encoding: .utf8)
    let executable = path("app").path
    try linkNative(["swiftc", path("Bits.swift").path, path("main.swift").path, "-o", executable])
    let expected = try run([executable])
    func check(_ output: String, _ label: String) throws {
        guard output != expected else { return }
        let mismatch = zip(output.split(separator: "\n"), expected.split(separator: "\n")).enumerated()
            .first { $0.element.0 != $0.element.1 }
        throw Failure("\(label) bit operation mismatch \(String(describing: mismatch))")
    }
    for optimize in [false, true] {
        let options = FTLS.Configuration(typeChecking: .fast, optimize: optimize)
        if !nativeOnly {
            let bytes = try Compiler(configuration: options).compile(source)
            try Data(bytes).write(to: path("Bits.wasm"))
            try check(run(["node", "-e", wasmHost, path("Bits.wasm").path]), "Wasm")
        }
        if let platform = hostPlatform {
            let compiler = Compiler(configuration: options, module: NativeModule("Bits"))
            var session = compiler.makeSession()
            session.update(SourceFile(name: "Bits", source: source))
            let product = try session.compile(to: .arm64(platform))
            try Data(product.bytes).write(to: path("Bits.o"))
            guard let api = session.moduleInterface else { throw Failure("missing integer interface") }
            try api.swiftDeclarations().write(to: path("API.swift"), atomically: true, encoding: .utf8)
            try linkNative(["swiftc", path("API.swift").path, path("Bits.o").path, path("main.swift").path, "-o", executable])
            try check(run([executable]), "ARM64")
        }
    }
    print("Shift counts, bit operators and inclusive stride passed at both optimization levels")
}

// Keep the public boundary scalar. The array helper uses FTLS's private
// calling convention, including a multi-lane result on both targets.
private func verifyInlineArrays(_ directory: URL, nativeOnly: Bool) throws {
    func path(_ file: String) -> String { directory.appendingPathComponent(file).path }
    let source = """
        struct Entry { let id: Int; var amount: Int; var busy: Bool }
        func changed(_ input: [Entry], _ i: Int) -> [Entry] {
            var a = input
            a[i].amount *= 2
            a[i].busy = true
            return a
        }
        public func arrayProbe(_ n: Int) -> Int {
            var entries: [Entry] = []
            var ids: [Int] = []
            for i in 0..<n {
                entries.append(Entry(id: i, amount: i + 1, busy: false))
                ids.append(i)
            }
            if entries.isEmpty { return ids.count }
            let saved = ids
            let old = entries
            let i = n - 1
            ids[i] = 42
            entries[i] = Entry(id: ids[i], amount: n, busy: false)
            let next = changed(entries, i)
            if !next[i].busy || old[i].busy || entries[i].busy { return -1 }
            return saved[i] + old[i].id + next[i].id + entries[i].amount + next[i].amount
        }
        public func indexed(_ i: Int) -> Int {
            var a: [Int] = [7]
            a[i] = 9
            return a[i]
        }

        struct Row {
            let id: Int
            let row: Int
            let col: Int
            let merging: Bool
        }

        struct Cursor {
            var i: Int
            mutating func bump() -> Int {
                i += 1
                return i + 10
            }
        }

        func shadow(_ x: Int) -> Int {
            var x = 2
            func g() -> Int { return x }
            x += 1
            return g()
        }

        public func evaluation(_ i: Int) -> Int {
            if shadow(i) != 3 { return -1 }
            var s = Cursor(i: i)
            var a: [Int] = [3, 5, 7]
            func f() -> Int { a[0] + a[1] }
            a[s.i] = s.bump()
            a[i] += f()
            return a[0] * 10000 + a[1] * 100 + a[2]
        }

        public func visited(_ n: Int, _ mode: Int, _ op: Int) -> Int {
            var rows: [Row] = []
            for i in 0..<n {
                rows.append(Row(id: i, row: i / 4, col: i % 4, merging: i % 2 == 0))
            }
            var visits = 0
            var id = -1
            func matches(_ item: Row) -> Bool {
                visits = item.id == visits ? visits : -1000
                visits += 1
                return mode == 0 || mode == 1 && item.merging || mode == 2 && item.id == id
            }
            id = n / 2
            if op == 0 {
                let found = rows.firstIndex(where: { matches($0) })
                return (found ?? -1) * 100 + visits
            }
            if op == 3 {
                let first = rows.first(where: matches)
                return (first?.id ?? -1) * 100 + visits
            }
            if op == 4 {
                let found = rows.contains(where: matches)
                return (found ? 100 : 0) + visits
            }
            if op == 1 {
                rows = rows.filter(matches)
            } else {
                rows.removeAll { item in matches(item) }
            }
            var result = visits * 100 + rows.count
            for i in 0..<rows.count { result = (result * 37 + rows[i].id) % 10000019 }
            return result
        }

        public func chooseCell(_ occupied: Int, _ turn: Int) -> Int {
            var free: [(Int, Int)] = []
            for row in 0..<4 {
                for col in 0..<4 where row * 4 + col >= occupied {
                    free.append((row, col))
                }
            }
            guard !free.isEmpty else { return -1 }
            let picked = free[(turn * 7 + occupied) % free.count]
            return picked.0 * 4 + picked.1
        }

        public func pairCopy(_ n: Int) -> Int {
            var pairs: [(key: Int, flag: Bool)] = []
            for i in 0..<n { pairs.append((i, i % 2 == 0)) }
            let saved = pairs
            let index = n / 2
            pairs[index].key += 7
            pairs[index].1 = !saved[index].flag
            let current = pairs[index]
            let original = saved[index]
            return original.key * 1000 + current.0 * 10 + (current.flag ? 2 : 0) + (original.1 ? 1 : 0)
        }

        public func lookup(_ n: Int, _ row: Int, _ col: Int) -> Int {
            var tiles: [Row] = []
            for i in 0..<n {
                tiles.append(Row(id: i, row: i / 8, col: i / 2 % 4, merging: i % 3 == 0))
            }
            let id = tiles.first { !$0.merging && $0.row == row && $0.col == col }?.id ?? -1
            let found = tiles.contains(where: { $0.id >= 16 })
            return id * 2 + (found ? 1 : 0)
        }

        public func locate(_ n: Int, _ row: Int, _ col: Int) -> Int {
            var tiles: [Row] = []
            for i in 0..<n {
                tiles.append(Row(id: i, row: i / 4, col: i % 4, merging: i % 2 == 0))
            }
            var updated = tiles.filter { !$0.merging }
            if let index = updated.firstIndex(where: { $0.row == row && $0.col == col }) {
                let id = updated[index].id
                updated.removeAll(where: { $0.id == id && !$0.merging })
                return 1000 * id + 100 * updated.count + index
            }
            return -1
        }
        """
    let main = """
        for i in 0...32 { print(arrayProbe(i)) }
        print(indexed(0))
        for n in 1...32 { print(pairCopy(n)) }
        for n in 0...16 { for turn in 0..<32 { print(chooseCell(n, turn)) } }
        for i in 0...1 { print(evaluation(i)) }
        for n in 0...32 {
            for mode in 0...3 {
                for op in 0...4 { print(visited(n, mode, op)) }
            }
            for row in -1...8 {
                for col in -1...4 {
                    print(locate(n, row, col))
                    print(lookup(n, row, col))
                }
            }
        }
        """
    try (source + "\n" + main).write(toFile: path("main.swift"), atomically: true, encoding: .utf8)
    try linkNative(["swiftc", path("main.swift"), "-o", path("stock")])
    let expected = try run([path("stock")])
    for optimize in [false, true] {
        let compiler = Compiler(configuration: .init(typeChecking: .fast, optimize: optimize))
        if !nativeOnly {
            try Data(compiler.compile(source)).write(to: directory.appendingPathComponent("arrays.wasm"))
            let host = """
                const {exports:f}=new WebAssembly.Instance(new WebAssembly.Module(require("fs").readFileSync(process.argv[1])));
                for(let i=0;i<=32;i++) console.log(f.arrayProbe(i));
                console.log(f.indexed(0));
                for(let n=1;n<=32;n++) console.log(f.pairCopy(n));
                for(let n=0;n<=16;n++) for(let t=0;t<32;t++) console.log(f.chooseCell(n,t));
                for(let i=0;i<=1;i++) console.log(f.evaluation(i));
                for(let n=0;n<=32;n++){
                    for(let m=0;m<=3;m++) for(let op=0;op<=4;op++) console.log(f.visited(n,m,op));
                    for(let r=-1;r<=8;r++) for(let c=-1;c<=4;c++) {
                        console.log(f.locate(n,r,c));
                        console.log(f.lookup(n,r,c));
                    }
                }
                for (const [fn,i] of [[f.arrayProbe,33],[f.indexed,-1],[f.indexed,1],[f.pairCopy,0],[f.pairCopy,33]]) {
                    require("assert").throws(()=>fn(i), WebAssembly.RuntimeError);
                }
                """
            guard try run(["node", "-e", host, path("arrays.wasm")]) == expected else { throw Failure("Wasm array mismatch") }
        }
        if let platform = hostPlatform {
            try Data(compiler.compile(source, to: .arm64(platform))).write(to: directory.appendingPathComponent("arrays.o"))
            let api = """
                @_silgen_name("arrayProbe") func arrayProbe(_ n: Int) -> Int
                @_silgen_name("indexed") func indexed(_ i: Int) -> Int
                @_silgen_name("chooseCell") func chooseCell(_ occupied: Int, _ turn: Int) -> Int
                @_silgen_name("pairCopy") func pairCopy(_ n: Int) -> Int
                @_silgen_name("evaluation") func evaluation(_ i: Int) -> Int
                @_silgen_name("visited") func visited(_ n: Int, _ mode: Int, _ op: Int) -> Int
                @_silgen_name("lookup") func lookup(_ n: Int, _ row: Int, _ col: Int) -> Int
                @_silgen_name("locate") func locate(_ n: Int, _ row: Int, _ col: Int) -> Int
                """
            try (api + "\n" + main).write(toFile: path("main.swift"), atomically: true, encoding: .utf8)
            try linkNative(["swiftc", path("main.swift"), path("arrays.o"), "-o", path("arrays")])
            guard try run([path("arrays")]) == expected else { throw Failure("ARM64 array mismatch") }
        }
    }
}

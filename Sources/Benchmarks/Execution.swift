import Foundation
import FTLS

/// Keep the input-dependent loop in the generated function. The host times
/// one call and consumes the result on each trial. All languages implement
/// the same UInt32 wrapping recurrence and branch.
private let swiftLoop = """
public func numericLoop(_ n: UInt32, _ seed: UInt32) -> UInt32 {
    var x: UInt32 = seed
    var i: UInt32 = 0
    while i < n {
        x = x &* 33 &+ i
        if x > 1000000000 { x = x &+ 17 }
        i = i &+ 1
    }
    return x
}
"""

private let cLoop = """
unsigned numericLoop(unsigned n, unsigned seed) {
    unsigned x = seed;
    unsigned i = 0;
    while (i < n) {
        x = x * 33 + i;
        if (x > 1000000000) { x = x + 17; }
        i = i + 1;
    }
    return x;
}
"""

private let zigLoop = """
export fn numericLoop(n: u32, seed: u32) u32 {
    var x = seed;
    var i: u32 = 0;
    while (i < n) {
        x = x *% 33 +% i;
        if (x > 1000000000) { x = x +% 17; }
        i = i +% 1;
    }
    return x;
}
"""

private let rustLoop = """
#[no_mangle]
pub extern "C" fn numericLoop(n: u32, seed: u32) -> u32 {
    let mut x = seed;
    let mut i = 0;
    while i < n {
        x = x * 33 + i;
        if x > 1000000000 { x += 17; }
        i += 1;
    }
    x
}
"""

private func goLoop(_ runs: Int) -> String {
    """
    package main
    import ("fmt"; "time")
    //go:noinline
    func numericLoop(n, seed uint32) uint32 {
        x := seed
        var i uint32
        for i < n {
            x = x * 33 + i
            if x > 1000000000 { x += 17 }
            i++
        }
        return x
    }
    func main() {
        for seed := uint32(0); seed <= \(runs); seed++ {
            start := time.Now()
            x := numericLoop(1000000, seed)
            ns := time.Since(start).Nanoseconds()
            fmt.Printf("%d %d\\n", x, ns)
        }
    }
    """
}

private func hostC(_ runs: Int) -> String {
    """
    #include <time.h>
    #include <stdio.h>
    extern unsigned numericLoop(unsigned, unsigned);
    int main(void) {
        for (unsigned seed = 0; seed <= \(runs); ++seed) {
            struct timespec begin, end;
            clock_gettime(CLOCK_MONOTONIC, &begin);
            unsigned x = numericLoop(1000000, seed);
            clock_gettime(CLOCK_MONOTONIC, &end);
            long ns = (end.tv_sec-begin.tv_sec)*1000000000L + end.tv_nsec-begin.tv_nsec;
            printf("%u %ld\\n", x, ns);
        }
    }
    """
}

private func expected(_ seed: Int) -> UInt32 {
    var x = UInt32(seed)
    for i: UInt32 in 0..<1_000_000 {
        x = x &* 33 &+ i
        if x > 1_000_000_000 { x = x &+ 17 }
    }
    return x
}

func compareExecution(_ temp: URL, driver: String?, runs: Int, platform: ARM64Platform) throws {
    let oracle = (0...runs).map(expected)
    let host = temp.appendingPathComponent("numericHost.o")
    try run(["clang", "-O2", "-c", "-x", "c", "-", "-o", host.path], input: hostC(runs))
    let exposed = "@_cdecl(\"numericLoop\")\n" + swiftLoop
    var commands = [
        ("swift", exposed, ["swiftc", "-parse-as-library", "-Onone", "-c"]),
        ("swift", exposed, ["swiftc", "-parse-as-library", "-O", "-c"]),
        ("c", cLoop, ["clang", "-O0", "-c"]),
        // FTLC -c emits a private intermediate that the system linker
        // cannot consume. Compile the same timing host with FTLC.
        ("cpp", cLoop + "\n" + hostC(runs), ["ftlc", "-O0"]),
        ("rs", rustLoop, ["rustc", "--crate-type=lib", "--emit=obj", "-C", "overflow-checks=off"]),
        ("zig", zigLoop, ["zig", "build-obj", "-O", "Debug"]),
        ("go", goLoop(runs), ["go", "build", "-gcflags=-N -l"]),
    ]
    if let driver { commands.insert(("swift", swiftLoop, [driver, "--target", platform.flag]), at: 0) }
    let binary = temp.appendingPathComponent("numeric")
    let object = temp.appendingPathComponent("numeric.o")
    for (ext, source, command) in commands {
        let tool = command[0]
        guard tool == driver || available(tool) else { continue }
        let input = temp.appendingPathComponent("numeric." + ext)
        try source.write(to: input, atomically: true, encoding: .utf8)
        if ext == "go" || tool == "ftlc" {
            try run(command + ["-o", binary.path, input.path])
        } else {
            let args = ext == "zig" ? [input.path, "-femit-bin=" + object.path] : ["-o", object.path, input.path]
            try run(command + args)
            let linker = tool == "swiftc" ? "swiftc" : "clang"
            try run([linker, host.path, object.path, "-o", binary.path])
            try FileManager.default.removeItem(at: object)
        }
        let output = try run([binary.path]).split(separator: "\n")
        guard output.count == oracle.count else { throw Failure("\(tool) produced invalid timing output") }
        var times: [Double] = []
        for (seed, line) in output.enumerated() {
            let parts = line.split(separator: " ")
            guard parts.count == 2, UInt32(parts[0]) == oracle[seed], let ns = Double(parts[1]), ns > 0 else {
                throw Failure("\(tool) incorrect recurrence at seed \(seed), expected \(oracle[seed]), got \(line)")
            }
            if seed > 0 { times.append(ns / 1_000_000) }
        }
        let size = try fileSize(binary)
        print("runtime \(command.joined(separator: " ")) executable_bytes=\(size) ms=\(times)")
        try FileManager.default.removeItem(at: binary)
    }
}

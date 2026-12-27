import FTLS
import Testing

@Test func swiftFreeFunctionSymbols() {
    func symbol(_ name: String, _ params: [String], _ result: String, labels: [String]? = nil) -> String? {
        SwiftSymbol.function(module: "Demo", name: name, labels: labels ?? Array(repeating: "_", count: params.count),
                             parameters: params, result: result)
    }
    #expect(symbol("answer", [], "Int") == "$s4Demo6answerSiyF")
    #expect(symbol("one", ["Int"], "Int") == "$s4Demo3oneyS2iF")
    #expect(symbol("one", ["Int"], "Int", labels: ["n"]) == "$s4Demo3one1nS2i_tF")
    #expect(symbol("ignore", ["Int"], "Void") == "$s4Demo6ignoreyySiF")
    #expect(symbol("add", ["Int", "Int"], "Int") == "$s4Demo3addyS2i_SitF")
    #expect(symbol("add", ["Int", "Int"], "Int", labels: ["_", "plus"]) == "$s4Demo3add_4plusS2i_SitF")
    #expect(symbol("isReady", ["Bool"], "Bool") == "$s4Demo7isReadyyS2bF")
    #expect(symbol("runDemo", ["Float"], "Double") == "$s4Demo03runA0ySdSfF")
    #expect(symbol("add", ["UInt8"], "Int") == nil)
    #expect(symbol("1x", ["Int"], "Bool") == nil)
    #expect(symbol("duplicate", ["Int"], "Int", labels: ["duplicate"]) == nil)
}

@Test func readStockInterface() throws {
    let header = """
        // swift-interface-format-version: 1.0
        // swift-compiler-version: Swift version 6
        // swift-module-flags: -target aarch64-unknown-linux-gnu -module-name Demo
        import Swift

        """
    func parse(_ s: String) throws -> ModuleInterface {
        try ModuleInterface(swiftInterface: .init(name: "Demo.swiftinterface", source: header + s), platform: .linux)
    }
    let result = try parse("public func add(_ a: Swift.Int, _ b: Swift.Int) -> Swift.Int")
    #expect(result.exports.first?.symbol == "$s4Demo3addyS2i_SitF")
    #expect(try parse(result.swiftDeclarations()) == result)
    #expect(try parse("public func add(_ a: Swift::Int, _ b: Swift::Int) -> Swift::Int") == result)
    for invalid in ["public struct A {}", "public func bad(_ x: Swift.String)",
                    "public func bad() async", "public func bad() throws", "public func bad() {}",
                    "public func bad(_ n: Int = 0)", "@_silgen_name(\"bad$\") public func bad(_ c: Swift.Character)"] {
        #expect(throws: CompilerDiagnostic.self) { try parse(invalid) }
    }
    #expect(throws: CompilerDiagnostic.self) {
        try ModuleInterface(swiftInterface: .init(name: "Demo.swiftinterface", source: header), platform: .macOS)
    }
}

// The compiler's private representation of a generic integer. Keep the
// actual conforming type, including its width, until the final write.
public final class IntegerValue {
    fileprivate let value: any FixedWidthInteger
    fileprivate init(_ value: any FixedWidthInteger) { self.value = value }
}

@_silgen_name("ftls1_integer_copy")
public func integerCopy(_ value: IntegerValue) -> IntegerValue { value }

@_silgen_name("ftls1_integer_release")
public func integerRelease(_ value: consuming IntegerValue) {}

@_silgen_name("ftls1_integer_exact")
public func integerExact(_ type: any FixedWidthInteger.Type, _ number: Double) -> IntegerValue? {
    func make<T: FixedWidthInteger>(_ type: T.Type) -> IntegerValue? {
        guard let result = T(exactly: number) else { return nil }
        return IntegerValue(result)
    }
    return make(type)
}

@_silgen_name("ftls1_integer_constant")
public func integerConstant(_ type: any FixedWidthInteger.Type, _ which: Int) -> IntegerValue {
    func make<T: FixedWidthInteger>(_ type: T.Type) -> IntegerValue {
        switch which {
        case 0: return IntegerValue(T.zero)
        case 1: return IntegerValue(T.min)
        default: return IntegerValue(T.max)
        }
    }
    return make(type)
}

@_silgen_name("ftls1_integer_store")
public func integerStore(_ input: consuming IntegerValue, _ output: UnsafeMutableRawPointer) {
    func write<T: FixedWidthInteger>(_ value: T) {
        output.initializeMemory(as: T.self, to: value)
    }
    write(input.value)
}

@_silgen_name("ftls1_integer_type")
public func integerType(_ wide: Bool) -> any FixedWidthInteger.Type {
    if wide { return Int64.self }
    return Int.self
}

@_silgen_name("ftls1_integer_word")
public func integerWord(_ input: consuming IntegerValue) -> Int64 {
    Int64(input.value)
}

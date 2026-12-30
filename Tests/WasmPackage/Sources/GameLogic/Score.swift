import Arithmetic

func scale(_ x: Int32) -> Int32 { x - 1 }

public func score(_ x: Int32) -> Int32 {
    Arithmetic.adjust(twice(x), by: scale(x))
}

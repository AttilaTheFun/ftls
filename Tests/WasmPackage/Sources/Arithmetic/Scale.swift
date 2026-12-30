func scale(_ x: Int32) -> Int32 { x * 2 }

public func twice(_ x: Int32) -> Int32 { scale(x) }

public func adjust(_ x: Int32, by amount: Int32) -> Int32 { x + amount }

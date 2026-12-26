// ftls:prove clampChannel(x: *) -> 0...255
func clampChannel(_ x: Int32) -> Int32 {
    if x < 0 { return 0 }
    if x > 255 { return 255 }
    return x
}

// ftls:prove brighten(x: 0...255, amount: 0...255) -> 0...255
func brighten(_ x: Int32, _ amount: Int32) -> Int32 {
    clampChannel(x + amount)
}

// ftls:prove fromSensor(x: *) -> 0...255
func fromSensor(_ x: Int32) -> Int32 {
    brighten(clampChannel(x), 10)
}

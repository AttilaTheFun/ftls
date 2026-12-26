// ftls:prove unsafeBrightness(x: *) -> 0...255
func unsafeBrightness(_ x: Int32) -> Int32 {
    let y: Int32 = x + 10
    if y < 0 { return 0 }
    if y > 255 { return 255 }
    return y
}

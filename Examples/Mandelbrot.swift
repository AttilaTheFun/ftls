func escape(_ cx: Double, _ cy: Double, _ limit: Int32) -> Int32 {
    var x: Double = 0
    var y: Double = 0
    var i: Int32 = 0
    while i < limit && x * x + y * y <= 4.0 {
        let next: Double = x * x - y * y + cx
        y = 2.0 * x * y + cy
        x = next
        i = i + 1
    }
    return i
}

// Sum iteration counts over a square image for a reproducible checksum.
func mandelbrot(_ side: Int32) -> Int32 {
    var sum: Int32 = 0
    var row: Int32 = 0
    while row < side {
        var column: Int32 = 0
        while column < side {
            let x: Double = Double(column) * 3.0 / Double(side) - 2.0
            let y: Double = Double(row) * 3.0 / Double(side) - 1.5
            sum = sum + escape(x, y, 64)
            column = column + 1
        }
        row = row + 1
    }
    return sum
}

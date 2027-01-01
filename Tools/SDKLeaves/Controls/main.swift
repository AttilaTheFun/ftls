import CoreGraphics

// Executed on the target. Never substitute the host's MemoryLayout.
private func record<T>(_ type: T.Type, _ fields: (String, String, PartialKeyPath<T>)...) {
    print("record", String(reflecting: type), MemoryLayout<T>.size, MemoryLayout<T>.stride, MemoryLayout<T>.alignment)
    for (name, fieldType, path) in fields {
        print("field", name, fieldType, MemoryLayout<T>.offset(of: path)!)
    }
}

record(CGFloat.self, ("native", "Swift.Double", \.native))
record(CGPoint.self, ("x", "CoreGraphics.CGFloat", \.x), ("y", "CoreGraphics.CGFloat", \.y))
record(CGSize.self, ("width", "CoreGraphics.CGFloat", \.width), ("height", "CoreGraphics.CGFloat", \.height))
record(CGRect.self, ("origin", "CoreGraphics.CGPoint", \.origin), ("size", "CoreGraphics.CGSize", \.size))

let values: [Double] = [-12.75, -0.0, 0, 0.125, 6.125, 7.75, 10.625, 20.5]
let boxes = [
    CGRect(x: -12.75, y: 6.125, width: 20.5, height: 4.5),
    CGRect(x: 7.75, y: 10.625, width: -20.5, height: -4.5),
    CGRect(x: 0.125, y: -12.75, width: 0.0, height: 0.125),
    .zero,
]
for box in boxes {
    let x = box.origin.x.native, y = box.origin.y.native
    let width = box.size.width.native, height = box.size.height.native
    for u in values + [x, (x + width).nextDown, (x + width).nextUp] {
        for v in values + [y, (y + height).nextDown, (y + height).nextUp] {
            let target = CGPoint(x: u, y: v)
            let shifted = move(box, target.x, target.y)
            let equal = sameSize(box.size, CGSize(width: u, height: v))
            let row = [x, y, width, height, u, v, shifted.origin.x.native, shifted.origin.y.native,
                       shifted.size.width.native, shifted.size.height.native]
            print("sample", hit(box, target) ? 1 : 0, equal ? 1 : 0,
                  row.map { String($0.bitPattern, radix: 16) }.joined(separator: " "))
        }
    }
}

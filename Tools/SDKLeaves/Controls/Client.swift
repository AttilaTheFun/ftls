import CoreGraphics

public func hit(_ box: CGRect, _ point: CGPoint) -> Bool {
    box.contains(point)
}

public func sameSize(_ a: CGSize, _ b: CGSize) -> Bool {
    CGSizeEqualToSize(a, b)
}

public func move(_ box: CGRect, _ x: CGFloat, _ y: CGFloat) -> CGRect {
    box.offsetBy(dx: x, dy: y)
}

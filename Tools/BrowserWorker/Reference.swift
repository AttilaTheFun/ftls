@main
enum Reference {
    static func main() {
        for i in 0...512 {
            let r = radiusV1(Float(i) / 512, 1.25, 0.625, 0.375)
            print(r.bitPattern)
        }
    }
}

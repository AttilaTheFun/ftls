// Build in the pinned Isomer examples module. Run beside the two
// Storybook executables named stock and mixed. See Applications.md.
import Foundation
import IsomerHeadless

struct Problem: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct Item: Codable, Equatable {
    let kind, label, identifier: String
    let x, y, width, height: Double
    let layer, depth: Int

    init(_ item: HeadlessLayout.Item) {
        (kind, label, identifier) = (item.kind, item.label, item.identifier)
        (x, y) = (item.frame.x, item.frame.y)
        (width, height) = (item.frame.width, item.frame.height)
        (layer, depth) = (item.layer, item.depth)
    }
}

func capture(_ binary: String, story: String, width: Int, height: Int) throws -> [Item] {
    let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let app = try HeadlessApp(executable: directory.appendingPathComponent(binary).path,
                              environment: ["ISO_STORYBOOK_STORY": story,
                                            "ISO_HEADLESS_WIDTH": String(width),
                                            "ISO_HEADLESS_HEIGHT": String(height)])
    defer { app.quit() }
    try app.wait(for: "Result")
    let layout = try app.layout()
    guard layout.width == Double(width), layout.height == Double(height) else {
        throw Problem("Unexpected window \(layout.width) × \(layout.height)")
    }
    let items = layout.items.map(Item.init)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let name = "\(binary).\(story).\(width)x\(height).json"
    try encoder.encode(items).write(to: directory.appendingPathComponent(name), options: .atomic)
    return items
}

func validate(_ items: [Item], story: String) throws {
    guard let start = items.lastIndex(where: { $0.kind == "text" && $0.label == "Result" }) else {
        throw Problem("Missing result heading")
    }
    let content = items.suffix(from: start + 1)
    func text(_ label: String) throws -> Item {
        let matches = content.filter { $0.kind == "text" && $0.label == label }
        guard matches.count == 1, let item = matches.first, item.width > 0, item.height > 0 else {
            throw Problem("Missing, duplicated or empty text frame for \(label)")
        }
        return item
    }
    if story == "layout.grid" {
        let columns = [["Planet", "Earth", "Mars", "Jupiter"],
                       ["Moons", "1", "2", "95"], ["Day", "24 h", "24.6 h", "9.9 h"]]
        var lastX = -Double.infinity
        for column in columns {
            let frames = try column.map(text)
            let x = frames[0].x
            print("  \(column[0]) x=\(frames.map(\.x))")
            guard x > lastX, frames.allSatisfy({ $0.x == x }),
                  zip(frames, frames.dropFirst()).allSatisfy({ $0.y + $0.height <= $1.y }) else {
                throw Problem("Grid column alignment or row order differs at \(column[0])")
            }
            lastX = x
        }
    } else {
        if story == "layout.stacks" {
            _ = try text("VStack, trailing")
            _ = try text("aligned")
        }
        let shapes = content.filter { $0.kind == "shape" }
        for shape in shapes {
            print("  \(shape.label.prefix(64)) \(shape.x),\(shape.y) \(shape.width)×\(shape.height)")
        }
        guard shapes.count == 5, shapes.allSatisfy({
            $0.width > 0 && $0.height > 0 && $0.label.contains(" rgba=")
        }) else { throw Problem("Expected five filled shapes with nonempty frames") }
    }
}

var failures = 0
for (width, height) in [(390, 844), (768, 1024)] {
    for story in ["layout.grid", "layout.stacks", "shapes.basic"] {
        do {
            let stock = try capture("stock", story: story, width: width, height: height)
            let mixed = try capture("mixed", story: story, width: width, height: height)
            print("\(story) \(width)×\(height) stock=\(stock.count) mixed=\(mixed.count) equal=\(stock == mixed)")
            if stock != mixed {
                if let difference = zip(stock, mixed).first(where: { $0 != $1 }) {
                    print("  first difference \(difference)")
                }
                throw Problem("Layout mismatch")
            }
            try validate(stock, story: story)
        } catch {
            failures += 1
            print("FAILED \(story) \(width)×\(height) \(error)")
        }
    }
}
if failures != 0 { exit(1) }

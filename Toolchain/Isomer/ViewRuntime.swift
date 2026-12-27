import Foundation
import SwiftUI

/// Isomer adapter for compiled view builders. Only the Swift host owns
/// SwiftUI values. The native body borrows an integer handle synchronously.
/// A nested render gets a fresh slot, and defer removes its references.
@MainActor
private final class Builder {
    enum Element {
        case text(Text)
        case view(AnyView)

        var erased: AnyView {
            switch self {
            case .text(let value): AnyView(value)
            case .view(let value): value
            }
        }
    }

    struct Group {
        enum Layout { case vertical, horizontal, depth, grid, row }
        var layout: Layout = .vertical
        var alignment: Int = 0
        var spacing: CGFloat?
        var verticalSpacing: CGFloat?
        var items: [Element] = []
    }

    static var active: [Builder] = []
    static func current(_ id: UInt) -> Builder {
        precondition(id == active.count && !active.isEmpty)
        return active[active.count - 1]
    }
    let bindings: [Binding<Bool>]
    init(bindings: [Binding<Bool>]) { self.bindings = bindings }

    var groups = [Group()]
    var bytes: [UInt8] = []
    var labelTitle: String?
    var keys: [LocalizedStringKey.StringInterpolation] = []

    func string() -> String {
        defer { bytes.removeAll(keepingCapacity: true) }
        return String(decoding: bytes, as: UTF8.self)
    }

    func wrap<V: View>(_ modify: (AnyView) -> V) {
        let view = pop().erased
        append(.view(AnyView(modify(view))))
    }

    func append(_ item: Element) { groups[groups.count - 1].items.append(item) }
    func pop() -> Element { groups[groups.count - 1].items.removeLast() }
    func update(_ modify: (Text) -> Text) {
        guard case .text(let text) = pop() else { preconditionFailure("expected Text") }
        append(.text(modify(text)))
    }

    func finishGroup() {
        precondition(groups.count > 1)
        let group = groups.removeLast()
        let items = group.items.map(\.erased)
        switch group.layout {
        case .horizontal:
            let alignment: VerticalAlignment = [.center, .top, .bottom][group.alignment]
            append(.view(AnyView(HStack(alignment: alignment, spacing: group.spacing) {
                ForEach(items.indices, id: \.self) { items[$0] }
            })))
        case .vertical:
            let alignment: HorizontalAlignment = [.center, .leading, .trailing][group.alignment]
            append(.view(AnyView(VStack(alignment: alignment, spacing: group.spacing) {
                ForEach(items.indices, id: \.self) { items[$0] }
            })))
        case .depth:
            append(.view(AnyView(ZStack(alignment: Self.alignments[group.alignment]) {
                ForEach(items.indices, id: \.self) { items[$0] }
            })))
        case .grid:
            append(.view(AnyView(Grid(alignment: Self.alignments[group.alignment],
                                      horizontalSpacing: group.spacing, verticalSpacing: group.verticalSpacing) {
                ForEach(items.indices, id: \.self) { items[$0] }
            })))
        case .row:
            append(.view(AnyView(GridRow {
                ForEach(items.indices, id: \.self) { items[$0] }
            })))
        }
    }

    static let alignments: [Alignment] = [.center, .leading, .trailing, .top, .bottom, .topLeading,
                                          .topTrailing, .bottomLeading, .bottomTrailing]
    static let colors: [Color] = [.primary, .secondary, .red, .orange, .blue, .green, .purple, .pink]
    static let fonts: [Font] = [.largeTitle, .title, .title2, .title3, .headline, .body, .callout,
                                .subheadline, .footnote, .caption, .caption2]
    static let weights: [Font.Weight] = [.ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black]
    static let designs: [Font.Design] = [.default, .monospaced, .rounded, .serif]
}

@MainActor
public func renderFTLSBody(_ build: (UInt) -> Void) -> AnyView {
    renderFTLSBody(build, bindings: [])
}

/// State storage belongs to the host View. Controls retain only the
/// projected binding and label, never the transient builder context.
@MainActor
public func renderFTLSBody(_ build: (UInt) -> Void, bindings: [Binding<Bool>]) -> AnyView {
    let builder = Builder(bindings: bindings)
    Builder.active.append(builder)
    defer { Builder.active.removeLast() }
    build(UInt(Builder.active.count))
    precondition(builder.groups.count == 1 && builder.groups[0].items.count == 1 && builder.bytes.isEmpty && builder.labelTitle == nil && builder.keys.isEmpty)
    return builder.pop().erased
}

@MainActor @_silgen_name("ftls_view1_readBool")
public func readBool(_ id: UInt, _ slot: Int) -> Bool {
    Builder.current(id).bindings[slot].wrappedValue
}

@MainActor @_silgen_name("ftls_view1_toggleTitle")
public func toggleTitle(_ id: UInt, _ slot: Int) {
    let builder = Builder.current(id)
    builder.append(.view(AnyView(Toggle(builder.string(), isOn: builder.bindings[slot]))))
}

@MainActor @_silgen_name("ftls_view1_toggleLabel")
public func toggleLabel(_ id: UInt, _ slot: Int) {
    let builder = Builder.current(id)
    let label = builder.pop().erased
    builder.append(.view(AnyView(Toggle(isOn: builder.bindings[slot]) { label })))
}

@MainActor @_silgen_name("ftls_view1_disabled")
public func disableView(_ id: UInt, _ disabled: Bool) {
    Builder.current(id).wrap { $0.disabled(disabled) }
}

@MainActor @_silgen_name("ftls_view1_keyString")
public func keyString(_ id: UInt) {
    let builder = Builder.current(id)
    let value = builder.string()
    builder.keys[builder.keys.count - 1].appendInterpolation(value)
}

@MainActor @_silgen_name("ftls_view1_bytes")
public func appendUTF8(_ id: UInt, _ low: UInt64, _ high: UInt64, _ count: Int) {
    let builder = Builder.current(id)
    precondition((1...16).contains(count))
    for index in 0..<count {
        let word = index < 8 ? low : high
        builder.bytes.append(UInt8(truncatingIfNeeded: word >> (8 * (index % 8))))
    }
}

@MainActor @_silgen_name("ftls_view1_text")
public func appendText(_ id: UInt, _ verbatim: Bool) {
    let builder = Builder.current(id)
    let text = builder.string()
    builder.append(.text(verbatim ? Text(verbatim: text) : Text(LocalizedStringKey(text))))
}

@MainActor @_silgen_name("ftls_view1_stack")
public func beginStack(_ id: UInt, _ horizontal: Bool, _ alignment: Int, _ spaced: Bool, _ spacing: Double) {
    Builder.current(id).groups.append(.init(layout: horizontal ? .horizontal : .vertical, alignment: alignment, spacing: spaced ? CGFloat(spacing) : nil))
}

@MainActor @_silgen_name("ftls_view1_end")
public func endStack(_ id: UInt) { Builder.current(id).finishGroup() }

@MainActor @_silgen_name("ftls_view1_font")
public func fontStyle(_ id: UInt, _ style: Int) {
    let builder = Builder.current(id)
    switch builder.pop() {
    case .text(let text): builder.append(.text(text.font(Builder.fonts[style])))
    case .view(let view): builder.append(.view(AnyView(view.font(Builder.fonts[style]))))
    }
}

@MainActor @_silgen_name("ftls_view1_weight")
public func fontWeight(_ id: UInt, _ weight: Int) {
    Builder.current(id).update { $0.fontWeight(Builder.weights[weight]) }
}

@MainActor @_silgen_name("ftls_view1_system")
public func systemFont(_ id: UInt, _ size: Double, _ weight: Int, _ design: Int) {
    Builder.current(id).update {
        $0.font(.system(size: CGFloat(size), weight: Builder.weights[weight], design: Builder.designs[design]))
    }
}

@MainActor @_silgen_name("ftls_view1_bold")
public func boldText(_ id: UInt) { Builder.current(id).update { $0.bold() } }

@MainActor @_silgen_name("ftls_view1_italic")
public func italicText(_ id: UInt) { Builder.current(id).update { $0.italic() } }

@MainActor @_silgen_name("ftls_view1_monospaced")
public func monospacedText(_ id: UInt) { Builder.current(id).update { $0.monospaced() } }

@MainActor @_silgen_name("ftls_view1_tracking")
public func tracking(_ id: UInt, _ value: Double) {
    let builder = Builder.current(id)
    switch builder.pop() {
    case .text(let text): builder.append(.text(text.tracking(CGFloat(value))))
    case .view(let view): builder.append(.view(AnyView(view.tracking(CGFloat(value)))))
    }
}

@MainActor @_silgen_name("ftls_view1_kerning")
public func kerning(_ id: UInt, _ value: Double) {
    Builder.current(id).update { $0.kerning(CGFloat(value)) }
}

@MainActor @_silgen_name("ftls_view1_custom")
public func customFont(_ id: UInt, _ size: Double, _ fixed: Bool, _ bold: Bool) {
    let builder = Builder.current(id)
    let name = builder.string()
    let font = fixed ? Font.custom(name, fixedSize: CGFloat(size)) : Font.custom(name, size: CGFloat(size))
    builder.update { $0.font(bold ? font.bold() : font) }
}

@MainActor @_silgen_name("ftls_view1_fixedSize")
public func fixedSize(_ id: UInt, _ horizontal: Bool, _ vertical: Bool) {
    Builder.current(id).wrap { $0.fixedSize(horizontal: horizontal, vertical: vertical) }
}

@MainActor @_silgen_name("ftls_view1_digits")
public func digits(_ id: UInt) { Builder.current(id).update { $0.monospacedDigit() } }

@MainActor @_silgen_name("ftls_view1_lines")
public func lines(_ id: UInt, _ count: Int) { Builder.current(id).wrap { $0.lineLimit(count) } }

@MainActor @_silgen_name("ftls_view1_scale")
public func scale(_ id: UInt, _ value: Double) {
    Builder.current(id).wrap { $0.minimumScaleFactor(CGFloat(value)) }
}

@MainActor @_silgen_name("ftls_view1_width")
public func frameWidth(_ id: UInt, _ width: Double, _ alignment: Int) {
    let position: Alignment = [.center, .leading, .trailing][alignment]
    Builder.current(id).wrap { $0.frame(width: CGFloat(width), alignment: position) }
}

@MainActor @_silgen_name("ftls_view1_labelTitle")
public func labelTitle(_ id: UInt) {
    let builder = Builder.current(id)
    precondition(builder.labelTitle == nil)
    builder.labelTitle = builder.string()
}

@MainActor @_silgen_name("ftls_view1_label")
public func appendLabel(_ id: UInt) {
    let builder = Builder.current(id)
    guard let title = builder.labelTitle else { preconditionFailure("expected label title") }
    builder.labelTitle = nil
    builder.append(.view(AnyView(Label(title, systemImage: builder.string()))))
}

@MainActor @_silgen_name("ftls_view1_labelStyle")
public func labelStyle(_ id: UInt, _ style: Int) {
    let builder = Builder.current(id)
    switch style {
    case 0: builder.wrap { $0.labelStyle(.automatic) }
    case 1: builder.wrap { $0.labelStyle(.titleAndIcon) }
    case 2: builder.wrap { $0.labelStyle(.iconOnly) }
    case 3: builder.wrap { $0.labelStyle(.titleOnly) }
    default: preconditionFailure("invalid label style")
    }
}

@MainActor @_silgen_name("ftls_view1_expand")
public func expandWidth(_ id: UInt, _ alignment: Int) {
    let position: Alignment = [.center, .leading, .trailing][alignment]
    Builder.current(id).wrap { $0.frame(maxWidth: .infinity, alignment: position) }
}

@MainActor @_silgen_name("ftls_view1_textAlignment")
public func textAlignment(_ id: UInt, _ alignment: Int) {
    let position: TextAlignment = [.center, .leading, .trailing][alignment]
    Builder.current(id).wrap { $0.multilineTextAlignment(position) }
}

@MainActor @_silgen_name("ftls_view1_truncation")
public func truncate(_ id: UInt, _ mode: Int) {
    let position: Text.TruncationMode = [.head, .middle, .tail][mode]
    Builder.current(id).wrap { $0.truncationMode(position) }
}

@MainActor @_silgen_name("ftls_view1_beginKey")
public func beginKey(_ id: UInt) {
    Builder.current(id).keys.append(.init(literalCapacity: 0, interpolationCount: 0))
}

@MainActor @_silgen_name("ftls_view1_keyLiteral")
public func keyLiteral(_ id: UInt) {
    let builder = Builder.current(id)
    let literal = builder.string()
    builder.keys[builder.keys.count - 1].appendLiteral(literal)
}

@MainActor @_silgen_name("ftls_view1_keyText")
public func keyText(_ id: UInt) {
    let builder = Builder.current(id)
    guard case .text(let text) = builder.pop() else { preconditionFailure("expected Text interpolation") }
    builder.keys[builder.keys.count - 1].appendInterpolation(text)
}

@MainActor @_silgen_name("ftls_view1_keyImage")
public func keyImage(_ id: UInt) {
    let builder = Builder.current(id)
    let image = Image(systemName: builder.string())
    builder.keys[builder.keys.count - 1].appendInterpolation(image)
}

@MainActor @_silgen_name("ftls_view1_endKey")
public func endKey(_ id: UInt) {
    let builder = Builder.current(id)
    let key = LocalizedStringKey(stringInterpolation: builder.keys.removeLast())
    builder.append(.text(Text(key)))
}

@MainActor @_silgen_name("ftls_view1_underline")
public func underlineText(_ id: UInt, _ color: Int) {
    Builder.current(id).update { $0.underline(color: color == 0 ? nil : Builder.colors[color - 1]) }
}

@MainActor @_silgen_name("ftls_view1_strike")
public func strikeText(_ id: UInt, _ color: Int) {
    Builder.current(id).update { $0.strikethrough(color: color == 0 ? nil : Builder.colors[color - 1]) }
}

@MainActor @_silgen_name("ftls_view1_color")
public func textColor(_ id: UInt, _ color: Int) {
    Builder.current(id).update { $0.foregroundColor(Builder.colors[color]) }
}

@MainActor @_silgen_name("ftls_view1_style")
public func textStyle(_ id: UInt, _ color: Int) {
    Builder.current(id).update { $0.foregroundStyle(Builder.colors[color]) }
}

@MainActor @_silgen_name("ftls_view1_spacer")
public func spacer(_ id: UInt) {
    Builder.current(id).append(.view(AnyView(Spacer())))
}

@MainActor @_silgen_name("ftls_view1_divider")
public func divider(_ id: UInt) {
    Builder.current(id).append(.view(AnyView(Divider())))
}

@MainActor @_silgen_name("ftls_view1_dimensions")
public func dimensions(_ id: UInt, _ width: Double, _ height: Double) {
    Builder.current(id).wrap { $0.frame(width: CGFloat(width), height: CGFloat(height)) }
}

@MainActor @_silgen_name("ftls_view1_priority")
public func viewPriority(_ id: UInt, _ value: Double) {
    Builder.current(id).wrap { $0.layoutPriority(value) }
}

@MainActor @_silgen_name("ftls_view1_background")
public func viewBackground(_ id: UInt, _ color: Int, _ opacity: Double) {
    Builder.current(id).wrap { $0.background(Builder.colors[color].opacity(opacity)) }
}

@MainActor @_silgen_name("ftls_view1_depthStack")
public func beginDepthStack(_ id: UInt, _ alignment: Int) {
    Builder.current(id).groups.append(.init(layout: .depth, alignment: alignment))
}

@MainActor @_silgen_name("ftls_view1_grid")
public func beginGrid(_ id: UInt, _ alignment: Int, _ spaced: Bool, _ spacing: Double,
                      _ verticallySpaced: Bool, _ vertical: Double) {
    Builder.current(id).groups.append(.init(layout: .grid, alignment: alignment,
        spacing: spaced ? CGFloat(spacing) : nil, verticalSpacing: verticallySpaced ? CGFloat(vertical) : nil))
}

@MainActor @_silgen_name("ftls_view1_row")
public func beginRow(_ id: UInt) { Builder.current(id).groups.append(.init(layout: .row)) }

@MainActor @_silgen_name("ftls_view1_fill")
public func fillShape(_ id: UInt, _ shape: Int, _ radius: Double, _ color: Int, _ opacity: Double) {
    let paint = Builder.colors[color].opacity(opacity)
    let view: AnyView
    switch shape {
    case 0: view = AnyView(Rectangle().fill(paint))
    case 1: view = AnyView(RoundedRectangle(cornerRadius: CGFloat(radius)).fill(paint))
    case 2: view = AnyView(Circle().fill(paint))
    case 3: view = AnyView(Capsule().fill(paint))
    case 4: view = AnyView(Ellipse().fill(paint))
    default: preconditionFailure("unknown shape")
    }
    Builder.current(id).append(.view(view))
}

@MainActor @_silgen_name("ftls_view1_padding")
public func uniformPadding(_ id: UInt, _ length: Double) {
    Builder.current(id).wrap { $0.padding(CGFloat(length)) }
}

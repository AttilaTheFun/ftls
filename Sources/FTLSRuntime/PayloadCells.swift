// Private collection storage for associated-value enums. The discriminant
// is independent of the payload kind: distinct cases can both hold a String.
// Each cell is immutable. Swift collections own the cells and provide COW.
public final class PayloadCell: Equatable {
    fileprivate enum Storage: Equatable {
        case empty
        case flag(Bool)
        case integer(Int)
        case real(Double)
        case text(String)
        case list([PayloadCell])
        case map([String: PayloadCell])
    }

    fileprivate let tag: Int32
    fileprivate let payload: Storage

    fileprivate init(_ tag: Int32, _ payload: Storage) {
        self.tag = tag
        self.payload = payload
    }

    public static func == (lhs: PayloadCell, rhs: PayloadCell) -> Bool {
        lhs.tag == rhs.tag && lhs.payload == rhs.payload
    }
}

@_silgen_name("ftls1_cell_tag")
public func cellTag(_ value: PayloadCell) -> Int32 { value.tag }

@_silgen_name("ftls1_cell_release")
public func cellRelease(_ value: consuming PayloadCell) {}

@_silgen_name("ftls1_cell_empty")
public func cellEmpty(_ tag: Int32) -> PayloadCell { PayloadCell(tag, .empty) }

@_silgen_name("ftls1_cell_putFlag")
public func cellPutFlag(_ tag: Int32, _ item: Bool) -> PayloadCell {
    PayloadCell(tag, .flag(item))
}

@_silgen_name("ftls1_cell_getFlag")
public func cellGetFlag(_ value: PayloadCell) -> Bool {
    guard case .flag(let item) = value.payload else { preconditionFailure() }
    return item
}

@_silgen_name("ftls1_cell_putInteger")
public func cellPutInteger(_ tag: Int32, _ item: Int) -> PayloadCell {
    PayloadCell(tag, .integer(item))
}

@_silgen_name("ftls1_cell_getInteger")
public func cellGetInteger(_ value: PayloadCell) -> Int {
    guard case .integer(let item) = value.payload else { preconditionFailure() }
    return item
}

@_silgen_name("ftls1_cell_putReal")
public func cellPutReal(_ tag: Int32, _ item: Double) -> PayloadCell {
    PayloadCell(tag, .real(item))
}

@_silgen_name("ftls1_cell_getReal")
public func cellGetReal(_ value: PayloadCell) -> Double {
    guard case .real(let item) = value.payload else { preconditionFailure() }
    return item
}

@_silgen_name("ftls1_cell_putText")
public func cellPutText(_ tag: Int32, _ item: String) -> PayloadCell {
    PayloadCell(tag, .text(item))
}

@_silgen_name("ftls1_cell_getText")
public func cellGetText(_ value: PayloadCell) -> String {
    guard case .text(let item) = value.payload else { preconditionFailure() }
    return item
}

@_silgen_name("ftls1_cell_putList")
public func cellPutList(_ tag: Int32, _ item: [PayloadCell]) -> PayloadCell {
    PayloadCell(tag, .list(item))
}

@_silgen_name("ftls1_cell_getList")
public func cellGetList(_ value: PayloadCell) -> [PayloadCell] {
    guard case .list(let item) = value.payload else { preconditionFailure() }
    return item
}

@_silgen_name("ftls1_cell_putMap")
public func cellPutMap(_ tag: Int32, _ item: [String: PayloadCell]) -> PayloadCell {
    PayloadCell(tag, .map(item))
}

@_silgen_name("ftls1_cell_getMap")
public func cellGetMap(_ value: PayloadCell) -> [String: PayloadCell] {
    guard case .map(let item) = value.payload else { preconditionFailure() }
    return item
}

@_silgen_name("ftls1_cell_makeList")
public func cellMakeList() -> [PayloadCell] { [] }

@_silgen_name("ftls1_cell_copyList")
public func cellCopyList(_ value: [PayloadCell]) -> [PayloadCell] { value }

@_silgen_name("ftls1_cell_dropList")
public func cellDropList(_ value: consuming [PayloadCell]) {}

@_silgen_name("ftls1_cell_countList")
public func cellCountList(_ value: [PayloadCell]) -> Int { value.count }

@_silgen_name("ftls1_cell_equalList")
public func cellEqualList(_ lhs: [PayloadCell], _ rhs: [PayloadCell]) -> Bool { lhs == rhs }

@_silgen_name("ftls1_cell_makeMap")
public func cellMakeMap() -> [String: PayloadCell] { [:] }

@_silgen_name("ftls1_cell_copyMap")
public func cellCopyMap(_ value: [String: PayloadCell]) -> [String: PayloadCell] { value }

@_silgen_name("ftls1_cell_dropMap")
public func cellDropMap(_ value: consuming [String: PayloadCell]) {}

@_silgen_name("ftls1_cell_countMap")
public func cellCountMap(_ value: [String: PayloadCell]) -> Int { value.count }

@_silgen_name("ftls1_cell_equalMap")
public func cellEqualMap(_ lhs: [String: PayloadCell], _ rhs: [String: PayloadCell]) -> Bool { lhs == rhs }

@_silgen_name("ftls1_cell_at")
public func cellAt(_ items: [PayloadCell], _ offset: Int) -> PayloadCell { items[offset] }

@_silgen_name("ftls1_cell_find")
public func cellFind(_ map: [String: PayloadCell], _ key: String) -> PayloadCell? { map[key] }

@_silgen_name("ftls1_cell_append")
public func cellAppend(_ items: consuming [PayloadCell], _ item: consuming PayloadCell) -> [PayloadCell] {
    items.append(item)
    return items
}

@_silgen_name("ftls1_cell_insert")
public func cellInsert(_ map: consuming [String: PayloadCell], _ key: String, _ item: consuming PayloadCell,
                       _ unique: Bool) -> [String: PayloadCell] {
    let previous = map.updateValue(item, forKey: key)
    precondition(!unique || previous == nil, "Duplicate dictionary literal key")
    return map
}

@_silgen_name("ftls1_cell_keys")
public func cellKeys(_ map: [String: PayloadCell]) -> [String] { Array(map.keys) }

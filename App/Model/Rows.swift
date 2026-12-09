import Foundation
import MachOParser

/// What a table row refers to, so the inspector can show its fields.
enum RowRef: Hashable, Sendable {
    case field
    case target(Int)
    case loadCommand(Int)
    case section(Int)
    case dylib(Int)
    case symbol(Int)
    case export(Int)
    case string(Int)
    case linkeditRegion(Int, LinkeditRegion.Kind, command: UInt32?, flagged: Bool)
    case objcClass(Int)
    case objcProtocol(Int)
    case objcCategory(Int)
    case swiftType(Int)
    case swiftProtocol(Int)
    case entitlement(String)
    case certificate(Int)
    case problem
    /// A child node in the sidebar; double-clicking the row selects it.
    case node(String, systemImage: String)
}

/// One row of a content table. Every list in the app (sections, symbols, libraries, strings…)
/// uses this shape, so one sortable `Table` can show them all.
struct Row: Identifiable, Sendable, Hashable {
    let id: Int
    var name: String
    /// Demangled name, when it differs from `name`.
    var demangled: String?
    var address: UInt64?
    /// Offset from the start of the image.
    var offset: Int?
    var size: UInt64?
    var type: String = ""
    var detail: String = ""
    /// Bytes this row covers, relative to the image, for the hex view.
    var range: Range<Int>?
    var ref: RowRef = .field

    func displayName(demangle: Bool) -> String { demangle ? (demangled ?? name) : name }

    func matches(_ query: String) -> Bool {
        name.localizedCaseInsensitiveContains(query)
            || (demangled?.localizedCaseInsensitiveContains(query) ?? false)
            || detail.localizedCaseInsensitiveContains(query)
            || type.localizedCaseInsensitiveContains(query)
            || (address.map { Fmt.hex($0).localizedCaseInsensitiveContains(query) } ?? false)
    }
}

enum Column: String, Sendable, Hashable, CaseIterable {
    case name, address, offset, size, type, detail
}

/// Which columns a table shows and what they are called.
struct TableSpec: Sendable, Hashable {
    /// Identifies the table layout; column widths and order are remembered per id.
    let id: String
    var nameTitle = "Name"
    var detailTitle = "Details"
    var typeTitle = "Type"
    var columns: Set<Column> = Set(Column.allCases)

    static func fields(_ id: String) -> TableSpec {
        TableSpec(id: id, nameTitle: "Field", detailTitle: "Value", columns: [.name, .detail])
    }
}

/// Sorts rows by one column. A custom comparator (rather than key paths) lets the Name column
/// sort by the demangled name when demangling is on, and keeps empty values last.
struct RowComparator: SortComparator, Hashable, Sendable {
    var column: Column
    var demangle = true
    var order: SortOrder = .forward

    func compare(_ a: Row, _ b: Row) -> ComparisonResult {
        let result: ComparisonResult
        switch column {
        case .name: result = a.displayName(demangle: demangle).localizedStandardCompare(b.displayName(demangle: demangle))
        case .address: result = Self.compare(a.address, b.address)
        case .offset: result = Self.compare(a.offset, b.offset)
        case .size: result = Self.compare(a.size, b.size)
        case .type: result = a.type.localizedStandardCompare(b.type)
        case .detail: result = a.detail.localizedStandardCompare(b.detail)
        }
        let ordered = result == .orderedSame ? Self.compare(a.id, b.id) : result
        return order == .forward ? ordered : ordered.reversed
    }

    static func compare<T: Comparable>(_ a: T?, _ b: T?) -> ComparisonResult {
        switch (a, b) {
        case let (x?, y?): x < y ? .orderedAscending : (x > y ? .orderedDescending : .orderedSame)
        case (nil, nil): .orderedSame
        case (nil, _): .orderedDescending
        case (_, nil): .orderedAscending
        }
    }
}

extension ComparisonResult {
    var reversed: ComparisonResult {
        switch self {
        case .orderedAscending: .orderedDescending
        case .orderedDescending: .orderedAscending
        case .orderedSame: .orderedSame
        }
    }
}

/// What the content column shows for a node.
enum NodeContent: Sendable {
    case table(TableSpec, [Row])
    case loading(String)
    case message(title: String, systemImage: String, description: String)
}

/// What the inspector shows for the selected row or node.
struct InspectorContent: Sendable {
    var title: String
    var subtitle: String?
    var sections: [InspectorSection]
    /// Bytes to highlight in the hex view, relative to the image.
    var range: Range<Int>?
    /// Longer text, such as entitlements XML or a full string value.
    var text: String?
}

struct InspectorSection: Sendable, Identifiable {
    var title: String?
    var fields: [Field]
    var id: String { (title ?? "") + fields.map(\.key).joined() }
}

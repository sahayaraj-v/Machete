import Foundation
import MachOParser

/// How a sidebar node builds its children the first time it is expanded.
enum LazyChildren: Hashable, Sendable {
    /// The items in a section's data.
    case section(Int)
    /// Every `__LINKEDIT` region, padding included.
    case linkedit
    /// The `__LINKEDIT` regions a load command points at.
    case commandRegions(Int)
    /// The items in a `__LINKEDIT` region.
    case region(Int)
    /// Children were built together with the node (nested items, chunks).
    case prebuilt
}

/// The result of expanding one node: its children, plus anything built along the way
/// (the children of nested items and chunks, and the items behind item nodes).
struct Expansion {
    var children: [SidebarNode] = []
    var prebuilt: [String: [SidebarNode]] = [:]
    var items: [String: ByteItem] = [:]
}

/// Builds the lazy parts of the sidebar: sections and `__LINKEDIT` tables broken into the
/// structures inside them, each with its byte range.
enum StructureBuilder {
    /// Longer lists are grouped into chunks of this many, nested as deep as needed.
    static let chunkSize = 500

    static func sectionRange(_ s: Section, _ image: MachOImage) -> Range<Int>? {
        guard !s.isZeroFill, s.size > 0, Int(s.offset) < image.reader.count else { return nil }
        let start = Int(s.offset)
        return start..<min(start + min(Int(clamping: s.size), image.reader.count), image.reader.count)
    }

    static func expand(_ node: SidebarNode, target: Target) -> Expansion {
        let image = target.image
        var expansion = Expansion()
        switch node.lazy {
        case let .section(ordinal):
            guard let section = image.section(ordinal: ordinal) else { break }
            expansion.children = itemNodes(image.items(in: section), parentID: node.id, t: target.id, into: &expansion)
        case .linkedit:
            expansion.children = image.linkeditRegions().map { regionNode($0, parentID: node.id, image: image, t: target.id) }
        case let .commandRegions(command):
            expansion.children = image.linkeditRegions().filter { $0.commandIndex == command }
                .map { regionNode($0, parentID: node.id, image: image, t: target.id) }
        case let .region(index):
            guard let region = image.linkeditRegions()[safe: index] else { break }
            expansion.children = itemNodes(image.items(in: region), parentID: node.id, t: target.id, into: &expansion)
        case .prebuilt, nil:
            break
        }
        return expansion
    }

    static func regionNode(_ r: LinkeditRegion, parentID: String, image: MachOImage, t: Int) -> SidebarNode {
        let command = r.commandIndex.flatMap { i in image.loadCommands.first { $0.index == i } }
        let icon: String
        switch r.kind {
        case .data: icon = r.problems.isEmpty ? (command.map { Symbols.loadCommand($0.command) } ?? "rectangle.split.3x1") : "exclamationmark.triangle"
        case .padding: icon = "square.dashed"
        case .unclaimed: icon = "exclamationmark.triangle"
        }
        return SidebarNode(id: "\(parentID)/r\(r.index)", kind: .region(t, index: r.index), title: r.name,
                           subtitle: r.kind == .data ? nil : Formatters.exactBytes(r.size), systemImage: icon,
                           range: r.range, lazy: image.hasItems(r) ? .region(r.index) : nil)
    }

    /// Nodes for a list of items, chunked when long. Children of nested items are built too.
    static func itemNodes(_ items: [ByteItem], parentID: String, t: Int, into expansion: inout Expansion) -> [SidebarNode] {
        build(Array(items.enumerated()), parentID: parentID, t: t, into: &expansion)
    }

    private static func build(_ items: [(offset: Int, element: ByteItem)], parentID: String, t: Int,
                              into expansion: inout Expansion) -> [SidebarNode] {
        guard items.count > chunkSize else {
            return items.map { i, item in
                let id = "\(parentID)/i\(i)"
                expansion.items[id] = item
                var node = SidebarNode(id: id, kind: .item(t), title: item.name, subtitle: item.detail.isEmpty ? nil : item.detail,
                                       systemImage: symbol(for: item.kind), range: item.range)
                if !item.children.isEmpty {
                    node.lazy = .prebuilt
                    expansion.prebuilt[id] = itemNodes(item.children, parentID: id, t: t, into: &expansion)
                }
                return node
            }
        }
        // Split into at most chunkSize groups, each of a power-of-chunkSize length.
        var groupSize = chunkSize
        while (items.count + groupSize - 1) / groupSize > chunkSize { groupSize *= chunkSize }
        return stride(from: 0, to: items.count, by: groupSize).enumerated().map { k, start in
            let slice = Array(items[start..<min(start + groupSize, items.count)])
            let id = "\(parentID)/c\(k)"
            let first = slice.first!, last = slice.last!
            expansion.prebuilt[id] = build(slice, parentID: id, t: t, into: &expansion)
            let lower = slice.map(\.element.range.lowerBound).min() ?? 0
            let upper = slice.map(\.element.range.upperBound).max() ?? 0
            return SidebarNode(id: id, kind: .chunk(t), title: "\(first.offset)–\(last.offset)", subtitle: first.element.name,
                               systemImage: "square.stack", range: lower..<upper, lazy: .prebuilt)
        }
    }

    static func symbol(for kind: ByteItem.Kind) -> String {
        switch kind {
        case .header: "doc.text"
        case .string: "quote.opening"
        case .symbol: "s.circle"
        case .pointer: "arrow.right.circle"
        case .stub: "arrow.turn.down.right"
        case .function, .functionStart: "function"
        case .literal: "number"
        case .relativePointer: "arrow.right.circle"
        case .indirectSymbol: "arrow.triangle.branch"
        case .dataInCode: "tablecells"
        case .fixupImport: "link"
        case .fixupStarts: "link.badge.plus"
        case .exportNode: "arrow.up.forward.square"
        case .blob: "signature"
        case .hash: "number.square"
        case .table: "tablecells"
        case .bytes: "square.dashed"
        }
    }

    static func kindName(_ kind: ByteItem.Kind) -> String {
        switch kind {
        case .header: "Header"
        case .string: "String"
        case .symbol: "Symbol"
        case .pointer: "Pointer"
        case .stub: "Stub"
        case .function: "Function"
        case .literal: "Literal"
        case .relativePointer: "Relative pointer"
        case .indirectSymbol: "Indirect symbol"
        case .functionStart: "Function start"
        case .dataInCode: "Data in code"
        case .fixupImport: "Import"
        case .fixupStarts: "Fixup starts"
        case .exportNode: "Trie node"
        case .blob: "Blob"
        case .hash: "Hash"
        case .table: "Table"
        case .bytes: "Bytes"
        }
    }
}

// MARK: - Hex colours

/// What a run of bytes is, for colouring the hex view.
enum ByteCategory: String, CaseIterable, Sendable {
    case header, loadCommands, code, strings, pointers, metadata, data, symbols, fixups, exports, signature, linkedit, padding, unclaimed

    var title: String {
        switch self {
        case .header: "Mach header"
        case .loadCommands: "Load commands"
        case .code: "Code"
        case .strings: "Strings"
        case .pointers: "Pointers"
        case .metadata: "Objective-C and Swift metadata"
        case .data: "Other data"
        case .symbols: "Symbol tables"
        case .fixups: "Fixups and binding info"
        case .exports: "Exports"
        case .signature: "Code signature"
        case .linkedit: "Other linkedit data"
        case .padding: "Padding and unused bytes"
        case .unclaimed: "Unclaimed non-zero bytes"
        }
    }
}

/// A run of bytes with a name and category, for colouring the hex view and its tooltips.
struct HexSpan: Sendable {
    let range: Range<Int>
    let name: String
    let category: ByteCategory
}

extension StructureBuilder {
    /// Every part of the image with a colour, sorted by offset, with gaps marked as unused.
    static func hexSpans(_ image: MachOImage) -> [HexSpan] {
        let size = image.reader.count
        var spans: [HexSpan] = [HexSpan(range: 0..<min(image.header.size, size), name: "Mach header", category: .header)]
        for c in image.loadCommands {
            spans.append(HexSpan(range: c.offset..<min(c.offset + Int(c.size), size), name: c.name, category: .loadCommands))
        }
        for s in image.sections {
            guard let range = sectionRange(s, image) else { continue }
            spans.append(HexSpan(range: range, name: s.qualifiedName, category: category(of: s)))
        }
        for r in image.linkeditRegions() {
            let range = r.range.clamped(to: 0..<size)
            guard !range.isEmpty else { continue }
            spans.append(HexSpan(range: range, name: r.name, category: category(of: r, image)))
        }
        spans.sort { $0.range.lowerBound < $1.range.lowerBound }

        // Mark bytes nothing describes (alignment between sections, the rest of a segment).
        var result: [HexSpan] = []
        var cursor = 0
        for span in spans {
            if span.range.lowerBound > cursor {
                result.append(HexSpan(range: cursor..<span.range.lowerBound, name: "Unused", category: .padding))
            }
            result.append(span)
            cursor = max(cursor, span.range.upperBound)
        }
        if cursor < size { result.append(HexSpan(range: cursor..<size, name: "Unused", category: .padding)) }
        return result
    }

    static func category(of s: Section) -> ByteCategory {
        if s.name.hasPrefix("__objc_") || s.name.hasPrefix("__swift5_") {
            return [0x2].contains(s.type) ? .strings : (s.name.hasSuffix("refs") || s.name.hasSuffix("list") ? .pointers : .metadata)
        }
        switch s.type {
        case SectionType.cStringLiterals: return .strings
        case 0x5, 0x6, 0x7, 0x9, 0xa, 0x10, 0x14: return .pointers
        case 0x8: return .code
        default: break
        }
        if s.flags & 0x8000_0400 != 0 { return .code }
        if ["__got", "__auth_got", "__auth_ptr", "__la_symbol_ptr", "__nl_symbol_ptr"].contains(s.name) { return .pointers }
        return .data
    }

    static func category(of r: LinkeditRegion, _ image: MachOImage) -> ByteCategory {
        switch r.kind {
        case .padding: return .padding
        case .unclaimed: return .unclaimed
        case .data: break
        }
        let command = image.loadCommands.first { $0.index == r.commandIndex }?.command
        switch command {
        case LC.symtab: return r.source == "stroff" ? .strings : .symbols
        case LC.dysymtab: return .symbols
        case LC.dyldChainedFixups: return .fixups
        case LC.dyldInfo, LC.dyldInfoOnly: return r.source == "export_off" ? .exports : .fixups
        case LC.dyldExportsTrie: return .exports
        case LC.codeSignature: return .signature
        default: return .linkedit
        }
    }
}

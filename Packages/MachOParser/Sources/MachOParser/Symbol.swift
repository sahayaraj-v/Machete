import Foundation

/// An `nlist` / `nlist_64` symbol-table entry.
public struct Symbol: Sendable, Identifiable, Hashable {
    public let index: Int
    public let name: String
    public let type: UInt8
    public let sectionOrdinal: UInt8
    public let desc: UInt16
    public let value: UInt64

    public var id: Int { index }

    public enum Kind: String, Sendable {
        case undefined, common, absolute, section, prebound, indirect, debug, unknown
    }

    public var isDebug: Bool { type & 0xe0 != 0 }
    public var isExternal: Bool { type & 0x01 != 0 }
    public var isPrivateExternal: Bool { type & 0x10 != 0 }
    public var isWeakReference: Bool { desc & 0x40 != 0 }
    public var isWeakDefinition: Bool { desc & 0x80 != 0 }
    public var isThumb: Bool { desc & 0x08 != 0 }
    /// For undefined symbols in two-level namespace images: the 1-based dylib ordinal.
    public var libraryOrdinal: Int { Int((desc >> 8) & 0xff) }

    public var kind: Kind {
        if isDebug { return .debug }
        switch type & 0x0e {
        case 0x0: return isExternal && value != 0 ? .common : .undefined
        case 0x2: return .absolute
        case 0xe: return .section
        case 0xc: return .prebound
        case 0xa: return .indirect
        default: return .unknown
        }
    }

    public var isDefined: Bool {
        switch kind {
        case .section, .absolute, .common, .indirect: return true
        default: return false
        }
    }

    /// STAB debugging entry name (e.g. "FUN", "SO", "OSO").
    public var stabName: String? {
        isDebug ? (stabNames[type] ?? "STAB(\(Fmt.hex(type)))") : nil
    }

    public var attributeNames: [String] {
        var names: [String] = []
        if isExternal { names.append("external") }
        if isPrivateExternal { names.append("private-external") }
        if isWeakReference { names.append(kind == .undefined ? "weak-ref" : "weak-def-can-be-hidden") }
        if isWeakDefinition { names.append("weak-def") }
        if !isDebug && desc & 0x20 != 0 { names.append("no-dead-strip") }
        return names
    }
}

/// An entry in the dyld export trie.
public struct ExportedSymbol: Sendable, Identifiable, Hashable {
    public var name: String
    public var flags: UInt64
    /// Address relative to the image's mach header (add `MachOImage.imageBase` for a VM address).
    public var offset: UInt64 = 0
    public var resolverOffset: UInt64?
    public var reexportOrdinal: Int?
    public var reexportName: String?

    public var id: String { name }

    public var kindName: String {
        switch flags & 0x3 {
        case 0: return "regular"
        case 1: return "thread-local"
        case 2: return "absolute"
        default: return "kind 3"
        }
    }

    public var isReexport: Bool { flags & 0x08 != 0 }

    public var attributeNames: [String] {
        var names: [String] = []
        if flags & 0x04 != 0 { names.append("weak") }
        if flags & 0x08 != 0 { names.append("reexport") }
        if flags & 0x10 != 0 { names.append("stub+resolver") }
        if flags & 0x20 != 0 { names.append("static-resolver") }
        if flags & 0x40 != 0 { names.append("function-variant") }
        return names
    }
}

enum ExportTrie {
    static func parse(_ r: ByteReader, offset: Int, size: Int) throws -> [ExportedSymbol] {
        let trie = try r.slice(offset: offset, count: size)
        guard size > 0 else { return [] }
        var results: [ExportedSymbol] = []
        var stack: [(node: Int, prefix: [UInt8])] = [(0, [])]
        var visited = Set<Int>()

        while let item = stack.popLast() {
            let node = item.node
            guard node >= 0, node < trie.count else {
                throw MachOError.malformed("export trie node offset \(Fmt.hex(node)) is out of bounds")
            }
            // A well-formed trie is a tree; refuse to loop on a malicious one.
            guard visited.insert(node).inserted else { continue }
            var o = node
            let terminalSize = Int(saturating: try trie.uleb128(&o))
            let childrenStart = o.addingReportingOverflow(terminalSize)
            guard !childrenStart.overflow else { throw MachOError.malformed("export trie terminal size overflow") }
            if terminalSize > 0 {
                var symbol = ExportedSymbol(name: String(decoding: item.prefix, as: UTF8.self), flags: try trie.uleb128(&o))
                if symbol.flags & 0x08 != 0 {
                    symbol.reexportOrdinal = Int(saturating: try trie.uleb128(&o))
                    let imported = try trie.cString(o)
                    symbol.reexportName = imported.isEmpty ? nil : imported
                } else {
                    symbol.offset = try trie.uleb128(&o)
                    if symbol.flags & 0x10 != 0 { symbol.resolverOffset = try trie.uleb128(&o) }
                }
                results.append(symbol)
            }
            o = childrenStart.partialValue
            let childCount = Int(try trie.u8(o))
            o += 1
            for _ in 0..<childCount {
                var edge: [UInt8] = []
                while true {
                    let byte = try trie.u8(o)
                    o += 1
                    if byte == 0 { break }
                    edge.append(byte)
                }
                let child = Int(saturating: try trie.uleb128(&o))
                stack.append((child, item.prefix + edge))
            }
        }
        return results.sorted { $0.name < $1.name }
    }
}

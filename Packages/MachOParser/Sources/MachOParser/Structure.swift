import Foundation

/// One structure inside the image with an exact byte range: a string, a symbol-table entry, a
/// pointer, a function, a code-signature blob… Items can contain smaller items.
public struct ByteItem: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case header, string, symbol, pointer, stub, function, literal, relativePointer
        case indirectSymbol, functionStart, dataInCode, fixupImport, fixupStarts, exportNode
        case blob, hash, table, bytes
    }

    public var name: String
    public var kind: Kind
    /// Offset range in the image.
    public var range: Range<Int>
    public var address: UInt64?
    /// Short description for tables, such as the pointer's target.
    public var detail: String
    public var fields: [Field]
    public var children: [ByteItem]

    public init(name: String, kind: Kind, range: Range<Int>, address: UInt64? = nil, detail: String = "",
                fields: [Field] = [], children: [ByteItem] = []) {
        self.name = name
        self.kind = kind
        self.range = range
        self.address = address
        self.detail = detail
        self.fields = fields
        self.children = children
    }
}

// MARK: - Sections

extension MachOImage {
    private static let pointerSectionNames: Set<String> = [
        "__objc_classlist", "__objc_catlist", "__objc_catlist2", "__objc_protolist", "__objc_nlclslist",
        "__objc_nlcatlist", "__objc_selrefs", "__objc_classrefs", "__objc_superrefs", "__objc_protorefs",
        "__auth_got", "__got", "__auth_ptr", "__mod_init_func", "__mod_term_func", "__init_offsets",
    ]
    private static let relativePointerSectionNames: Set<String> = [
        "__swift5_types", "__swift5_types2", "__swift5_protos", "__swift5_proto", "__swift5_entry",
    ]

    /// Defined, non-debug symbol names by address.
    public func symbolNamesByAddress() -> [UInt64: String] {
        var names: [UInt64: String] = [:]
        for s in symbols where s.kind == .section && names[s.value] == nil { names[s.value] = s.name }
        return names
    }

    /// The entries of the indirect symbol table, as symbol-table indices (or the LOCAL/ABS markers).
    public func indirectSymbolIndices() -> [UInt32] {
        guard let d = loadCommands.lazy.compactMap({ c -> DysymtabCommand? in
            if case let .dysymtab(d) = c.payload { return d } else { return nil }
        }).first, d.values[13] > 0 else { return [] }
        let offset = Int(d.values[12]), count = Int(d.values[13])
        guard reader.contains(offset, count * 4) else { return [] }
        return (0..<count).compactMap { try? reader.u32(offset + $0 * 4) }
    }

    func indirectName(_ entry: UInt32?) -> String {
        guard let entry else { return "?" }
        if entry & 0x8000_0000 != 0 { return entry & 0x4000_0000 != 0 ? "INDIRECT_SYMBOL_LOCAL | ABS" : "INDIRECT_SYMBOL_LOCAL" }
        if entry & 0x4000_0000 != 0 { return "INDIRECT_SYMBOL_ABS" }
        return symbols.indices.contains(Int(entry)) ? symbols[Int(entry)].name : "<bad symbol index \(entry)>"
    }

    /// The structures inside a section's file data, in file order.
    public func items(in section: Section) -> [ByteItem] {
        guard !section.isZeroFill, section.size > 0 else { return [] }
        let start = Int(section.offset)
        let end = min(start + min(Int(clamping: section.size), reader.count), reader.count)
        guard start < end else { return [] }
        let pointerSize = header.is64Bit ? 8 : 4
        let addressOf = { (o: Int) in section.address &+ UInt64(o - start) }

        func fixed(_ stride: Int, kind: ByteItem.Kind, _ describe: (Int, Int) -> (name: String, detail: String)) -> [ByteItem] {
            guard stride > 0 else { return [] }
            return Swift.stride(from: start, to: end - stride + 1, by: stride).enumerated().map { i, o in
                let d = describe(i, o)
                return ByteItem(name: d.name, kind: kind, range: o..<(o + stride), address: addressOf(o), detail: d.detail,
                                fields: [Field("Index", "\(i)"), Field("Address", Fmt.hex(addressOf(o), width: 16))])
            }
        }

        switch section.type {
        case SectionType.cStringLiterals:
            return strings(from: start, to: end, kind: .string, address: addressOf)
        case 0x3, 0x4, 0xe:
            let size = section.type == 0x3 ? 4 : section.type == 0x4 ? 8 : 16
            return fixed(size, kind: .literal) { _, o in
                ((try? reader.data(o, size)).map { $0.map { String(format: "%02x", $0) }.joined() } ?? "?", "")
            }
        case 0x6, 0x7, 0x10, 0x14:
            let indirect = indirectSymbolIndices()
            return fixed(pointerSize, kind: .pointer) { i, _ in
                (indirectName(indirect[safe: Int(section.reserved1) + i]), "Indirect symbol #\(Int(section.reserved1) + i)")
            }
        case 0x8:
            let indirect = indirectSymbolIndices()
            return fixed(Int(section.reserved2), kind: .stub) { i, _ in
                (indirectName(indirect[safe: Int(section.reserved1) + i]), "Stub for indirect symbol #\(Int(section.reserved1) + i)")
            }
        case 0x5, 0x9, 0xa:
            return pointerItems(start: start, end: end, size: pointerSize, address: addressOf)
        default:
            break
        }
        if Self.pointerSectionNames.contains(section.name) {
            if section.name == "__init_offsets" {
                return fixed(4, kind: .relativePointer) { _, o in
                    let target = (try? reader.u32(o)).map { imageBase &+ UInt64($0) }
                    return (target.map { symbolNamesByAddress()[$0] ?? Fmt.hex($0) } ?? "?", "")
                }
            }
            return pointerItems(start: start, end: end, size: pointerSize, address: addressOf)
        }
        if Self.relativePointerSectionNames.contains(section.name) {
            let names = symbolNamesByAddress()
            return fixed(4, kind: .relativePointer) { _, o in
                guard let delta = try? reader.i32(o) else { return ("?", "") }
                let target = addressOf(o) &+ UInt64(bitPattern: Int64(delta))
                return (names[target] ?? Fmt.hex(target), "→ \(Fmt.hex(target))")
            }
        }
        return symbolItems(in: section, start: start, end: end)
    }

    private func pointerItems(start: Int, end: Int, size: Int, address: (Int) -> UInt64) -> [ByteItem] {
        let resolver = PointerResolver(image: self)
        let names = symbolNamesByAddress()
        return stride(from: start, to: end - size + 1, by: size).enumerated().map { i, o in
            let name: String, detail: String
            switch resolver.pointer(atFileOffset: o) {
            case let .address(target)?:
                name = names[target] ?? resolver.cString(atAddress: target, limit: 256).map { "\"\($0)\"" } ?? Fmt.hex(target)
                detail = "→ \(Fmt.hex(target))"
            case let .bind(symbol)?:
                name = symbol
                detail = "Bound at load time"
            case nil:
                name = "NULL"
                detail = ""
            }
            return ByteItem(name: name, kind: .pointer, range: o..<(o + size), address: address(o), detail: detail,
                            fields: [Field("Index", "\(i)"), Field("Address", Fmt.hex(address(o), width: 16)), Field("Target", detail)])
        }
    }

    /// Splits a section into the bytes of each symbol (and each function start, for code).
    private func symbolItems(in section: Section, start: Int, end: Int) -> [ByteItem] {
        var starts: [UInt64: (String, ByteItem.Kind)] = [:]
        let inSection = { (a: UInt64) in a >= section.address && a - section.address < UInt64(end - start) }
        for s in symbols where s.kind == .section && Int(s.sectionOrdinal) == section.ordinal && inSection(s.value) && starts[s.value] == nil {
            starts[s.value] = (s.name, section.flags & 0x8000_0400 != 0 ? .function : .symbol)
        }
        if section.flags & 0x8000_0000 != 0, let functions = try? functionStarts() {
            for f in functions where inSection(f) && starts[f] == nil {
                starts[f] = ("sub_\(String(f, radix: 16))", .function)
            }
        }
        guard !starts.isEmpty else { return [] }
        let addresses = starts.keys.sorted()
        var items: [ByteItem] = []
        let first = Int(addresses[0] - section.address)
        if first > 0 {
            items.append(ByteItem(name: "(before first symbol)", kind: .bytes, range: start..<(start + first), address: section.address))
        }
        for (i, address) in addresses.enumerated() {
            let from = start + Int(address - section.address)
            let to = i + 1 < addresses.count ? start + Int(addresses[i + 1] - section.address) : end
            guard from < to, to <= end else { continue }
            let (name, kind) = starts[address]!
            items.append(ByteItem(name: name, kind: kind, range: from..<to, address: address, detail: "\(to - from) bytes",
                                  fields: [Field("Address", Fmt.hex(address, width: 16)), Field("Size", "\(to - from) bytes")]))
        }
        return items
    }

    /// NUL-terminated strings between two offsets; each item includes its terminator.
    func strings(from start: Int, to end: Int, kind: ByteItem.Kind, address: ((Int) -> UInt64)?) -> [ByteItem] {
        guard start < end, let bytes = try? reader.data(start, end - start) else { return [] }
        var items: [ByteItem] = []
        var from = bytes.startIndex
        for i in bytes.indices where bytes[i] == 0 {
            let o = start + (from - bytes.startIndex)
            let text = String(decoding: bytes[from..<i], as: UTF8.self)
            let address = address?(o)
            var fields = [Field("Offset in table", Fmt.hex(o - start)), Field("Length", "\(i - from) bytes")]
            if let address { fields.insert(Field("Address", Fmt.hex(address, width: 16)), at: 0) }
            items.append(ByteItem(name: text.isEmpty ? "(empty)" : Self.displayString(text), kind: kind,
                                  range: o..<(start + (i - bytes.startIndex) + 1), address: address, detail: "", fields: fields))
            from = i + 1
        }
        if from < bytes.endIndex {
            let o = start + (from - bytes.startIndex)
            items.append(ByteItem(name: "(unterminated)", kind: .bytes, range: o..<end))
        }
        return items
    }

    static func displayString(_ s: String) -> String {
        let escaped = s.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: "\\t")
        return escaped.count > 200 ? String(escaped.prefix(200)) + "…" : escaped
    }
}

// MARK: - Linkedit tables

extension MachOImage {
    /// Whether `items(in:)` decodes this region into smaller structures.
    public func hasItems(_ region: LinkeditRegion) -> Bool {
        guard region.kind == .data, let command = loadCommands.first(where: { $0.index == region.commandIndex }) else { return false }
        switch (command.command, region.source) {
        case (LC.symtab, _), (LC.dysymtab, "indirectsymoff"), (LC.functionStarts, _), (LC.dataInCode, _),
             (LC.dyldChainedFixups, _), (LC.dyldExportsTrie, _), (LC.dyldInfo, "export_off"), (LC.dyldInfoOnly, "export_off"),
             (LC.codeSignature, _):
            return true
        default:
            return false
        }
    }

    /// The structures inside a `__LINKEDIT` region, in file order.
    public func items(in region: LinkeditRegion) -> [ByteItem] {
        guard region.kind == .data, region.range.upperBound <= reader.count,
              let command = loadCommands.first(where: { $0.index == region.commandIndex }) else { return [] }
        let start = region.range.lowerBound, end = region.range.upperBound
        switch (command.command, region.source) {
        case (LC.symtab, "stroff"):
            return strings(from: start, to: end, kind: .string, address: nil)
        case (LC.symtab, "symoff"):
            let size = header.is64Bit ? 16 : 12
            return stride(from: start, to: end - size + 1, by: size).enumerated().map { i, o in
                let s = symbols[safe: i]
                return ByteItem(name: s?.name ?? "#\(i)", kind: .symbol, range: o..<(o + size), address: s?.value,
                                detail: s.map { location(of: $0) } ?? "",
                                fields: s.map { s in [
                                    Field("Index", "\(i)"), Field("n_strx", (try? reader.u32(o)).map { Fmt.hex($0) } ?? "?"),
                                    Field("n_type", Fmt.hex(s.type, width: 2)), Field("n_sect", "\(s.sectionOrdinal)"),
                                    Field("n_desc", Fmt.hex(s.desc, width: 4)), Field("n_value", Fmt.hex(s.value, width: 16)),
                                ] } ?? [])
            }
        case (LC.dysymtab, "indirectsymoff"):
            return stride(from: start, to: end - 3, by: 4).enumerated().map { i, o in
                let entry = try? reader.u32(o)
                return ByteItem(name: indirectName(entry), kind: .indirectSymbol, range: o..<(o + 4),
                                detail: entry.map { "Symbol #\($0)" } ?? "",
                                fields: [Field("Index", "\(i)"), Field("Value", entry.map { Fmt.hex($0) } ?? "?")])
            }
        case (LC.functionStarts, _):
            return functionStartItems(start: start, end: end)
        case (LC.dataInCode, _):
            let kinds: [UInt16: String] = [1: "DATA", 2: "JUMP_TABLE8", 3: "JUMP_TABLE16", 4: "JUMP_TABLE32", 5: "ABS_JUMP_TABLE32"]
            return stride(from: start, to: end - 7, by: 8).map { o in
                let offset = (try? reader.u32(o)) ?? 0, length = (try? reader.u16(o + 4)) ?? 0, kind = (try? reader.u16(o + 6)) ?? 0
                return ByteItem(name: kinds[kind] ?? "kind \(kind)", kind: .dataInCode, range: o..<(o + 8),
                                detail: "\(length) bytes at \(Fmt.hex(offset))",
                                fields: [Field("offset", Fmt.hex(offset)), Field("length", "\(length)"), Field("kind", "\(kind)")])
            }
        case (LC.dyldChainedFixups, _):
            return chainedFixupItems(start: start, end: end)
        case (LC.dyldExportsTrie, _), (LC.dyldInfo, "export_off"), (LC.dyldInfoOnly, "export_off"):
            return exportTrieItems(start: start, end: end)
        case (LC.codeSignature, _):
            return codeSignatureItems(start: start, end: end)
        default:
            return []
        }
    }

    private func functionStartItems(start: Int, end: Int) -> [ByteItem] {
        let names = symbolNamesByAddress()
        var address = segment(named: "__TEXT")?.vmAddress ?? imageBase
        var items: [ByteItem] = []
        var o = start
        while o < end {
            let from = o
            guard let delta = try? reader.uleb128(&o), o <= end else { break }
            if delta == 0 {
                items.append(ByteItem(name: "(end)", kind: .bytes, range: from..<end))
                break
            }
            address &+= delta
            items.append(ByteItem(name: names[address] ?? "sub_\(String(address, radix: 16))", kind: .functionStart,
                                  range: from..<o, address: address, detail: "+\(Fmt.hex(delta))",
                                  fields: [Field("Delta", Fmt.hex(delta)), Field("Function", Fmt.hex(address, width: 16))]))
        }
        return items
    }

    private func chainedFixupItems(start: Int, end: Int) -> [ByteItem] {
        let r = reader
        guard let startsOffset = try? r.u32(start + 4), let importsOffset = try? r.u32(start + 8),
              let symbolsOffset = try? r.u32(start + 12), let importsCount = try? r.u32(start + 16),
              let importsFormat = try? r.u32(start + 20) else { return [] }
        var items = [ByteItem(name: "dyld_chained_fixups_header", kind: .header, range: start..<min(start + 28, end), fields: [
            Field("fixups_version", "\((try? r.u32(start)) ?? 0)"), Field("starts_offset", Fmt.hex(startsOffset)),
            Field("imports_offset", Fmt.hex(importsOffset)), Field("symbols_offset", Fmt.hex(symbolsOffset)),
            Field("imports_count", "\(importsCount)"), Field("imports_format", "\(importsFormat)"),
        ])]

        // dyld_chained_starts_in_image, then one dyld_chained_starts_in_segment per segment.
        let s = start + Int(startsOffset)
        if let segCount = try? r.u32(s), s + 4 + Int(segCount) * 4 <= end {
            var children = [ByteItem(name: "seg_count + seg_info_offset[]", kind: .header, range: s..<(s + 4 + Int(segCount) * 4))]
            var segmentsEnd = s + 4 + Int(segCount) * 4
            for i in 0..<Int(segCount) {
                guard let info = try? r.u32(s + 4 + i * 4), info != 0, s + Int(info) < end,
                      let size = try? r.u32(s + Int(info)) else { continue }
                let o = s + Int(info)
                let range = o..<min(o + Int(size), end)
                let pages = (try? r.u16(o + 20)) ?? 0
                children.append(ByteItem(name: segments[safe: i]?.name ?? "segment \(i)", kind: .fixupStarts, range: range,
                                         detail: "\(pages) pages", fields: [Field("Segment", "\(i)"), Field("Pages", "\(pages)")]))
                segmentsEnd = max(segmentsEnd, range.upperBound)
            }
            items.append(ByteItem(name: "Starts in image", kind: .table, range: s..<segmentsEnd, children: children))
        }

        let stride = importsFormat == 1 ? 4 : importsFormat == 2 ? 8 : 16
        let i0 = start + Int(importsOffset)
        let names = (try? chainedFixups())?.imports ?? []
        if importsCount > 0, i0 + Int(importsCount) * stride <= end {
            let children = (0..<Int(importsCount)).map { i in
                let o = i0 + i * stride
                let imp = names[safe: i]
                return ByteItem(name: imp?.name ?? "#\(i)", kind: .fixupImport, range: o..<(o + stride),
                                detail: imp.map { libraryName(forOrdinal: $0.libraryOrdinal) } ?? "",
                                fields: [Field("Index", "\(i)")] + (imp.map { [
                                    Field("Library", libraryName(forOrdinal: $0.libraryOrdinal)),
                                    Field("Weak", $0.isWeak ? "Yes" : "No"), Field("Addend", "\($0.addend)"),
                                ] } ?? []))
            }
            items.append(ByteItem(name: "Imports", kind: .table, range: i0..<(i0 + Int(importsCount) * stride), children: children))
        }
        let sym = start + Int(symbolsOffset)
        if sym < end {
            items.append(ByteItem(name: "Symbol names", kind: .table, range: sym..<end,
                                  children: strings(from: sym, to: end, kind: .string, address: nil)))
        }
        return items.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// Every node of an export trie, in file order, named by the prefix that leads to it.
    private func exportTrieItems(start: Int, end: Int) -> [ByteItem] {
        var items: [ByteItem] = []
        var visited = Set<Int>()
        var stack: [(Int, String)] = [(0, "")]
        while let (node, prefix) = stack.popLast(), items.count < 1_000_000 {
            guard node >= 0, start + node < end, visited.insert(node).inserted else { continue }
            var o = start + node
            guard let terminalSize = try? reader.uleb128(&o) else { continue }
            let terminal = terminalSize > 0
            guard terminalSize < UInt64(end - o) else { continue }
            o += Int(terminalSize)
            guard o < end, let childCount = try? reader.u8(o) else { continue }
            o += 1
            var edges: [String] = []
            for _ in 0..<childCount {
                guard let label = try? reader.cString(o, limit: end - o) else { break }
                o += label.utf8.count + 1
                guard let child = try? reader.uleb128(&o) else { break }
                edges.append(label)
                stack.append((Int(clamping: child), prefix + label))
            }
            o = min(o, end)
            items.append(ByteItem(name: prefix.isEmpty ? "(root)" : prefix, kind: .exportNode, range: (start + node)..<o,
                                  detail: terminal ? "Exported symbol" : "\(childCount) edges",
                                  fields: [Field("Terminal", terminal ? "Yes" : "No"), Field("Edges", edges.joined(separator: ", "))]))
        }
        return items.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private func codeSignatureItems(start: Int, end: Int) -> [ByteItem] {
        let r = reader
        guard let count = try? r.u32BE(start + 8), start + 12 + Int(count) * 8 <= end else { return [] }
        var items = [
            ByteItem(name: "SuperBlob header", kind: .header, range: start..<(start + 12), fields: [
                Field("magic", Fmt.hex((try? r.u32BE(start)) ?? 0, width: 8)), Field("length", "\((try? r.u32BE(start + 4)) ?? 0)"),
                Field("count", "\(count)"),
            ]),
        ]
        let signature = try? codeSignature()
        let index = (0..<Int(count)).map { i -> ByteItem in
            let o = start + 12 + i * 8
            let blob = signature?.blobs[safe: i]
            return ByteItem(name: blob?.slotName ?? "slot \(i)", kind: .header, range: o..<(o + 8),
                            detail: blob.map { "at +\(Fmt.hex($0.offset))" } ?? "")
        }
        items.append(ByteItem(name: "Blob index", kind: .table, range: (start + 12)..<(start + 12 + Int(count) * 8), children: index))
        for blob in signature?.blobs ?? [] {
            let o = start + Int(blob.offset)
            guard o < end else { continue }
            let range = o..<min(o + Int(blob.length), end)
            guard !range.isEmpty else { continue }
            var item = ByteItem(name: blob.slotName, kind: .blob, range: range, detail: "\(blob.length) bytes",
                                fields: [Field("Magic", Fmt.hex(blob.magic, width: 8)), Field("Length", "\(blob.length)")])
            if blob.magic == 0xfade_0c02 { item.children = codeDirectoryItems(range) }
            items.append(item)
        }
        return items.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private func codeDirectoryItems(_ range: Range<Int>) -> [ByteItem] {
        let r = reader, o = range.lowerBound
        guard let version = try? r.u32BE(o + 8), let hashOffset = try? r.u32BE(o + 16), let identOffset = try? r.u32BE(o + 20),
              let special = try? r.u32BE(o + 24), let slots = try? r.u32BE(o + 28),
              let hashSize = try? r.u8(o + 36), let pageShift = try? r.u8(o + 39) else { return [] }
        let teamOffset = version >= 0x20200 ? ((try? r.u32BE(o + 48)) ?? 0) : 0
        let size = Int(hashSize)
        var items: [ByteItem] = []
        let headerEnd = [Int(identOffset), Int(teamOffset), Int(hashOffset) - Int(special) * size].filter { $0 > 0 }.min() ?? 8
        items.append(ByteItem(name: "CodeDirectory header", kind: .header, range: o..<min(o + headerEnd, range.upperBound),
                              fields: [Field("version", Fmt.hex(version)), Field("hashSize", "\(hashSize)"),
                                       Field("pageSize", pageShift == 0 ? "infinite" : "\(1 << Int(pageShift))")]))
        for (name, offset) in [("Identifier", identOffset), ("Team ID", teamOffset)] where offset > 0 {
            let s = o + Int(offset)
            if let text = try? r.cString(s, limit: range.upperBound - s) {
                items.append(ByteItem(name: "\(name): \(text)", kind: .string, range: s..<(s + text.utf8.count + 1)))
            }
        }
        let slotNames = ["Info.plist", "Requirements", "Resources", "Application", "Entitlements", "Unused", "DER Entitlements"]
        let specialStart = o + Int(hashOffset) - Int(special) * size
        if special > 0, size > 0, specialStart >= o {
            let children = (0..<Int(special)).map { k -> ByteItem in
                let slot = Int(special) - k
                let s = specialStart + k * size
                return ByteItem(name: "Slot -\(slot): \(slotNames[safe: slot - 1] ?? "special")", kind: .hash,
                                range: s..<(s + size), detail: hashText(s, size))
            }
            items.append(ByteItem(name: "Special slot hashes", kind: .table, range: specialStart..<(o + Int(hashOffset)), children: children))
        }
        let codeStart = o + Int(hashOffset)
        if slots > 0, size > 0, codeStart + Int(slots) * size <= range.upperBound {
            let page = pageShift == 0 ? 0 : 1 << Int(pageShift)
            let children = (0..<Int(slots)).map { k -> ByteItem in
                let s = codeStart + k * size
                return ByteItem(name: "Page \(k)" + (page > 0 ? " (\(Fmt.hex(k * page))–\(Fmt.hex((k + 1) * page)))" : ""),
                                kind: .hash, range: s..<(s + size), detail: hashText(s, size))
            }
            items.append(ByteItem(name: "Code slot hashes", kind: .table, range: codeStart..<(codeStart + Int(slots) * size), children: children))
        }
        return items.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private func hashText(_ offset: Int, _ size: Int) -> String {
        (try? reader.data(offset, size)).map { $0.map { String(format: "%02x", $0) }.joined() } ?? ""
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

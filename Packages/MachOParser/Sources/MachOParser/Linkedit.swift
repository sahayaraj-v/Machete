import Foundation

/// One run of bytes in `__LINKEDIT`: a table a load command points at, or bytes between them.
public struct LinkeditRegion: Sendable, Identifiable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        /// A table a load command points at.
        case data
        /// Bytes no load command claims, all zero (alignment padding).
        case padding
        /// Bytes no load command claims that are not all zero.
        case unclaimed
    }

    public let index: Int
    public let name: String
    public let kind: Kind
    /// Offset range in the image.
    public let range: Range<Int>
    /// The load command that points at this region, for `.data`.
    public let commandIndex: Int?
    /// The load command field that gives the offset, such as "stroff".
    public let source: String?
    /// Problems with this region: overlaps, outside the segment, past the end of the image.
    public let problems: [String]

    public var id: Int { index }
    public var size: Int { range.count }
}

extension MachOImage {
    /// Every region of `__LINKEDIT`, in file order, with the gaps between them as padding.
    ///
    /// Gaps are only computed inside the `__LINKEDIT` segment; images without one (object files)
    /// get gaps between the first and last region.
    public func linkeditRegions() -> [LinkeditRegion] {
        struct Claim { let name: String; let range: Range<Int>; let command: Int; let source: String }
        var claims: [Claim] = []
        func claim(_ name: String, _ offset: UInt32, _ size: Int, _ command: LoadCommand, _ source: String) {
            guard offset != 0, size > 0 else { return }
            claims.append(Claim(name: name, range: Int(offset)..<(Int(offset) + size), command: command.index, source: source))
        }
        let symbolSize = header.is64Bit ? 16 : 12

        for c in loadCommands {
            switch c.payload {
            case let .symtab(s):
                claim("Symbol table", s.symbolOffset, Int(s.symbolCount) * symbolSize, c, "symoff")
                claim("String table", s.stringTableOffset, Int(s.stringTableSize), c, "stroff")
            case let .dysymtab(d):
                let v = d.values.map(Int.init)
                claim("Table of contents", d.values[6], v[7] * 8, c, "tocoff")
                claim("Module table", d.values[8], v[9] * (header.is64Bit ? 56 : 52), c, "modtaboff")
                claim("External reference symbols", d.values[10], v[11] * 4, c, "extrefsymoff")
                claim("Indirect symbol table", d.values[12], v[13] * 4, c, "indirectsymoff")
                claim("External relocations", d.values[14], v[15] * 8, c, "extreloff")
                claim("Local relocations", d.values[16], v[17] * 8, c, "locreloff")
            case let .dyldInfo(i):
                claim("Rebase info", i.rebaseOffset, Int(i.rebaseSize), c, "rebase_off")
                claim("Bind info", i.bindOffset, Int(i.bindSize), c, "bind_off")
                claim("Weak bind info", i.weakBindOffset, Int(i.weakBindSize), c, "weak_bind_off")
                claim("Lazy bind info", i.lazyBindOffset, Int(i.lazyBindSize), c, "lazy_bind_off")
                claim("Export info", i.exportOffset, Int(i.exportSize), c, "export_off")
            case let .linkeditData(d):
                claim(Self.linkeditDataName(c.command), d.dataOffset, Int(d.dataSize), c, "dataoff")
            default:
                continue
            }
        }
        claims.sort { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }

        let segment = segment(named: "__LINKEDIT").map { s -> Range<Int> in
            let start = Int(clamping: s.fileOffset)
            return start..<start.addingReportingOverflow(Int(clamping: s.fileSize)).partialValue.clamped(min: start)
        }
        guard let bounds = segment ?? claims.first.map({ $0.range.lowerBound..<(claims.map(\.range.upperBound).max() ?? 0) })
        else { return [] }

        var regions: [LinkeditRegion] = []
        func gap(_ range: Range<Int>) {
            let end = min(bounds.upperBound, reader.count)
            guard end > bounds.lowerBound else { return }
            let clamped = range.clamped(to: bounds.lowerBound..<end)
            guard !clamped.isEmpty else { return }
            let zero = (try? reader.data(clamped.lowerBound, clamped.count))?.allSatisfy { $0 == 0 } ?? false
            regions.append(LinkeditRegion(
                index: regions.count, name: zero ? "Padding" : "Unclaimed bytes", kind: zero ? .padding : .unclaimed,
                range: clamped, commandIndex: nil, source: nil,
                problems: zero ? [] : ["\(clamped.count) bytes that no load command points at are not zero"]))
        }

        var cursor = bounds.lowerBound
        for (i, c) in claims.enumerated() {
            if c.range.lowerBound > cursor { gap(cursor..<c.range.lowerBound) }
            var problems: [String] = []
            if let previous = claims[..<i].last(where: { $0.range.overlaps(c.range) }) {
                problems.append("overlaps \(previous.name.lowercased())")
            }
            if let segment, !(segment.contains(c.range.lowerBound) && c.range.upperBound <= segment.upperBound) {
                problems.append("lies outside the __LINKEDIT segment")
            }
            if c.range.upperBound > reader.count {
                problems.append("extends past the end of the image")
            }
            regions.append(LinkeditRegion(index: regions.count, name: c.name, kind: .data, range: c.range,
                                          commandIndex: c.command, source: c.source, problems: problems))
            cursor = max(cursor, c.range.upperBound)
        }
        if cursor < bounds.upperBound { gap(cursor..<bounds.upperBound) }
        return regions
    }

    /// The `__LINKEDIT` segment's file range, clamped to the image.
    public var linkeditSegmentRange: Range<Int>? {
        guard let s = segment(named: "__LINKEDIT") else { return nil }
        let start = min(Int(clamping: s.fileOffset), reader.count)
        return start..<min(start + min(Int(clamping: s.fileSize), reader.count), reader.count)
    }

    static func linkeditDataName(_ command: UInt32) -> String {
        switch command {
        case LC.codeSignature: "Code signature"
        case LC.segmentSplitInfo: "Segment split info"
        case LC.functionStarts: "Function starts"
        case LC.dataInCode: "Data in code"
        case LC.dylibCodeSignDRs: "Code signing DRs"
        case LC.linkerOptimizationHint: "Linker optimization hints"
        case LC.dyldExportsTrie: "Exports trie"
        case LC.dyldChainedFixups: "Chained fixups"
        case LC.atomInfo: "Atom info"
        case LC.functionVariants: "Function variants"
        case LC.functionVariantFixups: "Function variant fixups"
        default: LC.name(command)
        }
    }
}

private extension Int {
    func clamped(min lower: Int) -> Int { Swift.max(self, lower) }
}

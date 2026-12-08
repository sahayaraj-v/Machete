import Foundation

/// The LC_DYLD_CHAINED_FIXUPS payload: the import table and per-segment fixup chain starts.
public struct ChainedFixups: Sendable {
    public struct Import: Sendable, Identifiable, Hashable {
        public let index: Int
        public let name: String
        /// 1-based library ordinal, or 0 self, -1 main executable, -2 flat lookup, -3 weak lookup.
        public let libraryOrdinal: Int
        public let isWeak: Bool
        public let addend: Int64
        public var id: Int { index }
    }

    public struct SegmentStarts: Sendable, Identifiable {
        public let segmentIndex: Int
        public let pageSize: UInt16
        public let pointerFormat: UInt16
        public let segmentOffset: UInt64
        public let maxValidPointer: UInt32
        public let pageCount: UInt16
        public var id: Int { segmentIndex }

        public var pointerFormatName: String {
            let names: [UInt16: String] = [
                1: "ARM64E", 2: "64", 3: "32", 4: "32_CACHE", 5: "32_FIRMWARE", 6: "64_OFFSET",
                7: "ARM64E_KERNEL", 8: "64_KERNEL_CACHE", 9: "ARM64E_USERLAND", 10: "ARM64E_FIRMWARE",
                11: "X86_64_KERNEL_CACHE", 12: "ARM64E_USERLAND24", 13: "ARM64E_SHARED_CACHE",
                14: "ARM64E_SEGMENTED",
            ]
            return "DYLD_CHAINED_PTR_" + (names[pointerFormat] ?? "\(pointerFormat)")
        }
    }

    public let version: UInt32
    public let importsFormat: UInt32
    public let symbolsFormat: UInt32
    public let imports: [Import]
    public let segments: [SegmentStarts]

    public var importsFormatName: String {
        switch importsFormat {
        case 1: return "DYLD_CHAINED_IMPORT"
        case 2: return "DYLD_CHAINED_IMPORT_ADDEND"
        case 3: return "DYLD_CHAINED_IMPORT_ADDEND64"
        default: return "format \(importsFormat)"
        }
    }

    static func parse(_ image: ByteReader, offset: Int, size: Int) throws -> ChainedFixups {
        let r = try image.slice(offset: offset, count: size)
        let version = try r.u32(0)
        let startsOffset = Int(try r.u32(4))
        let importsOffset = Int(try r.u32(8))
        let symbolsOffset = Int(try r.u32(12))
        let importsCount = Int(try r.u32(16))
        let importsFormat = try r.u32(20)
        let symbolsFormat = try r.u32(24)

        guard symbolsFormat == 0 else {
            throw MachOError.malformed("compressed chained-fixup symbol names (format \(symbolsFormat)) are not supported")
        }
        let symbols = try r.slice(offset: symbolsOffset, count: r.count - symbolsOffset)

        let stride: Int
        switch importsFormat {
        case 1: stride = 4
        case 2: stride = 8
        case 3: stride = 16
        default: throw MachOError.malformed("unknown chained imports format \(importsFormat)")
        }
        try r.check(importsOffset, importsCount * stride)

        var imports: [Import] = []
        imports.reserveCapacity(importsCount)
        for i in 0..<importsCount {
            let o = importsOffset + i * stride
            let ordinal: Int, weak: Bool, nameOffset: Int, addend: Int64
            if importsFormat == 3 {
                let raw = try r.u64(o)
                let ord = UInt16(raw & 0xffff)
                ordinal = ord >= 0xfff0 ? Int(Int16(bitPattern: ord)) : Int(ord)
                weak = (raw >> 16) & 1 != 0
                nameOffset = Int(raw >> 32)
                addend = Int64(bitPattern: try r.u64(o + 8))
            } else {
                let raw = try r.u32(o)
                let ord = UInt8(raw & 0xff)
                ordinal = ord >= 0xf0 ? Int(Int8(bitPattern: ord)) : Int(ord)
                weak = (raw >> 8) & 1 != 0
                nameOffset = Int(raw >> 9)
                addend = importsFormat == 2 ? Int64(try r.i32(o + 4)) : 0
            }
            let name = symbols.contains(nameOffset, 0) ? try symbols.cString(nameOffset) : "<bad name offset \(nameOffset)>"
            imports.append(Import(index: i, name: name, libraryOrdinal: ordinal, isWeak: weak, addend: addend))
        }

        var segments: [SegmentStarts] = []
        if startsOffset != 0, r.contains(startsOffset, 4) {
            let segCount = Int(try r.u32(startsOffset))
            try r.check(startsOffset + 4, segCount * 4)
            for i in 0..<segCount {
                let infoOffset = Int(try r.u32(startsOffset + 4 + i * 4))
                guard infoOffset != 0 else { continue }
                let s = startsOffset + infoOffset
                segments.append(SegmentStarts(
                    segmentIndex: i, pageSize: try r.u16(s + 4), pointerFormat: try r.u16(s + 6),
                    segmentOffset: try r.u64(s + 8), maxValidPointer: try r.u32(s + 16), pageCount: try r.u16(s + 20)))
            }
        }
        return ChainedFixups(version: version, importsFormat: importsFormat, symbolsFormat: symbolsFormat,
                             imports: imports, segments: segments)
    }
}

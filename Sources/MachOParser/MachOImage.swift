import Foundation

public struct MachHeader: Sendable {
    public let magic: UInt32
    public let is64Bit: Bool
    public let isLittleEndian: Bool
    public let cpuType: Int32
    public let cpuSubtype: Int32
    public let fileType: UInt32
    public let commandCount: UInt32
    public let commandsSize: UInt32
    public let flags: UInt32
    public let reserved: UInt32

    public var size: Int { is64Bit ? 32 : 28 }
    public var cpuName: String { CPU.name(type: cpuType, subtype: cpuSubtype) }
    public var fileTypeName: String { FileType.name(fileType) }
    public var fileTypeDescription: String { FileType.description(fileType) }
    public var flagNames: [String] { describeFlags(flags, headerFlagTable) }
    public var magicName: String {
        (is64Bit ? "MH_MAGIC_64" : "MH_MAGIC") + (isLittleEndian ? " (little-endian)" : " (big-endian)")
    }

    public var fields: [Field] {
        var f = [
            Field("magic", "\(Fmt.hex(magic, width: 8)) \(magicName)"),
            Field("cputype", "\(cpuType) (\(cpuName))"),
            Field("cpusubtype", Fmt.hex(UInt32(bitPattern: cpuSubtype))
                + (CPU.subtypeCapabilities(type: cpuType, subtype: cpuSubtype).map { " (\($0))" } ?? "")),
            Field("filetype", "\(fileType) (\(fileTypeName): \(fileTypeDescription))"),
            Field("ncmds", "\(commandCount)"),
            Field("sizeofcmds", "\(commandsSize)"),
            Field("flags", "\(Fmt.hex(flags)) \(flagNames.joined(separator: " "))"),
        ]
        if is64Bit { f.append(Field("reserved", Fmt.hex(reserved))) }
        return f
    }
}

/// One parsed Mach-O image (a thin file, one slice of a universal file, or an archive member).
///
/// Header, load commands and the symbol table are parsed eagerly; the remaining tables
/// (exports, fixups, strings, code signature, …) are decoded on demand by the methods below.
public struct MachOImage: Sendable {
    /// Bytes of the image; offsets in load commands are relative to this reader.
    public let reader: ByteReader
    public let header: MachHeader
    public let loadCommands: [LoadCommand]
    public let segments: [Segment]
    public let sections: [Section]
    public let symbols: [Symbol]
    /// Non-fatal problems found while parsing.
    public let warnings: [String]

    public init(reader input: ByteReader) throws {
        let rawMagic = try input.u32BE(0)
        let is64: Bool
        let little: Bool
        switch rawMagic {
        case Magic.machO32: (is64, little) = (false, false)
        case Magic.machO32Swapped: (is64, little) = (false, true)
        case Magic.machO64: (is64, little) = (true, false)
        case Magic.machO64Swapped: (is64, little) = (true, true)
        default: throw MachOError.unrecognizedFormat(magic: rawMagic)
        }
        let r = input.withEndianness(littleEndian: little)
        let header = MachHeader(
            magic: try r.u32(0), is64Bit: is64, isLittleEndian: little,
            cpuType: try r.i32(4), cpuSubtype: try r.i32(8), fileType: try r.u32(12),
            commandCount: try r.u32(16), commandsSize: try r.u32(20), flags: try r.u32(24),
            reserved: try is64 ? r.u32(28) : 0)

        var warnings: [String] = []
        var commands: [LoadCommand] = []
        let commandsEnd = header.size + Int(header.commandsSize)
        if !r.contains(header.size, Int(header.commandsSize)) {
            warnings.append("sizeofcmds (\(header.commandsSize)) extends past the end of the image")
        }
        var offset = header.size
        var sectionOrdinal = 1
        for index in 0..<Int(header.commandCount) {
            guard r.contains(offset, 8) else {
                warnings.append("load command #\(index) at \(Fmt.hex(offset)) is past the end of the image; stopped")
                break
            }
            let cmd = try r.u32(offset)
            let size = Int(try r.u32(offset + 4))
            guard size >= 8, r.contains(offset, size) else {
                warnings.append("load command #\(index) (\(LC.name(cmd))) has invalid size \(size); stopped")
                break
            }
            if offset + size > commandsEnd {
                warnings.append("load command #\(index) (\(LC.name(cmd))) extends past sizeofcmds")
            }
            if size % (is64 ? 8 : 4) != 0 {
                warnings.append("load command #\(index) (\(LC.name(cmd))) size \(size) is not aligned")
            }
            let payload: LoadCommand.Payload
            do {
                payload = try LoadCommandParser.parse(cmd, try r.slice(offset: offset, count: size), index: index,
                                                      is64: is64, sectionOrdinal: &sectionOrdinal)
            } catch {
                warnings.append("load command #\(index) (\(LC.name(cmd))): \(error)")
                payload = .raw
            }
            commands.append(LoadCommand(index: index, offset: offset, command: cmd, size: UInt32(size), payload: payload))
            offset += size
        }

        let segments = commands.compactMap(\.segment)
        var symbols: [Symbol] = []
        for command in commands {
            guard case let .symtab(symtab) = command.payload else { continue }
            do {
                symbols = try Self.parseSymbols(r, symtab, is64: is64)
            } catch {
                warnings.append("symbol table: \(error)")
            }
            break
        }
        if header.flags & HeaderFlag.dylibInCache != 0 {
            warnings.append("image was extracted from a dyld shared cache; LINKEDIT offsets may be invalid")
        }

        self.reader = r
        self.header = header
        self.loadCommands = commands
        self.segments = segments
        self.sections = segments.flatMap(\.sections)
        self.symbols = symbols
        self.warnings = warnings
    }

    static func parseSymbols(_ r: ByteReader, _ st: SymtabCommand, is64: Bool) throws -> [Symbol] {
        let entrySize = is64 ? 16 : 12
        let count = Int(st.symbolCount)
        let base = Int(st.symbolOffset)
        try r.check(base, count * entrySize)
        let strings = try r.slice(offset: Int(st.stringTableOffset), count: Int(st.stringTableSize))
        var result: [Symbol] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            let o = base + i * entrySize
            let strx = Int(try r.u32(o))
            let name: String
            if strx < strings.count {
                name = try strings.cString(strx)
            } else {
                name = "<bad string index \(strx)>"
            }
            result.append(Symbol(index: i, name: name, type: try r.u8(o + 4), sectionOrdinal: try r.u8(o + 5),
                                 desc: try r.u16(o + 6), value: try is64 ? r.u64(o + 8) : UInt64(r.u32(o + 8))))
        }
        return result
    }
}

// MARK: - Convenience accessors

extension MachOImage {
    public var size: Int { reader.count }

    public var uuid: UUID? {
        for c in loadCommands { if case let .uuid(u) = c.payload { return u } }
        return nil
    }

    public var buildVersion: BuildVersion? {
        for c in loadCommands { if case let .buildVersion(b) = c.payload { return b } }
        return nil
    }

    /// "macOS 14.0 (SDK 15.2)", from LC_BUILD_VERSION or a legacy LC_VERSION_MIN_*.
    public var platformDescription: String? {
        for c in loadCommands {
            switch c.payload {
            case let .buildVersion(b): return "\(b.platformName) \(b.minOS.short) (SDK \(b.sdk.short))"
            case let .versionMin(p, v, sdk): return "\(Platform.name(p)) \(v.short) (SDK \(sdk.short))"
            default: continue
            }
        }
        return nil
    }

    public var sourceVersion: SourceVersion? {
        for c in loadCommands { if case let .sourceVersion(v) = c.payload { return v } }
        return nil
    }

    public var installName: String? {
        loadCommands.lazy.compactMap(\.dylib).first { $0.command == LC.idDylib }?.path
    }

    public var dylinker: String? {
        for c in loadCommands { if case let .dylinker(p) = c.payload, c.command == LC.loadDylinker { return p } }
        return nil
    }

    public var rpaths: [String] {
        loadCommands.compactMap { if case let .rpath(p) = $0.payload { return p } else { return nil } }
    }

    /// Libraries in load order; index + 1 is the library ordinal used by symbols and binds.
    public var linkedLibraries: [DylibReference] {
        loadCommands.compactMap(\.dylib).filter { $0.command != LC.idDylib }
    }

    public var dyldInfo: DyldInfo? {
        for c in loadCommands { if case let .dyldInfo(d) = c.payload { return d } }
        return nil
    }

    public func linkeditData(_ command: UInt32) -> LinkeditData? {
        loadCommands.first { $0.command == command }?.linkeditData
    }

    public func segment(named name: String) -> Segment? {
        segments.first { $0.name == name }
    }

    /// VM address of the mach header: the segment that maps file offset 0.
    public var imageBase: UInt64 {
        segments.first { $0.fileOffset == 0 && $0.fileSize > 0 }?.vmAddress ?? 0
    }

    /// The entry point VM address, from LC_MAIN.
    public var entryPoint: UInt64? {
        for c in loadCommands {
            if case let .entryPoint(offset, _) = c.payload { return virtualAddress(forFileOffset: offset) ?? imageBase &+ offset }
        }
        return nil
    }

    public var isEncrypted: Bool {
        loadCommands.contains { if case let .encryptionInfo(_, _, id) = $0.payload { return id != 0 } else { return false } }
    }

    /// The section with the given 1-based ordinal (as used in `nlist.n_sect`).
    public func section(ordinal: Int) -> Section? {
        guard ordinal >= 1, ordinal <= sections.count else { return nil }
        return sections[ordinal - 1]
    }

    public func section(containing address: UInt64) -> Section? {
        sections.first { address >= $0.address && address - $0.address < $0.size }
    }

    public func fileOffset(forAddress address: UInt64) -> Int? {
        for s in segments where s.fileSize > 0 && address >= s.vmAddress && address - s.vmAddress < s.fileSize {
            return Int(saturating: s.fileOffset &+ (address - s.vmAddress))
        }
        return nil
    }

    public func virtualAddress(forFileOffset offset: UInt64) -> UInt64? {
        for s in segments where s.fileSize > 0 && offset >= s.fileOffset && offset - s.fileOffset < s.fileSize {
            return s.vmAddress &+ (offset - s.fileOffset)
        }
        return nil
    }

    /// The on-disk bytes of a section (empty for zero-fill sections).
    public func data(of section: Section) throws -> ArraySlice<UInt8> {
        guard !section.isZeroFill, section.size > 0 else { return [] }
        return try reader.bytes(Int(section.offset), Int(saturating: section.size))
    }

    /// Display name for a library ordinal (as used by chained-fixup imports: 0 self, -1 main, -2 flat, -3 weak).
    public func libraryName(forOrdinal ordinal: Int) -> String {
        switch ordinal {
        case 0: return "<this image>"
        case -1: return "<main executable>"
        case -2: return "<flat lookup>"
        case -3: return "<weak lookup>"
        default:
            let libs = linkedLibraries
            guard ordinal >= 1, ordinal <= libs.count else { return "<bad ordinal \(ordinal)>" }
            return libs[ordinal - 1].shortName
        }
    }

    /// Library an undefined symbol binds to, for two-level namespace images.
    public func libraryName(for symbol: Symbol) -> String? {
        guard symbol.kind == .undefined || symbol.kind == .common, header.flags & HeaderFlag.twoLevel != 0 else { return nil }
        switch symbol.libraryOrdinal {
        case 0xfe: return libraryName(forOrdinal: -2)
        case 0xff: return libraryName(forOrdinal: -1)
        case let n: return libraryName(forOrdinal: n)
        }
    }

    /// `nm`-style type letter (T, D, B, S, U, A, C, I, -); lowercase when not external.
    public func nmType(for symbol: Symbol) -> String {
        if symbol.isDebug { return "-" }
        let letter: String
        switch symbol.kind {
        case .undefined: letter = "U"
        case .common: letter = "C"
        case .absolute: letter = "A"
        case .indirect: letter = "I"
        case .prebound: letter = "P"
        case .section:
            switch section(ordinal: Int(symbol.sectionOrdinal)).map({ ($0.segmentName, $0.name) }) {
            case ("__TEXT", "__text")?: letter = "T"
            case ("__DATA", "__data")?: letter = "D"
            case ("__DATA", "__bss")?: letter = "B"
            default: letter = "S"
            }
        default: letter = "?"
        }
        return symbol.isExternal ? letter : letter.lowercased()
    }

    /// Where a symbol lives: "__TEXT,__text" for definitions, a library for imports.
    public func location(of symbol: Symbol) -> String {
        switch symbol.kind {
        case .section: return section(ordinal: Int(symbol.sectionOrdinal))?.qualifiedName ?? "section \(symbol.sectionOrdinal)"
        case .undefined, .common: return libraryName(for: symbol) ?? ""
        case .debug: return symbol.stabName ?? ""
        case .absolute: return "absolute"
        case .indirect: return "indirect"
        default: return ""
        }
    }
}

// MARK: - On-demand tables

public struct StringEntry: Sendable, Identifiable, Hashable {
    public let id: Int
    public let address: UInt64
    public let fileOffset: Int
    public let section: String
    public let value: String
}

extension MachOImage {
    /// Exported symbols, from LC_DYLD_EXPORTS_TRIE or the export trie in LC_DYLD_INFO.
    public func exports() throws -> [ExportedSymbol] {
        if let trie = linkeditData(LC.dyldExportsTrie) {
            return try ExportTrie.parse(reader, offset: Int(trie.dataOffset), size: Int(trie.dataSize))
        }
        if let info = dyldInfo, info.exportSize > 0 {
            return try ExportTrie.parse(reader, offset: Int(info.exportOffset), size: Int(info.exportSize))
        }
        return []
    }

    /// Start addresses of every function, decoded from LC_FUNCTION_STARTS.
    public func functionStarts() throws -> [UInt64] {
        guard let cmd = linkeditData(LC.functionStarts) else { return [] }
        let data = try reader.slice(offset: Int(cmd.dataOffset), count: Int(cmd.dataSize))
        var address = segment(named: "__TEXT")?.vmAddress ?? imageBase
        var result: [UInt64] = []
        var o = 0
        while o < data.count {
            let delta = try data.uleb128(&o)
            if delta == 0 { break }
            address &+= delta
            result.append(address)
        }
        return result
    }

    /// NUL-terminated strings found in C-string literal sections.
    public func cStrings(minimumLength: Int = 1) -> [StringEntry] {
        var result: [StringEntry] = []
        for section in sections where section.type == SectionType.cStringLiterals {
            guard let bytes = try? data(of: section) else { continue }
            var start = bytes.startIndex
            for i in bytes.indices where bytes[i] == 0 {
                if i - start >= minimumLength {
                    let relative = start - bytes.startIndex
                    result.append(StringEntry(
                        id: result.count, address: section.address &+ UInt64(relative),
                        fileOffset: Int(section.offset) + relative, section: section.qualifiedName,
                        value: String(decoding: bytes[start..<i], as: UTF8.self)))
                }
                start = i + 1
            }
        }
        return result
    }

    public func codeSignature() throws -> CodeSignature? {
        guard let cmd = linkeditData(LC.codeSignature) else { return nil }
        return try CodeSignature.parse(reader, offset: Int(cmd.dataOffset), size: Int(cmd.dataSize))
    }

    public func chainedFixups() throws -> ChainedFixups? {
        guard let cmd = linkeditData(LC.dyldChainedFixups) else { return nil }
        return try ChainedFixups.parse(reader, offset: Int(cmd.dataOffset), size: Int(cmd.dataSize))
    }
}

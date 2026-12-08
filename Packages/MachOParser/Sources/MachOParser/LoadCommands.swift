import Foundation

/// A labelled value used by the viewers to display any structure generically.
public struct Field: Sendable, Hashable, Identifiable {
    public let key: String
    public let value: String
    public var id: String { key }
    public init(_ key: String, _ value: String) {
        self.key = key
        self.value = value
    }
}

// MARK: - Command payloads

public struct Segment: Sendable, Identifiable {
    public let commandIndex: Int
    public let name: String
    public let vmAddress: UInt64
    public let vmSize: UInt64
    public let fileOffset: UInt64
    public let fileSize: UInt64
    public let maxProtection: Int32
    public let initialProtection: Int32
    public let flags: UInt32
    public let sections: [Section]
    public var id: Int { commandIndex }
    public var flagNames: [String] { describeFlags(flags, segmentFlagTable) }

    public func containsAddress(_ address: UInt64) -> Bool {
        address >= vmAddress && address - vmAddress < vmSize
    }
}

public struct Section: Sendable, Identifiable {
    /// 1-based ordinal across the whole image, as referenced by `nlist.n_sect`.
    public let ordinal: Int
    public let name: String
    public let segmentName: String
    public let address: UInt64
    public let size: UInt64
    public let offset: UInt32
    public let alignment: UInt32
    public let relocationOffset: UInt32
    public let relocationCount: UInt32
    public let flags: UInt32
    public let reserved1: UInt32
    public let reserved2: UInt32
    public let reserved3: UInt32

    public var id: Int { ordinal }
    public var type: UInt32 { flags & 0xff }
    public var typeName: String { SectionType.name(type) }
    public var attributeNames: [String] { describeFlags(flags & 0xffff_ff00, sectionAttributeTable) }
    public var isZeroFill: Bool { SectionType.zeroFillTypes.contains(type) }
    public var qualifiedName: String { "\(segmentName),\(name)" }
}

public struct SymtabCommand: Sendable {
    public let symbolOffset: UInt32
    public let symbolCount: UInt32
    public let stringTableOffset: UInt32
    public let stringTableSize: UInt32
}

public struct DysymtabCommand: Sendable {
    public static let fieldNames = [
        "ilocalsym", "nlocalsym", "iextdefsym", "nextdefsym", "iundefsym", "nundefsym",
        "tocoff", "ntoc", "modtaboff", "nmodtab", "extrefsymoff", "nextrefsyms",
        "indirectsymoff", "nindirectsyms", "extreloff", "nextrel", "locreloff", "nlocrel",
    ]
    public let values: [UInt32]
    public var localSymbols: Range<UInt32> { values[0]..<(values[0] &+ values[1]) }
    public var externalSymbols: Range<UInt32> { values[2]..<(values[2] &+ values[3]) }
    public var undefinedSymbols: Range<UInt32> { values[4]..<(values[4] &+ values[5]) }
}

public struct DylibReference: Sendable, Identifiable, Hashable {
    public let commandIndex: Int
    public let command: UInt32
    public let path: String
    public let timestamp: UInt32
    public let currentVersion: PackedVersion
    public let compatibilityVersion: PackedVersion
    public var id: Int { commandIndex }

    public var kind: String {
        switch command {
        case LC.loadWeakDylib: return "weak"
        case LC.reexportDylib: return "reexport"
        case LC.loadUpwardDylib: return "upward"
        case LC.lazyLoadDylib: return "lazy"
        case LC.idDylib: return "id"
        default: return "load"
        }
    }

    /// "libSystem.B.dylib", "Foundation", …
    public var shortName: String { (path as NSString).lastPathComponent }
}

public struct BuildVersion: Sendable {
    public struct Tool: Sendable {
        public let tool: UInt32
        public let version: PackedVersion
        public var name: String { BuildTool.name(tool) }
    }
    public let platform: UInt32
    public let minOS: PackedVersion
    public let sdk: PackedVersion
    public let tools: [Tool]
    public var platformName: String { Platform.name(platform) }
}

public struct LinkeditData: Sendable {
    public let dataOffset: UInt32
    public let dataSize: UInt32
}

public struct DyldInfo: Sendable {
    public let rebaseOffset, rebaseSize, bindOffset, bindSize, weakBindOffset, weakBindSize: UInt32
    public let lazyBindOffset, lazyBindSize, exportOffset, exportSize: UInt32
}

// MARK: - Load command

public struct LoadCommand: Sendable, Identifiable {
    public let index: Int
    /// Offset of the command from the start of the Mach-O image.
    public let offset: Int
    public let command: UInt32
    public let size: UInt32
    public let payload: Payload

    public var id: Int { index }
    public var name: String { LC.name(command) }

    public enum Payload: Sendable {
        case segment(Segment)
        case symtab(SymtabCommand)
        case dysymtab(DysymtabCommand)
        case dylib(DylibReference)
        case dylinker(String)
        case rpath(String)
        case uuid(UUID)
        case buildVersion(BuildVersion)
        case versionMin(platform: UInt32, version: PackedVersion, sdk: PackedVersion)
        case sourceVersion(SourceVersion)
        case entryPoint(offset: UInt64, stackSize: UInt64)
        case linkeditData(LinkeditData)
        case dyldInfo(DyldInfo)
        case encryptionInfo(offset: UInt32, size: UInt32, cryptID: UInt32)
        case linkerOption([String])
        case string(String)
        case filesetEntry(vmAddress: UInt64, fileOffset: UInt64, entryID: String)
        case note(owner: String, offset: UInt64, size: UInt64)
        case raw
    }

    public var segment: Segment? {
        if case let .segment(s) = payload { return s }
        return nil
    }

    public var dylib: DylibReference? {
        if case let .dylib(d) = payload { return d }
        return nil
    }

    public var linkeditData: LinkeditData? {
        if case let .linkeditData(d) = payload { return d }
        return nil
    }

    /// One-line description.
    public var summary: String {
        switch payload {
        case let .segment(s):
            return "\(s.name.isEmpty ? "<unnamed>" : s.name)  \(Fmt.hex(s.vmAddress))–\(Fmt.hex(s.vmAddress &+ s.vmSize))  \(Fmt.protection(s.initialProtection))  \(s.sections.count) sections"
        case let .symtab(s):
            return "\(s.symbolCount) symbols, \(s.stringTableSize) bytes of strings"
        case let .dysymtab(d):
            return "\(d.values[1]) local, \(d.values[3]) external, \(d.values[5]) undefined"
        case let .dylib(d):
            return "\(d.path) (\(d.currentVersion))"
        case let .dylinker(path), let .rpath(path), let .string(path):
            return path
        case let .uuid(u):
            return u.uuidString
        case let .buildVersion(b):
            return "\(b.platformName) \(b.minOS.short), SDK \(b.sdk.short)"
        case let .versionMin(platform, version, sdk):
            return "\(Platform.name(platform)) \(version.short), SDK \(sdk.short)"
        case let .sourceVersion(v):
            return v.description
        case let .entryPoint(offset, _):
            return "entry offset \(Fmt.hex(offset))"
        case let .linkeditData(d):
            return "\(Fmt.hex(d.dataOffset)), \(d.dataSize) bytes"
        case let .dyldInfo(d):
            return "rebase \(d.rebaseSize), bind \(d.bindSize), lazy \(d.lazyBindSize), export \(d.exportSize) bytes"
        case let .encryptionInfo(offset, size, cryptID):
            return "\(cryptID == 0 ? "not encrypted" : "encrypted (id \(cryptID))"), \(Fmt.hex(offset)) + \(size)"
        case let .linkerOption(options):
            return options.joined(separator: " ")
        case let .filesetEntry(address, _, entryID):
            return "\(entryID) @ \(Fmt.hex(address))"
        case let .note(owner, offset, size):
            return "\(owner) \(Fmt.hex(offset)) + \(size)"
        case .raw:
            return "\(size) bytes"
        }
    }

    /// Every decoded field, for detail views.
    public var fields: [Field] {
        var f = [Field("cmd", "\(name) (\(Fmt.hex(command)))"), Field("cmdsize", "\(size)"), Field("offset", Fmt.hex(offset))]
        switch payload {
        case let .segment(s):
            f += [
                Field("segname", s.name), Field("vmaddr", Fmt.hex(s.vmAddress, width: 16)),
                Field("vmsize", Fmt.hex(s.vmSize)), Field("fileoff", Fmt.hex(s.fileOffset)),
                Field("filesize", Fmt.hex(s.fileSize)), Field("maxprot", Fmt.protection(s.maxProtection)),
                Field("initprot", Fmt.protection(s.initialProtection)), Field("nsects", "\(s.sections.count)"),
                Field("flags", s.flags == 0 ? "0" : s.flagNames.joined(separator: " ")),
            ]
            for sect in s.sections {
                f.append(Field("section \(sect.ordinal)", "\(sect.qualifiedName)  \(Fmt.hex(sect.address)) size \(Fmt.hex(sect.size)) \(sect.typeName)"))
            }
        case let .symtab(s):
            f += [
                Field("symoff", Fmt.hex(s.symbolOffset)), Field("nsyms", "\(s.symbolCount)"),
                Field("stroff", Fmt.hex(s.stringTableOffset)), Field("strsize", "\(s.stringTableSize)"),
            ]
        case let .dysymtab(d):
            for (key, value) in zip(DysymtabCommand.fieldNames, d.values) { f.append(Field(key, "\(value)")) }
        case let .dylib(d):
            f += [
                Field("name", d.path), Field("timestamp", "\(d.timestamp)"),
                Field("current version", d.currentVersion.description),
                Field("compatibility version", d.compatibilityVersion.description),
            ]
        case let .dylinker(path): f.append(Field("name", path))
        case let .rpath(path): f.append(Field("path", path))
        case let .string(s): f.append(Field("value", s))
        case let .uuid(u): f.append(Field("uuid", u.uuidString))
        case let .buildVersion(b):
            f += [Field("platform", b.platformName), Field("minos", b.minOS.description), Field("sdk", b.sdk.description), Field("ntools", "\(b.tools.count)")]
            for (i, tool) in b.tools.enumerated() { f.append(Field("tool \(i)", "\(tool.name) \(tool.version)")) }
        case let .versionMin(platform, version, sdk):
            f += [Field("platform", Platform.name(platform)), Field("version", version.description), Field("sdk", sdk.description)]
        case let .sourceVersion(v): f.append(Field("version", v.description))
        case let .entryPoint(offset, stackSize):
            f += [Field("entryoff", Fmt.hex(offset)), Field("stacksize", "\(stackSize)")]
        case let .linkeditData(d):
            f += [Field("dataoff", Fmt.hex(d.dataOffset)), Field("datasize", "\(d.dataSize)")]
        case let .dyldInfo(d):
            f += [
                Field("rebase_off", Fmt.hex(d.rebaseOffset)), Field("rebase_size", "\(d.rebaseSize)"),
                Field("bind_off", Fmt.hex(d.bindOffset)), Field("bind_size", "\(d.bindSize)"),
                Field("weak_bind_off", Fmt.hex(d.weakBindOffset)), Field("weak_bind_size", "\(d.weakBindSize)"),
                Field("lazy_bind_off", Fmt.hex(d.lazyBindOffset)), Field("lazy_bind_size", "\(d.lazyBindSize)"),
                Field("export_off", Fmt.hex(d.exportOffset)), Field("export_size", "\(d.exportSize)"),
            ]
        case let .encryptionInfo(offset, size, cryptID):
            f += [Field("cryptoff", Fmt.hex(offset)), Field("cryptsize", "\(size)"), Field("cryptid", "\(cryptID)")]
        case let .linkerOption(options):
            for (i, option) in options.enumerated() { f.append(Field("option \(i)", option)) }
        case let .filesetEntry(address, fileOffset, entryID):
            f += [Field("entry_id", entryID), Field("vmaddr", Fmt.hex(address)), Field("fileoff", Fmt.hex(fileOffset))]
        case let .note(owner, offset, size):
            f += [Field("data_owner", owner), Field("offset", Fmt.hex(offset)), Field("size", "\(size)")]
        case .raw:
            break
        }
        return f
    }
}

// MARK: - Parsing

enum LoadCommandParser {
    static func parse(_ cmd: UInt32, _ r: ByteReader, index: Int, is64: Bool, sectionOrdinal: inout Int) throws -> LoadCommand.Payload {
        func lcString(_ fieldOffset: Int) throws -> String {
            try r.cString(Int(r.u32(fieldOffset)))
        }

        switch cmd {
        case LC.segment, LC.segment64:
            return .segment(try parseSegment(r, index: index, is64: cmd == LC.segment64, sectionOrdinal: &sectionOrdinal))
        case LC.symtab:
            return .symtab(SymtabCommand(symbolOffset: try r.u32(8), symbolCount: try r.u32(12),
                                         stringTableOffset: try r.u32(16), stringTableSize: try r.u32(20)))
        case LC.dysymtab:
            return .dysymtab(DysymtabCommand(values: try (0..<18).map { try r.u32(8 + $0 * 4) }))
        case _ where LC.dylibCommands.contains(cmd):
            return .dylib(DylibReference(commandIndex: index, command: cmd, path: try lcString(8), timestamp: try r.u32(12),
                                         currentVersion: PackedVersion(try r.u32(16)),
                                         compatibilityVersion: PackedVersion(try r.u32(20))))
        case LC.loadDylinker, LC.idDylinker:
            return .dylinker(try lcString(8))
        case LC.rpath:
            return .rpath(try lcString(8))
        case LC.subFramework, LC.subUmbrella, LC.subClient, LC.subLibrary, LC.dyldEnvironment, LC.targetTriple:
            return .string(try lcString(8))
        case LC.uuid:
            let bytes = Array(try r.bytes(8, 16))
            let raw = bytes.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
            return .uuid(UUID(uuid: raw))
        case LC.buildVersion:
            let count = Int(try r.u32(20))
            try r.check(24, count * 8)
            let tools = try (0..<count).map {
                BuildVersion.Tool(tool: try r.u32(24 + $0 * 8), version: PackedVersion(try r.u32(28 + $0 * 8)))
            }
            return .buildVersion(BuildVersion(platform: try r.u32(8), minOS: PackedVersion(try r.u32(12)),
                                              sdk: PackedVersion(try r.u32(16)), tools: tools))
        case LC.versionMinMacOS, LC.versionMinIPhoneOS, LC.versionMinTVOS, LC.versionMinWatchOS:
            return .versionMin(platform: Platform.forVersionMinCommand(cmd), version: PackedVersion(try r.u32(8)),
                               sdk: PackedVersion(try r.u32(12)))
        case LC.sourceVersion:
            return .sourceVersion(SourceVersion(try r.u64(8)))
        case LC.main:
            return .entryPoint(offset: try r.u64(8), stackSize: try r.u64(16))
        case _ where LC.linkeditDataCommands.contains(cmd):
            return .linkeditData(LinkeditData(dataOffset: try r.u32(8), dataSize: try r.u32(12)))
        case LC.dyldInfo, LC.dyldInfoOnly:
            let v = try (0..<10).map { try r.u32(8 + $0 * 4) }
            return .dyldInfo(DyldInfo(rebaseOffset: v[0], rebaseSize: v[1], bindOffset: v[2], bindSize: v[3],
                                      weakBindOffset: v[4], weakBindSize: v[5], lazyBindOffset: v[6],
                                      lazyBindSize: v[7], exportOffset: v[8], exportSize: v[9]))
        case LC.encryptionInfo, LC.encryptionInfo64:
            return .encryptionInfo(offset: try r.u32(8), size: try r.u32(12), cryptID: try r.u32(16))
        case LC.linkerOption:
            let count = try r.u32(8)
            var options: [String] = []
            var offset = 12
            for _ in 0..<count where offset < r.count {
                let option = try r.cString(offset)
                options.append(option)
                offset += option.utf8.count + 1
            }
            return .linkerOption(options)
        case LC.filesetEntry:
            return .filesetEntry(vmAddress: try r.u64(8), fileOffset: try r.u64(16), entryID: try lcString(24))
        case LC.note:
            return .note(owner: try r.fixedString(8, length: 16), offset: try r.u64(24), size: try r.u64(32))
        default:
            return .raw
        }
    }

    static func parseSegment(_ r: ByteReader, index: Int, is64: Bool, sectionOrdinal: inout Int) throws -> Segment {
        let name = try r.fixedString(8, length: 16)
        let vmAddress, vmSize, fileOffset, fileSize: UInt64
        let o: Int
        if is64 {
            vmAddress = try r.u64(24); vmSize = try r.u64(32); fileOffset = try r.u64(40); fileSize = try r.u64(48)
            o = 56
        } else {
            vmAddress = UInt64(try r.u32(24)); vmSize = UInt64(try r.u32(28))
            fileOffset = UInt64(try r.u32(32)); fileSize = UInt64(try r.u32(36))
            o = 40
        }
        let maxProtection = try r.i32(o)
        let initialProtection = try r.i32(o + 4)
        let sectionCount = Int(try r.u32(o + 8))
        let flags = try r.u32(o + 12)

        let entrySize = is64 ? 80 : 68
        let first = o + 16
        guard r.contains(first, sectionCount * entrySize) else {
            throw MachOError.malformed("segment \(name) declares \(sectionCount) sections, which do not fit in its load command")
        }
        var sections: [Section] = []
        sections.reserveCapacity(sectionCount)
        for i in 0..<sectionCount {
            let s = first + i * entrySize
            let address, size: UInt64
            let rest: Int
            if is64 {
                address = try r.u64(s + 32); size = try r.u64(s + 40); rest = s + 48
            } else {
                address = UInt64(try r.u32(s + 32)); size = UInt64(try r.u32(s + 36)); rest = s + 40
            }
            sections.append(Section(
                ordinal: sectionOrdinal,
                name: try r.fixedString(s, length: 16),
                segmentName: try r.fixedString(s + 16, length: 16),
                address: address, size: size,
                offset: try r.u32(rest), alignment: try r.u32(rest + 4),
                relocationOffset: try r.u32(rest + 8), relocationCount: try r.u32(rest + 12),
                flags: try r.u32(rest + 16), reserved1: try r.u32(rest + 20), reserved2: try r.u32(rest + 24),
                reserved3: is64 ? try r.u32(rest + 28) : 0))
            sectionOrdinal += 1
        }
        return Segment(commandIndex: index, name: name, vmAddress: vmAddress, vmSize: vmSize,
                       fileOffset: fileOffset, fileSize: fileSize, maxProtection: maxProtection,
                       initialProtection: initialProtection, flags: flags, sections: sections)
    }
}

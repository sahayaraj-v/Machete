import Foundation

/// An entry in a universal (fat) header.
public struct FatArch: Sendable {
    public let cpuType: Int32
    public let cpuSubtype: Int32
    public let offset: UInt64
    public let size: UInt64
    public let alignment: UInt32
    public var name: String { CPU.name(type: cpuType, subtype: cpuSubtype) }
}

/// A static library (`ar`) archive, as produced by `libtool -static`.
public struct Archive: Sendable {
    public struct Member: Sendable, Identifiable {
        public let index: Int
        public let name: String
        public let offset: Int
        public let size: Int
        public let isSymbolTable: Bool
        public let image: MachOImage?
        public let error: MachOError?
        public var id: Int { index }
    }

    public let members: [Member]

    static let signature = Array("!<arch>\n".utf8)

    static func matches(_ r: ByteReader) -> Bool {
        guard let head = try? r.bytes(0, signature.count) else { return false }
        return Array(head) == signature
    }

    init(reader r: ByteReader) throws {
        var members: [Member] = []
        var gnuLongNames: ByteReader?
        var offset = Archive.signature.count
        while r.contains(offset, 60) {
            var name = try r.fixedString(offset, length: 16).trimmingCharacters(in: .whitespaces)
            let sizeField = try r.fixedString(offset + 48, length: 10).trimmingCharacters(in: .whitespaces)
            guard let total = Int(sizeField), total >= 0, r.contains(offset + 60, total) else {
                throw MachOError.malformed("archive member header at \(Fmt.hex(offset)) has invalid size '\(sizeField)'")
            }
            var dataStart = offset + 60
            var dataSize = total

            if name.hasPrefix("#1/"), let length = Int(name.dropFirst(3)), length <= total {
                // BSD: the real name follows the header and is counted in the size.
                name = try r.fixedString(dataStart, length: length)
                dataStart += length
                dataSize -= length
            } else if name == "//" {
                gnuLongNames = try r.slice(offset: dataStart, count: total)
                name = "<GNU long-name table>"
            } else if name.count > 1, name.hasPrefix("/"), let index = Int(name.dropFirst()), let table = gnuLongNames {
                name = (try? table.cString(index))?.components(separatedBy: "\n").first ?? name
                if name.hasSuffix("/") { name.removeLast() }
            } else if name.count > 1, name.hasSuffix("/") {
                name.removeLast()
            }

            let isSymbolTable = name.hasPrefix("__.SYMDEF") || name == "/" || name == "/SYM64/"
            var image: MachOImage?
            var error: MachOError?
            if !isSymbolTable, dataSize > 0, !name.hasPrefix("<") {
                do {
                    image = try MachOImage(reader: try r.slice(offset: dataStart, count: dataSize))
                } catch let e as MachOError {
                    error = e
                }
            }
            members.append(Member(index: members.count, name: name, offset: dataStart, size: dataSize,
                                  isSymbolTable: isSymbolTable, image: image, error: error))
            offset = dataStart + dataSize
            if offset % 2 == 1 { offset += 1 }
        }
        self.members = members
    }
}

/// A file on disk: a thin Mach-O, a universal binary, or a static archive.
public struct BinaryFile: Sendable {
    public enum Format: Sendable, Equatable {
        case machO
        case universal(is64: Bool)
        case archive
    }

    public struct Slice: Sendable, Identifiable {
        public enum Content: Sendable {
            case machO(MachOImage)
            case archive(Archive)
            case failed(MachOError)
        }

        public let index: Int
        public let arch: FatArch?
        public let offset: Int
        public let size: Int
        public let content: Content
        public var id: Int { index }

        public var image: MachOImage? {
            if case let .machO(image) = content { return image }
            return nil
        }

        public var archName: String {
            if let arch { return arch.name }
            switch content {
            case let .machO(image): return image.header.cpuName
            case let .archive(archive): return archive.members.lazy.compactMap(\.image).first?.header.cpuName ?? "archive"
            case .failed: return "unknown"
            }
        }
    }

    public let path: String
    public let size: Int
    public let format: Format
    public let slices: [Slice]

    /// Opens a file by memory-mapping it. Bundles (`.app`, `.framework`, `.kext`, `.dSYM`) are
    /// resolved to their main binary first; see `resolveBundle(_:)`.
    public init(contentsOf url: URL) throws {
        let resolved = Self.resolveBundle(url)
        let data: Data
        do {
            data = try Data(contentsOf: resolved, options: .alwaysMapped)
        } catch {
            throw MachOError.io("cannot read \(resolved.path): \(error.localizedDescription)")
        }
        try self.init(data: data, path: resolved.path)
    }

    public init(bytes: [UInt8], path: String = "<memory>") throws {
        try self.init(data: Data(bytes), path: path)
    }

    public init(data: Data, path: String = "<memory>") throws {
        let r = ByteReader(data)
        self.path = path
        self.size = r.count
        guard r.count >= 8 else { throw MachOError.malformed("file is too small to be a Mach-O (\(r.count) bytes)") }

        let magic = try r.u32BE(0)
        if magic == Magic.fat || magic == Magic.fat64 {
            let is64 = magic == Magic.fat64
            let count = Int(try r.u32BE(4))
            // Java class files share 0xcafebabe; their "count" is the class-file version (>= 45).
            guard count > 0, count < 45 else { throw MachOError.unrecognizedFormat(magic: magic) }
            let entrySize = is64 ? 32 : 20
            try r.check(8, count * entrySize)
            var slices: [Slice] = []
            for i in 0..<count {
                let o = 8 + i * entrySize
                let arch = FatArch(
                    cpuType: Int32(bitPattern: try r.u32BE(o)), cpuSubtype: Int32(bitPattern: try r.u32BE(o + 4)),
                    offset: try is64 ? r.u64BE(o + 8) : UInt64(r.u32BE(o + 8)),
                    size: try is64 ? r.u64BE(o + 16) : UInt64(r.u32BE(o + 12)),
                    alignment: try r.u32BE(o + (is64 ? 24 : 16)))
                let offset = Int(saturating: arch.offset)
                let size = Int(saturating: arch.size)
                let content: Slice.Content
                do {
                    content = try Self.content(of: try r.slice(offset: offset, count: size))
                } catch let error as MachOError {
                    content = .failed(error)
                }
                slices.append(Slice(index: i, arch: arch, offset: offset, size: size, content: content))
            }
            self.format = .universal(is64: is64)
            self.slices = slices
        } else {
            let content = try Self.content(of: r)
            if case let .failed(error) = content { throw error }
            if case .archive = content { self.format = .archive } else { self.format = .machO }
            self.slices = [Slice(index: 0, arch: nil, offset: 0, size: r.count, content: content)]
        }
    }

    static func content(of r: ByteReader) throws -> Slice.Content {
        if Archive.matches(r) { return .archive(try Archive(reader: r)) }
        let magic = try r.u32BE(0)
        guard Magic.isMachO(magic) else { return .failed(.unrecognizedFormat(magic: magic)) }
        return .machO(try MachOImage(reader: r))
    }

    public var formatDescription: String {
        switch format {
        case .machO: return "Mach-O"
        case let .universal(is64): return "Universal binary\(is64 ? " (64-bit fat header)" : ""), \(slices.count) architecture\(slices.count == 1 ? "" : "s")"
        case .archive: return "Static library archive"
        }
    }
}

// MARK: - Bundles

extension BinaryFile {
    /// Maps a bundle to the binary inside it; returns any other URL unchanged.
    ///
    /// - `.app`, `.framework`, `.kext`, `.bundle`, … : the main executable (`Contents/MacOS/<name>` on macOS)
    /// - `.dSYM`: the DWARF companion in `Contents/Resources/DWARF`
    public static func resolveBundle(_ url: URL) -> URL {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return url
        }
        if url.pathExtension.lowercased() == "dsym" {
            let dwarf = url.appendingPathComponent("Contents/Resources/DWARF")
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dwarf.path))?.filter { !$0.hasPrefix(".") }.sorted()
            if let first = names?.first { return dwarf.appendingPathComponent(first) }
            return url
        }
        if let executable = Bundle(url: url)?.executableURL, FileManager.default.fileExists(atPath: executable.path) {
            return executable
        }
        // Bundles without an Info.plist: fall back to Contents/MacOS/<bundle name>.
        let name = url.deletingPathExtension().lastPathComponent
        for candidate in ["Contents/MacOS/\(name)", name] {
            let file = url.appendingPathComponent(candidate)
            if FileManager.default.fileExists(atPath: file.path) { return file }
        }
        return url
    }
}

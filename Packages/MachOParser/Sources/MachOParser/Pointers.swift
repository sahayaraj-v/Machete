import Foundation

/// A pointer stored in the image's data, decoded.
public enum StoredPointer: Sendable, Hashable {
    /// A rebase: the VM address the pointer refers to inside this image.
    case address(UInt64)
    /// A bind to a symbol in another image, by name (for example `_OBJC_CLASS_$_NSObject`).
    case bind(String)
}

/// Reads pointers and relative offsets in VM address space, decoding chained fixups when present.
///
/// In images linked with `LC_DYLD_CHAINED_FIXUPS`, pointers on disk are not plain addresses but
/// fixup-chain entries whose encoding depends on the segment's pointer format. This type knows
/// the common formats (`DYLD_CHAINED_PTR_64`, `_64_OFFSET`, `ARM64E`, `ARM64E_USERLAND(24)`).
public struct PointerResolver: Sendable {
    public let image: MachOImage
    private let formats: [Int: UInt16]
    private let imports: [ChainedFixups.Import]

    public init(image: MachOImage) {
        self.image = image
        if let fixups = try? image.chainedFixups() {
            formats = Dictionary(fixups.segments.map { ($0.segmentIndex, $0.pointerFormat) }, uniquingKeysWith: { a, _ in a })
            imports = fixups.imports
        } else {
            formats = [:]
            imports = []
        }
    }

    var pointerSize: Int { image.header.is64Bit ? 8 : 4 }

    /// Index into `image.segments` of the segment whose file data contains `offset`.
    private func segmentIndex(forFileOffset offset: Int) -> Int? {
        let o = UInt64(offset)
        return image.segments.firstIndex { $0.fileSize > 0 && o >= $0.fileOffset && o - $0.fileOffset < $0.fileSize }
    }

    private func importName(_ ordinal: UInt64) -> String? {
        guard ordinal < UInt64(imports.count) else { return nil }
        return imports[Int(ordinal)].name
    }

    /// Decodes the pointer stored at a file offset. Returns nil for a null or unreadable pointer.
    public func pointer(atFileOffset offset: Int) -> StoredPointer? {
        guard pointerSize == 8 else {
            guard let raw = try? image.reader.u32(offset), raw != 0 else { return nil }
            return .address(UInt64(raw))
        }
        guard let raw = try? image.reader.u64(offset), raw != 0 else { return nil }
        let base = image.imageBase
        let format = segmentIndex(forFileOffset: offset).flatMap { formats[$0] }
        switch format {
        case nil:
            return .address(raw)
        case 2, 6: // DYLD_CHAINED_PTR_64, DYLD_CHAINED_PTR_64_OFFSET
            if raw >> 63 == 1 { return importName(raw & 0xff_ffff).map(StoredPointer.bind) }
            let target = (raw & 0xf_ffff_ffff) | ((raw >> 36) & 0xff) << 56
            return .address(format == 6 ? base &+ target : target)
        case 1, 9, 12: // DYLD_CHAINED_PTR_ARM64E, _ARM64E_USERLAND, _ARM64E_USERLAND24
            let isAuth = raw >> 63 == 1
            if (raw >> 62) & 1 == 1 {
                return importName(raw & (format == 12 ? 0xff_ffff : 0xffff)).map(StoredPointer.bind)
            }
            if isAuth { return .address(base &+ (raw & 0xffff_ffff)) }
            let target = (raw & 0x7ff_ffff_ffff) | ((raw >> 43) & 0xff) << 56
            return .address(format == 1 ? target : base &+ target)
        default:
            return .address(raw & 0xf_ffff_ffff)
        }
    }

    /// The address a stored pointer refers to, or nil for binds and null pointers.
    public func address(atFileOffset offset: Int) -> UInt64? {
        if case let .address(a)? = pointer(atFileOffset: offset) { return a }
        return nil
    }

    /// The pointer stored at a VM address.
    public func pointer(atAddress address: UInt64) -> StoredPointer? {
        image.fileOffset(forAddress: address).flatMap { pointer(atFileOffset: $0) }
    }

    /// Follows a 32-bit relative offset stored at `address` and returns the target address.
    /// When `indirectable` is set and the low bit is 1, the target holds a pointer to the real target.
    public func relative(atAddress address: UInt64, indirectable: Bool = false) -> StoredPointer? {
        guard let o = image.fileOffset(forAddress: address), let delta = try? image.reader.i32(o), delta != 0 else { return nil }
        var target = address &+ UInt64(bitPattern: Int64(delta))
        if indirectable, target & 1 == 1 {
            target &-= 1
            return pointer(atAddress: target)
        }
        return .address(target)
    }

    public func relativeAddress(atAddress address: UInt64) -> UInt64? {
        if case let .address(a)? = relative(atAddress: address) { return a }
        return nil
    }

    /// A NUL-terminated string at a VM address (at most `limit` bytes).
    public func cString(atAddress address: UInt64, limit: Int = 4096) -> String? {
        guard let o = image.fileOffset(forAddress: address) else { return nil }
        return try? image.reader.cString(o, limit: limit)
    }

    /// A string reached through a pointer stored at `address`.
    public func cString(viaPointerAt address: UInt64) -> String? {
        guard case let .address(target)? = pointer(atAddress: address) else { return nil }
        return cString(atAddress: target)
    }

    public func u32(atAddress address: UInt64) -> UInt32? {
        image.fileOffset(forAddress: address).flatMap { try? image.reader.u32($0) }
    }
}

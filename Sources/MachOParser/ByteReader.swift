import Foundation

/// Errors raised while parsing. Parsing never traps on malformed input; it throws one of these.
public enum MachOError: Error, Sendable, Equatable, CustomStringConvertible {
    case outOfBounds(offset: Int, length: Int, available: Int)
    case unrecognizedFormat(magic: UInt32)
    case malformed(String)
    case io(String)

    public var description: String {
        switch self {
        case let .outOfBounds(offset, length, available):
            return "read of \(length) bytes at offset \(Fmt.hex(offset)) is out of bounds (size \(Fmt.hex(available)))"
        case let .unrecognizedFormat(magic):
            return "unrecognized file format (magic \(Fmt.hex(magic, width: 8)))"
        case let .malformed(message):
            return message
        case let .io(message):
            return message
        }
    }
}

/// A bounds-checked, endian-aware view over a region of a byte buffer.
///
/// Readers are cheap to copy and slice: every slice shares the same underlying storage and
/// addresses bytes relative to its own start.
public struct ByteReader: Sendable {
    public let storage: [UInt8]
    /// Offset of this view inside `storage`.
    public let base: Int
    /// Number of bytes visible through this view.
    public let count: Int
    public let isLittleEndian: Bool

    public init(_ bytes: [UInt8], littleEndian: Bool = true) {
        self.init(storage: bytes, base: 0, count: bytes.count, littleEndian: littleEndian)
    }

    init(storage: [UInt8], base: Int, count: Int, littleEndian: Bool) {
        self.storage = storage
        self.base = base
        self.count = count
        self.isLittleEndian = littleEndian
    }

    public func slice(offset: Int, count length: Int) throws -> ByteReader {
        try check(offset, length)
        return ByteReader(storage: storage, base: base + offset, count: length, littleEndian: isLittleEndian)
    }

    public func withEndianness(littleEndian: Bool) -> ByteReader {
        ByteReader(storage: storage, base: base, count: count, littleEndian: littleEndian)
    }

    public func contains(_ offset: Int, _ length: Int) -> Bool {
        offset >= 0 && length >= 0 && offset <= count && length <= count - offset
    }

    @inline(__always)
    public func check(_ offset: Int, _ length: Int) throws {
        guard contains(offset, length) else {
            throw MachOError.outOfBounds(offset: offset, length: length, available: count)
        }
    }

    // MARK: Integers

    @inline(__always)
    private func integer<T: FixedWidthInteger & UnsignedInteger>(_ offset: Int, _: T.Type, littleEndian: Bool) throws -> T {
        let size = MemoryLayout<T>.size
        try check(offset, size)
        let p = base + offset
        var value: T = 0
        if littleEndian {
            for i in stride(from: size - 1, through: 0, by: -1) { value = value << 8 | T(storage[p + i]) }
        } else {
            for i in 0..<size { value = value << 8 | T(storage[p + i]) }
        }
        return value
    }

    public func u8(_ offset: Int) throws -> UInt8 {
        try check(offset, 1)
        return storage[base + offset]
    }

    public func u16(_ offset: Int) throws -> UInt16 { try integer(offset, UInt16.self, littleEndian: isLittleEndian) }
    public func u32(_ offset: Int) throws -> UInt32 { try integer(offset, UInt32.self, littleEndian: isLittleEndian) }
    public func u64(_ offset: Int) throws -> UInt64 { try integer(offset, UInt64.self, littleEndian: isLittleEndian) }
    public func i32(_ offset: Int) throws -> Int32 { Int32(bitPattern: try u32(offset)) }

    public func u16BE(_ offset: Int) throws -> UInt16 { try integer(offset, UInt16.self, littleEndian: false) }
    public func u32BE(_ offset: Int) throws -> UInt32 { try integer(offset, UInt32.self, littleEndian: false) }
    public func u64BE(_ offset: Int) throws -> UInt64 { try integer(offset, UInt64.self, littleEndian: false) }

    // MARK: Bytes and strings

    public func bytes(_ offset: Int, _ length: Int) throws -> ArraySlice<UInt8> {
        try check(offset, length)
        return storage[(base + offset)..<(base + offset + length)]
    }

    /// All bytes visible through this reader.
    public var allBytes: ArraySlice<UInt8> { storage[base..<(base + count)] }

    /// A fixed-width, NUL-padded string such as `segname[16]`.
    public func fixedString(_ offset: Int, length: Int) throws -> String {
        let raw = try bytes(offset, length)
        let end = raw.firstIndex(of: 0) ?? raw.endIndex
        return String(decoding: raw[raw.startIndex..<end], as: UTF8.self)
    }

    /// A NUL-terminated string. Stops at the end of the view (or `limit` bytes) if no NUL is found.
    public func cString(_ offset: Int, limit: Int? = nil) throws -> String {
        try check(offset, 0)
        var end = base + count
        if let limit { end = min(end, base + offset + max(0, limit)) }
        var i = base + offset
        while i < end && storage[i] != 0 { i += 1 }
        return String(decoding: storage[(base + offset)..<i], as: UTF8.self)
    }

    // MARK: LEB128

    public func uleb128(_ offset: inout Int) throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            let byte = try u8(offset)
            offset += 1
            if shift < 64 {
                result |= UInt64(byte & 0x7f) << shift
            } else if byte & 0x7f != 0 {
                throw MachOError.malformed("ULEB128 value overflows 64 bits at offset \(Fmt.hex(offset - 1))")
            }
            shift += 7
            if byte & 0x80 == 0 { return result }
        }
    }

    public func sleb128(_ offset: inout Int) throws -> Int64 {
        var result: Int64 = 0
        var shift: Int64 = 0
        var byte: UInt8
        repeat {
            byte = try u8(offset)
            offset += 1
            if shift < 64 { result |= Int64(byte & 0x7f) << shift }
            shift += 7
        } while byte & 0x80 != 0
        if shift < 64 && byte & 0x40 != 0 { result |= -1 << shift }
        return result
    }
}

extension Int {
    /// Converts a parsed unsigned value to `Int`, saturating instead of trapping.
    init(saturating value: UInt64) {
        self = value > UInt64(Int.max) ? Int.max : Int(value)
    }
}

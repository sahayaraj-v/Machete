import Foundation

/// Small formatting helpers shared by the viewers.
public enum Fmt {
    public static func hex<T: BinaryInteger>(_ value: T, width: Int = 0) -> String {
        let digits = String(UInt64(truncatingIfNeeded: value), radix: 16)
        return "0x" + String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    public static func bytes<T: BinaryInteger>(_ count: T) -> String {
        let n = Int64(truncatingIfNeeded: count)
        let grouped = n.formatted(.number.grouping(.automatic))
        guard n >= 1024 else { return "\(grouped) bytes" }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(n) / 1024
        var unit = 0
        while value >= 1024 && unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return String(format: "%.1f %@ (%@ bytes)", value, units[unit], grouped)
    }

    public static func protection(_ p: Int32) -> String {
        (p & 1 != 0 ? "r" : "-") + (p & 2 != 0 ? "w" : "-") + (p & 4 != 0 ? "x" : "-")
    }

    /// Makes control characters in a string visible.
    public static func escaped(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20 || scalar.value == 0x7f:
                out += String(format: "\\x%02x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

/// A version packed as `xxxx.yy.zz` in 32 bits (used by dylib and build-version commands).
public struct PackedVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let raw: UInt32
    public init(_ raw: UInt32) { self.raw = raw }
    public var major: Int { Int(raw >> 16) }
    public var minor: Int { Int((raw >> 8) & 0xff) }
    public var patch: Int { Int(raw & 0xff) }
    public var description: String { "\(major).\(minor).\(patch)" }
    /// Like `description` but drops a zero patch component ("14.0" rather than "14.0.0").
    public var short: String { patch == 0 ? "\(major).\(minor)" : description }
    public static func < (a: PackedVersion, b: PackedVersion) -> Bool { a.raw < b.raw }
}

/// A source version packed as `A.B.C.D.E` in 24.10.10.10.10 bits.
public struct SourceVersion: Sendable, Hashable, CustomStringConvertible {
    public let raw: UInt64
    public init(_ raw: UInt64) { self.raw = raw }
    public var components: [UInt64] {
        [raw >> 40, (raw >> 30) & 0x3ff, (raw >> 20) & 0x3ff, (raw >> 10) & 0x3ff, raw & 0x3ff]
    }
    public var description: String {
        var parts = components
        while parts.count > 2 && parts.last == 0 { parts.removeLast() }
        return parts.map(String.init).joined(separator: ".")
    }
}

func describeFlags(_ value: UInt32, _ table: [(UInt32, String)]) -> [String] {
    var names: [String] = []
    var remaining = value
    for (bit, name) in table where bit != 0 && value & bit == bit {
        names.append(name)
        remaining &= ~bit
    }
    if remaining != 0 { names.append(Fmt.hex(remaining)) }
    return names
}

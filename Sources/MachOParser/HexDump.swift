import Foundation

public enum HexDump {
    /// One classic hex-dump line: `00001000  cf fa ed fe 0c 00 00 01  00 00 00 00 02 00 00 00  |................|`
    public static func line(_ bytes: ArraySlice<UInt8>, address: UInt64, width: Int = 16, addressDigits: Int = 8) -> String {
        let digits = String(address, radix: 16)
        var out = String(repeating: "0", count: max(0, addressDigits - digits.count)) + digits + "  "
        var ascii = ""
        for i in 0..<width {
            if i == width / 2 { out += " " }
            let index = bytes.startIndex + i
            if index < bytes.endIndex {
                let b = bytes[index]
                out += hexByte(b) + " "
                ascii.append((0x20..<0x7f).contains(b) ? Character(UnicodeScalar(b)) : ".")
            } else {
                out += "   "
                ascii.append(" ")
            }
        }
        return out + " |" + ascii + "|"
    }

    public static func lines(_ bytes: ArraySlice<UInt8>, address: UInt64, width: Int = 16) -> [String] {
        let digits = max(8, String(address &+ UInt64(bytes.count), radix: 16).count)
        return stride(from: bytes.startIndex, to: bytes.endIndex, by: width).map { start in
            let end = min(start + width, bytes.endIndex)
            return line(bytes[start..<end], address: address &+ UInt64(start - bytes.startIndex), width: width, addressDigits: digits)
        }
    }

    private static let table = Array("0123456789abcdef")
    private static func hexByte(_ b: UInt8) -> String {
        String([table[Int(b >> 4)], table[Int(b & 0xf)]])
    }
}

import Foundation

/// Subject and issuer names of an X.509 certificate embedded in a code signature.
public struct CertificateSummary: Sendable, Hashable {
    public let commonName: String?
    public let organization: String?
    public let organizationalUnit: String?
    public let issuerCommonName: String?
}

/// A minimal, bounds-checked BER/DER reader: just enough to pull certificate names out of the
/// CMS `SignedData` blob in a code signature. Handles indefinite lengths, which `codesign` uses.
enum DER {
    struct Node {
        let tag: UInt8
        /// Offset of the first content byte.
        let contentStart: Int
        /// Offset just past the content (excluding an end-of-contents marker).
        let contentEnd: Int
        /// Offset just past the whole element.
        let end: Int
        var isConstructed: Bool { tag & 0x20 != 0 }
    }

    static let maxDepth = 24

    static func node(_ r: ByteReader, at offset: Int, depth: Int = 0) throws -> Node {
        guard depth < maxDepth else { throw MachOError.malformed("DER nesting too deep") }
        let tag = try r.u8(offset)
        guard tag & 0x1f != 0x1f else { throw MachOError.malformed("DER high tag numbers are not supported") }
        var o = offset + 1
        let first = try r.u8(o)
        o += 1
        if first == 0x80 {
            // Indefinite length: children follow until an end-of-contents marker (00 00).
            guard tag & 0x20 != 0 else { throw MachOError.malformed("indefinite length on a primitive DER element") }
            var child = o
            while true {
                if try r.u8(child) == 0, try r.u8(child + 1) == 0 {
                    return Node(tag: tag, contentStart: o, contentEnd: child, end: child + 2)
                }
                child = try node(r, at: child, depth: depth + 1).end
            }
        }
        var length = Int(first)
        if first & 0x80 != 0 {
            let byteCount = Int(first & 0x7f)
            guard byteCount <= 4 else { throw MachOError.malformed("DER length is too long") }
            length = 0
            for _ in 0..<byteCount {
                length = length << 8 | Int(try r.u8(o))
                o += 1
            }
        }
        try r.check(o, length)
        return Node(tag: tag, contentStart: o, contentEnd: o + length, end: o + length)
    }

    static func children(_ r: ByteReader, of parent: Node, depth: Int = 0) throws -> [Node] {
        var result: [Node] = []
        var o = parent.contentStart
        while o < parent.contentEnd, result.count < 10_000 {
            let child = try node(r, at: o, depth: depth + 1)
            result.append(child)
            o = child.end
        }
        return result
    }

    /// Certificates in a CMS `ContentInfo { signedData }`, in the order they are stored.
    static func certificates(inCMS r: ByteReader) throws -> [CertificateSummary] {
        let contentInfo = try node(r, at: 0)
        guard let explicit = try children(r, of: contentInfo).first(where: { $0.tag == 0xa0 }),
              let signedData = try children(r, of: explicit).first,
              let certificateSet = try children(r, of: signedData).first(where: { $0.tag == 0xa0 }) else { return [] }
        return try children(r, of: certificateSet).compactMap { try? summary(r, certificate: $0) }
    }

    static func summary(_ r: ByteReader, certificate: Node) throws -> CertificateSummary? {
        guard let tbs = try children(r, of: certificate).first else { return nil }
        var fields = try children(r, of: tbs)
        if fields.first?.tag == 0xa0 { fields.removeFirst() } // [0] version
        // serialNumber, signature, issuer, validity, subject
        guard fields.count >= 5 else { return nil }
        let issuer = try names(r, fields[2])
        let subject = try names(r, fields[4])
        return CertificateSummary(commonName: subject["2.5.4.3"], organization: subject["2.5.4.10"],
                                  organizationalUnit: subject["2.5.4.11"], issuerCommonName: issuer["2.5.4.3"])
    }

    /// Attribute values of an X.501 `Name`, keyed by dotted OID (first value wins).
    static func names(_ r: ByteReader, _ name: Node) throws -> [String: String] {
        var result: [String: String] = [:]
        for rdn in try children(r, of: name) {
            for attribute in try children(r, of: rdn) {
                let parts = try children(r, of: attribute)
                guard parts.count >= 2, parts[0].tag == 0x06 else { continue }
                let oid = try objectIdentifier(r, parts[0])
                if result[oid] == nil { result[oid] = try string(r, parts[1]) }
            }
        }
        return result
    }

    static func objectIdentifier(_ r: ByteReader, _ n: Node) throws -> String {
        let bytes = try r.bytes(n.contentStart, n.contentEnd - n.contentStart)
        guard let first = bytes.first else { return "" }
        var components = [Int(first) / 40, Int(first) % 40]
        var value = 0
        for byte in bytes.dropFirst() {
            value = (value << 7) | Int(byte & 0x7f)
            if byte & 0x80 == 0 {
                components.append(value)
                value = 0
            }
            if value > Int(UInt32.max) { break }
        }
        return components.map(String.init).joined(separator: ".")
    }

    static func string(_ r: ByteReader, _ n: Node) throws -> String {
        let data = try r.data(n.contentStart, n.contentEnd - n.contentStart)
        switch n.tag {
        case 0x1e: return String(data: data, encoding: .utf16BigEndian) ?? ""
        case 0x1c: return String(data: data, encoding: .utf32BigEndian) ?? ""
        default: return String(decoding: data, as: UTF8.self)
        }
    }
}

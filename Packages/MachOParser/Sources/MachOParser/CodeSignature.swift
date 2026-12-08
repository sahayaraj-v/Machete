import CryptoKit
import Foundation

/// The embedded code signature (a big-endian SuperBlob referenced by LC_CODE_SIGNATURE).
public struct CodeSignature: Sendable {
    public struct BlobIndex: Sendable, Identifiable {
        public let slot: UInt32
        public let offset: UInt32
        public let magic: UInt32
        public let length: UInt32
        public var id: UInt32 { slot }

        public var slotName: String {
            switch slot {
            case 0: return "CodeDirectory"
            case 1: return "Info.plist"
            case 2: return "Requirements"
            case 3: return "Resources"
            case 4: return "Application"
            case 5: return "Entitlements"
            case 7: return "DER Entitlements"
            case 8: return "Launch Constraints (self)"
            case 9: return "Launch Constraints (parent)"
            case 10: return "Launch Constraints (responsible)"
            case 11: return "Library Constraints"
            case 0x1000...0x1004: return "Alternate CodeDirectory \(slot - 0x1000)"
            case 0x10000: return "CMS Signature"
            default: return "slot \(Fmt.hex(slot))"
            }
        }
    }

    public let length: UInt32
    public let blobs: [BlobIndex]
    public let codeDirectories: [CodeDirectory]
    public let entitlements: String?
    public let derEntitlementsSize: Int?
    public let requirementsSize: Int?
    /// Size of the CMS (certificate) signature; zero or nil for ad-hoc signatures.
    public let cmsSignatureSize: Int?
    /// Certificates in the CMS signature, in stored order (normally leaf first).
    public let certificates: [CertificateSummary]

    public var isAdHoc: Bool { codeDirectories.first.map { $0.flags & 0x2 != 0 } ?? false }

    /// The leaf certificate: the one that did not issue any other certificate in the chain.
    public var leafCertificate: CertificateSummary? {
        let issuers = Set(certificates.compactMap(\.issuerCommonName))
        return certificates.first { $0.commonName.map { !issuers.contains($0) } ?? false } ?? certificates.first
    }

    /// The signing identity, such as "Apple Development: Jane Appleseed (ABCDE12345)",
    /// "Software Signing", or "Ad Hoc" when there is no certificate.
    public var signingIdentity: String {
        if let name = leafCertificate?.commonName { return name }
        return isAdHoc || certificates.isEmpty ? "Ad Hoc" : "Unknown"
    }

    /// The team identifier from the code directory, or the leaf certificate's organizational unit.
    public var teamID: String? {
        codeDirectories.lazy.compactMap(\.teamID).first ?? leafCertificate?.organizationalUnit
    }

    /// The primary code directory's CDHash.
    public var cdHash: String? {
        (codeDirectories.first { $0.slot == 0 } ?? codeDirectories.first)?.cdHash
    }

    static func parse(_ image: ByteReader, offset: Int, size: Int) throws -> CodeSignature {
        let r = try image.slice(offset: offset, count: size)
        let magic = try r.u32BE(0)
        guard magic == 0xfade_0cc0 else {
            throw MachOError.malformed("code signature has unexpected magic \(Fmt.hex(magic, width: 8))")
        }
        let length = try r.u32BE(4)
        let count = Int(try r.u32BE(8))
        try r.check(12, count * 8)

        var blobs: [BlobIndex] = []
        var directories: [CodeDirectory] = []
        var entitlements: String?
        var derSize: Int?
        var requirementsSize: Int?
        var cmsSize: Int?
        var certificates: [CertificateSummary] = []

        for i in 0..<count {
            let slot = try r.u32BE(12 + i * 8)
            let blobOffset = Int(try r.u32BE(16 + i * 8))
            guard r.contains(blobOffset, 8) else { continue }
            let blobMagic = try r.u32BE(blobOffset)
            let blobLength = Int(try r.u32BE(blobOffset + 4))
            blobs.append(BlobIndex(slot: slot, offset: UInt32(blobOffset), magic: blobMagic, length: UInt32(blobLength)))
            guard blobLength >= 8, r.contains(blobOffset, blobLength) else { continue }
            let blob = try r.slice(offset: blobOffset, count: blobLength)
            switch blobMagic {
            case 0xfade_0c02: directories.append(try CodeDirectory.parse(blob, slot: slot))
            case 0xfade_7171: entitlements = String(decoding: try blob.bytes(8, blobLength - 8), as: UTF8.self)
            case 0xfade_7172: derSize = blobLength - 8
            case 0xfade_0c01: requirementsSize = blobLength - 8
            case 0xfade_0b01:
                cmsSize = blobLength - 8
                if blobLength > 8, let cms = try? blob.slice(offset: 8, count: blobLength - 8).withEndianness(littleEndian: false) {
                    certificates = (try? DER.certificates(inCMS: cms)) ?? []
                }
            default: break
            }
        }
        return CodeSignature(length: length, blobs: blobs, codeDirectories: directories, entitlements: entitlements,
                             derEntitlementsSize: derSize, requirementsSize: requirementsSize, cmsSignatureSize: cmsSize,
                             certificates: certificates)
    }
}

public struct CodeDirectory: Sendable, Identifiable {
    public let slot: UInt32
    public let version: UInt32
    public let flags: UInt32
    public let identifier: String
    public let teamID: String?
    public let hashType: UInt8
    public let hashSize: UInt8
    public let platform: UInt8
    public let pageSize: Int
    public let specialSlotCount: UInt32
    public let codeSlotCount: UInt32
    public let codeLimit: UInt64
    public let execSegmentBase: UInt64?
    public let execSegmentLimit: UInt64?
    public let execSegmentFlags: UInt64?
    /// The CDHash: the first 20 bytes of the directory's hash, hex encoded.
    public let cdHash: String?

    public var id: UInt32 { slot }

    public var hashTypeName: String {
        switch hashType {
        case 1: return "SHA-1"
        case 2: return "SHA-256"
        case 3: return "SHA-256 (truncated)"
        case 4: return "SHA-384"
        default: return "hash type \(hashType)"
        }
    }

    public var flagNames: [String] {
        describeFlags(flags, [
            (0x1, "host"), (0x2, "adhoc"), (0x4, "force-hard"), (0x8, "force-kill"),
            (0x10, "force-expiration"), (0x20, "restrict"), (0x40, "enforcement"),
            (0x80, "library-validation"), (0x10000, "runtime"), (0x20000, "linker-signed"),
        ])
    }

    public var execSegmentFlagNames: [String] {
        describeFlags(UInt32(truncatingIfNeeded: execSegmentFlags ?? 0), [
            (0x1, "main-binary"), (0x10, "allow-unsigned"), (0x20, "debugger"), (0x40, "jit"),
            (0x80, "skip-library-validation"), (0x100, "can-load-cdhash"), (0x200, "can-exec-cdhash"),
        ])
    }

    public var fields: [Field] {
        var f = [
            Field("identifier", identifier),
            Field("team ID", teamID ?? "—"),
            Field("version", Fmt.hex(version)),
            Field("flags", flags == 0 ? "none" : flagNames.joined(separator: ", ")),
            Field("hash type", "\(hashTypeName), \(hashSize) bytes"),
            Field("CDHash", cdHash ?? "—"),
            Field("page size", pageSize == 0 ? "infinite" : "\(pageSize)"),
            Field("code slots", "\(codeSlotCount)"),
            Field("special slots", "\(specialSlotCount)"),
            Field("code limit", Fmt.hex(codeLimit)),
        ]
        if platform != 0 { f.append(Field("platform", "\(platform)")) }
        if let base = execSegmentBase, let limit = execSegmentLimit {
            f.append(Field("exec segment", "\(Fmt.hex(base)) + \(Fmt.hex(limit))"))
            f.append(Field("exec segment flags", execSegmentFlagNames.joined(separator: ", ").ifEmpty("none")))
        }
        return f
    }

    static func parse(_ r: ByteReader, slot: UInt32) throws -> CodeDirectory {
        let version = try r.u32BE(8)
        let identOffset = Int(try r.u32BE(20))
        var teamID: String?
        if version >= 0x20200, r.contains(48, 4) {
            let teamOffset = Int(try r.u32BE(48))
            if teamOffset != 0 { teamID = try r.cString(teamOffset) }
        }
        var codeLimit = UInt64(try r.u32BE(32))
        if version >= 0x20300, r.contains(56, 8) {
            let limit64 = try r.u64BE(56)
            if limit64 != 0 { codeLimit = limit64 }
        }
        var execBase, execLimit, execFlags: UInt64?
        if version >= 0x20400, r.contains(64, 24) {
            execBase = try r.u64BE(64); execLimit = try r.u64BE(72); execFlags = try r.u64BE(80)
        }
        let hashType = try r.u8(37)
        let pageShift = try r.u8(39)

        let blob = r.allData
        let digest: [UInt8]? = switch hashType {
        case 1: Array(Insecure.SHA1.hash(data: blob))
        case 2, 3: Array(SHA256.hash(data: blob))
        case 4: Array(SHA384.hash(data: blob))
        default: nil
        }

        return CodeDirectory(
            slot: slot, version: version, flags: try r.u32BE(12), identifier: try r.cString(identOffset),
            teamID: teamID, hashType: hashType, hashSize: try r.u8(36), platform: try r.u8(38),
            pageSize: pageShift == 0 || pageShift > 30 ? 0 : 1 << Int(pageShift),
            specialSlotCount: try r.u32BE(24), codeSlotCount: try r.u32BE(28), codeLimit: codeLimit,
            execSegmentBase: execBase, execSegmentLimit: execLimit, execSegmentFlags: execFlags,
            cdHash: digest.map { $0.prefix(20).map { String(format: "%02x", $0) }.joined() })
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

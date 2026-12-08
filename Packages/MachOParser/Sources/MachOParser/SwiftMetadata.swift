import Foundation

/// A nominal type or protocol described in the Swift reflection sections.
public struct SwiftType: Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case `class`, `struct`, `enum`, `protocol`, other
    }

    public let index: Int
    public let kind: Kind
    /// Unqualified name, such as `ViewModel`.
    public let name: String
    /// Fully qualified name, such as `MyApp.ContentView.ViewModel`.
    public let qualifiedName: String
    /// VM address of the context descriptor.
    public let address: UInt64
    public let fileOffset: Int
    /// Stored properties (structs and classes) or cases (enums), when reflection metadata is present.
    public let fields: [String]
    public var id: Int { index }
}

/// Swift types and protocols from the `__swift5_types` and `__swift5_protos` sections.
public struct SwiftMetadata: Sendable {
    public let types: [SwiftType]
    public let protocols: [SwiftType]
    public var isEmpty: Bool { types.isEmpty && protocols.isEmpty }
}

extension MachOImage {
    public var hasSwiftMetadata: Bool {
        sections.contains { ($0.name == "__swift5_types" || $0.name == "__swift5_protos") && $0.size > 0 }
    }

    /// Decodes Swift type and protocol context descriptors. Damaged entries are skipped.
    public func swiftMetadata() -> SwiftMetadata {
        let parser = SwiftParser(resolver: PointerResolver(image: self))
        return SwiftMetadata(types: parser.descriptors(in: "__swift5_types", indirectable: true),
                             protocols: parser.descriptors(in: "__swift5_protos", indirectable: true))
    }
}

private struct SwiftParser {
    let resolver: PointerResolver
    var image: MachOImage { resolver.image }

    enum ContextKind: UInt32 {
        case module = 0, `extension` = 1, anonymous = 2, `protocol` = 3, opaqueType = 4
        case `class` = 16, `struct` = 17, `enum` = 18
    }

    func descriptors(in sectionName: String, indirectable: Bool) -> [SwiftType] {
        var result: [SwiftType] = []
        for section in image.sections where section.name == sectionName && section.segmentName == "__TEXT" {
            let count = min(Int(saturating: section.size) / 4, 1 << 20)
            for i in 0..<count {
                let entry = section.address &+ UInt64(i * 4)
                guard case let .address(descriptor)? = resolver.relative(atAddress: entry, indirectable: indirectable),
                      let type = describe(descriptor, index: result.count) else { continue }
                result.append(type)
            }
        }
        return result
    }

    func kind(of descriptor: UInt64) -> ContextKind? {
        resolver.u32(atAddress: descriptor).flatMap { ContextKind(rawValue: $0 & 0x1f) }
    }

    func describe(_ descriptor: UInt64, index: Int) -> SwiftType? {
        guard let fileOffset = image.fileOffset(forAddress: descriptor), let contextKind = kind(of: descriptor),
              let name = resolver.relativeAddress(atAddress: descriptor &+ 8).flatMap({ resolver.cString(atAddress: $0, limit: 1024) }),
              !name.isEmpty else { return nil }
        let kind: SwiftType.Kind = switch contextKind {
        case .class: .class
        case .struct: .struct
        case .enum: .enum
        case .protocol: .protocol
        default: .other
        }
        return SwiftType(index: index, kind: kind, name: name, qualifiedName: qualifiedName(descriptor, name: name),
                         address: descriptor, fileOffset: fileOffset,
                         fields: kind == .protocol || kind == .other ? [] : fieldNames(descriptor))
    }

    /// Walks the parent chain (module, enclosing types) to build `Module.Outer.Name`.
    func qualifiedName(_ descriptor: UInt64, name: String) -> String {
        var parts = [name]
        var current = descriptor
        for _ in 0..<16 {
            guard case let .address(parent)? = resolver.relative(atAddress: current &+ 4, indirectable: true),
                  let parentKind = kind(of: parent) else { break }
            switch parentKind {
            case .module, .class, .struct, .enum, .protocol:
                if let n = resolver.relativeAddress(atAddress: parent &+ 8).flatMap({ resolver.cString(atAddress: $0, limit: 1024) }) {
                    parts.append(n)
                }
            case .extension, .anonymous, .opaqueType:
                break
            }
            if parentKind == .module { break }
            current = parent
        }
        return parts.reversed().joined(separator: ".")
    }

    /// Field names from the type's field descriptor (`__swift5_fieldmd`).
    func fieldNames(_ descriptor: UInt64) -> [String] {
        guard let fields = resolver.relativeAddress(atAddress: descriptor &+ 16),
              let recordSize = resolver.u32(atAddress: fields &+ 8).map({ UInt64($0 >> 16) }),
              let count = resolver.u32(atAddress: fields &+ 12), recordSize >= 12 else { return [] }
        return (0..<min(Int(count), 4096)).compactMap { i in
            let record = fields &+ 16 &+ UInt64(i) &* recordSize
            return resolver.relativeAddress(atAddress: record &+ 8).flatMap { resolver.cString(atAddress: $0, limit: 1024) }
        }
    }
}

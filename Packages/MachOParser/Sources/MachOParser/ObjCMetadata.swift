import Foundation

public struct ObjCMethod: Sendable, Hashable {
    public let name: String
    public let types: String
    public let isClassMethod: Bool
    /// Implementation address, when the method has one in this image.
    public let implementation: UInt64?

    /// `-[Class name]` / `+[Class name]` style display name.
    public func displayName(in owner: String) -> String {
        "\(isClassMethod ? "+" : "-")[\(owner) \(name)]"
    }
}

public struct ObjCIvar: Sendable, Hashable {
    public let name: String
    public let type: String
    public let size: UInt32
}

public struct ObjCProperty: Sendable, Hashable {
    public let name: String
    public let attributes: String
}

public struct ObjCClass: Sendable, Identifiable {
    public let index: Int
    public let name: String
    public let superclassName: String?
    /// VM address of the `class_t` structure.
    public let address: UInt64
    public let fileOffset: Int
    public let instanceSize: UInt32
    /// True for classes the Swift compiler emitted (the `FAST_IS_SWIFT` bits are set).
    public let isSwift: Bool
    public let protocols: [String]
    public let methods: [ObjCMethod]
    public let ivars: [ObjCIvar]
    public let properties: [ObjCProperty]
    public var id: Int { index }
}

public struct ObjCProtocol: Sendable, Identifiable {
    public let index: Int
    public let name: String
    public let address: UInt64
    public let fileOffset: Int
    public let protocols: [String]
    public let methods: [ObjCMethod]
    public let optionalMethods: [ObjCMethod]
    public var id: Int { index }
}

public struct ObjCCategory: Sendable, Identifiable {
    public let index: Int
    public let name: String
    public let className: String
    public let address: UInt64
    public let fileOffset: Int
    public let protocols: [String]
    public let methods: [ObjCMethod]
    public var id: Int { index }
}

/// Objective-C runtime metadata from the `__objc_classlist`, `__objc_protolist` and `__objc_catlist`
/// sections (64-bit images only).
public struct ObjCMetadata: Sendable {
    public let classes: [ObjCClass]
    public let protocols: [ObjCProtocol]
    public let categories: [ObjCCategory]
    public var isEmpty: Bool { classes.isEmpty && protocols.isEmpty && categories.isEmpty }
}

extension MachOImage {
    /// Whether the image has Objective-C class, protocol or category lists.
    public var hasObjCMetadata: Bool {
        sections.contains { ["__objc_classlist", "__objc_protolist", "__objc_catlist"].contains($0.name) && $0.size > 0 }
    }

    /// Decodes Objective-C classes, protocols and categories. Damaged entries are skipped.
    public func objcMetadata() -> ObjCMetadata {
        guard header.is64Bit else { return ObjCMetadata(classes: [], protocols: [], categories: []) }
        let parser = ObjCParser(resolver: PointerResolver(image: self))
        return ObjCMetadata(classes: parser.classes(), protocols: parser.protocols(), categories: parser.categories())
    }
}

private struct ObjCParser {
    let resolver: PointerResolver
    var image: MachOImage { resolver.image }

    /// Upper bound for counts read from the file, so a corrupt count cannot make us loop for ages.
    static let maxEntries = 65_536

    /// Addresses stored in a pointer-list section such as `__objc_classlist`.
    func listEntries(_ sectionName: String) -> [UInt64] {
        var result: [UInt64] = []
        for section in image.sections where section.name == sectionName && !section.isZeroFill {
            let count = min(Int(saturating: section.size) / 8, Self.maxEntries)
            for i in 0..<count {
                if let a = resolver.address(atFileOffset: Int(section.offset) + i * 8) { result.append(a) }
            }
        }
        return result
    }

    func className(atPointer address: UInt64) -> String? {
        switch resolver.pointer(atAddress: address) {
        case let .bind(symbol)?:
            for prefix in ["_OBJC_CLASS_$_", "_OBJC_METACLASS_$_"] where symbol.hasPrefix(prefix) {
                return String(symbol.dropFirst(prefix.count))
            }
            return symbol
        case let .address(cls)?:
            return classRO(cls).flatMap { resolver.cString(viaPointerAt: $0 &+ 24) }
        case nil:
            return nil
        }
    }

    /// The `class_ro_t` address of a class (`class_t.data` with the flag bits masked off).
    func classRO(_ cls: UInt64) -> UInt64? {
        resolver.address(atFileOffset: image.fileOffset(forAddress: cls &+ 32) ?? -1).map { $0 & ~7 }
    }

    func classes() -> [ObjCClass] {
        var result: [ObjCClass] = []
        for cls in listEntries("__objc_classlist") {
            guard let fileOffset = image.fileOffset(forAddress: cls),
                  let dataOffset = image.fileOffset(forAddress: cls &+ 32),
                  let rawData = try? image.reader.u64(dataOffset),
                  let ro = classRO(cls),
                  let name = resolver.cString(viaPointerAt: ro &+ 24), !name.isEmpty else { continue }
            var methods = methodList(at: ro &+ 32, isClassMethod: false)
            if case let .address(meta)? = resolver.pointer(atAddress: cls), let metaRO = classRO(meta) {
                methods = methodList(at: metaRO &+ 32, isClassMethod: true) + methods
            }
            result.append(ObjCClass(
                index: result.count, name: name, superclassName: className(atPointer: cls &+ 8),
                address: cls, fileOffset: fileOffset, instanceSize: resolver.u32(atAddress: ro &+ 8) ?? 0,
                isSwift: rawData & 0x3 != 0, protocols: protocolNames(at: ro &+ 40), methods: methods,
                ivars: ivars(at: ro &+ 48), properties: properties(at: ro &+ 64)))
        }
        return result
    }

    func protocols() -> [ObjCProtocol] {
        var result: [ObjCProtocol] = []
        for proto in listEntries("__objc_protolist") {
            guard let fileOffset = image.fileOffset(forAddress: proto),
                  let name = resolver.cString(viaPointerAt: proto &+ 8), !name.isEmpty else { continue }
            let required = methodList(at: proto &+ 24, isClassMethod: false) + methodList(at: proto &+ 32, isClassMethod: true)
            let optional = methodList(at: proto &+ 40, isClassMethod: false) + methodList(at: proto &+ 48, isClassMethod: true)
            result.append(ObjCProtocol(index: result.count, name: name, address: proto, fileOffset: fileOffset,
                                       protocols: protocolNames(at: proto &+ 16), methods: required, optionalMethods: optional))
        }
        return result
    }

    func categories() -> [ObjCCategory] {
        var result: [ObjCCategory] = []
        for cat in listEntries("__objc_catlist") {
            guard let fileOffset = image.fileOffset(forAddress: cat),
                  let name = resolver.cString(viaPointerAt: cat) else { continue }
            let methods = methodList(at: cat &+ 24, isClassMethod: true) + methodList(at: cat &+ 16, isClassMethod: false)
            result.append(ObjCCategory(index: result.count, name: name, className: className(atPointer: cat &+ 8) ?? "?",
                                       address: cat, fileOffset: fileOffset, protocols: protocolNames(at: cat &+ 32),
                                       methods: methods))
        }
        return result
    }

    /// Reads a `method_list_t` through the pointer stored at `address`.
    func methodList(at address: UInt64, isClassMethod: Bool) -> [ObjCMethod] {
        guard case let .address(list)? = resolver.pointer(atAddress: address),
              let header = resolver.u32(atAddress: list), let rawCount = resolver.u32(atAddress: list &+ 4) else { return [] }
        let isRelative = header & 0x8000_0000 != 0
        let usesSelectorOffsets = header & 0x4000_0000 != 0
        let entrySize = UInt64(header & 0xfffc)
        guard !usesSelectorOffsets, entrySize >= (isRelative ? 12 : 24) else { return [] }
        var methods: [ObjCMethod] = []
        for i in 0..<min(Int(rawCount), Self.maxEntries) {
            let entry = list &+ 8 &+ UInt64(i) &* entrySize
            let name, types: String?
            let imp: UInt64?
            if isRelative {
                // name -> selector reference (a pointer to the selector string); types and imp are direct.
                name = resolver.relativeAddress(atAddress: entry).flatMap { resolver.cString(viaPointerAt: $0) }
                types = resolver.relativeAddress(atAddress: entry &+ 4).flatMap { resolver.cString(atAddress: $0) }
                imp = resolver.relativeAddress(atAddress: entry &+ 8)
            } else {
                name = resolver.cString(viaPointerAt: entry)
                types = resolver.cString(viaPointerAt: entry &+ 8)
                if case let .address(a)? = resolver.pointer(atAddress: entry &+ 16) { imp = a } else { imp = nil }
            }
            guard let name else {
                if image.fileOffset(forAddress: entry) == nil { break } else { continue }
            }
            methods.append(ObjCMethod(name: name, types: types ?? "", isClassMethod: isClassMethod, implementation: imp))
        }
        return methods
    }

    /// Names in a `protocol_list_t` reached through the pointer at `address`.
    func protocolNames(at address: UInt64) -> [String] {
        guard case let .address(list)? = resolver.pointer(atAddress: address),
              let offset = image.fileOffset(forAddress: list), let count = try? image.reader.u64(offset) else { return [] }
        return (0..<min(Int(saturating: count), Self.maxEntries)).compactMap { i in
            guard case let .address(proto)? = resolver.pointer(atAddress: list &+ 8 &+ UInt64(i) * 8) else { return nil }
            return resolver.cString(viaPointerAt: proto &+ 8)
        }
    }

    func ivars(at address: UInt64) -> [ObjCIvar] {
        guard case let .address(list)? = resolver.pointer(atAddress: address),
              let entrySize = resolver.u32(atAddress: list), let count = resolver.u32(atAddress: list &+ 4),
              entrySize >= 32 else { return [] }
        return (0..<min(Int(count), Self.maxEntries)).compactMap { i in
            let entry = list &+ 8 &+ UInt64(i) &* UInt64(entrySize)
            guard let name = resolver.cString(viaPointerAt: entry &+ 8) else { return nil }
            return ObjCIvar(name: name, type: resolver.cString(viaPointerAt: entry &+ 16) ?? "",
                            size: resolver.u32(atAddress: entry &+ 28) ?? 0)
        }
    }

    func properties(at address: UInt64) -> [ObjCProperty] {
        guard case let .address(list)? = resolver.pointer(atAddress: address),
              let entrySize = resolver.u32(atAddress: list), let count = resolver.u32(atAddress: list &+ 4),
              entrySize >= 16 else { return [] }
        return (0..<min(Int(count), Self.maxEntries)).compactMap { i in
            let entry = list &+ 8 &+ UInt64(i) &* UInt64(entrySize)
            guard let name = resolver.cString(viaPointerAt: entry) else { return nil }
            return ObjCProperty(name: name, attributes: resolver.cString(viaPointerAt: entry &+ 8) ?? "")
        }
    }
}

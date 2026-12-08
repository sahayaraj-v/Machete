import Foundation
import MachOParser

/// The expensive tables for one image (symbols with demangled names, strings, exports,
/// Objective-C and Swift metadata, code signature), computed once in the background.
struct Analysis: Sendable {
    let symbols: [Row]
    let definedSymbolIDs: [Int]
    let undefinedSymbolIDs: [Int]
    let exports: [Row]
    let exportList: [ExportedSymbol]
    let exportsError: String?
    let strings: [Row]
    let stringValues: [StringEntry]
    let signature: CodeSignature?
    let signatureError: String?
    let objc: ObjCMetadata
    let swift: SwiftMetadata

    /// Runs on a background task. Checks for cancellation between stages.
    static func compute(for image: MachOImage) async throws -> Analysis {
        let symbols = symbolRows(image)
        try Task.checkCancellation()

        var exportList: [ExportedSymbol] = []
        var exportsError: String?
        do { exportList = try image.exports() } catch { exportsError = FriendlyError(error).message }
        let base = image.imageBase
        let exports = exportList.enumerated().map { i, e -> Row in
            let isAbsolute = e.flags & 0x3 == 2
            let address = e.isReexport ? nil : (isAbsolute ? e.offset : base &+ e.offset)
            var detail = ""
            if e.isReexport {
                detail = "Re-exported from " + image.libraryName(forOrdinal: e.reexportOrdinal ?? 0)
                if let original = e.reexportName { detail += " as \(original)" }
            }
            return Row(id: i, name: e.name, demangled: demangled(e.name), address: address,
                       offset: address.flatMap { isAbsolute ? nil : image.fileOffset(forAddress: $0) },
                       type: ([e.kindName.capitalizedSentence] + e.attributeNames).joined(separator: ", "),
                       detail: detail, ref: .export(i))
        }
        try Task.checkCancellation()

        let stringValues = image.cStrings()
        let strings = stringValues.map { s in
            let length = s.value.utf8.count
            return Row(id: s.id, name: Fmt.escaped(s.value), address: s.address, offset: s.fileOffset,
                       size: UInt64(length + 1), type: "C String", detail: s.section,
                       range: s.fileOffset..<(s.fileOffset + length + 1), ref: .string(s.id))
        }
        try Task.checkCancellation()

        var signature: CodeSignature?
        var signatureError: String?
        do { signature = try image.codeSignature() } catch { signatureError = FriendlyError(error).message }

        let objc = image.objcMetadata()
        try Task.checkCancellation()
        let swift = image.swiftMetadata()

        return Analysis(
            symbols: symbols,
            definedSymbolIDs: symbols.indices.filter { image.symbols[$0].isDefined && !image.symbols[$0].isDebug },
            undefinedSymbolIDs: symbols.indices.filter { image.symbols[$0].kind == .undefined },
            exports: exports, exportList: exportList, exportsError: exportsError,
            strings: strings, stringValues: stringValues,
            signature: signature, signatureError: signatureError, objc: objc, swift: swift)
    }

    static func demangled(_ name: String) -> String? {
        guard Demangler.isMangled(name) else { return nil }
        let result = Demangler.demangle(name)
        return result == name ? nil : result
    }

    static func symbolRows(_ image: MachOImage) -> [Row] {
        let symbols = image.symbols
        // nlist has no size; estimate it as the distance to the next symbol in the same section.
        var sizes = [UInt64?](repeating: nil, count: symbols.count)
        let defined = symbols.indices
            .filter { symbols[$0].kind == .section && !symbols[$0].isDebug }
            .sorted { (symbols[$0].sectionOrdinal, symbols[$0].value) < (symbols[$1].sectionOrdinal, symbols[$1].value) }
        // Walk backwards so each symbol finds the next higher address in O(1).
        var currentSection: UInt8?
        var boundary: UInt64? // smallest address greater than the current symbol's, within the section
        var laterValue: UInt64?
        for i in defined.reversed() {
            let s = symbols[i]
            if s.sectionOrdinal != currentSection {
                currentSection = s.sectionOrdinal
                boundary = nil
                laterValue = nil
            }
            if let later = laterValue, later > s.value { boundary = later }
            laterValue = s.value
            guard let section = image.section(ordinal: Int(s.sectionOrdinal)) else { continue }
            let end = boundary ?? (section.address &+ section.size)
            if end >= s.value { sizes[i] = end - s.value }
        }

        return symbols.map { s in
            let isAddress = s.kind == .section
            let offset = isAddress ? image.fileOffset(forAddress: s.value) : nil
            let size = sizes[s.index]
            let range: Range<Int>? = offset.map { o in o..<(o + Int(min(size ?? 0, UInt64(Int32.max)))) }
            return Row(id: s.index, name: s.name, demangled: demangled(s.name),
                       address: isAddress || s.kind == .absolute ? s.value : nil, offset: offset, size: size,
                       type: typeName(s, image), detail: image.location(of: s), range: range, ref: .symbol(s.index))
        }
    }

    static func typeName(_ s: Symbol, _ image: MachOImage) -> String {
        if let stab = s.stabName { return "Debug (\(stab))" }
        let kind: String = switch s.kind {
        case .undefined: "Undefined"
        case .common: "Common"
        case .absolute: "Absolute"
        case .section: "Defined"
        case .indirect: "Indirect"
        case .prebound: "Prebound"
        default: "Unknown"
        }
        let scope = s.isPrivateExternal ? "private external" : (s.isExternal ? "external" : "local")
        return "\(kind), \(scope)"
    }
}

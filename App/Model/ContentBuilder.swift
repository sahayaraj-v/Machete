import Foundation
import MachOParser

/// Turns sidebar nodes and table rows into what the content and inspector columns show.
/// Pure functions of the parsed data, so they can run anywhere.
struct ContentBuilder {
    let file: BinaryFile
    let targets: [Target]
    let analyses: [Int: Analysis]

    func target(_ id: Int) -> Target? { targets.indices.contains(id) ? targets[id] : nil }

    // MARK: - Content column

    func content(for node: SidebarNode) -> NodeContent {
        if node.kind.needsAnalysis, let t = node.kind.targetID, analyses[t] == nil {
            return .loading("Reading \(target(t)?.label ?? "binary")…")
        }
        switch node.kind {
        case .file:
            if targets.count == 1 && file.slices.count == 1, let target = targets.first {
                return .table(.fields("overview"), fieldRows(overview(target).flatMap(\.fields), range: nil))
            }
            return .table(TableSpec(id: "slices", nameTitle: "Architecture", detailTitle: "Details", typeTitle: "File Type"),
                          sliceRows())

        case let .target(t):
            guard let target = target(t) else { return missing }
            return .table(.fields("overview"), fieldRows(overview(target).flatMap(\.fields), range: nil))

        case let .failedSlice(_, message):
            return .message(title: "This Architecture Can't Be Read", systemImage: "exclamationmark.triangle", description: message)

        case let .header(t):
            guard let image = target(t)?.image else { return missing }
            return .table(.fields("fields"), fieldRows(image.header.fields, range: 0..<image.header.size))

        case let .loadCommands(t):
            guard let image = target(t)?.image else { return missing }
            let rows = image.loadCommands.map { c in
                Row(id: c.index, name: c.name, offset: c.offset, size: UInt64(c.size), type: Fmt.hex(c.command),
                    detail: c.summary, range: c.offset..<(c.offset + Int(c.size)), ref: .loadCommand(c.index))
            }
            return .table(TableSpec(id: "loadCommands", nameTitle: "Command", detailTitle: "Summary", typeTitle: "Code",
                                    columns: [.name, .offset, .size, .type, .detail]), rows)

        case let .loadCommand(t, index):
            guard let image = target(t)?.image, let command = image.loadCommands.first(where: { $0.index == index }) else { return missing }
            if command.segment?.name == "__LINKEDIT", !image.linkeditRegions().isEmpty {
                return .table(TableSpec(id: "linkedit", nameTitle: "Region", detailTitle: "Details", typeTitle: "Source",
                                        columns: [.name, .offset, .size, .type, .detail]), linkeditRows(image))
            }
            if let segment = command.segment, !segment.sections.isEmpty {
                return .table(sectionSpec, segment.sections.map { sectionRow($0, image) })
            }
            if let dylib = command.dylib {
                return .table(.fields("fields"), fieldRows(dylibFields(dylib), range: commandRange(command)))
            }
            return .table(.fields("fields"), fieldRows(Array(command.fields.dropFirst(3)), range: commandRange(command)))

        case let .section(t, ordinal):
            guard let image = target(t)?.image, let section = image.section(ordinal: ordinal) else { return missing }
            return .table(.fields("fields"), fieldRows(sectionFields(section), range: sectionRange(section)))

        case let .libraries(t):
            guard let image = target(t)?.image else { return missing }
            let rows = image.linkedLibraries.enumerated().map { i, lib in
                Row(id: i, name: lib.path, type: lib.kind.capitalizedSentence,
                    detail: "\(lib.currentVersion) (compatible with \(lib.compatibilityVersion))",
                    range: image.loadCommands.first { $0.index == lib.commandIndex }.flatMap(commandRange), ref: .dylib(lib.commandIndex))
            }
            return .table(TableSpec(id: "libraries", nameTitle: "Library", detailTitle: "Version", typeTitle: "Kind",
                                    columns: [.name, .type, .detail]), rows)

        case let .symbols(t, scope):
            guard let analysis = analyses[t] else { return missing }
            let spec = TableSpec(id: "symbols", detailTitle: "Section or Library")
            switch scope {
            case .all: return .table(spec, analysis.symbols)
            case .defined: return .table(spec, analysis.definedSymbolIDs.map { analysis.symbols[$0] })
            case .undefined: return .table(spec, analysis.undefinedSymbolIDs.map { analysis.symbols[$0] })
            case .exported:
                if let error = analysis.exportsError {
                    return .message(title: "Exports Can't Be Read", systemImage: "exclamationmark.triangle", description: error)
                }
                return .table(TableSpec(id: "exports", columns: [.name, .address, .offset, .type, .detail]), analysis.exports)
            }

        case let .strings(t):
            guard let analysis = analyses[t] else { return missing }
            return .table(TableSpec(id: "strings", nameTitle: "String", detailTitle: "Section", columns: [.name, .address, .offset, .size, .detail]),
                          analysis.strings)

        case let .codeSignature(t):
            guard let analysis = analyses[t] else { return missing }
            if let error = analysis.signatureError {
                return .message(title: "The Code Signature Is Damaged", systemImage: "exclamationmark.triangle", description: error)
            }
            guard let signature = analysis.signature else {
                return .message(title: "Not Signed", systemImage: "signature", description: "This binary doesn't have a code signature.")
            }
            let range = target(t).flatMap { signatureRange($0.image) }
            return .table(.fields("fields"), fieldRows(signatureSummary(signature).flatMap(\.fields), range: range))

        case let .entitlements(t):
            guard let analysis = analyses[t] else { return missing }
            let entitlements = Self.entitlements(analysis.signature)
            guard !entitlements.isEmpty else {
                return .message(title: "No Entitlements", systemImage: "checkmark.seal", description: "This binary doesn't claim any entitlements.")
            }
            let rows = entitlements.enumerated().map { i, e in
                Row(id: i, name: e.key, type: e.type, detail: e.value, ref: .entitlement(e.key))
            }
            return .table(TableSpec(id: "entitlements", nameTitle: "Entitlement", detailTitle: "Value", columns: [.name, .type, .detail]), rows)

        case .objc(let t), .objcClasses(let t):
            guard let analysis = analyses[t], let image = target(t)?.image else { return missing }
            if case .objc = node.kind, analysis.objc.isEmpty {
                return .message(title: "No Objective-C Metadata", systemImage: "curlybraces.square",
                                description: "No classes, protocols or categories could be read from this binary.")
            }
            let rows = analysis.objc.classes.map { c in
                Row(id: c.index, name: c.name, demangled: Analysis.demangled(c.name), address: c.address, offset: c.fileOffset,
                    size: UInt64(c.instanceSize), type: c.isSwift ? "Swift Class" : "Class",
                    detail: c.superclassName.map { Analysis.demangled($0) ?? $0 } ?? "",
                    range: c.fileOffset..<(c.fileOffset + 40), ref: .objcClass(c.index))
            }
            _ = image
            return .table(TableSpec(id: "objcClasses", detailTitle: "Superclass", typeTitle: "Kind"), rows)

        case let .objcProtocols(t):
            guard let analysis = analyses[t] else { return missing }
            let rows = analysis.objc.protocols.map { p in
                Row(id: p.index, name: p.name, address: p.address, offset: p.fileOffset, type: "Protocol",
                    detail: p.protocols.joined(separator: ", "), range: p.fileOffset..<(p.fileOffset + 72), ref: .objcProtocol(p.index))
            }
            return .table(TableSpec(id: "objcProtocols", detailTitle: "Inherits From", columns: [.name, .address, .offset, .type, .detail]), rows)

        case let .objcCategories(t):
            guard let analysis = analyses[t] else { return missing }
            let rows = analysis.objc.categories.map { c in
                Row(id: c.index, name: "\(c.className) (\(c.name))", address: c.address, offset: c.fileOffset, type: "Category",
                    detail: "\(c.methods.count) methods", range: c.fileOffset..<(c.fileOffset + 48), ref: .objcCategory(c.index))
            }
            return .table(TableSpec(id: "objcCategories", columns: [.name, .address, .offset, .type, .detail]), rows)

        case .swift(let t), .swiftTypes(let t):
            guard let analysis = analyses[t] else { return missing }
            if case .swift = node.kind, analysis.swift.isEmpty {
                return .message(title: "No Swift Metadata", systemImage: "swift",
                                description: "No Swift types or protocols could be read from this binary.")
            }
            return .table(TableSpec(id: "swiftTypes", detailTitle: "Fields", typeTitle: "Kind", columns: [.name, .address, .offset, .type, .detail]),
                          analysis.swift.types.map { swiftRow($0, ref: .swiftType($0.index)) })

        case let .swiftProtocols(t):
            guard let analysis = analyses[t] else { return missing }
            return .table(TableSpec(id: "swiftProtocols", typeTitle: "Kind", columns: [.name, .address, .offset, .type]),
                          analysis.swift.protocols.map { swiftRow($0, ref: .swiftProtocol($0.index)) })

        case .region, .item, .chunk:
            return missing

        case let .problems(t):
            guard let image = target(t)?.image else { return missing }
            let rows = image.warnings.enumerated().map { i, w in Row(id: i, name: w.capitalizedSentence, ref: .problem) }
            return .table(TableSpec(id: "problems", nameTitle: "Problem", columns: [.name]), rows)
        }
    }

    private var missing: NodeContent {
        .message(title: "Nothing to Show", systemImage: "questionmark.square.dashed", description: "This item is no longer available.")
    }

    private var sectionSpec: TableSpec { TableSpec(id: "sections", detailTitle: "Segment") }

    func sectionRow(_ section: Section, _ image: MachOImage) -> Row {
        Row(id: section.ordinal, name: section.name, address: section.address,
            offset: section.isZeroFill ? nil : Int(section.offset), size: section.size,
            type: section.typeName.lowercased().replacingOccurrences(of: "_", with: " ").capitalizedSentence,
            detail: section.segmentName, range: sectionRange(section), ref: .section(section.ordinal))
    }

    func swiftRow(_ type: SwiftType, ref: RowRef) -> Row {
        Row(id: type.index, name: type.qualifiedName, address: type.address, offset: type.fileOffset,
            type: type.kind.rawValue.capitalizedSentence, detail: type.fields.joined(separator: ", "),
            range: type.fileOffset..<(type.fileOffset + 16), ref: ref)
    }

    func sliceRows() -> [Row] {
        var rows: [Row] = []
        for slice in file.slices {
            let type: String
            let detail: String
            switch slice.content {
            case let .machO(image):
                type = image.header.fileTypeDescription.capitalizedSentence
                detail = image.platformDescription ?? ""
            case let .archive(archive):
                type = "Static library"
                detail = "\(archive.members.count) members"
            case let .failed(error):
                type = "Unreadable"
                detail = FriendlyError(error).message
            }
            let targetID = targets.first { $0.fileOffset == slice.offset }?.id
            rows.append(Row(id: slice.index, name: slice.archName, offset: slice.offset, size: UInt64(slice.size),
                            type: type, detail: detail, ref: targetID.map(RowRef.target) ?? .field))
        }
        return rows
    }

    func fieldRows(_ fields: [Field], range: Range<Int>?) -> [Row] {
        fields.enumerated().map { i, f in Row(id: i, name: f.key, detail: f.value, range: range, ref: .field) }
    }

    func commandRange(_ c: LoadCommand) -> Range<Int> { c.offset..<(c.offset + Int(c.size)) }

    func sectionRange(_ s: Section) -> Range<Int>? {
        guard !s.isZeroFill, s.size > 0 else { return nil }
        let start = Int(s.offset)
        return start..<(start + Int(min(s.size, UInt64(Int32.max))))
    }

    func linkeditRows(_ image: MachOImage) -> [Row] {
        let regions = image.linkeditRegions()
        return regions.map { r in
            let command = r.commandIndex.flatMap { i in image.loadCommands.first { $0.index == i } }
            let type: String
            var detail: String
            switch r.kind {
            case .data:
                type = command?.name ?? ""
                detail = r.source.map { "Pointed to by \($0)" } ?? ""
            case .padding, .unclaimed:
                type = r.kind == .padding ? "Padding" : "Unclaimed"
                detail = (r.kind == .padding ? "Zero bytes " : "Non-zero bytes ") + gapPosition(r, in: regions)
            }
            if !r.problems.isEmpty { detail = r.problems.joined(separator: "; ").capitalizedSentence + (detail.isEmpty ? "" : " · " + detail) }
            return Row(id: r.index, name: r.name, offset: r.range.lowerBound, size: UInt64(r.size), type: type, detail: detail,
                       range: r.range.clamped(to: 0..<image.reader.count),
                       ref: .linkeditRegion(r.index, r.kind, command: command?.command, flagged: !r.problems.isEmpty))
        }
    }

    /// "before String table", "after Code signature", "at the end of __LINKEDIT"…
    func gapPosition(_ region: LinkeditRegion, in regions: [LinkeditRegion]) -> String {
        let next = regions.first { $0.index > region.index && $0.kind == .data }
        let previous = regions.last { $0.index < region.index && $0.kind == .data }
        switch (previous, next) {
        case let (_, next?):
            let alignment = next.range.lowerBound == 0 ? 0 : 1 << min(next.range.lowerBound.trailingZeroBitCount, 14)
            return "before \(next.name.lowercased())" + (alignment >= 8 ? ", which starts \(alignment)-byte aligned" : "")
        case let (previous?, nil): return "after \(previous.name.lowercased()), at the end of __LINKEDIT"
        case (nil, nil): return "in __LINKEDIT"
        }
    }

    func linkeditInspector(_ image: MachOImage, index: Int) -> InspectorContent? {
        let regions = image.linkeditRegions()
        guard let r = regions[safe: index] else { return nil }
        let row = linkeditRows(image)[safe: index]
        var fields = [
            Field("Region", r.name), Field("Kind", row?.type ?? ""),
            Field("Start", Fmt.hex(r.range.lowerBound)), Field("End", Fmt.hex(r.range.upperBound)),
            Field("Size", "\(Formatters.size(UInt64(r.size))) (\(r.size) bytes)"),
        ]
        if let i = r.commandIndex, let command = image.loadCommands.first(where: { $0.index == i }) {
            fields += [Field("Load command", "#\(i) \(command.name)"), Field("Offset field", r.source ?? "")]
        } else {
            fields.append(Field("Position", gapPosition(r, in: regions).capitalizedSentence))
        }
        var sections = [InspectorSection(title: nil, fields: fields)]
        if !r.problems.isEmpty {
            sections.append(InspectorSection(title: "Problems",
                                             fields: r.problems.enumerated().map { Field("\($0.offset + 1)", $0.element.capitalizedSentence) }))
        }
        return InspectorContent(title: r.name, subtitle: row?.type, sections: sections, range: row?.range)
    }

    func linkeditSummary(_ image: MachOImage) -> [InspectorSection] {
        let regions = image.linkeditRegions()
        let total = { (kind: LinkeditRegion.Kind) in regions.filter { $0.kind == kind }.reduce(0) { $0 + $1.size } }
        var fields: [Field] = []
        if let s = image.segment(named: "__LINKEDIT") {
            fields += [Field("Segment offset", Fmt.hex(s.fileOffset)), Field("Segment size", Formatters.size(s.fileSize))]
        }
        fields += [
            Field("Regions", "\(regions.filter { $0.kind == .data }.count)"),
            Field("Padding", "\(total(.padding)) bytes"),
            Field("Unclaimed non-zero bytes", "\(total(.unclaimed))"),
            Field("Regions with problems", "\(regions.filter { !$0.problems.isEmpty }.count)"),
        ]
        return [InspectorSection(title: nil, fields: fields)]
    }

    func signatureRange(_ image: MachOImage) -> Range<Int>? {
        image.linkeditData(LC.codeSignature).map { Int($0.dataOffset)..<(Int($0.dataOffset) + Int($0.dataSize)) }
    }

    // MARK: - Field lists

    func overview(_ target: Target) -> [InspectorSection] {
        let image = target.image
        var general: [Field] = [
            Field("Architecture", image.header.cpuName),
            Field("File type", image.header.fileTypeDescription.capitalizedSentence),
            Field("Size", Formatters.size(image.size)),
        ]
        if targets.count > 1 || file.slices.count > 1 { general.append(Field("Offset in file", Fmt.hex(target.fileOffset))) }
        if let uuid = image.uuid { general.append(Field("UUID", uuid.uuidString)) }
        if let platform = image.platformDescription { general.append(Field("Platform", platform)) }
        if let entry = image.entryPoint { general.append(Field("Entry point", Fmt.hex(entry))) }
        if let name = image.installName { general.append(Field("Install name", name)) }
        if let version = image.sourceVersion { general.append(Field("Source version", version.description)) }
        general.append(Field("Load commands", "\(image.loadCommands.count)"))
        general.append(Field("Linked libraries", "\(image.linkedLibraries.count)"))
        general.append(Field("Symbols", "\(image.symbols.count)"))
        if image.isEncrypted { general.append(Field("Encrypted", "Yes")) }

        var sections = [InspectorSection(title: nil, fields: general)]
        if let signature = try? image.codeSignature() {
            sections.append(InspectorSection(title: "Code Signature", fields: [
                Field("Signed by", signature.signingIdentity),
                Field("Team ID", signature.teamID ?? "None"),
                Field("CDHash", signature.cdHash ?? "None"),
            ]))
        }
        return sections
    }

    func dylibFields(_ d: DylibReference) -> [Field] {
        [
            Field("Path", d.path), Field("Kind", d.kind.capitalizedSentence),
            Field("Current version", d.currentVersion.description),
            Field("Compatibility version", d.compatibilityVersion.description),
            Field("Timestamp", "\(d.timestamp)"),
        ]
    }

    func sectionFields(_ s: Section) -> [Field] {
        var fields = [
            Field("Name", s.name), Field("Segment", s.segmentName),
            Field("Address", Fmt.hex(s.address, width: 16)), Field("Size", Formatters.size(s.size)),
            Field("Offset", s.isZeroFill ? "None (zero fill)" : Fmt.hex(s.offset)),
            Field("Alignment", "2^\(s.alignment) (\(s.alignment < 64 ? "\(UInt64(1) << UInt64(s.alignment))" : "?") bytes)"),
            Field("Type", s.typeName),
            Field("Attributes", s.attributeNames.isEmpty ? "None" : s.attributeNames.joined(separator: ", ")),
        ]
        if s.relocationCount > 0 {
            fields.append(Field("Relocations", "\(s.relocationCount) at \(Fmt.hex(s.relocationOffset))"))
        }
        fields += [Field("reserved1", "\(s.reserved1)"), Field("reserved2", "\(s.reserved2)")]
        return fields
    }

    func signatureSummary(_ signature: CodeSignature) -> [InspectorSection] {
        var main = [
            Field("Signing identity", signature.signingIdentity),
            Field("Team ID", signature.teamID ?? "None"),
            Field("CDHash", signature.cdHash ?? "None"),
        ]
        if let cd = signature.codeDirectories.first {
            main += [
                Field("Identifier", cd.identifier),
                Field("Flags", cd.flags == 0 ? "None" : cd.flagNames.joined(separator: ", ")),
                Field("Hash type", cd.hashTypeName),
            ]
        }
        main.append(Field("Entitlements", signature.entitlements == nil ? "None" : "\(Self.entitlements(signature).count)"))
        var sections = [InspectorSection(title: nil, fields: main)]
        for (i, cert) in signature.certificates.enumerated() {
            sections.append(InspectorSection(title: i == 0 ? "Certificate Chain" : nil, fields: [
                Field("Certificate \(i + 1)", cert.commonName ?? "Unnamed"),
                Field("Issued by", cert.issuerCommonName ?? "Unknown"),
            ] + (cert.organizationalUnit.map { [Field("Organizational unit", $0)] } ?? [])))
        }
        for cd in signature.codeDirectories {
            sections.append(InspectorSection(title: "Code Directory (slot \(cd.slot))", fields: cd.fields))
        }
        return sections
    }

    struct Entitlement { let key: String; let type: String; let value: String }

    static func entitlements(_ signature: CodeSignature?) -> [Entitlement] {
        guard let xml = signature?.entitlements, let data = xml.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [] }
        return plist.keys.sorted().map { key in
            let value = plist[key]
            let type: String
            let text: String
            switch value {
            case let b as Bool where CFGetTypeID(b as CFTypeRef) == CFBooleanGetTypeID():
                type = "Boolean"; text = b ? "Yes" : "No"
            case let n as NSNumber: type = "Number"; text = n.stringValue
            case let s as String: type = "String"; text = s
            case let a as [Any]: type = "Array"; text = a.map { "\($0)" }.joined(separator: ", ")
            case let d as [String: Any]: type = "Dictionary"; text = d.keys.sorted().joined(separator: ", ")
            default: type = "Value"; text = value.map { "\($0)" } ?? ""
            }
            return Entitlement(key: key, type: type, value: text)
        }
    }

    // MARK: - Inspector

    /// Inspector content for the selected row, or for the node itself when no row is selected.
    func inspector(node: SidebarNode, row: Row?) -> InspectorContent {
        let t = node.kind.targetID
        if let row, let content = inspector(row: row, target: t.flatMap(target), analysis: t.flatMap { analyses[$0] }) {
            return content
        }
        return inspector(node: node)
    }

    func inspector(node: SidebarNode) -> InspectorContent {
        let t = node.kind.targetID
        let image = t.flatMap(target)?.image
        switch node.kind {
        case .file:
            var fields = [Field("Path", file.path), Field("Size", Formatters.size(file.size)), Field("Format", file.formatDescription)]
            if file.slices.count > 1 { fields.append(Field("Architectures", file.slices.map(\.archName).joined(separator: ", "))) }
            return InspectorContent(title: node.title, subtitle: node.subtitle, sections: [InspectorSection(title: nil, fields: fields)])
        case let .target(t):
            guard let target = target(t) else { break }
            return InspectorContent(title: target.label, subtitle: node.subtitle, sections: overview(target), range: 0..<target.image.header.size)
        case .header:
            guard let image else { break }
            return InspectorContent(title: "Mach Header", subtitle: image.header.magicName,
                                    sections: [InspectorSection(title: nil, fields: image.header.fields)], range: 0..<image.header.size)
        case let .loadCommand(_, index):
            guard let image, let command = image.loadCommands.first(where: { $0.index == index }) else { break }
            var content = loadCommandInspector(command)
            if command.segment?.name == "__LINKEDIT", !image.linkeditRegions().isEmpty {
                content.sections += linkeditSummary(image).map { InspectorSection(title: "Layout", fields: $0.fields) }
            }
            return content
        case let .section(_, ordinal):
            guard let image, let section = image.section(ordinal: ordinal) else { break }
            return InspectorContent(title: section.qualifiedName, subtitle: section.typeName,
                                    sections: [InspectorSection(title: nil, fields: sectionFields(section))], range: sectionRange(section))
        case .codeSignature, .entitlements:
            guard let t, let image, let signature = analyses[t]?.signature else { break }
            return InspectorContent(title: "Code Signature", subtitle: signature.signingIdentity,
                                    sections: signatureSummary(signature), range: signatureRange(image),
                                    text: node.kind == .entitlements(t) ? signature.entitlements : nil)
        default:
            break
        }
        return InspectorContent(title: node.title, subtitle: node.subtitle, sections: [])
    }

    func loadCommandInspector(_ command: LoadCommand) -> InspectorContent {
        InspectorContent(title: command.name, subtitle: TreeBuilder.loadCommandSubtitle(command),
                         sections: [InspectorSection(title: nil, fields: command.fields.filter { !$0.key.hasPrefix("section ") })],
                         range: commandRange(command))
    }

    func inspector(row: Row, target: Target?, analysis: Analysis?) -> InspectorContent? {
        let image = target?.image
        switch row.ref {
        case .field, .problem:
            return InspectorContent(title: row.name, sections: [InspectorSection(title: nil, fields: [Field("Value", row.detail)])],
                                    range: row.range, text: row.detail.count > 80 ? row.detail : nil)
        case let .target(t):
            guard let target = self.target(t) else { return nil }
            return InspectorContent(title: target.label, subtitle: row.type, sections: overview(target), range: nil)
        case let .loadCommand(index):
            guard let command = image?.loadCommands.first(where: { $0.index == index }) else { return nil }
            return loadCommandInspector(command)
        case let .section(ordinal):
            guard let section = image?.section(ordinal: ordinal) else { return nil }
            return InspectorContent(title: section.qualifiedName, subtitle: section.typeName,
                                    sections: [InspectorSection(title: nil, fields: sectionFields(section))], range: sectionRange(section))
        case let .dylib(commandIndex):
            guard let command = image?.loadCommands.first(where: { $0.index == commandIndex }), let dylib = command.dylib else { return nil }
            return InspectorContent(title: dylib.shortName, subtitle: command.name,
                                    sections: [InspectorSection(title: nil, fields: dylibFields(dylib))], range: commandRange(command))
        case let .symbol(index):
            guard let image, image.symbols.indices.contains(index) else { return nil }
            let s = image.symbols[index]
            var fields = [Field("Name", s.name)]
            if let demangled = row.demangled { fields.append(Field("Demangled", demangled)) }
            fields += [
                Field("Kind", row.type),
                Field("Value", Fmt.hex(s.value, width: 16)),
                Field("Type letter", image.nmType(for: s)),
                Field(s.kind == .undefined ? "Library" : "Section", row.detail.isEmpty ? "None" : row.detail),
                Field("Attributes", s.attributeNames.isEmpty ? "None" : s.attributeNames.joined(separator: ", ")),
                Field("Symbol table index", "\(s.index)"),
                Field("n_type", Fmt.hex(s.type, width: 2)), Field("n_sect", "\(s.sectionOrdinal)"), Field("n_desc", Fmt.hex(s.desc, width: 4)),
            ]
            if let size = row.size { fields.insert(Field("Size", Formatters.size(size)), at: 4) }
            return InspectorContent(title: row.displayName(demangle: true), subtitle: row.type,
                                    sections: [InspectorSection(title: nil, fields: fields)], range: row.range)
        case let .export(index):
            guard let e = analysis?.exportList[safe: index] else { return nil }
            var fields = [Field("Name", e.name)]
            if let demangled = row.demangled { fields.append(Field("Demangled", demangled)) }
            fields += [Field("Kind", row.type)]
            if let address = row.address { fields.append(Field("Address", Fmt.hex(address, width: 16))) }
            if let offset = row.offset { fields.append(Field("Offset", Fmt.hex(offset))) }
            if !row.detail.isEmpty { fields.append(Field("Re-export", row.detail)) }
            if let resolver = e.resolverOffset { fields.append(Field("Resolver", Fmt.hex(resolver))) }
            fields.append(Field("Flags", Fmt.hex(e.flags)))
            return InspectorContent(title: row.displayName(demangle: true), subtitle: "Exported symbol",
                                    sections: [InspectorSection(title: nil, fields: fields)],
                                    range: row.offset.map { $0..<($0 + 4) })
        case let .linkeditRegion(index, _, _, _):
            return image.flatMap { linkeditInspector($0, index: index) }
        case let .string(id):
            guard let s = analysis?.stringValues[safe: id] else { return nil }
            return InspectorContent(title: "C String", subtitle: s.section, sections: [InspectorSection(title: nil, fields: [
                Field("Address", Fmt.hex(s.address, width: 16)), Field("Offset", Fmt.hex(s.fileOffset)),
                Field("Length", "\(s.value.utf8.count) bytes"), Field("Section", s.section),
            ])], range: row.range, text: s.value)
        case let .objcClass(index):
            guard let c = analysis?.objc.classes[safe: index] else { return nil }
            var sections = [InspectorSection(title: nil, fields: [
                Field("Name", c.name), Field("Superclass", c.superclassName ?? "None (root class or not resolvable)"),
                Field("Address", Fmt.hex(c.address, width: 16)), Field("Offset", Fmt.hex(c.fileOffset)),
                Field("Instance size", "\(c.instanceSize) bytes"), Field("Swift class", c.isSwift ? "Yes" : "No"),
            ])]
            if !c.protocols.isEmpty { sections.append(InspectorSection(title: "Protocols", fields: c.protocols.map { Field("Protocol", $0) })) }
            if !c.ivars.isEmpty {
                sections.append(InspectorSection(title: "Instance Variables", fields: c.ivars.map { Field($0.name, "\($0.type) (\($0.size) bytes)") }))
            }
            if !c.properties.isEmpty {
                sections.append(InspectorSection(title: "Properties", fields: c.properties.map { Field($0.name, $0.attributes) }))
            }
            if !c.methods.isEmpty {
                sections.append(InspectorSection(title: "Methods", fields: c.methods.map(methodField(owner: c.name))))
            }
            return InspectorContent(title: c.name, subtitle: c.isSwift ? "Swift class" : "Objective-C class", sections: sections, range: row.range)
        case let .objcProtocol(index):
            guard let p = analysis?.objc.protocols[safe: index] else { return nil }
            var sections = [InspectorSection(title: nil, fields: [
                Field("Name", p.name), Field("Address", Fmt.hex(p.address, width: 16)), Field("Offset", Fmt.hex(p.fileOffset)),
                Field("Inherits from", p.protocols.isEmpty ? "None" : p.protocols.joined(separator: ", ")),
            ])]
            if !p.methods.isEmpty { sections.append(InspectorSection(title: "Required Methods", fields: p.methods.map(methodField(owner: p.name)))) }
            if !p.optionalMethods.isEmpty {
                sections.append(InspectorSection(title: "Optional Methods", fields: p.optionalMethods.map(methodField(owner: p.name))))
            }
            return InspectorContent(title: p.name, subtitle: "Objective-C protocol", sections: sections, range: row.range)
        case let .objcCategory(index):
            guard let c = analysis?.objc.categories[safe: index] else { return nil }
            var sections = [InspectorSection(title: nil, fields: [
                Field("Name", c.name), Field("Extends", c.className), Field("Address", Fmt.hex(c.address, width: 16)),
                Field("Protocols", c.protocols.isEmpty ? "None" : c.protocols.joined(separator: ", ")),
            ])]
            if !c.methods.isEmpty { sections.append(InspectorSection(title: "Methods", fields: c.methods.map(methodField(owner: c.className)))) }
            return InspectorContent(title: row.name, subtitle: "Objective-C category", sections: sections, range: row.range)
        case let .swiftType(index), let .swiftProtocol(index):
            let list = if case .swiftType = row.ref { analysis?.swift.types } else { analysis?.swift.protocols }
            guard let type = list?[safe: index] else { return nil }
            var sections = [InspectorSection(title: nil, fields: [
                Field("Name", type.name), Field("Qualified name", type.qualifiedName), Field("Kind", type.kind.rawValue.capitalizedSentence),
                Field("Descriptor address", Fmt.hex(type.address, width: 16)), Field("Descriptor offset", Fmt.hex(type.fileOffset)),
            ])]
            if !type.fields.isEmpty {
                sections.append(InspectorSection(title: type.kind == .enum ? "Cases" : "Stored Properties",
                                                 fields: type.fields.enumerated().map { Field("\($0.offset)", $0.element) }))
            }
            return InspectorContent(title: type.qualifiedName, subtitle: "Swift \(type.kind.rawValue)", sections: sections, range: row.range)
        case let .entitlement(key):
            return InspectorContent(title: key, subtitle: row.type, sections: [InspectorSection(title: nil, fields: [
                Field("Key", key), Field("Type", row.type), Field("Value", row.detail),
            ])], range: nil, text: analysis?.signature?.entitlements)
        case .certificate, .node:
            return nil
        }
    }

    func methodField(owner: String) -> (ObjCMethod) -> Field {
        { m in Field(m.displayName(in: owner), m.implementation.map { Fmt.hex($0) } ?? m.types) }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

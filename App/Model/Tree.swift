import Foundation
import MachOParser

/// One inspectable Mach-O image: a thin file, a slice of a universal binary, or an archive member.
struct Target: Identifiable, Sendable {
    let id: Int
    /// "arm64", "x86_64", or "arm64 › foo.o" for archive members.
    let label: String
    let image: MachOImage
    /// Where the image starts in the file on disk.
    let fileOffset: Int

    static func make(from file: BinaryFile) -> [Target] {
        var targets: [Target] = []
        for slice in file.slices {
            switch slice.content {
            case let .machO(image):
                targets.append(Target(id: targets.count, label: slice.archName, image: image, fileOffset: slice.offset))
            case let .archive(archive):
                for member in archive.members {
                    guard let image = member.image else { continue }
                    let prefix = file.slices.count > 1 ? "\(slice.archName) › " : ""
                    targets.append(Target(id: targets.count, label: prefix + member.name, image: image,
                                          fileOffset: slice.offset + member.offset))
                }
            case .failed:
                continue
            }
        }
        return targets
    }
}

enum SymbolScope: String, Sendable, Hashable, CaseIterable {
    case all, defined, undefined, exported

    var title: String {
        switch self {
        case .all: "Symbols"
        case .defined: "Defined"
        case .undefined: "Undefined"
        case .exported: "Exported"
        }
    }
}

/// What a sidebar node stands for.
enum NodeKind: Hashable, Sendable {
    case file
    case target(Int)
    case failedSlice(index: Int, message: String)
    case header(Int)
    case loadCommands(Int)
    case loadCommand(Int, index: Int)
    case section(Int, ordinal: Int)
    case libraries(Int)
    case symbols(Int, SymbolScope)
    case strings(Int)
    /// A `__LINKEDIT` region, by its index in `linkeditRegions()`.
    case region(Int, index: Int)
    /// A structure inside a section or region (a string, a pointer, a hash…).
    case item(Int)
    /// A group of consecutive items, so long lists stay quick to expand.
    case chunk(Int)
    case codeSignature(Int)
    case entitlements(Int)
    case objc(Int)
    case objcClasses(Int)
    case objcProtocols(Int)
    case objcCategories(Int)
    case swift(Int)
    case swiftTypes(Int)
    case swiftProtocols(Int)
    case problems(Int)

    var targetID: Int? {
        switch self {
        case .file, .failedSlice: nil
        case let .target(t), let .header(t), let .loadCommands(t), let .loadCommand(t, _), let .section(t, _),
             let .libraries(t), let .symbols(t, _), let .strings(t), let .region(t, _), let .item(t), let .chunk(t), let .codeSignature(t), let .entitlements(t),
             let .objc(t), let .objcClasses(t), let .objcProtocols(t), let .objcCategories(t), let .swift(t),
             let .swiftTypes(t), let .swiftProtocols(t), let .problems(t):
            t
        }
    }

    /// Whether showing this node needs the target's background analysis (symbols, strings, metadata…).
    var needsAnalysis: Bool {
        switch self {
        case .symbols, .strings, .codeSignature, .entitlements, .objc, .objcClasses, .objcProtocols, .objcCategories,
             .swift, .swiftTypes, .swiftProtocols:
            true
        default:
            false
        }
    }
}

struct SidebarNode: Identifiable, Hashable, Sendable {
    /// A stable path such as "t0/lc/3/s5", used for selection and to remember expansion.
    let id: String
    let kind: NodeKind
    let title: String
    var subtitle: String?
    let systemImage: String
    var children: [SidebarNode]?
    /// Bytes this node covers, relative to the image; used to find the node under a hex-view click.
    var range: Range<Int>? = nil
    /// Children built only when the node is first expanded (see `StructureBuilder`).
    var lazy: LazyChildren? = nil

    var isExpandable: Bool { !(children?.isEmpty ?? true) || lazy != nil }

    /// Text VoiceOver reads for the row.
    var accessibilityLabel: String {
        [title, subtitle].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Builds the sidebar tree. Uses only data that is already parsed (header, load commands,
/// section names), so it is cheap enough to build for every slice up front.
enum TreeBuilder {
    static func tree(for file: BinaryFile, targets: [Target], name: String) -> SidebarNode {
        let isMulti = targets.count > 1 || file.slices.count > 1
        var formatName: String
        switch file.format {
        case .universal: formatName = "Universal"
        case .archive: formatName = "Static Library"
        case .machO: formatName = targets.first?.label ?? "Mach-O"
        }
        if !isMulti, let target = targets.first {
            var root = SidebarNode(id: "file", kind: .file, title: name, subtitle: formatName, systemImage: "doc",
                                   children: children(of: target))
            root.subtitle = "\(formatName)"
            return root
        }
        var children: [SidebarNode] = targets.map { target in
            SidebarNode(id: "t\(target.id)", kind: .target(target.id), title: target.label,
                        subtitle: target.image.header.fileTypeDescription.capitalizedSentence,
                        systemImage: "cpu", children: Self.children(of: target))
        }
        for slice in file.slices {
            if case let .failed(error) = slice.content {
                children.append(SidebarNode(id: "bad\(slice.index)", kind: .failedSlice(index: slice.index, message: FriendlyError(error).message),
                                            title: slice.archName, subtitle: "Unreadable", systemImage: "exclamationmark.triangle"))
            }
        }
        return SidebarNode(id: "file", kind: .file, title: name, subtitle: formatName, systemImage: "doc", children: children)
    }

    static func children(of target: Target) -> [SidebarNode] {
        let t = target.id
        let image = target.image
        let p = "t\(t)"
        var nodes: [SidebarNode] = []

        nodes.append(SidebarNode(id: "\(p)/header", kind: .header(t), title: "Header",
                                 subtitle: "\(image.header.cpuName), \(image.header.fileTypeName)", systemImage: "doc.text",
                                 range: 0..<image.header.size))
        let regions = image.linkeditRegions()

        let commands = image.loadCommands.map { command -> SidebarNode in
            let id = "\(p)/lc/\(command.index)"
            var node = SidebarNode(id: id, kind: .loadCommand(t, index: command.index), title: command.name,
                                   subtitle: loadCommandSubtitle(command), systemImage: Symbols.loadCommand(command.command))
            if let segment = command.segment, !segment.sections.isEmpty {
                node.children = segment.sections.map { section in
                    let hasData = !section.isZeroFill && section.size > 0
                    return SidebarNode(id: "\(id)/s\(section.ordinal)", kind: .section(t, ordinal: section.ordinal), title: section.name,
                                       subtitle: nil, systemImage: Symbols.section(section),
                                       range: StructureBuilder.sectionRange(section, image), lazy: hasData ? .section(section.ordinal) : nil)
                }
            }
            node.range = command.offset..<(command.offset + Int(command.size))
            if command.segment?.name == "__LINKEDIT", !regions.isEmpty {
                node.lazy = .linkedit
                let flagged = regions.filter { $0.kind == .unclaimed || !$0.problems.isEmpty }.count
                if flagged > 0 { node.subtitle = "__LINKEDIT · \(flagged) flagged" }
            } else if regions.contains(where: { $0.commandIndex == command.index }) {
                node.lazy = .commandRegions(command.index)
            }
            return node
        }
        nodes.append(SidebarNode(id: "\(p)/lc", kind: .loadCommands(t), title: "Load Commands",
                                 subtitle: "\(commands.count)", systemImage: "list.bullet.rectangle", children: commands))

        let libraries = image.linkedLibraries
        if !libraries.isEmpty {
            nodes.append(SidebarNode(id: "\(p)/libs", kind: .libraries(t), title: "Linked Libraries",
                                     subtitle: "\(libraries.count)", systemImage: "books.vertical"))
        }

        let scopes: [SymbolScope] = [.defined, .undefined, .exported]
        nodes.append(SidebarNode(
            id: "\(p)/sym", kind: .symbols(t, .all), title: "Symbols", subtitle: "\(image.symbols.count)",
            systemImage: "textformat.abc",
            children: scopes.map {
                SidebarNode(id: "\(p)/sym/\($0.rawValue)", kind: .symbols(t, $0), title: $0.title, systemImage: Symbols.scope($0))
            }))

        if image.sections.contains(where: { $0.type == SectionType.cStringLiterals }) {
            nodes.append(SidebarNode(id: "\(p)/str", kind: .strings(t), title: "Strings", systemImage: "quote.opening"))
        }

        if image.linkeditData(LC.codeSignature) != nil {
            nodes.append(SidebarNode(id: "\(p)/sig", kind: .codeSignature(t), title: "Code Signature", systemImage: "signature",
                                     children: [SidebarNode(id: "\(p)/sig/ent", kind: .entitlements(t), title: "Entitlements",
                                                            systemImage: "checkmark.seal")]))
        }

        if image.hasObjCMetadata {
            let has = { (name: String) in image.sections.contains { $0.name == name && $0.size > 0 } }
            var children: [SidebarNode] = []
            if has("__objc_classlist") {
                children.append(SidebarNode(id: "\(p)/objc/classes", kind: .objcClasses(t), title: "Classes", systemImage: "c.square"))
            }
            if has("__objc_protolist") {
                children.append(SidebarNode(id: "\(p)/objc/protocols", kind: .objcProtocols(t), title: "Protocols", systemImage: "p.square"))
            }
            if has("__objc_catlist") {
                children.append(SidebarNode(id: "\(p)/objc/categories", kind: .objcCategories(t), title: "Categories", systemImage: "plus.square"))
            }
            nodes.append(SidebarNode(id: "\(p)/objc", kind: .objc(t), title: "Objective-C", systemImage: "curlybraces.square",
                                     children: children))
        }

        if image.hasSwiftMetadata {
            let has = { (name: String) in image.sections.contains { $0.name == name && $0.size > 0 } }
            var children: [SidebarNode] = []
            if has("__swift5_types") {
                children.append(SidebarNode(id: "\(p)/swift/types", kind: .swiftTypes(t), title: "Types", systemImage: "t.square"))
            }
            if has("__swift5_protos") {
                children.append(SidebarNode(id: "\(p)/swift/protocols", kind: .swiftProtocols(t), title: "Protocols", systemImage: "p.square"))
            }
            nodes.append(SidebarNode(id: "\(p)/swift", kind: .swift(t), title: "Swift", systemImage: "swift", children: children))
        }

        if !image.warnings.isEmpty {
            nodes.append(SidebarNode(id: "\(p)/problems", kind: .problems(t), title: "Problems", subtitle: "\(image.warnings.count)",
                                     systemImage: "exclamationmark.triangle"))
        }
        return nodes
    }

    static func loadCommandSubtitle(_ command: LoadCommand) -> String? {
        switch command.payload {
        case let .segment(s): s.name.isEmpty ? nil : s.name
        case let .dylib(d): "\(d.shortName) \(d.currentVersion)"
        case let .buildVersion(b): "\(b.platformName) \(b.minOS.short)"
        case let .versionMin(platform, version, _): "\(Platform.name(platform)) \(version.short)"
        case let .uuid(u): u.uuidString
        case let .rpath(path), let .dylinker(path): path
        case let .sourceVersion(v): v.description
        default: nil
        }
    }

    /// Every node, keyed by id, for quick lookup.
    static func index(_ root: SidebarNode) -> [String: SidebarNode] {
        var result: [String: SidebarNode] = [:]
        var stack = [root]
        while let node = stack.popLast() {
            result[node.id] = node
            stack.append(contentsOf: node.children ?? [])
        }
        return result
    }
}

/// SF Symbols for each kind of node.
enum Symbols {
    static func loadCommand(_ command: UInt32) -> String {
        switch command {
        case LC.segment, LC.segment64: "square.stack.3d.up"
        case _ where LC.dylibCommands.contains(command): "shippingbox"
        case LC.loadDylinker, LC.idDylinker: "link"
        case LC.symtab, LC.dysymtab: "tablecells"
        case LC.uuid: "number"
        case LC.buildVersion, LC.versionMinMacOS, LC.versionMinIPhoneOS, LC.versionMinTVOS, LC.versionMinWatchOS: "hammer"
        case LC.main: "play"
        case LC.rpath: "point.topleft.down.to.point.bottomright.curvepath"
        case LC.codeSignature: "signature"
        case LC.sourceVersion: "clock"
        case LC.encryptionInfo, LC.encryptionInfo64: "lock"
        case LC.functionStarts: "function"
        case LC.dyldChainedFixups, LC.dyldExportsTrie, LC.dyldInfo, LC.dyldInfoOnly: "link.badge.plus"
        default: "doc.plaintext"
        }
    }

    static func section(_ section: Section) -> String {
        if section.isZeroFill { return "square.dashed" }
        if section.type == SectionType.cStringLiterals { return "quote.opening" }
        if section.flags & 0x8000_0000 != 0 { return "chevron.left.forwardslash.chevron.right" } // pure instructions
        return "square.split.2x2"
    }

    static func scope(_ scope: SymbolScope) -> String {
        switch scope {
        case .all: "textformat.abc"
        case .defined: "checkmark.circle"
        case .undefined: "questionmark.circle"
        case .exported: "arrow.up.forward.square"
        }
    }
}

extension String {
    /// "executable" -> "Executable"
    var capitalizedSentence: String { prefix(1).uppercased() + dropFirst() }
}

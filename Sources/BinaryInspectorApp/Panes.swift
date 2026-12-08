import MachOParser
import SwiftUI

/// `Section` means the SwiftUI view in this module; Mach-O sections are `MachOParser.Section`.
typealias Section = SwiftUI.Section

// MARK: - Overview

struct OverviewPane: View {
    @Environment(AppModel.self) private var model
    let analysis: Analysis

    var body: some View {
        let image = analysis.image
        let header = image.header
        Form {
            if let file = model.file {
                Section("File") {
                    row("Path", file.path)
                    row("Size", Fmt.bytes(file.size))
                    row("Format", file.formatDescription)
                    if case .universal = file.format {
                        ForEach(file.slices) { slice in
                            row("  \(slice.archName)", "offset \(Fmt.hex(slice.offset)), \(Fmt.bytes(slice.size))")
                        }
                    }
                }
            }
            Section("Image") {
                row("Type", "\(header.fileTypeName) — \(header.fileTypeDescription)")
                row("Architecture", header.cpuName
                    + (CPU.subtypeCapabilities(type: header.cpuType, subtype: header.cpuSubtype).map { " (\($0))" } ?? ""))
                row("Size", Fmt.bytes(image.size))
                row("Flags", header.flagNames.joined(separator: " "))
                if let uuid = image.uuid { row("UUID", uuid.uuidString) }
                if let platform = image.platformDescription { row("Platform", platform) }
                if let tools = image.buildVersion?.tools, !tools.isEmpty {
                    row("Built with", tools.map { "\($0.name) \($0.version)" }.joined(separator: ", "))
                }
                if let source = image.sourceVersion, source.raw != 0 { row("Source version", source.description) }
                if let name = image.installName { row("Install name", name) }
                if let entry = image.entryPoint { row("Entry point", Fmt.hex(entry)) }
                if let dylinker = image.dylinker { row("Dynamic linker", dylinker) }
                if image.isEncrypted { row("Encryption", "Encrypted (FairPlay)") }
            }
            Section("Contents") {
                row("Load commands", "\(image.loadCommands.count) (\(header.commandsSize) bytes)")
                row("Segments", image.segments.map { $0.name.isEmpty ? "<unnamed>" : $0.name }.joined(separator: ", "))
                row("Sections", "\(image.sections.count)")
                row("Linked libraries", "\(image.linkedLibraries.count)")
                row("Symbols", "\(analysis.symbols.count) — \(analysis.symbols.filter(\.isDefined).count) defined, \(analysis.symbols.filter(\.isUndefined).count) undefined, \(analysis.symbols.filter(\.isDebug).count) debug")
                row("Exports", "\(analysis.exports.count)")
                row("Imports", "\(analysis.imports.count)")
                row("Functions", "\(analysis.functions.count)")
                row("C strings", "\(analysis.strings.count)")
                row("Code signature", signatureSummary)
            }
            if !image.warnings.isEmpty {
                Section("Warnings") {
                    ForEach(image.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
            }
        }
        .formStyle(.grouped)
        .textSelection(.enabled)
    }

    private var signatureSummary: String {
        if let error = analysis.signatureError { return "Invalid: \(error)" }
        guard let signature = analysis.signature, let cd = signature.codeDirectories.first else { return "Unsigned" }
        var text = "\(cd.identifier) — \(signature.isAdHoc ? "ad-hoc" : "signed")"
        if let team = cd.teamID { text += ", team \(team)" }
        return text
    }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent(label) { Text(value).multilineTextAlignment(.trailing) }
    }
}

// MARK: - Load commands

struct LoadCommandsPane: View {
    let image: MachOImage
    @State private var selection: LoadCommand.ID?
    @State private var query = ""

    var body: some View {
        let rows = image.loadCommands.filter { matches(query, $0.name, $0.summary) }
        HSplitView {
            VStack(spacing: 0) {
                Table(rows, selection: $selection) {
                    TableColumn("#") { Text("\($0.index)").monospacedDigit() }.width(30)
                    TableColumn("Command") { Text($0.name).mono() }.width(min: 150, ideal: 200)
                    TableColumn("Offset") { Text(Fmt.hex($0.offset)).mono() }.width(60)
                    TableColumn("Size") { Text("\($0.size)").monospacedDigit() }.width(50)
                    TableColumn("Summary") { Text($0.summary).foregroundStyle(.secondary) }
                }
                CountBar(shown: rows.count, total: image.loadCommands.count, noun: "load commands")
            }
            .frame(minWidth: 420)

            Group {
                if let command = image.loadCommands.first(where: { $0.id == selection }) {
                    Form {
                        Section(command.name) {
                            ForEach(Array(command.fields.enumerated()), id: \.offset) { _, field in
                                LabeledContent(field.key) { Text(field.value).mono().multilineTextAlignment(.trailing) }
                            }
                        }
                        Section("Raw bytes") {
                            if let bytes = try? image.reader.bytes(command.offset, Int(command.size)) {
                                Text(HexDump.lines(bytes, address: UInt64(command.offset)).joined(separator: "\n"))
                                    .mono(size: 11)
                            }
                        }
                    }
                    .formStyle(.grouped)
                    .textSelection(.enabled)
                } else {
                    ContentUnavailableView("Select a load command", systemImage: "sidebar.right")
                }
            }
            .frame(minWidth: 320, idealWidth: 460)
        }
        .searchable(text: $query, prompt: "Filter load commands")
    }
}

// MARK: - Segments and sections

struct SegmentsPane: View {
    let image: MachOImage

    var body: some View {
        VStack(spacing: 0) {
            Table(image.segments) {
                TableColumn("Name") { Text($0.name.isEmpty ? "<unnamed>" : $0.name).mono() }
                TableColumn("VM Address") { Text(Fmt.hex($0.vmAddress, width: 9)).mono() }
                TableColumn("VM Size") { Text(Fmt.hex($0.vmSize)).mono() }
                TableColumn("File Offset") { Text(Fmt.hex($0.fileOffset)).mono() }
                TableColumn("File Size") { Text(Fmt.hex($0.fileSize)).mono() }
                TableColumn("Prot (init/max)") { Text("\(Fmt.protection($0.initialProtection)) / \(Fmt.protection($0.maxProtection))").mono() }
                TableColumn("Sections") { Text("\($0.sections.count)").monospacedDigit() }.width(60)
                TableColumn("Flags") { Text($0.flagNames.joined(separator: " ")).foregroundStyle(.secondary) }
            }
            SegmentMap(image: image)
                .frame(height: 70)
                .padding(10)
        }
    }
}

/// A proportional bar showing how segments occupy the file.
struct SegmentMap: View {
    let image: MachOImage
    private let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .indigo, .brown]

    var body: some View {
        let segments = image.segments.filter { $0.fileSize > 0 }
        let total = max(1, Double(image.size))
        VStack(alignment: .leading, spacing: 4) {
            Text("File layout").font(.caption).foregroundStyle(.secondary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4).fill(.quaternary)
                    ForEach(Array(segments.enumerated()), id: \.offset) { i, s in
                        let x = Double(s.fileOffset) / total * geo.size.width
                        let w = max(2, Double(s.fileSize) / total * geo.size.width)
                        Rectangle()
                            .fill(palette[i % palette.count].gradient)
                            .frame(width: w)
                            .overlay {
                                if w > 70 { Text(s.name).font(.caption2.bold()).foregroundStyle(.white).lineLimit(1) }
                            }
                            .offset(x: x)
                            .help("\(s.name): \(Fmt.hex(s.fileOffset)) + \(Fmt.bytes(s.fileSize))")
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
        }
    }
}

struct SectionsPane: View {
    let image: MachOImage
    @State private var selection: MachOParser.Section.ID?
    @State private var query = ""

    var body: some View {
        let rows = image.sections.filter { matches(query, $0.name, $0.segmentName, $0.typeName) }
        VSplitView {
            VStack(spacing: 0) {
                Table(rows, selection: $selection) {
                    TableColumn("#") { Text("\($0.ordinal)").monospacedDigit() }.width(30)
                    TableColumn("Segment") { Text($0.segmentName).mono() }.width(min: 80, ideal: 110)
                    TableColumn("Section") { Text($0.name).mono() }.width(min: 100, ideal: 150)
                    TableColumn("Address") { Text(Fmt.hex($0.address, width: 9)).mono() }
                    TableColumn("Size") { Text(Fmt.hex($0.size)).mono() }
                    TableColumn("Offset") { Text($0.isZeroFill ? "—" : Fmt.hex($0.offset)).mono() }
                    TableColumn("Align") { Text("2^\($0.alignment)").monospacedDigit() }.width(45)
                    TableColumn("Type") { Text($0.typeName).mono() }
                    TableColumn("Attributes") { Text($0.attributeNames.joined(separator: " ")).foregroundStyle(.secondary) }
                }
                CountBar(shown: rows.count, total: image.sections.count, noun: "sections")
            }
            .frame(minHeight: 180)

            Group {
                if let section = image.sections.first(where: { $0.id == selection }) {
                    if section.isZeroFill {
                        ContentUnavailableView("Zero-fill section", systemImage: "square.dashed",
                                               description: Text("\(section.qualifiedName) occupies \(Fmt.bytes(section.size)) of memory but no file space."))
                    } else if let bytes = try? image.data(of: section) {
                        HexView(bytes: bytes, baseAddress: section.address)
                    } else {
                        ContentUnavailableView("Section data is outside the file", systemImage: "exclamationmark.triangle")
                    }
                } else {
                    ContentUnavailableView("Select a section to view its contents", systemImage: "number")
                }
            }
            .frame(minHeight: 160)
        }
        .searchable(text: $query, prompt: "Filter sections")
    }
}

// MARK: - Symbols

struct SymbolsPane: View {
    enum Scope: String, CaseIterable, Identifiable {
        case all = "All", defined = "Defined", undefined = "Undefined", external = "External", debug = "Debug"
        var id: String { rawValue }
    }

    struct FilterKey: Hashable {
        var query: String
        var scope: Scope
        var demangle: Bool
        var sortOrder: [KeyPathComparator<SymbolRow>]
    }

    @Environment(AppModel.self) private var model
    let rows: [SymbolRow]
    @State private var query = ""
    @State private var scope = Scope.all
    @State private var sortOrder = [KeyPathComparator(\SymbolRow.id)]
    @State private var shown: [SymbolRow] = []
    @State private var selection: SymbolRow.ID?

    var body: some View {
        let demangle = model.demangle
        VStack(spacing: 0) {
            Picker("Scope", selection: $scope) {
                ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)

            Table(shown, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("#", value: \.id) { Text("\($0.id)").monospacedDigit() }.width(min: 40, ideal: 50, max: 70)
                TableColumn("Value", value: \.value) { Text($0.valueText).mono() }.width(min: 120, ideal: 140)
                TableColumn("T", value: \.type) { row in
                    Text(row.type).mono().foregroundStyle(row.isUndefined ? Color.orange : row.isDebug ? Color.secondary : Color.green)
                }
                .width(24)
                TableColumn("Name", value: \.demangled) { row in
                    Text(demangle ? row.demangled : row.name).mono().help(row.name)
                }
                .width(min: 200, ideal: 420)
                TableColumn("Section / Library", value: \.location) { Text($0.location).foregroundStyle(.secondary) }
                TableColumn("Attributes", value: \.attributes) { Text($0.attributes).foregroundStyle(.secondary) }
            }
            .contextMenu(forSelectionType: SymbolRow.ID.self) { ids in
                if let row = rows.first(where: { ids.contains($0.id) }) {
                    Button("Copy Name") { copy(row.name) }
                    Button("Copy Demangled Name") { copy(row.demangled) }
                    if !row.valueText.isEmpty { Button("Copy Address") { copy(row.valueText) } }
                }
            }
            CountBar(shown: shown.count, total: rows.count, noun: "symbols")
        }
        .searchable(text: $query, prompt: "Filter symbols")
        .task(id: FilterKey(query: query, scope: scope, demangle: demangle, sortOrder: sortOrder)) {
            var result = rows.filter { row in
                switch scope {
                case .all: true
                case .defined: row.isDefined
                case .undefined: row.isUndefined
                case .external: row.isExternal
                case .debug: row.isDebug
                }
            }
            if !query.isEmpty { result = result.filter { matches(query, $0.name, $0.demangled, $0.location) } }
            result.sort(using: sortOrder)
            shown = result
        }
    }
}

func copy(_ string: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
}

// MARK: - Libraries

struct LibraryRow: Identifiable {
    let ordinal: Int
    let element: DylibReference
    var id: Int { ordinal }
}

struct LibrariesPane: View {
    let image: MachOImage

    var body: some View {
        let libraries = image.linkedLibraries.enumerated().map { LibraryRow(ordinal: $0.offset + 1, element: $0.element) }
        VStack(spacing: 0) {
            Table(libraries) {
                TableColumn("#") { Text("\($0.ordinal)").monospacedDigit() }.width(30)
                TableColumn("Kind") { item in
                    Text(item.element.kind).foregroundStyle(item.element.kind == "load" ? Color.primary : .orange)
                }
                .width(70)
                TableColumn("Path") { Text($0.element.path).mono() }.width(min: 260, ideal: 480)
                TableColumn("Current") { Text($0.element.currentVersion.description).monospacedDigit() }.width(90)
                TableColumn("Compatibility") { Text($0.element.compatibilityVersion.description).monospacedDigit() }.width(90)
            }
            let extras = [("Install name", image.installName.map { [$0] } ?? []), ("Dynamic linker", image.dylinker.map { [$0] } ?? []),
                          ("Run-path search paths", image.rpaths)].filter { !$0.1.isEmpty }
            if !extras.isEmpty {
                Form {
                    ForEach(extras, id: \.0) { title, values in
                        Section(title) { ForEach(values, id: \.self) { Text($0).mono() } }
                    }
                }
                .formStyle(.grouped)
                .textSelection(.enabled)
                .frame(maxHeight: 220)
            }
        }
    }
}

// MARK: - Exports and imports

struct ExportsPane: View {
    @Environment(AppModel.self) private var model
    let analysis: Analysis
    @State private var query = ""

    var body: some View {
        let demangle = model.demangle
        let rows = analysis.exports.filter { matches(query, $0.name, $0.demangled) }
        VStack(spacing: 0) {
            if let error = analysis.exportsError { ErrorBanner(message: "Export trie: \(error)") }
            Table(rows) {
                TableColumn("Address") { Text($0.addressText).mono() }.width(min: 140, ideal: 160)
                TableColumn("Kind") { Text($0.kind).foregroundStyle(.secondary) }.width(min: 70, ideal: 110)
                TableColumn("Name") { row in Text(demangle ? row.demangled : row.name).mono().help(row.name) }
            }
            CountBar(shown: rows.count, total: analysis.exports.count, noun: "exports")
        }
        .searchable(text: $query, prompt: "Filter exports")
    }
}

struct ImportsPane: View {
    @Environment(AppModel.self) private var model
    let analysis: Analysis
    @State private var query = ""

    var body: some View {
        let demangle = model.demangle
        let rows = analysis.imports.filter { matches(query, $0.name, $0.demangled, $0.library) }
        VStack(spacing: 0) {
            if let error = analysis.importsError { ErrorBanner(message: "Chained fixups: \(error)") }
            Table(rows) {
                TableColumn("#") { Text("\($0.id)").monospacedDigit() }.width(45)
                TableColumn("Library") { Text($0.library).mono() }.width(min: 120, ideal: 200)
                TableColumn("Weak") { Text($0.weak ? "weak" : "").foregroundStyle(.orange) }.width(40)
                TableColumn("Addend") { Text($0.addend == 0 ? "" : "\($0.addend)").monospacedDigit() }.width(55)
                TableColumn("Name") { row in Text(demangle ? row.demangled : row.name).mono().help(row.name) }
            }
            CountBar(shown: rows.count, total: analysis.imports.count, noun: "imports", note: analysis.importsSource)
        }
        .searchable(text: $query, prompt: "Filter imports")
    }
}

// MARK: - Strings and functions

struct StringsPane: View {
    let strings: [StringEntry]
    @State private var query = ""
    @State private var minimumLength = 4

    var body: some View {
        let rows = strings.filter { $0.value.utf8.count >= minimumLength && matches(query, $0.value) }
        VStack(spacing: 0) {
            HStack {
                Stepper("Minimum length: \(minimumLength)", value: $minimumLength, in: 1...64)
                Spacer()
            }
            .padding(8)
            Table(rows) {
                TableColumn("Address") { Text(Fmt.hex($0.address, width: 9)).mono() }.width(min: 100, ideal: 110)
                TableColumn("Section") { Text($0.section).mono().foregroundStyle(.secondary) }.width(min: 110, ideal: 150)
                TableColumn("String") { Text(Fmt.escaped($0.value)).mono() }
            }
            .contextMenu(forSelectionType: StringEntry.ID.self) { ids in
                if let entry = strings.first(where: { ids.contains($0.id) }) { Button("Copy String") { copy(entry.value) } }
            }
            CountBar(shown: rows.count, total: strings.count, noun: "strings")
        }
        .searchable(text: $query, prompt: "Filter strings")
    }
}

struct FunctionsPane: View {
    @Environment(AppModel.self) private var model
    let analysis: Analysis
    @State private var query = ""

    var body: some View {
        let demangle = model.demangle
        let rows = analysis.functions.filter { matches(query, $0.name, $0.demangled, Fmt.hex($0.address)) }
        let named = analysis.functions.filter { !$0.name.isEmpty }.count
        VStack(spacing: 0) {
            if let error = analysis.functionsError { ErrorBanner(message: "Function starts: \(error)") }
            Table(rows) {
                TableColumn("Address") { Text(Fmt.hex($0.address, width: 9)).mono() }.width(min: 100, ideal: 110)
                TableColumn("Size") { Text($0.size.map { "\($0)" } ?? "").monospacedDigit() }.width(70)
                TableColumn("Symbol") { row in
                    if row.name.isEmpty {
                        Text("sub_\(String(row.address, radix: 16))").mono().foregroundStyle(.tertiary)
                    } else {
                        Text(demangle ? row.demangled : row.name).mono()
                    }
                }
            }
            CountBar(shown: rows.count, total: analysis.functions.count, noun: "functions", note: "\(named) named")
        }
        .searchable(text: $query, prompt: "Filter functions")
    }
}

// MARK: - Code signature

struct SignaturePane: View {
    let analysis: Analysis

    var body: some View {
        if let error = analysis.signatureError {
            ContentUnavailableView("Invalid code signature", systemImage: "xmark.seal", description: Text(error))
        } else if let signature = analysis.signature {
            Form {
                Section("Signature") {
                    LabeledContent("Kind", value: signature.isAdHoc ? "Ad-hoc" : "Certificate-signed")
                    LabeledContent("Size", value: Fmt.bytes(signature.length))
                    LabeledContent("CMS signature", value: signature.cmsSignatureSize.map { $0 > 0 ? Fmt.bytes($0) : "empty" } ?? "none")
                    if let size = signature.requirementsSize { LabeledContent("Requirements", value: Fmt.bytes(size)) }
                    if let size = signature.derEntitlementsSize { LabeledContent("DER entitlements", value: Fmt.bytes(size)) }
                }
                ForEach(signature.codeDirectories) { cd in
                    Section(cd.slot == 0 ? "Code Directory" : "Alternate Code Directory (\(cd.hashTypeName))") {
                        ForEach(cd.fields) { field in
                            LabeledContent(field.key) { Text(field.value).mono() }
                        }
                    }
                }
                Section("Blobs") {
                    ForEach(signature.blobs) { blob in
                        LabeledContent(blob.slotName) {
                            Text("\(Fmt.hex(blob.magic, width: 8))  @\(Fmt.hex(blob.offset))  \(blob.length) bytes").mono()
                        }
                    }
                }
                if let entitlements = signature.entitlements {
                    Section("Entitlements") {
                        Text(entitlements).mono(size: 11)
                    }
                }
            }
            .formStyle(.grouped)
            .textSelection(.enabled)
        } else {
            ContentUnavailableView("Not signed", systemImage: "seal",
                                   description: Text("This image has no LC_CODE_SIGNATURE load command."))
        }
    }
}

// MARK: - Hex

struct HexView: View {
    let bytes: ArraySlice<UInt8>
    let baseAddress: UInt64
    var scrollTarget: Binding<Int?>?

    var body: some View {
        let lineCount = (bytes.count + 15) / 16
        let digits = max(8, String(baseAddress &+ UInt64(bytes.count), radix: 16).count)
        ScrollViewReader { proxy in
            List(0..<lineCount, id: \.self) { line in
                let start = bytes.startIndex + line * 16
                Text(HexDump.line(bytes[start..<min(start + 16, bytes.endIndex)], address: baseAddress &+ UInt64(line * 16),
                                  addressDigits: digits))
                    .mono()
                    .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 16)
            .onChange(of: scrollTarget?.wrappedValue) { _, line in
                if let line { proxy.scrollTo(min(line, max(0, lineCount - 1)), anchor: .top) }
            }
        }
    }
}

struct HexPane: View {
    let image: MachOImage
    @State private var goTo = ""
    @State private var targetLine: Int?
    @State private var invalid = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Offsets are relative to the start of this image (\(Fmt.bytes(image.size))).")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                TextField("Go to offset or address", text: $goTo)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .mono()
                    .onSubmit(jump)
                    .foregroundStyle(invalid ? .red : .primary)
                Button("Go", action: jump)
            }
            .padding(8)
            Divider()
            HexView(bytes: image.reader.allBytes, baseAddress: 0, scrollTarget: $targetLine)
        }
    }

    /// Accepts a file offset, or a VM address that maps into the file.
    private func jump() {
        let text = goTo.trimmingCharacters(in: .whitespaces).lowercased()
        let value = text.hasPrefix("0x") ? UInt64(text.dropFirst(2), radix: 16) : UInt64(text) ?? UInt64(text, radix: 16)
        guard let value else {
            invalid = true
            return
        }
        let offset = value < UInt64(image.size) ? Int(value) : image.fileOffset(forAddress: value)
        invalid = offset == nil
        if let offset { targetLine = offset / 16 }
    }
}

import Foundation
import MachOParser

// MARK: - Options

struct Options {
    var command = "summary"
    var path: String?
    var arch: String?
    var filter: String?
    var demangle = false
    var scope = "all"
    var minLength = 4
    var offset: Int?
    var length = 256
    var section: String?
    var limit: Int?
    var color = isatty(STDOUT_FILENO) != 0 && ProcessInfo.processInfo.environment["NO_COLOR"] == nil
}

let commands: [(String, String)] = [
    ("summary", "Overview of the file and every architecture (default)"),
    ("header", "Mach header fields"),
    ("loads", "All load commands with decoded fields"),
    ("segments", "Segments and their sections"),
    ("libs", "Linked dynamic libraries, rpaths and install name"),
    ("symbols", "Symbol table (nm-style)"),
    ("exports", "Exported symbols from the dyld export trie"),
    ("imports", "Imported symbols (chained fixups, or undefined symbols)"),
    ("strings", "C strings from string-literal sections"),
    ("functions", "Function start addresses (LC_FUNCTION_STARTS)"),
    ("linkedit", "Regions of __LINKEDIT, with padding and unclaimed bytes"),
    ("signature", "Code signature: code directories, entitlements"),
    ("hexdump", "Hex dump of a file range or a section"),
]

func usage() -> Never {
    print("""
    binspect — Mach-O file inspector

    USAGE: binspect [command] <file> [options]

    COMMANDS:
    \(commands.map { "  " + $0.0.padding(toLength: 11, withPad: " ", startingAt: 0) + $0.1 }.joined(separator: "\n"))

    OPTIONS:
      -a, --arch <name>        Pick a slice of a universal binary (e.g. arm64, x86_64)
      -f, --filter <text>      Only show rows containing text (case-insensitive)
      -C, --demangle           Demangle Swift and C++ symbol names
          --defined            symbols: only defined symbols
          --undefined          symbols: only undefined (imported) symbols
          --external           symbols: only external symbols
          --debug              symbols: only debugging (STAB) entries
      -n, --min <n>            strings: minimum length (default 4)
      -s, --section <seg,sect> hexdump: dump a section, e.g. __TEXT,__text
      -o, --offset <n>         hexdump: start offset in the slice (decimal or 0x hex)
      -l, --length <n>         hexdump: number of bytes (default 256)
          --limit <n>          Stop after n rows
          --no-color           Disable ANSI colors
      -h, --help               Show this help
    """)
    exit(0)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("binspect: \(message)\n".utf8))
    exit(1)
}

func parseNumber(_ s: String) -> Int? {
    if s.lowercased().hasPrefix("0x") { return Int(s.dropFirst(2), radix: 16) }
    return Int(s)
}

func number(_ s: String, _ flag: String) -> Int {
    guard let n = parseNumber(s), n >= 0 else { fail("invalid value '\(s)' for \(flag)") }
    return n
}

func parseOptions() -> Options {
    var options = Options()
    var args = Array(CommandLine.arguments.dropFirst())
    if args.isEmpty { usage() }
    if let first = args.first, commands.contains(where: { $0.0 == first }) {
        options.command = first
        args.removeFirst()
    }
    var i = 0
    func value(_ flag: String) -> String {
        i += 1
        guard i < args.count else { fail("\(flag) requires a value") }
        return args[i]
    }
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "-h", "--help": usage()
        case "-a", "--arch": options.arch = value(arg)
        case "-f", "--filter": options.filter = value(arg).lowercased()
        case "-C", "--demangle": options.demangle = true
        case "--defined", "--undefined", "--external", "--debug": options.scope = String(arg.dropFirst(2))
        case "-n", "--min": options.minLength = number(value(arg), arg)
        case "-s", "--section": options.section = value(arg)
        case "-o", "--offset": options.offset = number(value(arg), arg)
        case "-l", "--length": options.length = number(value(arg), arg)
        case "--limit": options.limit = number(value(arg), arg)
        case "--no-color": options.color = false
        default:
            if arg.hasPrefix("-") { fail("unknown option \(arg) (see --help)") }
            if options.path != nil { fail("unexpected argument \(arg)") }
            options.path = arg
        }
        i += 1
    }
    return options
}

// MARK: - Output helpers

struct Style {
    let enabled: Bool
    private func wrap(_ code: String, _ s: String) -> String { enabled ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
    func bold(_ s: String) -> String { wrap("1", s) }
    func dim(_ s: String) -> String { wrap("2", s) }
    func cyan(_ s: String) -> String { wrap("36", s) }
    func green(_ s: String) -> String { wrap("32", s) }
    func yellow(_ s: String) -> String { wrap("33", s) }
    func magenta(_ s: String) -> String { wrap("35", s) }
    func red(_ s: String) -> String { wrap("31", s) }
}

let options = parseOptions()
let style = Style(enabled: options.color)

func heading(_ title: String) {
    print("\n" + style.bold(style.cyan("── \(title) " + String(repeating: "─", count: max(4, 60 - title.count)))))
}

func keyValues(_ fields: [(String, String)], indent: String = "  ") {
    let width = fields.map(\.0.count).max() ?? 0
    for (key, value) in fields {
        print(indent + style.dim(key.padding(toLength: width, withPad: " ", startingAt: 0)) + "  " + value)
    }
}

/// Prints aligned columns; the last column is never padded. A `Cell` may be colored after padding.
struct Cell {
    let text: String
    var color: ((String) -> String)?
    init(_ text: String, _ color: ((String) -> String)? = nil) {
        self.text = text
        self.color = color
    }
}

func table(_ headers: [String], _ rows: [[Cell]], rightAligned: Set<Int> = []) {
    guard !rows.isEmpty else {
        print(style.dim("  (none)"))
        return
    }
    var widths = headers.map(\.count)
    for row in rows { for (i, cell) in row.enumerated() where i < widths.count { widths[i] = max(widths[i], cell.text.count) } }
    func pad(_ s: String, _ i: Int) -> String {
        if i == widths.count - 1 { return s }
        let fill = String(repeating: " ", count: max(0, widths[i] - s.count))
        return rightAligned.contains(i) ? fill + s : s + fill
    }
    print("  " + style.bold(headers.enumerated().map { pad($0.element, $0.offset) }.joined(separator: "  ")))
    for row in rows {
        print("  " + row.enumerated().map { i, cell in
            let padded = pad(cell.text, i)
            return cell.color?(padded) ?? padded
        }.joined(separator: "  "))
    }
}

func matches(_ texts: String...) -> Bool {
    guard let filter = options.filter else { return true }
    return texts.contains { $0.lowercased().contains(filter) }
}

func limited<T>(_ rows: [T]) -> [T] {
    guard let limit = options.limit, rows.count > limit else { return rows }
    return Array(rows.prefix(limit))
}

func displayName(_ name: String) -> String { options.demangle ? Demangler.demangle(name) : name }

// MARK: - Commands

func printSummary(_ image: MachOImage, file: BinaryFile) {
    let h = image.header
    var fields: [(String, String)] = [
        ("Type", "\(h.fileTypeName) (\(h.fileTypeDescription))"),
        ("CPU", h.cpuName + (CPU.subtypeCapabilities(type: h.cpuType, subtype: h.cpuSubtype).map { ", \($0)" } ?? "")),
        ("Flags", h.flagNames.joined(separator: " ")),
        ("Size", Fmt.bytes(image.size)),
    ]
    if let uuid = image.uuid { fields.append(("UUID", uuid.uuidString)) }
    if let platform = image.platformDescription { fields.append(("Platform", platform)) }
    if let tools = image.buildVersion?.tools, !tools.isEmpty {
        fields.append(("Built with", tools.map { "\($0.name) \($0.version)" }.joined(separator: ", ")))
    }
    if let source = image.sourceVersion, source.raw != 0 { fields.append(("Source version", source.description)) }
    if let installName = image.installName { fields.append(("Install name", installName)) }
    if let entry = image.entryPoint { fields.append(("Entry point", Fmt.hex(entry))) }
    if let dylinker = image.dylinker { fields.append(("Dynamic linker", dylinker)) }
    fields.append(("Load commands", "\(image.loadCommands.count) (\(h.commandsSize) bytes)"))
    fields.append(("Segments", image.segments.map { $0.name.isEmpty ? "<unnamed>" : $0.name }.joined(separator: ", ")))
    fields.append(("Sections", "\(image.sections.count)"))
    let libraries = image.linkedLibraries
    if !libraries.isEmpty { fields.append(("Libraries", "\(libraries.count): " + libraries.map(\.shortName).joined(separator: ", "))) }
    let defined = image.symbols.filter { $0.isDefined && !$0.isDebug }.count
    let undefined = image.symbols.filter { $0.kind == .undefined }.count
    let debug = image.symbols.filter(\.isDebug).count
    fields.append(("Symbols", "\(image.symbols.count) (\(defined) defined, \(undefined) undefined, \(debug) debug)"))
    if let exports = try? image.exports(), !exports.isEmpty { fields.append(("Exports", "\(exports.count)")) }
    if let starts = try? image.functionStarts(), !starts.isEmpty { fields.append(("Functions", "\(starts.count)")) }
    if image.isEncrypted { fields.append(("Encrypted", style.red("yes"))) }
    switch Result(catching: { try image.codeSignature() }) {
    case let .success(signature?):
        if let cd = signature.codeDirectories.first {
            var text = "\(cd.identifier) — \(signature.isAdHoc ? "ad-hoc" : "signed")"
            if let team = cd.teamID { text += ", team \(team)" }
            if cd.flags & 0x10000 != 0 { text += ", hardened runtime" }
            fields.append(("Signature", text))
        }
    case .success(nil): fields.append(("Signature", style.dim("unsigned")))
    case let .failure(error): fields.append(("Signature", style.red("invalid: \(error)")))
    }
    keyValues(fields)
    printWarnings(image)
}

func printWarnings(_ image: MachOImage) {
    for warning in image.warnings { print("  " + style.yellow("warning: ") + warning) }
}

func printHeader(_ image: MachOImage) {
    keyValues(image.header.fields.map { ($0.key, $0.value) })
}

func printLoadCommands(_ image: MachOImage) {
    for command in limited(image.loadCommands) where matches(command.name, command.summary) {
        print("  " + style.bold(style.green("[\(command.index)] \(command.name)")) + "  " + style.dim(command.summary))
        keyValues(command.fields.dropFirst(1).map { ($0.key, $0.value) }, indent: "      ")
    }
    printWarnings(image)
}

func printSegments(_ image: MachOImage) {
    for segment in image.segments where matches(segment.name) || segment.sections.contains(where: { matches($0.name) }) {
        print("  " + style.bold(style.green(segment.name.isEmpty ? "<unnamed>" : segment.name))
            + "  vm \(Fmt.hex(segment.vmAddress, width: 9))–\(Fmt.hex(segment.vmAddress &+ segment.vmSize, width: 9))"
            + "  file \(Fmt.hex(segment.fileOffset))+\(Fmt.hex(segment.fileSize))"
            + "  " + style.magenta("\(Fmt.protection(segment.initialProtection))/\(Fmt.protection(segment.maxProtection))"))
        let rows = segment.sections.map { s -> [Cell] in
            [Cell(s.name, style.cyan), Cell(Fmt.hex(s.address, width: 9)), Cell(Fmt.hex(s.size)), Cell(s.isZeroFill ? "—" : Fmt.hex(s.offset)),
             Cell("2^\(s.alignment)"), Cell(([s.typeName] + s.attributeNames).joined(separator: " "), style.dim)]
        }
        if !rows.isEmpty { table(["section", "address", "size", "offset", "align", "type"], rows) }
        print()
    }
}

func printLibraries(_ image: MachOImage) {
    if let installName = image.installName { keyValues([("Install name", installName)]) }
    var rows: [[Cell]] = []
    for (i, lib) in image.linkedLibraries.enumerated() where matches(lib.path) {
        var kindColor: ((String) -> String)?
        if lib.kind != "load" { kindColor = { style.yellow($0) } }
        rows.append([Cell("\(i + 1)"), Cell(lib.kind, kindColor), Cell(lib.currentVersion.description),
                     Cell(lib.compatibilityVersion.description), Cell(lib.path, style.cyan)])
    }
    table(["#", "kind", "current", "compat", "path"], rows, rightAligned: [0])
    let rpaths = image.rpaths
    if !rpaths.isEmpty {
        print()
        keyValues(rpaths.map { ("rpath", $0) })
    }
}

func printSymbols(_ image: MachOImage) {
    let selected = image.symbols.filter { symbol in
        switch options.scope {
        case "defined": return symbol.isDefined && !symbol.isDebug
        case "undefined": return symbol.kind == .undefined
        case "external": return symbol.isExternal
        case "debug": return symbol.isDebug
        default: return true
        }
    }
    let rows = limited(selected.compactMap { symbol -> [Cell]? in
        let name = displayName(symbol.name)
        let location = image.location(of: symbol)
        guard matches(name, symbol.name, location) else { return nil }
        let type = image.nmType(for: symbol)
        let value = symbol.kind == .undefined ? String(repeating: " ", count: 18) : Fmt.hex(symbol.value, width: 16)
        return [Cell(value, style.dim), Cell(type, type == "U" ? style.yellow : style.green), Cell(location, style.cyan), Cell(name)]
    })
    table(["value", "t", "section / library", "name"], rows)
    print(style.dim("\n  \(rows.count) of \(image.symbols.count) symbols"))
}

func printExports(_ image: MachOImage) {
    do {
        let base = image.imageBase
        let rows = limited(try image.exports().compactMap { e -> [Cell]? in
            let name = displayName(e.name)
            guard matches(name, e.name) else { return nil }
            let target: String
            if e.isReexport {
                target = "→ \(image.libraryName(forOrdinal: e.reexportOrdinal ?? 0))" + (e.reexportName.map { " (\($0))" } ?? "")
            } else {
                target = Fmt.hex(e.flags & 0x3 == 2 ? e.offset : base &+ e.offset, width: 16)
            }
            return [Cell(target, style.dim), Cell(([e.kindName] + e.attributeNames).joined(separator: ","), style.green), Cell(name)]
        })
        table(["address", "kind", "name"], rows)
        print(style.dim("\n  \(rows.count) exports"))
    } catch {
        print(style.red("  export trie: \(error)"))
    }
}

func printImports(_ image: MachOImage) {
    do {
        if let fixups = try image.chainedFixups() {
            keyValues([("Format", fixups.importsFormatName), ("Fixup version", "\(fixups.version)")])
            for start in fixups.segments {
                let name = start.segmentIndex < image.segments.count ? image.segments[start.segmentIndex].name : "segment \(start.segmentIndex)"
                keyValues([(name, "\(start.pointerFormatName), \(start.pageCount) pages of \(start.pageSize)")])
            }
            print()
            let rows = limited(fixups.imports.compactMap { imp -> [Cell]? in
                let name = displayName(imp.name)
                let library = image.libraryName(forOrdinal: imp.libraryOrdinal)
                guard matches(name, imp.name, library) else { return nil }
                return [Cell("\(imp.index)"), Cell(library, style.cyan), Cell(imp.isWeak ? "weak" : "", style.yellow),
                        Cell(imp.addend == 0 ? "" : "+\(imp.addend)"), Cell(name)]
            })
            table(["#", "library", "", "addend", "name"], rows, rightAligned: [0])
            print(style.dim("\n  \(rows.count) imports"))
            return
        }
    } catch {
        print(style.red("  chained fixups: \(error)"))
    }
    let rows = limited(image.symbols.filter { $0.kind == .undefined && $0.isExternal }.compactMap { symbol -> [Cell]? in
        let name = displayName(symbol.name)
        let library = image.libraryName(for: symbol) ?? "<flat namespace>"
        guard matches(name, symbol.name, library) else { return nil }
        return [Cell(library, style.cyan), Cell(symbol.isWeakReference ? "weak" : "", style.yellow), Cell(name)]
    })
    table(["library", "", "name"], rows)
    print(style.dim("\n  \(rows.count) undefined symbols"))
}

func printStrings(_ image: MachOImage) {
    let rows = limited(image.cStrings(minimumLength: options.minLength).filter { matches($0.value) }.map {
        [Cell(Fmt.hex($0.address, width: 9), style.dim), Cell($0.section, style.cyan), Cell(Fmt.escaped($0.value))]
    })
    table(["address", "section", "string"], rows)
    print(style.dim("\n  \(rows.count) strings"))
}

func printFunctions(_ image: MachOImage) {
    do {
        var names: [UInt64: String] = [:]
        for symbol in image.symbols where symbol.kind == .section && names[symbol.value] == nil {
            names[symbol.value] = symbol.name
        }
        let starts = try image.functionStarts()
        let rows = limited(starts.compactMap { address -> [Cell]? in
            let name = names[address].map(displayName) ?? ""
            guard matches(name, Fmt.hex(address)) else { return nil }
            return [Cell(Fmt.hex(address, width: 9), style.dim), Cell(name)]
        })
        table(["address", "symbol"], rows)
        print(style.dim("\n  \(rows.count) of \(starts.count) function starts"))
    } catch {
        print(style.red("  function starts: \(error)"))
    }
}

func printLinkedit(_ image: MachOImage) {
    let regions = image.linkeditRegions()
    let rows = limited(regions.compactMap { r -> [Cell]? in
        let command = r.commandIndex.flatMap { i in image.loadCommands.first { $0.index == i } }
        let origin = command.map { "\($0.name) \(r.source ?? "")" } ?? ""
        guard matches(r.name, origin) else { return nil }
        let color: (String) -> String = switch r.kind {
        case .data: { $0 }
        case .padding: style.dim
        case .unclaimed: style.yellow
        }
        let note = r.problems.isEmpty ? "" : "  ⚠ " + r.problems.joined(separator: "; ")
        return [Cell(Fmt.hex(r.range.lowerBound)), Cell(Fmt.hex(r.range.upperBound)), Cell("\(r.size)"),
                Cell(r.name, color), Cell(origin + note, r.problems.isEmpty ? style.dim : style.yellow)]
    })
    table(["start", "end", "size", "region", "source"], rows, rightAligned: [2])
}

func printSignature(_ image: MachOImage) {
    let signature: CodeSignature
    do {
        guard let s = try image.codeSignature() else {
            print(style.dim("  not signed"))
            return
        }
        signature = s
    } catch {
        print(style.red("  invalid code signature: \(error)"))
        return
    }
    keyValues([
        ("Kind", signature.isAdHoc ? "ad-hoc" : "certificate-signed"),
        ("Size", Fmt.bytes(signature.length)),
        ("CMS signature", signature.cmsSignatureSize.map { $0 > 0 ? Fmt.bytes($0) : "empty" } ?? "none"),
    ])
    print()
    table(["slot", "offset", "length", "magic"], signature.blobs.map {
        [Cell($0.slotName, style.cyan), Cell(Fmt.hex($0.offset)), Cell("\($0.length)"), Cell(Fmt.hex($0.magic, width: 8), style.dim)]
    })
    for cd in signature.codeDirectories {
        print("\n  " + style.bold(style.green(cd.slot == 0 ? "CodeDirectory" : "Alternate CodeDirectory")))
        keyValues(cd.fields.map { ($0.key, $0.value) }, indent: "    ")
    }
    if let entitlements = signature.entitlements {
        print("\n  " + style.bold(style.green("Entitlements")))
        for line in entitlements.split(separator: "\n") { print("    " + line) }
    }
}

func printHexDump(_ image: MachOImage) {
    let reader = image.reader
    var start = options.offset ?? 0
    var length = options.length
    var address = UInt64(start)
    if let spec = options.section {
        let parts = spec.split(separator: ",", maxSplits: 1).map(String.init)
        let found = image.sections.first {
            parts.count == 2 ? ($0.segmentName == parts[0] && $0.name == parts[1]) : $0.name == parts[0]
        }
        guard let section = found else { fail("no section named \(spec)") }
        guard !section.isZeroFill else { fail("\(section.qualifiedName) is zero-fill and has no file contents") }
        start = Int(section.offset) + (options.offset ?? 0)
        address = section.address &+ UInt64(options.offset ?? 0)
        length = min(options.length, Int(section.size) - (options.offset ?? 0))
    }
    length = max(0, min(length, reader.count - start))
    guard let bytes = try? reader.bytes(start, length) else { fail("offset \(Fmt.hex(start)) is outside the image (\(Fmt.hex(reader.count)) bytes)") }
    for line in HexDump.lines(bytes, address: address) {
        print("  " + line)
    }
}

// MARK: - Main

guard let path = options.path else { fail("no input file (see --help)") }
let file: BinaryFile
do {
    var url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    var isDirectory: ObjCBool = false
    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
        guard let executable = Bundle(url: url)?.executableURL else { fail("\(path) is a directory, not a bundle with an executable") }
        url = executable
    }
    file = try BinaryFile(contentsOf: url)
} catch {
    fail("\(path): \(error)")
}

// Choose slices.
var slices = file.slices
if let arch = options.arch {
    slices = slices.filter { $0.archName == arch }
    if slices.isEmpty { fail("no \(arch) slice; available: \(file.slices.map(\.archName).joined(separator: ", "))") }
} else if options.command != "summary", slices.count > 1 {
    let preferred = slices.first { $0.archName == CPU.hostName }
        ?? slices.first { $0.archName.hasPrefix(CPU.hostName) } ?? slices[0]
    slices = [preferred]
    FileHandle.standardError.write(Data(style.dim("(showing \(preferred.archName) slice; use --arch to choose: \(file.slices.map(\.archName).joined(separator: ", ")))\n").utf8))
}

if options.command == "summary" {
    keyValues([("File", file.path), ("Size", Fmt.bytes(file.size)), ("Format", file.formatDescription)], indent: "")
    if case .universal = file.format {
        table(["#", "arch", "offset", "size", "align"], file.slices.map {
            [Cell("\($0.index)"), Cell($0.archName, style.green), Cell(Fmt.hex($0.offset)), Cell(Fmt.bytes($0.size)),
             Cell("2^\($0.arch?.alignment ?? 0)")]
        }, rightAligned: [0])
    }
}

for slice in slices {
    var images: [(String, MachOImage)] = []
    switch slice.content {
    case let .machO(image):
        images.append((slices.count > 1 || file.slices.count > 1 ? slice.archName : "", image))
    case let .archive(archive):
        if options.command == "summary" {
            heading("archive (\(slice.archName))")
            table(["#", "member", "size", "contents"], archive.members.map { m in
                let contents = m.isSymbolTable ? "symbol table"
                    : m.image.map { "\($0.header.cpuName) \($0.header.fileTypeName.lowercased())" }
                    ?? m.error.map { "error: \($0)" } ?? "data"
                return [Cell("\(m.index)"), Cell(m.name, style.cyan), Cell(Fmt.bytes(m.size)), Cell(contents, style.dim)]
            }, rightAligned: [0])
            continue
        }
        images += archive.members.compactMap { m in m.image.map { (m.name, $0) } }
    case let .failed(error):
        heading(slice.archName)
        print(style.red("  error: \(error)"))
        continue
    }
    for (label, image) in images {
        if !label.isEmpty || options.command == "summary" {
            heading(label.isEmpty ? image.header.cpuName : label)
        }
        switch options.command {
        case "summary": printSummary(image, file: file)
        case "header": printHeader(image)
        case "loads": printLoadCommands(image)
        case "segments": printSegments(image)
        case "libs": printLibraries(image)
        case "symbols": printSymbols(image)
        case "exports": printExports(image)
        case "imports": printImports(image)
        case "strings": printStrings(image)
        case "functions": printFunctions(image)
        case "linkedit": printLinkedit(image)
        case "signature": printSignature(image)
        case "hexdump": printHexDump(image)
        default: usage()
        }
    }
}

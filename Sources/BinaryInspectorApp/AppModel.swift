import AppKit
import MachOParser
import Observation
import SwiftUI

/// One inspectable image: a thin file, a slice of a universal binary, or an archive member.
struct Target: Identifiable, Sendable {
    let id: Int
    let label: String
    let image: MachOImage

    static func make(from file: BinaryFile) -> [Target] {
        var targets: [Target] = []
        for slice in file.slices {
            switch slice.content {
            case let .machO(image):
                targets.append(Target(id: targets.count, label: slice.archName, image: image))
            case let .archive(archive):
                for member in archive.members {
                    guard let image = member.image else { continue }
                    let prefix = file.slices.count > 1 ? "\(slice.archName) › " : ""
                    targets.append(Target(id: targets.count, label: prefix + member.name, image: image))
                }
            case .failed:
                continue
            }
        }
        return targets
    }
}

enum Pane: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case loadCommands = "Load Commands"
    case segments = "Segments"
    case sections = "Sections"
    case symbols = "Symbols"
    case libraries = "Libraries"
    case exports = "Exports"
    case imports = "Imports"
    case strings = "Strings"
    case functions = "Functions"
    case signature = "Code Signature"
    case hex = "Hex"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .overview: "info.circle"
        case .loadCommands: "list.bullet.rectangle"
        case .segments: "square.stack.3d.up"
        case .sections: "square.split.2x2"
        case .symbols: "textformat.abc"
        case .libraries: "books.vertical"
        case .exports: "arrow.up.forward.square"
        case .imports: "arrow.down.backward.square"
        case .strings: "quote.opening"
        case .functions: "function"
        case .signature: "signature"
        case .hex: "number"
        }
    }
}

@Observable
@MainActor
final class AppModel {
    var file: BinaryFile?
    var targets: [Target] = []
    var selectedTargetID: Target.ID?
    var analysis: Analysis?
    var pane: Pane? = .overview
    var isLoading = false
    var errorMessage: String?
    var demangle = true

    private var cache: [Target.ID: Analysis] = [:]

    var selectedTarget: Target? { targets.first { $0.id == selectedTargetID } }

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open a Mach-O binary"
        panel.message = "Choose an executable, dylib, object file, static library, app or framework."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL) {
        let resolved = Self.resolveBundle(url)
        isLoading = true
        errorMessage = nil
        Task {
            defer { isLoading = false }
            do {
                let file = try await Task.detached(priority: .userInitiated) { try BinaryFile(contentsOf: resolved) }.value
                let targets = Target.make(from: file)
                self.file = file
                self.targets = targets
                cache = [:]
                analysis = nil
                if targets.isEmpty {
                    errorMessage = "No readable Mach-O images in \(resolved.lastPathComponent)."
                    return
                }
                let host = CPU.hostName
                selectedTargetID = (targets.first { $0.label == host } ?? targets.first { $0.label.hasPrefix(host) } ?? targets[0]).id
                NSDocumentController.shared.noteNewRecentDocumentURL(resolved)
                await loadAnalysis()
            } catch {
                self.file = nil
                targets = []
                analysis = nil
                errorMessage = "\(resolved.lastPathComponent): \(error)"
            }
        }
    }

    func select(_ id: Target.ID?) {
        selectedTargetID = id
        Task { await loadAnalysis() }
    }

    private func loadAnalysis() async {
        guard let target = selectedTarget else {
            analysis = nil
            return
        }
        if let cached = cache[target.id] {
            analysis = cached
            return
        }
        let image = target.image
        let result = await Task.detached(priority: .userInitiated) { Analysis(image: image) }.value
        cache[target.id] = result
        if selectedTargetID == target.id { analysis = result }
    }

    /// Opening an .app or .framework inspects its main executable.
    static func resolveBundle(_ url: URL) -> URL {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let executable = Bundle(url: url)?.executableURL else { return url }
        return executable
    }
}

// MARK: - Precomputed tables

struct SymbolRow: Identifiable, Sendable {
    let id: Int
    let name: String
    let demangled: String
    let value: UInt64
    let valueText: String
    let type: String
    let kind: String
    let location: String
    let attributes: String
    let isDefined: Bool
    let isUndefined: Bool
    let isExternal: Bool
    let isDebug: Bool
}

struct ExportRow: Identifiable, Sendable {
    let id: String
    let name: String
    let demangled: String
    let address: UInt64
    let addressText: String
    let kind: String
}

struct ImportRow: Identifiable, Sendable {
    let id: Int
    let name: String
    let demangled: String
    let library: String
    let weak: Bool
    let addend: Int64
}

struct FunctionRow: Identifiable, Sendable {
    let id: Int
    let address: UInt64
    let size: UInt64?
    let name: String
    let demangled: String
}

/// Everything the views need for one image, computed once off the main thread.
struct Analysis: Sendable {
    let image: MachOImage
    let symbols: [SymbolRow]
    let exports: [ExportRow]
    let exportsError: String?
    let imports: [ImportRow]
    let importsSource: String
    let importsError: String?
    let chainedFixups: ChainedFixups?
    let strings: [StringEntry]
    let functions: [FunctionRow]
    let functionsError: String?
    let signature: CodeSignature?
    let signatureError: String?

    init(image: MachOImage) {
        self.image = image

        symbols = image.symbols.map { s in
            SymbolRow(id: s.index, name: s.name, demangled: Demangler.demangle(s.name), value: s.value,
                      valueText: s.kind == .undefined ? "" : Fmt.hex(s.value, width: 16), type: image.nmType(for: s),
                      kind: s.stabName ?? s.kind.rawValue, location: image.location(of: s),
                      attributes: s.attributeNames.joined(separator: ", "), isDefined: s.isDefined && !s.isDebug,
                      isUndefined: s.kind == .undefined, isExternal: s.isExternal, isDebug: s.isDebug)
        }

        do {
            let base = image.imageBase
            exports = try image.exports().map { e in
                let address = e.flags & 0x3 == 2 ? e.offset : base &+ e.offset
                let text = e.isReexport
                    ? "→ " + image.libraryName(forOrdinal: e.reexportOrdinal ?? 0) + (e.reexportName.map { " (\($0))" } ?? "")
                    : Fmt.hex(address, width: 16)
                return ExportRow(id: e.name, name: e.name, demangled: Demangler.demangle(e.name), address: address,
                                 addressText: text, kind: ([e.kindName] + e.attributeNames).joined(separator: ", "))
            }
            exportsError = nil
        } catch {
            exports = []
            exportsError = "\(error)"
        }

        var fixups: ChainedFixups?
        var importsError: String?
        do { fixups = try image.chainedFixups() } catch { importsError = "\(error)" }
        chainedFixups = fixups
        self.importsError = importsError
        if let fixups {
            importsSource = "Chained fixups (\(fixups.importsFormatName))"
            imports = fixups.imports.map {
                ImportRow(id: $0.index, name: $0.name, demangled: Demangler.demangle($0.name),
                          library: image.libraryName(forOrdinal: $0.libraryOrdinal), weak: $0.isWeak, addend: $0.addend)
            }
        } else {
            importsSource = "Undefined external symbols"
            imports = image.symbols.filter { $0.kind == .undefined && $0.isExternal }.map {
                ImportRow(id: $0.index, name: $0.name, demangled: Demangler.demangle($0.name),
                          library: image.libraryName(for: $0) ?? "<flat namespace>", weak: $0.isWeakReference, addend: 0)
            }
        }

        strings = image.cStrings(minimumLength: 1)

        do {
            var names: [UInt64: String] = [:]
            for s in image.symbols where s.kind == .section && names[s.value] == nil { names[s.value] = s.name }
            let starts = try image.functionStarts()
            let textEnd = image.sections.first { $0.segmentName == "__TEXT" && $0.name == "__text" }.map { $0.address &+ $0.size }
            functions = starts.enumerated().map { i, address in
                let next = i + 1 < starts.count ? starts[i + 1] : textEnd
                let name = names[address] ?? ""
                return FunctionRow(id: i, address: address, size: next.map { $0 &- address }, name: name,
                                   demangled: Demangler.demangle(name))
            }
            functionsError = nil
        } catch {
            functions = []
            functionsError = "\(error)"
        }

        do {
            signature = try image.codeSignature()
            signatureError = nil
        } catch {
            signature = nil
            signatureError = "\(error)"
        }
    }
}

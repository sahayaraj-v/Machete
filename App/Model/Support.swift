import Foundation
import MachOParser

enum Formatters {
    /// "4 KB" (ByteCountFormatter, file style).
    static func size<T: BinaryInteger>(_ count: T) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: count), countStyle: .file)
    }

    /// "4,096 bytes", for tooltips and VoiceOver.
    static func exactBytes<T: BinaryInteger>(_ count: T) -> String {
        let n = Int64(clamping: count)
        return "\(n.formatted(.number.grouping(.automatic))) \(n == 1 ? "byte" : "bytes")"
    }

    static func hex<T: BinaryInteger>(_ value: T, width: Int = 8) -> String { Fmt.hex(value, width: width) }
}

/// Plain-language wording for parse and file errors. Never shows raw error codes.
struct FriendlyError: Error, Sendable, Equatable {
    let title: String
    let message: String

    init(title: String, message: String) {
        self.title = title
        self.message = message
    }

    init(_ error: Error) {
        switch error {
        case let error as MachOError:
            switch error {
            case .unrecognizedFormat:
                self.init(title: "This file isn't a Mach-O binary",
                          message: "Binary Inspector opens executables, libraries, object files, kernel extensions, dSYM files and app bundles.")
            case .outOfBounds:
                self.init(title: "This file is damaged or incomplete",
                          message: "Part of the file points past its end. The file may be truncated or corrupted.")
            case let .malformed(detail):
                self.init(title: "This file is damaged",
                          message: "Part of the file couldn't be decoded: \(detail.prefix(1).uppercased() + detail.dropFirst()).")
            case .io:
                self.init(title: "The file couldn't be read",
                          message: "Check that the file still exists and that you have permission to read it.")
            }
        case let error as FriendlyError:
            self = error
        case let error as CocoaError where error.code == .fileReadNoPermission:
            self.init(title: "You don't have permission to read this file", message: "Ask the file's owner for access, then try again.")
        case let error as CocoaError where error.code == .fileReadNoSuchFile:
            self.init(title: "The file couldn't be found", message: "It may have been moved or deleted.")
        default:
            self.init(title: "The file couldn't be opened", message: "Something unexpected went wrong while reading it.")
        }
    }
}

// MARK: - Export

/// The data written by Export: a node with its fields, rows and child nodes.
struct ExportNode: Codable, Sendable {
    var title: String
    var fields: [String: String]?
    var rows: [ExportRow]?
    var children: [ExportNode]?
}

struct ExportRow: Codable, Sendable {
    var name: String
    var demangledName: String?
    var address: String?
    var offset: String?
    var size: UInt64?
    var type: String?
    var detail: String?

    init(_ row: Row, spec: TableSpec) {
        name = row.name
        demangledName = row.demangled
        address = row.address.map { Fmt.hex($0, width: 16) }
        offset = row.offset.map { Fmt.hex($0) }
        size = row.size
        type = row.type.isEmpty ? nil : row.type
        detail = row.detail.isEmpty ? nil : row.detail
    }
}

enum ExportFormat {
    static func json(_ node: ExportNode) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(node)
    }

    static func text(_ node: ExportNode) -> String {
        var out = ""
        write(node, depth: 0, to: &out)
        return out
    }

    private static func write(_ node: ExportNode, depth: Int, to out: inout String) {
        let indent = String(repeating: "  ", count: depth)
        out += "\(indent)\(node.title)\n\(indent)\(String(repeating: depth == 0 ? "=" : "-", count: node.title.count))\n"
        if let fields = node.fields, !fields.isEmpty {
            let width = fields.keys.map(\.count).max() ?? 0
            for key in fields.keys.sorted() {
                out += "\(indent)\(key.padding(toLength: width, withPad: " ", startingAt: 0))  \(fields[key] ?? "")\n"
            }
        }
        if let rows = node.rows, !rows.isEmpty {
            for row in rows {
                let parts = [row.address, row.offset, row.size.map { "\($0)" }, row.type, row.demangledName ?? row.name, row.detail]
                out += indent + parts.compactMap { $0 }.joined(separator: "\t") + "\n"
            }
        }
        out += "\n"
        for child in node.children ?? [] { write(child, depth: depth + 1, to: &out) }
    }
}

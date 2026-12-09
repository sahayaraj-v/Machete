import SwiftUI

/// Colours and icons shared by the sidebar, tables and inspector, so each kind of thing
/// (libraries, symbols, sections…) looks the same wherever it appears.
enum Theme {
    /// The tint for a sidebar node. Objective-C and Swift metadata share some glyphs
    /// (p.square for protocols), so the node kind decides those before the glyph does.
    static func tint(for kind: NodeKind, systemImage: String) -> Color {
        switch kind {
        case .objc, .objcClasses, .objcProtocols, .objcCategories: .blue
        case .swift, .swiftTypes, .swiftProtocols: .orange
        case .failedSlice, .problems: .yellow
        default: tint(forSymbol: systemImage)
        }
    }

    static func tint(forSymbol name: String) -> Color {
        switch name {
        case "doc", "cpu", "arrow.up.forward.square", "curlybraces.square", "c.square", "plus.square": .blue
        case "list.bullet.rectangle": .indigo
        case "square.stack.3d.up", "swift", "t.square", "questionmark.circle": .orange
        case "shippingbox", "books.vertical": .brown
        case "link", "link.badge.plus", "point.topleft.down.to.point.bottomright.curvepath": .teal
        case "tablecells", "quote.opening", "checkmark.circle", "play": .green
        case "textformat.abc", "function", "chevron.left.forwardslash.chevron.right", "s.circle": .purple
        case "signature", "checkmark.seal", "checkmark.shield": .pink
        case "lock": .red
        case "square.split.2x2": .cyan
        case "arrow.right.circle", "arrow.turn.down.right", "arrow.triangle.branch": .teal
        case "number.square", "number", "square.stack": .gray
        case "rectangle.split.3x1": .mint
        case "exclamationmark.triangle": .yellow
        default: .secondary
        }
    }

    /// The colour of each kind of bytes in the hex view.
    static func byteColor(_ category: ByteCategory) -> NSColor {
        switch category {
        case .header: .systemBlue
        case .loadCommands: .systemIndigo
        case .code: .systemPurple
        case .strings: .systemGreen
        case .pointers: .systemTeal
        case .metadata: .systemOrange
        case .data: .systemCyan
        case .symbols: .systemPink
        case .fixups: .systemBrown
        case .exports: .systemMint
        case .signature: .systemRed
        case .linkedit: .systemGray
        case .padding: .systemGray
        case .unclaimed: .systemYellow
        }
    }

    /// A glyph and tint for a table row, or nil for plain field/value rows.
    static func icon(for row: Row) -> (systemImage: String, tint: Color)? {
        let symbol: String
        switch row.ref {
        case .field: return nil
        case .target: symbol = "cpu"
        case .loadCommand:
            guard let command = UInt32(row.type.dropFirst(2), radix: 16) else { return nil }
            symbol = Symbols.loadCommand(command)
        case .section: symbol = "square.split.2x2"
        case .dylib: symbol = "shippingbox"
        case .symbol:
            if row.type.hasPrefix("Debug") { return ("ladybug", .secondary) }
            symbol = row.type.hasPrefix("Undefined") ? "questionmark.circle" : "s.circle"
        case .export: symbol = "arrow.up.forward.square"
        case .string: symbol = "quote.opening"
        case let .linkeditRegion(_, kind, command, flagged):
            if flagged || kind == .unclaimed { return ("exclamationmark.triangle", .yellow) }
            if kind == .padding { return ("square.dashed", .secondary) }
            symbol = command.map(Symbols.loadCommand) ?? "rectangle.split.3x1"
        case .objcClass: return ("c.square", .blue)
        case .objcProtocol: return ("p.square", .blue)
        case .objcCategory: return ("plus.square", .blue)
        case .swiftType: return ("t.square", .orange)
        case .swiftProtocol: return ("p.square", .orange)
        case .entitlement: symbol = "checkmark.seal"
        case .certificate: symbol = "checkmark.shield"
        case .problem: symbol = "exclamationmark.triangle"
        case let .node(_, systemImage): symbol = systemImage
        }
        return (symbol, tint(forSymbol: symbol))
    }
}

/// A rounded, filled tile with a white glyph, in the style of System Settings icons.
struct IconTile: View {
    let systemImage: String
    let tint: Color
    var size: CGFloat = 28

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(tint.gradient)
            .overlay {
                Image(systemName: systemImage)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
            .accessibilityHidden(true)
    }
}

/// The title block above a column: icon tile, title and subtitle, with an optional trailing view.
struct ColumnHeader<Trailing: View>: View {
    let systemImage: String
    let tint: Color
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            IconTile(systemImage: systemImage, tint: tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension ColumnHeader where Trailing == EmptyView {
    init(systemImage: String, tint: Color, title: String, subtitle: String? = nil) {
        self.init(systemImage: systemImage, tint: tint, title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// A small count or label in a capsule.
struct CapsuleLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.monospacedDigit().weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
    }
}

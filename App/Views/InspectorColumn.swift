import MachOParser
import SwiftUI

/// The detail column: field-by-field values for the selection, above a hex view of the image
/// with the selection's bytes highlighted.
struct InspectorColumn: View {
    @Bindable var model: DocumentModel

    var body: some View {
        if let inspector = model.inspector {
            VSplitView {
                FieldList(content: inspector, icon: icon)
                    .frame(minHeight: 160, idealHeight: 320)
                HexPanel(model: model, range: inspector.range)
                    .frame(minHeight: 120, idealHeight: 260)
            }
        } else {
            ContentUnavailableView("No Selection", systemImage: "info.circle",
                                   description: Text("Select an item to see its details."))
        }
    }

    /// The selected row's icon, or the selected node's when no single row is selected.
    private var icon: (systemImage: String, tint: Color) {
        if model.selectedRowIDs.count == 1, let row = model.rows(for: model.selectedRowIDs).first,
           let icon = Theme.icon(for: row) {
            return icon
        }
        guard let node = model.selectedNode else { return ("info.circle", .secondary) }
        return (node.systemImage, Theme.tint(for: node.kind, systemImage: node.systemImage))
    }
}

private struct FieldList: View {
    let content: InspectorContent
    let icon: (systemImage: String, tint: Color)

    /// The untitled first section goes under the title header; the rest get their own headers.
    private var leading: [Field] {
        content.sections.first.flatMap { $0.title == nil ? $0.fields : nil } ?? []
    }

    private var rest: [InspectorSection] {
        content.sections.first?.title == nil ? Array(content.sections.dropFirst()) : content.sections
    }

    /// A bare count ("92") reads better with its unit.
    private var subtitle: String? {
        guard let subtitle = content.subtitle, let count = Int(subtitle) else { return content.subtitle }
        return count == 1 ? "1 item" : "\(count.formatted()) items"
    }

    var body: some View {
        Form {
            Section {
                ForEach(Array(leading.enumerated()), id: \.offset) { _, field in
                    FieldRow(field: field)
                }
            } header: {
                ColumnHeader(systemImage: icon.systemImage, tint: icon.tint, title: content.title, subtitle: subtitle)
                    .foregroundStyle(.primary)
                    .textCase(nil)
                    .padding(.bottom, 4)
            }

            ForEach(Array(rest.enumerated()), id: \.offset) { _, section in
                Section(section.title ?? "") {
                    ForEach(Array(section.fields.enumerated()), id: \.offset) { _, field in
                        FieldRow(field: field)
                    }
                }
            }

            if let text = content.text {
                Section("Contents") {
                    Text(text)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct FieldRow: View {
    let field: Field

    var body: some View {
        LabeledContent(field.key) {
            Text(field.value)
                .monospaced(Self.looksNumeric(field.value))
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
                .lineLimit(6)
        }
        .contextMenu {
            Button("Copy Value") { DocumentModel.copyToPasteboard(field.value) }
        }
        .accessibilityElement(children: .combine)
    }

    /// Addresses, offsets, hashes and UUIDs read better in a monospaced font.
    static func looksNumeric(_ s: String) -> Bool {
        if s.hasPrefix("0x") { return true }
        let hexish = s.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789abcdefABCDEF-").contains($0) }
        return hexish && s.count >= 16
    }
}

private struct HexPanel: View {
    @Bindable var model: DocumentModel
    let range: Range<Int>?
    @State private var hover: String?
    @State private var showsLegend = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label("Bytes", systemImage: "number.square")
                    .font(.subheadline.weight(.semibold))
                    .labelStyle(TintedIconLabelStyle(tint: .gray))
                Spacer()
                if let hover {
                    Text(hover)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else if let range {
                    Text("\(Fmt.hex(range.lowerBound))–\(Fmt.hex(range.upperBound))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                    CapsuleLabel(text: Formatters.size(range.count))
                        .help(Formatters.exactBytes(range.count))
                }
                Button { showsLegend.toggle() } label: {
                    Image(systemName: "paintpalette")
                }
                .buttonStyle(.borderless)
                .help("What the colours mean")
                .popover(isPresented: $showsLegend, arrowEdge: .bottom) {
                    HexLegend(categories: Set(model.hexSpans(for: model.currentTargetID).map(\.category)))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.bar)
            .accessibilityElement(children: .combine)
            Divider()
            if let id = model.currentTargetID, let reader = model.reader(for: id) {
                HexView(reader: reader, identity: id, highlight: range, scrollRequest: model.hexScrollRequest,
                        spans: model.hexSpans(for: id), onClick: { model.reveal(offset: $0) }, onHover: { hover = $0 })
                    .help("Click a byte to select the structure it belongs to")
            } else {
                ContentUnavailableView("No Bytes", systemImage: "number", description: Text("Select an architecture to see its bytes."))
            }
        }
    }
}

/// The hex view's colour key, listing only the kinds of bytes this image has.
private struct HexLegend: View {
    let categories: Set<ByteCategory>

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Colours").font(.headline)
            ForEach(ByteCategory.allCases.filter(categories.contains), id: \.self) { category in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color(nsColor: Theme.byteColor(category)).opacity(category == .padding ? 0.25 : 0.6))
                        .frame(width: 18, height: 12)
                    Text(category.title)
                }
            }
            Divider()
            Text("Click a byte to select its structure.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
    }
}

private struct TintedIconLabelStyle: LabelStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}

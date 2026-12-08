import MachOParser
import SwiftUI

/// The detail column: field-by-field values for the selection, above a hex view of the image
/// with the selection's bytes highlighted.
struct InspectorColumn: View {
    @Bindable var model: DocumentModel

    var body: some View {
        if let inspector = model.inspector {
            VSplitView {
                FieldList(content: inspector)
                    .frame(minHeight: 160, idealHeight: 320)
                HexPanel(model: model, range: inspector.range)
                    .frame(minHeight: 120, idealHeight: 260)
            }
        } else {
            ContentUnavailableView("No Selection", systemImage: "info.circle",
                                   description: Text("Select an item to see its details."))
        }
    }
}

private struct FieldList: View {
    let content: InspectorContent

    /// The untitled first section goes under the title header; the rest get their own headers.
    private var leading: [Field] {
        content.sections.first.flatMap { $0.title == nil ? $0.fields : nil } ?? []
    }

    private var rest: [InspectorSection] {
        content.sections.first?.title == nil ? Array(content.sections.dropFirst()) : content.sections
    }

    var body: some View {
        Form {
            Section {
                ForEach(Array(leading.enumerated()), id: \.offset) { _, field in
                    FieldRow(field: field)
                }
            } header: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(content.title)
                        .font(.headline)
                        .textSelection(.enabled)
                    if let subtitle = content.subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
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

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Hex")
                    .font(.headline)
                Spacer()
                if let range {
                    Text("\(Fmt.hex(range.lowerBound))–\(Fmt.hex(range.upperBound)), \(Formatters.size(range.count))")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .help(Formatters.exactBytes(range.count))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
            if let id = model.currentTargetID, let reader = model.reader(for: id) {
                HexView(reader: reader, identity: id, highlight: range, scrollRequest: model.hexScrollRequest)
            } else {
                ContentUnavailableView("No Bytes", systemImage: "number", description: Text("Select an architecture to see its bytes."))
            }
        }
    }
}

import MachOParser
import SwiftUI

/// The middle column: a sortable table of the selected node's rows.
struct ContentColumn: View {
    @Bindable var model: DocumentModel

    var body: some View {
        Group {
            switch model.content {
            case let .loading(message):
                ProgressView(message)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .message(title, systemImage, description):
                ContentUnavailableView(title, systemImage: systemImage, description: Text(description))
            case let .table(spec, rows):
                if rows.isEmpty {
                    ContentUnavailableView("No Items", systemImage: model.selectedNode?.systemImage ?? "tray",
                                           description: Text("\(model.selectedNode?.title ?? "This item") is empty."))
                } else if model.visibleRows.isEmpty && !model.searchText.isEmpty && !model.isFiltering {
                    ContentUnavailableView.search(text: model.searchText)
                } else {
                    VStack(spacing: 0) {
                        header(total: rows.count)
                        RowTable(model: model, spec: spec)
                            .id(spec.id + "|" + (model.selectedNodeID ?? ""))
                            .safeAreaInset(edge: .bottom, spacing: 0) {
                                StatusBar(shown: model.visibleRows.count, total: rows.count, isFiltering: model.isFiltering)
                            }
                    }
                }
            }
        }
        .navigationTitle(model.selectedNode?.title ?? model.displayName)
    }

    @ViewBuilder
    private func header(total: Int) -> some View {
        if let node = model.selectedNode {
            VStack(spacing: 0) {
                ColumnHeader(systemImage: node.systemImage,
                             tint: Theme.tint(for: node.kind, systemImage: node.systemImage),
                             title: node.title,
                             subtitle: node.subtitle.flatMap { Int($0) == nil ? $0 : nil }) {
                    CapsuleLabel(text: total.formatted())
                        .help("\(total.formatted()) items")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                Divider()
            }
            .background(.bar)
        }
    }
}

private struct RowTable: View {
    @Bindable var model: DocumentModel
    let spec: TableSpec

    var body: some View {
        let demangle = model.demangle
        Table(model.visibleRows, selection: $model.selectedRowIDs, sortOrder: $model.sortOrder,
              columnCustomization: model.columnCustomization(for: spec)) {
            TableColumn(spec.nameTitle, sortUsing: RowComparator(column: .name, demangle: demangle)) { row in
                let name = row.displayName(demangle: demangle)
                HStack(spacing: 6) {
                    if let icon = Theme.icon(for: row) {
                        Image(systemName: icon.systemImage)
                            .foregroundStyle(icon.tint)
                            .frame(width: 16)
                            .accessibilityHidden(true)
                    }
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help(row.demangled.map { demangle ? row.name : $0 } ?? name)
            }
            .width(min: 120, ideal: 280)
            .customizationID("name")
            .disabledCustomizationBehavior(.visibility)

            TableColumn("Address", sortUsing: RowComparator(column: .address)) { row in
                HexText(value: row.address.map { Fmt.hex($0, width: 16) })
            }
            .width(min: 90, ideal: 150)
            .customizationID("address")
            .defaultVisibility(spec.columns.contains(.address) ? .visible : .hidden)

            TableColumn("Offset", sortUsing: RowComparator(column: .offset)) { row in
                HexText(value: row.offset.map { Fmt.hex($0, width: 8) })
            }
            .width(min: 70, ideal: 100)
            .customizationID("offset")
            .defaultVisibility(spec.columns.contains(.offset) ? .visible : .hidden)

            TableColumn("Size", sortUsing: RowComparator(column: .size)) { row in
                SizeText(size: row.size)
            }
            .width(min: 60, ideal: 80)
            .alignment(.trailing)
            .customizationID("size")
            .defaultVisibility(spec.columns.contains(.size) ? .visible : .hidden)

            TableColumn(spec.typeTitle, sortUsing: RowComparator(column: .type)) { row in
                Text(row.type).lineLimit(1).help(row.type)
            }
            .width(min: 60, ideal: 140)
            .customizationID("type")
            .defaultVisibility(spec.columns.contains(.type) ? .visible : .hidden)

            TableColumn(spec.detailTitle, sortUsing: RowComparator(column: .detail)) { row in
                Text(row.detail)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.detail)
            }
            .width(min: 80, ideal: 220)
            .customizationID("detail")
            .defaultVisibility(spec.columns.contains(.detail) ? .visible : .hidden)
        }
        .contextMenu(forSelectionType: Row.ID.self, menu: { ids in
            let rows = model.rows(for: ids)
            Button("Copy Value") { model.copyText(for: ids).map(DocumentModel.copyToPasteboard) }
                .disabled(rows.isEmpty)
            Button("Copy Address") { model.copyText(for: ids, column: .address).map(DocumentModel.copyToPasteboard) }
                .disabled(!rows.contains { $0.address != nil })
            Divider()
            Button("Show in Hex View") { model.showInHexView(rows: ids) }
                .disabled(rows.count != 1 || rows.first?.range == nil)
            Divider()
            Button("Export…") { model.requestExport(ids.isEmpty ? .selection : .rows(ids)) }
            if rows.count == 1, let id = rows.first.flatMap(model.sidebarID(for:)) {
                Divider()
                Button("Open in Sidebar") { model.select(nodeID: id, reveal: true) }
            }
        }, primaryAction: { ids in
            // Double-click a child entry to open it in the sidebar.
            guard ids.count == 1, let id = model.rows(for: ids).first.flatMap(model.sidebarID(for:)) else { return }
            model.select(nodeID: id, reveal: true)
        })
        .onCopyCommand {
            guard let text = model.copyText(for: model.selectedRowIDs) else { return [] }
            return [NSItemProvider(object: text as NSString)]
        }
        .accessibilityLabel(model.selectedNode?.title ?? "Items")
    }
}

/// A hex value in a monospaced font; empty when there is no value.
struct HexText: View {
    let value: String?

    var body: some View {
        Text(value ?? "")
            .monospaced()
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .accessibilityLabel(value ?? "None")
    }
}

/// A human-readable size with the exact byte count in a tooltip.
struct SizeText: View {
    let size: UInt64?

    var body: some View {
        if let size {
            Text(Formatters.size(size))
                .monospacedDigit()
                .lineLimit(1)
                .help(Formatters.exactBytes(size))
                .accessibilityLabel(Formatters.exactBytes(size))
        } else {
            Text("")
        }
    }
}

private struct StatusBar: View {
    let shown: Int
    let total: Int
    let isFiltering: Bool

    var body: some View {
        HStack(spacing: 6) {
            if isFiltering { ProgressView().controlSize(.small) }
            Text(shown == total ? "\(total.formatted()) items" : "\(shown.formatted()) of \(total.formatted()) items")
            Spacer()
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(.bar)
        .accessibilityElement(children: .combine)
    }
}

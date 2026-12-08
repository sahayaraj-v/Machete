import SwiftUI

/// The structure tree. Arrow keys move and expand/collapse; expansion is remembered per document.
struct SidebarView: View {
    @Bindable var model: DocumentModel

    var body: some View {
        List(selection: $model.selectedNodeID) {
            if let tree = model.tree {
                NodeRow(node: tree, model: model)
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let node = model.node(id)?.title {
                Button("Copy Value") { DocumentModel.copyToPasteboard(node) }
                Divider()
                Button("Export…") {
                    model.selectedNodeID = id
                    model.requestExport(.selection)
                }
            }
        }
        .onCopyCommand {
            guard let title = model.selectedNode?.title else { return [] }
            return [NSItemProvider(object: title as NSString)]
        }
    }
}

private struct NodeRow: View {
    let node: SidebarNode
    @Bindable var model: DocumentModel

    var body: some View {
        if let children = node.children, !children.isEmpty {
            DisclosureGroup(isExpanded: expanded) {
                ForEach(children) { child in
                    NodeRow(node: child, model: model)
                }
            } label: {
                NodeLabel(node: node)
            }
            .tag(node.id)
        } else {
            NodeLabel(node: node)
                .tag(node.id)
        }
    }

    private var expanded: Binding<Bool> {
        Binding(
            get: { model.expandedNodeIDs.contains(node.id) },
            set: { isExpanded in
                if isExpanded { model.expandedNodeIDs.insert(node.id) } else { model.expandedNodeIDs.remove(node.id) }
            })
    }
}

private struct NodeLabel: View {
    let node: SidebarNode

    var body: some View {
        Label {
            HStack(spacing: 6) {
                Text(node.title)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let subtitle = node.subtitle, Int(subtitle) == nil {
                    Text(subtitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        } icon: {
            Image(systemName: node.systemImage)
                .foregroundStyle(Theme.tint(for: node.kind, systemImage: node.systemImage))
        }
        .badge(node.subtitle.flatMap { Int($0) } ?? 0)
        .help(node.accessibilityLabel)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(node.accessibilityLabel)
    }
}


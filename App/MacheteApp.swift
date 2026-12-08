import SwiftUI
import UniformTypeIdentifiers

@main
struct MacheteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        DocumentGroup(viewing: BinaryDocument.self) { configuration in
            DocumentView(fileURL: configuration.fileURL)
        }
        .commands {
            InspectorCommands()
        }
    }
}

/// Makes `swift run Machete [file…]` behave like a launched app: started from a terminal
/// outside an .app bundle, the process would otherwise stay in the background without a Dock
/// icon, and file paths given as arguments would be ignored.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var isUnbundled: Bool { Bundle.main.bundleURL.pathExtension != "app" }

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard isUnbundled else { return }
        NSApp.setActivationPolicy(.regular)
        // Without a bundle there is no CFBundleIconFile to read, so set the Dock icon directly.
        if let url = Bundle.module.url(forResource: "AppIcon", withExtension: "icns") {
            NSApp.applicationIconImage = NSImage(contentsOf: url)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard isUnbundled else { return }
        NSApp.activate()
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        var arguments = CommandLine.arguments.dropFirst()[...]
        var files: [URL] = []
        while let argument = arguments.popFirst() {
            if argument.hasPrefix("-") {
                _ = arguments.popFirst() // AppKit options such as `-NSDocumentRevisionsDebugMode YES`
            } else {
                files.append(URL(fileURLWithPath: argument, relativeTo: cwd).standardizedFileURL)
            }
        }
        for url in files where FileManager.default.fileExists(atPath: url.path) {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                if let error { NSApp.presentError(error) }
            }
        }
    }
}

/// A read-only document. Opening does no work: the view memory-maps and parses the file in the
/// background from its URL, so huge files never block the main thread or get read into memory.
struct BinaryDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data, .bundle, .package, .applicationBundle]
    static let writableContentTypes: [UTType] = []

    init(configuration: ReadConfiguration) throws {}

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        throw CocoaError(.featureUnsupported)
    }
}

struct InspectorCommands: Commands {
    @FocusedValue(\.documentModel) private var model
    @AppStorage(Preferences.demangle) private var demangle = true

    var body: some Commands {
        CommandGroup(after: .importExport) {
            Button("Export Selection…") { model?.requestExport(.selection) }
                .keyboardShortcut("e", modifiers: [.command])
                .disabled(model?.selectedNode == nil)
            Button("Export File Summary…") { model?.requestExport(.summary) }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(model?.file == nil)
        }
        CommandGroup(replacing: .textEditing) {
            Button("Find…") { SearchFieldFocus.focus() }
                .keyboardShortcut("f", modifiers: .command)
        }
        CommandGroup(after: .toolbar) {
            Toggle("Demangle Symbol Names", isOn: $demangle)
                .keyboardShortcut("d", modifiers: [.command, .shift])
            Divider()
        }
        CommandMenu("Navigate") {
            Button("Show in Hex View") { model?.showSelectionInHexView() }
                .keyboardShortcut("h", modifiers: [.command, .option])
                .disabled(model?.inspector?.range == nil)
            Divider()
            if let model, model.targets.count > 1 {
                ForEach(model.targets.prefix(9)) { target in
                    Button(target.label) { model.selectTarget(target.id) }
                        .keyboardShortcut(KeyEquivalent(Character("\(target.id + 1)")), modifiers: [.command, .control])
                }
            }
        }
    }
}

enum Preferences {
    static let demangle = "DemangleSymbolNames"
}

private struct DocumentModelKey: FocusedValueKey {
    typealias Value = DocumentModel
}

extension FocusedValues {
    var documentModel: DocumentModel? {
        get { self[DocumentModelKey.self] }
        set { self[DocumentModelKey.self] = newValue }
    }
}

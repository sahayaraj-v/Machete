# Machete

<img src="Config/AppIcon.png" width="128" alt="Machete app icon">

A native macOS app that opens Mach-O binaries and shows their structure as a navigable tree:
header, load commands, segments and sections, symbols, strings, the `__LINKEDIT` layout
(every table, with alignment padding and unclaimed bytes flagged), code signature, and
Objective-C and Swift metadata. It is written in Swift and SwiftUI, has no third-party
dependencies, and parses every file itself, without calling `otool`, `nm` or `codesign`.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-dark.png">
  <img src="docs/screenshot-light.png" alt="Machete showing the load commands of /usr/bin/xxd: the structure tree on the left, a table of load commands in the middle, and the selected __TEXT segment's fields and highlighted bytes on the right">
</picture>

Requires macOS 14 or later.

## Building

Everything builds with SwiftPM and the Command Line Tools; Xcode is not needed. The parser is a
separate package, [MachOParser](https://github.com/sahayaraj-v/MachOParser), which SwiftPM fetches.
To work on both at once, use a local clone instead: `swift package edit MachOParser --path ../MachOParser`
(undo with `swift package unedit MachOParser`). `scripts/run.sh test` and `cli` run the parser's
tests and CLI from SwiftPM's checkout, or from `$MACHOPARSER_DIR` if set.

```sh
swift run Machete              # build and run the app straight from .build
swift run Machete /bin/ls      # …and open a file in it
```

`swift run` starts the app without an `.app` bundle. Its `Info.plist` is embedded in the
executable, so it still has a bundle identifier and document types, and it opens file paths
given as arguments. For a proper bundle, which you can keep in /Applications, use the script:

```sh
scripts/run.sh                 # build the app bundle and open it
scripts/run.sh /bin/ls         # …and open a file in it
scripts/run.sh test            # run the parser's unit tests
scripts/run.sh cli /bin/ls     # run the binspect command-line viewer
swift scripts/make-icon.swift  # redraw the app icon
```

The script builds in release mode; set `CONFIG=debug` for a debug build. It signs the bundle
ad hoc with the sandbox entitlements in `Config/`, and registers it with
Launch Services so that Open With and dropping files on the Dock icon work.

## What it opens

- Thin Mach-O files: executables, dylibs, bundles, object files (`.o`), dSYM DWARF companions,
  kernel extensions, dyld
- Universal (fat) binaries: each architecture slice is a top-level node. The toolbar picker
  (or ⌃⌘1, ⌃⌘2…) jumps between slices. The host architecture is selected first.
- Static libraries (`.a`): each object file is listed as its own image
- Bundles: `.app`, `.framework`, `.kext` and `.bundle` resolve to their main executable, and
  `.dSYM` to the DWARF file in `Contents/Resources/DWARF`

Files open read-only. Use File › Open (⌘O), Open Recent, drag a file onto a window, or drop it
on the Dock icon.

## Using the app

| Column | Shows |
|---|---|
| Sidebar | The structure tree. Arrow keys move through it, and → and ← expand and collapse nodes. |
| Content | A sortable table for the selected node: sections, symbols, libraries, strings, classes, and so on. Click a column header to sort. Right-click a header to show or hide columns. |
| Inspector | Every field of the selected row, or of the node when no row is selected, above a hex view of the image with the item's bytes highlighted. |

- **Search** (⌘F) filters the current table by name, demangled name, type or details.
- **Copy** (⌘C) copies the selected rows' values. The context menu also has Copy Address,
  Show in Hex View (⌥⌘H) and Export….
- **Export**: File › Export Selection… (⌘E) exports the selected node. File › Export File
  Summary… (⇧⌘E) exports the whole file. Choose JSON or plain text in the save panel.
- **Demangle Symbol Names** (⇧⌘D, in the View menu) switches between raw and demangled
  Swift and C++ names.
- Addresses and offsets are shown in hex in a monospaced font. Sizes are shown in
  human-readable form, and hovering a size shows the exact byte count.
- Offsets are measured from the start of the image, which for a universal binary is the
  start of its slice. That is the same convention `otool` uses.

The app remembers the window size, column widths, table columns, expanded nodes and
selection separately for each file.

## Architecture

```
Package.swift                  App executable; links the MachOParser package (github.com/sahayaraj-v/MachOParser)
App/                           SwiftUI app (macOS 14+)
  MacheteApp.swift             DocumentGroup(viewing:), menu commands
  Model/
    DocumentModel.swift          Per-window state: loading, selection, filtering, export, persistence
    Tree.swift                   Sidebar nodes (NodeKind) and TreeBuilder
    Analysis.swift               Expensive per-image tables, computed off the main actor
    ContentBuilder.swift         Node → table rows, row/node → inspector fields
    Rows.swift                   Row, TableSpec, RowComparator, inspector types
    Support.swift                Byte-count formatting, plain-language errors, JSON and text export
  Views/
    DocumentView.swift           NavigationSplitView, toolbar, search, drop target, exporter
    SidebarView.swift            Outline built from DisclosureGroups, with expansion bound to the model
    ContentColumn.swift          Table with sortable, customizable columns; context menu
    InspectorColumn.swift        Grouped Form of fields, plus the hex panel
    HexView.swift                AppKit view that draws only its visible rows
    WindowSupport.swift          Per-document frame and split-view autosave; ⌘F focusing
  Resources/AppIcon.icns       App icon, generated by scripts/make-icon.swift
Config/                        Info.plist (document types), sandbox entitlements, icon preview
scripts/                       run.sh (build, run, test), make-icon.swift (draws the icon)
```

### Parser ([MachOParser](https://github.com/sahayaraj-v/MachOParser))

- `ByteReader` is a bounds-checked, endian-aware view over a memory-mapped `Data`
  (`Data(contentsOf:options: .alwaysMapped)`). Every read checks its bounds and throws
  `MachOError` instead of trapping, and slices share the mapping without copying it.
- `BinaryFile` detects thin, universal and `ar` files and resolves bundles. `MachOImage`
  parses the header, load commands, segments, sections and symbol table eagerly. Everything
  else is decoded on demand: exports, chained fixups, function starts, C strings, the code
  signature (`CodeSignature`, plus `Certificates.swift`, a minimal BER reader that finds the
  signing identity), `objcMetadata()` and `swiftMetadata()`. `linkeditRegions()` lists every
  `__LINKEDIT` table a load command points at, in file order, and fills the gaps with padding
  (all zero) or unclaimed (non-zero) regions, flagging overlaps and out-of-segment tables.
  `items(in:)` breaks a section or a `__LINKEDIT` region into the structures inside it, each
  with its byte range: strings, pointers, stubs, functions, symbol-table entries, indirect
  symbols, function starts, fixup imports, export-trie nodes, and code-signature blobs down
  to each page hash.
- `PointerResolver` decodes pointers stored in data, including chained-fixup encodings
  (`DYLD_CHAINED_PTR_64`, `_64_OFFSET`, `ARM64E` and the userland variants), and Swift's
  32-bit relative and indirect pointers. The Objective-C and Swift readers are built on it.
- Damaged load commands become entries in `warnings`, which the app shows under a
  **Problems** node. Damaged tables throw, and the app turns the error into a plain sentence
  such as "This file isn't a Mach-O binary".

### App

- `DocumentGroup(viewing:)` makes documents read-only. `BinaryDocument` does no work itself.
  The view takes the file URL, and `DocumentModel.load()` maps and parses the file in a
  detached task while a progress indicator shows.
- The sidebar tree is built only from already-parsed structure, so it is available at once.
  Sections and `__LINKEDIT` tables expand into their contents (`App/Model/Structure.swift`):
  children are built the first time a node opens, and lists longer than 500 are grouped.
  `__LINKEDIT` tables appear both under the `__LINKEDIT` segment and under the load command
  that points at them. Selecting the `__LINKEDIT` segment command lists its regions in file
  order, with padding and unclaimed bytes flagged.
- The hex view colours every byte by what it belongs to (the palette button shows the key).
  Clicking a byte selects the most specific structure containing it and reveals it in the
  sidebar.
  Nodes that need heavy work (symbols with demangled names, strings, exports, the code
  signature, Objective-C and Swift metadata) wait for that slice's `Analysis`. It is computed
  once in the background, cancellably, and cached.
- Every list in the app uses one `Row` shape and one `Table`. A `TableSpec` names the columns
  and which of them are visible. Filtering and sorting of large lists (100k+ symbols) runs off
  the main actor with a short debounce. The `Table` is backed by `NSTableView`, so only visible
  rows are realized.
- The hex view is an `NSView` inside an `NSScrollView`. It draws only the rows in its dirty
  rect, so a multi-gigabyte image costs no more than a small one.
- The app uses system colors, fonts and materials only, so Dark Mode, Increase Contrast and
  the accent color all work automatically. The hex view uses semantic `NSColor`s and checks
  Increase Contrast when it draws. Sidebar rows use `Label`, which follows the sidebar icon
  size setting. Every sidebar node and table cell has a VoiceOver label, and size cells read
  their exact byte count. Nothing animates beyond the standard controls, so Reduce Motion is
  respected.

## Adding a new load command type

Suppose you want to decode a new `LC_FOO` command that carries a path and a version:

1. **Constant and name**: in MachOParser's `Sources/MachOParser/Constants.swift`, add
   `public static let foo: UInt32 = 0x…` to `enum LC`, and add its name to `LC.names` so that
   it shows up as `LC_FOO`.
2. **Payload**: in `LoadCommands.swift`, add a case to `LoadCommand.Payload`, such as
   `case foo(path: String, version: PackedVersion)`. Use a struct for anything bigger.
3. **Parse it**: in `LoadCommandParser.parse`, add a case. `r` is a reader positioned at the
   start of the command and limited to its `cmdsize`, so any read past the end throws, and
   the command is then reported as a warning and kept as `.raw`:
   ```swift
   case LC.foo:
       return .foo(path: try lcString(8), version: PackedVersion(try r.u32(12)))
   ```
4. **Describe it**: add the case to `LoadCommand.summary` (a one-line description, shown in
   the Load Commands table and by `binspect loads`) and to `LoadCommand.fields` (key–value
   pairs, shown in the inspector and in exports).
5. **In the app (optional)**: give it an SF Symbol in `Symbols.loadCommand(_:)`
   (`App/Model/Tree.swift`) and a sidebar subtitle in `TreeBuilder.loadCommandSubtitle(_:)`.
   If it points to data in `__LINKEDIT` that deserves its own node, add a `NodeKind` case,
   create the node in `TreeBuilder.children(of:)`, and return its rows from
   `ContentBuilder.content(for:)`.
6. **Test it**: add a test to `Tests/MachOParserTests` that builds a synthetic image with
   `makeMachO(commands:)` containing the new command, and add the decoder to the
   `survivesCorruptedInput` fuzz test if it reads anything outside the command itself.

A command that has the shape of `linkedit_data_command` only needs steps 1 and 5: add its
constant to `LC.linkeditDataCommands`.

## Tests

The parser tests (Swift Testing) cover synthetic images, archives and universal headers, and
real binaries: `/bin/ls` (universal, x86_64 and arm64e, Apple-signed) and `Calculator.app`. They also compile dylibs, object files, static libraries and an
Objective-C program on the fly with `clang`, and read Swift metadata from the test bundle
itself. A fuzz test corrupts `/bin/ls` 300 times on every run and runs every decoder on the
result.

Run them with `scripts/run.sh test`. The script locates Swift Testing in the Command Line
Tools, where `swift test` alone does not find it.

## Not yet supported

- ELF files
- Mach-O files inside the dyld shared cache
- Bind and rebase opcodes (`LC_DYLD_INFO`) are not decoded into individual binds. Imports
  come from chained fixups or the symbol table.
- A file that shrinks on disk while it is open can crash the app, because it is memory-mapped.
  This is the usual trade-off of mapping, and normal builds replace files rather than
  truncating them.

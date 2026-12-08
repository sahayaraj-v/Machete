# BinaryInspector

A Mach-O parser and viewer for macOS, written in Swift with no third-party dependencies.

| Product | What it is |
|---|---|
| `MachOParser` | Library: bounds-checked parsing of Mach-O, universal (fat) and `ar` static-library files |
| `binspect` | Command-line viewer (like `otool`, `nm` and `codesign -d` in one tool) |
| `BinaryInspector` | SwiftUI app with a sidebar of tables, search, hex view and drag-and-drop |

## Quick start

```sh
scripts/run.sh                 # build and launch the app
scripts/run.sh /bin/ls         # launch the app with a file open
scripts/run.sh cli /bin/ls     # run binspect with any arguments
scripts/run.sh test            # run the tests (works with or without Xcode)
```

Builds are in release mode; set `CONFIG=debug` for a debug build.

## What it decodes

- **Containers**: thin Mach-O (32/64-bit, either byte order), universal binaries (`FAT_MAGIC` / `FAT_MAGIC_64`), BSD/GNU `ar` archives (`.a`), including archive members inside fat files
- **Header**: CPU type and subtype (including the arm64e pointer-auth ABI), file type, flags
- **Load commands**: 55+ kinds, each decoded into fields: segments and sections, dylibs, rpaths, UUID, build version and tools, source version, `LC_MAIN`, encryption info, linker options, fileset entries, notes…
- **Symbols**: `nlist`/`nlist_64` with nm-style type letters, library binding for two-level namespaces, STAB names, Swift and C++ demangling
- **Exports**: the dyld export trie (`LC_DYLD_EXPORTS_TRIE` or `LC_DYLD_INFO`), including re-exports, weak and resolver symbols
- **Imports**: `LC_DYLD_CHAINED_FIXUPS` import tables (all three formats) and per-segment pointer formats
- **Function starts**, **C strings**, and **hex dumps** of any range or section
- **Code signature**: SuperBlob index, code directories (identifier, team ID, flags, hash type, CDHash, exec segment), entitlements

Malformed input never traps. Damaged load commands become warnings, and damaged tables throw `MachOError`. A fuzz test corrupts real binaries on every run to check this.

## Command line

```sh
swift build -c release
.build/release/binspect /bin/ls                       # summary of every slice
.build/release/binspect symbols /bin/ls --undefined   # nm-style
.build/release/binspect symbols MyApp -C -f ViewModel # demangled + filtered
.build/release/binspect loads /usr/lib/dyld --arch x86_64
.build/release/binspect exports libfoo.dylib
.build/release/binspect imports /bin/ls
.build/release/binspect signature /Applications/Safari.app
.build/release/binspect hexdump /bin/ls -s __TEXT,__cstring -l 128
.build/release/binspect --help
```

`.app` and `.framework` bundles resolve to their main executable. When a universal binary has several slices, commands default to the host architecture; pass `--arch` to pick another.

## App

```sh
swift run -c release BinaryInspector [path]
```

Open a file with ⌘O, or drop it on the window. Use the toolbar picker to switch slices or archive members, and ⇧⌘D to toggle demangling.

## Library

```swift
import MachOParser

let file = try BinaryFile(contentsOf: URL(fileURLWithPath: "/bin/ls"))
for slice in file.slices {
    guard let image = slice.image else { continue }
    print(slice.archName, image.header.fileTypeName, image.uuid?.uuidString ?? "-")
    for lib in image.linkedLibraries { print("  ", lib.path, lib.currentVersion) }
    let exports = try image.exports()
    let signature = try image.codeSignature()
}
```

## Tests

The tests use Swift Testing. With Xcode installed, run `swift test`. With only the Command Line Tools installed, the test framework has to be pointed to explicitly:

```sh
D=/Library/Developer/CommandLineTools/Library/Developer
swift test -Xswiftc -F -Xswiftc $D/Frameworks -Xlinker -F -Xlinker $D/Frameworks \
           -Xlinker -rpath -Xlinker $D/Frameworks -Xlinker -rpath -Xlinker $D/usr/lib
```

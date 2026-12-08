import Foundation
import Testing
@testable import MachOParser

// MARK: - Helpers

/// Builds a minimal little-endian 64-bit Mach-O with the given load commands appended after the header.
func makeMachO(fileType: UInt32 = 2, commands: [[UInt8]] = [], trailing: [UInt8] = []) -> [UInt8] {
    var out: [UInt8] = []
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out += $0 } }
    u32(Magic.machO64); u32(UInt32(bitPattern: CPU.arm64)); u32(0); u32(fileType)
    u32(UInt32(commands.count)); u32(UInt32(commands.reduce(0) { $0 + $1.count })); u32(0x85); u32(0)
    for c in commands { out += c }
    return out + trailing
}

func le<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.littleEndian) { Array($0) } }

func padded(_ s: String, _ n: Int) -> [UInt8] { Array((Array(s.utf8) + [UInt8](repeating: 0, count: n)).prefix(n)) }

/// Compiles C source with clang into `output`; returns nil if no compiler is available.
func compile(_ source: String, args: [String], output: URL) throws -> URL? {
    let dir = output.deletingLastPathComponent()
    let src = dir.appendingPathComponent(UUID().uuidString + ".c")
    try source.write(to: src, atomically: true, encoding: .utf8)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["clang"] + args + [src.path, "-o", output.path]
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    process.waitUntilExit()
    return process.terminationStatus == 0 ? output : nil
}

func tempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("BinaryInspectorTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// MARK: - Byte reader

@Test func readsIntegersInBothByteOrders() throws {
    let r = ByteReader([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
    #expect(try r.u32(0) == 0x0403_0201)
    #expect(try r.u32BE(0) == 0x0102_0304)
    #expect(try r.u64(0) == 0x0807_0605_0403_0201)
    #expect(try r.withEndianness(littleEndian: false).u16(6) == 0x0708)
    #expect(throws: MachOError.self) { try r.u32(5) }
    #expect(throws: MachOError.self) { try r.u8(-1) }
}

@Test func decodesLEB128() throws {
    let r = ByteReader([0xe5, 0x8e, 0x26, 0x7f, 0x80, 0x7f])
    var o = 0
    #expect(try r.uleb128(&o) == 624_485)
    #expect(o == 3)
    #expect(try r.sleb128(&o) == -1)
    #expect(try r.sleb128(&o) == -128)
    var bad = 0
    #expect(throws: MachOError.self) { try ByteReader([0x80, 0x80]).uleb128(&bad) }
}

@Test func slicesAreRelativeAndBounded() throws {
    let r = ByteReader(Array(0..<32))
    let s = try r.slice(offset: 8, count: 8)
    #expect(try s.u8(0) == 8)
    #expect(throws: MachOError.self) { try s.u8(8) }
    #expect(try s.cString(0, limit: 4).utf8.count == 4) // no NUL within the limit
    #expect(try r.cString(0).isEmpty) // byte 0 is NUL
}

// MARK: - Synthetic images

@Test func parsesMinimalImage() throws {
    let image = try MachOImage(reader: ByteReader(makeMachO()))
    #expect(image.header.is64Bit)
    #expect(image.header.cpuName == "arm64")
    #expect(image.header.fileTypeName == "EXECUTE")
    #expect(image.header.flagNames == ["NOUNDEFS", "DYLDLINK", "TWOLEVEL"])
    #expect(image.loadCommands.isEmpty)
    #expect(image.warnings.isEmpty)
}

@Test func parsesSegmentsSectionsAndStrings() throws {
    let cstrings = Array("hello\0world\0".utf8)
    let dataOffset = 32 + 72 + 80 + 24 + 24 // header + segment + 1 section + uuid + dylib(24 incl. name below)
    var segment = le(UInt32(LC.segment64)) + le(UInt32(72 + 80)) + padded("__TEXT", 16)
    segment += le(UInt64(0x1_0000_0000)) + le(UInt64(0x4000)) + le(UInt64(0)) + le(UInt64(0x4000))
    segment += le(Int32(5)) + le(Int32(5)) + le(UInt32(1)) + le(UInt32(0))
    segment += padded("__cstring", 16) + padded("__TEXT", 16) + le(UInt64(0x1_0000_0000 + UInt64(dataOffset)))
    segment += le(UInt64(cstrings.count)) + le(UInt32(dataOffset)) + le(UInt32(0)) + le(UInt32(0)) + le(UInt32(0))
    segment += le(UInt32(SectionType.cStringLiterals)) + le(UInt32(0)) + le(UInt32(0)) + le(UInt32(0))
    let uuid = le(UInt32(LC.uuid)) + le(UInt32(24)) + Array(0..<16)
    let dylib = le(UInt32(LC.loadDylib)) + le(UInt32(24)) + le(UInt32(24)) + le(UInt32(2))
        + le(UInt32(0x0001_0203)) + le(UInt32(0x0001_0000))

    let image = try MachOImage(reader: ByteReader(makeMachO(commands: [segment, uuid, dylib], trailing: cstrings)))
    #expect(image.warnings.isEmpty)
    #expect(image.segments.map(\.name) == ["__TEXT"])
    #expect(image.sections.first?.qualifiedName == "__TEXT,__cstring")
    #expect(image.uuid?.uuidString == "00010203-0405-0607-0809-0A0B0C0D0E0F")
    #expect(image.linkedLibraries.first?.currentVersion.description == "1.2.3")
    #expect(image.cStrings().map(\.value) == ["hello", "world"])
    #expect(image.cStrings().last?.address == 0x1_0000_0000 + UInt64(dataOffset) + 6)
}

@Test func reportsTruncatedLoadCommandsAsWarnings() throws {
    var bytes = makeMachO(commands: [le(UInt32(LC.uuid)) + le(UInt32(24)) + Array(repeating: 0, count: 16)])
    bytes.removeLast(10)
    let image = try MachOImage(reader: ByteReader(bytes))
    #expect(image.loadCommands.isEmpty)
    #expect(!image.warnings.isEmpty)
}

@Test func rejectsNonMachOFiles() {
    #expect(throws: MachOError.self) { try BinaryFile(bytes: Array("#!/bin/sh\necho hi\n".utf8)) }
    // A Java class file shares the 0xcafebabe magic.
    #expect(throws: MachOError.self) { try BinaryFile(bytes: [0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 0x41] + Array(repeating: 0, count: 32)) }
}

@Test func parsesUniversalHeader() throws {
    let slice = makeMachO()
    var fat: [UInt8] = [0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 1] // big-endian fat header, 1 arch
    let offset = 64
    fat += withUnsafeBytes(of: UInt32(bitPattern: CPU.arm64).bigEndian, Array.init)
    fat += withUnsafeBytes(of: UInt32(0).bigEndian, Array.init)
    fat += withUnsafeBytes(of: UInt32(offset).bigEndian, Array.init)
    fat += withUnsafeBytes(of: UInt32(slice.count).bigEndian, Array.init)
    fat += withUnsafeBytes(of: UInt32(6).bigEndian, Array.init)
    fat += Array(repeating: 0, count: offset - fat.count) + slice
    let file = try BinaryFile(bytes: fat)
    #expect(file.format == .universal(is64: false))
    #expect(file.slices.count == 1)
    #expect(file.slices[0].archName == "arm64")
    #expect(file.slices[0].image?.header.fileTypeName == "EXECUTE")
}

@Test func parsesBSDArchive() throws {
    let member = makeMachO(fileType: FileType.object)
    let name = "long_member_name.o"
    let nameField = Array(name.utf8) + [0, 0] // padded to 20
    func header(_ n: String, _ size: Int) -> [UInt8] {
        func field(_ s: String, _ w: Int) -> [UInt8] { Array((s + String(repeating: " ", count: w)).utf8.prefix(w)) }
        return field(n, 16) + field("0", 12) + field("0", 6) + field("0", 6) + field("644", 8) + field("\(size)", 10) + [0x60, 0x0a]
    }
    var bytes = Array("!<arch>\n".utf8)
    bytes += header("__.SYMDEF SORTED", 8) + Array(repeating: 0, count: 8)
    bytes += header("#1/\(nameField.count)", nameField.count + member.count) + nameField + member
    let file = try BinaryFile(bytes: bytes)
    #expect(file.format == .archive)
    guard case let .archive(archive) = file.slices[0].content else { Issue.record("not an archive"); return }
    #expect(archive.members.map(\.name) == ["__.SYMDEF SORTED", name])
    #expect(archive.members[0].isSymbolTable)
    #expect(archive.members[1].image?.header.fileTypeName == "OBJECT")
}

// MARK: - Real binaries

@Test func parsesSystemBinary() throws {
    let file = try BinaryFile(contentsOf: URL(fileURLWithPath: "/bin/ls"))
    let images = file.slices.compactMap(\.image)
    #expect(!images.isEmpty)
    for image in images {
        #expect(image.warnings.isEmpty)
        #expect(image.header.fileType == FileType.execute)
        #expect(image.segment(named: "__TEXT") != nil)
        #expect(image.entryPoint != nil)
        #expect(image.linkedLibraries.contains { $0.path == "/usr/lib/libSystem.B.dylib" })
        #expect(image.symbols.contains { $0.name == "__mh_execute_header" })
        #expect(try image.functionStarts().count > 10)
        #expect(try image.codeSignature()?.codeDirectories.first?.identifier == "com.apple.ls")
        #expect(image.cStrings().contains { $0.value == "COLUMNS" })
    }
}

@Test func parsesCompiledDylibArchiveAndExports() throws {
    let dir = try tempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = """
    #include <stdio.h>
    int answer(void) { return 42; }
    __attribute__((weak)) int maybe(void) { return 1; }
    static int hidden(void) { return 7; }
    void greet(void) { puts("hello from the test dylib"); printf("%d\\n", hidden()); }
    """
    guard let dylib = try compile(source, args: ["-dynamiclib", "-install_name", "@rpath/libtest.dylib", "-Wl,-rpath,@loader_path"],
                                  output: dir.appendingPathComponent("libtest.dylib")) else {
        print("clang unavailable; skipping")
        return
    }
    let image = try #require(try BinaryFile(contentsOf: dylib).slices.first?.image)
    #expect(image.header.fileType == FileType.dylib)
    #expect(image.installName == "@rpath/libtest.dylib")
    #expect(image.rpaths == ["@loader_path"])
    let exports = try image.exports()
    #expect(Set(exports.map(\.name)).isSuperset(of: ["_answer", "_greet", "_maybe"]))
    #expect(!exports.contains { $0.name == "_hidden" })
    #expect(exports.first { $0.name == "_maybe" }?.attributeNames.contains("weak") == true)
    let fixups = try image.chainedFixups()
    let importNames = fixups?.imports.map(\.name) ?? image.symbols.filter { $0.kind == .undefined }.map(\.name)
    #expect(importNames.contains("_puts"))
    #expect(image.cStrings().contains { $0.value == "hello from the test dylib" })
    // Ad-hoc linker signature on Apple silicon.
    if let signature = try image.codeSignature() { #expect(signature.isAdHoc) }

    // Object file + static archive.
    guard let object = try compile(source, args: ["-c"], output: dir.appendingPathComponent("test.o")) else { return }
    let archive = dir.appendingPathComponent("libtest.a")
    let libtool = Process()
    libtool.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    libtool.arguments = ["libtool", "-static", "-o", archive.path, object.path]
    libtool.standardError = FileHandle.nullDevice
    try libtool.run()
    libtool.waitUntilExit()
    let file = try BinaryFile(contentsOf: archive)
    #expect(file.format == .archive)
    guard case let .archive(a) = file.slices[0].content else { Issue.record("not an archive"); return }
    let objectImage = try #require(a.members.first { $0.name == "test.o" }?.image)
    #expect(objectImage.header.fileType == FileType.object)
    #expect(objectImage.symbols.contains { $0.name == "_answer" && $0.isExternal && $0.isDefined })
    #expect(objectImage.symbols.contains { $0.name == "_puts" && $0.kind == .undefined })
}

@Test func demanglesSwiftAndCxx() {
    #expect(Demangler.demangle("_$sSi") == "Swift.Int")
    #expect(Demangler.demangle("__Z3fooi") == "foo(int)")
    #expect(Demangler.demangle("_main") == "_main")
}

// MARK: - Robustness

/// Randomly corrupts real binaries and runs every decoder: parsing may fail, but must never crash or hang.
@Test func survivesCorruptedInput() throws {
    let original = [UInt8](try Data(contentsOf: URL(fileURLWithPath: "/bin/ls")))
    var rng = SystemRandomNumberGenerator()
    for iteration in 0..<300 {
        var bytes = original
        let mutations = Int.random(in: 1...64, using: &rng)
        for _ in 0..<mutations {
            // Bias towards the headers and load commands, where most structure lives.
            let limit = iteration % 3 == 0 ? bytes.count : min(bytes.count, 0x14000)
            bytes[Int.random(in: 0..<limit, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
        }
        if iteration % 10 == 0 { bytes.removeLast(Int.random(in: 0..<bytes.count, using: &rng)) }
        guard let file = try? BinaryFile(bytes: bytes) else { continue }
        for image in file.slices.compactMap(\.image) {
            _ = try? image.exports()
            _ = try? image.functionStarts()
            _ = try? image.codeSignature()
            _ = try? image.chainedFixups()
            _ = image.cStrings()
            _ = image.loadCommands.map(\.fields)
            _ = image.symbols.map { image.location(of: $0) + image.nmType(for: $0) }
            _ = image.entryPoint
        }
    }
}

import Foundation

public enum Magic {
    public static let machO32: UInt32 = 0xfeed_face
    public static let machO32Swapped: UInt32 = 0xcefa_edfe
    public static let machO64: UInt32 = 0xfeed_facf
    public static let machO64Swapped: UInt32 = 0xcffa_edfe
    public static let fat: UInt32 = 0xcafe_babe
    public static let fat64: UInt32 = 0xcafe_babf

    public static func isMachO(_ bigEndianMagic: UInt32) -> Bool {
        [machO32, machO32Swapped, machO64, machO64Swapped].contains(bigEndianMagic)
    }
}

// MARK: - CPU

public enum CPU {
    public static let abi64: Int32 = 0x0100_0000
    public static let abi64_32: Int32 = 0x0200_0000

    public static let x86: Int32 = 7
    public static let x86_64: Int32 = x86 | abi64
    public static let arm: Int32 = 12
    public static let arm64: Int32 = arm | abi64
    public static let arm64_32: Int32 = arm | abi64_32
    public static let powerPC: Int32 = 18
    public static let powerPC64: Int32 = powerPC | abi64

    public static func name(type: Int32, subtype: Int32) -> String {
        let sub = subtype & 0x00ff_ffff
        switch type {
        case x86: return "i386"
        case x86_64: return sub == 8 ? "x86_64h" : "x86_64"
        case arm:
            let names: [Int32: String] = [
                5: "armv4t", 6: "armv6", 7: "armv5", 8: "xscale", 9: "armv7", 10: "armv7f",
                11: "armv7s", 12: "armv7k", 13: "armv8", 14: "armv6m", 15: "armv7m", 16: "armv7em",
            ]
            return names[sub] ?? "arm"
        case arm64:
            switch sub {
            case 2: return "arm64e"
            case 1: return "arm64v8"
            default: return "arm64"
            }
        case arm64_32: return "arm64_32"
        case powerPC: return "ppc"
        case powerPC64: return "ppc64"
        default: return "cpu(\(type), \(subtype))"
        }
    }

    /// Extra detail carried in the high byte of the subtype (e.g. arm64e pointer-auth ABI).
    public static func subtypeCapabilities(type: Int32, subtype: Int32) -> String? {
        let caps = UInt32(bitPattern: subtype) & 0xff00_0000
        guard caps != 0 else { return nil }
        if type == arm64, caps & 0x8000_0000 != 0 {
            let version = (UInt32(bitPattern: subtype) >> 24) & 0x0f
            return "pointer-auth ABI v\(version)"
        }
        if caps & 0x8000_0000 != 0 { return "LIB64" }
        return Fmt.hex(caps)
    }

    /// Architecture name of the machine running this code.
    public static var hostName: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }
}

// MARK: - File type and header flags

public enum FileType {
    static let names: [UInt32: (String, String)] = [
        1: ("OBJECT", "relocatable object"),
        2: ("EXECUTE", "executable"),
        3: ("FVMLIB", "fixed VM shared library"),
        4: ("CORE", "core dump"),
        5: ("PRELOAD", "preloaded executable"),
        6: ("DYLIB", "dynamic library"),
        7: ("DYLINKER", "dynamic linker"),
        8: ("BUNDLE", "bundle"),
        9: ("DYLIB_STUB", "dynamic library stub"),
        10: ("DSYM", "debug symbols (dSYM)"),
        11: ("KEXT_BUNDLE", "kernel extension"),
        12: ("FILESET", "fileset"),
        13: ("GPU_EXECUTE", "GPU program"),
        14: ("GPU_DYLIB", "GPU support library"),
    ]

    public static let object: UInt32 = 1
    public static let execute: UInt32 = 2
    public static let dylib: UInt32 = 6

    public static func name(_ type: UInt32) -> String { names[type]?.0 ?? "UNKNOWN(\(type))" }
    public static func description(_ type: UInt32) -> String { names[type]?.1 ?? "unknown file type" }
}

let headerFlagTable: [(UInt32, String)] = [
    (0x1, "NOUNDEFS"), (0x2, "INCRLINK"), (0x4, "DYLDLINK"), (0x8, "BINDATLOAD"),
    (0x10, "PREBOUND"), (0x20, "SPLIT_SEGS"), (0x40, "LAZY_INIT"), (0x80, "TWOLEVEL"),
    (0x100, "FORCE_FLAT"), (0x200, "NOMULTIDEFS"), (0x400, "NOFIXPREBINDING"), (0x800, "PREBINDABLE"),
    (0x1000, "ALLMODSBOUND"), (0x2000, "SUBSECTIONS_VIA_SYMBOLS"), (0x4000, "CANONICAL"),
    (0x8000, "WEAK_DEFINES"), (0x10000, "BINDS_TO_WEAK"), (0x20000, "ALLOW_STACK_EXECUTION"),
    (0x40000, "ROOT_SAFE"), (0x80000, "SETUID_SAFE"), (0x100000, "NO_REEXPORTED_DYLIBS"),
    (0x200000, "PIE"), (0x400000, "DEAD_STRIPPABLE_DYLIB"), (0x800000, "HAS_TLV_DESCRIPTORS"),
    (0x1000000, "NO_HEAP_EXECUTION"), (0x2000000, "APP_EXTENSION_SAFE"),
    (0x4000000, "NLIST_OUTOFSYNC_WITH_DYLDINFO"), (0x8000000, "SIM_SUPPORT"),
    (0x8000_0000, "DYLIB_IN_CACHE"),
]

public enum HeaderFlag {
    public static let twoLevel: UInt32 = 0x80
    public static let dylibInCache: UInt32 = 0x8000_0000
}

// MARK: - Load commands

public enum LC {
    public static let reqDyld: UInt32 = 0x8000_0000

    public static let segment: UInt32 = 0x1
    public static let symtab: UInt32 = 0x2
    public static let symseg: UInt32 = 0x3
    public static let thread: UInt32 = 0x4
    public static let unixThread: UInt32 = 0x5
    public static let loadFVMLib: UInt32 = 0x6
    public static let idFVMLib: UInt32 = 0x7
    public static let ident: UInt32 = 0x8
    public static let fvmFile: UInt32 = 0x9
    public static let prepage: UInt32 = 0xa
    public static let dysymtab: UInt32 = 0xb
    public static let loadDylib: UInt32 = 0xc
    public static let idDylib: UInt32 = 0xd
    public static let loadDylinker: UInt32 = 0xe
    public static let idDylinker: UInt32 = 0xf
    public static let preboundDylib: UInt32 = 0x10
    public static let routines: UInt32 = 0x11
    public static let subFramework: UInt32 = 0x12
    public static let subUmbrella: UInt32 = 0x13
    public static let subClient: UInt32 = 0x14
    public static let subLibrary: UInt32 = 0x15
    public static let twoLevelHints: UInt32 = 0x16
    public static let prebindChecksum: UInt32 = 0x17
    public static let loadWeakDylib: UInt32 = 0x18 | reqDyld
    public static let segment64: UInt32 = 0x19
    public static let routines64: UInt32 = 0x1a
    public static let uuid: UInt32 = 0x1b
    public static let rpath: UInt32 = 0x1c | reqDyld
    public static let codeSignature: UInt32 = 0x1d
    public static let segmentSplitInfo: UInt32 = 0x1e
    public static let reexportDylib: UInt32 = 0x1f | reqDyld
    public static let lazyLoadDylib: UInt32 = 0x20
    public static let encryptionInfo: UInt32 = 0x21
    public static let dyldInfo: UInt32 = 0x22
    public static let dyldInfoOnly: UInt32 = 0x22 | reqDyld
    public static let loadUpwardDylib: UInt32 = 0x23 | reqDyld
    public static let versionMinMacOS: UInt32 = 0x24
    public static let versionMinIPhoneOS: UInt32 = 0x25
    public static let functionStarts: UInt32 = 0x26
    public static let dyldEnvironment: UInt32 = 0x27
    public static let main: UInt32 = 0x28 | reqDyld
    public static let dataInCode: UInt32 = 0x29
    public static let sourceVersion: UInt32 = 0x2a
    public static let dylibCodeSignDRs: UInt32 = 0x2b
    public static let encryptionInfo64: UInt32 = 0x2c
    public static let linkerOption: UInt32 = 0x2d
    public static let linkerOptimizationHint: UInt32 = 0x2e
    public static let versionMinTVOS: UInt32 = 0x2f
    public static let versionMinWatchOS: UInt32 = 0x30
    public static let note: UInt32 = 0x31
    public static let buildVersion: UInt32 = 0x32
    public static let dyldExportsTrie: UInt32 = 0x33 | reqDyld
    public static let dyldChainedFixups: UInt32 = 0x34 | reqDyld
    public static let filesetEntry: UInt32 = 0x35 | reqDyld
    public static let atomInfo: UInt32 = 0x36
    public static let functionVariants: UInt32 = 0x37
    public static let functionVariantFixups: UInt32 = 0x38
    public static let targetTriple: UInt32 = 0x39

    static let names: [UInt32: String] = [
        segment: "LC_SEGMENT", symtab: "LC_SYMTAB", symseg: "LC_SYMSEG", thread: "LC_THREAD",
        unixThread: "LC_UNIXTHREAD", loadFVMLib: "LC_LOADFVMLIB", idFVMLib: "LC_IDFVMLIB",
        ident: "LC_IDENT", fvmFile: "LC_FVMFILE", prepage: "LC_PREPAGE", dysymtab: "LC_DYSYMTAB",
        loadDylib: "LC_LOAD_DYLIB", idDylib: "LC_ID_DYLIB", loadDylinker: "LC_LOAD_DYLINKER",
        idDylinker: "LC_ID_DYLINKER", preboundDylib: "LC_PREBOUND_DYLIB", routines: "LC_ROUTINES",
        subFramework: "LC_SUB_FRAMEWORK", subUmbrella: "LC_SUB_UMBRELLA", subClient: "LC_SUB_CLIENT",
        subLibrary: "LC_SUB_LIBRARY", twoLevelHints: "LC_TWOLEVEL_HINTS",
        prebindChecksum: "LC_PREBIND_CKSUM", loadWeakDylib: "LC_LOAD_WEAK_DYLIB",
        segment64: "LC_SEGMENT_64", routines64: "LC_ROUTINES_64", uuid: "LC_UUID", rpath: "LC_RPATH",
        codeSignature: "LC_CODE_SIGNATURE", segmentSplitInfo: "LC_SEGMENT_SPLIT_INFO",
        reexportDylib: "LC_REEXPORT_DYLIB", lazyLoadDylib: "LC_LAZY_LOAD_DYLIB",
        encryptionInfo: "LC_ENCRYPTION_INFO", dyldInfo: "LC_DYLD_INFO", dyldInfoOnly: "LC_DYLD_INFO_ONLY",
        loadUpwardDylib: "LC_LOAD_UPWARD_DYLIB", versionMinMacOS: "LC_VERSION_MIN_MACOSX",
        versionMinIPhoneOS: "LC_VERSION_MIN_IPHONEOS", functionStarts: "LC_FUNCTION_STARTS",
        dyldEnvironment: "LC_DYLD_ENVIRONMENT", main: "LC_MAIN", dataInCode: "LC_DATA_IN_CODE",
        sourceVersion: "LC_SOURCE_VERSION", dylibCodeSignDRs: "LC_DYLIB_CODE_SIGN_DRS",
        encryptionInfo64: "LC_ENCRYPTION_INFO_64", linkerOption: "LC_LINKER_OPTION",
        linkerOptimizationHint: "LC_LINKER_OPTIMIZATION_HINT", versionMinTVOS: "LC_VERSION_MIN_TVOS",
        versionMinWatchOS: "LC_VERSION_MIN_WATCHOS", note: "LC_NOTE", buildVersion: "LC_BUILD_VERSION",
        dyldExportsTrie: "LC_DYLD_EXPORTS_TRIE", dyldChainedFixups: "LC_DYLD_CHAINED_FIXUPS",
        filesetEntry: "LC_FILESET_ENTRY", atomInfo: "LC_ATOM_INFO",
        functionVariants: "LC_FUNCTION_VARIANTS", functionVariantFixups: "LC_FUNCTION_VARIANT_FIXUPS",
        targetTriple: "LC_TARGET_TRIPLE",
    ]

    public static func name(_ command: UInt32) -> String {
        names[command] ?? "LC_UNKNOWN(\(Fmt.hex(command)))"
    }

    public static let dylibCommands: Set<UInt32> = [
        loadDylib, loadWeakDylib, reexportDylib, loadUpwardDylib, lazyLoadDylib, idDylib,
    ]

    public static let linkeditDataCommands: Set<UInt32> = [
        codeSignature, segmentSplitInfo, functionStarts, dataInCode, dylibCodeSignDRs,
        linkerOptimizationHint, dyldExportsTrie, dyldChainedFixups, atomInfo, functionVariants,
        functionVariantFixups,
    ]
}

// MARK: - Platforms and tools

public enum Platform {
    static let names: [UInt32: String] = [
        1: "macOS", 2: "iOS", 3: "tvOS", 4: "watchOS", 5: "bridgeOS", 6: "Mac Catalyst",
        7: "iOS Simulator", 8: "tvOS Simulator", 9: "watchOS Simulator", 10: "DriverKit",
        11: "visionOS", 12: "visionOS Simulator", 13: "firmware", 14: "sepOS",
    ]

    public static func name(_ platform: UInt32) -> String { names[platform] ?? "platform \(platform)" }

    static func forVersionMinCommand(_ command: UInt32) -> UInt32 {
        switch command {
        case LC.versionMinMacOS: return 1
        case LC.versionMinIPhoneOS: return 2
        case LC.versionMinTVOS: return 3
        case LC.versionMinWatchOS: return 4
        default: return 0
        }
    }
}

public enum BuildTool {
    public static func name(_ tool: UInt32) -> String {
        switch tool {
        case 1: return "clang"
        case 2: return "swift"
        case 3: return "ld"
        case 4: return "lld"
        case 1024: return "Metal"
        case 1025: return "AIR lld"
        case 1026: return "AIR NT"
        case 1027: return "AIR NT plugin"
        case 1028: return "AIR pack"
        case 1031: return "GPU archiver"
        case 1032: return "Metal framework"
        default: return "tool \(tool)"
        }
    }
}

// MARK: - Sections

public enum SectionType {
    static let names: [UInt32: String] = [
        0x0: "REGULAR", 0x1: "ZEROFILL", 0x2: "CSTRING_LITERALS", 0x3: "4BYTE_LITERALS",
        0x4: "8BYTE_LITERALS", 0x5: "LITERAL_POINTERS", 0x6: "NON_LAZY_SYMBOL_POINTERS",
        0x7: "LAZY_SYMBOL_POINTERS", 0x8: "SYMBOL_STUBS", 0x9: "MOD_INIT_FUNC_POINTERS",
        0xa: "MOD_TERM_FUNC_POINTERS", 0xb: "COALESCED", 0xc: "GB_ZEROFILL", 0xd: "INTERPOSING",
        0xe: "16BYTE_LITERALS", 0xf: "DTRACE_DOF", 0x10: "LAZY_DYLIB_SYMBOL_POINTERS",
        0x11: "THREAD_LOCAL_REGULAR", 0x12: "THREAD_LOCAL_ZEROFILL", 0x13: "THREAD_LOCAL_VARIABLES",
        0x14: "THREAD_LOCAL_VARIABLE_POINTERS", 0x15: "THREAD_LOCAL_INIT_FUNCTION_POINTERS",
        0x16: "INIT_FUNC_OFFSETS",
    ]

    public static let cStringLiterals: UInt32 = 0x2
    static let zeroFillTypes: Set<UInt32> = [0x1, 0xc, 0x12]

    public static func name(_ type: UInt32) -> String { names[type] ?? "TYPE(\(Fmt.hex(type)))" }
}

let sectionAttributeTable: [(UInt32, String)] = [
    (0x8000_0000, "PURE_INSTRUCTIONS"), (0x4000_0000, "NO_TOC"), (0x2000_0000, "STRIP_STATIC_SYMS"),
    (0x1000_0000, "NO_DEAD_STRIP"), (0x0800_0000, "LIVE_SUPPORT"), (0x0400_0000, "SELF_MODIFYING_CODE"),
    (0x0200_0000, "DEBUG"), (0x400, "SOME_INSTRUCTIONS"), (0x200, "EXT_RELOC"), (0x100, "LOC_RELOC"),
]

let segmentFlagTable: [(UInt32, String)] = [
    (0x1, "HIGHVM"), (0x2, "FVMLIB"), (0x4, "NORELOC"), (0x8, "PROTECTED_VERSION_1"), (0x10, "READONLY"),
]

// MARK: - Symbols

let stabNames: [UInt8: String] = [
    0x20: "GSYM", 0x22: "FNAME", 0x24: "FUN", 0x26: "STSYM", 0x28: "LCSYM", 0x2e: "BNSYM",
    0x30: "AST", 0x3c: "OPT", 0x40: "RSYM", 0x44: "SLINE", 0x4e: "ENSYM", 0x60: "SSYM", 0x64: "SO",
    0x66: "OSO", 0x68: "LIB", 0x80: "LSYM", 0x82: "BINCL", 0x84: "SOL", 0x86: "PARAMS",
    0x88: "VERSION", 0x8a: "OLEVEL", 0xa0: "PSYM", 0xa2: "EINCL", 0xa4: "ENTRY", 0xc0: "LBRAC",
    0xc2: "EXCL", 0xe0: "RBRAC", 0xe2: "BCOMM", 0xe4: "ECOMM", 0xe8: "ECOML", 0xfe: "LENG",
]

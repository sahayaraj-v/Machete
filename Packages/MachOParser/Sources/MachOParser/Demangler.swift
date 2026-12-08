import Darwin

/// Demangles Swift and C++ symbol names using the runtime's demanglers, looked up dynamically.
public enum Demangler {
    private typealias SwiftDemangle = @convention(c) (
        UnsafePointer<CChar>?, Int, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UInt32
    ) -> UnsafeMutablePointer<CChar>?

    private typealias CxaDemangle = @convention(c) (
        UnsafePointer<CChar>?, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UnsafeMutablePointer<Int32>?
    ) -> UnsafeMutablePointer<CChar>?

    // dlsym(RTLD_DEFAULT, …); RTLD_DEFAULT is ((void *)-2) on Darwin.
    private static let swiftDemangle: SwiftDemangle? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "swift_demangle").map { unsafeBitCast($0, to: SwiftDemangle.self) }

    private static let cxaDemangle: CxaDemangle? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__cxa_demangle").map { unsafeBitCast($0, to: CxaDemangle.self) }

    private static let swiftPrefixes = ["$s", "$S", "$e", "_T0", "@__swiftmacro_"]

    /// Returns the demangled form of a symbol, or the input when it is not mangled.
    public static func demangle(_ symbol: String) -> String {
        // Runtime names of Swift classes (as stored in Objective-C metadata), e.g. "_TtC5MyApp4View".
        if symbol.hasPrefix("_Tt"), let fn = swiftDemangle {
            return call(symbol) { fn($0, $1, nil, nil, 0) } ?? symbol
        }
        // Mach-O prepends an underscore to C-level names.
        let name = symbol.hasPrefix("_") ? String(symbol.dropFirst()) : symbol
        if swiftPrefixes.contains(where: name.hasPrefix), let fn = swiftDemangle {
            return call(name) { fn($0, $1, nil, nil, 0) } ?? symbol
        }
        if name.hasPrefix("_Z"), let fn = cxaDemangle {
            return call(name) { pointer, _ in
                var status: Int32 = 0
                return fn(pointer, nil, nil, &status)
            } ?? symbol
        }
        return symbol
    }

    public static func isMangled(_ symbol: String) -> Bool {
        let name = symbol.hasPrefix("_") ? symbol.dropFirst() : Substring(symbol)
        return symbol.hasPrefix("_Tt") || name.hasPrefix("_Z") || swiftPrefixes.contains(where: name.hasPrefix)
    }

    private static func call(_ name: String, _ body: (UnsafePointer<CChar>, Int) -> UnsafeMutablePointer<CChar>?) -> String? {
        name.withCString { pointer in
            guard let result = body(pointer, strlen(pointer)) else { return nil }
            defer { free(result) }
            return String(cString: result)
        }
    }
}

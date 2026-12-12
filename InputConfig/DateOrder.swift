import Foundation

// `<=` and `>=` between two Dates, written here rather than taken from
// Foundation.
//
// The macOS 27.2 SDK gives Date its own `<=` and `>=`, marked back-deployed.
// Built against that SDK, every `a <= b` or `a >= b` on Dates becomes a check
// for macOS 27.2 and, when the check passes, a call into Foundation's copy,
// weakly linked. macOS 27.2 build 26B5091g passes the check and does not
// export `$s10Foundation4DateV2leoiySbAC_ACtFZ` or `…DateV2geoiy…`. The weak
// slot stays null and the call jumps to address 0.
//
// That is the launch crash in `ControllerConnectWatcher.evaluate()`: the
// quiet-period test is `now >= quietUntil`, so the first look, with or
// without a controller, faults. `<` and `==` are present on that build, so
// these operators stand on `<`. Declared in this module, Swift picks them for
// every Date comparison here, and the binary does not import Foundation's.
extension Date {
    @inline(__always) static func <= (lhs: Date, rhs: Date) -> Bool { !(rhs < lhs) }
    @inline(__always) static func >= (lhs: Date, rhs: Date) -> Bool { !(lhs < rhs) }
}

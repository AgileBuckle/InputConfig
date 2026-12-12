import Foundation

// Ordering two Dates without Foundation's `<=` and `>=`.
//
// The macOS 27.2 SDK back-deploys those operators. Built against it, each
// comparison checks for macOS 27.2 and then calls Foundation through a weak
// import. Seed 26B5091g passes the check and does not export the symbols, so
// the call jumps to address 0. That is the launch crash in
// `ControllerConnectWatcher.evaluate()` (`now >= quietUntil`), with or
// without a controller.
//
// These are methods, not operators. Operators would be extra overloads of
// `<=` and `>=` for every comparison in the app, and Xcode 26.6 then fails
// to type-check several large expressions. `<` is present on that seed;
// comparing the reference intervals is the same order, equal dates included.
extension Date {
    func isOnOrBefore(_ other: Date) -> Bool { timeIntervalSince(other) <= 0 }
    func isOnOrAfter(_ other: Date) -> Bool { timeIntervalSince(other) >= 0 }
}

import Foundation

/// Locks the screen at once, as Control-Command-Q does. macOS has no public
/// call for it: `SACLockScreenImmediate` in login.framework is private, so it
/// is looked up at run time and the command says so when it is missing.
enum LockScreen {
    private typealias Lock = @convention(c) () -> Int32

    private static let lock: Lock? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let symbol = dlsym(handle, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(symbol, to: Lock.self)
    }()

    static var isAvailable: Bool { lock != nil }

    static func now() -> Bool { lock?() == 0 }
}

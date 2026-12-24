import Darwin
import Foundation

/// Waits for another process of this user to end and says how it ended.
enum ProcessExit: Equatable {
    case exited(Int32)
    case signaled(Int32)
    /// It ended, but macOS did not say how.
    case unknown

    /// The process crashed. SIGKILL is not a crash: Force Quit sends it.
    var isCrash: Bool {
        guard case .signaled(let number) = self else { return false }
        return [SIGILL, SIGTRAP, SIGABRT, SIGFPE, SIGBUS, SIGSEGV, SIGSYS].contains(number)
    }

    init(waitStatus status: Int32) {
        let number = status & 0x7f
        self = number == 0 ? .exited((status >> 8) & 0xff) : .signaled(number)
    }

    // The imported constants do not fit `fflags` without a trap.
    private static let noteExit: UInt32 = 0x8000_0000
    private static let noteExitStatus: UInt32 = 0x0400_0000

    /// Blocks until `pid` ends. `DispatchSource` reports only that it ended,
    /// not the status, so this uses the kernel queue below it.
    static func wait(for pid: pid_t) -> ProcessExit {
        let queue = kqueue()
        guard queue >= 0 else { return poll(pid) }
        defer { close(queue) }
        for (flags, hasStatus) in [(noteExit | noteExitStatus, true), (noteExit, false)] {
            var change = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD), fflags: flags, data: 0, udata: nil)
            guard kevent(queue, &change, 1, nil, 0, nil) == 0 else {
                // It went before the watch was set up.
                if errno == ESRCH { return .unknown }
                continue
            }
            var event = kevent()
            var count: Int32
            repeat { count = kevent(queue, nil, 0, &event, 1, nil) } while count < 0 && errno == EINTR
            guard count == 1 else { return poll(pid) }
            return hasStatus ? ProcessExit(waitStatus: Int32(truncatingIfNeeded: event.data)) : .unknown
        }
        return poll(pid)
    }

    private static func poll(_ pid: pid_t) -> ProcessExit {
        while kill(pid, 0) == 0 || errno == EPERM { sleep(1) }
        return .unknown
    }
}

import Foundation

enum MonotonicClock {
    /// Seconds since an arbitrary point, from `CLOCK_MONOTONIC`: it is not moved by changes of the wall clock and, unlike
    /// `ProcessInfo.systemUptime` (`CLOCK_UPTIME_RAW`), keeps counting while the device sleeps.
    static func now() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }
}

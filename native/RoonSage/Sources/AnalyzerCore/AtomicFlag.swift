import AudioAnalysis
import Foundation
#if canImport(os)
import os
#endif

/// Thread-safe boolean flag for worker cancellation across Swift concurrency tasks.
/// Replaces unsynchronized `private var cancelled = false` properties that race
/// between `@MainActor` cancel actions and background worker loops.
public final class AtomicFlag: Sendable {
    private let lock: OSAllocatedUnfairLock<Bool>

    public init(_ initial: Bool = false) {
        lock = OSAllocatedUnfairLock(initialState: initial)
    }

    public func get() -> Bool {
        lock.withLock { $0 }
    }

    public func set(_ value: Bool) {
        lock.withLock { $0 = value }
    }
}

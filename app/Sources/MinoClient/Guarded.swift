import Foundation

/// A stored value read and written one at a time, for state one queue changes
/// while another reads it: the executor's held keys change on `mino.exec`, and
/// main asks for them on every mouse move. Unguarded, a read during a write can
/// free the array twice.
///
/// Guards single reads and writes, not a read followed by a write: only one
/// queue may change the value. Recursive, so a signal handler that releases
/// held keys never waits for the thread it interrupted.
@propertyWrapper
public final class Guarded<Value>: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var value: Value

    public init(wrappedValue: Value) { value = wrappedValue }

    public var wrappedValue: Value {
        get { lock.withLock { value } }
        set {
            // The old value is let go after the lock: its deinit may read us.
            let old = lock.withLock { () -> Value in
                defer { value = newValue }
                return value
            }
            _ = old
        }
    }
}

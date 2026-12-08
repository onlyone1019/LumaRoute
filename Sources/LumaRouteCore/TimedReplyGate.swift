import Foundation

/// Thread-safe one-shot reply gate paired with an active DispatchSourceTimer.
/// Always activates the timer before cancellation so libdispatch never releases a suspended source.
public final class TimedReplyGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var timer: DispatchSourceTimer?

    public init(_ continuation: CheckedContinuation<Value, Error>) {
        self.continuation = continuation
    }

    public func armTimeout(_ timeout: TimeInterval, queue: DispatchQueue = .global(), onTimeout: @escaping @Sendable () -> Error) {
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + max(0, timeout))
        source.setEventHandler {
            self.fail(onTimeout())
        }
        // Activate before locking/cancelling so every release path sees a resumed DispatchSource.
        source.resume()
        lock.lock()
        if continuation == nil {
            lock.unlock()
            source.cancel()
            return
        }
        let previous = timer
        timer = source
        lock.unlock()
        previous?.cancel()
    }

    public func finish(_ value: Value) {
        lock.lock()
        let c = continuation; continuation = nil
        let source = timer; timer = nil
        lock.unlock()
        source?.cancel()
        c?.resume(returning: value)
    }

    public func fail(_ error: Error) {
        lock.lock()
        let c = continuation; continuation = nil
        let source = timer; timer = nil
        lock.unlock()
        source?.cancel()
        c?.resume(throwing: error)
    }
}

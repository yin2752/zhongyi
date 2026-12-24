import Foundation

package enum BoundedTaskJoinTiming {
    @TaskLocal package static var customSleep: (@Sendable (Duration) async throws -> Void)?

    package static var sleep: @Sendable (Duration) async throws -> Void {
        Self.customSleep ?? Self.defaultSleep
    }

    package static func nanoseconds(from duration: Duration) -> UInt64 {
        let (seconds, attoseconds) = duration.components
        guard seconds >= 0 else { return 0 }
        let secNanos = UInt64(seconds).multipliedReportingOverflow(by: 1_000_000_000)
        guard !secNanos.overflow else { return UInt64.max }
        let fracNanos = UInt64(max(0, attoseconds / 1_000_000_000))
        let total = secNanos.partialValue.addingReportingOverflow(fracNanos)
        return total.overflow ? UInt64.max : total.partialValue
    }

    @inline(never)
    package static func defaultSleep(_ duration: Duration) async throws {
        try await Task.sleep(nanoseconds: Self.nanoseconds(from: duration))
    }
}

package enum BoundedTaskJoinOutcome<Value: Sendable> {
    case value(Value)
    case failure(any Error)
    case timedOut
}

package final class BoundedTaskJoin<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let sourceTask: Task<Value, Error>
    private var outcome: BoundedTaskJoinOutcome<Value>?
    private var continuation: CheckedContinuation<BoundedTaskJoinOutcome<Value>, Never>?
    private var observerTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var timeoutWorkItem: DispatchWorkItem?

    package init(sourceTask: Task<Value, Error>) {
        self.sourceTask = sourceTask
    }

    package func value(
        joinGrace: Duration?,
        sleep: (@Sendable (Duration) async throws -> Void)? = nil)
        async -> BoundedTaskJoinOutcome<Value>
    {
        let resolvedCustomSleep = sleep ?? BoundedTaskJoinTiming.customSleep
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                self.lock.lock()
                if let outcome = self.outcome {
                    self.lock.unlock()
                    continuation.resume(returning: outcome)
                    return
                }

                self.continuation = continuation
                let sourceTask = self.sourceTask
                self.observerTask = Task { [weak self] in
                    do {
                        let value = try await sourceTask.value
                        self?.resolve(.value(value), cancelSource: false)
                    } catch {
                        self?.resolve(.failure(error), cancelSource: false)
                    }
                }
                if let joinGrace {
                    if let resolvedCustomSleep {
                        self.timeoutTask = Task { [weak self] in
                            do {
                                if joinGrace > .zero {
                                    try await resolvedCustomSleep(joinGrace)
                                }
                                self?.resolve(.timedOut, cancelSource: true)
                            } catch {
                                // The source completed or the caller canceled the race.
                            }
                        }
                    } else {
                        let workItem = DispatchWorkItem { [weak self] in
                            self?.resolve(.timedOut, cancelSource: true)
                        }
                        self.timeoutWorkItem = workItem
                        let nanos = BoundedTaskJoinTiming.nanoseconds(from: joinGrace)
                        let delaySeconds = Double(nanos) / 1_000_000_000.0
                        if delaySeconds <= 0 {
                            DispatchQueue.global().async(execute: workItem)
                        } else {
                            DispatchQueue.global().asyncAfter(deadline: .now() + delaySeconds, execute: workItem)
                        }
                    }
                }
                self.lock.unlock()
            }
        } onCancel: {
            self.resolve(.failure(CancellationError()), cancelSource: true)
        }
    }

    private func resolve(_ outcome: BoundedTaskJoinOutcome<Value>, cancelSource: Bool) {
        self.lock.lock()
        guard self.outcome == nil else {
            self.lock.unlock()
            return
        }

        self.outcome = outcome
        let continuation = self.continuation
        self.continuation = nil
        let observerTask = self.observerTask
        let timeoutTask = self.timeoutTask
        let timeoutWorkItem = self.timeoutWorkItem
        self.observerTask = nil
        self.timeoutTask = nil
        self.timeoutWorkItem = nil
        self.lock.unlock()

        // Cancellation handlers can block. Publish the result and request source
        // cancellation off the caller's thread, including before registration.
        continuation?.resume(returning: outcome)
        if cancelSource {
            let sourceTask = self.sourceTask
            DispatchQueue.global().async { sourceTask.cancel() }
        }
        observerTask?.cancel()
        timeoutTask?.cancel()
        timeoutWorkItem?.cancel()
    }
}

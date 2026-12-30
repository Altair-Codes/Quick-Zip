import Foundation

public enum TaskPhase: String, Sendable, Equatable, Codable {
    case preparing
    case waitingForPassword
    case running
    case cancelling
    case finalizing
    case succeeded
    case cancelled
    case failed
}

public struct TaskProgress: Sendable, Equatable {
    public let taskID: UUID
    public let phase: TaskPhase
    public let processedBytes: UInt64
    public let totalBytes: UInt64?
    public let processedItems: Int
    public let totalItems: Int?
    public let currentItemName: String?

    public var fractionCompleted: Double? {
        guard let total = totalBytes, total > 0 else { return nil }
        return min(1.0, max(0.0, Double(processedBytes) / Double(total)))
    }

    public init(
        taskID: UUID,
        phase: TaskPhase,
        processedBytes: UInt64 = 0,
        totalBytes: UInt64? = nil,
        processedItems: Int = 0,
        totalItems: Int? = nil,
        currentItemName: String? = nil
    ) {
        self.taskID = taskID
        self.phase = phase
        self.processedBytes = processedBytes
        self.totalBytes = totalBytes
        self.processedItems = processedItems
        self.totalItems = totalItems
        self.currentItemName = currentItemName
    }
}

/// Coalesces high-frequency progress updates to at most 5 Hz (every 200 ms), always keeping only the latest value.
/// Phase transitions and terminal states are emitted immediately.
public final class ProgressThrottler: @unchecked Sendable {
    private let lock = NSLock()
    private let minIntervalNs: UInt64
    private let sink: @Sendable (TaskProgress) -> Void
    private var lastEmitNs: UInt64 = 0
    private var lastPhase: TaskPhase?
    private var stopped = false

    public init(
        maxFrequencyHz: Double = 5.0,
        sink: @escaping @Sendable (TaskProgress) -> Void
    ) {
        let hz = max(1.0, maxFrequencyHz)
        self.minIntervalNs = UInt64(1_000_000_000.0 / hz)
        self.sink = sink
    }

    public func publish(_ progress: TaskProgress, force: Bool = false) {
        let now = DispatchTime.now().uptimeNanoseconds
        let shouldEmit: Bool
        lock.lock()
        if stopped {
            shouldEmit = false
        } else {
            let phaseChanged = (lastPhase != progress.phase)
            let isTerminal = (progress.phase == .succeeded || progress.phase == .cancelled || progress.phase == .failed)
            if force || phaseChanged || isTerminal || (now &- lastEmitNs) >= minIntervalNs {
                lastEmitNs = now
                lastPhase = progress.phase
                shouldEmit = true
                if isTerminal {
                    stopped = true
                }
            } else {
                shouldEmit = false
            }
        }
        lock.unlock()

        if shouldEmit {
            sink(progress)
        }
    }

    /// Prevents any further callbacks from being delivered after task teardown or window close.
    public func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }
}

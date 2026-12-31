import Foundation
import os

/// Thread-safe generation counter used to discard queued background log batches
/// created before a user clear action or session reset.
public final class LogEpoch: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: UInt64(0))

    public init() {}

    public var current: UInt64 {
        state.withLock { $0 }
    }

    @discardableResult
    public func advance() -> UInt64 {
        state.withLock { value in
            value &+= 1
            return value
        }
    }
}

/// Retention and batch-trimming policy for in-memory logs.
public enum LogRetention {
    public static let maxCount = 800

    public static func append(_ batch: [LogItem], to logs: inout [LogItem], limit: Int = maxCount) {
        guard !batch.isEmpty, limit > 0 else { return }
        if batch.count >= limit {
            logs = Array(batch.suffix(limit))
            return
        }
        let overflow = logs.count + batch.count - limit
        if overflow > 0 {
            logs.removeFirst(overflow)
        }
        logs.append(contentsOf: batch)
    }
}

/// Shared log level and keyword filter preserving exact LogsPage semantics.
public enum LogFilter {
    public static func filter(_ logs: [LogItem], selection: String, query: String) -> [LogItem] {
        let matchAll = selection == "全部"
        let targetLevel = selection.uppercased()
        let includeDNS = selection == "Info"
        let hasQuery = !query.isEmpty
        if matchAll && !hasQuery {
            return logs
        }
        return logs.filter { item in
            let levelMatch = matchAll || item.level == targetLevel || (includeDNS && item.level == "DNS")
            guard levelMatch else { return false }
            return !hasQuery
                || item.text.localizedCaseInsensitiveContains(query)
                || item.level.localizedCaseInsensitiveContains(query)
        }
    }
}

/// Consumes sanitized `LiveLog` items off the main actor and flushes `LogItem` batches
/// whenever either the batch count cap or flush timer window is reached.
public enum LiveLogBatcher {
    public static let defaultBatchSize = 32
    public static let defaultFlushInterval: Duration = .milliseconds(100)

    public static func consume<S: AsyncSequence & Sendable>(
        _ stream: S,
        epoch: LogEpoch,
        maxBatchSize: Int = defaultBatchSize,
        flushInterval: Duration = defaultFlushInterval,
        onBatch: @escaping @Sendable ([LogItem], UInt64) async -> Void
    ) async throws where S.Element == LiveLog {
        let accumulator = BatchAccumulator(
            epoch: epoch,
            maxBatchSize: maxBatchSize,
            flushInterval: flushInterval,
            onBatch: onBatch
        )
        try await withTaskCancellationHandler {
            do {
                for try await log in stream {
                    try Task.checkCancellation()
                    await accumulator.append(log)
                }
                try Task.checkCancellation()
                await accumulator.finish()
            } catch {
                await accumulator.cancel()
                throw error
            }
        } onCancel: {
            Task { await accumulator.cancel() }
        }
    }
}

private actor BatchAccumulator {
    private var items: [LogItem] = []
    private var batchEpoch: UInt64
    private var timerTask: Task<Void, Never>?
    private var isFlushing = false
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []
    private let epoch: LogEpoch
    private let maxBatchSize: Int
    private let flushInterval: Duration
    private let onBatch: @Sendable ([LogItem], UInt64) async -> Void

    init(
        epoch: LogEpoch,
        maxBatchSize: Int,
        flushInterval: Duration,
        onBatch: @escaping @Sendable ([LogItem], UInt64) async -> Void
    ) {
        self.epoch = epoch
        self.batchEpoch = epoch.current
        self.maxBatchSize = max(1, maxBatchSize)
        self.flushInterval = flushInterval
        self.onBatch = onBatch
    }

    func append(_ log: LiveLog) async {
        let currentEpoch = epoch.current
        if currentEpoch != batchEpoch {
            items.removeAll(keepingCapacity: true)
            batchEpoch = currentEpoch
            cancelTimer()
        }
        items.append(LogItem(log.normalizedLevel, log.sanitized))
        if items.count >= maxBatchSize {
            await flush()
        } else if timerTask == nil && !isFlushing {
            scheduleTimer()
        }
    }

    func finish() async {
        cancelTimer()
        if isFlushing {
            await withCheckedContinuation { drainWaiters.append($0) }
        }
        await flush(drainAll: true)
    }

    func cancel() {
        cancelTimer()
        items.removeAll()
        resumeWaiters()
    }

    private func scheduleTimer() {
        let interval = flushInterval
        timerTask = Task { [weak self] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, let self else { return }
            await self.flushFromTimer()
        }
    }

    private func flushFromTimer() async {
        timerTask = nil
        await flush()
    }

    private func flush(drainAll: Bool = false) async {
        cancelTimer()
        guard !isFlushing else { return }
        isFlushing = true
        defer {
            isFlushing = false
            resumeWaiters()
        }
        while !items.isEmpty {
            guard !Task.isCancelled else {
                items.removeAll()
                return
            }
            let batch = items
            let capturedEpoch = batchEpoch
            items.removeAll(keepingCapacity: true)
            guard capturedEpoch == epoch.current else { continue }
            await onBatch(batch, capturedEpoch)
            if !drainAll && items.count < maxBatchSize {
                if !items.isEmpty && timerTask == nil {
                    scheduleTimer()
                }
                break
            }
        }
    }

    private func cancelTimer() {
        timerTask?.cancel()
        timerTask = nil
    }

    private func resumeWaiters() {
        guard !drainWaiters.isEmpty else { return }
        let waiters = drainWaiters
        drainWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

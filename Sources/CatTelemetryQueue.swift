import Foundation

enum CatTelemetryResult { case accepted, rejoin, retry, rejected }

/// Serial, memory-only outbox for one logical call. Keep the issuing token and
/// destination with each sample, even when the associated room has migrated.
final class CatTelemetryQueue: @unchecked Sendable {
    typealias Send = (CatGatewayTelemetryRequest) async -> CatTelemetryResult
    private struct Item {
        let sample: CatGatewayTelemetryRequest
        let queued: TimeInterval
        let send: Send
        let invalidate: @MainActor () -> Void
    }

    private let lock = NSLock()
    private let now: () -> TimeInterval
    private let sleep: (UInt64) async -> Void
    private let capacity: Int
    private var pending: [Item] = []
    private var worker: Task<Void, Never>?
    private var finish: (seq: Int, deadline: TimeInterval)?

    init(capacity: Int = 120,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         sleep: @escaping (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0) }) {
        self.capacity = max(2, capacity)
        self.now = now
        self.sleep = sleep
    }

    // Synchronous submission keeps ordering by sampleSeq even when tasks are
    // scheduled out of order. The single in-flight sample is held by drain().
    func submit(_ sample: CatGatewayTelemetryRequest, send: @escaping Send,
                onRejoin: @escaping @MainActor () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        let time = now()
        if sample.event == "leave", let seq = sample.sampleSeq {
            finish = (seq, time + 5)
        }
        if pending.count >= capacity {
            if let stats = pending.firstIndex(where: { $0.sample.event == "stats" }) {
                pending.remove(at: stats)
            } else if sample.event == "stats" { return }
            else { pending.removeFirst() }
        }
        pending.append(Item(sample: sample, queued: time, send: send, invalidate: onRejoin))
        if worker == nil { worker = Task { await self.drain() } }
    }

    var active: Task<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        return worker
    }

    private func next() -> Item? {
        lock.lock()
        defer { lock.unlock() }
        guard !pending.isEmpty else {
            worker = nil
            finish = nil
            return nil
        }
        return pending.removeFirst()
    }

    private func deadline(_ item: Item) -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        let expiry = item.queued + 120
        guard let finish, let seq = item.sample.sampleSeq, seq <= finish.seq else { return expiry }
        // Reserve one request timeout for leave. Do not close this outbox as
        // the same logical call can reattach with higher sequence numbers.
        return min(expiry, finish.deadline - (seq == finish.seq ? 0 : 2))
    }

    private func drain() async {
        while let item = next() {
            var sample = item.sample
            var delay = 0.15
            for attempt in 1...120 {
                let time = now()
                guard time < deadline(item) else { break }
                sample.uploadAttempt = attempt
                sample.replayed = attempt > 1 || time - item.queued >= 1
                let result = await item.send(sample)
                if result == .rejoin && sample.event != "leave" { await item.invalidate() }
                guard result == .retry, attempt < 120 else { break }
                let remaining = deadline(item) - now()
                guard remaining > delay else { break }
                await sleep(UInt64(delay * 1_000_000_000))
                delay = min(2, delay * 2)
            }
        }
    }
}

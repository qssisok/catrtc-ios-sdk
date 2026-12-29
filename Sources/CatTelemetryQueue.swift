import Foundation

enum CatTelemetryResult { case accepted, rejoin, retry, rejected, split }

/// Serial, memory-only outbox for one logical call. Keep the issuing token and
/// destination with each sample, even when the associated room has migrated.
final class CatTelemetryQueue: @unchecked Sendable {
    typealias Send = (CatGatewayTelemetryRequest) async -> CatTelemetryResult
    struct Destination {
        let gateway: CatGatewayClient
        let token: String
    }
    private struct Item {
        let destination: Destination?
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
    // scheduled out of order. The in-flight group is held by drain().
    func submit(_ sample: CatGatewayTelemetryRequest, destination: Destination? = nil, send: @escaping Send,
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
        pending.append(Item(destination: destination, sample: sample, queued: time, send: send, invalidate: onRejoin))
        if worker == nil { worker = Task { await self.drain() } }
    }

    var active: Task<Void, Never>? {
        lock.lock()
        defer { lock.unlock() }
        return worker
    }

    private func next() -> [Item]? {
        lock.lock()
        defer { lock.unlock() }
        guard !pending.isEmpty else {
            worker = nil
            finish = nil
            return nil
        }
        let first = pending.removeFirst()
        var group = [first]
        // Never wait to fill a batch. Bind queued reports to the exact issuing
        // gateway and media ticket, even during a reconnect or route migration.
        guard let dest = first.destination, dest.gateway.supportsTelemetryBatch,
              first.sample.event == "stats", first.sample.callID != nil else { return group }
        while group.count < 16, let next = pending.first,
              next.destination?.gateway === dest.gateway, next.destination?.token == dest.token,
              next.sample.callID == first.sample.callID, next.sample.uid == first.sample.uid,
              next.sample.roomId == first.sample.roomId,
              next.sample.event == "stats" || next.sample.event == "leave" {
            group.append(pending.removeFirst())
            if next.sample.event == "leave" { break }
        }
        return group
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
        while let items = next() { await deliver(items) }
    }

    private func deliver(_ items: [Item]) async {
        guard let first = items.first, let last = items.last else { return }
        // A final batch can use the time reserved for leave because it
        // carries leave itself. Otherwise retain the single-request budget.
        var delay = 0.15
        for attempt in 1...120 {
            let time = now()
            if time >= first.queued + 120 && items.count > 1 {
                await deliver(Array(items.dropFirst()))
                return
            }
            guard time < deadline(last) else { return }
            let samples = items.enumerated().map { index, item in
                var sample = item.sample
                sample.uploadAttempt = attempt
                sample.replayed = index < items.count - 1 || attempt > 1 || time - item.queued >= 1
                return sample
            }
            let result: CatTelemetryResult
            if samples.count > 1, let dest = first.destination {
                result = await dest.gateway.sendTelemetryGroup(samples, token: dest.token)
                if result == .split {
                    for item in items { await deliver([item]) }
                    return
                }
            } else {
                result = await first.send(samples[0])
            }
            if result == .rejoin && last.sample.event != "leave" { await first.invalidate() }
            guard result == .retry, attempt < 120 else { return }
            let remaining = deadline(last) - now()
            guard remaining > delay else { return }
            await sleep(UInt64(delay * 1_000_000_000))
            delay = min(2, delay * 2)
        }
    }
}

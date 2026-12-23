import Foundation

/// Only nudge NetEq's lower bound. Keep policy independent of measured delay.
struct CatReceiverWindow {
    struct Stats {
        let us: Double
        let samples: UInt64?
        let delay: Double?
        let target: Double?
        let nacks: UInt?
        let concealed: UInt64?
        let jitter: Double?
        let source: UInt
    }

    struct Interval {
        var actual: Int?
        var target: Int?
        var nacks: Int?
        var emitted: Int?
        var concealed: Int?
    }

    private struct Policy {
        var floor = 0
        var applied: Int?
        var healthy = 0
        var bad = 0
        var age = 0

        mutating func observe(_ row: Stats, old: Stats, count: Double) {
            guard count > 0, let jitter = row.jitter, jitter.isFinite, jitter >= 0 else { return }
            let plc: Double?
            if let end = row.concealed, let start = old.concealed, end >= start {
                plc = Double(end - start) / count
            } else { plc = nil }
            // Bursts with late packets benefit from a little extra time.
            // Persistent loss without much arrival variation does not.
            if jitter >= 0.065 && (plc ?? 0) >= 0.08 {
                healthy = 0
                bad = 0
                floor = max(80, floor)
            } else if jitter >= 0.025 || (jitter >= 0.008 && (plc ?? 0) > 0.025) {
                healthy = 0
                bad += 1
                if bad >= 2 {
                    floor = min(100, max(40, floor + 20))
                    bad = 0
                }
            } else {
                bad = 0
                if jitter < 0.016 {
                    healthy += 1
                    if healthy >= 4 {
                        floor = max(0, floor - 20)
                        healthy = 0
                    }
                } else { healthy = 0 }
            }
        }
    }
    private var last = [String: Stats]()
    private var policies = [String: Policy]()

    mutating func sample(_ rows: [String: Stats], apply: (UInt, Int) -> Bool = Self.applyDelay) -> Interval {
        defer { last = rows }
        var next = [String: Policy]()
        var delay = 0.0, target = 0.0, total = 0.0
        var nacks: Int? = rows.isEmpty ? nil : 0
        var complete = true
        var plc: Int? = rows.keys == last.keys ? 0 : nil
        for (key, row) in rows {
            var policy = policies[key] ?? Policy()
            defer {
                policy.age += 1
                if row.source > 0 && (policy.applied != policy.floor || policy.age >= 10) {
                    policy.applied = apply(row.source, policy.floor) ? policy.floor : nil
                    policy.age = 0
                }
                next[key] = policy
            }
            guard let old = last[key], old.source == row.source, row.us > old.us, row.us - old.us < 5_000_000 else {
                complete = false
                nacks = nil
                if last[key]?.source != row.source || row.us != last[key]?.us { policy = Policy() }
                continue
            }
            if let n = row.nacks, let before = old.nacks, n >= before, let sum = nacks,
               n - before <= UInt(Int.max - sum) {
                nacks = sum + Int(n - before)
            } else { nacks = nil }
            guard let end = row.samples, let start = old.samples, end >= start else {
                complete = false
                continue
            }
            let count = Double(end - start)
            if let a = row.concealed, let b = old.concealed, a >= b,
               a - b <= end - start, let sum = plc, a - b <= UInt64(Int.max - sum) {
                plc = sum + Int(a - b)
            } else { plc = nil }
            guard count > 0 else { continue }
            policy.observe(row, old: old, count: count)
            total += count
            if let x = row.delay, let y = old.delay, x >= y, y >= 0 { delay += x - y }
            else { delay = .nan }
            if let x = row.target, let y = old.target, x >= y, y >= 0 { target += x - y }
            else { target = .nan }
        }
        policies = next
        func ms(_ seconds: Double) -> Int? {
            guard complete, total > 0 else { return nil }
            let value = 1000 * seconds / total
            return value >= 0 && value < 3_600_000 ? Int(value.rounded()) : nil
        }
        let paired = complete && plc != nil && total > 0 && total < Double(Int.max)
        return Interval(actual: ms(delay), target: ms(target), nacks: nacks,
                        emitted: paired ? Int(total) : nil, concealed: paired ? plc : nil)
    }

    private static func applyDelay(_ source: UInt, _ ms: Int) -> Bool {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        let selector = NSSelectorFromString("applyDelay:toSSRC:")
        guard let cls = NSClassFromString("CatRTCAudioRateV1") as? NSObject.Type,
              cls.responds(to: selector), source <= UInt32.max else { return false }
        let result = cls.perform(selector, with: NSNumber(value: ms), with: NSNumber(value: source))
        return (result?.takeUnretainedValue() as? NSNumber)?.intValue == ms
        #else
        return false
        #endif
    }
}

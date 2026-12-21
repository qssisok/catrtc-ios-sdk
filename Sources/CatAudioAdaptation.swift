import Foundation

/// Level is a budget, not a throughput measurement. Only fresh reports from
/// the publisher's own remote-inbound RTP stats can change it.
struct CatAudioBudget {
    enum Level: String { case good, strained, poor }
    private(set) var level = Level.good
    private var healthy = 0
    private var stressed = 0
    private var lastSequence: UInt64?
    private var lastTime: Double?

    func kbps(_ profile: CatAudioProfile) -> Int {
        let full = profile == .voiceChat ? 48 : (profile == .musicStereo ? 128 : 192)
        switch level {
        case .good: return full
        case .strained: return full * 3 / 4
        case .poor: return full / 2
        }
    }

    mutating func observe(timestamp: Double, sequence: UInt64?, loss: Double?, rtt: Double?) -> Bool {
        let fraction = loss.flatMap { (0...1).contains($0) ? $0 : nil }
        let seconds = rtt.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        guard timestamp.isFinite, fraction != nil || seconds != nil else { return false }
        if let lastTime, timestamp <= lastTime { return false }
        if let seq = sequence, let lastSequence, seq == lastSequence { return false }
        if let lastTime, timestamp - lastTime > 5_000_000 {
            healthy = 0
            stressed = 0
        }
        lastTime = timestamp
        lastSequence = sequence
        if (fraction ?? 0) >= 0.10 || (seconds ?? 0) >= 0.5 {
            stressed = 0
            healthy = 0
            level = .poor
        } else if (fraction ?? 0) >= 0.03 || (seconds ?? 0) >= 0.25 {
            healthy = 0
            stressed = min(2, stressed + 1)
            if stressed == 2 && level == .good { level = .strained }
        } else {
            stressed = 0
            healthy += 1
            if healthy == 6 {
                level = level == .poor ? .strained : .good
                healthy = 0
            }
        }
        return true
    }
}

struct CatConcealmentWindow {
    struct Sample {
        let time: Double
        let count: UInt64
    }
    private var previous = [String: Sample]()
    mutating func sample(_ now: [String: Sample]) -> Int? {
        defer { previous = now }
        guard !now.isEmpty else { return nil }
        var total = 0
        for (id, value) in now {
            guard let prior = previous[id], value.time > prior.time,
                  value.time - prior.time < 5_000_000, value.count >= prior.count,
                  let diff = Int(exactly: value.count - prior.count),
                  diff <= Int.max - total else { return nil }
            total += diff
        }
        return total
    }
}

/// The iPhone slice adds a single operation that checks the exact active
/// audio SSRC and reads back the RTP parameters. Other slices keep WebRTC's
/// native control. No private LiveKit property access or track replacement.
struct CatAudioSender {
    /// After a re-publish the last report for the previous stream may still be present.
    /// Accept a missing source identifier only when WebRTC names this exact outbound stat.
    static func matches(ssrc: UInt, outboundID: String, source: UInt?, localID: String?) -> Bool {
        guard ssrc > 0 else { return false }
        if let source, source != ssrc { return false }
        if let localID, !localID.isEmpty { return localID == outboundID }
        return source == ssrc
    }

    private var identity: UInt?
    private var budget = CatAudioBudget()
    private var applied: Int?
    private var age = 0

    mutating func update(ssrc: UInt?, profile: CatAudioProfile, timestamp: Double?,
                         sequence: UInt64?, loss: Double?, rtt: Double?,
                         apply: (UInt, Int) -> Bool = Self.setRate) -> (String?, Int?) {
        if ssrc != identity {
            self = CatAudioSender()
            identity = ssrc
        }
        guard let ssrc, ssrc > 0 else { return (nil, nil) }
        let fresh = timestamp.map { budget.observe(timestamp: $0, sequence: sequence, loss: loss, rtt: rtt) } ?? false
        let next = budget.kbps(profile)
        age += 1
        if applied != next || age >= 10 {
            applied = apply(ssrc, next) ? next : nil
            age = 0
        }
        return (fresh ? budget.level.rawValue : nil, applied)
    }

    private static func setRate(_ ssrc: UInt, _ kbps: Int) -> Bool {
        #if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
        let selector = NSSelectorFromString("applyRate:toSSRC:")
        guard let cls = NSClassFromString("CatRTCAudioRateV1") as? NSObject.Type,
              cls.responds(to: selector), ssrc <= UInt32.max else { return false }
        let bps = kbps * 1000
        let actual = cls.perform(selector, with: NSNumber(value: bps), with: NSNumber(value: ssrc))?.takeUnretainedValue()
        return (actual as? NSNumber)?.intValue == bps
        #else
        return false
        #endif
    }
}

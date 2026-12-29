import Foundation

/// Local publisher ICE and RTP clocks advance independently of RTCP. During
/// congestion RTCP can lag several seconds behind already queued audio.
struct CatAudioPath {
    let pair: String
    let time: Double
    let responses: UInt64?
    let rtt: Double?
    let packets: UInt64?
    let wait: Double?
    let discarded: UInt?

    func pressure(after previous: Self?) -> CatAudioBudget.Level? {
        guard time.isFinite, !pair.isEmpty else { return nil }
        let old = previous.flatMap { $0.pair == pair ? $0 : nil }
        if let old, old.time >= time { return nil }
        var warning = false
        if let rtt, rtt.isFinite, rtt > 0, let responses, responses > 0,
           responses > (old?.responses ?? 0) {
            if rtt >= 0.45 { return .poor }
            warning = rtt >= 0.25
        }
        // Never subtract counters from different pairs or across long gaps.
        if let old, time - old.time < 5_000_000, let packets, let count = old.packets,
           packets >= count {
            let sent = Double(packets - count)
            if let discarded, let before = old.discarded, discarded > before {
                let lost = Double(discarded - before)
                if lost >= 3 && lost / (sent + lost) >= 0.1 { return .poor }
                warning = true
            }
            if sent >= 8, let wait, wait.isFinite, let before = old.wait, before >= 0, wait >= before {
                let delay = (wait - before) / sent
                if delay >= 0.06 { return .poor }
                warning = warning || delay >= 0.03
            }
        }
        return warning ? .strained : nil
    }
}

/// Level is a budget, not a throughput measurement.
struct CatAudioBudget {
    enum Level: String { case good, strained, poor }
    private(set) var level = Level.good
    private var healthy = 0
    private var stressed = 0
    private var lastSequence: UInt64?
    private var lastTime: Double?
    private var lastHeavyLoss: Double?
    private var burstLimited = false

    func kbps(_ profile: CatAudioProfile) -> Int {
        let full = profile == .voiceChat ? 48 : (profile == .musicStereo ? 128 : 192)
        switch level {
        case .good: return full
        case .strained: return full * 3 / 4
        case .poor:
            if burstLimited && profile != .voiceChat { return profile == .musicStereo ? 40 : 48 }
            return full / 2
        }
    }

    private var previousPath: CatAudioPath?
    private var retryTime: Double?
    private var pressure = 0
    private var severe = 0
    private var protecting = false

    // A delivered retry can hide loss in RTCP. Count only deltas from the
    // current sender, independently from the remote-inbound clock.
    mutating func observe(timestamp: Double?, sequence: UInt64?, loss: Double?, rtt: Double?,
                          localTime: Double? = nil, sent: Double? = nil, resent: Double? = nil,
                          path: CatAudioPath? = nil, music: Bool = false, protectBursts: Bool = false) -> Bool {
        let pressureSignal = path?.pressure(after: previousPath)
        if let path, path.time.isFinite, previousPath?.pair != path.pair || path.time > (previousPath?.time ?? 0) {
            previousPath = path
        }
        let fraction = loss.flatMap { (0...1).contains($0) ? $0 : nil }
        let seconds = rtt.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        var feedback = false
        if let t = timestamp, t.isFinite, fraction != nil || seconds != nil,
           lastTime.map({ t > $0 }) ?? true, sequence == nil || sequence != lastSequence {
            if let previous = lastTime, t - previous > 5_000_000 {
                healthy = 0
                stressed = 0
            }
            lastSequence = sequence
            lastTime = t
            feedback = true
        }
        var active = false
        var ratio: Double?
        if let t = localTime, t.isFinite, retryTime.map({ t > $0 }) ?? true {
            if let previous = retryTime, t - previous >= 5_000_000 {
                pressure = 0
                severe = 0
                healthy = 0
            }
            retryTime = t
            if let sent, sent.isFinite, sent >= 16 {
                active = true
                if let resent, (0...sent).contains(resent) { ratio = resent / sent }
            }
        }
        guard feedback || ratio != nil || pressureSignal != nil else { return false }
        // Only a new remote report for an active publisher can lower the
        // music cap below "poor". Ignore receiver loss and repeated polls.
        if protectBursts, feedback, active, let t = timestamp, let fraction, fraction >= 0.10 {
            if fraction >= 0.30 || lastHeavyLoss.map({ t - $0 <= 5_000_000 }) == true {
                burstLimited = true
                protecting = true
            }
            lastHeavyLoss = t
        }
        if let ratio {
            pressure = ratio >= 0.18 ? min(2, pressure + 1) : 0
            severe = ratio >= 0.25 ? min(2, severe + 1) : 0
            if pressure == 2 { protecting = true }
        } else {
            pressure = 0
            severe = 0
        }
        if feedback {
            stressed = (fraction ?? 0) >= 0.03 || (seconds ?? 0) >= 0.25 ? min(2, stressed + 1) : 0
        }
        // While mixing, do not wait for a second retry-heavy interval. A
        // subsequent isolated warning also cancels an optimistic recovery.
        if pressureSignal == .poor || (music && (ratio ?? 0) >= 0.25) ||
            severe == 2 || (feedback && ((fraction ?? 0) >= 0.10 || (seconds ?? 0) >= 0.5)) {
            stressed = 0
            healthy = 0
            level = .poor
        } else if pressureSignal == .strained || pressure > 0 || stressed > 0 || (protecting && (ratio ?? 0) >= 0.08) {
            healthy = 0
            if (pressure == 2 || stressed == 2 || (music && (pressureSignal != nil || pressure > 0 || stressed > 0))) && level == .good {
                level = .strained
            }
        } else if burstLimited && feedback && (!active || fraction == nil) {
            // RTT alone or an idle track cannot confirm loss has subsided.
            healthy = 0
        } else if feedback {
            healthy += 1
            if healthy == 6 {
                if burstLimited {
                    burstLimited = false
                    lastHeavyLoss = nil
                } else {
                    level = level == .poor ? .strained : .good
                }
                if level == .good { protecting = false }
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
                         localTime: Double? = nil, sent: Double? = nil, resent: Double? = nil,
                         path: CatAudioPath? = nil, music: Bool = false,
                         apply: (UInt, Int) -> Bool = Self.setRate) -> (String?, Int?) {
        if ssrc != identity {
            self = CatAudioSender()
            identity = ssrc
        }
        guard let ssrc, ssrc > 0 else { return (nil, nil) }
        let fresh = budget.observe(timestamp: timestamp, sequence: sequence, loss: loss, rtt: rtt,
                                   localTime: localTime, sent: sent, resent: resent, path: path, music: music,
                                   protectBursts: profile != .voiceChat)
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

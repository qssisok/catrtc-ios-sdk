import AVFoundation
import Foundation
import Network
#if os(iOS)
import UIKit
#endif
#if canImport(LiveKit)
import LiveKit
#else
import LiveKitClient
#endif

// Keep independent baselines for each SSRC. A new track, counter reset or absent
// report has no interval measurement. A valid interval with no bytes is zero.
struct CatRTPWindow {
    struct Counter {
        let timestampUs: Double
        let bytes: UInt64?
        let received: UInt64?
        let lost: Int64?
    }

    private var previous: [String: Counter] = [:]

    // The SDK and WebRTC have independent clocks. Only an identical cached
    // counter warrants a short retry. An advancing time with equal bytes is zero.
    func hasCachedCounter(_ current: [String: Counter]) -> Bool {
        current.contains { id, value in
            guard let old = previous[id], let bytes = value.bytes else { return false }
            return value.timestampUs == old.timestampUs && bytes == old.bytes
        }
    }

    mutating func measure(_ current: [String: Counter]) -> (kbps: Double?, loss: Double?) {
        defer { previous = current }
        var bitrate: Double?
        var received = 0.0, lost = 0.0
        for (key, now) in current {
            guard let old = previous[key] else { continue }
            let elapsed = now.timestampUs - old.timestampUs
            guard elapsed > 0, elapsed < 5_000_000 else { continue }
            if let bytes = now.bytes, let before = old.bytes, bytes >= before {
                bitrate = (bitrate ?? 0) + Double(bytes - before) * 8000 / elapsed
            }
            if let count = now.received, let before = old.received, count >= before,
               let missing = now.lost, let prior = old.lost, missing >= prior {
                received += Double(count - before)
                lost += Double(missing - prior)
            }
        }
        return (bitrate, received + lost > 0 ? 100 * lost / (received + lost) : nil)
    }
}

// A tap on LiveKit's actual capture path. Only the peak RMS of the current
// interval leaves this object. No second recorder and no PCM storage.
final class CatCaptureLevel: NSObject, AudioRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var peak: Int?
    private var frames = 0
    private var first: TimeInterval?
    var firstPCM: TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return first
    }

    private var channels: Int?
    private var publicationMuted = false
    private var generation: UInt64 = 0

    // This is a remote publication boundary, not a change of local volume.
    // Preserve the call's first decoded frame, but never carry a partial
    // interval (or an in-flight render callback) across mute and unmute.
    func setPublicationMuted(_ muted: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard publicationMuted != muted else { return }
        publicationMuted = muted
        generation &+= 1
        peak = nil
        frames = 0
        channels = nil
    }

    func render(pcmBuffer buffer: AVAudioPCMBuffer) {
        lock.lock()
        let epoch = generation
        let muted = publicationMuted
        lock.unlock()
        guard !muted else { return }
        let count = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard count > 0, (1...2).contains(channelCount) else { return }
        let stride = buffer.stride
        var energy = 0.0
        for channel in 0..<channelCount {
            if let floats = buffer.floatChannelData?[channel] {
                for i in 0..<count {
                    let sample = Double(floats[i * stride])
                    energy += sample * sample
                }
            } else if let shorts = buffer.int16ChannelData?[channel] {
                for i in 0..<count {
                    let sample = Double(shorts[i * stride]) / 32768
                    energy += sample * sample
                }
            } else { return }
        }
        guard energy.isFinite else { return }
        let db = 10 * log10(max(1e-10, energy / Double(count * channelCount)))
        let value = Int(max(0, min(100, (db + 60) * 100 / 60)).rounded())
        lock.lock()
        defer { lock.unlock() }
        guard epoch == generation else { return }
        if first == nil { first = ProcessInfo.processInfo.systemUptime }
        if frames == 0 { channels = channelCount }
        else if channels != channelCount { channels = nil }
        frames += count
        peak = max(peak ?? 0, value)
    }

    func consume() -> Int? { drain().level }

    func drain() -> (frames: Int, level: Int?, channels: Int?) {
        lock.lock()
        defer { peak = nil; frames = 0; channels = nil; lock.unlock() }
        return (frames, peak, channels)
    }
}

// Count measured zero-byte intervals only. Missing statistics are not silence.
struct CatUplinkWatch {
    private var zeros = 0

    mutating func stalled(kbps: Double?, level: Int?) -> Bool {
        guard let kbps else { return false }
        guard kbps == 0, let level, level > 0 else {
            zeros = 0
            return false
        }
        zeros += 1
        return zeros >= 3
    }
}

final class CatMediaStatistics {
    private var concealment = CatConcealmentWindow()
    private var sender = CatAudioSender()
    private var receivers = CatReceiverWindow()
    private var retries = CatRTPWindow()
    private var tx = CatRTPWindow()
    private var rx = CatRTPWindow()
    private let path = NWPathMonitor()
    private var networkType = ""

    init() {
        path.pathUpdateHandler = { [weak self] p in
            guard let self else { return }
            if p.status != .satisfied { self.networkType = "" }
            else if p.usesInterfaceType(.wifi) { self.networkType = "wifi" }
            else if p.usesInterfaceType(.cellular) { self.networkType = "cellular" }
            else if p.usesInterfaceType(.wiredEthernet) { self.networkType = "ethernet" }
            else { self.networkType = "" }
        }
        path.start(queue: .main)
    }

    deinit { path.cancel() }

    private var route: String {
        #if os(iOS)
        switch AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType {
        case .builtInSpeaker: return "speaker"
        case .builtInReceiver: return "earpiece"
        case .bluetoothHFP: return "bluetooth_hfp"
        case .bluetoothA2DP: return "bluetooth_a2dp"
        case .bluetoothLE: return "bluetooth_le"
        case .headphones, .headsetMic: return "headphones"
        case .usbAudio, .lineOut: return "usb_soundcard"
        default: return ""
        }
        #else
        return ""
        #endif
    }

    private func ms(_ seconds: Double?) -> Int? {
        guard let seconds, seconds.isFinite, seconds >= 0, seconds < 3600 else { return nil }
        return Int((seconds * 1000).rounded())
    }

    func sample(room: Room, logicalRoom: String? = nil, profile: CatAudioProfile, event: String, broadcaster: Bool, bgm: Bool, waitForFresh: Bool) -> CatGatewayTelemetryRequest? {
        guard let name = room.name, let uid = room.localParticipant.identity?.stringValue else { return nil }
        let enabled = room.localParticipant.isMicrophoneEnabled()
        let local = room.localParticipant.localAudioTracks.filter { $0.source == .microphone && !$0.isMuted }
        let remote = room.remoteParticipants.values.flatMap { $0.audioTracks }.filter { $0.isSubscribed && !$0.isMuted }
        var outbound: [String: CatRTPWindow.Counter] = [:]
        var inbound: [String: CatRTPWindow.Counter] = [:]
        var playout = [String: CatReceiverWindow.Stats]()
        var resent = [String: CatRTPWindow.Counter]()
        var rtts = [Double](), jitter = [Double]()
        var path: CatAudioPath?
        var report: RemoteInboundRtpStreamStatistics?
        var ssrc: UInt?
        var compensated = [String: CatConcealmentWindow.Sample]()
        var missingConcealment = false
        for publication in local + remote {
            guard let stats = publication.track?.statistics else { continue }
            let prefix = publication.sid.stringValue + "/"
            let selected = stats.transportStats?.selectedCandidatePairId.flatMap { id in
                stats.iceCandidatePair.first(where: { $0.id == id })
            }
            if let rtt = selected?.currentRoundTripTime { rtts.append(rtt) }
            for value in stats.outboundRtpStream {
                guard publication is LocalTrackPublication, let id = value.ssrc, id > 0 else { continue }
                ssrc = id
                if let selected {
                    path = CatAudioPath(pair: selected.id, time: value.timestamp, responses: selected.responsesReceived,
                                        rtt: selected.currentRoundTripTime, packets: value.packetsSent,
                                        wait: value.totalPacketSendDelay, discarded: selected.packetsDiscardedOnSend)
                }
                report = stats.remoteInboundRtpStream.filter {
                    CatAudioSender.matches(ssrc: id, outboundID: value.id, source: $0.ssrc, localID: $0.localId)
                }.max { $0.timestamp < $1.timestamp }
                resent[prefix + value.id + "/"+String(id)] = .init(timestampUs: value.timestamp,
                    bytes: value.retransmittedBytesSent, received: nil, lost: nil)
                outbound[prefix + value.id + "/"+String(id)] = .init(timestampUs: value.timestamp, bytes: value.bytesSent, received: nil, lost: nil)
            }
            for value in stats.inboundRtpStream {
                playout[prefix + value.id] = .init(us: value.timestamp, samples: value.jitterBufferEmittedCount,
                    delay: value.jitterBufferDelay, target: value.jitterBufferTargetDelay, nacks: value.nackCount,
                    concealed: value.concealedSamples, jitter: value.jitter, source: value.ssrc ?? 0)
                inbound[prefix + value.id + "/" + String(value.ssrc ?? 0)] = .init(timestampUs: value.timestamp, bytes: value.bytesReceived,
                                                  received: value.packetsReceived, lost: value.packetsLost)
                if let n = value.concealedSamples {
                    compensated[prefix + value.id] = .init(time: value.timestamp, count: n)
                } else { missingConcealment = true }
                if let j = value.jitter { jitter.append(j) }
            }
        }
        // Return before committing *any* interval or consuming the audio meters.
        if waitForFresh && ((enabled && tx.hasCachedCounter(outbound)) || rx.hasCachedCounter(inbound)) {
            return nil
        }
        let upload = tx.measure(enabled ? outbound : [:])
        let retransmit = retries.measure(enabled ? resent : [:]).kbps
        let localTime = outbound.count == 1 ? outbound.values.first?.timestampUs : nil
        let download = rx.measure(inbound)
        let loss = report?.fractionLost.flatMap { (0...1).contains($0) ? $0 : nil }
        let (state, target) = sender.update(ssrc: enabled ? ssrc : nil, profile: profile,
            timestamp: report?.timestamp, sequence: report?.roundTripTimeMeasurements,
            loss: report?.fractionLost, rtt: report?.roundTripTime,
            localTime: localTime, sent: upload.kbps, resent: retransmit,
            path: outbound.count == 1 ? path : nil, music: bgm)
        var aec: Bool?
        if enabled {
            switch AudioManager.shared.audioProcessingState.echoCancellation.effective {
            case .disabled: aec = false
            case .software, .platform, .softwareAndPlatform: aec = true
            default: break
            }
        }
        #if os(iOS)
        let audio = AVAudioSession.sharedInstance()
        let mode = audio.mode.rawValue.replacingOccurrences(of: "AVAudioSessionMode", with: "")
        let input = audio.currentRoute.inputs.first?.portType.rawValue
        let rate = audio.sampleRate > 0 ? Int(audio.sampleRate.rounded()) : nil
        var hw = utsname()
        uname(&hw)
        let model = withUnsafeBytes(of: &hw.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let system = UIDevice.current.systemVersion
        let platform = "ios"
        #else
        let mode: String? = nil
        let input: String? = nil
        let rate: Int? = nil
        let model = ""
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        let platform = "macos"
        #endif
        var snapshot = CatGatewayTelemetryRequest(
            roomId: logicalRoom ?? name, uid: uid, event: event, role: broadcaster ? "broadcaster" : "audience",
            muted: !enabled, bgmPlaying: bgm,
            rttMs: ms(rtts.max() ?? report?.roundTripTime),
            jitterMs: ms(jitter.max() ?? report?.jitter),
            txLossPct: loss.map { $0 * 100 }, rxLossPct: download.loss,
            txBitrateKbps: upload.kbps, rxBitrateKbps: download.kbps,
            audioSessionMode: mode, audioInput: input, sampleRateHz: rate, audioRoute: route,
            aecEnabled: aec, audioProfile: profile.rawValue, platform: platform,
            deviceModel: model, osVersion: system, networkType: networkType
        )
        let interval = receivers.sample(playout)
        snapshot.jitterBufferMs = interval.actual
        snapshot.jitterTargetMs = interval.target
        snapshot.rxNackCount = interval.nacks
        snapshot.txRetransmitKbps = retransmit
        snapshot.networkState = state
        snapshot.txTargetKbps = target
        let legacy = concealment.sample(missingConcealment ? [:] : compensated)
        snapshot.concealedSamples = interval.concealed ?? legacy
        snapshot.emittedSamples = interval.emitted
        if enabled {
            switch AudioManager.shared.audioProcessingState.autoGainControl.effective {
            case .disabled: snapshot.agcEnabled = false
            case .software, .platform, .softwareAndPlatform: snapshot.agcEnabled = true
            default: break
            }
            switch AudioManager.shared.audioProcessingState.noiseSuppression.effective {
            case .disabled: snapshot.nsEnabled = false
            case .software, .platform, .softwareAndPlatform: snapshot.nsEnabled = true
            default: break
            }
        }
        return snapshot
    }
}

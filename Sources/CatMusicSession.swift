import AVFoundation
import Foundation
#if canImport(LiveKit)
import LiveKit
#else
import LiveKitClient
#endif

// File IO and conversion run on the decoder queue, never on a WebRTC or
// CoreAudio thread. Only a fraction of a second of decoded audio is retained.
final class CatMusicReader {
    static let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let file: AVAudioFile
    let converter: AVAudioConverter
    let input: AVAudioPCMBuffer
    let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048)!
    var repeats: Int
    var revision = 0
    let length: Int
    let path: String

    init(path: String, loops: Int) throws {
        self.path = path
        let url = URL(string: path).flatMap { $0.isFileURL ? $0 : nil } ?? URL(fileURLWithPath: path)
        file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard file.length > 0, format.sampleRate > 0,
              let converter = AVAudioConverter(from: format, to: Self.format),
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)
        else { throw URLError(.cannotDecodeContentData) }
        self.input = input
        self.converter = converter
        length = max(1, Int(Double(file.length) * 48000 / format.sampleRate))
        repeats = loops < 0 ? -1 : max(0, loops - 1)
    }

    func seek(_ frame: Int) {
        revision += 1
        converter.reset()
        file.framePosition = AVAudioFramePosition(Double(frame) * file.processingFormat.sampleRate / 48000)
    }

    func next() throws -> Int {
        var error: NSError?
        var readError: Error?
        let status = converter.convert(to: output, error: &error) { [self] requested, state in
            do {
                let remaining = file.length - file.framePosition
                guard remaining > 0 else {
                    state.pointee = .endOfStream
                    return nil
                }
                let frames = min(Int64(min(requested, input.frameCapacity)), remaining)
                try file.read(into: input, frameCount: AVAudioFrameCount(frames))
                if input.frameLength > 0 {
                    state.pointee = .haveData
                    return input
                }
            } catch { readError = error }
            state.pointee = .endOfStream
            return nil
        }
        if let readError { throw readError }
        if let error { throw error }
        if status == .error { throw URLError(.cannotDecodeContentData) }
        return Int(output.frameLength)
    }
}

public final class CatMusicSession: NSObject, AudioCustomProcessingDelegate, @unchecked Sendable {
    private let dsp = CatStudioDSP()
    private let cleanup = CatVoiceCleanup()
    private var neural: CatNeuralDenoiser?
    private var enhanceVoice = false
    private let guardDSP = CatCaptureGuard()
    private var gain = CatVoiceGain()
    private var plan = CatCaptureSettings().resolve(profile: .musicStereo, route: .init())
    private var musicSeen = false, feedbackSeen = false, usedReference = false
    private var processedFrame = false
    private var previousSpeechOnset = false
    var renderHistory: CatRenderHistory { cleanup.history }

    func setVoiceCleanup(_ enabled: Bool) {
        let model = enabled ? CatNeuralDenoiser() : nil
        sync { enhanceVoice = enabled; neural = model; resetProcessing() }
        renderHistory.reset()
    }
    // Called under lock. Leave the independent music queue and mute intent intact.
    private func resetProcessing() {
        cleanup.reset()
        neural?.reset()
        guardDSP.reset()
        gain = CatVoiceGain()
        dsp.resetVoice()
        dsp.channels = nil
        processedFrame = false
        previousSpeechOnset = false
        musicSeen = false
        feedbackSeen = false
        usedReference = false
    }

    func configureCapture(_ value: CatCapturePlan, force: Bool = false) {
        sync {
            let reconfigure = force || !value.usesSameProcessing(as: plan)
            plan = value
            guard reconfigure else { return }
            if !value.route.isolated || value.direct { dsp.ear = false; monitored = false }
            resetProcessing()
            renderHistory.reset()
        }
    }

    private let lock = NSLock()
    private var localVolume = 80
    private var streaming = false
    private var position = 0
    private var monitored = false
    private var sampleRate = 48000
    private let decoded = CatStereoQueue(16384)
    private let decoder = DispatchQueue(label: "catrtc.bgm.decode", qos: .userInitiated)
    private var reader: CatMusicReader?
    private var paused = false
    private var timer: DispatchSourceTimer?
    private var engine: AVAudioEngine?
    private var routeObserver: NSObjectProtocol?
    private var configurationObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var interrupted = false
    private var drainStart: TimeInterval?
    public var onStateChanged: ((CatBackgroundPlayingState, String?, Any?) -> Void)?

    private func sync<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    public var isActive: Bool { sync { reader != nil } }
    public var isPaused: Bool { sync { paused } }
    var mixingMusic: Bool { sync { streaming && reader != nil && !paused && dsp.publishVolume > 0 } }
    public var currentPositionMs: Int { sync { position / 48 } }
    public var isMicMuted: Bool { sync { dsp.micMuted } }

    public func setVoiceEffect(_ value: CatVoiceEffect) { sync { dsp.effect = value } }
    public func setReverb(_ value: CatReverb) { sync { dsp.reverb = value } }
    public func setInEarMonitoringVolume(_ volume: Int) { sync { dsp.earVolume = min(100, max(0, volume)) } }
    public func setPlayoutVolume(_ volume: Int) { sync { localVolume = min(100, max(0, volume)) } }
    public func setPublishVolume(_ volume: Int) { sync { dsp.publishVolume = min(100, max(0, volume)) } }

    private var safeOutput: Bool {
        #if os(iOS)
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return !outputs.isEmpty && outputs.allSatisfy { $0.portType == .headphones }
        #else
        return false
        #endif
    }

    @discardableResult
    public func enableInEarMonitoring(_ enabled: Bool) -> Bool {
        if !enabled {
            sync { dsp.ear = false; monitored = false }
            stopOutputIfIdle()
            return true
        }
        guard safeOutput, sync({ streaming && !dsp.micMuted && !plan.direct }) else { return false }
        do { try startOutput() } catch { return false }
        sync { dsp.ear = true }
        return true
    }

    func setTrackEnabled(_ enabled: Bool) {
        sync {
            streaming = enabled
            if !enabled {
                resetProcessing()
                monitored = false
                dsp.ear = false
                dsp.backing.clear()
                dsp.sentMusic = false
                dsp.channels = nil
            }
        }
        if !enabled { stopOutputIfIdle() }
    }

    func muteVoice(_ muted: Bool) {
        sync {
            // Resetting the denoiser discards a buffered 10 ms of real input.
            guard dsp.micMuted != muted else { return }
            resetProcessing()
            if plan.route.speaker { renderHistory.reset() }
            dsp.micMuted = muted
            if muted { dsp.ear = false }
        }
        if muted { stopOutputIfIdle() }
    }

    @discardableResult
    public func start(_ path: String, loops: Int) -> Int32 {
        do {
            let new = try CatMusicReader(path: path, loops: loops)
            try startOutput()
            decoder.sync {
                sync {
                    drainStart = nil
                    reader = new
                    paused = false
                    position = 0
                    decoded.clear()
                    dsp.backing.clear()
                }
            }
            if timer == nil {
                let timer = DispatchSource.makeTimerSource(queue: decoder)
                timer.schedule(deadline: .now(), repeating: .milliseconds(15))
                timer.setEventHandler { [weak self] in self?.fill() }
                self.timer = timer
                timer.resume()
            }
            onStateChanged?(.started, path, loops)
            return 0
        } catch {
            onStateChanged?(.failed, path, error)
            return Int32(CatErrorCode.audioDeviceBusy)
        }
    }

    private func fill() {
        guard let source = sync({ !paused && decoded.count <= 12288 ? reader : nil }) else { return }
        do {
            var count = try source.next()
            if count == 0 && source.repeats != 0 {
                if source.repeats > 0 { source.repeats -= 1 }
                source.seek(0)
                count = try source.next()
                if count == 0 { throw URLError(.cannotDecodeContentData) }
            }
            if count == 0 {
                guard sync({ decoded.count == 0 }) else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let started = drainStart ?? now
                drainStart = started
                if sync({ dsp.backing.count == 0 }) || now - started > 0.15 { finish(source, error: nil) }
                return
            }
            let p = source.output.floatChannelData!
            sync {
                guard source === reader else { return }
                for i in 0..<count { decoded.write(SIMD2(p[0][i], p[1][i])) }
            }
        } catch { finish(source, error: error) }
    }

    private func finish(_ source: CatMusicReader, error: Error?) {
        let revision = source.revision
        DispatchQueue.main.async { [weak self] in
            guard let self, self.decoder.sync(execute: { source.revision == revision }),
                  self.sync({ self.reader === source && !self.paused }) else { return }
            self.end(error == nil ? .ended : .failed, error)
        }
    }

    private func end(_ state: CatBackgroundPlayingState, _ reason: Any?) {
        interrupted = false
        timer?.cancel()
        timer = nil
        let old = sync { () -> CatMusicReader? in
            defer { reader = nil; paused = false; position = 0; decoded.clear(); dsp.backing.clear() }
            return reader
        }
        stopOutputIfIdle()
        if let old { onStateChanged?(state, old.path, reason) }
    }

    @discardableResult public func stop() -> Int32 { end(.stopped, nil); return 0 }

    @discardableResult public func pause() -> Int32 {
        interrupted = false
        guard let path = sync({ () -> String? in
            guard let reader else { return nil }
            paused = true
            dsp.backing.clear()
            return reader.path
        }) else { return -1 }
        onStateChanged?(.paused, path, nil)
        return 0
    }

    @discardableResult public func resume() -> Int32 {
        guard let path = sync({ reader?.path }) else { return -1 }
        do { try startOutput() } catch { return Int32(CatErrorCode.audioDeviceBusy) }
        interrupted = false
        sync { paused = false }
        onStateChanged?(.resumed, path, nil)
        return 0
    }

    @discardableResult public func seek(_ ms: Int) -> Int32 {
        decoder.sync {
            guard let source = sync({ reader }) else { return -1 }
            let frame = min(source.length - 1, max(0, min(ms, source.length / 48 + 1)) * 48)
            drainStart = nil
            source.seek(frame)
            sync { position = frame; decoded.clear(); dsp.backing.clear() }
            return 0
        }
    }

    private func render(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard buffers.count == 2,
              let l = buffers[0].mData?.assumingMemoryBound(to: Float.self),
              let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return }
        sync {
            let playing = reader != nil && !paused
            let length = reader?.length ?? 1
            let gain = Float(localVolume) * 0.01
            for i in 0..<frames {
                var value = SIMD2<Float>.zero
                if dsp.ear, let voice = dsp.monitor.read() {
                    value = voice
                    monitored = true
                }
                if playing, let music = decoded.read() {
                    if streaming && dsp.publishVolume > 0 { dsp.backing.write(music) }
                    value += music * gain
                    position = (position + 1) % length
                }
                l[i] = CatDualTrackMixer.softClipSample(value.x)
                r[i] = CatDualTrackMixer.softClipSample(value.y)
            }
        }
    }

    // AVAudioSession may stop our player just after LiveKit changes the
    // input category. Some devices send no AVAudioEngine configuration
    // notification in that order. Only revive this graph and a playing song.
    func captureRouteDidChange() {
        sync { resetProcessing() }
        renderHistory.reset()
        guard let graph = engine, isActive, !isPaused, !interrupted else { return }
        for delay in [0.15, 0.6, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak graph] in
                guard let self, let graph, self.engine === graph, !graph.isRunning,
                      self.isActive, !self.isPaused, !self.interrupted else { return }
                self.sync { self.dsp.ear = false; self.dsp.backing.clear() }
                do { try graph.start() }
                catch { if delay == 1.5 { self.end(.failed, error) } }
            }
        }
    }

    private func startOutput() throws {
        if let engine {
            if !engine.isRunning { try engine.start() }
            return
        }
        let graph = AVAudioEngine()
        let node = AVAudioSourceNode(format: CatMusicReader.format) { [weak self] _, _, count, list in
            self?.render(list, frames: Int(count))
            return noErr
        }
        graph.attach(node)
        graph.connect(node, to: graph.mainMixerNode, format: CatMusicReader.format)
        try graph.start()
        engine = graph
        #if os(iOS)
        interruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main) { [weak self] note in
            guard let self, let value = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
            if value == AVAudioSession.InterruptionType.began.rawValue {
                self.enableInEarMonitoring(false)
                if self.isActive && !self.isPaused { self.pause(); self.interrupted = true }
            } else if self.interrupted {
                self.interrupted = false
                let flags = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                if AVAudioSession.InterruptionOptions(rawValue: flags).contains(.shouldResume) { self.resume() }
            }
        }
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main) { [weak self] _ in
            if let self, !self.safeOutput { self.enableInEarMonitoring(false) }
            self?.captureRouteDidChange()
        }
        #endif
        configurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
            object: graph, queue: .main) { [weak self, weak graph] _ in
            guard let self, let graph, self.engine === graph, !graph.isRunning else { return }
            self.sync { self.dsp.ear = false; self.dsp.backing.clear() }
            if self.isActive && !self.isPaused {
                self.captureRouteDidChange()
            } else { self.stopOutputIfIdle() }
        }
    }

    private func stopOutputIfIdle() {
        if !sync({ reader != nil || dsp.ear }) { stopOutput() }
    }

    private func stopOutput() {
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        routeObserver = nil
        configurationObserver = nil
        engine?.stop()
        engine = nil
    }

    func reset() {
        setTrackEnabled(false)
        muteVoice(false)
        setVoiceEffect(.original)
        setReverb(.off)
        stop()
    }

    deinit { timer?.cancel(); stopOutput() }

    public func audioProcessingInitialize(sampleRate: Int, channels: Int) {
        sync {
            self.sampleRate = sampleRate
            renderHistory.configureCapture(frames: sampleRate / 100)
            resetProcessing()
            dsp.backing.clear()
        }
    }

    public func audioProcessingProcess(audioBuffer: LKAudioBuffer) {
        guard audioBuffer.channels > 0 else { return }
        sync {
            if !streaming || audioBuffer.channels > 2 {
                for channel in 0..<audioBuffer.channels {
                    audioBuffer.rawBuffer(forChannel: channel).update(repeating: 0, count: audioBuffer.frames)
                }
                return
            }
            processCapture(audioBuffer.rawBuffer(forChannel: 0),
                           audioBuffer.channels == 2 ? audioBuffer.rawBuffer(forChannel: 1) : nil,
                           frames: audioBuffer.frames)
        }
    }

    // Called under the same lock as sample collection. WebRTC provides
    // planar floats on a PCM16 scale, before the digital accompaniment.
    func processCapture(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?,
                        frames: Int, now: TimeInterval? = nil) {
        let direct = enhanceVoice && plan.direct
        if enhanceVoice && !direct && !dsp.micMuted && (80...480).contains(frames) && frames * 100 == sampleRate {
            processedFrame = true
            guardDSP.process(left, right, frames: frames, rate: sampleRate, speaker: plan.route.speaker)
            musicSeen = musicSeen || guardDSP.musicDetected
            feedbackSeen = feedbackSeen || guardDSP.feedbackSuppressed
            cleanup.process(left, right, frames: frames, rate: sampleRate,
                            now: now ?? ProcessInfo.processInfo.systemUptime, aec: plan.aec,
                            ans: plan.ans && !guardDSP.musicDetected,
                            speaker: plan.route.speaker && !guardDSP.feedbackSuppressed)
            usedReference = usedReference || cleanup.usedReference
            if plan.ans {
                // RNNoise returns the previous post-AEC block, not this input.
                neural?.process(left, right, frames: frames, rate: sampleRate,
                                protectMusic: guardDSP.musicDetected || previousSpeechOnset)
                previousSpeechOnset = cleanup.speechOnset
            }
            if plan.agc {
                gain.process(left, right, frames: frames, protectMusic: guardDSP.musicDetected || guardDSP.feedbackSuppressed)
            }
        }
        dsp.process(left, right, frames: frames, rate: sampleRate, direct: direct)
    }

    public func audioProcessingRelease() { sync { resetProcessing(); dsp.backing.clear() } }

    func measure(_ sample: inout CatGatewayTelemetryRequest, publishing: Bool) {
        let running = engine?.isRunning == true
        sync {
            let active = streaming && publishing
            sample.bgmPlaying = reader != nil && !paused && running
            sample.bgmState = reader == nil ? "stopped" : (sample.bgmPlaying ? "playing" : "paused")
            sample.bgmPositionMs = position / 48
            sample.bgmLocalVolume = localVolume
            sample.bgmPublishVolume = dsp.publishVolume
            sample.bgmPublishing = active && dsp.sentMusic
            sample.earMonitoring = active && dsp.ear && running && monitored
            monitored = false
            sample.voiceEffect = enhanceVoice && plan.direct ? CatVoiceEffect.original.rawValue : dsp.effect.rawValue
            sample.reverb = enhanceVoice && plan.direct ? CatReverb.off.rawValue : dsp.reverb.rawValue
            sample.txChannels = active ? dsp.channels : nil
            sample.muted = !active || dsp.micMuted
            let ran = neural?.takeActivity() ?? false
            sample.externalInput = nil
            sample.soundCardDirect = nil
            sample.neuralNsEnabled = nil
            sample.musicDetected = nil
            sample.feedbackSuppressed = nil
            if enhanceVoice { sample.soundCardMode = plan.mode.rawValue }
            if !sample.muted && dsp.channels != nil {
                sample.neuralNsEnabled = ran
                if enhanceVoice {
                    sample.externalInput = plan.route.external
                    sample.soundCardDirect = plan.direct
                    if usedReference { sample.aecEnabled = true }
                    sample.nsEnabled = (sample.nsEnabled == true) || (processedFrame && plan.ans)
                    sample.agcEnabled = (sample.agcEnabled == true) || (processedFrame && plan.agc)
                    if processedFrame {
                        sample.musicDetected = musicSeen
                        sample.feedbackSuppressed = feedbackSeen
                    }
                }
            } else {
                sample.nsEnabled = nil
                sample.aecEnabled = nil
                sample.agcEnabled = nil
            }
            musicSeen = false
            feedbackSeen = false
            processedFrame = false
            usedReference = false
            sample.captureLevel = sample.muted ? nil : dsp.peak
            sample.audioLevel = sample.captureLevel
            dsp.peak = nil
            dsp.channels = nil
            dsp.sentMusic = false
        }
    }
}

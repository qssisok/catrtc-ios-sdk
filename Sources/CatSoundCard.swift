import AVFoundation
import Foundation
#if canImport(LiveKit)
import LiveKit
#else
import LiveKitClient
#endif

enum CatSoundCardMode: String { case auto, direct, processed }

/// Only *active* inputs qualify. A USB playback device with the phone mic
/// selected, an empty route during a reset, and a Bluetooth headset do not.
struct CatCaptureRoute: Equatable {
    var external: Bool?
    var isolated = false
    var speaker = false

    static func current() -> Self {
        #if os(iOS)
        let route = AVAudioSession.sharedInstance().currentRoute
        let external = !route.inputs.isEmpty && route.inputs.allSatisfy {
            $0.portType == .usbAudio || $0.portType == .lineIn
        }
        let isolated = !route.outputs.isEmpty && route.outputs.allSatisfy {
            [.headphones, .usbAudio, .lineOut].contains($0.portType)
        }
        return Self(external: route.inputs.isEmpty ? nil : external, isolated: isolated,
                    speaker: route.outputs.contains { $0.portType == .builtInSpeaker })
        #else
        return Self()
        #endif
    }
}

struct CatCaptureSettings: Equatable {
    var mode = CatSoundCardMode.auto
    var aec: Bool?
    var ans = true
    var agc: Bool?

    func resolve(profile: CatAudioProfile, route: CatCaptureRoute) -> CatCapturePlan {
        let wantsDirect = mode == .direct || (mode == .auto && profile == .studioDirect)
        let bypass = wantsDirect && route.external == true && route.isolated && !route.speaker
        // A missing/unsafe output must never inherit a sound card's AEC bypass.
        let fallback = wantsDirect && !bypass
        return CatCapturePlan(mode: mode, route: route, direct: bypass,
                              aec: !bypass && (fallback || !route.isolated || route.speaker || aec == true),
                              ans: !bypass && ans, agc: !bypass && (agc ?? (profile == .voiceChat)))
    }
}

struct CatCapturePlan: Equatable {
    let mode: CatSoundCardMode
    let route: CatCaptureRoute
    let direct: Bool
    let aec: Bool
    let ans: Bool
    let agc: Bool

    // A new preference can resolve to the same protected speaker path.
    func usesSameProcessing(as other: Self) -> Bool {
        route == other.route && direct == other.direct &&
            aec == other.aec && ans == other.ans && agc == other.agc
    }

    // Keep the acoustic echo canceller in WebRTC. Own NS and gain in our
    // post-processor to avoid attenuating the source before music detection.
    var options: AudioProcessingOptions {
        AudioProcessingOptions(echoCancellation: aec, autoGainControl: false, noiseSuppression: false,
                               highpassFilter: false, echoCancellationMode: .software,
                               autoGainControlMode: .software, noiseSuppressionMode: .software)
    }
}

/// Gentle linked stereo AGC. Never raise the noise floor during a pause or
/// boost a sustained tone. Gain is ramped over the frame to avoid clicks.
struct CatVoiceGain {
    private(set) var gain: Float = 1
    mutating func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?,
                          frames: Int, protectMusic: Bool) {
        guard frames > 0 else { return }
        var energy: Float = 0, peak: Float = 0
        for i in 0..<frames {
            let amplitude = max(abs(left[i]), abs(right?[i] ?? 0))
            energy += amplitude * amplitude
            peak = max(peak, amplitude)
        }
        guard energy.isFinite else { gain = 1; return }
        let rms = sqrt(energy / Float(frames))
        let target: Float = protectMusic || rms < 180 ? 1 : min(2.5, max(0.4, 3200 / rms))
        let next = gain + (target - gain) * (target < gain ? 0.25 : 0.025)
        let limit = max(1, 30000 / max(peak, 1))
        let start = min(gain, limit)
        gain = min(next, limit)
        let step = (gain - start) / Float(frames)
        for i in 0..<frames {
            let scale = start + step * Float(i + 1)
            left[i] *= scale
            right?[i] *= scale
        }
    }
}

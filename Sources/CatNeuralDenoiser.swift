#if SWIFT_PACKAGE
import CatRTCVoice
#endif

/// A session owns the model state. Called only under CatMusicSession's lock.
final class CatNeuralDenoiser {
    private let state = CatVoiceCreate()
    private var ran = false
    private var primed = false

    deinit { CatVoiceDestroy(state) }

    func reset() {
        CatVoiceReset(state)
        ran = false
        primed = false
    }

    func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>?,
                 frames: Int, rate: Int, protectMusic: Bool = false) {
        guard rate == 48000 && frames == 480 else {
            if primed { reset() }
            return
        }
        primed = CatVoiceFilterProtected(state, left, right, protectMusic)
        ran = ran || primed
    }

    func takeActivity() -> Bool {
        defer { ran = false }
        return ran
    }
}

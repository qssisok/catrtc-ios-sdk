import Foundation
#if os(iOS)
import AVFAudio
#endif

/// The requested format, local capture bus and subscriber format are independent.
struct CatChannelPolicy: Equatable {
    let requested: Int
    let server: Bool
    let capture: Bool
    var stereo: Bool { requested == 2 && server && capture }

    init(profile: CatAudioProfile, musicEnabled: Bool, server: Bool?, capture: Bool) {
        requested = profile == .voiceChat || !musicEnabled ? 1 : 2
        self.server = server == true
        self.capture = capture
    }

    func fallback(observed: Int?) -> String? {
        guard requested == 2 else { return nil }
        if !server { return "server" }
        if !capture { return "capture" }
        return observed == 1 ? "negotiation" : nil
    }
}

// Optional interface of the CatRTC build of the Apple audio device. Older
// LiveKit frameworks still load and use their supported mono capture path.
enum CatAppleMusicBus {
    private static let device = NSClassFromString("CatRTCStereoCaptureV1") as? NSObject.Type
    private static let selector = NSSelectorFromString("setMusicCapture:")
    static var available: Bool { device?.responds(to: selector) == true }
    static func setEnabled(_ enabled: Bool) {
        guard available else { return }
        _ = device?.perform(selector, with: NSNumber(value: enabled))
    }
}

#if os(iOS)
import UIKit

/// Scope the built-in microphone selection to our capture lifetime. External
/// interfaces keep their own input, channel layout and orientation.
final class CatStereoMic {
    private var restore: (() -> Void)?

    @MainActor func selectIfSupported(_ session: AVAudioSession) {
        guard restore == nil, session.category == .playAndRecord, session.mode == .default,
              let mic = session.currentRoute.inputs.first, mic.portType == .builtInMic,
              let sources = mic.dataSources else { return }
        let capable = sources.filter { $0.supportedPolarPatterns?.contains(.stereo) == true }
        guard let source = capable.first(where: { $0.orientation == .front }) ?? capable.first else { return }
        let oldSource = mic.preferredDataSource
        let oldPattern = source.preferredPolarPattern
        let oldOrientation = session.preferredInputOrientation
        let orientation: AVAudioSession.StereoOrientation
        switch UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.interfaceOrientation {
        case .landscapeLeft: orientation = .landscapeLeft
        case .landscapeRight: orientation = .landscapeRight
        case .portraitUpsideDown: orientation = .portraitUpsideDown
        default: orientation = .portrait
        }
        restore = {
            if source.preferredPolarPattern == .stereo { try? source.setPreferredPolarPattern(oldPattern) }
            if mic.preferredDataSource?.dataSourceID == source.dataSourceID { try? mic.setPreferredDataSource(oldSource) }
            if session.preferredInputOrientation == orientation { try? session.setPreferredInputOrientation(oldOrientation) }
        }
        do {
            try source.setPreferredPolarPattern(.stereo)
            try mic.setPreferredDataSource(source)
            try session.setPreferredInputOrientation(orientation)
        } catch {
            reset()
        }
    }

    func reset() { restore?(); restore = nil }
}
#endif

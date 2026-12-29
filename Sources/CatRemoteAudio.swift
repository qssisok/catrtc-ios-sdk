import Foundation
import LiveKit

/// One reporting interval, before the listener's local gain. Missing levels are unknown.
public struct CatRemoteAudioSample: Codable, Equatable, Sendable {
    public let uid: String
    public let decodedFrames: Int
    public let audioLevel: Int?
    public let muted: Bool
    public let volume: Int
    public internal(set) var rxChannels: Int?
    enum CodingKeys: String, CodingKey {
        case uid, muted, volume
        case decodedFrames = "decoded_frames"
        case audioLevel = "audio_level"
        case rxChannels = "rx_channels"
    }
}

struct CatListeningPreferences {
    var muteAll = false
    private var muted = Set<String>()
    private var volumes = [String: Int]()
    func isMuted(_ uid: String) -> Bool { muteAll || muted.contains(uid) }
    func volume(_ uid: String) -> Int { volumes[uid] ?? 100 }
    func gain(_ uid: String) -> Double { isMuted(uid) ? 0 : Double(volume(uid)) / 100 }

    mutating func set(_ uid: String, mute: Bool? = nil, volume: Int? = nil) -> Bool {
        guard !uid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (0...100).contains(volume ?? 100) else { return false }
        if let mute {
            if mute { muted.insert(uid) } else { muted.remove(uid) }
        }
        if let volume { volumes[uid] = volume == 100 ? nil : volume }
        return true
    }
}

/// Track objects can be replaced for an existing identity during reconnection.
final class CatRemoteMeters {
    private struct Tap {
        let uid: String
        let track: RemoteAudioTrack
        let publication: TrackPublication
        let meter: CatCaptureLevel
    }
    private var taps: [ObjectIdentifier: Tap] = [:]

    private var earliest: TimeInterval?
    var firstPCM: TimeInterval? {
        for tap in taps.values {
            if let t = tap.meter.firstPCM { earliest = min(earliest ?? t, t) }
        }
        return earliest
    }

    func sync(_ room: Room, preferences: CatListeningPreferences, reapply: Bool = false) {
        var keep = Set<ObjectIdentifier>()
        for user in room.remoteParticipants.values {
            guard let uid = user.identity?.stringValue else { continue }
            for publication in user.audioTracks {
                guard let track = publication.track as? RemoteAudioTrack else { continue }
                let key = ObjectIdentifier(track)
                keep.insert(key)
                if let old = taps[key], old.publication !== publication || old.uid != uid {
                    if let t = old.meter.firstPCM { earliest = min(earliest ?? t, t) }
                    old.track.remove(audioRenderer: old.meter)
                    taps.removeValue(forKey: key)
                }
                if reapply || taps[key] == nil { track.volume = preferences.gain(uid) }
                if let tap = taps[key] {
                    tap.meter.setPublicationMuted(publication.isMuted)
                } else {
                    let tap = Tap(uid: uid, track: track, publication: publication, meter: CatCaptureLevel())
                    tap.meter.setPublicationMuted(publication.isMuted)
                    track.add(audioRenderer: tap.meter)
                    taps[key] = tap
                }
            }
        }
        for (key, tap) in taps where !keep.contains(key) {
            if let t = tap.meter.firstPCM { earliest = min(earliest ?? t, t) }
            tap.track.remove(audioRenderer: tap.meter)
            taps.removeValue(forKey: key)
        }
    }

    func setPublicationMuted(_ muted: Bool, publication: TrackPublication, track: RemoteAudioTrack) {
        guard let tap = taps[ObjectIdentifier(track)], tap.publication === publication,
              publication.track === track, publication.isMuted == muted else { return }
        tap.meter.setPublicationMuted(muted)
    }

    func clear() {
        for tap in taps.values { tap.track.remove(audioRenderer: tap.meter) }
        taps.removeAll()
        earliest = nil
    }

    func take(_ prefs: CatListeningPreferences) -> [CatRemoteAudioSample] {
        let byUID = Dictionary(grouping: taps.values, by: { $0.uid })
        return byUID.keys.sorted().compactMap { uid -> CatRemoteAudioSample? in
            guard let group = byUID[uid] else { return nil }
            let samples = group.map { $0.meter.drain() }
            let channels = Set(samples.filter { $0.frames > 0 }.map { $0.channels })
            var sample = CatRemoteAudioSample(uid: uid, decodedFrames: samples.reduce(0) { $0 + $1.frames },
                audioLevel: samples.compactMap { $0.level }.max(), muted: prefs.isMuted(uid), volume: prefs.volume(uid))
            sample.rxChannels = channels.count == 1 ? (channels.first ?? nil) : nil
            return sample
        }
    }

    deinit { clear() }
}

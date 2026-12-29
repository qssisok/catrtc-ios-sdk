import AVFoundation

/// The live track does not pull from the offline mixer's effect pool. Render
/// short cues to the current local output only. Keep the RTC session in charge.
final class CatRoomEffects: NSObject, AVAudioPlayerDelegate {
    private var players = [String: AVAudioPlayer]()

    func play(key: String, path: String, loops: Int, volume: Int) -> Bool {
        guard Thread.isMainThread, !key.isEmpty, !path.isEmpty,
              players[key] != nil || players.count < 16 else { return false }
        let url = path.hasPrefix("file:") ? URL(string: path) : URL(fileURLWithPath: path)
        guard let url, url.isFileURL, let player = try? AVAudioPlayer(contentsOf: url) else { return false }
        player.delegate = self
        player.numberOfLoops = loops < 0 ? -1 : max(1, loops) - 1
        player.volume = Float(max(0, min(100, volume))) / 100
        guard player.play() else { return false }
        players.updateValue(player, forKey: key)?.stop()
        return true
    }

    func setVolume(_ key: String, _ volume: Int) {
        players[key]?.volume = Float(max(0, min(100, volume))) / 100
    }

    func stop(_ key: String) { players.removeValue(forKey: key)?.stop() }
    func stopAll() {
        for player in players.values { player.stop() }
        players.removeAll()
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if let key = players.first(where: { $0.value === player })?.key { players.removeValue(forKey: key) }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        audioPlayerDidFinishPlaying(player, successfully: false)
    }
}

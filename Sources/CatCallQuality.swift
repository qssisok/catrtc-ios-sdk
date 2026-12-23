import Foundation

/// Main queue state shared by all attempts within one explicit join.
final class CatCallQuality {
    let delivery = CatTelemetryQueue()
    let id = UUID().uuidString
    private let start: TimeInterval
    private var joined: Int?
    private var audio: Int?
    private var reconnects = 0
    private var sequence = 0

    init(start: TimeInterval = ProcessInfo.processInfo.systemUptime) { self.start = start }

    func connected(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if joined == nil { joined = max(0, Int((time - start) * 1000)) }
        else { reconnects += 1 }
    }

    func observe(_ firstPCM: TimeInterval?) {
        if audio == nil, let time = firstPCM, time >= start { audio = Int((time - start) * 1000) }
    }

    // A new transport can be attached to the same logical call.
    var attachmentEvent: String { sequence == 0 ? "join" : "stats" }

    func stamp(_ request: inout CatGatewayTelemetryRequest) {
        sequence += 1
        request.callID = id
        request.sampleSeq = sequence
        request.sampledAtMs = Int64(Date().timeIntervalSince1970 * 1000)
        request.joinMs = joined
        request.firstAudioMs = audio
        request.reconnectCount = reconnects
    }
}

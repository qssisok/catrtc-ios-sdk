// CatOpusSDPRewriter.swift
// 按 kb/02-audio-quality-and-3a-spec.md 第二节强制改写 Opus SDP fmtp 参数，突破原生 libwebrtc 单声道默认限制。

import Foundation

public enum CatOpusSDPRewriter {

    /// 返回指定音质档位对应的权威 Opus `a=fmtp` 参数串（与 kb/02 第二节逐字对齐）。
    public static func fmtpParameters(for profile: CatAudioProfile) -> String {
        switch profile {
        case .voiceChat:
            return "minptime=10;useinbandfec=1;usedtx=1;stereo=0;sprop-stereo=0;maxaveragebitrate=48000"
        case .musicStereo:
            return "minptime=10;useinbandfec=1;usedtx=0;stereo=1;sprop-stereo=1;maxaveragebitrate=128000;cbr=0"
        case .studioDirect:
            return "minptime=10;useinbandfec=1;usedtx=0;stereo=1;sprop-stereo=1;maxaveragebitrate=192000;cbr=1"
        }
    }

    /// 是否需将底层 Opus 编码器从 OPUS_APPLICATION_VOIP 切换为 OPUS_APPLICATION_AUDIO（全频带 CELT）。
    public static func usesAudioApplicationMode(for profile: CatAudioProfile) -> Bool {
        switch profile {
        case .voiceChat:
            return false
        case .musicStereo, .studioDirect:
            return true
        }
    }

    /// 改写本地或远端 SDP 中的 Opus `a=fmtp:<pt>` 行（若不存在 fmtp 行则在对应 `a=rtpmap:<pt> opus/48000/2` 后自动插入）。
    public static func rewriteSDP(_ sdp: String, profile: CatAudioProfile) -> String {
        let separator = sdp.contains("\r\n") ? "\r\n" : "\n"
        var lines = sdp.components(separatedBy: separator)

        // 1. 查找 opus/48000 对应的动态 Payload Type (通常为 111)
        var opusPT: String?
        var rtpmapIndex: Int?
        for (idx, line) in lines.enumerated() {
            let lower = line.lowercased()
            if lower.hasPrefix("a=rtpmap:"), lower.contains("opus/48000") {
                let afterColon = line.dropFirst("a=rtpmap:".count)
                if let spaceIdx = afterColon.firstIndex(of: " ") {
                    opusPT = String(afterColon[..<spaceIdx])
                    rtpmapIndex = idx
                    break
                }
            }
        }

        guard let pt = opusPT else {
            return sdp
        }

        let targetFmtpLine = "a=fmtp:\(pt) \(fmtpParameters(for: profile))"
        let fmtpPrefix = "a=fmtp:\(pt) "

        var replaced = false
        for i in lines.indices {
            if lines[i].hasPrefix(fmtpPrefix) {
                lines[i] = targetFmtpLine
                replaced = true
            }
        }

        if !replaced, let insertAfter = rtpmapIndex {
            lines.insert(targetFmtpLine, at: insertAfter + 1)
        }

        return lines.joined(separator: separator)
    }
}

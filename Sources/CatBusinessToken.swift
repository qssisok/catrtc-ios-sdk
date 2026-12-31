import Foundation
import CoreFoundation

/// An unverified room binding. Only the gateway can verify the signature and grant permissions.
final class CatBusinessToken {
    let appID: String
    let uid: String
    let roomID: String
    let scene: String

    private let lock = NSLock()
    private var value: String
    private var expires: Int64

    init(appID: String, token: String) throws {
        let parts = token.utf8.count <= 4096 ? token.split(separator: ".", omittingEmptySubsequences: false) : []
        let now = Int64(Date().timeIntervalSince1970)
        guard parts.count == 3, Self.decode(parts[2])?.count == 32,
              let header = Self.object(parts[0]), header["alg"] as? String == "HS256", header["typ"] as? String == "JWT",
              let body = Self.object(parts[1]), body["iss"] as? String == appID, body["aud"] as? String == "catrtc-join",
              body["video"] == nil, body["app_id"] == nil,
              let uid = body["sub"] as? String, Self.validID(uid, limit: 128), !uid.hasPrefix("catrtc-worker-"),
              let room = body["room_id"] as? String, Self.validID(room, limit: 72), !room.hasPrefix("ca17."),
              let scene = body["scene"] as? String, scene == "party_voice" || scene == "1v1_voice",
              Self.isBoolean(body["can_publish"]), Self.isBoolean(body["can_subscribe"]),
              let iat = Self.seconds(body["iat"]), iat > 0, iat <= now + 5,
              let exp = Self.seconds(body["exp"]), exp > now, exp > iat, exp - iat <= 3600,
              body["nbf"] == nil || Self.seconds(body["nbf"]).map({ (0...now).contains($0) }) == true
        else { throw URLError(.userAuthenticationRequired) }
        self.appID = appID
        self.uid = uid
        self.roomID = room
        self.scene = scene
        value = token
        expires = exp
    }

    // The gateway compares identities byte-for-byte, without Unicode normalization.
    func matches(uid: String, room: String) -> Bool {
        self.uid.utf8.elementsEqual(uid.utf8) && roomID.utf8.elementsEqual(room.utf8)
    }

    func ticket(uid: String, room: String) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        guard matches(uid: uid, room: room), expires > Int64(Date().timeIntervalSince1970)
        else { throw URLError(.userAuthenticationRequired) }
        return value
    }

    func replace(with token: String) -> Bool {
        guard let next = try? CatBusinessToken(appID: appID, token: token),
              matches(uid: next.uid, room: next.roomID), scene == next.scene else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard next.expires > Int64(Date().timeIntervalSince1970) else { return false }
        value = token
        expires = next.expires
        return true
    }

    private static func validID(_ id: String, limit: Int) -> Bool {
        !id.isEmpty && id.utf8.count <= limit && id == id.trimmingCharacters(in: .whitespacesAndNewlines)
            && id.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private static func isBoolean(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func seconds(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, !isBoolean(number),
              !["f", "d"].contains(String(cString: number.objCType)) else { return nil }
        return Int64(number.stringValue)
    }

    private static func object(_ part: Substring) -> [String: Any]? {
        guard let data = decode(part) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func decode(_ part: Substring) -> Data? {
        guard !part.isEmpty, part.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { return nil }
        let base64 = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padded = base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        return Data(base64Encoded: padded)
    }
}

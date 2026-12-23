import Foundation
import XCTest
@testable import CatRTCKit

final class TelemetryDeliveryTests: XCTestCase {
    /// All writes happen in one serial sender. The test inspects them only
    /// after the worker has completed.
    private final class Clock {
        var time: TimeInterval = 100
        var sent: [CatGatewayTelemetryRequest] = []
        func outbox(capacity: Int = 120) -> CatTelemetryQueue {
            CatTelemetryQueue(capacity: capacity, now: { self.time }, sleep: {
                self.time += Double($0) / 1e9
            })
        }
    }

    private func sample(_ n: Int, _ event: String = "stats") -> CatGatewayTelemetryRequest {
        var result = CatGatewayTelemetryRequest(roomId: "room", uid: "u", event: event)
        result.callID = "test-call"
        result.sampleSeq = n
        result.sampledAtMs = Int64(10_000 + n * 1000)
        return result
    }

    func testSlowUploadAndRetryKeepSequenceAndSampleTime() async throws {
        let clock = Clock()
        let queue = clock.outbox()
        queue.submit(sample(1, "join"), send: { item in
            clock.sent.append(item)
            if item.uploadAttempt == 1 {
                for n in 2...4 {
                    queue.submit(self.sample(n, n == 4 ? "leave" : "stats"), send: { next in
                        clock.sent.append(next)
                        return .accepted
                    }, onRejoin: { XCTFail() })
                }
                clock.time += 1.75
                return .retry
            }
            return .accepted
        }, onRejoin: { XCTFail() })
        await queue.active?.value
        XCTAssertEqual(clock.sent.compactMap(\.sampleSeq), [1, 1, 2, 3, 4])
        XCTAssertEqual(clock.sent.compactMap(\.replayed), [false, true, true, true, true])
        XCTAssertEqual(clock.sent.compactMap(\.uploadAttempt), [1, 2, 1, 1, 1])
        let item = try XCTUnwrap(clock.sent.dropFirst().first)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any]
        XCTAssertEqual(json?["sampled_at_ms"] as? Int, 11_000)
        XCTAssertEqual(json?["upload_attempt"] as? Int, 2)
        XCTAssertEqual(json?["replayed"] as? Bool, true)
    }

    func testOutageBoundedAndLeaveNotStarvedByRetry() async {
        let clock = Clock()
        let queue = clock.outbox(capacity: 3)
        queue.submit(sample(1), send: { item in
            clock.sent.append(item)
            if item.uploadAttempt == 1 {
                for n in 2...8 {
                    queue.submit(self.sample(n, n == 8 ? "leave" : "stats"), send: { next in
                        clock.sent.append(next)
                        return next.event == "leave" ? .rejoin : .rejected
                    }, onRejoin: { XCTFail("An old leave must not migrate another room") })
                }
            }
            return .retry
        }, onRejoin: { XCTFail() })
        await queue.active?.value
        XCTAssertEqual(clock.sent.compactMap(\.sampleSeq).filter { $0 > 1 }, [6, 7, 8])
        XCTAssertLessThan(clock.time, 105)
        queue.submit(sample(9), send: { item in
            clock.sent.append(item)
            return .retry
        }, onRejoin: { XCTFail() })
        await queue.active?.value
        XCTAssertLessThan(clock.time, 225)
        XCTAssertGreaterThan(clock.time, 215)
        XCTAssertEqual(clock.sent.last?.sampleSeq, 9)
    }
}

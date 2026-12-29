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

private final class TelemetryBatchStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let batch = url.query == "batch=1"
        let code = batch && url.host == "rollback.invalid" ? 400 : 200
        if batch {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer first")
            let bytes: Data
            if let body = request.httpBody { bytes = body }
            else if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                bytes = (try? Data(reading: stream)) ?? Data()
            } else { bytes = Data() }
            let rows = try? JSONDecoder().decode([CatGatewayTelemetryRequest].self, from: bytes)
            XCTAssertEqual(rows?.compactMap(\.sampleSeq), [2,3,4])
            XCTAssertEqual(rows?.last?.event, "leave")
            XCTAssertEqual(rows?.first?.replayed, true)
        }
        let hdr = url.host == "legacy.invalid" ? [:] : ["X-CatRTC-Telemetry-Batch":"16"]
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: hdr)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"code":0,"message":"ok"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private extension Data {
    init(reading stream: InputStream) throws {
        self.init()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = stream.read(&buf, maxLength: buf.count)
            if n < 0 { throw URLError(.cannotDecodeContentData) }
            if n == 0 { return }
            append(contentsOf: buf.prefix(n))
        }
    }
}

extension TelemetryDeliveryTests {
    func testBacklogIncludesFinalLeaveAndDoesNotMixTickets() async throws {
        for host in ["new.invalid","legacy.invalid","rollback.invalid"] {
            let clock = Clock()
            let queue = clock.outbox()
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [TelemetryBatchStub.self]
            let gateway = CatGatewayClient(baseURL: URL(string: "https://" + host)!, urlSession: URLSession(configuration: cfg))
            queue.submit(sample(1, "join"), send: { join in
                for n in 2...5 {
                    let token = n == 5 ? "new-token" : "first"
                    queue.submit(self.sample(n, n == 4 ? "leave" : "stats"),
                                 destination: .init(gateway: gateway, token: token), send: { row in
                        clock.sent.append(row)
                        return .accepted
                    }, onRejoin: { XCTFail() })
                }
                clock.time += host == "new.invalid" ? 3.5 : 1.5
                return await gateway.sendTelemetry(join, token: "first")
            }, onRejoin: { XCTFail() })
            await queue.active?.value
            XCTAssertEqual(clock.sent.compactMap(\.sampleSeq), host == "new.invalid" ? [5] : [2,3,4,5])
            XCTAssertEqual(gateway.supportsTelemetryBatch, host == "new.invalid")
        }
    }
}

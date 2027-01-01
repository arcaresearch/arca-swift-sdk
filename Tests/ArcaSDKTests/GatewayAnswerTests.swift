import XCTest
@testable import ArcaSDK

/// What the client does with an answer of 502, 503 or 504. A read is asked
/// again. A mutation may have been carried out although its answer was lost, so
/// it is sent again only with an operation path, and never after an answer that
/// carries an error code.
final class GatewayAnswerTests: XCTestCase {

    private struct Probe: Decodable, Sendable { let ok: Bool }

    private static let page = "<html>Bad gateway</html>"
    private static let coded = #"{"success":false,"error":{"code":"SERVICE_UNAVAILABLE","message":"try later","errorId":"err_1"}}"#

    override func setUp() { super.setUp(); GatewayProtocol.reset() }

    private func sdk() throws -> Arca {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GatewayProtocol.self]
        return try Arca(token: "test", baseURL: URL(string: "https://gateway.test")!, realmId: "rlm_test", urlSessionConfiguration: config)
    }

    private func failure(_ call: () async throws -> Void) async -> Error? {
        do { try await call(); return nil } catch { return error }
    }

    private func assertCode(_ error: Error?, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        guard case .unknown(let code, let message, let errorId)? = error as? ArcaError else {
            return XCTFail("\(what): the error lost its code: \(String(describing: error))", file: file, line: line)
        }
        XCTAssertEqual(code, "SERVICE_UNAVAILABLE", what, file: file, line: line)
        XCTAssertEqual(message, "try later", what, file: file, line: line)
        XCTAssertEqual(errorId, "err_1", what, file: file, line: line)
    }

    func testAReadIsAskedAgainAndKeepsItsCode() async throws {
        let arca = try sdk()
        GatewayProtocol.answer(503, Self.coded)
        let error = await failure { let _: Probe = try await arca.client.get("/probe") }
        XCTAssertEqual(GatewayProtocol.methods, ["GET", "GET", "GET"])
        assertCode(error, "read")
    }

    func testAMutationWithoutAnOperationPathIsSentOnce() async throws {
        let arca = try sdk()
        let calls: [(String, () async throws -> Void)] = [
            ("isolated margin", { _ = try await arca.updateIsolatedMargin(objectId: "obj_1", market: "hl:0:BTC", amount: "10") }),
            ("payment link", { _ = try await arca.createPaymentLink(type: .deposit, arcaRef: "/a", amount: "10").submitted }),
            ("fund", { _ = try await arca.fundAccount(arcaRef: "/a", amount: "10").submitted }),
            ("defund", { _ = try await arca.defundAccount(arcaPath: "/a", amount: "10").submitted }),
            ("empty path", { _ = try await arca.transfer(path: "", from: "/a", to: "/b", amount: "10").submitted }),
            ("delete object", { _ = try await arca.ensureDeleted(ref: "/a", sweepTo: "/b").submitted }),
            ("post", { let _: Probe = try await arca.client.post("/probe") }),
            ("patch", { let _: Probe = try await arca.client.patch("/probe") }),
            ("put", { let _: Probe = try await arca.client.put("/probe") }),
            ("delete", { let _: Probe = try await arca.client.delete("/probe") }),
        ]
        for status in [502, 503, 504] {
            for (name, call) in calls {
                GatewayProtocol.reset()
                GatewayProtocol.answer(status, Self.page)
                let error = await failure(call)
                XCTAssertEqual(GatewayProtocol.methods.count, 1, "\(name) was sent again after \(status)")
                guard case .nonJsonResponse(status, _)? = error as? ArcaError else {
                    XCTFail("\(name): \(String(describing: error))"); continue
                }
            }
        }
        for (name, call) in calls {
            GatewayProtocol.reset()
            GatewayProtocol.answer(503, Self.coded)
            let error = await failure(call)
            XCTAssertEqual(GatewayProtocol.methods.count, 1, "\(name) was sent again")
            assertCode(error, name)
        }
    }

    func testAnOperationPathAllowsASecondRequestOnlyWithoutAnErrorCode() async throws {
        let arca = try sdk()
        let calls: [(String, () async throws -> Void)] = [
            ("transfer", { _ = try await arca.transfer(path: "/op/1", from: "/a", to: "/b", amount: "10").submitted }),
            ("fund", { _ = try await arca.fundAccount(arcaRef: "/a", amount: "10", path: "/op/2").submitted }),
            ("cancel", { _ = try await arca.cancelOrder(path: "/op/3", objectId: "obj_1", orderId: "1").submitted }),
            ("resize", { _ = try await arca.modifyOrder(path: "/op/4", objectId: "obj_1", orderId: "1", newSize: "2").submitted }),
        ]
        for (name, call) in calls {
            GatewayProtocol.reset()
            GatewayProtocol.answer(502, Self.page)
            _ = await failure(call)
            XCTAssertEqual(GatewayProtocol.methods.count, 3, "\(name): the server recognises the path")
            XCTAssertEqual(Set(GatewayProtocol.bodies).count, 1, "\(name): a repeated request is the same request")

            GatewayProtocol.reset()
            GatewayProtocol.answer(503, Self.coded)
            let error = await failure(call)
            XCTAssertEqual(GatewayProtocol.methods.count, 1, "\(name): an answer with a code stands")
            assertCode(error, name)
        }
    }

    /// JSON that is not Arca's error form, as something in front of Arca may send.
    func testAnAnswerInJsonThatIsNotArcasHasNoErrorCode() async throws {
        let arca = try sdk()
        for body in [#"{"message":"upstream error"}"#, #"{"error":"upstream error"}"#, "[]"] {
            let calls: [(Int, () async throws -> Void)] = [
                (1, { _ = try await arca.updateIsolatedMargin(objectId: "obj_1", market: "hl:0:BTC", amount: "10") }),
                (3, { _ = try await arca.transfer(path: "/op/1", from: "/a", to: "/b", amount: "10").submitted }),
            ]
            for (times, call) in calls {
                GatewayProtocol.reset()
                GatewayProtocol.answer(503, body)
                let error = await failure(call)
                XCTAssertEqual(GatewayProtocol.methods.count, times, body)
                guard case .unknown("HTTP_503", _, _)? = error as? ArcaError else {
                    XCTFail("\(body): \(String(describing: error))"); continue
                }
            }
        }
    }

    func testAFailedOperationIsDescribedByItsFailureMessage() throws {
        func described(_ failureMessage: String) throws -> String? {
            let operation = try JSONDecoder().decode(Operation.self, from: Data("""
            {"id":"opr_1","realmId":"rlm_1","path":"/op/1","type":"transfer","state":"failed",
             "outcome":"{\\"error\\":\\"internal words\\"}","failureMessage":\(failureMessage),
             "createdAt":"2027-01-01T00:00:00.000000Z","updatedAt":"2027-01-01T00:00:00.000000Z"}
            """.utf8))
            return ArcaError.operationFailed(operation: operation).errorDescription
        }
        XCTAssertEqual(try described(#""There is not enough money in this account.""#), "There is not enough money in this account.")
        XCTAssertEqual(try described("null"), "This operation could not be completed.")
        XCTAssertEqual(try described(#""""#), "This operation could not be completed.")
    }
}

/// Answers every request alike and records what was sent.
private final class GatewayProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var status = 200
    private static var body = ""
    private static var seen: [(method: String, body: Data)] = []

    static var methods: [String] { lock.lock(); defer { lock.unlock() }; return seen.map(\.method) }
    static var bodies: [Data] { lock.lock(); defer { lock.unlock() }; return seen.map(\.body) }
    static func reset() { lock.lock(); defer { lock.unlock() }; status = 200; body = ""; seen = [] }
    static func answer(_ status: Int, _ body: String) { lock.lock(); defer { lock.unlock() }; self.status = status; self.body = body }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "gateway.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var sent = request.httpBody ?? Data()
        if sent.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }; sent.append(buffer, count: count)
            }
        }
        // Key order is not fixed between two encodings of one body.
        if let object = try? JSONSerialization.jsonObject(with: sent),
           let sorted = try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys) { sent = sorted }
        Self.lock.lock()
        Self.seen.append((request.httpMethod ?? "", sent)); let status = Self.status, body = Self.body
        Self.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

import XCTest
@testable import ArcaSDK

/// Moves contract revision 10: every route-list field is on every row, and a
/// direction that is not live answers 403 V9_MOVE_ROUTE_DISABLED.
final class CrossingRouteListTests: XCTestCase {
    func testARouteRowFromAnOlderServerReadsEveryStringAsEmpty() throws {
        let old = #"{"route":"cash_to_cash","direction":"out_of_atlas","from":"zero","to":"hyperevm","allowed":false,"requiresSetup":false,"typicalSeconds":90}"#
        let row = try JSONDecoder().decode(WalletCashRoutePreview.self, from: Data(old.utf8))
        XCTAssertEqual([row.reason, row.minimumRaw, row.maxRaw, row.limitedBy, row.currencyIn, row.routeMaxRaw], ["", "", "", "", "", ""])
        let current = #"{"route":"cash_to_cash","direction":"into_atlas","from":"hyperevm","to":"zero","currencyIn":"USDC","currencyOut":"USDT","allowed":false,"reason":"route_disabled","requiresSetup":true,"minimumRaw":"","maxRaw":"","limitedBy":"","routeMaxRaw":"","routeMaxReadAt":"","routeMaxStaleAt":"","typicalSeconds":150,"maxSeconds":2400}"#
        let disabled = try JSONDecoder().decode(WalletCashRoutePreview.self, from: Data(current.utf8))
        XCTAssertEqual(disabled.reason, "route_disabled")
        XCTAssertEqual(disabled.typicalSeconds, 150)
        XCTAssertEqual(disabled.maxSeconds, 2400)
        XCTAssertEqual(row.maxSeconds, 0, "an older server's row: unknown")
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(row)) as? [String: Any])
        XCTAssertEqual(encoded["limitedBy"] as? String, "")
    }

    func testARouteThatIsNotLiveSurfacesItsCodeOnce() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RouteDisabledProtocol.self]
        let arca = try Arca(token: "test", baseURL: URL(string: "https://route-disabled.test")!, realmId: "rlm_trusted", urlSessionConfiguration: config)
        RouteDisabledProtocol.reset()
        do {
            _ = try await arca.getFundingV9Move("opr_crossing")
            XCTFail("a disabled route answered")
        } catch ArcaError.unknown(let code, _, _) {
            XCTAssertEqual(code, "V9_MOVE_ROUTE_DISABLED")
        } catch {
            XCTFail("\(error)")
        }
        XCTAssertEqual(RouteDisabledProtocol.count, 1)
    }
}

private final class RouteDisabledProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var calls = 0
    static var count: Int { lock.lock(); defer { lock.unlock() }; return calls }
    static func reset() { lock.lock(); defer { lock.unlock() }; calls = 0 }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "route-disabled.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.calls += 1; Self.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        let body = #"{"success":false,"error":{"code":"V9_MOVE_ROUTE_DISABLED","message":"The crossing out of ATLAS is not live for this realm"}}"#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

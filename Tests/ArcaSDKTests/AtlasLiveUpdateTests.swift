import XCTest
@testable import ArcaSDK

/// An ATLAS account updates through the unchanged `watchExchangeState`, from
/// the same `exchange.updated` push a Hyperliquid account gets: the whole
/// state inline, with `pendingIntents`, so no REST read follows. The same
/// client code runs on a Hyperliquid state and on the ATLAS fixture
/// (sdk/testdata/atlas-exchange-reads/state.json, written by the platform's
/// route code) and must give the same app-visible result.
final class AtlasLiveUpdateTests: XCTestCase {

    private static var fixture: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("testdata/atlas-exchange-reads/state.json")
    }

    private static let hyperliquidState: [String: Any] = [
        "account": ["id": "0x00000000000000000000000000000000000000b1", "realmId": "rlm_test", "name": "main",
                    "createdAt": "2026-11-30T09:00:00Z", "updatedAt": "2026-11-30T09:00:00Z"],
        "marginSummary": ["equity": "41.5", "initialMarginUsed": "11.8", "maintenanceMarginRequired": "5.9",
                          "availableToWithdraw": "30", "totalNtlPos": "1180", "totalUnrealizedPnl": "1.5", "totalRawUsd": "40"],
        "positions": [["id": "pos_1", "market": "hl:0:BTC", "side": "long", "size": "0.02", "entryPrice": "59000",
                       "leverage": 10, "marginUsed": "11.8", "marginMode": "cross", "createdAt": "", "updatedAt": "2026-11-30T09:00:00Z"]],
        "openOrders": [
            ["id": "1", "market": "hl:0:BTC", "side": "buy", "orderType": "LIMIT", "price": "60000", "size": "0.01", "filledSize": "0",
             "status": "OPEN", "reduceOnly": false, "timeInForce": "GTC", "leverage": 10],
            ["id": "2", "market": "hl:0:BTC", "side": "sell", "orderType": "LIMIT", "price": "62000", "size": "0.01", "filledSize": "0",
             "status": "OPEN", "reduceOnly": false, "timeInForce": "ALO", "leverage": 10],
        ],
        "pendingIntents": [],
        "observedAt": "2026-11-30T09:00:02Z",
    ]

    private static func atlasState() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: fixture.path) else { throw XCTSkip("fixtures not present at \(fixture.path)") }
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any])
        return try XCTUnwrap(root["data"] as? [String: Any])
    }

    /// The push: the position grew and the second order is gone, read later.
    private static func pushed(from state: [String: Any]) -> [String: Any] {
        var next = state
        var positions = state["positions"] as! [[String: Any]]
        positions[0]["size"] = "0.03"
        next["positions"] = positions
        next["openOrders"] = Array((state["openOrders"] as! [[String: Any]]).prefix(1))
        next["observedAt"] = "2026-11-30T09:00:09Z"
        return next
    }

    private struct Seen: Equatable {
        let positionSizes: [String]
        let orderCount: Int
        let equity: String
        let restReads: Int
    }

    private func run(initial: [String: Any], pushWithoutIntents: Bool = false) async throws -> Seen {
        LiveUpdateProtocol.reset(state: initial)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LiveUpdateProtocol.self] + (config.protocolClasses ?? [])
        let arca = try Arca(token: fakeJwt(), baseURL: URL(string: "http://localhost:19998")!, urlSessionConfiguration: config)
        let stream = try await arca.watchExchangeState(objectId: "obj_1")
        let updated = expectation(description: "push applied")
        // An ATLAS account emits once more when its market tiers arrive.
        updated.assertForOverFulfill = false
        let observer = stream.exchangeState.onChange { state in
            if state?.positions.first?.size == "0.03" || pushWithoutIntents { updated.fulfill() }
        }
        var event = ["type": "exchange.updated", "entityId": "obj_1", "entityPath": "/exchanges/main"] as [String: Any]
        var push = Self.pushed(from: initial)
        if pushWithoutIntents { push.removeValue(forKey: "pendingIntents") }
        event["exchangeState"] = push
        await arca.ws.injectMessage(String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self))
        await fulfillment(of: [updated], timeout: 2.0)
        let state = try XCTUnwrap(stream.exchangeState.value)
        if pushWithoutIntents {
            // The push was not taken as a whole state: the watcher read it over REST.
            for _ in 0..<50 where LiveUpdateProtocol.stateReads < 2 { try await Task.sleep(nanoseconds: 20_000_000) }
        }
        let seen = Seen(positionSizes: state.positions.map(\.size), orderCount: state.openOrders.count,
                        equity: state.marginSummary.equity, restReads: LiveUpdateProtocol.stateReads)
        stream.exchangeState.removeObserver(observer)
        await stream.stop()
        await arca.ws.disconnect()
        return seen
    }

    func testAnAtlasAccountUpdatesFromThePushLikeAHyperliquidAccount() async throws {
        let hyperliquid = try await run(initial: Self.hyperliquidState)
        let atlas = try await run(initial: try Self.atlasState())
        XCTAssertEqual(hyperliquid, Seen(positionSizes: ["0.03"], orderCount: 1, equity: "41.5", restReads: 1))
        XCTAssertEqual(atlas, hyperliquid)
    }

    /// What the server's push must carry: without `pendingIntents` the SDK
    /// does not take the inline state as the whole state and reads REST again.
    func testAPushWithoutPendingIntentsCostsARestRead() async throws {
        let atlas = try await run(initial: try Self.atlasState(), pushWithoutIntents: true)
        XCTAssertEqual(atlas.restReads, 2)
    }

    /// The liquidation estimate reaches the app through the unchanged watcher:
    /// the tiers load once for an ATLAS account and the state is re-emitted
    /// with `liquidationPrice` filled.
    func testTheWatcherFillsTheLiquidationEstimateForAnAtlasAccount() async throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        url.appendPathComponent("testdata/atlas-exchange-reads/state-with-figures.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("fixtures not present") }
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        LiveUpdateProtocol.reset(state: try XCTUnwrap(root["data"] as? [String: Any]))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LiveUpdateProtocol.self] + (config.protocolClasses ?? [])
        let arca = try Arca(token: fakeJwt(), baseURL: URL(string: "http://localhost:19998")!, urlSessionConfiguration: config)
        let stream = try await arca.watchExchangeState(objectId: "obj_1")
        let filled = expectation(description: "estimate filled")
        filled.assertForOverFulfill = false
        let observer = stream.exchangeState.onChange { state in
            if state?.positions.first?.liquidationPrice != nil { filled.fulfill() }
        }
        if stream.exchangeState.value?.positions.first?.liquidationPrice != nil { filled.fulfill() }
        await fulfillment(of: [filled], timeout: 3.0)
        let price = try XCTUnwrap(stream.exchangeState.value?.positions.first?.liquidationPrice.flatMap(Double.init))
        XCTAssertEqual(price, 60000 - 45 / (0.02 * (1 - 0.0125)), accuracy: 1e-6)
        stream.exchangeState.removeObserver(observer)
        await stream.stop()
        await arca.ws.disconnect()
    }

    private func fakeJwt() -> String {
        func b64(_ s: String) -> String {
            Data(s.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        return "\(b64(#"{"alg":"HS256","typ":"JWT"}"#)).\(b64(#"{"realmId":"rlm_test","sub":"usr_test"}"#)).fakesig"
    }
}

private final class LiveUpdateProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var _state: Data = Data()
    private static var _reads = 0

    static func reset(state: [String: Any]) {
        lock.lock(); defer { lock.unlock() }
        _state = try! JSONSerialization.data(withJSONObject: ["success": true, "data": state])
        _reads = 0
    }

    static var stateReads: Int { lock.lock(); defer { lock.unlock() }; return _reads }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "localhost" && ((request.url?.path.hasPrefix("/api/v1/objects/") ?? false) || request.url?.path == "/api/v1/exchange/market/meta")
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        var status = 200
        let body: Data
        switch url.path {
        case "/api/v1/objects/obj_1":
            body = Data(#"""
            {"success":true,"data":{"object":{"id":"obj_1","realmId":"rlm_test","path":"/exchanges/main","type":"exchange",
            "denomination":"USD","status":"active","metadata":null,"deletedAt":null,"systemOwned":false,
            "createdAt":"2026-11-30T09:00:00Z","updatedAt":"2026-11-30T09:00:00Z"},"operations":[],"events":[],"deltas":[],"balances":[]}}
            """#.utf8)
        case "/api/v1/exchange/market/meta":
            body = Data(#"{"success":true,"data":{"universe":[{"name":"gll:4294967297","symbol":"BTC","exchange":"gll","index":0,"szDecimals":5,"maxLeverage":40,"onlyIsolated":false,"takerFeeRate":"0.00045","marginTiers":[{"notionalCapUsd":5000000,"imrBps":250,"mmrBps":125},{"imrBps":500,"mmrBps":250}]}]}}"#.utf8)
        case "/api/v1/objects/obj_1/exchange/state":
            Self.lock.lock(); Self._reads += 1; body = Self._state; Self.lock.unlock()
        default:
            status = 404
            body = Data(#"{"success":false,"error":{"code":"NOT_FOUND","message":"Not found"}}"#.utf8)
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

import XCTest
@testable import ArcaSDK

/// Integration tests for `Arca.watchMaxOrderSize`.
///
/// These mirror the TypeScript SDK's `MaxOrderSizeWatchStream` tests for
/// dynamic MMR resolution. The pure-function `deriveActiveAssetData` is
/// covered separately in `ActiveAssetDerivationTests`; the value of these
/// tests is in exercising the watch stream's wiring — proving that:
///
/// 1. `watchMaxOrderSize` actually calls `getActiveAssetData` to resolve MMR
///    when the caller doesn't supply one.
/// 2. The resolved MMR (e.g. `0.01` for BTC, derived from the asset's margin
///    table) flows into the first `ActiveAssetData` emitted by the stream
///    instead of the hardcoded `0.03` fallback.
/// 3. The MMR persists across price recomputes — every subsequent emit from
///    the live mids stream must carry the same dynamic MMR, otherwise
///    `Arca.orderBreakdown`'s liquidation estimate flips between the right
///    value and `0.03` as prices tick.
/// 4. When the caller supplies an explicit MMR, the stream uses it verbatim.
///    The one `getActiveAssetData` fetch still runs, because it is also the
///    source of the asset's margin tiers and top-of-book bid/ask (neither of
///    which the options carry nor the client can derive from market meta).
final class MaxOrderSizeWatchTests: XCTestCase {

    private var sessionConfig: URLSessionConfiguration!

    override func setUp() {
        super.setUp()
        sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [MaxOrderSizeMockProtocol.self] + (sessionConfig.protocolClasses ?? [])
        MaxOrderSizeMockProtocol.reset()
    }

    override func tearDown() {
        sessionConfig = nil
        MaxOrderSizeMockProtocol.reset()
        super.tearDown()
    }

    // MARK: - Auto-fetch MMR

    func testAutoFetchesDynamicMaintenanceMarginRateWhenOmitted() async throws {
        // Backend returns 0.01 (a real value for tiered assets like BTC).
        // Without auto-fetch, the stream would emit 0.03 — the old hardcoded
        // default — and `orderBreakdown`'s liquidation price would be wrong
        // for every tiered asset.
        MaxOrderSizeMockProtocol.maintenanceMarginRate = "0.01"

        let arca = makeArca()
        let watchTask = Task { () -> MaxOrderSizeWatchStream in
            try await arca.watchMaxOrderSize(options: MaxOrderSizeWatchOptions(
                objectId: "obj_1",
                market: "hl:0:BTC",
                side: .buy,
                leverage: 5,
                feeScale: 1.0
            ))
        }

        try? await Task.sleep(nanoseconds: 100_000_000)
        await arca.ws.injectMessage(#"{"type":"mids.snapshot","mids":{"hl:0:BTC":"80000"}}"#)

        let stream = try await watchTask.value
        await stream.ready()

        XCTAssertEqual(stream.activeAssetData.value?.maintenanceMarginRate, "0.01",
                       "Stream must surface the per-asset MMR resolved at construction, not the 0.03 fallback")
        XCTAssertEqual(MaxOrderSizeMockProtocol.activeAssetDataRequestCount, 1,
                       "watchMaxOrderSize should fetch MMR once via getActiveAssetData when not provided")

        await stream.stop()
        await arca.ws.disconnect()
    }

    // MARK: - Explicit override

    func testHonorsExplicitMaintenanceMarginRateButStillResolvesTiersAndSpread() async throws {
        // A caller-supplied MMR must win over whatever the server returns. The
        // getActiveAssetData fetch still happens once, though: it's also the
        // source of the asset's margin tiers and top-of-book bid/ask, which the
        // options can't carry and the client can't derive from market meta.
        // (Matches the TS SDK, where supplying MMR alone does not short-circuit
        // the fetch because tiers are still needed.)
        MaxOrderSizeMockProtocol.maintenanceMarginRate = "0.01"

        let arca = makeArca()
        let watchTask = Task { () -> MaxOrderSizeWatchStream in
            try await arca.watchMaxOrderSize(options: MaxOrderSizeWatchOptions(
                objectId: "obj_1",
                market: "hl:0:BTC",
                side: .buy,
                leverage: 5,
                feeScale: 1.0,
                maintenanceMarginRate: "0.005"
            ))
        }

        try? await Task.sleep(nanoseconds: 100_000_000)
        await arca.ws.injectMessage(#"{"type":"mids.snapshot","mids":{"hl:0:BTC":"80000"}}"#)

        let stream = try await watchTask.value
        await stream.ready()

        XCTAssertEqual(stream.activeAssetData.value?.maintenanceMarginRate, "0.005",
                       "Caller-supplied MMR must win over the auto-fetched value")
        XCTAssertEqual(MaxOrderSizeMockProtocol.activeAssetDataRequestCount, 1,
                       "The fetch still runs once to resolve margin tiers and the bid/ask spread")

        await stream.stop()
        await arca.ws.disconnect()
    }

    // MARK: - Persistence across recomputes

    func testMaintenanceMarginRatePersistsAcrossPriceUpdates() async throws {
        // Regression: an earlier implementation resolved MMR once but then
        // dropped it on every recompute, so the very next mids tick would
        // emit 0.03. Verify a price update keeps the dynamic value.
        MaxOrderSizeMockProtocol.maintenanceMarginRate = "0.012"

        let arca = makeArca()
        let watchTask = Task { () -> MaxOrderSizeWatchStream in
            try await arca.watchMaxOrderSize(options: MaxOrderSizeWatchOptions(
                objectId: "obj_1",
                market: "hl:0:BTC",
                side: .buy,
                leverage: 5,
                feeScale: 1.0
            ))
        }

        try? await Task.sleep(nanoseconds: 100_000_000)
        await arca.ws.injectMessage(#"{"type":"mids.snapshot","mids":{"hl:0:BTC":"80000"}}"#)

        let stream = try await watchTask.value
        await stream.ready()

        XCTAssertEqual(stream.activeAssetData.value?.maintenanceMarginRate, "0.012")

        let received = expectation(description: "received recomputed update on price tick")
        let consumer = Task {
            for await update in stream.updates {
                XCTAssertEqual(update.maintenanceMarginRate, "0.012",
                               "Recomputes triggered by mids must reuse the dynamic MMR")
                received.fulfill()
                return
            }
        }

        try? await Task.sleep(nanoseconds: 50_000_000)
        await arca.ws.injectMessage(#"{"type":"mids.updated","mids":{"hl:0:BTC":"80100"},"deliverySeq":1}"#)

        await fulfillment(of: [received], timeout: 1.0)
        XCTAssertEqual(stream.activeAssetData.value?.maintenanceMarginRate, "0.012",
                       "Latest snapshot on the box must still carry the dynamic MMR")

        consumer.cancel()
        await stream.stop()
        await arca.ws.disconnect()
    }

    // MARK: - Server-authoritative pricing

    func testServerModeUsesServerActiveAssetDataAndIgnoresMidTicks() async throws {
        // Object priced by the server (sim-only overlay). Max-order-size must
        // come from the server's active-asset-data endpoint, and raw mid ticks
        // must NOT trigger a local recompute.
        MaxOrderSizeMockProtocol.exchangePricingMode = "server"
        MaxOrderSizeMockProtocol.maintenanceMarginRate = "0.01"

        let arca = makeArca()
        let watchTask = Task { () -> MaxOrderSizeWatchStream in
            try await arca.watchMaxOrderSize(options: MaxOrderSizeWatchOptions(
                objectId: "obj_1",
                market: "hl:0:BTC",
                side: .buy,
                leverage: 5,
                feeScale: 1.0
            ))
        }

        try? await Task.sleep(nanoseconds: 100_000_000)
        await arca.ws.injectMessage(#"{"type":"mids.snapshot","mids":{"hl:0:BTC":"80000"}}"#)

        let stream = try await watchTask.value
        await stream.ready()

        // The server's active-asset-data returns maxBuySize "0". Local derivation
        // from equity 10000 / leverage 5 / mark 80000 would be non-zero, so "0"
        // proves the value came from the server, not the raw-mid path.
        XCTAssertEqual(stream.activeAssetData.value?.maxBuySize, "0",
                       "server-mode max-order-size must come from getActiveAssetData, not local derivation")
        XCTAssertEqual(stream.activeAssetData.value?.markPx, "80000")

        // A mid tick must be ignored (no recompute, no emission) in server mode.
        let noEmit = expectation(description: "no recompute emission on mid tick in server mode")
        noEmit.isInverted = true
        let consumer = Task {
            for await _ in stream.updates {
                noEmit.fulfill()
                return
            }
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        await arca.ws.injectMessage(#"{"type":"mids.updated","mids":{"hl:0:BTC":"81000"},"deliverySeq":1}"#)
        await fulfillment(of: [noEmit], timeout: 0.4)

        consumer.cancel()
        await stream.stop()
        await arca.ws.disconnect()
    }

    func testQuietServerPricedMaxSizeRefreshesWithoutMarketTicks() async throws {
        MaxOrderSizeMockProtocol.exchangePricingMode = "server"
        MaxOrderSizeMockProtocol.refreshIntervalMs = 5000
        let arca = makeArca()
        let task = Task {
            try await arca.watchMaxOrderSize(options: MaxOrderSizeWatchOptions(
                objectId: "obj_1", market: "hl:0:BTC", side: .buy, leverage: 5, feeScale: 1.0))
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        await arca.ws.injectMessage(#"{"type":"mids.snapshot","mids":{"hl:0:BTC":"80000"}}"#)
        let stream = try await task.value
        XCTAssertEqual(stream.activeAssetData.value?.maintenanceMarginRate, "0.01")
        MaxOrderSizeMockProtocol.maintenanceMarginRate = "0.025"
        let refreshed = expectation(description: "quiet server size refresh")
        let observer = stream.activeAssetData.onChange { data in
            if data?.maintenanceMarginRate == "0.025" { refreshed.fulfill() }
        }
        await fulfillment(of: [refreshed], timeout: 7)
        stream.activeAssetData.removeObserver(observer)
        XCTAssertEqual(stream.activeAssetData.value?.maxBuySize, "0")
        XCTAssertEqual(MaxOrderSizeMockProtocol.activeAssetDataRequestCount, 3)
        await stream.stop()
        await arca.ws.disconnect()
    }

    // MARK: - Late subscriber on a quiet market

    /// Gobi's 2026-09-09 reproduction, with the outcome it should have had.
    ///
    /// An app-wide `watchPrices()` takes the 0→1 mids-subscription edge and so
    /// is the only consumer registered when the server answers with its one
    /// `mids.snapshot`. `watchMaxOrderSize` opens a second consumer, which used
    /// to start from an empty map: for a market that does not tick between
    /// subscribe and use, it returned "successfully" with no sizing and stayed
    /// that way until that one market moved. On a quiet market (Palladium, in
    /// their trace) that was the whole time the trader was on the ticket.
    ///
    /// The retained snapshot is replayed to the late consumer, so it starts
    /// from the same prices the app-wide watcher already had.
    func testLateSizingWatchInheritsRetainedSnapshotForQuietMarket() async throws {
        let arca = makeArca()

        let appPricesTask = Task { try await arca.watchPrices() }
        try await Task.sleep(nanoseconds: 100_000_000)
        await arca.ws.injectMessage(#"{"type":"mids.snapshot","mids":{"hl:0:BTC":"80000","hl:0:ADA":"0.5"}}"#)
        let appPrices = try await appPricesTask.value
        XCTAssertEqual(appPrices.prices.value["hl:0:BTC"], "80000")

        let sizingTask = Task {
            try await arca.watchMaxOrderSize(options: MaxOrderSizeWatchOptions(
                objectId: "obj_1", market: "hl:0:BTC", side: .buy, leverage: 5, feeScale: 1.0))
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        // A tick for an unrelated, actively-moving market. It must not be what
        // the quiet market's sizing depends on.
        await arca.ws.injectMessage(#"{"type":"mids.updated","mids":{"hl:0:ADA":"0.51"}}"#)
        let sizing = try await sizingTask.value

        XCTAssertEqual(MaxOrderSizeMockProtocol.activeAssetDataRequestCount, 1)
        XCTAssertNotNil(sizing.activeAssetData.value,
                        "A late sizing watch must inherit the retained snapshot, not wait for its market to tick")
        XCTAssertEqual(sizing.activeAssetData.value.flatMap { Double($0.markPx) }, 80000)
        XCTAssertNil(sizing.pendingReason.value)
        XCTAssertEqual(sizing.state.value, .connected)

        await sizing.stop()
        await appPrices.stop()
        await arca.ws.disconnect()
    }

    /// The market is absent from the snapshot entirely (never ticked since the
    /// socket opened), so the replay cannot supply its mark. The
    /// `getActiveAssetData` response fetched at setup carries one, and it is
    /// enough to return with sizing.
    func testActiveAssetDataMarkSeedsSizingWhenMidsLackTheMarket() async throws {
        let arca = makeArca()

        let sizingTask = Task {
            try await arca.watchMaxOrderSize(options: MaxOrderSizeWatchOptions(
                objectId: "obj_1", market: "hl:0:BTC", side: .buy, leverage: 5, feeScale: 1.0))
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        // A snapshot without the selected market: the inner watchPrices() can
        // resolve, but there is no BTC mid anywhere in the price map.
        await arca.ws.injectMessage(#"{"type":"mids.snapshot","mids":{"hl:0:ADA":"0.5"}}"#)
        let sizing = try await sizingTask.value

        XCTAssertNotNil(sizing.activeAssetData.value,
                        "The setup active-asset-data read already carries a mark; sizing must use it")
        XCTAssertEqual(sizing.activeAssetData.value.flatMap { Double($0.markPx) }, 80000)
        XCTAssertNil(sizing.pendingReason.value)

        // A live mid for the market supersedes the seed.
        let repriced = expectation(description: "live mid overrides the seeded mark")
        let observer = sizing.activeAssetData.onChange { data in
            if let px = data.flatMap({ Double($0.markPx) }), px == 81000 { repriced.fulfill() }
        }
        await arca.ws.injectMessage(#"{"type":"mids.updated","mids":{"hl:0:BTC":"81000"}}"#)
        await fulfillment(of: [repriced], timeout: 2)
        sizing.activeAssetData.removeObserver(observer)

        await sizing.stop()
        await arca.ws.disconnect()
    }

    /// Neither the price map nor the active-asset-data read can price the
    /// market. The stream must say so rather than return a silent nil: `state`
    /// stays `.loading` and `pendingReason` names the missing input.
    func testPendingReasonReportsMissingMarkWhenNothingCanPriceTheMarket() async throws {
        MaxOrderSizeMockProtocol.markPx = "0"
        let arca = makeArca()

        let sizingTask = Task {
            try await arca.watchMaxOrderSize(options: MaxOrderSizeWatchOptions(
                objectId: "obj_1", market: "hl:0:BTC", side: .buy, leverage: 5, feeScale: 1.0))
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        await arca.ws.injectMessage(#"{"type":"mids.snapshot","mids":{"hl:0:ADA":"0.5"}}"#)
        let sizing = try await sizingTask.value

        XCTAssertNil(sizing.activeAssetData.value)
        XCTAssertEqual(sizing.pendingReason.value, .awaitingMarkPrice,
                       "An unpriced market is not a $0 account, and the stream has to be able to say which")
        XCTAssertEqual(sizing.state.value, .loading)

        await sizing.stop()
        await arca.ws.disconnect()
    }

    // MARK: - Helpers

    func testStructuralModeSwitchDuringBurstRejectsOlderLocalSizingAndStopEndsPrices() async throws {
        let arca = makeArca()
        await arca.ws.injectMessage(#"{"type":"mids.snapshot","mids":{"hl:0:BTC":"80000"}}"#)
        let stream = try await arca.watchMaxOrderSize(options: MaxOrderSizeWatchOptions(
            objectId: "obj_1", market: "hl:0:BTC", side: .buy, leverage: 5, feeScale: 1))
        XCTAssertNotEqual(stream.activeAssetData.value?.maxBuySize, "0")
        let state = try await arca.getExchangeState(objectId: "obj_1")
        var body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        body["pricingMode"] = "server"
        let event: [String: Any] = ["type": "exchange.updated", "entityId": "obj_1", "exchangeState": body]
        let serverValue = expectation(description: "new structural mode publishes server size")
        let observer = stream.activeAssetData.onChange { if $0?.maxBuySize == "0" { serverValue.fulfill() } }
        for i in 1...1000 {
            await arca.ws.injectMessage("{\"type\":\"mids.updated\",\"mids\":{\"hl:0:BTC\":\"\(80000 + i)\"}}")
        }
        await arca.ws.injectMessage(String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self))
        await fulfillment(of: [serverValue], timeout: 2)
        stream.activeAssetData.removeObserver(observer)
        let noOldLocalResult = expectation(description: "old structural epoch cannot publish local sizing")
        noOldLocalResult.isInverted = true
        let afterSwitch = stream.activeAssetData.onChange { if $0?.maxBuySize != "0" { noOldLocalResult.fulfill() } }
        for i in 1001...2000 {
            await arca.ws.injectMessage("{\"type\":\"mids.updated\",\"mids\":{\"hl:0:BTC\":\"\(80000 + i)\"}}")
        }
        await fulfillment(of: [noOldLocalResult], timeout: 0.1)
        stream.activeAssetData.removeObserver(afterSwitch)
        await stream.stop()

        let stoppedPrices = try await arca.watchPrices(markets: ["hl:0:BTC"])
        let livePrices = try await arca.watchPrices(markets: ["hl:0:BTC"])
        await stoppedPrices.stop()
        let stoppedValue = stoppedPrices.prices.value
        let liveUpdate = expectation(description: "another price watch remains live")
        let liveObserver = livePrices.prices.onChange { if $0["hl:0:BTC"] == "99999" { liveUpdate.fulfill() } }
        await arca.ws.injectMessage(#"{"type":"mids.updated","mids":{"hl:0:BTC":"99999"}}"#)
        await fulfillment(of: [liveUpdate], timeout: 2)
        XCTAssertEqual(stoppedPrices.prices.value, stoppedValue, "explicit stop terminates the private price worker")
        livePrices.prices.removeObserver(liveObserver)
        await livePrices.stop()
        await arca.ws.disconnect()
    }

    // MARK: - Startup

    /// Gobi's 2026-12-29 report: a ticket waited for prices, then the account,
    /// the market, the asset and the object, one after another. The fake server
    /// answers nothing until all three reads have been asked for, and no price
    /// has arrived either, so a read that waits for anything never shows up.
    func testStartupReadsDoNotWaitForPricesOrForEachOther() async throws {
        let reads: Set<String> = ["/api/v1/objects/obj_1", "/api/v1/objects/obj_1/exchange/state",
                                  "/api/v1/objects/obj_1/exchange/active-asset-data"]
        MaxOrderSizeMockProtocol.holdUntilRequested = reads
        let arca = makeArca()
        let watchTask = Task { try await arca.watchMaxOrderSize(options: startupOptions) }

        let asked = await eventually { MaxOrderSizeMockProtocol.requestedPaths.isSuperset(of: reads) }
        XCTAssertTrue(asked, "asked for only \(MaxOrderSizeMockProtocol.requestedPaths.sorted())")

        MaxOrderSizeMockProtocol.holdUntilRequested = []
        await arca.ws.injectMessage(#"{"type":"mids.snapshot","mids":{"hl:0:BTC":"80000"}}"#)
        let stream = try await watchTask.value
        XCTAssertNotNil(stream.activeAssetData.value)
        XCTAssertEqual(stream.activeAssetData.value?.maintenanceMarginRate, "0.01")
        await stream.stop()
        await arca.ws.disconnect()
    }

    func testFailedAccountReadIsThrownWithoutWaitingForPrices() async throws {
        MaxOrderSizeMockProtocol.exchangeStateStatus = 404
        let arca = makeArca()
        let failed = SendableBox(false)
        let watchTask = Task {
            do { _ = try await arca.watchMaxOrderSize(options: startupOptions) } catch { failed.update { $0 = true } }
        }
        // No price is ever sent.
        let threw = await eventually { failed.value }
        XCTAssertTrue(threw)
        watchTask.cancel()
        await watchTask.value
        let markets = await arca.ws.marketDataDiagnostics.requestedPriceMarkets
        XCTAssertEqual(markets, 0, "a failed start must release its price interest")
        await arca.ws.disconnect()
    }

    func testCancelledStartReleasesItsPriceInterest() async throws {
        let arca = makeArca()
        let appPricesTask = Task { try await arca.watchPrices(markets: ["hl:0:ADA"]) }
        try await Task.sleep(nanoseconds: 100_000_000)
        await arca.ws.injectMessage(#"{"type":"mids.snapshot","mids":{"hl:0:ADA":"0.5"}}"#)
        let appPrices = try await appPricesTask.value

        // Prices open at once from the retained map; the reads are still held.
        MaxOrderSizeMockProtocol.holdUntilRequested = ["never"]
        let watchTask = Task { try await arca.watchMaxOrderSize(options: startupOptions) }
        let opened = await eventually { await arca.ws.marketDataDiagnostics.requestedPriceMarkets == 2 }
        XCTAssertTrue(opened)
        try await Task.sleep(nanoseconds: 100_000_000)
        watchTask.cancel()
        do {
            _ = try await watchTask.value
            XCTFail("a cancelled start must not hand back a running stream")
        } catch {}
        let markets = await arca.ws.marketDataDiagnostics.requestedPriceMarkets
        XCTAssertEqual(markets, 1, "only the app's own price watch is left")
        await appPrices.stop()
        await arca.ws.disconnect()
    }

    private let startupOptions = MaxOrderSizeWatchOptions(objectId: "obj_1", market: "hl:0:BTC", side: .buy, leverage: 5, feeScale: 1.0)

    private func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<100 {
            if await condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return await condition()
    }

    private func makeArca() -> Arca {
        try! Arca(
            token: fakeJwt(),
            baseURL: URL(string: "http://localhost:19999")!,
            urlSessionConfiguration: sessionConfig
        )
    }

    private func fakeJwt() -> String {
        let header = base64url(#"{"alg":"HS256","typ":"JWT"}"#)
        let payload = base64url(#"{"realmId":"rlm_test","sub":"usr_test"}"#)
        return "\(header).\(payload).fakesig"
    }

    private func base64url(_ string: String) -> String {
        Data(string.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - URLProtocol mock

private final class MaxOrderSizeMockProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var _activeAssetDataRequestCount = 0
    private static var _maintenanceMarginRate: String = "0.01"
    private static var _exchangePricingMode: String?
    private static var _refreshIntervalMs: Int?
    private static var _markPx: String = "80000"
    private static var _exchangeStateStatus = 200
    private static var _requestedPaths: Set<String> = []
    private static var _holdUntilRequested: Set<String> = []
    private static var _held: [() -> Void] = []

    static var exchangeStateStatus: Int {
        get { lock.lock(); defer { lock.unlock() }; return _exchangeStateStatus }
        set { lock.lock(); _exchangeStateStatus = newValue; lock.unlock() }
    }

    static var requestedPaths: Set<String> {
        lock.lock(); defer { lock.unlock() }
        return _requestedPaths
    }

    /// No response is sent until every one of these paths has been requested.
    static var holdUntilRequested: Set<String> {
        get { lock.lock(); defer { lock.unlock() }; return _holdUntilRequested }
        set { lock.lock(); _holdUntilRequested = newValue; lock.unlock(); releaseHeld() }
    }

    private static func releaseHeld() {
        lock.lock()
        let ready = _requestedPaths.isSuperset(of: _holdUntilRequested) ? _held : []
        if !ready.isEmpty { _held = [] }
        lock.unlock()
        ready.forEach { $0() }
    }

    static var refreshIntervalMs: Int? {
        get { lock.lock(); defer { lock.unlock() }; return _refreshIntervalMs }
        set { lock.lock(); _refreshIntervalMs = newValue; lock.unlock() }
    }

    /// `markPx` on the active-asset-data response. `"0"` models a market the
    /// venue cannot price at all, which is the only case that should leave the
    /// sizing stream without a value.
    static var markPx: String {
        get { lock.lock(); defer { lock.unlock() }; return _markPx }
        set { lock.lock(); _markPx = newValue; lock.unlock() }
    }

    static var exchangePricingMode: String? {
        get { lock.lock(); defer { lock.unlock() }; return _exchangePricingMode }
        set { lock.lock(); _exchangePricingMode = newValue; lock.unlock() }
    }

    static var activeAssetDataRequestCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _activeAssetDataRequestCount
    }

    static var maintenanceMarginRate: String {
        get { lock.lock(); defer { lock.unlock() }; return _maintenanceMarginRate }
        set { lock.lock(); _maintenanceMarginRate = newValue; lock.unlock() }
    }

    static func reset() {
        lock.lock()
        _activeAssetDataRequestCount = 0
        _maintenanceMarginRate = "0.01"
        _exchangePricingMode = nil
        _refreshIntervalMs = nil
        _markPx = "80000"
        _exchangeStateStatus = 200
        _requestedPaths = []
        _holdUntilRequested = []
        _held = []
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url else { return false }
        return url.host == "localhost" && url.path.hasPrefix("/api/v1/")
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        var body: String
        var status = 200

        switch url.path {
        case "/api/v1/objects/obj_1":
            body = #"""
            {
              "success": true,
              "data": {
                "object": {
                  "id": "obj_1",
                  "realmId": "rlm_test",
                  "path": "/exchanges/main",
                  "type": "exchange",
                  "denomination": "USD",
                  "status": "active",
                  "metadata": null,
                  "deletedAt": null,
                  "systemOwned": false,
                  "createdAt": "2026-01-01T00:00:00Z",
                  "updatedAt": "2026-01-01T00:00:00Z"
                },
                "operations": [],
                "events": [],
                "deltas": [],
                "balances": []
              }
            }
            """#

        case "/api/v1/objects/obj_1/exchange/state":
            Self.lock.lock()
            let statePm = Self._exchangePricingMode
            Self.lock.unlock()
            let pmLine = statePm.map { "\"pricingMode\": \"\($0)\",\n                " } ?? ""
            body = """
            {
              "success": true,
              "data": {
                \(pmLine)"account": {
                  "id": "act_1",
                  "realmId": "rlm_test",
                  "name": "main",
                  "createdAt": "2026-01-01T00:00:00Z",
                  "updatedAt": "2026-01-01T00:00:00Z"
                },
                "marginSummary": {
                  "equity": "10000",
                  "initialMarginUsed": "0",
                  "maintenanceMarginRequired": "0",
                  "availableToWithdraw": "10000",
                  "totalNtlPos": "0",
                  "totalUnrealizedPnl": "0"
                },
                "positions": [],
                "openOrders": [],
                "feeRates": {
                  "taker": "0.00035",
                  "maker": "0.0001",
                  "platformFee": "0.0001"
                },
                "pendingIntents": []
              }
            }
            """

        case "/api/v1/objects/obj_1/exchange/active-asset-data":
            Self.lock.lock()
            Self._activeAssetDataRequestCount += 1
            let mmr = Self._maintenanceMarginRate
            let mark = Self._markPx
            Self.lock.unlock()
            body = """
            {
              "success": true,
              "data": {
                "market": "hl:0:BTC",
                "leverage": { "type": "cross", "value": 5 },
                "maxBuySize": "0",
                "maxSellSize": "0",
                "maxBuyUsd": "0",
                "maxSellUsd": "0",
                "availableToTrade": "10000",
                "markPx": "\(mark)",
                "feeRate": "0.00045",
                "maintenanceMarginRate": "\(mmr)"
              }
            }
            """

        default:
            body = #"{"success":false,"error":{"code":"NOT_FOUND","message":"Not found"}}"#
            status = 404
        }

        if url.path.hasSuffix("/exchange/state"), let interval = Self.refreshIntervalMs {
            body = body.replacingOccurrences(of: "\"account\":", with: "\"stateRefreshIntervalMs\":\(interval),\"account\":")
        }

        if url.path.hasSuffix("/exchange/state"), Self.exchangeStateStatus != 200 {
            status = Self.exchangeStateStatus
            body = #"{"success":false,"error":{"code":"NOT_FOUND","message":"Not found"}}"#
        }

        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        Self.lock.lock()
        Self._requestedPaths.insert(url.path)
        Self._held.append { [weak self] in
            guard let self, !self.stopped else { return }
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data(body.utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        Self.lock.unlock()
        Self.releaseHeld()
    }

    private var stopped = false
    override func stopLoading() { stopped = true }
}

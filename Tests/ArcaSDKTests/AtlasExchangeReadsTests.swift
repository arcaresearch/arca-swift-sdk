import XCTest
@testable import ArcaSDK

/// An ATLAS trading account's three reads (`stateSource == "atlas_records"`),
/// written by the platform's own route code
/// (sdk/testdata/atlas-exchange-reads/regenerate.sh) and shared with the Go,
/// TypeScript and Kotlin SDKs. Arca leaves out every figure it has no record
/// of; before this, the decode of the state and positions failed.
final class AtlasExchangeReadsTests: XCTestCase {

    private static var fixturesDirectory: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("testdata/atlas-exchange-reads")
    }

    private struct Envelope<T: Decodable>: Decodable { let data: T }

    private static func data<T: Decodable>(_ name: String, as: T.Type) throws -> T {
        let url = fixturesDirectory.appendingPathComponent(name + ".json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("fixtures not present at \(url.path)") }
        return try JSONDecoder().decode(Envelope<T>.self, from: Data(contentsOf: url)).data
    }

    func testTheStateDecodesWithTheFiguresArcaHasNoRecordOfLeftOut() throws {
        let state = try Self.data("state", as: ExchangeState.self)
        XCTAssertEqual(state.stateSource, "atlas_records")
        XCTAssertEqual(state.account.name, "")
        XCTAssertEqual(state.marginSummary.equity, "41.5")
        XCTAssertEqual(state.marginSummary.availableToWithdraw, "30")
        XCTAssertEqual(state.marginSummary.initialMarginUsed, "")
        XCTAssertEqual(state.marginSummary.totalUnrealizedPnl, "")
        XCTAssertEqual(state.positions.first?.market, "gll:4294967297")
        XCTAssertEqual(state.positions.first?.marginUsed, "")
        XCTAssertNil(state.positions.first?.unrealizedPnl)
        XCTAssertNil(state.openOrders.first?.createdAt)
        XCTAssertNil(state.openOrders.first?.avgFillPrice)
    }

    func testAnAccountTheVenueHasNotConfirmedDecodes() throws {
        let state = try Self.data("state-awaiting-account", as: ExchangeState.self)
        XCTAssertEqual(state.account.id.rawValue, "")
        XCTAssertEqual(state.marginSummary.equity, "")
        XCTAssertTrue(state.positions.isEmpty)
    }

    func testOrdersSayWhetherTheyWerePlacedOutsideArca() throws {
        let orders = try Self.data("orders", as: OrderListResponse.self).orders
        XCTAssertEqual(orders.map(\.placedOutsideArca), [false, true])
        XCTAssertEqual(orders.map(\.status), [.open, .pending])
        XCTAssertEqual(orders.map(\.timeInForce), [.gtc, .alo])
        XCTAssertEqual(orders.map(\.orderType), [.limit, .limit])
        XCTAssertEqual(orders.map(\.side), [.buy, .sell])
        XCTAssertEqual(orders.map(\.venueStatus), [nil, "accepted"])
        XCTAssertNotNil(orders[1].venueTimeInForce)
        let state = try Self.data("state", as: ExchangeState.self)
        XCTAssertEqual(state.openOrders.map(\.venueStatus), [nil, "accepted"])
        let positions = try Self.data("positions", as: PositionListResponse.self).positions
        XCTAssertEqual(positions.first?.entryPrice, "59000")
    }

    /// Re-marking moves what moves with the mark (total P&L, notional,
    /// equity) and keeps the venue's figures (margins, buffer, cross USDT,
    /// withdrawable) as served.
    func testRevaluationRemarksTotalsAndKeepsTheVenueFigures() throws {
        let state = try Self.data("state-with-figures", as: ExchangeState.self)
        let got = state.revalued(with: ["gll:4294967297": "61000"])
        XCTAssertEqual(got.positions.first.flatMap { Decimal(string: $0.unrealizedPnl ?? "") }, 40)
        XCTAssertNil(got.positions.first?.returnOnEquity)
        XCTAssertEqual(Decimal(string: got.marginSummary.totalUnrealizedPnl), 40)
        XCTAssertEqual(Decimal(string: got.marginSummary.equity), 80)
        XCTAssertEqual(Decimal(string: got.marginSummary.totalNtlPos), 1220)
        XCTAssertEqual(got.marginSummary.availableToWithdraw, "30")
        XCTAssertEqual(got.marginSummary.initialMarginUsed, "30.54")
        XCTAssertEqual(got.marginSummary.maintenanceMarginRequired, "15")
        XCTAssertEqual(got.marginSummary.maintenanceBuffer, "45")
        XCTAssertEqual(got.marginSummary.crossUsdtQuantity, "40")
        // The cross summary is the whole account (every position cross) and
        // is re-marked the same way.
        XCTAssertEqual(got.crossMarginSummary.flatMap { Decimal(string: $0.equity) }, 80)
        XCTAssertEqual(got.crossMarginSummary?.initialMarginUsed, "30.54")
    }

    /// The cross summary is the cross book: an isolated position's P&L stays out of it.
    func testTheCrossSummaryIsRemarkedFromTheCrossPositionsOnly() throws {
        var url = Self.fixturesDirectory.appendingPathComponent("state-with-figures.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("fixtures not present") }
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var data = try XCTUnwrap(root["data"] as? [String: Any])
        var positions = try XCTUnwrap(data["positions"] as? [[String: Any]])
        var isolated = positions[0]
        isolated["id"] = "pos_2"; isolated["market"] = "gll:4294967298"; isolated["marginMode"] = "isolated"
        isolated["isolatedMargin"] = "50"; isolated["unrealizedPnl"] = "7"
        positions.append(isolated)
        data["positions"] = positions
        let state = try JSONDecoder().decode(ExchangeState.self, from: JSONSerialization.data(withJSONObject: data))
        let got = state.revalued(with: ["gll:4294967297": "61000"])
        XCTAssertEqual(got.crossMarginSummary.flatMap { Decimal(string: $0.equity) }, 80)
        XCTAssertEqual(got.crossMarginSummary.flatMap { Decimal(string: $0.totalUnrealizedPnl) }, 40)
        url = url.deletingLastPathComponent()
    }

    private static let markets: [String: Market] = {
        let json = #"[{"name":"gll:4294967297","symbol":"BTC","exchange":"gll","index":0,"szDecimals":5,"maxLeverage":40,"onlyIsolated":false,"takerFeeRate":"0.00045","marginTiers":[{"notionalCapUsd":5000000,"imrBps":250,"mmrBps":125},{"imrBps":500,"mmrBps":250}]}]"#
        let list = try! JSONDecoder().decode([Market].self, from: Data(json.utf8))
        return Dictionary(uniqueKeysWithValues: list.map { ($0.name, $0) })
    }()

    /// Check 1: at the state's own mark the tiered maintenance reproduces the
    /// served `maintenanceMarginRequired` and the buffer equals the ledger's
    /// (cross USDT + open P&L - maintenance), one computation at the same
    /// marks; the venue's `maintenanceBuffer` is not the reference. The
    /// estimate is Hyperliquid's one-tier formula there and moves with the mark.
    func testTheLiquidationEstimateEqualsTheLedgerBufferAndMovesWithTheMark() throws {
        let state = try Self.data("state-with-figures", as: ExchangeState.self)
        let p = try XCTUnwrap(state.positions.first)
        let size = try XCTUnwrap(Double(p.size)), entry = try XCTUnwrap(Double(p.entryPrice)), pnl = try XCTUnwrap(p.unrealizedPnl.flatMap(Double.init))
        let mark = entry + pnl / size
        let mm = size * mark * 0.0125
        XCTAssertEqual(mm, try XCTUnwrap(Double(state.marginSummary.maintenanceMarginRequired)), accuracy: 1e-9)
        let cash = try XCTUnwrap(Double(state.marginSummary.crossUsdtQuantity ?? ""))
        let buffer = cash + size * (mark - entry) - mm
        let ledger = cash + (try XCTUnwrap(Double(state.marginSummary.totalUnrealizedPnl))) - (try XCTUnwrap(Double(state.marginSummary.maintenanceMarginRequired)))
        XCTAssertEqual(buffer, ledger, accuracy: 1e-9)
        let atReading = state.withLiquidationEstimates(markets: Self.markets)
        XCTAssertEqual(try XCTUnwrap(atReading.positions.first?.liquidationPrice.flatMap(Double.init)), 60000 - 45 / (0.02 * (1 - 0.0125)), accuracy: 1e-6)
        let mids = ["gll:4294967297": "61000"]
        let moved = state.revalued(with: mids).withLiquidationEstimates(markets: Self.markets, mids: mids)
        let b61 = 40 + 0.02 * 2000 - 0.02 * 61000 * 0.0125
        XCTAssertEqual(try XCTUnwrap(moved.positions.first?.liquidationPrice.flatMap(Double.init)), 61000 - b61 / (0.02 * (1 - 0.0125)), accuracy: 1e-6)
        XCTAssertNil(state.positions.first?.liquidationPrice)
    }

    /// Arca serves an ATLAS account's cross summary when every position is
    /// known to be cross. With positions and none (an isolated position, or
    /// one whose mode no reading has given) the served margins count the
    /// cross book only while equity counts the isolated pools: they decode as
    /// unknown. A state with the cross summary, one with no positions, and a
    /// Hyperliquid state keep them.
    func testMarginsAreUnknownOnAnAtlasStateWithPositionsAndNoCrossSummary() throws {
        var url = Self.fixturesDirectory.appendingPathComponent("state-with-figures.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("fixtures not present") }
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var data = try XCTUnwrap(root["data"] as? [String: Any])
        let decode: ([String: Any]) throws -> ExchangeState = { try JSONDecoder().decode(ExchangeState.self, from: JSONSerialization.data(withJSONObject: $0)) }
        XCTAssertNotNil(data["crossMarginSummary"])
        XCTAssertEqual(try decode(data).marginSummary.initialMarginUsed, "30.54")
        data.removeValue(forKey: "crossMarginSummary")
        XCTAssertEqual(try decode(data).marginSummary.initialMarginUsed, "", "a position whose mode no reading has given")
        var flat = data
        flat["positions"] = [[String: Any]]()
        XCTAssertEqual(try decode(flat).marginSummary.initialMarginUsed, "30.54")
        var positions = try XCTUnwrap(data["positions"] as? [[String: Any]])
        positions[0]["marginMode"] = "isolated"
        data["positions"] = positions
        let isolated = try decode(data)
        XCTAssertEqual(isolated.marginSummary.initialMarginUsed, "")
        XCTAssertEqual(isolated.marginSummary.maintenanceMarginRequired, "")
        XCTAssertEqual(isolated.marginSummary.equity, "60")
        XCTAssertEqual(isolated.marginSummary.maintenanceBuffer, "45")
        data.removeValue(forKey: "stateSource")
        XCTAssertEqual(try decode(data).marginSummary.initialMarginUsed, "30.54")
        _ = root; url = url.deletingLastPathComponent(); root = [:]
    }

    func testTheEstimateIsAbsentWithoutItsInputsAndOnHyperliquid() throws {
        let bare = try Self.data("state", as: ExchangeState.self)
        XCTAssertNil(bare.withLiquidationEstimates(markets: Self.markets, mids: ["gll:4294967297": "61000"]).positions.first?.liquidationPrice)
        let state = try Self.data("state-with-figures", as: ExchangeState.self)
        XCTAssertNil(state.withLiquidationEstimates(markets: [:]).positions.first?.liquidationPrice)
    }

    /// An order from another venue is unchanged: `placedOutsideArca` is nil.
    func testOtherVenuesOrdersCarryNoPlacedOutsideArca() throws {
        let json = #"{"id":"o","market":"hl:0:BTC","side":"buy","orderType":"LIMIT","size":"1","filledSize":"0","status":"OPEN","reduceOnly":false,"timeInForce":"GTC","leverage":1}"#
        XCTAssertNil(try JSONDecoder().decode(SimOrder.self, from: Data(json.utf8)).placedOutsideArca)
    }
}

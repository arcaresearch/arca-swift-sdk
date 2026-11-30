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

    /// Re-marking keeps the served summary: its margin figures are unknown,
    /// and recomputing would show all equity as withdrawable.
    func testRevaluationKeepsTheServedSummary() throws {
        let state = try Self.data("state", as: ExchangeState.self)
        let got = state.revalued(with: ["gll:4294967297": "61000"])
        XCTAssertEqual(got.marginSummary.availableToWithdraw, "30")
        XCTAssertEqual(got.marginSummary.equity, "41.5")
        XCTAssertEqual(got.positions.first.flatMap { Decimal(string: $0.unrealizedPnl ?? "") }, 40)
        XCTAssertNil(got.positions.first?.returnOnEquity)
    }

    /// An order from another venue is unchanged: `placedOutsideArca` is nil.
    func testOtherVenuesOrdersCarryNoPlacedOutsideArca() throws {
        let json = #"{"id":"o","market":"hl:0:BTC","side":"buy","orderType":"LIMIT","size":"1","filledSize":"0","status":"OPEN","reduceOnly":false,"timeInForce":"GTC","leverage":1}"#
        XCTAssertNil(try JSONDecoder().decode(SimOrder.self, from: Data(json.utf8)).placedOutsideArca)
    }
}

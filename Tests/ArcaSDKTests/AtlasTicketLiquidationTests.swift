import XCTest
@testable import ArcaSDK

/// The ticket's liquidation estimate for a drafted order. The same client
/// code (the max-size derivation, then `orderBreakdown` with its maintenance
/// rate) runs on a Hyperliquid state and on the ATLAS fixture: a Hyperliquid
/// account keeps its estimate; an ATLAS account, whose venue rate Arca does
/// not serve yet, gets none rather than one from an invented 3% rate.
final class AtlasTicketLiquidationTests: XCTestCase {

    private static func state(_ name: String) throws -> ExchangeState {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        url.appendPathComponent("testdata/atlas-exchange-reads/\(name).json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("fixtures not present at \(url.path)") }
        struct Envelope: Decodable { let data: ExchangeState }
        return try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: url)).data
    }

    private static let hyperliquid: ExchangeState = try! JSONDecoder().decode(ExchangeState.self, from: Data(#"""
    {"account":{"id":"0xb1","realmId":"rlm_test","name":"main","createdAt":"","updatedAt":""},
     "marginSummary":{"equity":"41.5","initialMarginUsed":"11.8","maintenanceMarginRequired":"5.9","availableToWithdraw":"30","totalNtlPos":"1180","totalUnrealizedPnl":"1.5","totalRawUsd":"40"},
     "positions":[{"id":"pos_1","market":"hl:0:BTC","side":"long","size":"0.02","entryPrice":"59000","leverage":10,"marginUsed":"11.8","marginMode":"cross"}],
     "openOrders":[],"pendingIntents":[]}
    """#.utf8))

    /// What a ticket does: size from the derivation, then the breakdown with
    /// the derivation's maintenance rate and the account's equity.
    private func ticketLiquidation(_ state: ExchangeState) -> String? {
        let market = state.positions[0].market
        guard let data = deriveActiveAssetData(from: state, market: market, markPx: 61000, leverage: 10, side: .buy) else { return "no data" }
        let breakdown = Arca.orderBreakdown(options: OrderBreakdownOptions(
            amount: "0.001", amountType: .tokens, leverage: 10, feeRate: "0.00045", price: "61000", side: .buy,
            maintenanceMarginRate: data.maintenanceMarginRate,
            accountContext: OrderBreakdownAccountContext(equity: state.marginSummary.equity, otherMaintenanceMargin: "0")))
        return breakdown.estimatedLiquidationPrice
    }

    func testAHyperliquidTicketKeepsItsEstimateAndAnAtlasTicketShowsNone() throws {
        XCTAssertNotNil(ticketLiquidation(Self.hyperliquid))
        XCTAssertNil(ticketLiquidation(try Self.state("state")))
    }

    /// A maintenance rate that does not parse, with no tier table, is an
    /// unknown rule: no estimate, where there used to be one from zero.
    func testAnUnreadableMaintenanceRateGivesNoEstimate() {
        let breakdown = Arca.orderBreakdown(options: OrderBreakdownOptions(
            amount: "0.001", amountType: .tokens, leverage: 10, feeRate: "0.00045", price: "61000", side: .buy,
            maintenanceMarginRate: "", accountContext: OrderBreakdownAccountContext(equity: "41.5", otherMaintenanceMargin: "0")))
        XCTAssertNil(breakdown.estimatedLiquidationPrice)
    }
}

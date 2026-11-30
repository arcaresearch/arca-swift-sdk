import XCTest
@testable import ArcaSDK

/// An ATLAS market's metadata carries the venue's own order and margin rules
/// (platform-go's TestEnrichMetaWithDisplayInfo_KeepsAVenuesOwnMinimumNotional
/// is the source of this document); a Hyperliquid market carries none. The
/// decoded tiers feed the estimate as they are.
final class AtlasMarketMetaTests: XCTestCase {
    func testTheAtlasMarketCarriesTheVenuesRulesAndTheTiersFeedTheEstimate() throws {
        let meta = try JSONDecoder().decode(SimMetaResponse.self, from: Data(#"{"universe":[{"name":"hl:0:BTC","symbol":"BTC","exchange":"hl","index":0,"szDecimals":5,"maxLeverage":40,"onlyIsolated":false,"minOrderNotionalUsd":10},{"name":"gll:4294967297","symbol":"BTC","exchange":"gll","index":0,"szDecimals":5,"maxLeverage":40,"onlyIsolated":false,"minOrderNotionalUsd":25,"tickSize":"1","minOrderSize":"0.00001","takerFeeRate":"0.00045","marginTiers":[{"notionalCapUsd":5000000,"imrBps":250,"mmrBps":125}]}]}"#.utf8))
        let hl = meta.universe[0], atlas = meta.universe[1]
        XCTAssertNil(hl.tickSize); XCTAssertNil(hl.minOrderSize); XCTAssertNil(hl.marginTiers); XCTAssertNil(hl.takerFeeRate)
        XCTAssertEqual(atlas.tickSize, "1")
        XCTAssertEqual(atlas.minOrderSize, "0.00001")
        XCTAssertEqual(atlas.takerFeeRate, "0.00045")
        XCTAssertEqual(atlas.minOrderNotionalUsd, 25)
        XCTAssertEqual(atlas.marginTiers, [MaintenanceMarginTier(notionalCapUsd: 5_000_000, imrBps: 250, mmrBps: 125)])
        let price = try XCTUnwrap(estimateLiquidationPrice(LiquidationEstimateInput(
            side: .long, marginMode: "cross", size: "0.02", mark: "60000", marginTiers: atlas.marginTiers ?? [], crossBuffer: "300")))
        XCTAssertEqual(price, 44810.1266, accuracy: 0.001)
    }
}

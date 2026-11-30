import XCTest
@testable import ArcaSDK

/// The minimum order size respects a market's own minimum quantity (an ATLAS
/// market's `minOrderSize`, one lot), for every order; a market without one
/// (Hyperliquid) is unchanged.
final class AtlasMinOrderSizeTests: XCTestCase {
    private func market(_ json: String) throws -> Market { try JSONDecoder().decode(Market.self, from: Data(json.utf8)) }

    func testTheVenuesMinimumQuantityIsTheFloor() throws {
        let arca = try Arca(token: "e30.eyJyZWFsbUlkIjoicmxtX3Rlc3QifQ.sig", baseURL: URL(string: "http://localhost:1")!)
        let atlas = try market(#"{"name":"gll:4294967297","symbol":"BTC","exchange":"gll","index":0,"szDecimals":4,"maxLeverage":40,"onlyIsolated":false,"minOrderNotionalUsd":10,"minOrderSize":"0.0005"}"#)
        let hl = try market(#"{"name":"hl:0:BTC","symbol":"BTC","exchange":"hl","index":0,"szDecimals":4,"maxLeverage":40,"onlyIsolated":false,"minOrderNotionalUsd":10}"#)
        XCTAssertEqual(arca.getMinOrderSize(market: atlas, price: 60000).minSize, "0.0005")
        XCTAssertEqual(arca.getMinOrderSize(market: atlas, price: 60000, reduceOnly: true).minSize, "0.0005")
        XCTAssertEqual(arca.getMinOrderSize(market: hl, price: 60000).minSize, "0.0002")
        XCTAssertEqual(arca.getMinOrderSize(market: hl, price: 60000, reduceOnly: true).minSize, "0.0001")
    }
}

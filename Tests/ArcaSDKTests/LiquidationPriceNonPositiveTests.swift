import XCTest
@testable import ArcaSDK

/// The paper run's check 2: the venue reported a liquidation price of
/// -231883.27 for a cross position next to an open isolated one, and the state
/// carried it. A zero or negative liquidation price is no price: it decodes as
/// nil, so every read and the watch drop it, on any venue; a positive one is kept.
final class LiquidationPriceNonPositiveTests: XCTestCase {

    private func position(_ liquidationPrice: String) throws -> SimPosition {
        let json = #"{"id":"pos_1","market":"gll:4294967297","side":"long","size":"0.015","entryPrice":"60000","leverage":10,"marginMode":"cross","liquidationPrice":"\#(liquidationPrice)"}"#
        return try JSONDecoder().decode(SimPosition.self, from: Data(json.utf8))
    }

    func testANonPositiveLiquidationPriceDecodesAsAbsent() throws {
        for raw in ["-231883.27", "0", "-0", "not a price"] {
            XCTAssertNil(try position(raw).liquidationPrice, raw)
        }
        XCTAssertEqual(try position("21214.3169637942").liquidationPrice, "21214.3169637942")
    }

    func testAnAtlasStateWithANegativeVenuePriceShowsNone() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        url.appendPathComponent("testdata/atlas-exchange-reads/state-with-figures.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("fixtures not present") }
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var data = try XCTUnwrap(root["data"] as? [String: Any])
        var positions = try XCTUnwrap(data["positions"] as? [[String: Any]])
        positions[0]["liquidationPrice"] = "-231883.27"
        data["positions"] = positions
        root["data"] = data
        struct Envelope: Decodable { let data: ExchangeState }
        let state = try JSONDecoder().decode(Envelope.self, from: JSONSerialization.data(withJSONObject: root)).data
        XCTAssertNil(state.positions.first?.liquidationPrice)
    }
}

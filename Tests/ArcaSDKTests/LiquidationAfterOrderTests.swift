import XCTest
@testable import ArcaSDK

/// The pre-trade estimate for an ATLAS ticket: the account projected after the
/// drafted order, then ATLAS's rule, on the route code's fixture, against the
/// shared vectors (sdk/testdata/liquidation-after-order/vectors.json).
final class LiquidationAfterOrderTests: XCTestCase {
    private struct Vectors: Decodable {
        struct Case: Decodable {
            let name: String
            let order: LiquidationOrderDraft
            let expected: Double?
            let withoutCrossUsdt: Bool?
            let hyperliquid: Bool?
        }
        let markets: [String: Market]
        let cases: [Case]
    }

    func testEstimateLiquidationPriceAfterOrderMatchesTheVectors() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let vectorsURL = root.appendingPathComponent("testdata/liquidation-after-order/vectors.json")
        let stateURL = root.appendingPathComponent("testdata/atlas-exchange-reads/state-with-figures.json")
        guard FileManager.default.fileExists(atPath: vectorsURL.path), FileManager.default.fileExists(atPath: stateURL.path) else {
            throw XCTSkip("fixtures not present")
        }
        let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: vectorsURL))
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any])
        let data = try XCTUnwrap(raw["data"] as? [String: Any])
        func decode(_ object: [String: Any]) throws -> ExchangeState {
            try JSONDecoder().decode(ExchangeState.self, from: JSONSerialization.data(withJSONObject: object))
        }
        for c in vectors.cases {
            var object = data
            if c.withoutCrossUsdt == true {
                var summary = try XCTUnwrap(object["marginSummary"] as? [String: Any])
                summary.removeValue(forKey: "crossUsdtQuantity")
                object["marginSummary"] = summary
            }
            if c.hyperliquid == true { object.removeValue(forKey: "stateSource") }
            let got = try decode(object).estimateLiquidationPriceAfterOrder(markets: vectors.markets, order: c.order)
            if let expected = c.expected {
                XCTAssertEqual(try XCTUnwrap(got.flatMap(Double.init), c.name), expected, accuracy: 1e-6, c.name)
            } else {
                XCTAssertNil(got, c.name)
            }
        }
    }
}

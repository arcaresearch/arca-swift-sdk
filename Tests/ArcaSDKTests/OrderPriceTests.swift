import XCTest
@testable import ArcaSDK

/// One call rounds an order's price for both venues. Shared vectors with the
/// Go, TypeScript and Kotlin SDKs (sdk/testdata/order-price/reference.py).
final class OrderPriceTests: XCTestCase {
    private struct Case: Decodable {
        struct M: Decodable { let szDecimals: Int; let tickSize: String? }
        let name: String; let market: M; let price: String; let expected: String?
    }
    private struct File: Decodable { let cases: [Case] }

    func testMatchesTheSharedVectors() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        url.appendPathComponent("testdata/order-price/vectors.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("vectors not present") }
        for c in try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).cases {
            XCTAssertEqual(normalizedOrderPrice(szDecimals: c.market.szDecimals, tickSize: c.market.tickSize, price: c.price), c.expected, c.name)
        }
        let atlas = try JSONDecoder().decode(Market.self, from: Data(#"{"name":"gll:1","symbol":"BTC","exchange":"gll","index":0,"szDecimals":5,"maxLeverage":40,"onlyIsolated":false,"tickSize":"1"}"#.utf8))
        XCTAssertEqual(normalizedOrderPrice(market: atlas, price: "60000.6"), "60001")
    }
}

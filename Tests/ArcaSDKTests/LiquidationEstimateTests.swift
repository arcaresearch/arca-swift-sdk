import XCTest
@testable import ArcaSDK

/// Shared with the Go, TypeScript and Kotlin SDKs; expected values from an
/// independent reference (sdk/testdata/liquidation-estimate/reference.py).
final class LiquidationEstimateTests: XCTestCase {
    private struct Case: Decodable {
        let name: String
        let side: PositionSide
        let marginMode: String
        let size: String
        let mark: String
        let marginTiers: [MaintenanceMarginTier]
        let crossBuffer: String?
        let entryPrice: String?
        let isolatedMargin: String?
        let feeReserveRate: String?
        let expected: String?
    }
    private struct File: Decodable { let tolerance: Double; let cases: [Case] }

    func testMatchesTheSharedVectors() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        url.appendPathComponent("testdata/liquidation-estimate/vectors.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("vectors not present at \(url.path)") }
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(file.cases.count, 10)
        for c in file.cases {
            let got = estimateLiquidationPrice(LiquidationEstimateInput(
                side: c.side, marginMode: c.marginMode, size: c.size, mark: c.mark, marginTiers: c.marginTiers,
                crossBuffer: c.crossBuffer, entryPrice: c.entryPrice, isolatedMargin: c.isolatedMargin, feeReserveRate: c.feeReserveRate))
            guard let expected = c.expected.flatMap(Double.init) else { XCTAssertNil(got, c.name); continue }
            let value = try XCTUnwrap(got, c.name)
            XCTAssertLessThanOrEqual(abs(value - expected), file.tolerance * max(1, abs(expected)), c.name)
        }
    }
}

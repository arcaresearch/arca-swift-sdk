import XCTest
@testable import ArcaSDK

/// Written by the independent review of commit e8a2f6810 (2026-11-29,
/// documents/plans/atlas-mainnet/review/orders-sdk-monitoring.md). It fails on
/// the code as reviewed.
///
/// Review finding: `WalletUSDTotals` uses the synthesized decoder, so every
/// member is required. Every other Zero-side type in WalletAtlas.swift
/// decodes with a default when a member is absent, and the file promises it.
/// A `usdTotals` object missing one member (an older or newer server, or a
/// member made `omitempty`) makes the whole wallet snapshot fail to decode,
/// not just the new member. The Go, Kotlin and TypeScript SDKs tolerate it.
final class WalletUSDTotalsReviewTests: XCTestCase {

    private static var fixture: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("testdata/wallet-atlas/00-without-atlas.json")
    }

    func testAPartialUSDTotalsDoesNotBreakTheWholeSnapshot() throws {
        // Fails on purpose until the finding is fixed; kept out of CI.
        guard ProcessInfo.processInfo.environment["ATLAS_REVIEW_PROOFS"] == "1" else {
            throw XCTSkip("review proof of an open finding; run with ATLAS_REVIEW_PROOFS=1")
        }
        guard FileManager.default.fileExists(atPath: Self.fixture.path) else { throw XCTSkip("fixtures not present") }
        var wire = try JSONSerialization.jsonObject(with: Data(contentsOf: Self.fixture)) as! [String: Any]
        // Every member but staleAt.
        wire["usdTotals"] = ["currency": "USD", "cashMicro": "1", "movingMicro": "0", "tradingMicro": "0", "totalMicro": "1", "complete": true, "current": true]
        let data = try JSONSerialization.data(withJSONObject: wire)
        XCTAssertNoThrow(try JSONDecoder().decode(WalletSnapshot.self, from: data),
                         "a usdTotals without staleAt made the whole wallet snapshot undecodable")
    }
}

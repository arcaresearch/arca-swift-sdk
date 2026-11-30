import XCTest
@testable import ArcaSDK

/// The money frame of a wallet with ATLAS accounts. The same `compose` runs on
/// the wallet without ATLAS and with it (sdk/testdata/wallet-atlas, written by
/// the server's snapshot code): with `usdTotals` served, every ATLAS account
/// the total counts is a row by its arcaId, and Cash and the rows add up to
/// the total.
final class AtlasWalletMoneyTests: XCTestCase {

    private static func fixture(_ name: String) throws -> WalletSnapshot {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        url.appendPathComponent("testdata/wallet-atlas/\(name).json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("fixtures not present at \(url.path)") }
        return try JSONDecoder().decode(WalletSnapshot.self, from: Data(contentsOf: url))
    }

    private static func sum(_ figures: [MoneyFigure]) -> Int64 {
        figures.reduce(0) { $0 + (Int64($1.settledMicro ?? "") ?? 0) }
    }

    func testAWalletWithoutAtlasComposesAsBefore() throws {
        let money = WalletMoney.compose(try Self.fixture("00-without-atlas"))
        XCTAssertEqual(money.accountOrder, ["trading"])
        XCTAssertEqual(money.total.settledMicro, "2630000")
        XCTAssertEqual(money.total.source, "totals")
        XCTAssertEqual(money.cash.settledMicro, "2630000")
    }

    func testAtlasAccountsAreRowsAndAddUpToTheTotal() throws {
        let money = WalletMoney.compose(try Self.fixture("01-atlas-current"))
        XCTAssertEqual(money.accountOrder, ["trading", "obj_open"])
        let open = try XCTUnwrap(money.account("obj_open"))
        XCTAssertEqual(open.settledMicro, "41500000")
        XCTAssertEqual(open.availableMicro, "30000000")
        XCTAssertEqual(open.asOf, "2026-11-29T20:15:03.123000Z")
        XCTAssertTrue(open.current)
        XCTAssertEqual(open.source, "atlas_reading")
        XCTAssertNil(money.account("obj_new"), "not open at the venue: not counted in usdTotals")
        XCTAssertNil(money.account("obj_aside"), "set aside: not counted in usdTotals")

        XCTAssertEqual(money.total.settledMicro, "169130000")
        XCTAssertEqual(money.total.source, "usd_totals")
        XCTAssertEqual(money.cash.settledMicro, "127630000")
        XCTAssertEqual(money.cash.availableMicro, "2630000", "what can be paid out stays the HyperEVM side's")
        XCTAssertEqual(Self.sum([money.cash] + money.accountOrder.compactMap { money.account($0) }), 169_130_000)
        XCTAssertTrue(money.complete)
        XCTAssertTrue(money.current)
    }

    /// A verified ATLAS wallet the venue has not funded (2026-11-30, an
    /// owner's Cash and total blank on Gobi Live): it decodes, its Cash is
    /// exactly 0, and Cash and the total stay the HyperEVM side's, known.
    func testANotFundedAtlasWalletKeepsCashAndTheTotalKnown() throws {
        let money = WalletMoney.compose(try Self.fixture("04-atlas-not-funded"))
        XCTAssertEqual(money.cash.settledMicro, "2630000")
        XCTAssertEqual(money.total.settledMicro, "2630000")
        XCTAssertEqual(money.accountOrder, ["trading"])
        XCTAssertTrue(money.complete)
    }

    func testAStaleReadingMakesTheFrameNotCurrent() throws {
        let money = WalletMoney.compose(try Self.fixture("02-atlas-stale"))
        XCTAssertEqual(money.total.settledMicro, "169130000")
        XCTAssertFalse(money.total.current)
        XCTAssertFalse(money.current)
    }

    /// A total the server could not prove is served empty: the frame shows it
    /// as unknown, never as the USDC side alone.
    func testAnUnprovenTotalIsUnknown() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        url.appendPathComponent("testdata/wallet-atlas/01-atlas-current.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("fixtures not present") }
        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        wire["usdTotals"] = ["currency": "USD", "cashMicro": "127630000", "movingMicro": "0", "tradingMicro": "41500000",
                             "totalMicro": "", "complete": false, "current": false, "staleAt": "2026-11-29T20:16:03.123000Z"]
        let money = WalletMoney.compose(try JSONDecoder().decode(WalletSnapshot.self, from: JSONSerialization.data(withJSONObject: wire)))
        XCTAssertNil(money.total.settledMicro)
        XCTAssertFalse(money.complete)
    }
}

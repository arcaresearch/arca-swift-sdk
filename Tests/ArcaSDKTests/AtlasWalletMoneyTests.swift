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

    /// 2026-11-30, Gobi Live: an unfunded ATLAS wallet made `usdTotals`
    /// appear, the server could not prove the source wallet's part and served
    /// the total empty, and the owner's known Cash and total showed as
    /// unavailable. Read from that server's frame (two Hyperliquid accounts,
    /// an unproven source), the total is the custody total, not current; Cash
    /// stays known. From a server with the fix, the same wallet's total is
    /// served and current.
    func testAnUnprovenSourceDoesNotBlankTheTotal() throws {
        let before = WalletMoney.compose(try Self.fixture("06-atlas-unproven-source-before-fix"))
        XCTAssertEqual(before.total.settledMicro, "400240000")
        XCTAssertFalse(before.total.current)
        XCTAssertEqual(before.total.source, "usd_custody")
        XCTAssertEqual(before.cash.settledMicro, "2630000")
        XCTAssertEqual(before.accountOrder, ["trading", "trading2"])
        let fixed = WalletMoney.compose(try Self.fixture("05-atlas-unproven-source"))
        XCTAssertEqual(fixed.total.settledMicro, "400240000")
        XCTAssertEqual(fixed.total.source, "usd_totals")
        // A source balance that is known but could not be placed (a deposit
        // in flight) keeps the total unknown, never the smaller custody total.
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        url.appendPathComponent("testdata/wallet-atlas/06-atlas-unproven-source-before-fix.json")
        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var accounting = try XCTUnwrap(wire["accounting"] as? [String: Any])
        accounting["sourceMicro"] = "1000000000"
        wire["accounting"] = accounting
        let gap = WalletMoney.compose(try JSONDecoder().decode(WalletSnapshot.self, from: JSONSerialization.data(withJSONObject: wire)))
        XCTAssertNil(gap.total.settledMicro)
        XCTAssertEqual(gap.cash.settledMicro, "2630000")
    }

    /// Review finding 5 (2026-11-30): combined Cash took its figure from
    /// `usdTotals` but its freshness and time from the HyperEVM Cash alone, so
    /// a stale ATLAS part showed as current. Combined Cash is current only
    /// while every part is, and as of its oldest part.
    func testCombinedCashIsNotCurrentWhenTheAtlasPartIsStale() throws {
        let stale = WalletMoney.compose(try Self.fixture("02-atlas-stale"))
        XCTAssertFalse(stale.cash.current)
        XCTAssertEqual(stale.cash.asOf, "2026-11-29T20:15:03.123000Z")
        let current = WalletMoney.compose(try Self.fixture("01-atlas-current"))
        XCTAssertTrue(current.cash.current)
        XCTAssertEqual(current.cash.asOf, "2026-11-29T20:15:03.123000Z")
        let without = WalletMoney.compose(try Self.fixture("00-without-atlas"))
        XCTAssertEqual(without.cash.asOf, "2026-11-29T20:15:04.000000Z")
    }

    func testAStaleReadingMakesTheFrameNotCurrent() throws {
        let money = WalletMoney.compose(try Self.fixture("02-atlas-stale"))
        XCTAssertEqual(money.total.settledMicro, "169130000")
        XCTAssertFalse(money.total.current)
        XCTAssertFalse(money.current)
    }

    /// A total the SDK cannot vouch for at all shows as unknown, never as the
    /// USDC side alone.
    func testAnUnprovenTotalIsUnknown() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        url.appendPathComponent("testdata/wallet-atlas/01-atlas-current.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("fixtures not present") }
        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        // Components that did not add up on the server are served empty:
        // nothing to vouch for, so the total and Cash stay unknown.
        wire["usdTotals"] = ["currency": "USD", "cashMicro": "", "movingMicro": "", "tradingMicro": "",
                             "totalMicro": "", "complete": false, "current": false, "staleAt": "2026-11-29T20:16:03.123000Z"]
        let money = WalletMoney.compose(try JSONDecoder().decode(WalletSnapshot.self, from: JSONSerialization.data(withJSONObject: wire)))
        XCTAssertNil(money.total.settledMicro)
        XCTAssertNil(money.cash.settledMicro)
        XCTAssertFalse(money.complete)
    }
}

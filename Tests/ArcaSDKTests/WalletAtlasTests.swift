import XCTest
@testable import ArcaSDK

/// The wallet snapshot's Zero side (documents/contracts/atlas-user-owned-accounts.md).
/// The fixtures are composed by the server's own WalletSnapshot
/// (sdk/testdata/wallet-atlas/regenerate.sh) and shared with the Go,
/// TypeScript and Kotlin SDKs.
final class WalletAtlasTests: XCTestCase {

    /// sdk/testdata/wallet-atlas, reached from this file inside the monorepo;
    /// skipped when the SDK is built standalone.
    private static var fixturesDirectory: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("testdata/wallet-atlas")
    }

    private static func data(_ name: String) throws -> Data {
        let url = fixturesDirectory.appendingPathComponent(name + ".json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("fixtures not present at \(url.path)") }
        return try Data(contentsOf: url)
    }

    private static func fixture(_ name: String) throws -> WalletSnapshot {
        try JSONDecoder().decode(WalletSnapshot.self, from: data(name))
    }

    private static func encodedObject(_ snapshot: WalletSnapshot) throws -> NSDictionary {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot))
        return try XCTUnwrap(object as? NSDictionary)
    }

    private static func date(_ raw: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return try XCTUnwrap(formatter.date(from: raw), raw)
    }

    func testSnapshotRetainsCombinedUSDTotals() throws {
        let base = try Self.fixture("00-without-atlas")
        var wire = try JSONSerialization.jsonObject(with: Self.data("00-without-atlas")) as! [String: Any]
        wire["cashBalances"] = [["side": "zero", "arcaId": "obj_cash", "arcaPath": "/cash"]]
        wire["usdTotals"] = try JSONSerialization.jsonObject(with: Data(#"{"currency":"USD","cashMicro":"225000000","movingMicro":"5000000","tradingMicro":"41500000","totalMicro":"271500000","complete":true,"current":false,"staleAt":"2026-11-29T20:16:03.123000Z"}"#.utf8))
        let got = try JSONDecoder().decode(WalletSnapshot.self, from: JSONSerialization.data(withJSONObject: wire))
        XCTAssertEqual(got.cashBalances?.first?.arcaId, "obj_cash")
        XCTAssertEqual(got.cashBalances?.first?.arcaPath, "/cash")
        XCTAssertEqual(got.usdTotals?.totalMicro, "271500000")
        XCTAssertEqual(got.usdTotals?.current, false)
        XCTAssertNil(got.usdTotals?.sourceMicro)
        XCTAssertEqual(got.totals, base.totals)
        XCTAssertNil(base.usdTotals)

        wire["usdTotals"] = try JSONSerialization.jsonObject(with: Data(#"{"currency":"USD","sourceMicro":"7000000","cashMicro":"225000000","movingMicro":"5000000","tradingMicro":"41500000","totalMicro":"278500000","complete":true,"current":false,"staleAt":"2026-11-29T20:16:03.123000Z"}"#.utf8))
        let whole = try JSONDecoder().decode(WalletSnapshot.self, from: JSONSerialization.data(withJSONObject: wire))
        XCTAssertEqual(whole.usdTotals?.sourceMicro, "7000000")
        XCTAssertEqual(whole.usdTotals?.totalMicro, "278500000")
        XCTAssertEqual(whole.usdTotals?.cashMicro, got.usdTotals?.cashMicro)
        XCTAssertEqual(whole.cash, got.cash)
        XCTAssertEqual(whole.totals, got.totals)
        let roundTrip = try JSONDecoder().decode(WalletSnapshot.self, from: JSONEncoder().encode(whole))
        XCTAssertEqual(roundTrip.usdTotals?.sourceMicro, "7000000")
    }

    func testSnapshotWithoutTheZeroSideDecodesAsBefore() throws {
        let without = try Self.fixture("00-without-atlas")
        XCTAssertNil(without.cashBalances)
        XCTAssertNil(without.atlas)
        let encoded = try Self.encodedObject(without)
        XCTAssertNil(encoded["cashBalances"])
        XCTAssertNil(encoded["atlas"])
    }

    func testTheZeroSideLeavesTheRestOfTheSnapshotUnchanged() throws {
        let with = try Self.encodedObject(Self.fixture("01-atlas-current")).mutableCopy() as! NSMutableDictionary
        XCTAssertNotNil(with["cashBalances"])
        XCTAssertNotNil(with["atlas"])
        XCTAssertNotNil(with["usdTotals"])
        // The routes between the two Cash accounts come with the Zero side.
        XCTAssertEqual((with["cashRoutes"] as? [Any])?.count, 2)
        with.removeObjects(forKeys: ["cashBalances", "atlas", "usdTotals", "cashRoutes"])
        XCTAssertEqual(with, try Self.encodedObject(Self.fixture("00-without-atlas")))
    }

    func testBothCashBalancesWithTheirCurrenciesNeverAdded() throws {
        let snapshot = try Self.fixture("01-atlas-current")
        let balances = try XCTUnwrap(snapshot.cashBalances)
        XCTAssertEqual(balances.count, 2)
        let usdc = balances[0], usdt = balances[1]
        XCTAssertEqual(usdc.typedSide, .hyperevm)
        XCTAssertEqual(usdc.currency, "USDC")
        XCTAssertEqual(usdc.amountMicro, snapshot.cash.balances.confirmedMicro)
        XCTAssertNil(usdc.asOf)
        XCTAssertNil(usdc.staleAt)
        XCTAssertEqual(usdt.typedSide, .zero)
        XCTAssertEqual(usdt.currency, "USDT")
        XCTAssertEqual(usdt.venue, "gll")
        XCTAssertEqual(usdt.address, "0xaa")
        XCTAssertEqual(usdt.state, "active")
        XCTAssertEqual(usdt.amountMicro, "125000000")
        XCTAssertEqual(usdt.availableMicro, "125000000")
        XCTAssertEqual(usdt.asOf, "2026-11-29T20:15:03.123000Z")
        XCTAssertEqual(usdt.readAt, "2026-11-29T20:15:04.123000Z")
        // The amount is the ledger's balance of the Cash object. It does not
        // age: staleAt is one fixed instant far ahead, on every figure.
        XCTAssertEqual(usdt.arcaId, "obj_atlas_cash")
        XCTAssertEqual(usdt.staleAt, "2099-12-31T23:59:59.999999Z")
        XCTAssertEqual(snapshot.usdTotals?.staleAt, usdt.staleAt)
        XCTAssertTrue(usdt.current)
        // `totals` stays the USDC side alone; the money frame shows Cash as
        // one, both balances at par, from `usdTotals`.
        XCTAssertEqual(snapshot.totals.cashMicro, usdc.amountMicro)
        XCTAssertEqual(snapshot.usdTotals?.cashMicro, "127630000")
        let with = WalletMoney.compose(snapshot), without = WalletMoney.compose(try Self.fixture("00-without-atlas"))
        XCTAssertEqual(with.cash.settledMicro, "127630000")
        XCTAssertEqual(with.cash.availableMicro, without.cash.availableMicro)
    }

    func testTheAtlasBlockWithItsTimesAndAccounts() throws {
        let atlas = try XCTUnwrap(Self.fixture("01-atlas-current").atlas)
        XCTAssertEqual(atlas.venue, "gll")
        XCTAssertEqual(atlas.currency, "USDT")
        XCTAssertEqual(atlas.readAt, "2026-11-29T20:15:04.123000Z")
        XCTAssertEqual(atlas.staleAt, "2099-12-31T23:59:59.999999Z")
        XCTAssertEqual(atlas.wallet.address, "0xaa")
        XCTAssertEqual(atlas.wallet.state, "active")
        XCTAssertTrue(atlas.wallet.termsCurrent)
        XCTAssertEqual(atlas.wallet.cashKeys, "owner_only")
        XCTAssertEqual(atlas.wallet.blockedBy, [])
        XCTAssertEqual(atlas.accounts.map(\.arcaId), ["obj_open", "obj_new", "obj_aside"])
        XCTAssertEqual(atlas.accounts.map(\.state), ["open", "awaiting_account", "set_aside"])
        XCTAssertEqual(atlas.accounts.map(\.accountAddress), ["0xb1", "", "0xb3"])
        XCTAssertEqual(atlas.accounts.map(\.agentAddress), ["0xc1", "", ""])
        let open = try XCTUnwrap(atlas.account(arcaId: "obj_open"))
        XCTAssertEqual(open.labels["name"], "ATLAS 1")
        XCTAssertEqual(open.balances?.equityMicro, "41500000")
        XCTAssertEqual(open.asOf, "2026-11-29T20:15:03.123000Z")
        XCTAssertNil(atlas.accounts[1].balances)
        XCTAssertEqual(atlas.accounts[1].labels, [:])
        XCTAssertEqual(atlas.slots, WalletAtlasSlots(limit: 10, inUse: 2, setAside: 1))
        XCTAssertEqual(atlas.totals.cashMicro, "125000000")
        XCTAssertEqual(atlas.totals.tradingMicro, "41500000")
        XCTAssertEqual(atlas.totals.totalMicro, "166500000")
        XCTAssertTrue(atlas.totals.complete)
        XCTAssertTrue(atlas.totals.current)
    }

    /// isCurrent holds a figure to staleAt on the device's clock. A served
    /// balance is the ledger's and does not age, so staleAt is one fixed
    /// instant far ahead: three days after the venue last answered the
    /// figure is still current.
    func testIsCurrentComparesTheDevicesClockWithStaleAt() throws {
        let snapshot = try Self.fixture("01-atlas-current")
        let usdt = try XCTUnwrap(snapshot.cashBalances?[1]), atlas = try XCTUnwrap(snapshot.atlas)
        let staleAt = try Self.date(usdt.staleAt ?? "")
        let daysLater = try Self.date(atlas.readAt).addingTimeInterval(3 * 86_400)
        XCTAssertTrue(usdt.isCurrent(at: daysLater))
        XCTAssertTrue(atlas.isCurrent(at: daysLater))
        XCTAssertTrue(atlas.isCurrent(atlas.accounts[0], at: daysLater))
        let before = staleAt.addingTimeInterval(-1)
        XCTAssertTrue(usdt.isCurrent(at: before))
        XCTAssertTrue(atlas.isCurrent(at: before))
        XCTAssertTrue(atlas.isCurrent(atlas.accounts[0], at: before))
        XCTAssertFalse(usdt.isCurrent(at: staleAt))
        XCTAssertFalse(atlas.isCurrent(at: staleAt))
        XCTAssertFalse(atlas.isCurrent(atlas.accounts[0], at: staleAt.addingTimeInterval(60)))
        // The HyperEVM entry has no staleAt; its freshness is the cash block's.
        XCTAssertTrue(try XCTUnwrap(snapshot.cashBalances?[0]).isCurrent(at: staleAt.addingTimeInterval(3600)))
    }

    /// 02: the Cash and the open account each hold a balance the USD amount
    /// leaves out, so the ledger could not give either whole. The figures
    /// are served, not current, and the totals they are part of are not
    /// complete. Nothing else makes a served balance not current.
    func testABalanceTheLedgerCouldNotGiveWholeIsServedAndNotCurrent() throws {
        let snapshot = try Self.fixture("02-atlas-stale")
        let usdt = try XCTUnwrap(snapshot.cashBalances?[1]), atlas = try XCTUnwrap(snapshot.atlas)
        XCTAssertFalse(usdt.current)
        XCTAssertEqual(usdt.amountMicro, "125000000")
        XCTAssertFalse(usdt.isCurrent(at: try Self.date(usdt.readAt ?? "")))
        XCTAssertFalse(atlas.accounts[0].current)
        XCTAssertFalse(atlas.totals.current)
        XCTAssertFalse(atlas.totals.complete)
        XCTAssertFalse(atlas.isCurrent(at: try Self.date(atlas.readAt)))
        XCTAssertEqual(usdt.staleAt, "2099-12-31T23:59:59.999999Z")
    }

    func testAPreCashWalletCarriesTheZeroSide() throws {
        let snapshot = try Self.fixture("03-pre-cash-atlas")
        XCTAssertEqual(snapshot.boundaryId, "")
        XCTAssertEqual(snapshot.cashBalances?.map(\.currency), ["USDC", "USDT"])
        XCTAssertEqual(snapshot.cashBalances?.map(\.amountMicro), ["0", "125000000"])
        XCTAssertNotNil(snapshot.atlas)
    }

    /// Fields the server always sends decode with defaults when absent, so a
    /// trimmed or older Zero side never fails the whole snapshot.
    func testASparseZeroSideStillDecodes() throws {
        let entry = try JSONDecoder().decode(WalletCashBalance.self, from: Data(#"{"side":"zero","currency":"USDT"}"#.utf8))
        XCTAssertEqual(entry.amountMicro, "0")
        XCTAssertFalse(entry.current)
        XCTAssertFalse(entry.isCurrent())
        let atlas = try JSONDecoder().decode(WalletAtlas.self, from: Data(#"{"wallet":{},"totals":{"cashMicro":"0","tradingMicro":"0","totalMicro":"0","complete":false,"current":false}}"#.utf8))
        XCTAssertEqual(atlas.accounts, [])
        XCTAssertFalse(atlas.isCurrent())
    }

    /// The Cash allocation record with every member, written by the server's
    /// own types: the apps derive auto-deposit and recovery from it.
    func testTheCashAccountDecodesEveryMember() throws {
        let a = try JSONDecoder().decode(WalletCashAccount.self, from: Self.data("07-cash-account"))
        XCTAssertEqual(a.permissionVersion, 3)
        XCTAssertEqual(a.recoveryReadyAt, 1796001900)
        XCTAssertTrue(a.recoveryCommitted)
        XCTAssertEqual(a.defaultAvailableMicro, "2600000")
        XCTAssertEqual(a.depositAddresses.first?.address, "0x000000000000000000000000000000000000000d")
        XCTAssertEqual(a.depositAddresses.first?.pendingBalance, "30000")
        XCTAssertEqual(a.depositAddresses.first?.preferred, true)
        XCTAssertEqual(a.activity.map(\.operationId), ["opr_1", "opr_2"])
        XCTAssertEqual(a.activity[0].attribution, "auto_deposit")
        XCTAssertEqual(a.activity[1].reason, "consent_expired")
        XCTAssertNil(a.activity[1].amount)
        let old = try JSONDecoder().decode(WalletCashAccount.self, from: Data(#"{"arcaPath":"/u/cash","accountStatus":"active"}"#.utf8))
        XCTAssertEqual(old.depositAddresses, [])
        XCTAssertEqual(old.permissionVersion, 0)
    }
}

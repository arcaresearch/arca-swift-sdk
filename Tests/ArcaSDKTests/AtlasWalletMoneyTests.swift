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

    // Review finding, 2026-11-30: the money frame read in-flight legs only
    // from moving and operations, never from atlasOperations, so an ATLAS move
    // showed nothing arriving or departing; predictions could not name an ATLAS
    // end and were never retired by the frame; change was never set on an
    // ATLAS account.
    func testAnAtlasMoveShowsInFlightOnItsTwoEnds() throws {
        let reserved = WalletMoney.compose(try Self.fixture("08-atlas-move-reserved"))
        let departing = try XCTUnwrap(reserved.cash.departing.first)
        XCTAssertEqual(reserved.cash.departing.count, 1)
        XCTAssertEqual(departing.operationId, "opr_atlas_move")
        XCTAssertEqual(departing.stage, .reserved)
        XCTAssertEqual(departing.amountMicro, "10000000")
        guard case .account(let arcaId, _) = departing.counterparty else { return XCTFail("counterparty \(departing.counterparty)") }
        XCTAssertEqual(arcaId, "obj_open")
        let arriving = try XCTUnwrap(reserved.account("obj_open")?.arriving.first)
        XCTAssertEqual(arriving.stage, .reserved)
        XCTAssertEqual(arriving.counterparty, .cash)
        XCTAssertTrue(reserved.total.arriving.isEmpty)
        XCTAssertTrue(reserved.total.departing.isEmpty)

        let booked = WalletMoney.compose(try Self.fixture("09-atlas-move-booked"))
        XCTAssertTrue(booked.cash.departing.isEmpty)
        XCTAssertEqual(booked.account("obj_open")?.arriving.map(\.stage), [.inTransit])

        let done = WalletMoney.compose(try Self.fixture("10-atlas-move-completed"), previous: booked)
        XCTAssertEqual(done.account("obj_open")?.arriving, [])
        let change = try XCTUnwrap(done.account("obj_open")?.change)
        XCTAssertEqual(change.cause, .operation(operationId: "opr_atlas_move", kind: "cash_to_trading"))
        XCTAssertEqual(change.operationStatus, "succeeded")
    }

    /// 2026-12-01, the owner's first deposit to a Polygon deposit address:
    /// nothing showed for the two minutes it took to reach ATLAS. The
    /// deposit is a stored operation from the moment it is at the deposit
    /// address, listed in moving and counted in the wallet's total from then
    /// on. It is one arriving leg, in transit, on Cash and on the total
    /// through every stage; Cash does not hold it until ATLAS credits it.
    /// The frame whose Cash includes it retires the leg and names Cash's
    /// rise as that deposit's, and the total is what it was.
    func testADepositOnItsWayToAtlasCashIsArrivingUntilTheCashShowsIt() throws {
        var previous: WalletMoney?
        var id: String?
        for name in ["11-atlas-deposit-received", "12-atlas-deposit-in-transit", "13-atlas-deposit-delivered"] {
            let money = WalletMoney.compose(try Self.fixture(name), previous: previous)
            XCTAssertEqual(money.cash.settledMicro, "127630000", name)
            XCTAssertEqual(money.total.settledMicro, "194130000", name)
            XCTAssertTrue(money.cash.current, name)
            XCTAssertTrue(money.total.current, name)
            XCTAssertEqual(money.cash.arriving.count, 1, name)
            let leg = try XCTUnwrap(money.cash.arriving.first)
            XCTAssertEqual(leg.amountMicro, "25000000", name)
            XCTAssertEqual(leg.kind, "external_to_cash", name)
            XCTAssertEqual(leg.stage, .inTransit, name)
            XCTAssertTrue(leg.counterparty.crossesWallet, name)
            XCTAssertEqual(id ?? leg.operationId, leg.operationId, "one deposit, one id through every stage")
            id = leg.operationId
            XCTAssertTrue(money.cash.inMotion, name)
            XCTAssertEqual(money.cash.arrivingMicro, "25000000", name)
            XCTAssertEqual(money.total.arriving.map(\.operationId), [leg.operationId], name)
            XCTAssertEqual(money.total.arrivingMicro, "25000000", name)
            XCTAssertTrue(money.cash.departing.isEmpty && money.total.departing.isEmpty, name)
            XCTAssertNil(money.account("obj_open")?.arriving.first, name)
            previous = money
        }
        let landed = WalletMoney.compose(try Self.fixture("14-atlas-deposit-landed"), previous: previous)
        XCTAssertEqual(landed.cash.settledMicro, "152630000")
        XCTAssertEqual(landed.total.settledMicro, "194130000")
        XCTAssertTrue(landed.cash.current)
        XCTAssertTrue(landed.cash.arriving.isEmpty)
        XCTAssertTrue(landed.total.arriving.isEmpty)
        XCTAssertFalse(landed.cash.inMotion)
        // Cash rose by the deposit; the total already counted it.
        for (figure, delta) in [(landed.cash, "25000000"), (landed.total, "0")] {
            let change = try XCTUnwrap(figure.change)
            XCTAssertEqual(change.cause, .operation(operationId: try XCTUnwrap(id), kind: "external_to_cash"))
            XCTAssertEqual(change.deltaMicro, delta)
            XCTAssertEqual(change.retired?.amountMicro, "25000000")
            XCTAssertEqual(change.retired?.direction, .incoming)
            XCTAssertNotEqual(change.operationStatus, "failed")
        }
    }

    func testAPredictionNamesAtlasEndsAndTheFrameRetiresIt() throws {
        let prediction = MoneyPrediction(requestId: "req-1", operationId: "opr_atlas_move", kind: "cash_to_trading", amountMicro: "10000000",
                                         from: WalletEndpoint(kind: "cash", address: "0xaa"), to: WalletEndpoint(kind: "trading", arcaId: "obj_open"))
        let before = WalletMoney.compose(try Self.fixture("01-atlas-current"), predictions: [prediction])
        let departing = try XCTUnwrap(before.cash.departing.first)
        XCTAssertTrue(departing.predicted)
        guard case .account(let predictedId, _) = departing.counterparty else { return XCTFail("counterparty \(departing.counterparty)") }
        XCTAssertEqual(predictedId, "obj_open")
        let arriving = try XCTUnwrap(before.account("obj_open")?.arriving.first)
        XCTAssertTrue(arriving.predicted)
        XCTAssertEqual(arriving.counterparty, .cash)

        let framed = WalletMoney.compose(try Self.fixture("08-atlas-move-reserved"), predictions: [prediction])
        XCTAssertEqual(framed.cash.departing.count, 1)
        XCTAssertFalse(framed.cash.departing[0].predicted)
    }

    func testAChangeInAnAtlasReadingIsTheVenues() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        url.appendPathComponent("testdata/wallet-atlas/01-atlas-current.json")
        let before = try Self.fixture("01-atlas-current")
        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var watermark = try XCTUnwrap(wire["watermark"] as? [String: Any])
        watermark["sequence"] = (watermark["sequence"] as? Int ?? 0) + 1
        wire["watermark"] = watermark
        var atlas = try XCTUnwrap(wire["atlas"] as? [String: Any])
        var accounts = try XCTUnwrap(atlas["accounts"] as? [[String: Any]])
        var balances = try XCTUnwrap(accounts[0]["balances"] as? [String: Any])
        balances["equityMicro"] = "42000000"
        accounts[0]["balances"] = balances
        atlas["accounts"] = accounts
        wire["atlas"] = atlas
        let after = try JSONDecoder().decode(WalletSnapshot.self, from: JSONSerialization.data(withJSONObject: wire))
        let money = WalletMoney.compose(after, previous: WalletMoney.compose(before))
        let change = try XCTUnwrap(money.account("obj_open")?.change)
        XCTAssertEqual(change.cause, .venue)
        XCTAssertEqual(change.deltaMicro, "500000")
    }

    /// Moves contract revision 10: a crossing carried in chunks has one moving
    /// row per chunk, all under the crossing's id. At one end they are one
    /// leg, of their summed amount, at the least advanced chunk's stage.
    func testAChunkedCrossingIsOneLegPerEnd() throws {
        let s = try Self.fixture("01-atlas-current")
        let hyperevm = WalletEndpoint(kind: "cash", arcaId: s.cashTarget.arcaId, arcaPath: s.cashTarget.arcaPath, boundaryId: s.boundaryId)
        let atlas = WalletEndpoint(kind: "cash", address: s.atlas?.wallet.address)
        let moving = s.moving + [
            WalletMoving(operationId: "opr_crossing", kind: "cash_to_cash", leg: "in_transit", amountMicro: "25000000000", from: hyperevm, to: atlas, currency: "USDC"),
            WalletMoving(operationId: "opr_crossing", kind: "cash_to_cash", leg: "reserved", amountMicro: "15000000000", from: hyperevm, to: atlas, currency: "USDC"),
        ]
        let chunked = WalletSnapshot(schema: s.schema, realmId: s.realmId, ownerAddress: s.ownerAddress, arcaPath: s.arcaPath, boundaryId: s.boundaryId,
                                     cash: s.cash, cashTarget: s.cashTarget, cashAccount: s.cashAccount, accounts: s.accounts, moving: moving,
                                     operations: s.operations, totals: s.totals, accounting: s.accounting, attention: s.attention,
                                     watermark: s.watermark, composedAt: s.composedAt, cashBalances: s.cashBalances, atlas: s.atlas,
                                     usdTotals: s.usdTotals, atlasOperations: s.atlasOperations)
        let money = WalletMoney.compose(chunked)
        let arriving = money.cash.arriving.filter { $0.operationId == "opr_crossing" }
        let departing = money.cash.departing.filter { $0.operationId == "opr_crossing" }
        XCTAssertEqual(arriving.map(\.amountMicro), ["40000000000"]); XCTAssertEqual(arriving.map(\.stage), [.reserved])
        XCTAssertEqual(departing.map(\.amountMicro), ["15000000000"]); XCTAssertEqual(departing.map(\.stage), [.reserved])
        XCTAssertTrue((money.total.arriving + money.total.departing).allSatisfy { $0.operationId != "opr_crossing" })
    }

    /// Production, 2026-12-04: a move from a Hyperliquid account into an
    /// ATLAS account had $2.00 in the owner's own HyperCore address, on its
    /// way to ATLAS Cash. Its row named that address external and its `to`
    /// ATLAS Cash, and the money frame drew "+$2.00 arriving" on Cash and on
    /// the total. The row now names the owner's address `your_wallet` and
    /// carries the move's `destination`: the arrival is drawn there alone,
    /// never on the total.
    func testAMoveBetweenAnyTwoEndsArrivesAtItsDestinationAlone() throws {
        for name in ["15-any-move-leaving-trading", "16-any-move-in-your-wallet"] {
            let s = try Self.fixture(name)
            let money = WalletMoney.compose(s)
            XCTAssertEqual(money.total.settledMicro, "174130000", name)
            let arriving = try XCTUnwrap(money.account("obj_open")).arriving
            XCTAssertEqual(arriving.map(\.operationId), [s.moving[0].operationId], name)
            XCTAssertEqual(arriving.map(\.kind), ["move"], name)
            XCTAssertEqual(arriving.map(\.stage), [.inTransit], name)
            XCTAssertEqual(arriving.map(\.amountMicro), ["2000000"], name)
            XCTAssertFalse(arriving.contains { $0.counterparty.crossesWallet }, name)
            XCTAssertTrue((money.total.arriving + money.total.departing + money.cash.arriving + money.cash.departing).isEmpty, name)
            XCTAssertTrue(try XCTUnwrap(money.account("trading")).departing.isEmpty, name)
        }
        let inYourWallet = WalletMoney.compose(try Self.fixture("16-any-move-in-your-wallet"))
        XCTAssertEqual(try XCTUnwrap(inYourWallet.account("obj_open")).arriving.map(\.counterparty), [.unknown(arcaId: nil)])
        // Stopped in the owner's own address: counted in the total, drawn nowhere.
        let stopped = WalletMoney.compose(try Self.fixture("17-any-move-stopped-in-your-wallet"))
        XCTAssertEqual(stopped.total.settledMicro, "174130000")
        for figure in [stopped.total, stopped.cash, try XCTUnwrap(stopped.account("obj_open")), try XCTUnwrap(stopped.account("trading"))] {
            XCTAssertTrue((figure.arriving + figure.departing).isEmpty)
        }
    }
}

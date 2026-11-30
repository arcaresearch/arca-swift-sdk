import XCTest
@testable import ArcaSDK

final class FundingMoveTests: XCTestCase {
    private let wallet = "0x1111111111111111111111111111111111111111"
    private let sub = "0x2222222222222222222222222222222222222222"
    private let otherSub = "0x3333333333333333333333333333333333333333"
    private let tx = "0x" + String(repeating: "ab", count: 32)

    override func setUp() { super.setUp(); FundingMoveProtocol.reset() }

    private func decode<T: Decodable>(_ type: T.Type, _ wire: [String: Any]) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: wire))
    }
    private func wire<T: Encodable>(_ value: T) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
    }
    private func side(_ kind: String, _ id: String, _ address: String) -> [String: Any] {
        ["kind": kind, "arcaId": id, "arcaPath": "/users/u/\(id)", "boundaryId": "", "accountAddress": address, "venue": "gll"]
    }
    private func quoteWire() -> [String: Any] {
        ["route": "cash_to_trading", "from": side("cash", "obj_cash", wallet), "to": side("trading", "obj_a", sub),
         "amountRaw": "25500000", "activationFeeRaw": "0", "networkFeeRaw": "0", "arrivesRaw": "25500000", "debitRaw": "25500000",
         "minimumRaw": "1", "maxRaw": "100000000", "fromActivation": "", "toActivation": "", "fromActivationAfter": "", "toActivationAfter": "",
         "requiresSetup": false, "expiresAt": 2_000_000_000, "currency": "USDT"]
    }
    private func legacyQuoteWire() -> [String: Any] {
        var q = quoteWire()
        q.removeValue(forKey: "currency")
        for end in ["from", "to"] {
            var value = q[end] as! [String: Any]; value.removeValue(forKey: "venue"); q[end] = value
        }
        q["activationFeeRaw"] = "1000000"; q["networkFeeRaw"] = "1000"; q["debitRaw"] = "26501000"
        q["fromActivation"] = "paid"; q["toActivation"] = "none"; q["toActivationAfter"] = "paid"
        q["deferredActivationFeeRaw"] = "1000000"; q["deferredActivationFeeState"] = "owed"; q["deferredActivationFeeTrigger"] = "first_outbound_send_asset"
        return q
    }
    private func admissionWire() -> [String: Any] {
        ["operation": ["operationId": "opr_move", "kind": "cash_to_trading", "stage": "awaiting_consent", "status": "pending",
            "safeToReviewAgain": false, "amount": "25.500000", "expectedCredit": "25.500000", "requirements": [],
            "target": ["kind": "gll", "accountAddress": sub, "venue": "gll", "observation": ["revision": "9007199254740993"]],
            "move": ["route": "cash_to_trading", "from": ["venue": "gll", "kind": "cash"], "to": ["venue": "gll", "kind": "gll"],
                "amountRaw": "25500000", "debitRaw": "25500000", "debitBooked": false, "creditBooked": false,
                "atlas": ["venue": "gll", "wallet": wallet, "currency": "USDT", "kind": "transfer", "origin": "relayed",
                    "from": ["kind": "cash", "arcaId": "obj_cash", "arcaPath": "/users/u/cash", "address": wallet],
                    "to": ["kind": "trading", "arcaId": "obj_a", "arcaPath": "/users/u/a", "address": sub],
                    "amount": "25.5", "movementId": tx, "expiresAt": 2_000_000_500, "signed": false, "boundaryId": "boundary"]]],
         "ownerAction": ["request": ["action": "transfer", "signer": wallet, "txId": tx, "amount": "25.5", "chainId": "33003", "nonce": "18446744073709551615"],
            "typedData": ["types": ["AtlasTransaction": [["name": "amount", "type": "int128"]]], "primaryType": "AtlasTransaction",
                "domain": ["chainId": "33003"], "message": ["amount": "25500000000000", "nonce": "18446744073709551615"]], "notice": "Review the transfer"]]
    }
    private func sdk() throws -> Arca {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FundingMoveProtocol.self]
        return try Arca(token: "test", baseURL: URL(string: "https://funding.test")!, realmId: "rlm_trusted", urlSessionConfiguration: config)
    }

    func testLegacyQuoteAndCreateKeepExistingHyperliquidWire() throws {
        let q = try decode(FundingMoveQuote.self, legacyQuoteWire())
        XCTAssertNil(q.currency); XCTAssertNil(q.from.venue)
        XCTAssertEqual(q.deferredActivationFeeRaw, "1000000")
        XCTAssertEqual(q.deferredActivationFeeState, "owed")
        let request = try q.request(requestId: "legacy")
        let encoded = try wire(request)
        XCTAssertEqual(encoded as NSDictionary, ["requestId": "legacy", "fromArcaId": "obj_cash", "toArcaId": "obj_a",
            "amountRaw": "25500000", "activationFeeRaw": "1000000", "networkFeeRaw": "1000",
            "fromActivation": "paid", "toActivation": "none", "quoteExpiresAt": 2_000_000_000] as NSDictionary)
        let bounds = try wire(FundingMoveQuoteRequest(fromArcaId: "obj_cash", toArcaId: "obj_a"))
        XCTAssertEqual(bounds as NSDictionary, ["fromArcaId": "obj_cash", "toArcaId": "obj_a"] as NSDictionary)
    }

    func testLegacyQuoteAcceptsExplicitHyperliquidVenue() throws {
        var q = legacyQuoteWire()
        q["currency"] = "USDC"
        for end in ["from", "to"] {
            var value = q[end] as! [String: Any]; value["venue"] = "hl"; q[end] = value
        }
        let request = try decode(FundingMoveQuote.self, q).request(requestId: "legacy")
        XCTAssertEqual(request.fromArcaId, "obj_cash"); XCTAssertEqual(request.toArcaId, "obj_a")
        XCTAssertNil(request.from); XCTAssertNil(request.to)
    }

    func testAtlasHelperRejectsNoncanonicalAmountsAndAmountsOutsideReviewedBounds() throws {
        let limit = "57896044618658097711785492504343953926634992332820282019728792003956564819967"
        let overflow = "57896044618658097711785492504343953926634992332820282019728792003956564819968"
        for amount in ["01", "0", "00", overflow, String(repeating: "9", count: 78), "-1", "+1", "1.0", "１"] {
            var q = quoteWire()
            q["amountRaw"] = amount; q["debitRaw"] = amount; q["arrivesRaw"] = amount; q["maxRaw"] = limit
            XCTAssertThrowsError(try decode(FundingMoveQuote.self, q).atlasRequest(requestId: "move", walletAddress: wallet), amount)
        }
        for (key, value) in [("minimumRaw", "25500001"), ("maxRaw", "25499999"), ("minimumRaw", "01"),
                             ("minimumRaw", "-1"), ("maxRaw", overflow), ("maxRaw", "100000000.0")] {
            var q = quoteWire(); q[key] = value
            XCTAssertThrowsError(try decode(FundingMoveQuote.self, q).atlasRequest(requestId: "move", walletAddress: wallet), "\(key)=\(value)")
        }
        for amount in ["1", "25500000", limit] {
            var q = quoteWire()
            q["amountRaw"] = amount; q["debitRaw"] = amount; q["arrivesRaw"] = amount
            q["minimumRaw"] = amount; q["maxRaw"] = amount
            XCTAssertEqual(try decode(FundingMoveQuote.self, q).atlasRequest(requestId: "move", walletAddress: wallet).amountRaw, amount)
        }
        var q = quoteWire(); q["minimumRaw"] = "0"
        XCTAssertNoThrow(try decode(FundingMoveQuote.self, q).atlasRequest(requestId: "move", walletAddress: wallet))
    }

    func testAtlasHelperRejectsDeferredFeesAndBlankRequestIDs() throws {
        for (key, value) in [("deferredActivationFeeRaw", "1"), ("deferredActivationFeeRaw", "00"),
                             ("deferredActivationFeeState", "owed"), ("deferredActivationFeeTrigger", "first_outbound_send_asset")] {
            var q = quoteWire(); q[key] = value
            XCTAssertThrowsError(try decode(FundingMoveQuote.self, q).atlasRequest(requestId: "move", walletAddress: wallet), key)
        }
        let quote = try decode(FundingMoveQuote.self, quoteWire())
        XCTAssertThrowsError(try quote.atlasRequest(requestId: " \n\t", walletAddress: wallet))
        var q = quoteWire(); q["deferredActivationFeeRaw"] = "0"
        XCTAssertNoThrow(try decode(FundingMoveQuote.self, q).atlasRequest(requestId: "move", walletAddress: wallet))
    }

    func testAtlasQuoteCopiesExactReviewedTermsAndOmitsCashObjectIDFromRequest() throws {
        let q = try decode(FundingMoveQuote.self, quoteWire())
        XCTAssertEqual(q.currency, "USDT"); XCTAssertEqual(q.from.venue, "gll")
        XCTAssertEqual(q.from.arcaId, "obj_cash", "The Cash ledger ID remains readable on the quote")
        XCTAssertThrowsError(try q.request(requestId: "wrong-helper"))
        let request = try q.atlasRequest(requestId: "move", walletAddress: wallet)
        XCTAssertEqual(request.from, .init(kind: "cash", walletAddress: wallet))
        XCTAssertEqual(request.to, .init(kind: "trading", walletAddress: wallet, arcaId: "obj_a"))
        XCTAssertNil(request.fromArcaId); XCTAssertNil(request.toArcaId)
        XCTAssertEqual(request.amountRaw, q.amountRaw); XCTAssertEqual(request.quoteExpiresAt, q.expiresAt)
        let encoded = try wire(request)
        XCTAssertNil(encoded["fromArcaId"]); XCTAssertNil((encoded["from"] as? [String: Any])?["arcaId"])
        XCTAssertNil(encoded["recipient"]); XCTAssertNil(encoded["setup"])
    }

    func testTradingToTradingRequiresRecordedWalletAndNeverInfersItFromSubaccounts() throws {
        var q = quoteWire(); q["route"] = "trading_to_trading"
        q["from"] = side("trading", "obj_a", sub); q["to"] = side("trading", "obj_b", otherSub)
        let quote = try decode(FundingMoveQuote.self, q)
        XCTAssertThrowsError(try quote.atlasRequest(requestId: "move", walletAddress: ""))
        XCTAssertThrowsError(try quote.atlasRequest(requestId: "move", walletAddress: sub))
        let request = try quote.atlasRequest(requestId: "move", walletAddress: wallet)
        XCTAssertEqual(request.from?.walletAddress, wallet); XCTAssertEqual(request.to?.walletAddress, wallet)
        XCTAssertEqual(request.from?.arcaId, "obj_a"); XCTAssertEqual(request.to?.arcaId, "obj_b")
    }

    func testAtlasHelperRejectsInconsistentQuoteOrForeignCash() throws {
        for (key, value) in ["currency": "USDC", "activationFeeRaw": "1", "networkFeeRaw": "1", "debitRaw": "25500001",
                             "arrivesRaw": "25500001", "amountRaw": "1e3", "route": "cash_to_external", "fromActivation": "paid",
                             "requiresSetup": true, "refusal": ["code": "ABOVE_MAX", "message": "too much"]] as [String: Any] {
            var q = quoteWire(); q[key] = value
            XCTAssertThrowsError(try decode(FundingMoveQuote.self, q).atlasRequest(requestId: "move", walletAddress: wallet), key)
        }
        for (key, value) in ["venue": "hl", "kind": "external", "accountAddress": sub, "arcaPath": "/users/../cash", "boundaryId": "foreign"] {
            var q = quoteWire(), from = q["from"] as! [String: Any]; from[key] = value; q["from"] = from
            XCTAssertThrowsError(try decode(FundingMoveQuote.self, q).atlasRequest(requestId: "move", walletAddress: wallet), key)
        }
        var q = quoteWire(); q["to"] = side("trading", "", sub)
        XCTAssertThrowsError(try decode(FundingMoveQuote.self, q).atlasRequest(requestId: "move", walletAddress: wallet))
    }

    func testAdmissionRetainsOwnerDocumentAndLedgerPendingStateWithoutClaimingCompletion() throws {
        let original = admissionWire()
        let admission = try decode(FundingMoveAdmission.self, original)
        XCTAssertEqual(try wire(admission) as NSDictionary, original as NSDictionary)
        XCTAssertEqual(admission.operation.move?.atlas?.boundaryId, "boundary")
        XCTAssertEqual(admission.operation.move?.atlas?.amount, "25.5")
        XCTAssertEqual(admission.ownerAction?.request, try decode(JSONValue.self, original["ownerAction"] as! [String: Any]).objectValueForTest("request"))
        var settled = original
        var op = settled["operation"] as! [String: Any], move = op["move"] as! [String: Any], atlas = move["atlas"] as! [String: Any]
        op["stage"] = "venue_pending"; atlas["signed"] = true; atlas["bookedAt"] = "2026-11-29T20:00:00Z"
        move["atlas"] = atlas; move["debitBooked"] = true; op["move"] = move; settled["operation"] = op; settled.removeValue(forKey: "ownerAction")
        let pending = try decode(FundingMoveAdmission.self, settled)
        XCTAssertNil(pending.ownerAction); XCTAssertEqual(pending.operation.stage, "venue_pending")
        XCTAssertEqual(pending.operation.status, "pending"); XCTAssertEqual(pending.operation.move?.creditBooked, false)
    }

    func testMalformedOrMixedEndsFailBeforeHTTP() async throws {
        let api = try sdk(), cash = FundingMoveEndRef(kind: "cash", walletAddress: wallet)
        let trading = FundingMoveEndRef(kind: "trading", walletAddress: wallet, arcaId: "obj_a")
        let cases = [FundingMoveQuoteRequest(from: cash), .init(fromArcaId: "legacy", from: cash, to: trading),
            .init(recipient: sub, from: cash, to: trading), .init(from: cash, to: cash),
            .init(from: cash, to: .init(venue: "hl", kind: "trading", walletAddress: wallet, arcaId: "obj_a")),
            .init(from: cash, to: .init(kind: "trading", walletAddress: sub, arcaId: "obj_a")),
            .init(from: .init(kind: "cash", walletAddress: wallet, arcaId: "cash-id"), to: trading)]
        for request in cases {
            do { _ = try await api.quoteFundingV9Move(request); XCTFail("accepted malformed ends") } catch is ArcaError {} catch { XCTFail("\(error)") }
        }
        let mixedCreate = FundingMoveRequest(requestId: "move", fromArcaId: "legacy", amountRaw: "1", activationFeeRaw: "0",
            networkFeeRaw: "0", fromActivation: "", toActivation: "", quoteExpiresAt: 99, from: cash, to: trading)
        do { _ = try await api.createFundingV9Move(mixedCreate); XCTFail("accepted mixed create") } catch is ArcaError {}
        XCTAssertEqual(FundingMoveProtocol.requests.count, 0)
    }

    func testTransportPinsRealmAndSignatureSubmissionIsExplicitAndSingleSend() async throws {
        let api = try sdk()
        FundingMoveProtocol.answer(quoteWire())
        var request = FundingMoveQuoteRequest(amountRaw: "25500000", from: .init(kind: "cash", walletAddress: wallet), to: .init(kind: "trading", walletAddress: wallet, arcaId: "obj_a"))
        request.realmId = "untrusted"
        let quote = try await api.quoteFundingV9Move(request)
        FundingMoveProtocol.answer(admissionWire())
        let create = try quote.atlasRequest(requestId: "move", walletAddress: wallet)
        let admission = try await api.createFundingV9Move(create)
        XCTAssertNotNil(admission.ownerAction)
        XCTAssertEqual(FundingMoveProtocol.requests.count, 2, "Admission never signs or submits")
        FundingMoveProtocol.answer(admissionWire())
        _ = try await api.submitFundingV9MoveSignature("opr_move", txId: tx, signature: "user-provided-signature")
        let requests = FundingMoveProtocol.requests
        XCTAssertEqual(requests.count, 3)
        for request in requests { XCTAssertEqual(request.body["realmId"] as? String, "rlm_trusted") }
        XCTAssertTrue(requests[2].path.hasSuffix("/moves/opr_move/signature"))
        XCTAssertEqual(requests[2].body["txId"] as? String, tx)
        XCTAssertEqual(requests[2].body["signature"] as? String, "user-provided-signature")
        FundingMoveProtocol.answer([:], status: 503)
        do { _ = try await api.submitFundingV9MoveSignature("opr_move", txId: tx, signature: "same-signature"); XCTFail("expected uncertainty") } catch {}
        XCTAssertEqual(FundingMoveProtocol.requests.count, 4, "A transient response cannot retry the signature")
        do { _ = try await api.createFundingV9Move(create); XCTFail("expected uncertainty") } catch {}
        XCTAssertEqual(FundingMoveProtocol.requests.count, 5, "A transient response cannot retry admission")
    }

    func testMoveRecoveryRejectsWrongIdentityAndDoesNotTurnAbsentIntoRetired() async throws {
        let api = try sdk()
        FundingMoveProtocol.answer(["status": "absent", "requestId": "original", "operationId": "opr_move"])
        let absent = try await api.resolveFundingV9Move(requestId: "original")
        XCTAssertEqual(absent.status, "absent"); XCTAssertNil(absent.admission)
        FundingMoveProtocol.answer(["status": "accepted", "requestId": "other", "operationId": "opr_move", "admission": admissionWire()])
        do { _ = try await api.resolveFundingV9Move(requestId: "original"); XCTFail("foreign recovery") } catch is ArcaError {}
        let create = try decode(FundingMoveQuote.self, quoteWire()).atlasRequest(requestId: "original", walletAddress: wallet)
        FundingMoveProtocol.answer(["status": "absent", "requestId": "original", "operationId": "opr_move"])
        do { _ = try await api.retireFundingV9Move(create); XCTFail("absence is not a fence") } catch is ArcaError {}
        XCTAssertEqual(FundingMoveProtocol.requests.count, 3)
    }

    func testSnapshotKeepsAtlasOperationsSeparateAndPreservesInitializerAndTruncation() throws {
        var dir = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { dir.deleteLastPathComponent() }
        let fixture = dir.appendingPathComponent("testdata/wallet-atlas/00-without-atlas.json")
        guard FileManager.default.fileExists(atPath: fixture.path) else { throw XCTSkip("monorepo fixture unavailable") }
        var original = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as! [String: Any]
        let baseline = try decode(WalletSnapshot.self, original)
        XCTAssertNil(baseline.atlasOperations); XCTAssertFalse(baseline.atlasOperationsTruncated)
        XCTAssertNil(try wire(baseline)["atlasOperationsTruncated"])
        original["atlasOperations"] = [admissionWire()["operation"]!]; original["atlasOperationsTruncated"] = true
        let snapshot = try decode(WalletSnapshot.self, original)
        XCTAssertEqual(snapshot.atlasOperations?.first?.move?.atlas?.movementId, tx)
        XCTAssertTrue(snapshot.atlasOperationsTruncated)
        XCTAssertEqual(snapshot.operations, baseline.operations); XCTAssertEqual(snapshot.moving, baseline.moving); XCTAssertEqual(snapshot.totals, baseline.totals)
        let rebuilt = WalletSnapshot(realmId: snapshot.realmId, ownerAddress: snapshot.ownerAddress, arcaPath: snapshot.arcaPath,
            boundaryId: snapshot.boundaryId, cash: snapshot.cash, accounts: snapshot.accounts, moving: snapshot.moving,
            operations: snapshot.operations, totals: snapshot.totals, watermark: snapshot.watermark,
            atlasOperations: snapshot.atlasOperations, atlasOperationsTruncated: snapshot.atlasOperationsTruncated)
        let decoded = try JSONDecoder().decode(WalletSnapshot.self, from: JSONEncoder().encode(rebuilt))
        XCTAssertEqual(decoded.atlasOperations, snapshot.atlasOperations); XCTAssertTrue(decoded.atlasOperationsTruncated)
    }
}

private extension JSONValue {
    func objectValueForTest(_ key: String) -> JSONValue? { if case .object(let value) = self { return value[key] }; return nil }
}

private final class FundingMoveProtocol: URLProtocol {
    struct Request { let path: String; let body: [String: Any] }
    private static let lock = NSLock()
    private static var seen: [Request] = []
    private static var response: [String: Any] = [:]
    private static var status = 200
    static var requests: [Request] { lock.lock(); defer { lock.unlock() }; return seen }
    static func reset() { lock.lock(); defer { lock.unlock() }; seen = []; response = [:]; status = 200 }
    static func answer(_ response: [String: Any], status: Int = 200) { lock.lock(); defer { lock.unlock() }; self.response = response; self.status = status }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "funding.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var bytes = request.httpBody ?? Data()
        if bytes.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }; bytes.append(buffer, count: count)
            }
        }
        let body = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] ?? [:]
        Self.lock.lock(); Self.seen.append(Request(path: request.url!.path, body: body)); let status = Self.status, payload = Self.response; Self.lock.unlock()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        let envelope: [String: Any] = status < 400 ? ["success": true, "data": payload] : ["success": false, "error": ["code": "UNAVAILABLE", "message": "fixture unavailable"]]
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: envelope))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

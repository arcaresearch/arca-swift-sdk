import XCTest
@testable import ArcaSDK

/// Moves contract revision 11, "Moves between any two ends". The fixtures
/// (sdk/testdata/moves-any) are shared with the Go, TypeScript and Kotlin SDKs.
final class MovesAnyTests: XCTestCase {
    private static var fixturesDirectory: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("testdata/moves-any")
    }
    private static func data(_ name: String) throws -> Data {
        let url = fixturesDirectory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("fixtures not present at \(url.path)") }
        return try Data(contentsOf: url)
    }
    private func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try JSONDecoder().decode(type, from: Self.data(name))
    }
    /// The quote with one JSON edit applied, decoded again.
    private func quote(_ edit: (inout [String: Any]) -> Void = { _ in }) throws -> FundingAnyMoveQuote {
        var object = try JSONSerialization.jsonObject(with: Self.data("quote.json")) as! [String: Any]
        edit(&object)
        return try JSONDecoder().decode(FundingAnyMoveQuote.self, from: JSONSerialization.data(withJSONObject: object))
    }
    private static func leg(_ q: inout [String: Any], _ i: Int, _ change: (inout [String: Any]) -> Void) {
        var legs = q["legs"] as! [[String: Any]]
        change(&legs[i]); q["legs"] = legs
    }
    private static func expect(_ q: inout [String: Any], _ i: Int, _ key: String, _ value: Any) {
        leg(&q, i) { l in var e = l["expect"] as! [String: Any]; e[key] = value; l["expect"] = e }
    }

    private let hl = FundingMoveEnd.trading(venue: "hyperliquid", arcaId: "obj_hl")
    private let atlas = FundingMoveEnd.trading(venue: "gll", arcaId: "obj_at")

    func testTheQuoteReadsTheContractExample() throws {
        let q = try quote()
        XCTAssertEqual(q.fee.oneTimeSetupRaw, "1000000")
        XCTAssertEqual([q.signatures, Int(q.typicalSeconds), Int(q.maxSeconds)], [3, 30, 1800])
        XCTAssertEqual(q.legs.count, 3)
        let r = try q.request(requestId: "req-1", from: hl, to: atlas)
        XCTAssertEqual(r.feeRaw, "1030000")
        XCTAssertEqual(r.quoteExpiresAt, 1796001660)
        XCTAssertNil(r.backOf)
    }

    func testTheQuoteSaysWhyItsMaximumIsLessWhenPartOfCashCannotGo() throws {
        let short = try decode(FundingAnyMoveQuote.self, "quote-cash-above-atlas-cash.json")
        XCTAssertEqual(short.maxDebitRaw, "10000000")
        XCTAssertEqual(short.maxReason, FundingAnyMoveQuote.cashPartUnreachable)
        XCTAssertEqual(try quote().maxReason, "")
    }

    func testAnOlderServerQuoteDecodesAndIsNotActedOn() throws {
        let q = try decode(FundingAnyMoveQuote.self, "quote-older-server.json")
        XCTAssertEqual(q.fee.amountRaw, "")
        XCTAssertEqual(q.signatures, 0)
        XCTAssertTrue(q.legs.isEmpty)
        XCTAssertThrowsError(try q.request(requestId: "req", from: .cash, to: atlas))
    }

    func testTheRequestRefusesInconsistentTermsAndEnds() throws {
        let edits: [String: (inout [String: Any]) -> Void] = [
            "debit": { $0["debitRaw"] = "10000000" },
            "setup above fee": { $0["fee"] = ["amountRaw": "1030000", "oneTimeSetupRaw": "2000000"] },
            "above max": { $0["maxRaw"] = "9000000" },
            "no expiry": { $0["expiresAt"] = 0 },
            "no legs": { $0["legs"] = [] },
        ]
        for (name, edit) in edits {
            XCTAssertThrowsError(try quote(edit).request(requestId: "req", from: hl, to: atlas), name)
        }
        let q = try quote()
        for (from, to) in [(FundingMoveEnd.cash, FundingMoveEnd.cash), (atlas, atlas),
                           (.cash, FundingMoveEnd.trading(venue: "hyperevm", arcaId: "obj_x")),
                           (.cash, FundingMoveEnd.trading(venue: "hyperliquid", arcaId: ""))] {
            XCTAssertThrowsError(try q.request(requestId: "req", from: from, to: to))
        }
        XCTAssertEqual(try JSONEncoder().encode(FundingMoveEnd.cash), Data(#"{"kind":"cash"}"#.utf8))
    }

    func testTheSolverLegIsBackstopped() throws {
        XCTAssertNoThrow(try quote().check(from: hl))
        let edits: [String: (inout [String: Any]) -> Void] = [
            "another solver": { Self.expect(&$0, 1, "destination", "0x3333333333333333333333333333333333333333") },
            "pin in mixed case": { Self.expect(&$0, 1, "destination", "0xB070aee25ce435e3c6cbfd2376639f7e23358ecf") },
            "less than the amount": { Self.leg(&$0, 1) { $0["sendRaw"] = "9999999" }; Self.expect(&$0, 1, "amountRaw", "9999999") },
            "setup spent": { Self.leg(&$0, 1) { $0["sendRaw"] = "10030001" }; Self.expect(&$0, 1, "amountRaw", "10030001") },
            "SendAsset amount": { Self.expect(&$0, 1, "amountRaw", "10000000") },
            "no expect": { Self.leg(&$0, 2) { $0["expect"] = nil } },
            "unknown kind": { Self.expect(&$0, 0, "kind", "permit") },
            "signature count": { $0["signatures"] = 2 },
            "out of order": { Self.leg(&$0, 0) { $0["index"] = 1 } },
            "unknown signer": { Self.leg(&$0, 0) { $0["signer"] = "arca" } },
            "above the debit": { Self.leg(&$0, 0) { $0["sendRaw"] = "11030001" } },
            "V9 Move from another account": { Self.expect(&$0, 0, "from", ["arcaId": "obj_other", "localId": "0x07"]) },
            "V9 Move with no local id": { Self.expect(&$0, 0, "from", ["arcaId": "obj_hl"]) },
        ]
        for (name, edit) in edits {
            let q = try quote(edit)
            XCTAssertThrowsError(try q.check(from: hl), name)
            XCTAssertThrowsError(try q.request(requestId: "req", from: hl, to: atlas), name)
        }
    }

    func testTheAdmissionReadsLegsOwnerActionAndStop() throws {
        let waiting = try decode(FundingMoveAdmission.self, "admission-waiting.json")
        XCTAssertEqual(waiting.operation.stage, FundingMoveStage.waitingForSignature)
        let move = try XCTUnwrap(waiting.operation.move)
        XCTAssertEqual(move.route, "")
        XCTAssertEqual(move.fromEnd, hl)
        XCTAssertEqual(move.toEnd, atlas)
        XCTAssertEqual(move.legs?.map(\.signer), ["you", "you", "your ATLAS wallet"])
        XCTAssertEqual(move.fee?.oneTimeSetupRaw, "1000000")
        let action = try XCTUnwrap(waiting.ownerAction)
        XCTAssertEqual(action.legIndex, 0)
        XCTAssertEqual(action.request, .null)
        XCTAssertNoThrow(try quote().check(action, from: hl))

        let stopped = try decode(FundingMoveAdmission.self, "admission-stopped.json")
        XCTAssertEqual(stopped.operation.status, "stopped")
        XCTAssertEqual(stopped.operation.move?.restsIn?.place, "your_wallet")
        XCTAssertNil(stopped.ownerAction)

        let row = try decode(WalletFundingOperation.self, "wallet-operation.json")
        XCTAssertEqual(row.move?.legs?.count, 3)
        XCTAssertEqual(row.move?.restsIn?.amountRaw, "11030000")
    }

    func testAWaitingRowReadsWhole() throws {
        let row = try decode(WalletFundingOperation.self, "wallet-operation-waiting.json")
        XCTAssertEqual(row.move?.legs?[1].sendRaw, "10030000")
        XCTAssertEqual(row.move?.legs?[1].expect?.destination, FundingMoveQuoteLeg.solverAddress)
        let action = try XCTUnwrap(row.ownerAction)
        XCTAssertEqual(action.legIndex, 0)
        XCTAssertNoThrow(try quote().check(action, from: hl))
        let bare = try decode(WalletFundingOperation.self, "wallet-operation.json")
        XCTAssertNil(bare.ownerAction)
        XCTAssertNil(bare.move?.legs?[0].expect)
    }

    func testAnOwnerActionForAnotherLegIsRefused() throws {
        var object = try JSONSerialization.jsonObject(with: Self.data("admission-waiting.json")) as! [String: Any]
        var action = object["ownerAction"] as! [String: Any]
        action["legIndex"] = 1
        object["ownerAction"] = action
        let admission = try JSONDecoder().decode(FundingMoveAdmission.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertThrowsError(try quote().check(admission.ownerAction!, from: hl))
        let good = try decode(FundingMoveAdmission.self, "admission-waiting.json").ownerAction!
        XCTAssertThrowsError(try quote().check(good, from: .trading(venue: "hyperliquid", arcaId: "obj_other")))
        XCTAssertEqual(good.expect?.from.arcaId, "obj_hl")
        var swapped = try JSONSerialization.jsonObject(with: Self.data("admission-waiting.json")) as! [String: Any]
        var swappedAction = swapped["ownerAction"] as! [String: Any]
        var swappedExpect = swappedAction["expect"] as! [String: Any]
        swappedExpect["from"] = ["arcaId": "obj_hl", "localId": "0x08"]
        swappedAction["expect"] = swappedExpect; swapped["ownerAction"] = swappedAction
        let other = try JSONDecoder().decode(FundingMoveAdmission.self, from: JSONSerialization.data(withJSONObject: swapped))
        XCTAssertThrowsError(try quote().check(other.ownerAction!, from: hl))
    }

    func testARevision10OwnerActionStillDecodes() throws {
        let action = try JSONDecoder().decode(AtlasOwnerAction.self, from: Data(#"{"request":{"txId":"0x01"},"typedData":{},"notice":"n"}"#.utf8))
        XCTAssertNil(action.legIndex)
        XCTAssertNotEqual(action.request, .null)
    }

    func testExpectedAmountEnableTradingAndServiceTransfers() throws {
        let q = try quote()
        XCTAssertEqual(q.expectedRaw, "10000000")
        XCTAssertThrowsError(try quote { $0["expectedRaw"] = "9999999" }.check(from: hl))
        let fresh3 = try quote { Self.leg(&$0, 1) { $0["enableTradingFirst"] = true } }
        XCTAssertTrue(fresh3.legs[1].enableTradingFirst)
        XCTAssertThrowsError(try fresh3.check(from: hl))
        let fresh = try quote { Self.leg(&$0, 1) { $0["enableTradingFirst"] = true }; $0["signatures"] = 4 }
        XCTAssertNoThrow(try fresh.check(from: hl))

        func action(_ object: [String: Any]) throws -> AtlasOwnerAction {
            try JSONDecoder().decode(AtlasOwnerAction.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let enable: [String: Any] = ["legIndex": 1, "document": "atlas_enable_trading", "request": ["action": "enableTrading"],
                                     "typedData": ["primaryType": "X"], "expiresAt": 1796001750]
        XCTAssertNoThrow(try fresh.check(action(enable), from: hl))
        XCTAssertThrowsError(try q.check(action(enable), from: hl))
        var noRequest = enable; noRequest["request"] = nil
        XCTAssertThrowsError(try fresh.check(action(noRequest), from: hl))

        let waiting = try decode(FundingMoveAdmission.self, "admission-waiting.json").ownerAction!
        XCTAssertEqual(waiting.document, "v9_move")
        XCTAssertEqual(waiting.expiresAt, 1796001750)
        var object = try JSONSerialization.jsonObject(with: Self.data("admission-waiting.json")) as! [String: Any]
        var wrong = object["ownerAction"] as! [String: Any]
        wrong["document"] = "atlas_transfer"
        XCTAssertThrowsError(try q.check(action(wrong), from: hl))

        let quoteObject = try JSONSerialization.jsonObject(with: Self.data("quote.json")) as! [String: Any]
        let leg2Expect = (quoteObject["legs"] as! [[String: Any]])[2]["expect"] as! [String: Any]
        var relayed: [String: Any] = ["legIndex": 2, "document": "atlas_transfer", "expect": leg2Expect, "typedData": ["primaryType": "AtlasTransaction"]]
        XCTAssertThrowsError(try q.check(action(relayed), from: hl))
        relayed["request"] = ["action": "transfer"]
        XCTAssertNoThrow(try q.check(action(relayed), from: hl))
        let service = try quote { Self.expect(&$0, 2, "destination", FundingMoveQuoteLeg.atlasServiceAccount) }
        var serviceExpect = leg2Expect; serviceExpect["destination"] = FundingMoveQuoteLeg.atlasServiceAccount
        let submitted: [String: Any] = ["legIndex": 2, "document": "atlas_transfer", "expect": serviceExpect, "typedData": ["primaryType": "AtlasTransaction"]]
        XCTAssertNoThrow(try service.check(action(submitted), from: hl))
        object["ownerAction"] = nil
    }

    func testAStoppedMoveSaysWhatItOffers() throws {
        XCTAssertEqual(try decode(FundingMoveAdmission.self, "admission-stopped.json").operation.move?.offers, ["finish"])
        XCTAssertNil(try decode(FundingMoveAdmission.self, "admission-waiting.json").operation.move?.offers)
        XCTAssertEqual(try decode(WalletFundingOperation.self, "wallet-operation.json").move?.offers, ["finish"])
        let later = try JSONDecoder().decode(FundingMoveState.self, from: Data(#"{"offers":["finish","move_back","split"]}"#.utf8))
        XCTAssertEqual(later.offers, ["finish", "move_back", "split"])
    }

    func testEverySolverLegIsBounded() throws {
        XCTAssertEqual(try quote().legs[1].deliverRaw, "10000000")
        func solver(_ send: String, _ deliver: String?) throws -> FundingAnyMoveQuote {
            try quote { Self.leg(&$0, 1) { $0["sendRaw"] = send; $0["deliverRaw"] = deliver }; Self.expect(&$0, 1, "amountRaw", send) }
        }
        func out(_ send: String, _ deliver: String?) throws -> FundingAnyMoveQuote {
            try quote {
                Self.leg(&$0, 2) { $0["sendRaw"] = send; $0["deliverRaw"] = deliver }
                Self.expect(&$0, 2, "destination", FundingMoveQuoteLeg.atlasServiceAccount); Self.expect(&$0, 2, "amountRaw", send)
            }
        }
        XCTAssertNoThrow(try solver("4000000", "4000000").check(from: hl))
        XCTAssertNoThrow(try out("10030000", "10000000").check(from: hl))
        for (name, q) in [("deliver above amount", try solver("10030000", "10000001")), ("send below deliver", try solver("3999999", "4000000")),
                          ("short send, no deliver", try solver("4000000", nil)), ("deliver not raw", try solver("10030000", "1.5")),
                          ("ATLAS-out above the debit less setup", try out("10030001", "10000000")),
                          ("ATLAS-out short, no deliver", try out("9999999", nil))] {
            XCTAssertThrowsError(try q.check(from: hl), name)
        }
    }

    func testAShortCreditDeliveredAndALowerExpect() throws {
        XCTAssertEqual(try decode(FundingMoveAdmission.self, "admission-completed.json").operation.move?.deliveredRaw, "9950000")
        XCTAssertNil(try decode(FundingMoveAdmission.self, "admission-waiting.json").operation.move?.deliveredRaw)
        func action(amount: String, destination: String? = nil) throws -> AtlasOwnerAction {
            var object = try JSONSerialization.jsonObject(with: Self.data("admission-waiting.json")) as! [String: Any]
            var a = object["ownerAction"] as! [String: Any]
            var e = a["expect"] as! [String: Any]
            e["amountRaw"] = amount
            if let destination { e["destination"] = destination }
            a["expect"] = e; object["ownerAction"] = a
            return try JSONDecoder().decode(FundingMoveAdmission.self, from: JSONSerialization.data(withJSONObject: object)).ownerAction!
        }
        let q = try quote()
        XCTAssertNoThrow(try q.check(action(amount: "9980000"), from: hl))
        for amount in ["10030001", "0", "", "9.5"] { XCTAssertThrowsError(try q.check(action(amount: amount), from: hl), amount) }
        XCTAssertThrowsError(try q.check(action(amount: "9980000", destination: "0x3333333333333333333333333333333333333333"), from: hl))
    }

    // MARK: routes

    private func sdk() throws -> Arca {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MovesAnyProtocol.self]
        return try Arca(token: "test", baseURL: URL(string: "https://moves-any.test")!, realmId: "rlm_trusted", urlSessionConfiguration: config)
    }
    override func setUp() { MovesAnyProtocol.reset() }

    func testTheRoutesSendTheContractBodies() async throws {
        let base = "/api/v1/custody/v9/funding/moves"
        let id = "opr_01jfmoveany0000000000000"
        let json = { (name: String) in try JSONSerialization.jsonObject(with: Self.data(name)) }
        MovesAnyProtocol.answers = [
            base + "/quote": try json("quote.json"),
            base: try json("admission-waiting.json"),
            base + "/\(id)/signature": try json("admission-waiting.json"),
            base + "/\(id)/finish": try json("admission-stopped.json"),
            base + "/retire": ["status": "retired", "requestId": "req-1", "operationId": id],
        ]
        let arca = try sdk()
        let q = try await arca.quoteFundingV9AnyMove(FundingAnyMoveQuoteRequest(from: hl, to: atlas, amountRaw: "10000000"))
        let request = try q.request(requestId: "req-1", from: hl, to: atlas)
        let admission = try await arca.createFundingV9AnyMove(request)
        XCTAssertEqual(admission.ownerAction?.legIndex, 0)
        _ = try await arca.submitFundingV9MoveLegSignature(id, legIndex: 0, signature: "0xsig")
        _ = try await arca.finishFundingV9Move(id)
        let back = try q.request(requestId: "req-back", from: hl, to: .trading(venue: "hyperliquid", arcaId: "obj_hl2"), backOf: id)
        _ = try await arca.createFundingV9AnyMove(back)
        let retired = try await arca.retireFundingV9AnyMove(request)
        XCTAssertEqual(retired.status, "retired")

        let seen = MovesAnyProtocol.requests
        XCTAssertEqual(seen.map(\.path), [base + "/quote", base, base + "/\(id)/signature", base + "/\(id)/finish", base, base + "/retire"])
        XCTAssertEqual(seen[0].body["ends"] as? String, "any")
        XCTAssertEqual((seen[0].body["from"] as? [String: Any])?["venue"] as? String, "hyperliquid")
        XCTAssertEqual(seen[1].body["feeRaw"] as? String, "1030000")
        XCTAssertEqual(seen[1].body["oneTimeSetupRaw"] as? String, "1000000")
        XCTAssertNil(seen[1].body["backOf"])
        XCTAssertNil(seen[1].body["fromArcaId"])
        XCTAssertEqual(seen[2].body["legIndex"] as? Int, 0)
        XCTAssertNil(seen[2].body["txId"])
        XCTAssertEqual(seen[3].body.keys.sorted(), ["realmId"])
        XCTAssertEqual(seen[4].body["backOf"] as? String, id)
        XCTAssertEqual(seen[5].body["ends"] as? String, "any")

        do { _ = try await arca.finishFundingV9Move("opr_other"); XCTFail("another move's answer was accepted") } catch {}
        do { _ = try await arca.submitFundingV9MoveLegSignature(id, legIndex: -1, signature: "0xsig"); XCTFail("a negative leg was sent") } catch {}
        do { _ = try await arca.quoteFundingV9AnyMove(FundingAnyMoveQuoteRequest(from: .cash, to: .cash)); XCTFail("Cash to Cash was quoted") } catch {}
        XCTAssertEqual(q.maxDebitRaw, "251030000")
        XCTAssertNil(seen[0].body["debitRaw"])

        // What leaves the source, fees included, in place of what arrives.
        let before = MovesAnyProtocol.requests.count
        _ = try await arca.quoteFundingV9AnyMove(FundingAnyMoveQuoteRequest(from: hl, to: atlas, debitRaw: "11030000"))
        let debit = MovesAnyProtocol.requests.last
        XCTAssertEqual(debit?.body["debitRaw"] as? String, "11030000")
        XCTAssertNil(debit?.body["amountRaw"])
        do {
            _ = try await arca.quoteFundingV9AnyMove(FundingAnyMoveQuoteRequest(from: hl, to: atlas, amountRaw: "10000000", debitRaw: "11030000"))
            XCTFail("a quote with both amountRaw and debitRaw was sent")
        } catch {}
        XCTAssertEqual(MovesAnyProtocol.requests.count, before + 1)
    }
}

private final class MovesAnyProtocol: URLProtocol {
    struct Request { let path: String; let body: [String: Any] }
    private static let lock = NSLock()
    private static var seen: [Request] = []
    private static var table: [String: Any] = [:]
    static var requests: [Request] { lock.lock(); defer { lock.unlock() }; return seen }
    static var answers: [String: Any] {
        get { lock.lock(); defer { lock.unlock() }; return table }
        set { lock.lock(); defer { lock.unlock() }; table = newValue }
    }
    static func reset() { lock.lock(); defer { lock.unlock() }; seen = []; table = [:] }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "moves-any.test" }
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
        let url = request.url!
        let body = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] ?? [:]
        Self.lock.lock()
        Self.seen.append(Request(path: url.path, body: body))
        let payload = Self.table[url.path]
        Self.lock.unlock()
        let status = payload == nil ? 404 : 200
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
        let envelope: [String: Any] = payload.map { ["success": true, "data": $0] } ?? ["success": false, "error": ["code": "NOT_FOUND", "message": url.path]]
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: envelope))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

import XCTest
@testable import ArcaSDK

/// Review finding 5, 2026-11-30: apps and backends reached the mainnet ATLAS
/// wallet, its movements and the deposit route over raw HTTP; the SDK had no
/// methods for them.
final class AtlasWalletRoutesTests: XCTestCase {
    private let wallet = "0x6076AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA425B"
    private var base: String { "/api/v1/atlas/wallets/\(wallet.lowercased())" }

    override func setUp() { AtlasRoutesProtocol.reset() }

    private func sdk() throws -> Arca {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AtlasRoutesProtocol.self]
        return try Arca(token: "test", baseURL: URL(string: "https://atlas-routes.test")!, realmId: "rlm_trusted", urlSessionConfiguration: config)
    }

    private var walletWire: [String: Any] {
        ["realmId": "rlm_trusted", "address": wallet.lowercased(), "providerObjectId": "obj_p", "venue": "gll",
         "venueOrigin": "https://api.atlas.layerzero.network", "network": "mainnet", "chainId": "33003", "state": "not_funded",
         "terms": ["accepted": NSNull(), "inForce": ["id": "atlas-terms-of-use", "version": "1", "contentHash": "0x01"], "current": false],
         "keyTerms": ["builderId": "", "tradingKeyScope": "full", "tradingKeyFeeCap": ["perpBps": "0", "spotBps": "0"]],
         "cash": ["address": wallet.lowercased(), "currency": "USDT", "totalMicro": "0", "availableMicro": "0", "asOf": "", "current": true],
         "cashKeys": "owner_only", "accounts": [["accountAddress": "0xb1"]],
         "slots": ["limit": 10, "inUse": 1, "setAside": 0, "usedAtVenue": 1],
         "blockedBy": [["reason": "negative_account", "objectId": "obj_1"]],
         "readAt": "2026-11-30T00:00:00Z", "staleAt": "2026-11-30T00:01:00Z"]
    }

    func testTheWalletRoutesReachTheServedPaths() async throws {
        let arca = try sdk()
        let movement: (String) -> [String: Any] = { ["transferId": $0, "from": "cash", "to": "obj_1", "status": "complete", "kind": "transfer", "origin": "relayed"] }
        AtlasRoutesProtocol.answers = [
            base: walletWire,
            base + "/prepare": ["request": ["action": "enableTrading"], "typedData": ["primaryType": "X"], "notice": "n"],
            base + "/submit": ["wallet": walletWire],
            base + "/transfers/0xabc": ["transferId": "0xabc", "from": "cash", "to": "obj_1", "status": "complete"],
            base + "/movements": ["walletAddress": "w", "movements": [movement("a")], "current": true, "nextCursor": "c1", "complete": false],
            base + "/movements?cursor=c1": ["walletAddress": "w", "movements": [movement("b")], "current": true, "complete": true],
            base + "/deposit-route/prepare": ["quoteId": "q1", "wallet": "w"],
            base + "/deposit-route/submit": ["quoteId": "q1", "chainId": "137", "transactions": [["kind": "send", "chainId": "137"]]],
        ]
        let got = try await arca.getAtlasWallet(address: wallet)
        XCTAssertEqual(got.state, "not_funded")
        XCTAssertEqual(got.blockedBy.first?.objectId, "obj_1")
        XCTAssertNil(got.terms.accepted)
        let prepared = try await arca.prepareAtlasWalletAction(address: wallet)
        XCTAssertEqual(prepared.notice, "n")
        let result = try await arca.submitAtlasWalletAction(address: wallet, request: prepared.request, signature: "0xsig")
        XCTAssertEqual(result.wallet.state, "not_funded")
        let transfer = try await arca.getAtlasTransfer(address: wallet, transferId: "0xabc")
        XCTAssertEqual(transfer.status, "complete")
        let all = try await arca.readAllAtlasMovements(address: wallet, query: AtlasMovementQuery(account: "cash", limit: 2, fromMs: 1, toMs: 2))
        XCTAssertEqual(all.movements.map(\.transferId), ["a", "b"])
        XCTAssertTrue(all.complete)
        let route = try await arca.prepareAtlasDepositRoute(address: wallet, request: AtlasDepositRouteRequest(sourceChain: "polygon", sourceWallet: "0xsrc", amount: "25"))
        XCTAssertEqual(route.quoteId, "q1")
        let steps = try await arca.submitAtlasDepositRoute(address: wallet, quoteId: "q1")
        XCTAssertEqual(steps.transactions.count, 1)

        let seen = AtlasRoutesProtocol.requests
        XCTAssertTrue(seen.allSatisfy { $0.query["realmId"] == "rlm_trusted" }, "\(seen.map(\.query))")
        XCTAssertEqual(seen[1].body["action"] as? String, "enableTrading")
        XCTAssertEqual(seen[2].body["signature"] as? String, "0xsig")
        XCTAssertEqual((seen[2].body["request"] as? [String: Any])?["action"] as? String, "enableTrading")
        XCTAssertEqual(seen[4].query["account"], "cash"); XCTAssertEqual(seen[4].query["limit"], "2")
        XCTAssertEqual(seen[4].query["from"], "1"); XCTAssertEqual(seen[4].query["to"], "2")
        XCTAssertEqual(seen[5].query["cursor"], "c1")
        XCTAssertEqual(seen[6].body["sourceChain"] as? String, "polygon")
        XCTAssertEqual(seen[7].body["quoteId"] as? String, "q1")
        XCTAssertNil(seen[7].body["signature"])
    }

    func testTheWalletRoutesRefuseBadInput() async throws {
        let arca = try sdk()
        AtlasRoutesProtocol.answers = [base + "/prepare": ["request": ["action": "bindTradingKey"], "typedData": [:], "notice": ""]]
        do { _ = try await arca.getAtlasWallet(address: "0x123"); XCTFail("short address accepted") } catch {}
        do { _ = try await arca.prepareAtlasWalletAction(address: wallet, action: "transfer"); XCTFail("withdrawn action accepted") } catch {}
        do { _ = try await arca.prepareAtlasWalletAction(address: wallet); XCTFail("another action's prompt accepted") } catch {}
        do { _ = try await arca.listAtlasMovements(address: wallet, query: AtlasMovementQuery(limit: 501)); XCTFail("limit 501 accepted") } catch {}
        do { _ = try await arca.listAtlasMovements(address: wallet, query: AtlasMovementQuery(fromMs: 5, toMs: 4)); XCTFail("from after to accepted") } catch {}
        do { _ = try await arca.getAtlasTransfer(address: wallet, transferId: "a/b"); XCTFail("path in transfer id accepted") } catch {}
        do { _ = try await arca.submitAtlasDepositRoute(address: wallet, quoteId: "q", signature: "0xs"); XCTFail("signature without request accepted") } catch {}
    }
}

private final class AtlasRoutesProtocol: URLProtocol {
    struct Request { let path: String; let query: [String: String]; let body: [String: Any] }
    private static let lock = NSLock()
    private static var seen: [Request] = []
    private static var table: [String: Any] = [:]
    static var requests: [Request] { lock.lock(); defer { lock.unlock() }; return seen }
    static var answers: [String: Any] {
        get { lock.lock(); defer { lock.unlock() }; return table }
        set { lock.lock(); defer { lock.unlock() }; table = newValue }
    }
    static func reset() { lock.lock(); defer { lock.unlock() }; seen = []; table = [:] }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "atlas-routes.test" }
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
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let body = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] ?? [:]
        Self.lock.lock()
        Self.seen.append(Request(path: url.path, query: query, body: body))
        let key = query["cursor"].map { url.path + "?cursor=" + $0 } ?? url.path
        let payload = Self.table[key]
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

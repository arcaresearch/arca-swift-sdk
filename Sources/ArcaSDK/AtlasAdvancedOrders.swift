import Foundation

/// What the owner was shown for a trading account's take-profit and
/// stop-loss setup (accounts contract revision 8): their ATLAS wallet, the
/// trading account, Arca's trading key for it (`AtlasAccountAccess`
/// `agentAddress`), the venue's order-service key (`orderServiceKey`) and the
/// realm's builder-fee cap in basis points.
public struct AtlasAdvancedOrderExpectation: Sendable, Equatable {
    public var wallet: String
    public var account: String
    public var agentAddress: String
    public var orderServiceAddress: String
    public var builderFeeCapPerpBps: String
    public var builderFeeCapSpotBps: String

    public init(wallet: String, account: String, agentAddress: String, orderServiceAddress: String,
                builderFeeCapPerpBps: String, builderFeeCapSpotBps: String) {
        self.wallet = wallet; self.account = account; self.agentAddress = agentAddress
        self.orderServiceAddress = orderServiceAddress
        self.builderFeeCapPerpBps = builderFeeCapPerpBps; self.builderFeeCapSpotBps = builderFeeCapSpotBps
    }
}

private let atlasTransactionSalt = "0x" + TypedData.hex(Keccak256.digest("atlas"))
private let atlasAdvancedOrderSalt = "0x" + TypedData.hex(Keccak256.digest("atlas/oms"))

/// Checks a prepared `bindOrderService` or `allowAdvancedOrders` prompt
/// (`POST /objects/{id}/atlas-access/prepare`, its `request` and `typedData`)
/// before the owner signs it, and returns what is wrong: empty means it is
/// exactly what the owner was shown. It checks the request against
/// `expected`, the typed data's domain and fields against the request, and
/// that the typed data's EIP-712 hash is the request's `txId`. It signs
/// nothing.
///
/// - `bindOrderService` binds the venue's order-service key to the trading
///   account (`setInstructionKey`, Full scope, the realm's builder-fee cap,
///   increasing nonce), signed by the owner under the wallet's authority in
///   the venue's transaction domain (salt keccak256("atlas")).
/// - `allowAdvancedOrders` lets Arca's trading key manage the account's
///   take-profit and stop-loss (`setAdvanceInstructionKey` naming the service
///   key), signed by the owner under the account's authority in the venue's
///   advanced-order domain (salt keccak256("atlas/oms")).
public func verifyAtlasAdvancedOrderAction(prepared: Data, expected: AtlasAdvancedOrderExpectation) -> [String] {
    guard let root = try? JSONSerialization.jsonObject(with: prepared) as? [String: Any],
          let r = root["request"] as? [String: Any] else { return ["the prepared action is not an object with a request"] }
    guard let t = root["typedData"] as? [String: Any] else { return ["typedData is missing"] }
    var problems: [String] = []
    func check(_ ok: Bool, _ problem: String) { if !ok { problems.append(problem) } }
    func str(_ m: [String: Any]?, _ k: String) -> String { ((m?[k] as? String) ?? "").lowercased() }
    func obj(_ m: [String: Any]?, _ k: String) -> [String: Any]? { m?[k] as? [String: Any] }
    func same(_ a: Any?, _ b: Any?) -> Bool {
        guard let a, let b, let x = try? TypedData.integerWord(a, bits: 256, signed: true),
              let y = try? TypedData.integerWord(b, bits: 256, signed: true) else { return false }
        return x == y
    }
    let wallet = expected.wallet.lowercased(), account = expected.account.lowercased()
    let service = expected.orderServiceAddress.lowercased(), agent = expected.agentAddress.lowercased()
    check(str(r, "signer") == wallet, "signer is not the owner's ATLAS wallet")
    check(str(r, "accountAddress") == account, "accountAddress is not this trading account")
    check(str(r, "chainId") == "33003", "chainId is not 33003")
    check(str(r, "network") == "mainnet", "network is not mainnet")
    let domain = obj(t, "domain"), message = obj(t, "message")
    check(domain?["name"] as? String == "atlas" && domain?["version"] as? String == "1", "the domain is not the venue's")
    check(same(domain?["chainId"], r["domainChainId"] ?? "33003"), "the domain chainId is not the request's")
    do {
        check(try TypedData.hash(document: t) == str(r, "txId"), "the typed data does not hash to txId")
    } catch {
        problems.append("the typed data cannot be hashed: \(error)")
    }
    switch r["action"] as? String {
    case "bindOrderService":
        let cap = obj(r, "builderFeeCap")
        check(str(r, "instructionKey") == service, "instructionKey is not the venue's order-service key")
        check(r["scope"] as? String == "full", "scope is not full")
        check(r["nonceMode"] as? String == "increasing", "nonceMode is not increasing")
        check(cap?["perpBps"] as? String == expected.builderFeeCapPerpBps && cap?["spotBps"] as? String == expected.builderFeeCapSpotBps, "builderFeeCap is not the one shown")
        check(t["primaryType"] as? String == "AtlasTransaction" && str(domain, "salt") == atlasTransactionSalt, "not the venue's transaction domain")
        let tx = obj(message, "transaction"), cmd = obj(tx, "command"), change = obj(cmd, "change"), nonce = obj(tx, "nonce")
        check(same(tx?["chainId"], "33003"), "the transaction names another Atlas chain")
        check(str(tx, "authority") == wallet && str(tx, "signer") == wallet, "the transaction is not the owner's on the wallet")
        check(same(nonce?["gapless_nonce"], r["nonce"]) && same(nonce?["expires_at"], r["expiresAt"]), "the nonce or expiry differs from the request")
        check(str(tx, "selector") == "0xef2b", "the command is not setInstructionKey")
        check(str(cmd, "account") == account && str(cmd, "instructionKey") == service, "the command names another account or key")
        check(change?["Bind"] as? Bool == true && same(change?["scope"], "3") && same(change?["nonceMode"], "1"), "the binding is not Full scope with an increasing nonce")
        let fee = obj(change, "builderFeeCap")
        check(atlasScaledBps(expected.builderFeeCapPerpBps).map { same(fee?["perpBps"], $0) } == true
              && atlasScaledBps(expected.builderFeeCapSpotBps).map { same(fee?["spotBps"], $0) } == true,
              "the signed builder-fee cap is not the one shown")
    case "allowAdvancedOrders":
        let key = str(r, "omsDelegateKey")
        var keyAddress = ""
        if key.hasPrefix("0x04"), key.count == 132, let b = TypedData.bytes(fromHex: String(key.dropFirst(4))), b.count == 64 {
            keyAddress = "0x" + TypedData.hex(Array(Keccak256.digest(b)[12...]))
        }
        check(str(r, "instructionKey") == agent, "instructionKey is not Arca's trading key for this account")
        check(!keyAddress.isEmpty && keyAddress == service, "omsDelegateKey is not the venue's order-service key")
        check(t["primaryType"] as? String == "Transaction" && str(domain, "salt") == atlasAdvancedOrderSalt, "not the venue's advanced-order domain")
        let action = obj(message, "action"), change = obj(action, "change"), nonce = obj(message, "nonce")
        check(same(message?["chainId"], "33003"), "the transaction names another Atlas chain")
        check(str(message, "authority") == account && str(message, "signer") == wallet, "the transaction is not the owner's on this trading account")
        check(same(nonce?["gapless_nonce"], r["nonce"]) && same(nonce?["expires_at"], r["expiresAt"]), "the nonce or expiry differs from the request")
        check(str(action, "accountAddress") == account && str(action, "instructionKey") == agent, "the command names another account or key")
        check(change?["Bind"] as? Bool == true && key.count == 132 && str(change, "omsDelegateKeyX") == "0x" + key.dropFirst(4).prefix(64)
              && str(change, "omsDelegateKeyY") == "0x" + key.suffix(64), "the signed service key is not the request's")
    default:
        problems.append("action \(r["action"] ?? "") is not bindOrderService or allowAdvancedOrders")
    }
    return problems
}

/// Basis points as the venue signs them: the decimal times 10^8, as a decimal
/// string; nil unless a non-negative decimal with at most 8 places.
func atlasScaledBps(_ bps: String) -> String? {
    let parts = bps.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count <= 2, let whole = parts.first, !whole.isEmpty, whole.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
    let frac = parts.count == 2 ? parts[1] : ""
    guard parts.count == 1 || (!frac.isEmpty && frac.count <= 8 && frac.allSatisfy({ $0.isASCII && $0.isNumber })) else { return nil }
    let digits = String(whole) + String(frac) + String(repeating: "0", count: 8 - frac.count)
    let trimmed = digits.drop(while: { $0 == "0" })
    return trimmed.isEmpty ? "0" : String(trimmed)
}

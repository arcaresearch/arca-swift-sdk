import Foundation

/// A user's ATLAS wallet on GLL mainnet, as `GET /atlas/wallets/{address}`
/// answers it (accounts contract, "AtlasWallet"). Reading it makes Arca read
/// the venue; the wallet snapshot serves what that read stored.
public struct AtlasWallet: Codable, Equatable, Sendable {
    public let realmId: String
    public let address: String
    public let providerObjectId: String
    public let venue: String
    public let venueOrigin: String
    /// Empty when the venue did not answer for them.
    public let network: String
    public let chainId: String
    /// `not_funded`, `funded_not_opened`, `pending`, `active`, `exit_only` or
    /// `unavailable` (never a statement that the wallet is absent).
    public let state: String
    public let terms: AtlasWalletTerms
    public let keyTerms: AtlasKeyTerms
    /// The Zero-side Cash (the wallet's Main account), micro-USDT.
    public let cash: AtlasWalletCash
    /// `owner_only`, `foreign_key` or `unavailable`.
    public let cashKeys: String
    /// One `AtlasAccountAccess` (accounts contract) per trading account,
    /// set-aside ones included, as served.
    public let accounts: [JSONValue]
    public let slots: AtlasWalletSlots
    /// What stops money leaving the wallet. Ignore a reason you do not know.
    public let blockedBy: [WalletAtlasBlock]
    /// `owed`, `stamped` or `other_builder`; nil with no builder or before
    /// the wallet is open.
    public let builderStamp: String?
    public let readAt: String
    public let staleAt: String
}

public struct AtlasWalletTerms: Codable, Equatable, Sendable {
    public let accepted: AtlasTerms?
    public let inForce: AtlasTerms?
    public let current: Bool
}

public struct AtlasTerms: Codable, Equatable, Sendable {
    public let id: String
    public let version: String
    public let contentHash: String
    public let documentUrl: String?
}

public struct AtlasKeyTerms: Codable, Equatable, Sendable {
    public struct FeeCap: Codable, Equatable, Sendable {
        public let perpBps: String
        public let spotBps: String
    }
    public let builderId: String
    public let tradingKeyScope: String
    public let tradingKeyFeeCap: FeeCap
}

public struct AtlasWalletCash: Codable, Equatable, Sendable {
    /// The wallet's Cash object; nil until it exists.
    public let objectId: String?
    public let path: String?
    public let address: String
    public let currency: String
    public let totalMicro: String
    public let availableMicro: String
    public let asOf: String
    public let current: Bool
}

public struct AtlasWalletSlots: Codable, Equatable, Sendable {
    public let limit: Int
    public let inUse: Int
    public let setAside: Int
    public let usedAtVenue: Int
}

/// An owner action Arca prepared for the wallet's own signature. `request`
/// echoes every signed field and `typedData` is the EIP-712 document to
/// sign, both as served: show the request's statements, check them, and only
/// then have the owner's wallet sign `typedData`. The SDK never signs.
public struct PreparedAtlasWalletAction: Codable, Equatable, Sendable {
    public let request: JSONValue
    public let typedData: JSONValue
    public let notice: String?
}

/// One transfer between two accounts of a wallet. `from` and `to` are
/// `cash`, a trading account's object id, or `outside`. `status` is
/// `submitted`, `complete`, `refused` or `unknown`.
public struct AtlasTransfer: Codable, Equatable, Sendable {
    public let transferId: String
    public let from: String
    public let fromAddress: String?
    public let to: String
    public let toAddress: String?
    public let currency: String?
    /// A USDT decimal string.
    public let amount: String?
    public let status: String
    public let submittedAt: String?
    public let completedAt: String?
    public let venueCode: Int?
    public let operationId: String?
}

public struct AtlasWalletResult: Codable, Equatable, Sendable {
    public let wallet: AtlasWallet
    public let transfer: AtlasTransfer?
}

/// One movement of the wallet: a transfer, with how Arca learned of it
/// (`origin` `relayed` or `observed`).
public struct AtlasMovement: Codable, Equatable, Sendable {
    public let transferId: String
    public let from: String
    public let fromAddress: String?
    public let to: String
    public let toAddress: String?
    public let currency: String?
    public let amount: String?
    public let status: String
    public let submittedAt: String?
    public let completedAt: String?
    public let operationId: String?
    public let kind: String
    public let origin: String
    public let observedAt: String?
}

/// Which page of the wallet's movements to read. `account` is `cash` or a
/// trading account's object id (nil for the whole wallet); `cursor` the
/// previous page's `nextCursor`, valid only with the same account, from and
/// to; `limit` 1 to 500; `fromMs` and `toMs` Unix milliseconds, inclusive.
public struct AtlasMovementQuery: Equatable, Sendable {
    public var account: String?
    public var cursor: String?
    public var limit: Int?
    public var fromMs: Int64?
    public var toMs: Int64?

    public init(account: String? = nil, cursor: String? = nil, limit: Int? = nil, fromMs: Int64? = nil, toMs: Int64? = nil) {
        self.account = account; self.cursor = cursor; self.limit = limit; self.fromMs = fromMs; self.toMs = toMs
    }

    func query() throws -> [String: String] {
        var out: [String: String] = [:]
        if let account, !account.isEmpty { out["account"] = account }
        if let cursor, !cursor.isEmpty { out["cursor"] = cursor }
        if let limit {
            guard (1...500).contains(limit) else { throw ArcaError.validation(message: "limit must be a whole number from 1 to 500", errorId: nil) }
            out["limit"] = String(limit)
        }
        if let fromMs { guard fromMs >= 0 else { throw ArcaError.validation(message: "from must be Unix milliseconds", errorId: nil) }; out["from"] = String(fromMs) }
        if let toMs { guard toMs >= 0 else { throw ArcaError.validation(message: "to must be Unix milliseconds", errorId: nil) }; out["to"] = String(toMs) }
        if let fromMs, let toMs, toMs != 0, fromMs > toMs { throw ArcaError.validation(message: "from is after to", errorId: nil) }
        return out
    }
}

/// One page of the wallet's movements, newest first. A reader that needs
/// every movement of a period reads pages until `complete`, and treats any
/// other answer as partial (`readAllAtlasMovements` does this).
public struct AtlasMovements: Codable, Equatable, Sendable {
    public let walletAddress: String
    public let movements: [AtlasMovement]
    public let historyReadAt: String?
    public let current: Bool
    public let more: Bool?
    public let account: String?
    public let nextCursor: String?
    public let complete: Bool
}

/// A first deposit from another chain: `amount` is USDT in the source
/// chain's precision.
public struct AtlasDepositRouteRequest: Codable, Equatable, Sendable {
    public let sourceChain: String
    public let sourceWallet: String
    public let amount: String
    public init(sourceChain: String, sourceWallet: String, amount: String) {
        self.sourceChain = sourceChain; self.sourceWallet = sourceWallet; self.amount = amount
    }
}

public struct AtlasDepositRoute: Codable, Equatable, Sendable {
    public struct NetworkFee: Codable, Equatable, Sendable {
        public let amount: String
        public let currency: String
    }
    public let quoteId: String
    public let route: String?
    public let sourceChain: String?
    public let chainId: String?
    public let sourceToken: String?
    public let sourceWallet: String?
    /// The ATLAS wallet the money goes to.
    public let wallet: String
    public let amount: String?
    public let receiveAmount: String?
    public let receiveMinimum: String?
    public let feeUsd: String?
    public let networkFee: NetworkFee?
    /// Present when this deposit opens the wallet: the owner checks and
    /// signs it, and submit takes the signature.
    public let enableTrading: PreparedAtlasWalletAction?
}

/// One transaction the outside wallet sends, in order. `value` is in the
/// chain's smallest native unit.
public struct AtlasDepositTransaction: Codable, Equatable, Sendable {
    public let kind: String
    public let chainId: String
    public let from: String?
    public let to: String?
    public let value: String?
    public let data: String?
    public let spender: String?
    public let allowance: String?
}

public struct AtlasDepositSteps: Codable, Equatable, Sendable {
    public let quoteId: String
    public let chainId: String
    public let sourceWallet: String?
    public let transactions: [AtlasDepositTransaction]
}

extension Arca {
    static func atlasWalletPath(_ address: String, _ suffix: String = "") throws -> String {
        guard address.count == 42, address.hasPrefix("0x"), address.dropFirst(2).allSatisfy(\.isHexDigit) else {
            throw ArcaError.validation(message: "An ATLAS wallet address is a 0x-prefixed 20-byte hex address", errorId: nil)
        }
        return "/atlas/wallets/\(address.lowercased())\(suffix)"
    }

    /// The user's ATLAS wallet on GLL mainnet: its state, terms, Cash and
    /// trading accounts. `state` `unavailable` means the venue did not
    /// answer, never that the wallet is absent.
    public func getAtlasWallet(address: String) async throws -> AtlasWallet {
        try await client.get(try Self.atlasWalletPath(address), query: ["realmId": realm])
    }

    /// Prepares the wallet-scope owner action (`enableTrading`). Show the
    /// request's statements and `notice`, then have the owner's ATLAS wallet
    /// sign `typedData` and relay it with `submitAtlasWalletAction`. A
    /// transfer between the wallet's accounts is a move (`quoteFundingV9Move`).
    public func prepareAtlasWalletAction(address: String, action: String = "enableTrading") async throws -> PreparedAtlasWalletAction {
        guard action == "enableTrading" else { throw ArcaError.validation(message: "The wallet-scope action is enableTrading", errorId: nil) }
        struct Body: Encodable { let action: String }
        let out: PreparedAtlasWalletAction = try await client.postOnce(try Self.atlasWalletPath(address, "/prepare"),
                                                                   query: ["realmId": realm], body: Body(action: action))
        guard case .object(let request) = out.request, request["action"] == .string(action) else {
            throw ArcaError.validation(message: "The prepared ATLAS action differs from the one requested", errorId: nil)
        }
        return out
    }

    /// Relays the owner's signature of a prepared wallet action, once.
    /// Recover an unknown answer by reading the wallet, never by preparing
    /// again automatically.
    public func submitAtlasWalletAction(address: String, request: JSONValue, signature: String) async throws -> AtlasWalletResult {
        guard !signature.isEmpty else { throw ArcaError.validation(message: "The owner signature is required", errorId: nil) }
        struct Body: Encodable { let request: JSONValue; let signature: String }
        return try await client.postOnce(try Self.atlasWalletPath(address, "/submit"),
                                         query: ["realmId": realm],
                                         body: Body(request: request, signature: signature))
    }

    /// One transfer of the wallet, read from the venue again.
    public func getAtlasTransfer(address: String, transferId: String) async throws -> AtlasTransfer {
        guard !transferId.isEmpty, transferId != ".", transferId != "..", !transferId.contains(where: { "/\\?#%".contains($0) || $0.isWhitespace }) else {
            throw ArcaError.validation(message: "A transfer ID is required, without path characters", errorId: nil)
        }
        return try await client.get(try Self.atlasWalletPath(address, "/transfers/\(transferId)"), query: ["realmId": realm])
    }

    /// One page of the wallet's movements, newest first, after Arca reads the
    /// venue's transfer history. An answer that is not `complete` is
    /// partial: pass its `nextCursor` for the next page, or use
    /// `readAllAtlasMovements`.
    public func listAtlasMovements(address: String, query: AtlasMovementQuery = AtlasMovementQuery()) async throws -> AtlasMovements {
        var params = try query.query()
        params["realmId"] = realm
        return try await client.get(try Self.atlasWalletPath(address, "/movements"), query: params)
    }

    /// Every movement in the query's window, page by page. `complete` is true
    /// only when the last page was; a period's statement treats false as
    /// partial. Stops after `maxPages`.
    public func readAllAtlasMovements(address: String, query: AtlasMovementQuery = AtlasMovementQuery(),
                                      maxPages: Int = 100) async throws -> (movements: [AtlasMovement], complete: Bool) {
        var q = query
        q.cursor = nil
        var all: [AtlasMovement] = []
        for _ in 0..<max(maxPages, 1) {
            let page = try await listAtlasMovements(address: address, query: q)
            all += page.movements
            guard let next = page.nextCursor, !next.isEmpty else { return (all, page.complete) }
            q.cursor = next
        }
        return (all, false)
    }

    /// Quotes a first deposit from another chain through LayerZero's
    /// transfer service. When the deposit opens the wallet the route carries
    /// `enableTrading`, which the owner checks and signs. Arca signs and
    /// sends nothing.
    public func prepareAtlasDepositRoute(address: String, request: AtlasDepositRouteRequest) async throws -> AtlasDepositRoute {
        guard !request.sourceChain.isEmpty, !request.sourceWallet.isEmpty, !request.amount.isEmpty else {
            throw ArcaError.validation(message: "sourceChain, sourceWallet and amount are required", errorId: nil)
        }
        return try await client.postOnce(try Self.atlasWalletPath(address, "/deposit-route/prepare"),
                                         query: ["realmId": realm], body: request)
    }

    /// The transactions the outside wallet sends, in order, all on
    /// `chainId`. Submitting the same body again answers the same
    /// transactions. Never send them a second time because the money has
    /// not shown yet. `request` and `signature` go together, exactly when
    /// the route carried `enableTrading`.
    public func submitAtlasDepositRoute(address: String, quoteId: String, request: JSONValue? = nil, signature: String? = nil) async throws -> AtlasDepositSteps {
        guard !quoteId.isEmpty else { throw ArcaError.validation(message: "quoteId is required", errorId: nil) }
        guard (request == nil) == (signature ?? "").isEmpty else { throw ArcaError.validation(message: "request and signature go together", errorId: nil) }
        struct Body: Encodable { let quoteId: String; let request: JSONValue?; let signature: String? }
        let out: AtlasDepositSteps = try await client.postOnce(try Self.atlasWalletPath(address, "/deposit-route/submit"),
                                         query: ["realmId": realm],
                                                               body: Body(quoteId: quoteId, request: request, signature: signature))
        guard out.quoteId == quoteId else { throw ArcaError.validation(message: "The deposit steps answer another quote", errorId: nil) }
        return out
    }
}

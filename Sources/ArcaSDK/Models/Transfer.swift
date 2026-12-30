import Foundation

// MARK: - Transfer

public struct TransferFee: Codable, Sendable {
    public let amount: String
    public let denomination: String
}

public struct TransferResponse: Codable, Sendable, OperationResponse {
    public let operation: Operation
    public let fee: TransferFee?

    public func withOperation(_ op: Operation) -> Self {
        .init(operation: op, fee: fee)
    }
}

// MARK: - Fund Account

public struct FundAccountResponse: Codable, Sendable, OperationResponse {
    public let operation: Operation
    public let poolAddress: String?
    public let tokenAddress: String?
    public let chain: String?
    public let expiresAt: String?
    /// The isolation boundary the deposit goes into.
    public let boundaryId: String?
    /// `keccak256(boundaryId)`: the `boundary` argument of the pool's deposit call.
    public let boundaryKey: String?
    /// The `ref` argument of the pool's deposit call. A live realm credits a
    /// deposit by this reference only: money sent without it, or by a plain
    /// token transfer, is credited to nobody.
    public let depositRef: String?
    /// The whole deposit call for the amount asked, in the shape this pool's
    /// contract takes. Approve `poolAddress` for the amount, then send this as
    /// the data of a transaction to `poolAddress`. `nil` when the platform pays
    /// itself (development realms).
    public let depositData: String?

    public func withOperation(_ op: Operation) -> Self {
        .init(
            operation: op,
            poolAddress: poolAddress,
            tokenAddress: tokenAddress,
            chain: chain,
            expiresAt: expiresAt,
            boundaryId: boundaryId,
            boundaryKey: boundaryKey,
            depositRef: depositRef,
            depositData: depositData
        )
    }
}

// MARK: - Defund Account

public struct DefundAccountResponse: Codable, Sendable, OperationResponse {
    public let operation: Operation
    public let txHash: String?

    public func withOperation(_ op: Operation) -> Self {
        .init(operation: op, txHash: txHash)
    }
}

// MARK: - Nonce

public struct NonceResponse: Codable, Sendable {
    public let nonce: Int
    public let path: String
}

// MARK: - Snapshot

public struct CanonicalPosition: Codable, Sendable {
    public let id: PositionID
    public let realmId: RealmID
    public let arcaId: ObjectID
    public let market: String
    public let side: String
    public let size: String
    public let leverage: Int
    public let updatedAt: String
}

public struct SnapshotBalancesResponse: Codable, Sendable {
    public let realmId: String
    public let arcaId: String
    public let asOf: String
    public let balances: [ArcaBalance]
    public let positions: [CanonicalPosition]

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        realmId = try container.decode(String.self, forKey: .realmId)
        arcaId = try container.decode(String.self, forKey: .arcaId)
        asOf = try container.decode(String.self, forKey: .asOf)
        balances = try container.decodeIfPresent([ArcaBalance].self, forKey: .balances) ?? []
        positions = try container.decodeIfPresent([CanonicalPosition].self, forKey: .positions) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case realmId, arcaId, asOf, balances, positions
    }
}

import Foundation

/// An explicit end inside one recorded ATLAS wallet. Cash has no `arcaId`;
/// trading names an existing exchange object. This never selects a wallet.
public struct FundingMoveEndRef: Codable, Equatable, Sendable {
    public let venue: String
    public let kind: String
    public let walletAddress: String
    public let arcaId: String?
    public init(venue: String = "gll", kind: String, walletAddress: String, arcaId: String? = nil) {
        self.venue = venue; self.kind = kind; self.walletAddress = walletAddress; self.arcaId = arcaId
    }
}

public struct FundingMoveSetup: Codable, Equatable, Sendable {
    public let arcaPath: String
    public let ownerAddress: String
    public init(arcaPath: String, ownerAddress: String) { self.arcaPath = arcaPath; self.ownerAddress = ownerAddress }
}

/// Raw amounts are integer micro-USDC for legacy moves, micro-USDT for ATLAS.
/// Leave `amountRaw` absent for bounds. Explicit ends and legacy selectors
/// are mutually exclusive; the transport validates them before any HTTP call.
public struct FundingMoveQuoteRequest: Codable, Equatable, Sendable {
    public var realmId: String?
    public let fromArcaId: String?
    public let toArcaId: String?
    public let setup: FundingMoveSetup?
    public let recipient: String?
    public let amountRaw: String?
    public let from: FundingMoveEndRef?
    public let to: FundingMoveEndRef?
    public init(fromArcaId: String? = nil, toArcaId: String? = nil, setup: FundingMoveSetup? = nil,
                recipient: String? = nil, amountRaw: String? = nil, from: FundingMoveEndRef? = nil, to: FundingMoveEndRef? = nil) {
        self.fromArcaId = fromArcaId; self.toArcaId = toArcaId; self.setup = setup; self.recipient = recipient
        self.amountRaw = amountRaw; self.from = from; self.to = to
    }
    func validate() throws {
        try FundingMoveValidation.ends(from: from, to: to, fromArcaId: fromArcaId, toArcaId: toArcaId, setup: setup, recipient: recipient)
    }
}

/// Admission repeats the reviewed terms. A request ID identifies one immutable
/// request; after uncertainty resolve that ID instead of replacing its payload.
public struct FundingMoveRequest: Codable, Equatable, Sendable {
    public var realmId: String?
    public let requestId: String
    public let fromArcaId: String?
    public let toArcaId: String?
    public let setup: FundingMoveSetup?
    public let recipient: String?
    public let amountRaw: String
    public let activationFeeRaw: String
    public let networkFeeRaw: String
    public let fromActivation: String
    public let toActivation: String
    public let quoteExpiresAt: Int64
    public let setupDeadline: Int64?
    public let from: FundingMoveEndRef?
    public let to: FundingMoveEndRef?
    public init(requestId: String, fromArcaId: String? = nil, toArcaId: String? = nil,
                setup: FundingMoveSetup? = nil, recipient: String? = nil, amountRaw: String,
                activationFeeRaw: String, networkFeeRaw: String, fromActivation: String, toActivation: String,
                quoteExpiresAt: Int64, setupDeadline: Int64? = nil, from: FundingMoveEndRef? = nil, to: FundingMoveEndRef? = nil) {
        self.requestId = requestId; self.fromArcaId = fromArcaId; self.toArcaId = toArcaId; self.setup = setup
        self.recipient = recipient; self.amountRaw = amountRaw; self.activationFeeRaw = activationFeeRaw
        self.networkFeeRaw = networkFeeRaw; self.fromActivation = fromActivation; self.toActivation = toActivation
        self.quoteExpiresAt = quoteExpiresAt; self.setupDeadline = setupDeadline; self.from = from; self.to = to
    }
    func validate() throws {
        guard FundingMoveValidation.requestID(requestId) else { throw FundingMoveValidation.invalid }
        try FundingMoveValidation.ends(from: from, to: to, fromArcaId: fromArcaId, toArcaId: toArcaId, setup: setup, recipient: recipient)
        if from != nil, setupDeadline != nil { throw FundingMoveValidation.invalid }
    }
}

public struct FundingMoveSide: Codable, Equatable, Sendable {
    public let kind: String
    public let arcaId: String
    public let arcaPath: String
    public let boundaryId: String
    public let accountAddress: String
    public let venue: String?
}

public struct FundingMoveRefusal: Codable, Equatable, Sendable {
    public let code: String
    public let message: String
}

/// Keep every reviewed amount as a string. Fees are maximum allowances on
/// Hyperliquid; ATLAS moves have zero fees and identical debit/arrival amounts.
public struct FundingMoveQuote: Codable, Equatable, Sendable {
    public let route: String
    public let from: FundingMoveSide
    public let to: FundingMoveSide
    public let amountRaw: String
    public let activationFeeRaw: String
    public let networkFeeRaw: String
    public let arrivesRaw: String
    public let debitRaw: String
    public let minimumRaw: String
    public let maxRaw: String
    public let fromActivation: String
    public let toActivation: String
    public let fromActivationAfter: String
    public let toActivationAfter: String
    public let requiresSetup: Bool
    public let expiresAt: Int64
    public let refusal: FundingMoveRefusal?
    public let currency: String?
    public let deferredActivationFeeRaw: String?
    public let deferredActivationFeeState: String?
    public let deferredActivationFeeTrigger: String?

    /// Copies a reviewed legacy quote. ATLAS needs `atlasRequest` and the
    /// caller's recorded wallet; two trading subaccounts cannot reveal it.
    public func request(requestId: String, setup: FundingMoveSetup? = nil, setupDeadline: Int64? = nil) throws -> FundingMoveRequest {
        guard refusal == nil, currency == nil || currency == "USDC",
              from.venue == nil || from.venue == "" || from.venue == "hl",
              to.venue == nil || to.venue == "" || to.venue == "hl",
              !from.arcaId.isEmpty, requiresSetup == (setup != nil),
              ["cash_to_trading", "trading_to_cash", "trading_to_trading", "trading_to_external"].contains(route) else {
            throw FundingMoveValidation.invalid
        }
        let external = route == "trading_to_external"
        let result = FundingMoveRequest(requestId: requestId, fromArcaId: from.arcaId,
            toArcaId: requiresSetup || external ? nil : to.arcaId, setup: setup,
            recipient: external ? to.accountAddress : nil, amountRaw: amountRaw,
            activationFeeRaw: activationFeeRaw, networkFeeRaw: networkFeeRaw,
            fromActivation: fromActivation, toActivation: toActivation, quoteExpiresAt: expiresAt, setupDeadline: setupDeadline)
        try result.validate()
        return result
    }

    /// The wallet must come from the owner's recorded ATLAS identity, never
    /// from a trading account's address. This validates scope and reviewed
    /// fields, not balances or authorization; admission remains Arca's decision.
    public func atlasRequest(requestId: String, walletAddress: String) throws -> FundingMoveRequest {
        guard let wallet = FundingMoveValidation.address(walletAddress), currency == "USDT", refusal == nil,
              from.venue == "gll", to.venue == "gll", !requiresSetup,
              activationFeeRaw == "0", networkFeeRaw == "0", fromActivation.isEmpty, toActivation.isEmpty,
              fromActivationAfter.isEmpty, toActivationAfter.isEmpty,
              deferredActivationFeeRaw == nil || deferredActivationFeeRaw == "" || deferredActivationFeeRaw == "0",
              deferredActivationFeeState == nil || deferredActivationFeeState == "",
              deferredActivationFeeTrigger == nil || deferredActivationFeeTrigger == "",
              FundingMoveValidation.raw(amountRaw), amountRaw != "0",
              FundingMoveValidation.raw(minimumRaw), FundingMoveValidation.raw(maxRaw),
              FundingMoveValidation.lessThanOrEqual(minimumRaw, amountRaw), FundingMoveValidation.lessThanOrEqual(amountRaw, maxRaw),
              debitRaw == amountRaw, arrivesRaw == amountRaw,
              expiresAt > 0 else { throw FundingMoveValidation.invalid }
        func ref(_ side: FundingMoveSide) throws -> FundingMoveEndRef {
            guard side.boundaryId.isEmpty, FundingMoveValidation.path(side.arcaPath),
                  let address = FundingMoveValidation.address(side.accountAddress) else { throw FundingMoveValidation.invalid }
            switch side.kind {
            case "cash":
                // The quote may name the Cash ledger object. The request
                // identifies Cash by its recorded wallet and omits that ID.
                guard address == wallet else { throw FundingMoveValidation.invalid }
                return FundingMoveEndRef(kind: "cash", walletAddress: wallet)
            case "trading":
                guard !side.arcaId.isEmpty, side.arcaId == side.arcaId.trimmingCharacters(in: .whitespacesAndNewlines), address != wallet else { throw FundingMoveValidation.invalid }
                return FundingMoveEndRef(kind: "trading", walletAddress: wallet, arcaId: side.arcaId)
            default: throw FundingMoveValidation.invalid
            }
        }
        let source = try ref(from), destination = try ref(to)
        guard route == "\(source.kind)_to_\(destination.kind)", from.arcaPath != to.arcaPath,
              from.accountAddress.lowercased() != to.accountAddress.lowercased() else { throw FundingMoveValidation.invalid }
        let result = FundingMoveRequest(requestId: requestId, amountRaw: amountRaw,
            activationFeeRaw: activationFeeRaw, networkFeeRaw: networkFeeRaw,
            fromActivation: fromActivation, toActivation: toActivation, quoteExpiresAt: expiresAt, from: source, to: destination)
        try result.validate()
        return result
    }
}

/// The exact typed document and request echo to verify before the user signs.
/// Reading or admitting a move never invokes a signing provider.
public struct AtlasOwnerAction: Codable, Equatable, Sendable {
    public let request: JSONValue
    public let typedData: JSONValue
    public let notice: String?
}

public struct AtlasMoveEnd: Codable, Equatable, Sendable {
    public let kind: String
    public let arcaId: String?
    public let arcaPath: String?
    public let address: String?
}

public struct AtlasMoveState: Codable, Equatable, Sendable {
    public let venue: String
    public let wallet: String
    public let currency: String
    public let kind: String
    public let origin: String
    public let from: AtlasMoveEnd
    public let to: AtlasMoveEnd
    public let amount: String
    public let movementId: String?
    public let expiresAt: Int64?
    public let signed: Bool
    public let submittedAt: String?
    public let bookedAt: String?
    public let venueCode: Int?
    public let zone: UInt32?
    public let receiver: String?
    public let boundaryId: String?
}

public struct FundingMoveState: Codable, Equatable, Sendable {
    public let route: String
    /// Full engine account records; for ATLAS use `atlas.from`/`atlas.to`.
    public let from: JSONValue?
    public let to: JSONValue?
    public let amountRaw: String
    public let activationFeeRaw: String?
    public let networkFeeRaw: String?
    public let debitRaw: String
    public let actualDebitRaw: String?
    public let actualNetworkFeeRaw: String?
    public let fromActivation: String?
    public let toActivation: String?
    public let fromActivationAfter: String?
    public let toActivationAfter: String?
    public let ref: String?
    public let steps: [WalletMoveStep]?
    public let debitBooked: Bool
    public let creditBooked: Bool
    public let setupOperationId: String?
    public let setupDeadline: Int64?
    public let consent: WalletMoveConsent?
    public let deferredActivationFeeRaw: String?
    public let deferredActivationFeeState: String?
    public let deferredActivationFeeTrigger: String?
    public let atlas: AtlasMoveState?
}

/// The funding engine's public operation, distinct from the wallet's legacy
/// USDC projection. A venue booking is not completion: both ledger ends must
/// be booked and the operation must report `completed` / `succeeded`.
public struct FundingMoveOperation: Codable, Equatable, Sendable, Identifiable {
    public var id: String { operationId }
    public let operationId: String
    public let proposalId: String?
    public let arcaId: String?
    public let boundaryId: String?
    public let kind: String
    public let stage: String
    public let status: String
    public let safeToReviewAgain: Bool?
    public let amount: String?
    public let activationFee: String?
    public let expectedCredit: String?
    public let sourceAddress: String?
    public let target: JSONValue?
    public let allConsentsAccepted: Bool?
    public let requirements: [WalletFundingRequirement]?
    public let setupState: String?
    public let feePayments: JSONValue?
    public let sourceDebitEvidence: JSONValue?
    public let settlement: JSONValue?
    public let txHash: String?
    public let error: String?
    public let attention: String?
    public let createdAt: String?
    public let move: FundingMoveState?
    public let origin: String?
    public let covers: [String]?
    public let sweepOperationId: String?
    public let source: JSONValue?
    public let arrival: JSONValue?
    public let expiresAt: Int64?
    public let intentId: String?
    public let assurance: String?
    public let references: JSONValue?
    public let expects: [String]?
    public let mergedInto: String?
    public let revivedBy: String?
    public let depositAddressId: String?
    public let finishedAt: String?
}

public struct FundingMoveAdmission: Codable, Equatable, Sendable {
    public let operation: FundingMoveOperation
    /// Legacy setup/consent proposal documents are preserved verbatim.
    public let setup: JSONValue?
    public let consent: JSONValue?
    public let ownerAction: AtlasOwnerAction?
}

public struct FundingMoveResolution: Codable, Equatable, Sendable {
    /// `accepted`, `retired`, or `absent`. Absence never proves no admission.
    public let status: String
    public let requestId: String
    public let operationId: String
    public let admission: FundingMoveAdmission?

    func validate(requestId: String, retirement: Bool = false) throws {
        guard self.requestId == requestId, !operationId.isEmpty else { throw FundingMoveValidation.invalid }
        switch status {
        case "accepted": guard admission?.operation.operationId == operationId else { throw FundingMoveValidation.invalid }
        case "retired": guard admission == nil else { throw FundingMoveValidation.invalid }
        case "absent": guard !retirement, admission == nil else { throw FundingMoveValidation.invalid }
        default: throw FundingMoveValidation.invalid
        }
    }
}

enum FundingMoveValidation {
    static var invalid: ArcaError { .validation(message: "Invalid or mismatched funding move scope or reviewed terms", errorId: nil) }
    static func address(_ value: String) -> String? {
        let lower = value.lowercased()
        guard lower.count == 42, lower.hasPrefix("0x"), lower.dropFirst(2).utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              lower.dropFirst(2).contains(where: { $0 != "0" }) else { return nil }
        return lower
    }
    static func requestID(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 100
    }
    static func raw(_ value: String) -> Bool {
        let maximum = "57896044618658097711785492504343953926634992332820282019728792003956564819967"
        return !value.isEmpty && value.utf8.count <= maximum.count &&
            value.utf8.allSatisfy { (48...57).contains($0) } &&
            (value == "0" || !value.hasPrefix("0")) && lessThanOrEqual(value, maximum)
    }
    // Call only after checking canonical nonnegative integer syntax. Length
    // and lexical order preserve all 255 bits without floating-point loss.
    static func lessThanOrEqual(_ lhs: String, _ rhs: String) -> Bool {
        lhs.count == rhs.count ? lhs <= rhs : lhs.count < rhs.count
    }
    static func path(_ value: String) -> Bool {
        value.hasPrefix("/") && !value.hasSuffix("/") && !value.contains("//") && !value.contains("*") &&
            !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
            !value.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
    }
    static func ends(from: FundingMoveEndRef?, to: FundingMoveEndRef?, fromArcaId: String?, toArcaId: String?, setup: FundingMoveSetup?, recipient: String?) throws {
        guard from != nil || to != nil else {
            guard let fromArcaId, !fromArcaId.isEmpty,
                  [toArcaId != nil, setup != nil, recipient != nil].filter({ $0 }).count == 1,
                  toArcaId == nil || (!toArcaId!.isEmpty && toArcaId != fromArcaId) else { throw invalid }
            return
        }
        guard let from, let to, fromArcaId == nil, toArcaId == nil, setup == nil, recipient == nil,
              from.venue == "gll", to.venue == "gll", let wallet = address(from.walletAddress), address(to.walletAddress) == wallet else { throw invalid }
        for end in [from, to] {
            switch end.kind {
            case "cash": guard end.arcaId == nil else { throw invalid }
            case "trading": guard let id = end.arcaId, !id.isEmpty, id == id.trimmingCharacters(in: .whitespacesAndNewlines) else { throw invalid }
            default: throw invalid
            }
        }
        guard from.kind != to.kind || from.arcaId != to.arcaId else { throw invalid }
    }
}

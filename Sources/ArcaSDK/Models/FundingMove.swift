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
    /// On a leg of a move between any two ends: present on an `atlas_transfer`
    /// Arca relays (verify the pair as for any ATLAS move) and on Enable
    /// Trading, `.null` otherwise.
    public let request: JSONValue
    public let typedData: JSONValue
    public let notice: String?
    /// The leg of a move between any two ends (moves contract revision 11)
    /// this signature answers; `nil` on the other moves. Its `typedData` is
    /// what that leg's signer signs: a V9 Move, the transfer service's
    /// SendAsset, or an ATLAS transfer. Answer with `submitFundingV9MoveLegSignature`.
    public let legIndex: Int?
    /// On a leg's owner action: that leg's expected document from the quote
    /// (check it with `FundingAnyMoveQuote.check(_:)`).
    public let expect: FundingMoveLegExpect?
    /// On a leg's owner action: what is signed (`v9_move`,
    /// `hypercore_send_asset`, `atlas_transfer`, or `atlas_enable_trading`, a
    /// new ATLAS wallet's Enable Trading on the same leg, with `request` and
    /// no `expect`).
    public let document: String?
    /// On a leg's owner action: the Unix second after which Arca no longer
    /// accepts the signature (409 `ATLAS_REQUEST_STALE`; read the move again).
    public let expiresAt: Int64?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        request = try c.decodeIfPresent(JSONValue.self, forKey: .request) ?? .null
        typedData = try c.decodeIfPresent(JSONValue.self, forKey: .typedData) ?? .null
        notice = try c.decodeIfPresent(String.self, forKey: .notice)
        legIndex = try c.decodeIfPresent(Int.self, forKey: .legIndex)
        expect = try c.decodeIfPresent(FundingMoveLegExpect.self, forKey: .expect)
        document = try c.decodeIfPresent(String.self, forKey: .document)
        expiresAt = try c.decodeIfPresent(Int64.self, forKey: .expiresAt)
    }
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
    /// A move between any two ends (moves contract revision 11) carries these
    /// instead of `route` (then `""`), the activation fields and `steps`. Its
    /// `from` and `to` are end objects (`{kind, venue, arcaId}`); read them
    /// with `fromEnd` and `toEnd`. `legs` lists its steps in order; `restsIn`
    /// is set once it is stopped.
    public let fee: FundingMoveFee?
    public let typicalSeconds: Int64?
    public let maxSeconds: Int64?
    public let legs: [FundingMoveLeg]?
    public let restsIn: FundingMoveRestsIn?
    /// On a Move back: the stopped move it moves back.
    public let backOf: String?
    /// On a stopped move once it was moved back: the move that did.
    public let movedBackBy: String?
    /// What a stopped move that has not been moved back offers: `finish`
    /// (`finishFundingV9Move`) and `move_back` (a new move with `backOf`).
    /// `["finish"]` alone while the money rests in the owner's own HyperCore
    /// address. `nil` when absent: the move offers nothing, never both. Treat
    /// a value you do not know as not offered.
    public let offers: [String]?
    /// On a stopped move that is over: it failed, with what it did not deliver
    /// in the Cash it started from. `nil` otherwise.
    public let ending: FundingMoveEnding?
    /// On a completed move: what the destination received, `amountRaw` or up
    /// to 1% less when the transfer service delivered short. Show it.
    public let deliveredRaw: String?

    /// A move between any two ends' source and destination, `nil` on the other moves.
    public var fromEnd: FundingMoveEnd? { FundingMoveEnd(from) }
    public var toEnd: FundingMoveEnd? { FundingMoveEnd(to) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        route = try c.decodeIfPresent(String.self, forKey: .route) ?? ""
        from = try c.decodeIfPresent(JSONValue.self, forKey: .from)
        to = try c.decodeIfPresent(JSONValue.self, forKey: .to)
        amountRaw = try c.decodeIfPresent(String.self, forKey: .amountRaw) ?? ""
        activationFeeRaw = try c.decodeIfPresent(String.self, forKey: .activationFeeRaw)
        networkFeeRaw = try c.decodeIfPresent(String.self, forKey: .networkFeeRaw)
        debitRaw = try c.decodeIfPresent(String.self, forKey: .debitRaw) ?? ""
        actualDebitRaw = try c.decodeIfPresent(String.self, forKey: .actualDebitRaw)
        actualNetworkFeeRaw = try c.decodeIfPresent(String.self, forKey: .actualNetworkFeeRaw)
        fromActivation = try c.decodeIfPresent(String.self, forKey: .fromActivation)
        toActivation = try c.decodeIfPresent(String.self, forKey: .toActivation)
        fromActivationAfter = try c.decodeIfPresent(String.self, forKey: .fromActivationAfter)
        toActivationAfter = try c.decodeIfPresent(String.self, forKey: .toActivationAfter)
        ref = try c.decodeIfPresent(String.self, forKey: .ref)
        steps = try c.decodeIfPresent([WalletMoveStep].self, forKey: .steps)
        debitBooked = try c.decodeIfPresent(Bool.self, forKey: .debitBooked) ?? false
        creditBooked = try c.decodeIfPresent(Bool.self, forKey: .creditBooked) ?? false
        setupOperationId = try c.decodeIfPresent(String.self, forKey: .setupOperationId)
        setupDeadline = try c.decodeIfPresent(Int64.self, forKey: .setupDeadline)
        consent = try c.decodeIfPresent(WalletMoveConsent.self, forKey: .consent)
        deferredActivationFeeRaw = try c.decodeIfPresent(String.self, forKey: .deferredActivationFeeRaw)
        deferredActivationFeeState = try c.decodeIfPresent(String.self, forKey: .deferredActivationFeeState)
        deferredActivationFeeTrigger = try c.decodeIfPresent(String.self, forKey: .deferredActivationFeeTrigger)
        atlas = try c.decodeIfPresent(AtlasMoveState.self, forKey: .atlas)
        fee = try c.decodeIfPresent(FundingMoveFee.self, forKey: .fee)
        typicalSeconds = try c.decodeIfPresent(Int64.self, forKey: .typicalSeconds)
        maxSeconds = try c.decodeIfPresent(Int64.self, forKey: .maxSeconds)
        legs = try c.decodeIfPresent([FundingMoveLeg].self, forKey: .legs)
        restsIn = try c.decodeIfPresent(FundingMoveRestsIn.self, forKey: .restsIn)
        backOf = try c.decodeIfPresent(String.self, forKey: .backOf)
        movedBackBy = try c.decodeIfPresent(String.self, forKey: .movedBackBy)
        offers = try c.decodeIfPresent([String].self, forKey: .offers)
        ending = try c.decodeIfPresent(FundingMoveEnding.self, forKey: .ending)
        deliveredRaw = try c.decodeIfPresent(String.self, forKey: .deliveredRaw)
    }
}

/// How a stopped move failed: `failed` when nothing was delivered,
/// `failed_partial` when part was and stays. It did not arrive, so never show
/// it as done. `remainderRaw` is what did not arrive; `retry` says it is enough
/// for a new move of that amount, with a fresh quote.
public struct FundingMoveEnding: Codable, Equatable, Sendable {
    public let kind: String
    public let deliveredRaw: String
    public let remainderRaw: String
    public let retry: Bool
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
    /// Sum of two canonical nonnegative integer strings (checked with `raw`).
    static func add(_ lhs: String, _ rhs: String) -> String? {
        let a = Array(lhs.utf8.reversed()), b = Array(rhs.utf8.reversed())
        var out: [UInt8] = [], carry = 0
        for i in 0..<max(a.count, b.count) {
            let d = (i < a.count ? Int(a[i]) - 48 : 0) + (i < b.count ? Int(b[i]) - 48 : 0) + carry
            out.append(UInt8(d % 10 + 48)); carry = d / 10
        }
        if carry > 0 { out.append(UInt8(carry + 48)) }
        return String(bytes: out.reversed(), encoding: .ascii)
    }
    /// `lhs - rhs` for canonical nonnegative integer strings with `rhs ≤ lhs`.
    static func subtract(_ lhs: String, _ rhs: String) -> String? {
        guard lessThanOrEqual(rhs, lhs) else { return nil }
        let a = Array(lhs.utf8.reversed()), b = Array(rhs.utf8.reversed())
        var out: [UInt8] = [], borrow = 0
        for i in 0..<a.count {
            var d = Int(a[i]) - 48 - (i < b.count ? Int(b[i]) - 48 : 0) - borrow
            borrow = d < 0 ? 1 : 0; if d < 0 { d += 10 }
            out.append(UInt8(d + 48))
        }
        while out.count > 1, out.last == 48 { out.removeLast() }
        return String(bytes: out.reversed(), encoding: .ascii)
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

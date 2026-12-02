import Foundation

// Moves between any two ends (moves contract revision 11). The user moves
// money from anywhere to anywhere: Cash, any Hyperliquid account, any ATLAS
// account. Each is one move, with one receipt, one fee and one time; Arca plans
// the legs, and the app never sees a crossing or a route between the two Cash
// sides. Behind a realm flag that starts off.

/// One end of a move between any two ends. Cash names nothing: it is the
/// user's one Cash, wherever Arca holds it. A trading end names its venue
/// (`hyperliquid` or `gll`, ATLAS) and the account's object id.
public struct FundingMoveEnd: Codable, Equatable, Hashable, Sendable {
    public let kind: String
    public let venue: String?
    public let arcaId: String?

    /// The user's one Cash.
    public static let cash = FundingMoveEnd(kind: "cash", venue: nil, arcaId: nil)
    /// A trading account: venue `hyperliquid` or `gll`.
    public static func trading(venue: String, arcaId: String) -> FundingMoveEnd {
        FundingMoveEnd(kind: "trading", venue: venue, arcaId: arcaId)
    }
    public static let venueHyperliquid = "hyperliquid"
    public static let venueAtlas = "gll"

    init(kind: String, venue: String?, arcaId: String?) { self.kind = kind; self.venue = venue; self.arcaId = arcaId }

    /// Reads an end object from a move's `from` or `to`; `nil` when it is not one.
    init?(_ value: JSONValue?) {
        guard case .object(let o)? = value, case .string(let kind)? = o["kind"] else { return nil }
        func string(_ key: String) -> String? { if case .string(let s)? = o[key] { return s }; return nil }
        let end = FundingMoveEnd(kind: kind, venue: string("venue"), arcaId: string("arcaId"))
        guard end.isValid else { return nil }
        self = end
    }

    var isValid: Bool {
        switch kind {
        case "cash": return venue == nil && arcaId == nil
        case "trading":
            guard let venue, let arcaId else { return false }
            return (venue == Self.venueHyperliquid || venue == Self.venueAtlas) && !arcaId.isEmpty &&
                arcaId == arcaId.trimmingCharacters(in: .whitespacesAndNewlines)
        default: return false
        }
    }

    static func validate(from: FundingMoveEnd, to: FundingMoveEnd) throws {
        // The two ends differ, and Cash to Cash is not a move.
        guard from.isValid, to.isValid, from != to else { throw FundingMoveValidation.invalid }
    }
}

/// The one fee, in micro-USD: every cost the user pays, summed. Never
/// negative. `oneTimeSetupRaw` is the part that is a one-time setup
/// (HyperCore's 1 USDC account activation on an address's first send), shown
/// on its own line; `"0"` when none. A field an older server omits reads as `""`.
/// `allowanceRaw`, on a quote that pays the transfer service's solver, is the
/// part that is not a cost: what the solver is sent above the price read for
/// the quote. The solver delivers for it, and what arrives above the amount
/// stays with the user at the destination. Nil when the move pays no solver.
public struct FundingMoveFee: Codable, Equatable, Sendable {
    public let amountRaw: String
    public let oneTimeSetupRaw: String
    public let allowanceRaw: String?
    public init(amountRaw: String, oneTimeSetupRaw: String, allowanceRaw: String? = nil) {
        self.amountRaw = amountRaw; self.oneTimeSetupRaw = oneTimeSetupRaw; self.allowanceRaw = allowanceRaw
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        amountRaw = try c.decodeIfPresent(String.self, forKey: .amountRaw) ?? ""
        oneTimeSetupRaw = try c.decodeIfPresent(String.self, forKey: .oneTimeSetupRaw) ?? ""
        allowanceRaw = try c.decodeIfPresent(String.self, forKey: .allowanceRaw)
    }
}

/// `amountRaw` is micro-USD, what the destination receives. `debitRaw`, in
/// its place, is what leaves the source with the fees: the quote then answers
/// the `amountRaw` that arrives for it, and its `debitRaw` is the one asked (a
/// few units under when a solver's price cannot meet it exactly, never over).
/// Give one of the two.
public struct FundingAnyMoveQuoteRequest: Encodable, Equatable, Sendable {
    public let from: FundingMoveEnd
    public let to: FundingMoveEnd
    public let amountRaw: String?
    public let debitRaw: String?
    public init(from: FundingMoveEnd, to: FundingMoveEnd, amountRaw: String? = nil, debitRaw: String? = nil) {
        self.from = from; self.to = to; self.amountRaw = amountRaw; self.debitRaw = debitRaw
    }
}

/// The price of a move between any two ends. Before the user confirms, show
/// the amount, the fee (with `fee.oneTimeSetupRaw` on its own line when it is
/// not `"0"`), the time, and `signatures`, how many signatures the user gives
/// over the whole move. `debitRaw` is what leaves the source: `amountRaw +
/// fee.amountRaw`. A field an older server omits reads as `""` or 0.
public struct FundingAnyMoveQuote: Codable, Equatable, Sendable {
    /// Exactly what the destination receives when Arca's own transfer ends the
    /// move; at least this when a solver's delivery ends it (ATLAS to a
    /// Hyperliquid account), which then delivers up to `expectedRaw`.
    public let amountRaw: String
    /// What the destination is expected to receive; equals `amountRaw` when
    /// Arca's own transfer ends the move. `""` from an older server.
    public let expectedRaw: String
    public let currency: String
    public let fee: FundingMoveFee
    public let debitRaw: String
    public let typicalSeconds: Int64
    public let maxSeconds: Int64
    public let signatures: Int
    public let minimumRaw: String
    public let maxRaw: String
    /// The most that can leave the source now, fees included: the upper bound
    /// of a request's `debitRaw`, and a Max that takes the fees from what is
    /// sent. `""` from an older server.
    public let maxDebitRaw: String
    /// Why `maxDebitRaw` is less than the source holds, beyond the move's own
    /// costs: `FundingAnyMoveQuote.cashPartUnreachable` when a part of Cash
    /// cannot reach this destination yet (the HyperEVM part into an ATLAS
    /// account until the transit route serves the wallet, or on a route that
    /// crosses, the other part while it holds less than 1 USDT). `""` when
    /// all of it can go. An app says so beside its Max.
    public let maxReason: String
    public let expiresAt: Int64
    /// The move's steps in order; `check()` checks them.
    public let legs: [FundingMoveQuoteLeg]

    public static let cashPartUnreachable = "cash_part_unreachable"

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        amountRaw = try c.decodeIfPresent(String.self, forKey: .amountRaw) ?? ""
        expectedRaw = try c.decodeIfPresent(String.self, forKey: .expectedRaw) ?? ""
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? ""
        fee = try c.decodeIfPresent(FundingMoveFee.self, forKey: .fee) ?? FundingMoveFee(amountRaw: "", oneTimeSetupRaw: "")
        debitRaw = try c.decodeIfPresent(String.self, forKey: .debitRaw) ?? ""
        typicalSeconds = try c.decodeIfPresent(Int64.self, forKey: .typicalSeconds) ?? 0
        maxSeconds = try c.decodeIfPresent(Int64.self, forKey: .maxSeconds) ?? 0
        signatures = try c.decodeIfPresent(Int.self, forKey: .signatures) ?? 0
        minimumRaw = try c.decodeIfPresent(String.self, forKey: .minimumRaw) ?? ""
        maxRaw = try c.decodeIfPresent(String.self, forKey: .maxRaw) ?? ""
        maxDebitRaw = try c.decodeIfPresent(String.self, forKey: .maxDebitRaw) ?? ""
        maxReason = try c.decodeIfPresent(String.self, forKey: .maxReason) ?? ""
        expiresAt = try c.decodeIfPresent(Int64.self, forKey: .expiresAt) ?? 0
        legs = try c.decodeIfPresent([FundingMoveQuoteLeg].self, forKey: .legs) ?? []
    }

    /// Throws for a quote for a move from `from` that a signing app must not
    /// act on: no legs, legs out of order, an unknown signer, a signed leg with
    /// no `expect` or of an unknown kind, a `v9_move` leg whose `expect.from`
    /// is not the move's source (`arcaId` other than `from`'s, or no
    /// `localId`), an `expectedRaw` below `amountRaw`, a signature count
    /// (an `enableTradingFirst` leg counting twice) that is not the signed legs', a leg
    /// sending more than `debitRaw`, a SendAsset paying anyone but
    /// `FundingMoveQuoteLeg.solverAddress` or with an `expect.amountRaw` other
    /// than `sendRaw`, and, on every leg that pays the solver (the SendAsset,
    /// and an `atlas_transfer` to `FundingMoveQuoteLeg.atlasServiceAccount`), a
    /// `deliverRaw` above `amountRaw` or `sendRaw` outside `deliverRaw ≤
    /// sendRaw ≤ debitRaw − fee.oneTimeSetupRaw`. With no `deliverRaw` the leg
    /// must deliver `amountRaw` (a better price stays in Cash).
    public func check(from source: FundingMoveEnd) throws {
        let v = FundingMoveValidation.self
        guard v.raw(amountRaw), v.raw(debitRaw), v.raw(fee.oneTimeSetupRaw), v.lessThanOrEqual(fee.oneTimeSetupRaw, debitRaw),
              let available = v.subtract(debitRaw, fee.oneTimeSetupRaw), !legs.isEmpty,
              expectedRaw.isEmpty || (v.raw(expectedRaw) && v.lessThanOrEqual(amountRaw, expectedRaw)) else { throw FundingMoveValidation.invalid }
        var signed = 0
        for (i, leg) in legs.enumerated() {
            guard leg.index == i, v.raw(leg.sendRaw), v.lessThanOrEqual(leg.sendRaw, debitRaw) else { throw FundingMoveValidation.invalid }
            if leg.signer == "none" { continue }
            guard ["you", "your ATLAS wallet"].contains(leg.signer), let e = leg.expect, e.isValid else { throw FundingMoveValidation.invalid }
            signed += leg.enableTradingFirst ? 2 : 1
            if e.kind == "v9_move" {
                guard source.kind == "trading", let id = source.arcaId, !id.isEmpty, e.from.arcaId == id,
                      !e.from.localId.isEmpty else { throw FundingMoveValidation.invalid }
            }
            if e.kind == "hypercore_send_asset" {
                guard e.destination == FundingMoveQuoteLeg.solverAddress, e.amountRaw == leg.sendRaw else { throw FundingMoveValidation.invalid }
            }
            if e.kind == "hypercore_send_asset" || (e.kind == "atlas_transfer" && e.destination == FundingMoveQuoteLeg.atlasServiceAccount) {
                var deliver = amountRaw
                if let d = leg.deliverRaw, !d.isEmpty {
                    guard v.raw(d), v.lessThanOrEqual(d, amountRaw) else { throw FundingMoveValidation.invalid }
                    deliver = d
                }
                guard v.lessThanOrEqual(deliver, leg.sendRaw), v.lessThanOrEqual(leg.sendRaw, available) else { throw FundingMoveValidation.invalid }
            }
        }
        guard signed == signatures else { throw FundingMoveValidation.invalid }
    }

    /// Throws for an owner action that is not this reviewed quote's, for a
    /// move from `from`: no `legIndex`, a leg the quote does not sign, or an
    /// `expect` (its `from` included) that differs from that leg's other than
    /// by a lower `amountRaw` (after a short credit later legs move only what
    /// arrived, never more), a `document` other than that `expect`'s kind, or an `atlas_transfer` with
    /// no `request` (the transfer service submits it) paying anyone but
    /// `FundingMoveQuoteLeg.atlasServiceAccount`. An `atlas_enable_trading`
    /// action is accepted only on a leg marked `enableTradingFirst`, with
    /// `request` and `typedData`; check it with your existing Enable Trading
    /// check. Run it, then check `typedData` against `expect` (and an
    /// `atlas_transfer`'s `request` against `expect.from.address`) and your
    /// own pins, before asking the user to sign.
    public func check(_ action: AtlasOwnerAction, from source: FundingMoveEnd) throws {
        try check(from: source)
        func present(_ v: JSONValue) -> Bool {
            if case .null = v { return false }
            if case .object(let o) = v, o.isEmpty { return false }
            return true
        }
        guard let i = action.legIndex, legs.indices.contains(i) else { throw FundingMoveValidation.invalid }
        if action.document == "atlas_enable_trading" {
            guard legs[i].enableTradingFirst, present(action.request), present(action.typedData) else { throw FundingMoveValidation.invalid }
            return
        }
        guard let want = legs[i].expect, let got = action.expect, got.isAtMost(want), present(action.typedData),
              action.document == nil || action.document == want.kind else { throw FundingMoveValidation.invalid }
        if want.kind == "atlas_transfer", !present(action.request), want.destination != FundingMoveQuoteLeg.atlasServiceAccount {
            throw FundingMoveValidation.invalid
        }
    }

    /// Copies the reviewed terms into a request between the same two ends.
    /// Throws for a quote with no amount or fee, an amount outside its bounds,
    /// a debit that is not the amount plus the fee, a one-time setup larger
    /// than the fee, or no expiry.
    /// For a Move back, pass `backOf`, the stopped move's id.
    public func request(requestId: String, from: FundingMoveEnd, to: FundingMoveEnd, backOf: String? = nil) throws -> FundingAnyMoveRequest {
        let v = FundingMoveValidation.self
        guard v.requestID(requestId), expiresAt > 0,
              v.raw(amountRaw), amountRaw != "0", v.raw(fee.amountRaw), v.raw(fee.oneTimeSetupRaw), v.raw(debitRaw),
              v.raw(minimumRaw), v.raw(maxRaw),
              v.lessThanOrEqual(minimumRaw, amountRaw), v.lessThanOrEqual(amountRaw, maxRaw),
              v.lessThanOrEqual(fee.oneTimeSetupRaw, fee.amountRaw),
              let sum = FundingMoveValidation.add(amountRaw, fee.amountRaw), sum == debitRaw else { throw FundingMoveValidation.invalid }
        try FundingMoveEnd.validate(from: from, to: to)
        try check(from: from)
        return FundingAnyMoveRequest(requestId: requestId, from: from, to: to, amountRaw: amountRaw, feeRaw: fee.amountRaw,
            quoteExpiresAt: expiresAt, backOf: backOf, oneTimeSetupRaw: fee.oneTimeSetupRaw)
    }
}

/// Admits a reviewed quote: `feeRaw` and `quoteExpiresAt` echo its
/// `fee.amountRaw` and `expiresAt`. Keep `requestId` across a lost reply.
/// `oneTimeSetupRaw` echoes the quote's `fee.oneTimeSetupRaw`: with it, a
/// one-time setup paid since the review answers `V9_MOVE_QUOTE_CHANGED`
/// instead of a move whose legs are not the reviewed ones.
public struct FundingAnyMoveRequest: Encodable, Equatable, Sendable {
    public let requestId: String
    public let from: FundingMoveEnd
    public let to: FundingMoveEnd
    public let amountRaw: String
    public let feeRaw: String
    public let quoteExpiresAt: Int64
    /// Makes this move the Move back of a stopped move: `from` is where its
    /// money rests and `to` its source. A move is moved back once.
    public let backOf: String?
    public let oneTimeSetupRaw: String?
    public init(requestId: String, from: FundingMoveEnd, to: FundingMoveEnd, amountRaw: String, feeRaw: String, quoteExpiresAt: Int64, backOf: String? = nil,
                oneTimeSetupRaw: String? = nil) {
        self.requestId = requestId; self.from = from; self.to = to; self.amountRaw = amountRaw
        self.feeRaw = feeRaw; self.quoteExpiresAt = quoteExpiresAt; self.backOf = backOf
        self.oneTimeSetupRaw = oneTimeSetupRaw
    }
}

/// One leg of a quoted move. `sendRaw` is exactly what it moves out of its
/// source, micro-USD; for the leg that pays the transfer service's solver it
/// is exactly the SendAsset amount. `expect` is present on a leg someone signs.
public struct FundingMoveQuoteLeg: Codable, Equatable, Sendable {
    public let index: Int
    public let signer: String
    public let sendRaw: String
    public let expect: FundingMoveLegExpect?
    /// Present on a leg that pays the transfer service's solver (the
    /// SendAsset, and the ATLAS transfer to the service's account): what it
    /// must deliver, micro-USD. The whole `amountRaw`, or on Cash to a
    /// Hyperliquid account only the shortfall drawn from ATLAS.
    public let deliverRaw: String?
    /// A new ATLAS wallet signs the transfer service's Enable Trading on this
    /// leg before its SendAsset: two owner actions in turn on the same leg
    /// index, both counted in `signatures`.
    public let enableTradingFirst: Bool
    /// The transfer service's ATLAS account, the only recipient of an ATLAS
    /// transfer out of Main that the service submits itself (whose owner
    /// action has no `request`). Signing registry revision 7,
    /// `atlasServiceTransfers[].toAccounts`. Equal to the solver today but a
    /// separate pin, so the two can diverge.
    public static let atlasServiceAccount = "0xb070aee25ce435e3c6cbfd2376639f7e23358ecf"
    /// The transfer service's HyperCore solver, the only destination a
    /// `hypercore_send_asset` leg may pay (moves contract revision 11, read
    /// 2026-11-30). Arca pins it too; if it changes, both sides fail closed
    /// until a pin update ships.
    public static let solverAddress = "0xb070aee25ce435e3c6cbfd2376639f7e23358ecf"
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decodeIfPresent(Int.self, forKey: .index) ?? -1
        signer = try c.decodeIfPresent(String.self, forKey: .signer) ?? ""
        sendRaw = try c.decodeIfPresent(String.self, forKey: .sendRaw) ?? ""
        expect = try c.decodeIfPresent(FundingMoveLegExpect.self, forKey: .expect)
        enableTradingFirst = try c.decodeIfPresent(Bool.self, forKey: .enableTradingFirst) ?? false
        deliverRaw = try c.decodeIfPresent(String.self, forKey: .deliverRaw)
    }
}

/// What a signed leg's document must say. `kind` is `v9_move`,
/// `hypercore_send_asset` or `atlas_transfer`; `destination` is the address
/// it pays (lowercase); `amountRaw` is micro-USD (for the SendAsset, convert
/// it to the document's decimal amount before comparing).
public struct FundingMoveLegExpect: Codable, Equatable, Sendable {
    public let kind: String
    public let destination: String
    public let token: String
    public let amountRaw: String
    /// The source the user reviewed (all fields `""` when the server sends none).
    public let from: FundingMoveLegFrom
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        destination = try c.decodeIfPresent(String.self, forKey: .destination) ?? ""
        token = try c.decodeIfPresent(String.self, forKey: .token) ?? ""
        amountRaw = try c.decodeIfPresent(String.self, forKey: .amountRaw) ?? ""
        from = try c.decodeIfPresent(FundingMoveLegFrom.self, forKey: .from) ?? FundingMoveLegFrom()
    }
    /// Equal to `reviewed` except that `amountRaw` may be lower (not zero), never higher.
    func isAtMost(_ reviewed: FundingMoveLegExpect) -> Bool {
        let v = FundingMoveValidation.self
        return kind == reviewed.kind && destination == reviewed.destination && token == reviewed.token && from == reviewed.from &&
            v.raw(amountRaw) && amountRaw != "0" && v.raw(reviewed.amountRaw) && v.lessThanOrEqual(amountRaw, reviewed.amountRaw)
    }

    var isValid: Bool {
        ["v9_move", "hypercore_send_asset", "atlas_transfer"].contains(kind) && !token.isEmpty &&
            FundingMoveValidation.raw(amountRaw) && FundingMoveValidation.address(destination) == destination
    }
}

/// A signed leg's source. On a `v9_move`, `arcaId` and `localId`: check the
/// document's `from.localId` against the local id of the account the app
/// showed by that `arcaId`. On an `atlas_transfer`, `address`, the paying
/// account: check it against the prepared request's source. Empty on the
/// SendAsset, whose source is the signer's own address.
public struct FundingMoveLegFrom: Codable, Equatable, Sendable {
    public let arcaId: String
    public let localId: String
    public let address: String
    init() { arcaId = ""; localId = ""; address = "" }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        arcaId = try c.decodeIfPresent(String.self, forKey: .arcaId) ?? ""
        localId = try c.decodeIfPresent(String.self, forKey: .localId) ?? ""
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? ""
    }
}

/// One step of a move between any two ends, in order. A leg names no venue
/// or route. `state` is `pending` (not reached yet), `waiting_for_signature`
/// (only the current leg, at most one at a time), `in_progress`, `done` or
/// `stopped` (it moved nothing: on the first leg the move is `failed`, later
/// it is `stopped`); `signer` is `none`, `you` or `your ATLAS wallet`.
public struct FundingMoveLeg: Codable, Equatable, Sendable {
    public let index: Int
    public let state: String
    public let signer: String
    /// The quote's `sendRaw` and `expect` for this leg, when the server repeats them.
    public let sendRaw: String?
    public let expect: FundingMoveLegExpect?
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decodeIfPresent(Int.self, forKey: .index) ?? 0
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? ""
        signer = try c.decodeIfPresent(String.self, forKey: .signer) ?? ""
        sendRaw = try c.decodeIfPresent(String.self, forKey: .sendRaw)
        expect = try c.decodeIfPresent(FundingMoveLegExpect.self, forKey: .expect)
    }
}

/// Where a stopped move's money is, always somewhere the user owns: `place`
/// `cash`, `account` (`arcaId` names it) or `your_wallet`. The app offers
/// Finish, which continues the same move, and Move back, a new move.
public struct FundingMoveRestsIn: Codable, Equatable, Sendable {
    public let place: String
    public let arcaId: String?
    public let amountRaw: String
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        place = try c.decodeIfPresent(String.self, forKey: .place) ?? ""
        arcaId = try c.decodeIfPresent(String.self, forKey: .arcaId)
        amountRaw = try c.decodeIfPresent(String.self, forKey: .amountRaw) ?? ""
    }
}

/// Stages of a move between any two ends (`operation.stage`).
/// `waitingForSignature`, `inProgress` and `needsAttention` are status
/// `pending`; `completed` is `succeeded`; `stopped` is `stopped`; `failed` is
/// `failed`.
public enum FundingMoveStage {
    /// A leg waits for the user's signature (`ownerAction` names it).
    public static let waitingForSignature = "waiting_for_signature"
    /// Legs are running; the money is in transit.
    public static let inProgress = "in_progress"
    /// The destination received `amountRaw`.
    public static let completed = "completed"
    /// A middle leg could not run; `move.restsIn` says where the money is. Nothing is lost.
    public static let stopped = "stopped"
    /// The first leg did not run. Nothing moved.
    public static let failed = "failed"
    /// A leg is late past its bound: in transit, never failed or returned.
    public static let needsAttention = "needs_attention"
}

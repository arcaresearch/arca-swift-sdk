import Foundation

extension Arca {
    /// Quotes raw-unit bounds or an amount. Explicit ATLAS ends cannot be
    /// mixed with legacy selectors or another venue/wallet.
    public func quoteFundingV9Move(_ request: FundingMoveQuoteRequest) async throws -> FundingMoveQuote {
        try request.validate()
        var body = request; body.realmId = realm
        return try await client.postOnce("/custody/v9/funding/moves/quote", body: body)
    }

    /// Admits exactly the reviewed request once. For ATLAS, `ownerAction`
    /// must be independently verified and signed by the owner afterwards.
    public func createFundingV9Move(_ request: FundingMoveRequest) async throws -> FundingMoveAdmission {
        try request.validate()
        var body = request; body.realmId = realm
        return try await client.postOnce("/custody/v9/funding/moves", body: body)
    }

    /// Read recovery only; this never signs, admits or resubmits a move.
    public func getFundingV9Move(_ moveId: String) async throws -> FundingMoveAdmission {
        try Self.validateFundingMoveId(moveId)
        let result: FundingMoveAdmission = try await client.get("/custody/v9/funding/moves/\(moveId)", query: ["realmId": realm])
        guard result.operation.operationId == moveId else { throw FundingMoveValidation.invalid }
        return result
    }

    /// Resolves a lost admission response. `absent` and an ordinary 404 are
    /// uncertainty, never a durable no-admission fence.
    public func resolveFundingV9Move(requestId: String) async throws -> FundingMoveResolution {
        guard FundingMoveValidation.requestID(requestId) else { throw FundingMoveValidation.invalid }
        let result: FundingMoveResolution = try await client.get("/custody/v9/funding/moves", query: ["realmId": realm, "requestId": requestId])
        try result.validate(requestId: requestId)
        return result
    }

    /// Explicitly fences the original expired request, or returns its existing
    /// admission if admission won. No local clock or failure invents a fence.
    public func retireFundingV9Move(_ request: FundingMoveRequest) async throws -> FundingMoveResolution {
        try request.validate()
        var body = request; body.realmId = realm
        let result: FundingMoveResolution = try await client.postOnce("/custody/v9/funding/moves/retire", body: body)
        try result.validate(requestId: request.requestId, retirement: true)
        return result
    }

    /// Sends only the signature the caller explicitly supplies for the exact
    /// admitted prompt. This method never signs or automatically retries.
    public func submitFundingV9MoveSignature(_ moveId: String, txId: String, signature: String) async throws -> FundingMoveAdmission {
        try Self.validateFundingMoveId(moveId)
        guard txId.count == 66, txId.hasPrefix("0x"), txId.dropFirst(2).utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              !signature.isEmpty else { throw FundingMoveValidation.invalid }
        struct Body: Encodable { let realmId: String; let txId: String; let signature: String }
        let result: FundingMoveAdmission = try await client.postOnce("/custody/v9/funding/moves/\(moveId)/signature",
            body: Body(realmId: realm, txId: txId, signature: signature))
        guard result.operation.operationId == moveId else { throw FundingMoveValidation.invalid }
        return result
    }

    /// Prices a move between any two ends (moves contract revision 11). It
    /// refuses as moves do (`V9_MOVE_ABOVE_MAX`, `V9_MOVE_BELOW_MINIMUM`,
    /// `V9_MOVE_ROUTE_DISABLED`) and a pair the realm's phase does not serve
    /// with `V9_MOVE_ROUTE_UNSUPPORTED`.
    public func quoteFundingV9AnyMove(_ request: FundingAnyMoveQuoteRequest) async throws -> FundingAnyMoveQuote {
        try FundingMoveEnd.validate(from: request.from, to: request.to)
        guard (request.amountRaw ?? "").isEmpty != (request.debitRaw ?? "").isEmpty else { throw FundingMoveValidation.invalid }
        struct Body: Encodable { let realmId: String; let ends = "any"; let from: FundingMoveEnd; let to: FundingMoveEnd; let amountRaw: String?; let debitRaw: String? }
        return try await client.postOnce("/custody/v9/funding/moves/quote",
            body: Body(realmId: realm, from: request.from, to: request.to, amountRaw: request.amountRaw, debitRaw: request.debitRaw))
    }

    /// Admits a move between any two ends. The operation is the whole move,
    /// and its id the move's only id. While a leg waits for a signature,
    /// `ownerAction` names it (`legIndex`); answer with
    /// `submitFundingV9MoveLegSignature`. This SDK never signs.
    public func createFundingV9AnyMove(_ request: FundingAnyMoveRequest) async throws -> FundingMoveAdmission {
        try FundingMoveEnd.validate(from: request.from, to: request.to)
        guard FundingMoveValidation.requestID(request.requestId) else { throw FundingMoveValidation.invalid }
        return try await client.postOnce("/custody/v9/funding/moves", body: AnyMoveBody(realm: realm, request))
    }

    /// Fences an expired, never-admitted move between any two ends, or
    /// returns its admission if admission won.
    public func retireFundingV9AnyMove(_ request: FundingAnyMoveRequest) async throws -> FundingMoveResolution {
        try FundingMoveEnd.validate(from: request.from, to: request.to)
        guard FundingMoveValidation.requestID(request.requestId) else { throw FundingMoveValidation.invalid }
        let result: FundingMoveResolution = try await client.postOnce("/custody/v9/funding/moves/retire", body: AnyMoveBody(realm: realm, request))
        try result.validate(requestId: request.requestId, retirement: true)
        return result
    }

    /// Runs a stopped move's stopped leg again; the move keeps its id. A move
    /// that is not stopped is `409 V9_MOVE_REQUEST_CONFLICT`. Move back is a
    /// new move: `createFundingV9AnyMove` with `backOf`.
    public func finishFundingV9Move(_ moveId: String) async throws -> FundingMoveAdmission {
        try Self.validateFundingMoveId(moveId)
        struct Body: Encodable { let realmId: String }
        let result: FundingMoveAdmission = try await client.postOnce("/custody/v9/funding/moves/\(moveId)/finish", body: Body(realmId: realm))
        guard result.operation.operationId == moveId else { throw FundingMoveValidation.invalid }
        return result
    }

    /// Check the action first with `FundingAnyMoveQuote.check(_:)`. `legIndex`
    /// must be the leg waiting now; any other is `409 ATLAS_REQUEST_STALE`.
    /// Relays the user's signature of the leg `ownerAction` names, over its
    /// `typedData`. Arca checks it, runs the leg, and answers with the move as
    /// it stands; the next leg that needs a signature shows as the new
    /// `ownerAction`. Never retried: after a timeout, read the move.
    public func submitFundingV9MoveLegSignature(_ moveId: String, legIndex: Int, signature: String) async throws -> FundingMoveAdmission {
        try Self.validateFundingMoveId(moveId)
        guard legIndex >= 0, !signature.isEmpty else { throw FundingMoveValidation.invalid }
        struct Body: Encodable { let realmId: String; let legIndex: Int; let signature: String }
        let result: FundingMoveAdmission = try await client.postOnce("/custody/v9/funding/moves/\(moveId)/signature",
            body: Body(realmId: realm, legIndex: legIndex, signature: signature))
        guard result.operation.operationId == moveId else { throw FundingMoveValidation.invalid }
        return result
    }

    private struct AnyMoveBody: Encodable {
        let realmId: String; let requestId: String; let ends = "any"; let from: FundingMoveEnd; let to: FundingMoveEnd
        let amountRaw: String; let feeRaw: String; let quoteExpiresAt: Int64; let backOf: String?
        let oneTimeSetupRaw: String?
        init(realm: String, _ r: FundingAnyMoveRequest) {
            realmId = realm; requestId = r.requestId; from = r.from; to = r.to
            amountRaw = r.amountRaw; feeRaw = r.feeRaw; quoteExpiresAt = r.quoteExpiresAt; backOf = r.backOf
            oneTimeSetupRaw = r.oneTimeSetupRaw.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    private static func validateFundingMoveId(_ id: String) throws {
        guard !id.isEmpty, id != ".", id != "..", !id.contains(where: { "/\\?#%".contains($0) }),
              !id.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains) else {
            throw FundingMoveValidation.invalid
        }
    }
}

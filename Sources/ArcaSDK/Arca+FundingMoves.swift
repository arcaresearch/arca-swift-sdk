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

    private static func validateFundingMoveId(_ id: String) throws {
        guard !id.isEmpty, id != ".", id != "..", !id.contains(where: { "/\\?#%".contains($0) }),
              !id.unicodeScalars.contains(where: CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains) else {
            throw FundingMoveValidation.invalid
        }
    }
}

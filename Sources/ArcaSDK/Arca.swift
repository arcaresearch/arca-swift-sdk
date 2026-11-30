import Foundation

/// The Arca SDK client for iOS apps.
///
/// Authenticates with a scoped JWT token (minted by the app's backend).
/// All methods are `async throws` and use Swift structured concurrency.
///
/// **Static token (manual refresh):**
/// ```swift
/// let arca = try Arca(token: scopedJwt)
/// ```
///
/// **With token provider (automatic refresh):**
/// ```swift
/// let arca = try Arca(token: scopedJwt, tokenProvider: {
///     let (data, _) = try await URLSession.shared.data(from: myRefreshURL)
///     return try JSONDecoder().decode(TokenResponse.self, from: data).token
/// })
/// ```
///
/// **Provider-only (no initial token):**
/// ```swift
/// let arca = try await Arca.withTokenProvider {
///     let (data, _) = try await URLSession.shared.data(from: myRefreshURL)
///     return try JSONDecoder().decode(TokenResponse.self, from: data).token
/// }
/// ```
/// Holds references to watch streams for optimistic auto-tracking.
struct AutoTrackingState: Sendable {
    var operations: OperationWatchStream?
    var balances: BalanceWatchStream?
    var exchange: ExchangeStateWatchStream?
}

/// Thread-safe cache for market metadata, keyed by canonical coin ID.
struct MetaCacheState: Sendable {
    var assets: [String: Market]?
    var inflight: Task<[String: Market], Error>?
}

public final class Arca: Sendable {
    public static let defaultCdnBaseUrl = "https://data.arcaos.io"

    public let client: ArcaClient
    public let ws: WebSocketManager
    public let tokenManager: TokenManager
    public let historyCache: HistoryCache

    /// Diagnostic logger. Exposed so builders can log their own records
    /// alongside SDK records (same subsystem/handler), and so the SDK's own
    /// extensions can reach the logger from call sites outside this file.
    public let log: ArcaLogger

    /// Base URL for the candle CDN. Defaults to `https://data.arcaos.io`.
    /// `getCandles` fetches finalized chunks from the CDN and falls back to
    /// the REST API for the current (in-progress) period.
    /// Pass `""` to disable CDN and use the REST API exclusively.
    public let candleCdnBaseUrl: String?

    let autoTracking = SendableBox(AutoTrackingState())
    let positionViews = SendableBox<[String: PositionView]>([:])
    let metaCache = SendableBox(MetaCacheState())

    /// Live `watchExchangeState` re-read hooks by object id, so an order handle
    /// that learns its accounting completed through a read (the moment the
    /// account push for that commit is most likely to have been lost) can ask
    /// the account's watch to re-read. Streams unregister themselves on stop.
    let exchangeStateRefreshers = SendableBox<[String: [UUID: @Sendable () -> Void]]>([:])

    private let realmId: String

    /// Initialize the SDK from a scoped JWT token, with optional automatic refresh.
    ///
    /// - Parameters:
    ///   - token: Scoped JWT issued by your backend
    ///   - baseURL: Base URL of the Arca API (defaults to `https://api.arcaos.io`)
    ///   - realmId: Explicit realm ID override (decoded from token if omitted)
    ///   - tokenProvider: Optional async function that returns a fresh JWT.
    ///     When set, the SDK calls it proactively before expiry, on HTTP 401,
    ///     and on WebSocket reconnect.
    public init(
        token: String,
        baseURL: URL = URL(string: "https://api.arcaos.io")!,
        realmId: String? = nil,
        tokenProvider: TokenProvider? = nil,
        cache: CacheConfig = CacheConfig(),
        urlSessionConfiguration: URLSessionConfiguration = .arcaDefault,
        candleCdnBaseUrl: String? = Arca.defaultCdnBaseUrl,
        logLevel: ArcaLogLevel = .warning,
        logHandler: ArcaLogHandler? = nil,
        connectionLifetime: TimeInterval? = nil
    ) throws {
        let resolved = try realmId ?? Self.extractRealmId(from: token)

        self.realmId = resolved
        self.candleCdnBaseUrl = candleCdnBaseUrl?.isEmpty == true ? nil : candleCdnBaseUrl
        self.tokenManager = TokenManager(provider: tokenProvider)
        self.historyCache = HistoryCache(config: cache)
        self.log = ArcaLogger(minLevel: logLevel, handler: logHandler)

        let initialTokenManager = self.tokenManager
        let initialLogger = self.log
        Task { await initialTokenManager.attachLogger(initialLogger) }

        let mgr = self.tokenManager
        // The ws manager is constructed after the HTTP client; the refresh
        // callback captures this box so a 403-triggered refresh can force the
        // live socket onto the new identity.
        let wsBox = SendableBox<WebSocketManager?>(nil)
        var onUnauthorized: (@Sendable (AuthRefreshTrigger) async throws -> String)?
        var wsGetToken: (@Sendable () async throws -> String)?
        if tokenProvider != nil {
            onUnauthorized = { trigger in
                let fresh = try await mgr.refreshToken()
                if trigger == .forbidden, let sock = wsBox.value {
                    // The cached token was valid but its scope no longer
                    // matched the request (e.g. the app switched signed-in
                    // users). A live WebSocket session is still authenticated
                    // under the old identity — force it to re-auth and
                    // re-subscribe with the fresh token. A disconnected socket
                    // needs no force: its next connect pulls a fresh token via
                    // getToken.
                    let live = await sock.status != .disconnected
                    await sock.updateToken(fresh)
                    if live { await sock.reconnect() }
                }
                return fresh
            }
            wsGetToken = { try await mgr.refreshToken() }
        }

        let onAuthError: @Sendable (Error) -> Void = { error in
            Task { await mgr.emitAuthError(error) }
        }

        self.client = ArcaClient(
            token: token,
            baseURL: baseURL,
            urlSessionConfiguration: urlSessionConfiguration,
            onUnauthorized: onUnauthorized,
            onAuthError: onAuthError,
            logger: self.log
        )

        let wsURL = Self.httpToWebSocket(baseURL)
        self.ws = WebSocketManager(
            baseURL: wsURL,
            token: token,
            realmId: resolved,
            getToken: wsGetToken,
            connectionLifetime: connectionLifetime ?? WebSocketManager.defaultConnectionLifetime,
            logger: self.log
        )
        let createdWS = self.ws
        wsBox.update { $0 = createdWS }

        if tokenProvider != nil {
            let weakClient = self.client
            let weakWS = self.ws
            Task {
                await self.tokenManager.scheduleProactiveRefresh(token: token) { newToken in
                    weakClient.updateToken(newToken)
                    await weakWS.updateToken(newToken)
                }
            }
        }
    }

    /// Private init for provider-only factory method (realm already resolved).
    private init(
        realmId: String,
        token: String,
        baseURL: URL,
        tokenManager: TokenManager,
        client: ArcaClient,
        ws: WebSocketManager,
        historyCache: HistoryCache,
        log: ArcaLogger,
        candleCdnBaseUrl: String? = nil
    ) {
        self.realmId = realmId
        self.candleCdnBaseUrl = candleCdnBaseUrl
        self.tokenManager = tokenManager
        self.client = client
        self.ws = ws
        self.historyCache = historyCache
        self.log = log
    }

    /// Create an Arca instance using only a token provider (no initial token).
    /// The provider is called immediately to obtain the first token.
    ///
    /// - Parameters:
    ///   - tokenProvider: Async function returning a fresh scoped JWT
    ///   - baseURL: Base URL of the Arca API
    ///   - realmId: Explicit realm ID (if not embedded in the token)
    public static func withTokenProvider(
        _ tokenProvider: @escaping TokenProvider,
        baseURL: URL = URL(string: "https://api.arcaos.io")!,
        realmId: String? = nil,
        cache: CacheConfig = CacheConfig(),
        candleCdnBaseUrl: String? = defaultCdnBaseUrl,
        logLevel: ArcaLogLevel = .warning,
        logHandler: ArcaLogHandler? = nil,
        connectionLifetime: TimeInterval? = nil
    ) async throws -> Arca {
        let token = try await tokenProvider()
        return try Arca(
            token: token,
            baseURL: baseURL,
            realmId: realmId,
            tokenProvider: tokenProvider,
            cache: cache,
            candleCdnBaseUrl: candleCdnBaseUrl,
            logLevel: logLevel,
            logHandler: logHandler,
            connectionLifetime: connectionLifetime
        )
    }

    /// Update the bearer token after a refresh.
    /// Updates both the HTTP client and WebSocket manager.
    /// The WebSocket reconnects immediately if currently disconnected.
    public func updateToken(_ newToken: String) async {
        client.updateToken(newToken)
        await ws.updateToken(newToken)

        let weakClient = self.client
        let weakWS = self.ws
        await tokenManager.scheduleProactiveRefresh(token: newToken) { token in
            weakClient.updateToken(token)
            await weakWS.updateToken(token)
        }
    }

    /// Manually force the WebSocket to disconnect and immediately reconnect.
    /// Useful for proactive recovery during OS lifecycle events (e.g., returning to foreground)
    /// if the automatic lifecycle observers are insufficient.
    public func reconnect() async {
        await ws.reconnect()
    }

    /// Register a listener for unrecoverable authentication errors.
    /// Returns an ID to pass to ``removeAuthErrorHandler(_:)`` to unsubscribe.
    @discardableResult
    public func onAuthError(_ handler: @escaping @Sendable (Error) -> Void) async -> UUID {
        await tokenManager.onAuthError(handler)
    }

    /// Remove a previously registered auth error handler.
    public func removeAuthErrorHandler(_ id: UUID) async {
        await tokenManager.removeAuthErrorHandler(id)
    }

    /// Clear the in-memory cache of historical data responses
    /// (equity history, PnL history, candles).
    public func clearHistoryCache() {
        historyCache.clear()
    }

    /// The resolved realm ID for this SDK instance.
    public var realm: String { realmId }

    // MARK: - Auto-Tracking

    /// Enable optimistic tracking: mutation methods will immediately inject
    /// submitted operations into the provided watch streams, giving instant
    /// UI feedback before server-side events arrive.
    ///
    /// Call once at session startup after creating your watch streams:
    /// ```swift
    /// let ops = try await arca.watchOperations(path: "/")
    /// let bal = try await arca.watchBalances(path: "/")
    /// let xch = try await arca.watchExchangeState(objectId: id)
    /// arca.enableAutoTracking(operations: ops, balances: bal, exchange: xch)
    /// ```
    public func enableAutoTracking(
        operations: OperationWatchStream? = nil,
        balances: BalanceWatchStream? = nil,
        exchange: ExchangeStateWatchStream? = nil
    ) {
        autoTracking.update { state in
            state.operations = operations
            state.balances = balances
            state.exchange = exchange
        }
    }

    /// Disable optimistic tracking and release stream references.
    public func disableAutoTracking() {
        autoTracking.update { state in
            state.operations = nil
            state.balances = nil
            state.exchange = nil
        }
    }

    // MARK: - Operation Handle Factory

    /// Create an ``OperationHandle`` that starts the HTTP call eagerly
    /// and wires up WebSocket-based settlement waiting.
    func operationHandle<T: OperationResponse>(
        _ submit: @escaping @Sendable () async throws -> T
    ) -> OperationHandle<T> {
        let handle = OperationHandle(
            submit: submit,
            waitForSettlement: { [self] operationId in
                try await self.waitForSettlement(operationId)
            }
        )

        let tracking = autoTracking.value
        if let opStream = tracking.operations {
            opStream.trackSubmission(handle)
        }

        return handle
    }

    // MARK: - JWT Payload Decoding

    private static func extractRealmId(from token: String) throws -> String {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else {
            throw ArcaError.validation(message: "Invalid JWT format — expected 3 parts", errorId: nil)
        }

        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 {
            base64.append("=")
        }

        guard let data = Data(base64Encoded: base64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let realmId = json["realmId"] as? String else {
            throw ArcaError.validation(
                message: "Token does not contain a realmId claim. Pass realmId explicitly.",
                errorId: nil
            )
        }

        return realmId
    }

    private static func httpToWebSocket(_ url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        switch components.scheme {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        default: break
        }
        return components.url!
    }

    // MARK: - Market Meta Cache

    /// Ensures market metadata is loaded, coalescing concurrent requests.
    /// Returns the cached dictionary keyed by canonical coin ID (`Market.name`).
    func ensureMetaLoaded(forceRefresh: Bool = false) async throws -> [String: Market] {
        if !forceRefresh, let cached = metaCache.value.assets {
            return cached
        }

        let state = metaCache.updateAndGet { state in
            if forceRefresh {
                state.inflight?.cancel()
                state.assets = nil
                state.inflight = nil
            }
            guard state.inflight == nil else { return }
            state.inflight = Task<[String: Market], Error> { [self] in
                let response: SimMetaResponse
                do {
                    response = try await getMarketMeta()
                } catch {
                    if !Task.isCancelled {
                        metaCache.update { s in s.inflight = nil }
                    }
                    throw error
                }
                try Task.checkCancellation()
                var map: [String: Market] = [:]
                map.reserveCapacity(response.universe.count)
                for asset in response.universe {
                    map[asset.name] = asset
                }
                metaCache.update { s in
                    s.assets = map
                    s.inflight = nil
                }
                return map
            }
        }

        guard let task = state.inflight else {
            return state.assets ?? [:]
        }
        return try await task.value
    }

    // MARK: - Order Breakdown

    /// Pure calculator that converts between spend (gross), notional (net), and
    /// token representations of an order. No network call.
    ///
    /// `tokens` in the result is the committed quantity submitted to the exchange.
    /// Dollar values are estimates at the provided `price`. For limit orders the
    /// breakdown is exact contingent on fill; for market orders, actual fill
    /// price may differ.
    public static func orderBreakdown(options opts: OrderBreakdownOptions) -> OrderBreakdown {
        let price = Double(opts.price) ?? 0
        let feeRate = Double(opts.feeRate) ?? 0
        let leverage = Double(opts.leverage)
        let amount = Double(opts.amount) ?? 0
        let szDecimals = opts.szDecimals

        let zero = OrderBreakdown(tokens: "0", notionalUsd: "0", marginRequired: "0",
                                  estimatedFee: "0", totalSpend: "0", price: opts.price, feeRate: opts.feeRate,
                                  estimatedLiquidationPrice: nil)
        guard price > 0, leverage > 0, feeRate >= 0, amount > 0 else { return zero }

        let notional: Double
        switch opts.amountType {
        case .spend:
            if let tiers = opts.marginTiers, !tiers.isEmpty {
                let targetSpend = amount
                var deduction = 0.0
                let tierMaxLev = tiers[0].maxLeverage
                var effLev = Int(leverage)
                if tierMaxLev < effLev { effLev = tierMaxLev }
                var activeRate = 1.0 / Double(effLev)
                var prevRate = activeRate
                var prevDeduction = 0.0

                for tier in tiers {
                    guard let lowerBound = Double(tier.lowerBound) else { continue }
                    let tierLev = tier.maxLeverage
                    var lev = Int(leverage)
                    if tierLev < lev { lev = tierLev }
                    let rate = 1.0 / Double(lev)

                    let nextDeduction = prevDeduction + lowerBound * (rate - prevRate)
                    let spendAtBound = lowerBound * rate - nextDeduction + lowerBound * feeRate

                    if targetSpend < spendAtBound {
                        break
                    }

                    activeRate = rate
                    prevRate = rate
                    prevDeduction = nextDeduction
                    deduction = nextDeduction
                }
                notional = (targetSpend + deduction) / (activeRate + feeRate)
            } else {
                notional = amount / (1 / leverage + feeRate)
            }
        case .notional:
            notional = amount
        case .tokens:
            notional = amount * price
        }

        let factor = pow(10.0, Double(szDecimals))
        let tokens = floor(notional / price * factor) / factor
        let actualNotional = tokens * price

        var marginRequiredNum = 0.0
        var nextTierThresholdNum: Double?
        var mmRequiredNum: Double?

        if let tiers = opts.marginTiers, !tiers.isEmpty {
            var deduction = 0.0
            let tierMaxLev = tiers[0].maxLeverage
            var effLev = Int(leverage)
            if tierMaxLev < effLev { effLev = tierMaxLev }
            var activeRate = 1.0 / Double(effLev)
            var prevRate = activeRate
            var prevDeduction = 0.0

            for tier in tiers {
                guard let lowerBound = Double(tier.lowerBound) else { continue }
                let tierLev = tier.maxLeverage
                var lev = Int(leverage)
                if tierLev < lev { lev = tierLev }
                let rate = 1.0 / Double(lev)

                if actualNotional < lowerBound {
                    nextTierThresholdNum = lowerBound
                    break
                }

                deduction = prevDeduction + lowerBound * (rate - prevRate)

                activeRate = rate
                prevRate = rate
                prevDeduction = deduction
            }
            marginRequiredNum = actualNotional * activeRate - deduction

            var mmDeduction = 0.0
            var mmActiveRate = 0.5 / Double(tiers[0].maxLeverage)
            var mmPrevRate = mmActiveRate
            var mmPrevDeduction = 0.0

            for tier in tiers {
                guard let lowerBound = Double(tier.lowerBound) else { continue }
                let rate = 0.5 / Double(tier.maxLeverage)

                if actualNotional < lowerBound {
                    break
                }

                mmDeduction = mmPrevDeduction + lowerBound * (rate - mmPrevRate)

                mmActiveRate = rate
                mmPrevRate = rate
                mmPrevDeduction = mmDeduction
            }
            mmRequiredNum = actualNotional * mmActiveRate - mmDeduction
        } else {
            marginRequiredNum = actualNotional / leverage
        }

        let estimatedFee = actualNotional * feeRate
        let totalSpend = marginRequiredNum + estimatedFee

        func fmt(_ v: Double, _ d: Int = 8) -> String {
            guard v.isFinite else { return "0" }
            var s = String(format: "%.\(d)f", v)
            if s.contains(".") {
                while s.hasSuffix("0") { s.removeLast() }
                if s.hasSuffix(".") { s.removeLast() }
            }
            return s
        }

        var estimatedLiquidationPrice: String? = nil
        if (opts.maintenanceMarginRate != nil || opts.marginTiers != nil),
           let ctx = opts.accountContext,
           let equity = Double(ctx.equity), equity.isFinite,
           let otherMM = Double(ctx.otherMaintenanceMargin), otherMM.isFinite {
            let newSide: PositionSide = opts.side == .buy ? .long : .short
            if let merged = mergeOrderWithPosition(newSide: newSide, newSize: tokens,
                                                   fillPrice: price, existing: ctx.existingPosition),
               merged.size > 0 {
                let mergedNotional = merged.size * merged.entry
                var mmMerged = 0.0
                // Without a usable tier table or rate the maintenance margin is
                // unknown, and an estimate from zero would be a guess.
                var maintenanceKnown = true

                if let tiers = opts.marginTiers, !tiers.isEmpty {
                    var mmDeduction = 0.0
                    var mmActiveRate = 0.5 / Double(tiers[0].maxLeverage)
                    var mmPrevRate = mmActiveRate
                    var mmPrevDeduction = 0.0

                    for tier in tiers {
                        guard let lowerBound = Double(tier.lowerBound) else { continue }
                        let rate = 0.5 / Double(tier.maxLeverage)

                        if mergedNotional < lowerBound {
                            break
                        }

                        mmDeduction = mmPrevDeduction + lowerBound * (rate - mmPrevRate)

                        mmActiveRate = rate
                        mmPrevRate = rate
                        mmPrevDeduction = mmDeduction
                    }
                    mmMerged = mergedNotional * mmActiveRate - mmDeduction
                } else if let mmrStr = opts.maintenanceMarginRate, let mmr = Double(mmrStr), mmr >= 0, mmr.isFinite {
                    mmMerged = mmr * mergedNotional
                } else {
                    maintenanceKnown = false
                }

                let equityPost = equity - estimatedFee
                let marginAvail = equityPost - (otherMM + mmMerged)
                if maintenanceKnown, marginAvail > 0 {
                    // At the fill instant, mid == price. The merged position's
                    // uPnL is invariant to the new fill, so equityPost only
                    // changes by the fee.
                    //
                    // As the mark moves, equity falls at `size` per unit while
                    // this position's own maintenance requirement falls at
                    // `mmr * size` (MM = mmr * size * mark), so the gap closes
                    // at only `size * (1 -/+ mmr)` per unit. Omitting that term
                    // reads optimistic for shorts. Mirrors `crossMarginLiqPrice`
                    // in sim-exchange's account.go.
                    let mmrEff = mergedNotional > 0 ? mmMerged / mergedNotional : 0
                    let sensitivity = merged.side == .long ? 1 - mmrEff : 1 + mmrEff
                    if sensitivity > 0 {
                        let perUnit = marginAvail / (merged.size * sensitivity)
                        let liq = merged.side == .long ? price - perUnit : price + perUnit
                        if liq > 0 {
                            estimatedLiquidationPrice = fmt(liq)
                        }
                    }
                }
            }
        }

        return OrderBreakdown(
            tokens: fmt(tokens, szDecimals),
            notionalUsd: fmt(actualNotional),
            marginRequired: fmt(marginRequiredNum),
            estimatedFee: fmt(estimatedFee),
            totalSpend: fmt(totalSpend),
            price: opts.price,
            feeRate: opts.feeRate,
            effectiveLeverage: opts.marginTiers != nil ? (actualNotional > 0 ? fmt(actualNotional / marginRequiredNum) : fmt(leverage)) : nil,
            effectiveMaintenanceMarginRate: opts.marginTiers != nil && mmRequiredNum != nil && actualNotional > 0 ? fmt(mmRequiredNum! / actualNotional) : nil,
            nextTierThreshold: nextTierThresholdNum != nil ? fmt(nextTierThresholdNum!) : nil,
            estimatedLiquidationPrice: estimatedLiquidationPrice
        )
    }
}

/// Merge a hypothetical fill with an existing same-coin position using the
/// same rules as `PositionService.ApplyFill` in
/// backend/services/sim-exchange-go/internal/service/position.go. Returns
/// the resulting (size, entry, side) triple, or `nil` when the fill would
/// fully close the existing position.
func mergeOrderWithPosition(
    newSide: PositionSide,
    newSize: Double,
    fillPrice: Double,
    existing: OrderBreakdownExistingPosition?
) -> (size: Double, entry: Double, side: PositionSide)? {
    guard newSize.isFinite, newSize > 0, fillPrice.isFinite, fillPrice > 0 else { return nil }
    guard let existing = existing,
          let exSize = Double(existing.size), exSize.isFinite, exSize > 0,
          let exEntry = Double(existing.entryPrice), exEntry.isFinite, exEntry > 0 else {
        return (newSize, fillPrice, newSide)
    }

    if existing.side == newSide {
        let mergedSize = exSize + newSize
        let mergedEntry = (exSize * exEntry + newSize * fillPrice) / mergedSize
        return (mergedSize, mergedEntry, newSide)
    }
    if newSize < exSize {
        return (exSize - newSize, exEntry, existing.side)
    }
    if newSize == exSize {
        return nil
    }
    return (newSize - exSize, fillPrice, newSide)
}

/// Validate that a path argument starts with "/".
/// Paths without a trailing slash target a single object.
/// Paths with a trailing slash aggregate all objects under that prefix.
func validatePath(_ path: String) throws {
    guard path.hasPrefix("/") else {
        throw ArcaError.validation(
            message: "Path must start with '/'. Got: \"\(path)\". " +
            "Use a trailing slash for aggregation (e.g., '/users/alice/') " +
            "or an exact path for a single object (e.g., '/users/alice/main').",
            errorId: nil
        )
    }
}

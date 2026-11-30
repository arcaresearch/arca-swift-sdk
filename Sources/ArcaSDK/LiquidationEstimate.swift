import Foundation

// Liquidation estimate (documents/plans/atlas-mainnet/streams/sdk.md, "C.
// Liquidation price"). Mirrors the Go, TypeScript and Kotlin SDKs; the shared
// vectors are sdk/testdata/liquidation-estimate/vectors.json.

/// One slice of a market's progressive margin, as `Market.marginTiers`
/// carries it for an ATLAS market: notional up to `notionalCapUsd` whole USD
/// (nil on the last, unbounded tier) is charged `mmrBps` basis points of
/// maintenance margin and `imrBps` of initial margin. A position whose
/// notional crosses a cap pays each slice at its own rate.
public struct MaintenanceMarginTier: Codable, Equatable, Sendable {
    public let notionalCapUsd: Int64?
    public let imrBps: Int?
    public let mmrBps: Int

    public init(notionalCapUsd: Int64?, imrBps: Int? = nil, mmrBps: Int) {
        self.notionalCapUsd = notionalCapUsd
        self.imrBps = imrBps
        self.mmrBps = mmrBps
    }
}

/// What ``estimateLiquidationPrice(_:)`` needs for one position. For
/// `"cross"`, `crossBuffer` is the cross book's distance to liquidation at
/// current marks (cross margin balance less cross maintenance margin). For
/// `"isolated"`, `isolatedMargin` is the pool's quantity, `entryPrice` the
/// position's entry and `feeReserveRate` the worst taker fee rate as a
/// fraction (0.00045 for 4.5 bps), which the pool's maintenance line carries.
public struct LiquidationEstimateInput: Sendable {
    public var side: PositionSide
    public var marginMode: String
    public var size: String
    public var mark: String
    public var marginTiers: [MaintenanceMarginTier]
    public var crossBuffer: String?
    public var entryPrice: String?
    public var isolatedMargin: String?
    public var feeReserveRate: String?

    public init(side: PositionSide, marginMode: String, size: String, mark: String, marginTiers: [MaintenanceMarginTier],
                crossBuffer: String? = nil, entryPrice: String? = nil, isolatedMargin: String? = nil, feeReserveRate: String? = nil) {
        self.side = side
        self.marginMode = marginMode
        self.size = size
        self.mark = mark
        self.marginTiers = marginTiers
        self.crossBuffer = crossBuffer
        self.entryPrice = entryPrice
        self.isolatedMargin = isolatedMargin
        self.feeReserveRate = feeReserveRate
    }
}

/// The mark at which a position is liquidated, with every other position held
/// at its current mark, by the venue rule: the cross book is liquidated when
/// its margin balance falls to its maintenance margin, an isolated pool when
/// its margin balance falls to its maintenance margin plus the fee reserve;
/// maintenance margin is progressive over the market's tiers. With one tier
/// this is Hyperliquid's own formula.
///
/// An estimate from the inputs as given. Nil when an input is missing or
/// unreadable, or when no mark liquidates the position: the field is then
/// absent, never a guess. A position already past its line returns the
/// current mark.
public func estimateLiquidationPrice(_ input: LiquidationEstimateInput) -> Double? {
    func num(_ s: String?) -> Double? {
        guard let s, let v = Double(s.trimmingCharacters(in: .whitespaces)), v.isFinite else { return nil }
        return v
    }
    guard let size = num(input.size), let mark = num(input.mark), size > 0, mark > 0, !input.marginTiers.isEmpty else { return nil }
    var tiers: [(cap: Double?, rate: Double)] = []
    for t in input.marginTiers {
        guard t.mmrBps >= 0 else { return nil }
        var cap: Double?
        if let raw = t.notionalCapUsd {
            guard raw > 0 else { return nil }
            cap = Double(raw)
        }
        tiers.append((cap, Double(t.mmrBps) / 10000))
    }
    tiers.sort { a, b in
        switch (a.cap, b.cap) {
        case let (x?, y?): return x < y
        case (.some, nil): return true
        default: return false
        }
    }
    func maintenance(_ notional: Double) -> Double {
        var total = 0.0, lower = 0.0
        for t in tiers {
            let hi = t.cap.map { min(notional, $0) } ?? notional
            if hi > lower { total += (hi - lower) * t.rate }
            guard let cap = t.cap, notional > cap else { break }
            lower = cap
        }
        return total
    }
    let signed = input.side == .long ? size : -size
    var b0: Double, fee = 0.0
    switch input.marginMode {
    case "cross":
        guard let v = num(input.crossBuffer) else { return nil }
        b0 = v
    case "isolated":
        guard let pool = num(input.isolatedMargin), let entry = num(input.entryPrice), let f = num(input.feeReserveRate), f >= 0 else { return nil }
        fee = f
        b0 = pool + signed * (mark - entry) - maintenance(size * mark) - fee * size * mark
    default:
        return nil
    }
    let base = b0, feeRate = fee
    func buffer(_ m: Double) -> Double {
        base + signed * (m - mark) - (maintenance(size * m) - maintenance(size * mark)) - feeRate * size * (m - mark)
    }
    if b0 <= 0 { return mark }
    // Linear in the mark between tier boundaries: walk them away from the
    // current mark and solve inside the segment where the buffer reaches zero.
    let caps = tiers.compactMap { $0.cap.map { $0 / size } }
    var points = [mark]
    if input.side == .long {
        points += caps.reversed().filter { $0 < mark }
        points.append(0)
    } else {
        points += caps.filter { $0 > mark }
    }
    for i in 0..<(points.count - 1) {
        let a = points[i], b = points[i + 1]
        if buffer(b) <= 0 { return a + (b - a) * buffer(a) / (buffer(a) - buffer(b)) }
    }
    guard input.side == .short, let a = points.last else { return nil }
    let slope = buffer(a + 1) - buffer(a)
    return slope < 0 ? a - buffer(a) / slope : nil
}

/// The maintenance margin of a notional over the tiers, each slice at its own
/// rate; nil for unusable tiers.
func progressiveMaintenance(_ tiers: [MaintenanceMarginTier]?, notional: Double) -> Double? {
    guard let tiers, !tiers.isEmpty else { return nil }
    let sorted = tiers.sorted { a, b in
        switch (a.notionalCapUsd, b.notionalCapUsd) {
        case let (x?, y?): return x < y
        case (.some, nil): return true
        default: return false
        }
    }
    var total = 0.0, lower = 0.0
    for t in sorted {
        if t.mmrBps < 0 { return nil }
        if let cap = t.notionalCapUsd, cap <= 0 { return nil }
        let cap = t.notionalCapUsd.map(Double.init)
        let hi = cap.map { min(notional, $0) } ?? notional
        if hi > lower { total += (hi - lower) * Double(t.mmrBps) / 10000 }
        guard let c = cap, notional > c else { break }
        lower = c
    }
    return total
}

extension SimPosition {
    /// A copy with `liquidationPrice` replaced.
    func with(liquidationPrice: String?) -> SimPosition {
        SimPosition(
            id: id, accountId: accountId, realmId: realmId, market: market,
            side: side, size: size, entryPrice: entryPrice, leverage: leverage,
            marginUsed: marginUsed, marginMode: marginMode, isolatedMargin: isolatedMargin, unsettledFundingUsd: unsettledFundingUsd,
            liquidationPrice: liquidationPrice,
            unrealizedPnl: unrealizedPnl, returnOnEquity: returnOnEquity,
            positionValue: positionValue, error: error,
            cumulativeFunding: cumulativeFunding,
            cumulativeFee: cumulativeFee,
            cumulativeExchangeFee: cumulativeExchangeFee,
            cumulativePlatformFee: cumulativePlatformFee,
            cumulativeBuilderFee: cumulativeBuilderFee,
            createdAt: createdAt, updatedAt: updatedAt)
    }
}

extension ExchangeState {
    /// Each position's `liquidationPrice` on an ATLAS account (`stateSource ==
    /// "atlas_records"`), estimated with ``estimateLiquidationPrice(_:)`` at the
    /// current marks so it moves with the price: `mids`, else the reading's own
    /// mark (entry plus open P&L over size). `markets` is market metadata by
    /// canonical id (`marginTiers`, `takerFeeRate`).
    ///
    /// A cross position needs `marginSummary.crossUsdtQuantity` (served only
    /// when the venue's own figures confirm the arithmetic) and the mark,
    /// entry, size and tiers of every cross position, since the buffer is the
    /// whole cross book's. An isolated position needs its `isolatedMargin`,
    /// entry, tiers and the market's `takerFeeRate`. Where an input is missing
    /// the position keeps what Arca served; where the inputs are complete and
    /// no mark liquidates it, the field is cleared. Any other account is
    /// returned unchanged. ``Arca/watchExchangeState(objectId:exchange:)``
    /// applies it for you.
    public func withLiquidationEstimates(markets: [String: Market], mids: [String: String] = [:]) -> ExchangeState {
        guard stateSource == "atlas_records", !positions.isEmpty else { return self }
        struct Leg { var size = 0.0, entry = 0.0, mark = 0.0, signed = 0.0; var tiers: [MaintenanceMarginTier]?; var ok = false }
        let legs: [Leg] = positions.map { p in
            var l = Leg()
            let size = Double(p.size), entry = Double(p.entryPrice)
            var mark = mids[p.market].flatMap(Double.init)
            if mark == nil || mark! <= 0, let pnl = p.unrealizedPnl.flatMap(Double.init), let s = size, let e = entry, s > 0 {
                mark = e + pnl / (p.side == .short ? -s : s)
            }
            l.tiers = markets[p.market]?.marginTiers
            if let s = size, let e = entry, let m = mark, s > 0, m > 0, let t = l.tiers, !t.isEmpty {
                l.size = s; l.entry = e; l.mark = m; l.signed = p.side == .short ? -s : s; l.ok = true
            }
            return l
        }
        var crossBuffer = marginSummary.crossUsdtQuantity.flatMap(Double.init)
        if crossBuffer != nil {
            for (i, p) in positions.enumerated() where p.marginMode != .isolated {
                guard legs[i].ok, let mm = progressiveMaintenance(legs[i].tiers, notional: legs[i].size * legs[i].mark) else { crossBuffer = nil; break }
                crossBuffer! += legs[i].signed * (legs[i].mark - legs[i].entry) - mm
            }
        }
        let next: [SimPosition] = positions.enumerated().map { i, p in
            let l = legs[i]
            guard l.ok, let tiers = l.tiers else { return p }
            var input = LiquidationEstimateInput(side: p.side, marginMode: "cross", size: p.size, mark: String(l.mark), marginTiers: tiers)
            if p.marginMode == .isolated {
                guard let pool = p.isolatedMargin, let rate = markets[p.market]?.takerFeeRate else { return p }
                input.marginMode = "isolated"; input.isolatedMargin = pool; input.entryPrice = p.entryPrice; input.feeReserveRate = rate
            } else {
                guard let buffer = crossBuffer else { return p }
                input.crossBuffer = String(buffer)
            }
            let price = estimateLiquidationPrice(input)
            return p.with(liquidationPrice: price.map { String(format: "%.8f", $0).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression) })
        }
        return ExchangeState(
            account: account, marginSummary: marginSummary, crossMarginSummary: crossMarginSummary,
            crossMaintenanceMarginUsed: crossMaintenanceMarginUsed, positions: next, openOrders: openOrders,
            feeRates: feeRates, pendingIntents: pendingIntents, pricingMode: pricingMode,
            collateralModel: collateralModel, tradingAllocation: tradingAllocation,
            financialInputId: financialInputId, mirrorUnsettledFunding: mirrorUnsettledFunding, stateRefreshIntervalMs: stateRefreshIntervalMs,
            accountingPending: accountingPending, observedAt: observedAt, stateSource: stateSource)
    }
}

/// A drafted order for ``ExchangeState/estimateLiquidationPriceAfterOrder(markets:order:mids:)``.
public struct LiquidationOrderDraft: Codable, Sendable, Equatable {
    /// Canonical market id, e.g. `gll:4294967297`.
    public var market: String
    /// `buy` or `sell`.
    public var side: String
    /// Size in tokens (decimal string).
    public var size: String
    /// The price the order would fill at (decimal string).
    public var price: String
    /// `cross` (default) or `isolated`.
    public var marginMode: String?
    /// Required for an isolated order: its pool is notional / leverage.
    public var leverage: Int?
    /// All-in fee rate (decimal string); nil uses the market's `takerFeeRate`.
    public var feeRate: String?

    public init(market: String, side: String, size: String, price: String, marginMode: String? = nil, leverage: Int? = nil, feeRate: String? = nil) {
        self.market = market; self.side = side; self.size = size; self.price = price
        self.marginMode = marginMode; self.leverage = leverage; self.feeRate = feeRate
    }
}

extension SimPosition {
    /// A copy as the projection for a drafted order leaves it.
    func projected(market: String, side: PositionSide, size: String, entryPrice: String, marginMode: MarginMode,
                   isolatedMargin: String?, unrealizedPnl: String) -> SimPosition {
        SimPosition(
            id: id, accountId: accountId, realmId: realmId, market: market,
            side: side, size: size, entryPrice: entryPrice, leverage: leverage,
            marginUsed: marginUsed, marginMode: marginMode, isolatedMargin: isolatedMargin, unsettledFundingUsd: unsettledFundingUsd,
            liquidationPrice: nil,
            unrealizedPnl: unrealizedPnl, returnOnEquity: nil,
            positionValue: nil, error: error,
            cumulativeFunding: cumulativeFunding,
            cumulativeFee: cumulativeFee,
            cumulativeExchangeFee: cumulativeExchangeFee,
            cumulativePlatformFee: cumulativePlatformFee,
            cumulativeBuilderFee: cumulativeBuilderFee,
            createdAt: createdAt, updatedAt: updatedAt)
    }
}

extension ExchangeState {
    /// The liquidation price the order's market would have right after a
    /// drafted order fills, on an ATLAS account (`stateSource ==
    /// "atlas_records"`), by the same rule as
    /// ``withLiquidationEstimates(markets:mids:)``. The account is projected
    /// first: the order merged into the same-market position of the same
    /// margin mode at its price, the fee and any realized P&L moved into the
    /// cross USDT; an isolated order's pool is notional / leverage, taken from
    /// the cross USDT. The position is estimated at the order's price, the
    /// others at `mids` or their own marks.
    ///
    /// Nil when the order closes the position, when an input is missing (a
    /// cross order needs `marginSummary.crossUsdtQuantity`, which Arca
    /// withholds while an isolated pool is unknown; an isolated order needs
    /// `leverage`), for an isolated order that reduces a position, when no
    /// mark liquidates it, and for any account that is not an ATLAS account (a
    /// Hyperliquid ticket keeps `orderBreakdown`'s estimate).
    public func estimateLiquidationPriceAfterOrder(markets: [String: Market], order: LiquidationOrderDraft,
                                                   mids: [String: String] = [:]) -> String? {
        guard stateSource == "atlas_records",
              let q = Double(order.size), let px = Double(order.price),
              let rate = (order.feeRate ?? markets[order.market]?.takerFeeRate).flatMap(Double.init),
              q > 0, px > 0, rate >= 0 else { return nil }
        let isolated = order.marginMode == "isolated"
        let fee = q * px * rate
        func fmt(_ v: Double) -> String {
            String(format: "%.12f", v).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)
        }
        var list = positions
        let at = list.firstIndex { $0.market == order.market && ($0.marginMode == .isolated) == isolated }
        let orderSign: Double = order.side == "sell" ? -1 : 1
        var size = q, entry = px, sign = orderSign, realized = 0.0
        if let at {
            let existing = list[at]
            guard let s0 = Double(existing.size), let e0 = Double(existing.entryPrice), s0 > 0 else { return nil }
            let sign0: Double = existing.side == .short ? -1 : 1
            if sign0 == orderSign {
                size = s0 + q; entry = (s0 * e0 + q * px) / size; sign = sign0
            } else {
                if isolated { return nil }
                realized = min(s0, q) * (px - e0) * sign0
                if q < s0 { size = s0 - q; entry = e0; sign = sign0 }
                else if q > s0 { size = q - s0; entry = px; sign = orderSign }
                else { return nil }
            }
        }
        var cash = marginSummary.crossUsdtQuantity.flatMap(Double.init)
        var pool: String?
        if isolated {
            guard let leverage = order.leverage, leverage > 0 else { return nil }
            let added = q * px / Double(leverage)
            var before = 0.0
            if let at {
                guard let b = list[at].isolatedMargin.flatMap(Double.init) else { return nil }
                before = b
            }
            pool = fmt(before + added)
            cash = cash.map { $0 - added - fee }
        } else {
            cash = cash.map { $0 + realized - fee }
        }
        let template = at.map { list[$0] } ?? SimPosition(
            id: SimPositionID(""), accountId: nil, realmId: nil, market: order.market, side: .long, size: "0", entryPrice: "",
            leverage: order.leverage ?? 0, marginUsed: "", marginMode: .cross, isolatedMargin: nil, unsettledFundingUsd: nil,
            liquidationPrice: nil, unrealizedPnl: nil, returnOnEquity: nil, positionValue: nil, error: nil,
            cumulativeFunding: nil, cumulativeFee: nil, cumulativeExchangeFee: nil, cumulativePlatformFee: nil,
            cumulativeBuilderFee: nil, createdAt: nil, updatedAt: nil)
        let projected = template.projected(
            market: order.market, side: sign < 0 ? .short : .long, size: fmt(size), entryPrice: fmt(entry),
            marginMode: isolated ? .isolated : .cross, isolatedMargin: isolated ? pool : template.isolatedMargin,
            unrealizedPnl: fmt(sign * size * (px - entry)))
        let idx: Int
        if let at { list[at] = projected; idx = at } else { list.append(projected); idx = list.count - 1 }
        var summary = marginSummary
        summary.crossUsdtQuantity = cash.map(fmt)
        let next = ExchangeState(
            account: account, marginSummary: summary, crossMarginSummary: crossMarginSummary,
            crossMaintenanceMarginUsed: crossMaintenanceMarginUsed, positions: list, openOrders: openOrders,
            feeRates: feeRates, pendingIntents: pendingIntents, pricingMode: pricingMode,
            collateralModel: collateralModel, tradingAllocation: tradingAllocation,
            financialInputId: financialInputId, mirrorUnsettledFunding: mirrorUnsettledFunding, stateRefreshIntervalMs: stateRefreshIntervalMs,
            accountingPending: accountingPending, observedAt: observedAt, stateSource: stateSource)
        var marks = mids
        marks[order.market] = order.price
        return next.withLiquidationEstimates(markets: markets, mids: marks).positions[idx].liquidationPrice
    }
}

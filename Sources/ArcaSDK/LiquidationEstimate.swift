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

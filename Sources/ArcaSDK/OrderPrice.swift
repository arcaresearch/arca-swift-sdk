import Foundation

// The order price a market's venue accepts, one call for every venue. Mirrors
// the Go, TypeScript and Kotlin SDKs; shared vectors in
// sdk/testdata/order-price/vectors.json.

/// `price` as the market's venue accepts it, the same call for every venue, so
/// a ticket rounds an order's price once:
///
/// - A market with `tickSize` (ATLAS): the nearest multiple of the tick, half
///   up, written with the tick's decimal places.
/// - Otherwise (Hyperliquid perpetuals): at most five significant figures,
///   never rounding the integer part, then at most `6 - szDecimals` decimal
///   places, half up.
///
/// Nil for a price that is not a plain positive decimal or that rounds to zero.
public func normalizedOrderPrice(market: Market, price: String) -> String? {
    normalizedOrderPrice(szDecimals: market.szDecimals, tickSize: market.tickSize, price: price)
}

func normalizedOrderPrice(szDecimals: Int, tickSize: String?, price raw: String) -> String? {
    let posix = Locale(identifier: "en_US_POSIX")
    let format = #"^[0-9]+(\.[0-9]+)?$"#
    let value = raw.trimmingCharacters(in: .whitespaces)
    guard value.range(of: format, options: .regularExpression) != nil,
          let price = Decimal(string: value, locale: posix), price > 0 else { return nil }
    func text(_ d: Decimal) -> String { NSDecimalNumber(decimal: d).stringValue }
    if let tickRaw = tickSize, !tickRaw.isEmpty {
        guard tickRaw.range(of: format, options: .regularExpression) != nil,
              let tick = Decimal(string: tickRaw, locale: posix), tick > 0 else { return nil }
        var ratio = price / tick
        var steps = Decimal()
        NSDecimalRound(&steps, &ratio, 0, .plain)
        let out = steps * tick
        return out > 0 ? text(out) : nil
    }
    let parts = value.split(separator: ".", omittingEmptySubsequences: false)
    let integer = parts[0].drop { $0 == "0" }
    let fraction = parts.count > 1 ? String(parts[1]) : ""
    var decimals = integer.isEmpty ? (fraction.prefix { $0 == "0" }.count + 5) : max(0, 5 - integer.count)
    decimals = max(0, min(decimals, 6 - szDecimals))
    var input = price
    var out = Decimal()
    NSDecimalRound(&out, &input, decimals, .plain)
    return out > 0 ? text(out) : nil
}

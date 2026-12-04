import Foundation

// Money figures (documents/contracts/sdk-money-figure.md): one shape for
// every balance a product shows, projected from one wallet snapshot. A
// figure is Arca's figure verbatim plus the legs of the operations moving
// money into or out of it; nothing here is summed into a figure on the
// client. Conservation (every dollar in exactly one place, counted once) is
// Arca's guarantee at the snapshot's journal position; this file renders it
// and never re-derives it.

/// Which end of a leg this figure is, from the figure's point of view.
public enum MoneyDirection: String, Codable, Sendable {
    /// Money on its way into this figure.
    case incoming
    /// Money committed to leave, or already gone from, this figure.
    case outgoing
}

/// Where a leg is: `reserved` is still inside its source's figure,
/// `inTransit` has left its source and not reached its destination, and
/// `expected` is a provider-confirmed deposit not on chain yet (listed,
/// never counted).
public enum MoneyLegStage: String, Codable, Sendable {
    case reserved
    case inTransit = "in_transit"
    case expected
}

/// The other end of a leg, described from the frame alone. `unknown` is a
/// counterparty the frame does not list (an account past the catalog page or
/// scan, an archived one, another owner's wallet); the leg still renders on
/// the end that is visible.
public enum MoneyCounterparty: Equatable, Sendable {
    case cash
    case account(arcaId: String, name: String?)
    case external(address: String?)
    case unknown(arcaId: String?)

    /// Whether the money crosses the wallet boundary (a deposit or a send).
    public var crossesWallet: Bool {
        if case .external = self { return true }
        return false
    }
}

/// One operation's money moving into or out of a figure: a `moving[]` entry
/// of the snapshot projected onto one end, or a `predicted` leg from an
/// accepted operation the stream has not framed yet.
public struct MoneyLeg: Equatable, Sendable, Identifiable {
    public var id: String { "\(operationId):\(direction.rawValue)" }

    public let operationId: String
    /// The snapshot operation's `requestId` (a move's create key) when known.
    public let requestId: String?
    /// The operation kind: `cash_to_trading`, `trading_to_cash`,
    /// `trading_to_trading`, `trading_to_external`, `deposit`, `move`, ...
    public let kind: String
    public let direction: MoneyDirection
    public let stage: MoneyLegStage
    /// What arrives, as a micro-USDC integer string.
    public let amountMicro: String
    public let counterparty: MoneyCounterparty
    /// True for a leg added by ``WalletMoneyWatchStream/predict(_:)`` before
    /// the stream carried the operation.
    public let predicted: Bool
    /// The operation's `createdAt` when the snapshot lists it.
    public let startedAt: String?

    public init(operationId: String, requestId: String? = nil, kind: String, direction: MoneyDirection, stage: MoneyLegStage,
                amountMicro: String, counterparty: MoneyCounterparty, predicted: Bool = false, startedAt: String? = nil) {
        self.operationId = operationId
        self.requestId = requestId
        self.kind = kind
        self.direction = direction
        self.stage = stage
        self.amountMicro = amountMicro
        self.counterparty = counterparty
        self.predicted = predicted
        self.startedAt = startedAt
    }
}

/// Why a figure last moved, named only when the frame makes it attributable.
public struct MoneyChange: Equatable, Sendable {
    public enum Cause: Equatable, Sendable {
        /// An operation touching the figure changed stage, leg or status.
        case operation(operationId: String, kind: String)
        /// The venue moved the figure (a fill's realized P&L, a funding
        /// payment, a liquidation or its mark) with no operation touching it.
        case venue
    }

    public let cause: Cause
    /// The signed difference of Arca's figure from the previous frame, a
    /// micro-USDC integer string ("-500000"). A caption, never a figure.
    public let deltaMicro: String
    /// The journal position of the frame that carried the change.
    public let sequence: UInt64
    /// The leg of the named operation this frame no longer lists (it landed,
    /// left, or was released), so a caption can name the amount even when the
    /// figure itself did not move (the total, when in-transit money lands).
    public let retired: MoneyLeg?
    /// The named operation's `status` in this frame (`pending`, `succeeded`,
    /// `failed`), so a retired leg reads as received or sent only when the
    /// operation succeeded.
    public let operationStatus: String?

    public init(cause: Cause, deltaMicro: String, sequence: UInt64, retired: MoneyLeg? = nil, operationStatus: String? = nil) {
        self.cause = cause
        self.deltaMicro = deltaMicro
        self.sequence = sequence
        self.retired = retired
        self.operationStatus = operationStatus
    }
}

/// Which snapshot figure a ``MoneyFigure`` renders.
public enum MoneyFigureKind: Equatable, Sendable {
    /// `totals`: the whole wallet.
    case total
    /// `cash.balances`.
    case cash
    /// One `accounts[]` entry.
    case account(arcaId: String)
}

/// A balance as a product shows it: Arca's figure, what of it is spendable,
/// and the operations moving money into or out of it. `settledMicro` is nil
/// only when the frame has no figure (an account never observed).
public struct MoneyFigure: Equatable, Sendable {
    public let kind: MoneyFigureKind
    /// Arca's figure verbatim: Cash `confirmedMicro`, an account's
    /// `balances.totalMicro`, the wallet's `totals.totalMicro`.
    public let settledMicro: String?
    /// What the figure can pay out now: Cash `availableMicro` (confirmed less
    /// reservations), an account's `withdrawableMicro` plus `spotMicro`; nil
    /// for the total and for an account with no well-formed balances. With
    /// `usdTotals` served, Cash's `settledMicro` is both Cash balances
    /// (HyperEVM USDC plus ATLAS USDT) but its `availableMicro` stays what the
    /// HyperEVM Cash wallet can pay out, never ATLAS USDT: show it as its own
    /// line, never as a share of the figure.
    public let availableMicro: String?
    /// Money on its way in, one leg per operation.
    public let arriving: [MoneyLeg]
    /// Money committed to leave or already gone, one leg per operation.
    public let departing: [MoneyLeg]
    /// The venue time (accounts) or block time (Cash) the figure describes.
    public let asOf: String?
    /// False once Arca stopped receiving the figure's source (a quiet venue
    /// subscription, Cash `unavailable`).
    public let current: Bool
    /// Where the figure came from: `cash`, an account's `balances.source`,
    /// or `totals`.
    public let source: String
    /// The venue frame's equity for an account, used as is when it is newer
    /// than `asOf` and the frame lists no settlement toward the account; nil
    /// otherwise. Never adds to `settledMicro`.
    public let revaluedMicro: String?
    /// Why the figure last moved, when the frame can say.
    public let change: MoneyChange?

    public init(kind: MoneyFigureKind, settledMicro: String?, availableMicro: String?, arriving: [MoneyLeg], departing: [MoneyLeg],
                asOf: String?, current: Bool, source: String, revaluedMicro: String? = nil, change: MoneyChange? = nil) {
        self.kind = kind
        self.settledMicro = settledMicro
        self.availableMicro = availableMicro
        self.arriving = arriving
        self.departing = departing
        self.asOf = asOf
        self.current = current
        self.source = source
        self.revaluedMicro = revaluedMicro
        self.change = change
    }

    /// Whether any leg is in motion (`reserved` or `in_transit`); `expected`
    /// legs are listed but do not count as motion.
    public var inMotion: Bool {
        (arriving + departing).contains { $0.stage != .expected }
    }

    /// The caption total of the arriving legs in motion, micro-USDC; a sum of
    /// annotations for one line of text, never a figure.
    public var arrivingMicro: String { Micro.sum(arriving.filter { $0.stage != .expected }.map(\.amountMicro)) }

    /// The caption total of the departing legs, micro-USDC.
    public var departingMicro: String { Micro.sum(departing.map(\.amountMicro)) }

    /// The caption total of `expected` deposits, micro-USDC.
    public var expectedMicro: String { Micro.sum(arriving.filter { $0.stage == .expected }.map(\.amountMicro)) }

    func with(revaluedMicro: String?) -> MoneyFigure {
        MoneyFigure(kind: kind, settledMicro: settledMicro, availableMicro: availableMicro, arriving: arriving, departing: departing,
                    asOf: asOf, current: current, source: source, revaluedMicro: revaluedMicro, change: change)
    }

    func with(change: MoneyChange?) -> MoneyFigure {
        MoneyFigure(kind: kind, settledMicro: settledMicro, availableMicro: availableMicro, arriving: arriving, departing: departing,
                    asOf: asOf, current: current, source: source, revaluedMicro: revaluedMicro, change: change)
    }

    func adding(arriving extraArriving: [MoneyLeg], departing extraDeparting: [MoneyLeg]) -> MoneyFigure {
        MoneyFigure(kind: kind, settledMicro: settledMicro, availableMicro: availableMicro,
                    arriving: arriving + extraArriving, departing: departing + extraDeparting,
                    asOf: asOf, current: current, source: source, revaluedMicro: revaluedMicro, change: change)
    }
}

/// An engineering-only observation about a frame. Never a gate and never a
/// product signal: the frame is published as Arca composed it.
public enum MoneyDiagnostic: Equatable, Sendable {
    /// `totals.totalMicro` did not equal the figures it was given; the
    /// difference as a signed micro string.
    case totalsMismatch(expectedMicro: String, composedMicro: String)
    /// A predicted leg reached its bound without the stream framing it.
    case predictionExpired(requestId: String)
    /// A venue frame older than the account's figure, or racing a pending
    /// settlement, was not used for revaluation.
    case venueFrameIgnored(arcaId: String, reason: String)
}

/// The accepted operation a product tells the watch about before the first
/// frame that carries it, so its legs can show at once. Only what the server
/// returned: its identity, amount and ends. It never changes a figure.
public struct MoneyPrediction: Equatable, Sendable {
    public let requestId: String
    public let operationId: String?
    public let kind: String
    public let amountMicro: String
    public let from: WalletEndpoint
    public let to: WalletEndpoint

    public init(requestId: String, operationId: String? = nil, kind: String, amountMicro: String, from: WalletEndpoint, to: WalletEndpoint) {
        self.requestId = requestId
        self.operationId = operationId
        self.kind = kind
        self.amountMicro = amountMicro
        self.from = from
        self.to = to
    }
}

/// A venue frame for one account: its equity and the time the venue
/// described, from an exchange-state watch.
public struct MoneyRevaluation: Equatable, Sendable {
    public let arcaId: String
    public let equityMicro: String
    public let observedAt: Date

    public init(arcaId: String, equityMicro: String, observedAt: Date) {
        self.arcaId = arcaId
        self.equityMicro = equityMicro
        self.observedAt = observedAt
    }

    /// From an exchange-state frame's `marginSummary.equity` (a decimal USD
    /// string) and its observation time; nil when either is missing.
    public init?(arcaId: String, exchangeState: ExchangeState) {
        guard let observed = exchangeState.observationTime, let micro = Micro.fromDecimal(exchangeState.marginSummary.equity) else { return nil }
        self.init(arcaId: arcaId, equityMicro: micro, observedAt: observed)
    }
}

/// Every money figure of one wallet at one journal position, from one
/// snapshot: the total, Cash, each trading account, and the operations behind
/// the legs. One frame, one value: a product renders all of it or none.
public struct WalletMoney: Equatable, Sendable {
    public let total: MoneyFigure
    public let cash: MoneyFigure
    /// Trading accounts keyed by `arcaId`.
    public let accounts: [String: MoneyFigure]
    /// The `arcaId`s in the snapshot's order (`labels.ordinal`, then path).
    public let accountOrder: [String]
    public let operations: [WalletFundingOperation]
    public let watermark: WalletSnapshotWatermark
    /// `totals.complete`: every component has a figure.
    public let complete: Bool
    /// `totals.current`: every figure is current.
    public let current: Bool
    public let diagnostics: [MoneyDiagnostic]
    /// The frame this was projected from, for anything a figure does not carry.
    public let snapshot: WalletSnapshot

    /// The figure of one account, nil when the snapshot does not list it.
    public func account(_ arcaId: String) -> MoneyFigure? { accounts[arcaId] }

    /// The figures in catalog order.
    public var orderedAccounts: [MoneyFigure] { accountOrder.compactMap { accounts[$0] } }

    /// Every leg of the wallet, deduplicated by operation (a leg shown at
    /// both ends is one operation).
    public var operationsInMotion: [WalletFundingOperation] {
        operations.filter { op in !op.isTerminal && snapshot.moving.contains { $0.operationId == op.operationId } }
    }

    // MARK: - Composition

    /// Projects a snapshot onto money figures. `previous` names the last
    /// frame of the same wallet so `change` can be attributed; `predictions`
    /// are accepted operations the stream has not framed yet (those it has
    /// are dropped here, so a leg is never shown twice); `revaluations` are
    /// venue frames per account.
    public static func compose(_ snapshot: WalletSnapshot, previous: WalletMoney? = nil,
                               predictions: [MoneyPrediction] = [], revaluations: [String: MoneyRevaluation] = [:]) -> WalletMoney {
        var diagnostics: [MoneyDiagnostic] = []
        let legs = legsByEnd(snapshot)
        let sequence = snapshot.watermark.sequence

        // Cash: Arca's figures verbatim. Its legs are the funding moves that
        // name Cash plus the Cash read model's own in-flight money: sends in
        // `cash.operations` and `pendingInMicro` (receivers and the linked
        // source), which `moving[]` does not list.
        let cashLegs = cashOwnLegs(snapshot)
        // With an ATLAS wallet (`usdTotals` present) Cash is shown as one: its
        // figure is the combined USD Cash, USDC and USDT at par. What can be
        // paid out stays the HyperEVM side's. An empty figure in `usdTotals`
        // is one the server could not prove: unknown, never the USDC side alone.
        let usd = snapshot.usdTotals
        let cashMicro: String? = usd.map { $0.cashMicro.isEmpty ? nil : Optional($0.cashMicro) } ?? Optional(snapshot.cash.balances.confirmedMicro)
        var cash = MoneyFigure(kind: .cash, settledMicro: cashMicro,
                               availableMicro: snapshot.cash.balances.availableMicro,
                               arriving: legs.cash.arriving + cashLegs.arriving, departing: legs.cash.departing + cashLegs.departing,
                               asOf: Self.combinedCashAsOf(snapshot), current: Self.combinedCashCurrent(snapshot),
                               source: "cash")

        // Accounts in the snapshot's order.
        var accounts: [String: MoneyFigure] = [:]
        var order: [String] = []
        for account in snapshot.accounts {
            let ends = legs.accounts[account.arcaId] ?? LegEnds()
            var figure = MoneyFigure(kind: .account(arcaId: account.arcaId), settledMicro: account.balances?.totalMicro,
                                     availableMicro: account.balances.flatMap(Self.payout), arriving: ends.arriving, departing: ends.departing,
                                     asOf: account.asOf, current: account.current, source: account.balances?.source ?? "unavailable")
            if let revaluation = revaluations[account.arcaId] {
                switch Self.revaluation(revaluation, for: account, figure: figure) {
                case .success(let micro): figure = figure.with(revaluedMicro: micro)
                case .failure(let reason): diagnostics.append(.venueFrameIgnored(arcaId: account.arcaId, reason: reason))
                }
            }
            accounts[account.arcaId] = figure
            order.append(account.arcaId)
        }
        // ATLAS trading accounts, by the same arcaId, after the Hyperliquid
        // ones: equity as the figure (the account's value, as a Hyperliquid
        // account's total is), USDT at par. The accounts `usdTotals` counts:
        // set-aside ones and ones not yet open at the venue are left out.
        if usd != nil, let atlas = snapshot.atlas {
            for account in atlas.accounts where !Self.atlasStatesOutsideTotals.contains(account.state) && accounts[account.arcaId] == nil {
                let ends = legs.accounts[account.arcaId] ?? LegEnds()
                accounts[account.arcaId] = MoneyFigure(
                    kind: .account(arcaId: account.arcaId), settledMicro: account.balances?.equityMicro,
                    availableMicro: account.balances?.availableMicro, arriving: ends.arriving, departing: ends.departing,
                    asOf: account.asOf, current: account.current, source: "atlas_reading")
                order.append(account.arcaId)
            }
        }

        // The total: `totals` verbatim, annotated only with legs that cross
        // the wallet boundary (Axiom 9.9); Cash's own sends and pending
        // receipts cross it too.
        // With an ATLAS wallet the total is `usdTotals` (USDC and USDT at par),
        // so Cash and every account, ATLAS ones included, add up to it.
        // A server that could not prove the source wallet's part served the
        // total empty (2026-11-30: an owner's known Cash and total shown as
        // unavailable). The custody money is still known: the total is then
        // Cash + moving + trading from `usdTotals`, not current, source
        // "usd_custody". Components that do not parse leave it unknown.
        // Only with no source amount known: a source balance that is known
        // but could not be placed (a deposit in flight) keeps the total
        // unknown, never the smaller custody total.
        let noKnownSource = snapshot.accounting?.sourceMicro == nil
        let custody = usd.flatMap { $0.totalMicro.isEmpty && noKnownSource ? Self.custodyMicro($0) : nil }
        let totalMicro: String? = usd.map { $0.totalMicro.isEmpty ? custody : Optional($0.totalMicro) } ?? Optional(snapshot.totals.totalMicro)
        var total = MoneyFigure(kind: .total, settledMicro: totalMicro, availableMicro: nil,
                                arriving: legs.total.arriving + cashLegs.arriving, departing: legs.total.departing + cashLegs.departing,
                                asOf: snapshot.composedAt.isEmpty ? nil : snapshot.composedAt,
                                current: custody != nil ? false : (usd?.current ?? snapshot.totals.current),
                                source: usd == nil ? "totals" : (custody != nil ? "usd_custody" : "usd_totals"))

        // Predicted legs: only operations the frame does not carry yet.
        // An ATLAS move the frame lists retires its prediction too.
        let framed = Set(snapshot.operations.compactMap(\.requestId)).union(snapshot.operations.map(\.operationId))
            .union((snapshot.atlasOperations ?? []).map(\.operationId))
        for prediction in predictions where !framed.contains(prediction.requestId) && !(prediction.operationId.map { framed.contains($0) } ?? false) {
            let predicted = predictedLegs(prediction, snapshot: snapshot)
            if let leg = predicted.cash.departing.first { cash = cash.adding(arriving: [], departing: [leg]) }
            if let leg = predicted.cash.arriving.first { cash = cash.adding(arriving: [leg], departing: []) }
            for (arcaId, ends) in predicted.accounts {
                guard let figure = accounts[arcaId] else { continue }
                accounts[arcaId] = figure.adding(arriving: ends.arriving, departing: ends.departing)
            }
            total = total.adding(arriving: predicted.total.arriving, departing: predicted.total.departing)
        }

        // Diagnostics only: does the composed sum agree with `totals`?
        if snapshot.totals.complete, let composed = composedTotal(snapshot), composed != snapshot.totals.totalMicro {
            diagnostics.append(.totalsMismatch(expectedMicro: snapshot.totals.totalMicro, composedMicro: composed))
        }

        // Changes, attributed from frame facts.
        if let previous, previous.snapshot.watermark.sequence < sequence {
            cash = cash.with(change: change(from: previous.cash, to: cash, snapshot: snapshot, previous: previous, sequence: sequence, account: nil))
            for (arcaId, figure) in accounts {
                let before = previous.accounts[arcaId]
                accounts[arcaId] = figure.with(change: change(from: before, to: figure, snapshot: snapshot, previous: previous, sequence: sequence, account: snapshot.account(arcaId: arcaId)))
            }
            total = total.with(change: change(from: previous.total, to: total, snapshot: snapshot, previous: previous, sequence: sequence, account: nil))
        }

        return WalletMoney(total: total, cash: cash, accounts: accounts, accountOrder: order, operations: snapshot.operations,
                           watermark: snapshot.watermark, complete: usd?.complete ?? snapshot.totals.complete, current: usd?.current ?? snapshot.totals.current,
                           diagnostics: diagnostics, snapshot: snapshot)
    }

    // MARK: - Legs

    /// Combined Cash (with `usdTotals`) is current only while every part is:
    /// the HyperEVM Cash wallet and the ATLAS Cash part. Without an ATLAS
    /// wallet it is the HyperEVM Cash's own freshness.
    static func combinedCashCurrent(_ snapshot: WalletSnapshot) -> Bool {
        let hyperevm = snapshot.cash.walletState != WalletState.unavailable.rawValue
        guard snapshot.usdTotals != nil, let zero = snapshot.cashBalances?.first(where: { $0.side == "zero" }) else { return hyperevm }
        return hyperevm && zero.current
    }

    /// Combined Cash is as of its oldest part.
    static func combinedCashAsOf(_ snapshot: WalletSnapshot) -> String? {
        let hyperevm = snapshot.cash.balances.asOf.time
        guard snapshot.usdTotals != nil, let zero = snapshot.cashBalances?.first(where: { $0.side == "zero" })?.asOf, !zero.isEmpty else { return hyperevm }
        let parse: (String) -> Date? = { raw in
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: raw) { return d }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: raw)
        }
        guard let h = hyperevm, let hd = parse(h) else { return zero }
        guard let zd = parse(zero) else { return h }
        return zd < hd ? zero : h
    }

    /// Cash + moving + trading from `usdTotals`, nil unless each is a
    /// canonical integer (Cash and moving non-negative, trading signed).
    static func custodyMicro(_ usd: WalletUSDTotals) -> String? {
        func integer(_ s: String, signed: Bool) -> Int64? {
            let digits = signed && s.hasPrefix("-") ? String(s.dropFirst()) : s
            guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
                  digits == "0" || !digits.hasPrefix("0") else { return nil }
            return Int64(s)
        }
        guard let cash = integer(usd.cashMicro, signed: false), let moving = integer(usd.movingMicro, signed: false),
              let trading = integer(usd.tradingMicro, signed: true) else { return nil }
        let (a, o1) = cash.addingReportingOverflow(moving)
        let (b, o2) = a.addingReportingOverflow(trading)
        return o1 || o2 ? nil : String(b)
    }

    /// ATLAS account states that `usdTotals` does not count.
    static let atlasStatesOutsideTotals: Set<String> = ["set_aside", "awaiting_account", "opening"]

    struct LegEnds {
        var arriving: [MoneyLeg] = []
        var departing: [MoneyLeg] = []
    }

    struct LegsByEnd {
        var cash = LegEnds()
        var accounts: [String: LegEnds] = [:]
        var total = LegEnds()
    }

    static func counterparty(_ endpoint: WalletEndpoint, snapshot: WalletSnapshot) -> MoneyCounterparty {
        // The owner's own HyperCore address: the wallet's, never outside it,
        // and not a figure the frame lists.
        if endpoint.kind == "your_wallet" { return .unknown(arcaId: nil) }
        if endpoint.isCash, isAtlasCash(arcaId: endpoint.arcaId, address: endpoint.address, snapshot: snapshot) { return .cash }
        if endpoint.isCash {
            // An identified Cash endpoint can belong to another owner. Only
            // the unqualified local-prediction sentinel implies this wallet.
            let identities = [(endpoint.boundaryId, snapshot.boundaryId),
                              (endpoint.arcaId, snapshot.cashTarget.arcaId ?? ""),
                              (endpoint.arcaPath, snapshot.cashTarget.arcaPath ?? "")]
            let owned = identities.allSatisfy { value, expected in value == nil || value == "" || (!expected.isEmpty && value == expected) }
            return owned ? .cash : .external(address: endpoint.address)
        }
        if let arcaId = endpoint.arcaId {
            if let account = snapshot.account(arcaId: arcaId) { return .account(arcaId: arcaId, name: account.name) }
            if let atlas = snapshot.atlas?.account(arcaId: arcaId) { return .account(arcaId: arcaId, name: atlas.labels["name"]) }
            return .unknown(arcaId: arcaId)
        }
        if endpoint.kind == "external" || endpoint.address != nil || (!endpoint.kind.isEmpty && endpoint.kind != "cash") {
            return .external(address: endpoint.address)
        }
        return .unknown(arcaId: nil)
    }

    /// An end that is this wallet's ATLAS Cash: with `usdTotals`, Cash on
    /// screen is both Cash balances, so it is the same figure. Named by the
    /// ATLAS wallet's address or by the Zero-side Cash object.
    static func isAtlasCash(arcaId: String?, address: String?, snapshot: WalletSnapshot) -> Bool {
        guard snapshot.usdTotals != nil, let atlas = snapshot.atlas else { return false }
        if let address, !address.isEmpty, address.lowercased() == atlas.wallet.address.lowercased() { return true }
        if let arcaId, !arcaId.isEmpty, snapshot.cashBalances?.first(where: { $0.side == "zero" })?.arcaId == arcaId { return true }
        return false
    }

    /// An ATLAS move's end as a counterparty: ATLAS Cash, an ATLAS account
    /// by arcaId, or unknown.
    static func atlasCounterparty(_ end: AtlasMoveEnd, snapshot: WalletSnapshot) -> MoneyCounterparty {
        if end.kind == "cash" {
            return end.address == nil || end.address == "" || isAtlasCash(arcaId: end.arcaId, address: end.address, snapshot: snapshot)
                ? .cash : .external(address: end.address)
        }
        if let arcaId = end.arcaId, !arcaId.isEmpty {
            if let atlas = snapshot.atlas?.account(arcaId: arcaId) { return .account(arcaId: arcaId, name: atlas.labels["name"]) }
            return .unknown(arcaId: arcaId)
        }
        if let address = end.address, !address.isEmpty { return .external(address: address) }
        return .unknown(arcaId: nil)
    }

    /// Projects every `moving[]` entry onto the ends the snapshot lists. A
    /// `reserved` leg shows at both ends (the money is still inside its
    /// source); an `in_transit` leg shows at its destination when the frame
    /// lists it, else at its source (a send on its way out of the wallet);
    /// an `expected` leg shows only at its destination. A row with a
    /// `destination` (a move between any two ends) is drawn toward it, not
    /// toward its `to`, which may be a place on the way, and never on the
    /// total: both ends are the wallet's.
    static func legsByEnd(_ snapshot: WalletSnapshot) -> LegsByEnd {
        var out = LegsByEnd()
        let operations = Dictionary(snapshot.operations.map { ($0.operationId, $0) }, uniquingKeysWith: { first, _ in first })
        for entry in snapshot.moving {
            guard let stage = entry.typedLeg.map(stage(of:)) else { continue }
            let op = operations[entry.operationId]
            let fromParty = counterparty(entry.from, snapshot: snapshot)
            let toParty = counterparty(entry.destination ?? entry.to, snapshot: snapshot)
            let departing = MoneyLeg(operationId: entry.operationId, requestId: op?.requestId, kind: entry.kind, direction: .outgoing,
                                     stage: stage, amountMicro: entry.amountMicro, counterparty: toParty, startedAt: op?.createdAt)
            let arriving = MoneyLeg(operationId: entry.operationId, requestId: op?.requestId, kind: entry.kind, direction: .incoming,
                                    stage: stage, amountMicro: entry.amountMicro, counterparty: fromParty, startedAt: op?.createdAt)
            switch stage {
            case .reserved:
                place(departing, at: fromParty, in: &out)
                place(arriving, at: toParty, in: &out)
            case .inTransit:
                if isListed(toParty) { place(arriving, at: toParty, in: &out) } else { place(departing, at: fromParty, in: &out) }
            case .expected:
                place(arriving, at: toParty, in: &out)
            }
            // The total shows only what crosses the wallet boundary; a move
            // between any two ends never does.
            if entry.destination != nil { continue }
            if toParty.crossesWallet && !fromParty.crossesWallet { appendLeg(departing, to: &out.total.departing) }
            if fromParty.crossesWallet && !toParty.crossesWallet { appendLeg(arriving, to: &out.total.arriving) }
        }
        // ATLAS moves are not in `moving`; they are in `atlasOperations`. A
        // pending one is `reserved` (at both ends) until the venue books it,
        // then `in_transit` toward its destination until the ledger shows
        // both ends. Only with `usdTotals`, when ATLAS Cash and accounts are figures.
        if snapshot.usdTotals != nil {
            // An operation with moving rows (a crossing) is drawn from them alone.
            let inMoving = Set(snapshot.moving.map(\.operationId))
            for op in snapshot.atlasOperations ?? [] {
                guard op.status == "pending", let move = op.move, let atlas = move.atlas, !move.amountRaw.isEmpty,
                      !inMoving.contains(op.operationId) else { continue }
                let stage: MoneyLegStage = (atlas.bookedAt ?? "").isEmpty ? .reserved : .inTransit
                let fromParty = atlasCounterparty(atlas.from, snapshot: snapshot)
                let toParty = atlasCounterparty(atlas.to, snapshot: snapshot)
                let departing = MoneyLeg(operationId: op.operationId, kind: op.kind, direction: .outgoing, stage: stage,
                                         amountMicro: move.amountRaw, counterparty: toParty, startedAt: op.createdAt)
                let arriving = MoneyLeg(operationId: op.operationId, kind: op.kind, direction: .incoming, stage: stage,
                                        amountMicro: move.amountRaw, counterparty: fromParty, startedAt: op.createdAt)
                if stage == .reserved {
                    place(departing, at: fromParty, in: &out)
                    place(arriving, at: toParty, in: &out)
                } else if isListed(toParty) {
                    place(arriving, at: toParty, in: &out)
                } else {
                    place(departing, at: fromParty, in: &out)
                }
                if toParty.crossesWallet && !fromParty.crossesWallet { appendLeg(departing, to: &out.total.departing) }
                if fromParty.crossesWallet && !toParty.crossesWallet { appendLeg(arriving, to: &out.total.arriving) }
            }
        }
        return out
    }

    static func isListed(_ party: MoneyCounterparty) -> Bool {
        switch party {
        case .cash, .account: return true
        case .external, .unknown: return false
        }
    }

    /// The Cash read model's own in-flight money: a send in `cash.operations`
    /// is `reserved` while `sending` (the ledger holds it; `availableMicro`
    /// already excludes it) and `in_transit` while `confirming`;
    /// `pendingInMicro` is one arriving leg from outside the wallet.
    static func cashOwnLegs(_ snapshot: WalletSnapshot) -> LegEnds {
        var ends = LegEnds()
        for op in snapshot.cash.operations where op.kind == "send" {
            let stage: MoneyLegStage
            switch op.typedState {
            case .sending?: stage = .reserved
            case .confirming?: stage = .inTransit
            default: continue
            }
            ends.departing.append(MoneyLeg(operationId: op.id, requestId: op.requestId, kind: "send", direction: .outgoing, stage: stage,
                                           amountMicro: op.amountMicro, counterparty: .external(address: op.destination), startedAt: op.startedAt))
        }
        if let pending = Micro.parse(snapshot.cash.balances.pendingInMicro), pending > 0 {
            ends.arriving.append(MoneyLeg(operationId: "cash:pending-in", kind: "deposit", direction: .incoming, stage: .inTransit,
                                          amountMicro: snapshot.cash.balances.pendingInMicro, counterparty: .external(address: nil)))
        }
        return ends
    }

    static func stageRank(_ stage: MoneyLegStage) -> Int {
        switch stage { case .expected: return 0; case .reserved: return 1; case .inTransit: return 2 }
    }

    /// Adds a leg to one end's list, one leg per operation and direction. A
    /// crossing carried in chunks has one moving row per chunk, all under the
    /// crossing's id (moves contract revision 10): at one end they are one
    /// leg, of their summed amount, at the least advanced chunk's stage.
    static func appendLeg(_ leg: MoneyLeg, to list: inout [MoneyLeg]) {
        guard let i = list.firstIndex(where: { $0.operationId == leg.operationId && $0.direction == leg.direction && $0.predicted == leg.predicted }) else {
            list.append(leg); return
        }
        let same = list[i]
        let amount: String
        if let x = Micro.parse(same.amountMicro), let y = Micro.parse(leg.amountMicro) { amount = String(x &+ y) } else { amount = same.amountMicro }
        let stage = stageRank(leg.stage) < stageRank(same.stage) ? leg.stage : same.stage
        list[i] = MoneyLeg(operationId: same.operationId, requestId: same.requestId, kind: same.kind, direction: same.direction, stage: stage,
                           amountMicro: amount, counterparty: same.counterparty, predicted: same.predicted, startedAt: same.startedAt)
    }

    static func place(_ leg: MoneyLeg, at party: MoneyCounterparty, in legs: inout LegsByEnd) {
        switch party {
        case .cash:
            if leg.direction == .outgoing { appendLeg(leg, to: &legs.cash.departing) } else { appendLeg(leg, to: &legs.cash.arriving) }
        case .account(let arcaId, _):
            var ends = legs.accounts[arcaId] ?? LegEnds()
            if leg.direction == .outgoing { appendLeg(leg, to: &ends.departing) } else { appendLeg(leg, to: &ends.arriving) }
            legs.accounts[arcaId] = ends
        case .external, .unknown:
            break // not an end this frame can show
        }
    }

    static func stage(of leg: WalletMovingLeg) -> MoneyLegStage {
        switch leg {
        case .reserved: return .reserved
        case .inTransit: return .inTransit
        case .expected: return .expected
        }
    }

    static func predictedLegs(_ prediction: MoneyPrediction, snapshot: WalletSnapshot) -> LegsByEnd {
        var out = LegsByEnd()
        let fromParty = counterparty(prediction.from, snapshot: snapshot)
        let toParty = counterparty(prediction.to, snapshot: snapshot)
        let id = prediction.operationId ?? prediction.requestId
        let departing = MoneyLeg(operationId: id, requestId: prediction.requestId, kind: prediction.kind, direction: .outgoing, stage: .reserved,
                                 amountMicro: prediction.amountMicro, counterparty: toParty, predicted: true)
        let arriving = MoneyLeg(operationId: id, requestId: prediction.requestId, kind: prediction.kind, direction: .incoming, stage: .reserved,
                                amountMicro: prediction.amountMicro, counterparty: fromParty, predicted: true)
        place(departing, at: fromParty, in: &out)
        place(arriving, at: toParty, in: &out)
        if toParty.crossesWallet && !fromParty.crossesWallet { appendLeg(departing, to: &out.total.departing) }
        if fromParty.crossesWallet && !toParty.crossesWallet { appendLeg(arriving, to: &out.total.arriving) }
        return out
    }

    // MARK: - Revaluation

    enum Revaluation {
        case success(String)
        case failure(String)
    }

    /// A venue frame is used as is only when it is newer than the account's
    /// figure and the frame lists no settlement toward the account: Arca
    /// holds the figure while a funding operation holds the account, so a
    /// venue frame that already shows the money would count it twice with
    /// the leg still listed.
    static func revaluation(_ revaluation: MoneyRevaluation, for account: WalletTradingAccount, figure: MoneyFigure) -> Revaluation {
        if account.heldBy != nil { return .failure("account held by \(account.heldBy ?? "")") }
        if figure.arriving.contains(where: { $0.stage != .expected }) { return .failure("settlement pending toward the account") }
        guard let asOf = account.asOf, let figureTime = RFC3339.parse(asOf) else {
            return account.balances == nil ? .failure("no figure to revalue") : .success(revaluation.equityMicro)
        }
        if revaluation.observedAt < figureTime { return .failure("venue frame older than the figure") }
        return .success(revaluation.equityMicro)
    }

    /// What an account can pay out now: the venue's perps withdrawable plus
    /// its free spot USDC, two parts of the one observation the frame
    /// carries, counted as Arca's route previews count them. Under
    /// Hyperliquid's unified and portfolio-margin modes withdrawable is 0 and
    /// free spot is all of it. Nil unless both are non-negative integers.
    static func payout(_ balances: WalletNativeBalances) -> String? {
        guard let withdrawable = Micro.parse(balances.withdrawableMicro), let spot = Micro.parse(balances.spotMicro),
              withdrawable >= 0, spot >= 0 else { return nil }
        return String(withdrawable + spot)
    }

    // MARK: - Diagnostics

    /// `cash.confirmed + moving(in transit) + Σ accounts` from the pieces the
    /// frame lists, for the diagnostic only.
    static func composedTotal(_ snapshot: WalletSnapshot) -> String? {
        var terms = [snapshot.cash.balances.confirmedMicro]
        for account in snapshot.accounts where account.lifecycle != WalletTradingAccountState.archived.rawValue {
            guard let balances = account.balances else { return nil }
            terms.append(balances.totalMicro)
        }
        terms.append(contentsOf: snapshot.moving.filter { $0.typedLeg == .inTransit }.map(\.amountMicro))
        return Micro.sum(terms)
    }

    // MARK: - Change attribution

    static func change(from previous: MoneyFigure?, to figure: MoneyFigure, snapshot: WalletSnapshot, previous previousMoney: WalletMoney,
                       sequence: UInt64, account: WalletTradingAccount?) -> MoneyChange? {
        let moved = operationThatMoved(figure, previous: previous, snapshot: snapshot, previousMoney: previousMoney)
        guard let before = previous?.settledMicro, let after = figure.settledMicro, let delta = Micro.difference(after, before) else {
            // No figure to compare: an operation whose legs changed still names itself.
            guard let moved else { return nil }
            return MoneyChange(cause: moved.cause, deltaMicro: "0", sequence: sequence, retired: moved.retired, operationStatus: moved.status)
        }
        if let moved {
            return MoneyChange(cause: moved.cause, deltaMicro: delta, sequence: sequence, retired: moved.retired, operationStatus: moved.status)
        }
        if delta == "0" { return nil }
        if (account?.balances?.typedSource == .hyperliquidWs) || figure.source == "atlas_reading" {
            return MoneyChange(cause: .venue, deltaMicro: delta, sequence: sequence)
        }
        return nil
    }

    struct Moved {
        let cause: MoneyChange.Cause
        let retired: MoneyLeg?
        let status: String?
    }

    /// An operation that touches the figure and changed between the frames:
    /// a new or retired leg, or a stage or status transition.
    static func operationThatMoved(_ figure: MoneyFigure, previous: MoneyFigure?, snapshot: WalletSnapshot, previousMoney: WalletMoney) -> Moved? {
        let nowLegs = Dictionary((figure.arriving + figure.departing).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let beforeLegs = Dictionary(((previous?.arriving ?? []) + (previous?.departing ?? [])).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var touched: [(String, String)] = []
        var retired: [String: MoneyLeg] = [:]
        for (id, leg) in nowLegs where beforeLegs[id]?.stage != leg.stage { touched.append((leg.operationId, leg.kind)) }
        for (id, leg) in beforeLegs where nowLegs[id] == nil {
            touched.append((leg.operationId, leg.kind))
            retired[leg.operationId] = leg
        }
        let before = Dictionary(previousMoney.operations.map { ($0.operationId, $0) }, uniquingKeysWith: { first, _ in first })
        for op in snapshot.operations where touches(op, figure: figure, snapshot: snapshot) {
            let old = before[op.operationId]
            if old == nil || old?.stage != op.stage || old?.status != op.status || old?.creditBooked != op.creditBooked || old?.debitBooked != op.debitBooked {
                touched.append((op.operationId, op.kind))
            }
        }
        let beforeAtlas = Dictionary((previousMoney.snapshot.atlasOperations ?? []).map { ($0.operationId, $0) }, uniquingKeysWith: { first, _ in first })
        for op in snapshot.atlasOperations ?? [] {
            guard let atlas = op.move?.atlas else { continue }
            let ends = [atlasCounterparty(atlas.from, snapshot: snapshot), atlasCounterparty(atlas.to, snapshot: snapshot)]
            let touchesFigure: Bool
            switch figure.kind {
            case .cash: touchesFigure = ends.contains(.cash)
            case .account(let arcaId): touchesFigure = ends.contains { if case .account(let id, _) = $0 { return id == arcaId } else { return false } }
            case .total: touchesFigure = ends.contains { $0.crossesWallet }
            }
            guard touchesFigure else { continue }
            let old = beforeAtlas[op.operationId]
            if old == nil || old?.stage != op.stage || old?.status != op.status || old?.move?.atlas?.bookedAt != atlas.bookedAt {
                touched.append((op.operationId, op.kind))
            }
        }
        var cashStatus: [String: String] = [:]
        if figure.kind == .cash || figure.kind == .total {
            let beforeCash = Dictionary(previousMoney.snapshot.cash.operations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for op in snapshot.cash.operations where beforeCash[op.id]?.state != op.state && (op.kind == "send" || figure.kind == .cash) {
                touched.append((op.id, op.kind))
                cashStatus[op.id] = op.state == WalletOperationState.completed.rawValue ? "succeeded" : op.state == WalletOperationState.failed.rawValue ? "failed" : "pending"
            }
        }
        guard let (id, kind) = touched.first else { return nil }
        let status = snapshot.operations.first { $0.operationId == id }?.status
            ?? snapshot.atlasOperations?.first { $0.operationId == id }?.status ?? cashStatus[id]
        return Moved(cause: .operation(operationId: id, kind: kind), retired: retired[id], status: status)
    }

    static func touches(_ op: WalletFundingOperation, figure: MoneyFigure, snapshot: WalletSnapshot) -> Bool {
        let ends = [counterparty(op.from, snapshot: snapshot), counterparty(op.to, snapshot: snapshot)]
        switch figure.kind {
        case .cash: return ends.contains(.cash)
        case .account(let arcaId): return ends.contains { if case .account(let id, _) = $0 { return id == arcaId } else { return false } }
        case .total: return ends.contains { $0.crossesWallet }
        }
    }
}

/// Integer arithmetic on micro-USDC strings for captions and diagnostics.
/// A figure is never produced here; only differences and caption totals.
public enum Micro {
    public static func parse(_ raw: String) -> Int64? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return Int64(trimmed)
    }

    public static func sum(_ values: [String]) -> String {
        var total: Int64 = 0
        for value in values { total &+= parse(value) ?? 0 }
        return String(total)
    }

    /// `a - b` as a signed integer string, nil when either is not an integer.
    public static func difference(_ a: String, _ b: String) -> String? {
        guard let x = parse(a), let y = parse(b) else { return nil }
        return String(x - y)
    }

    /// A decimal USD string ("6.49", "-0.5") as micro-USDC, truncated toward
    /// zero past six decimals; nil when not a decimal.
    public static func fromDecimal(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        var negative = false
        if text.hasPrefix("-") { negative = true; text.removeFirst() } else if text.hasPrefix("+") { text.removeFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, let whole = parts.first, whole.allSatisfy(\.isNumber) || whole.isEmpty else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.allSatisfy(\.isNumber) else { return nil }
        let padded = String((fraction + "000000").prefix(6))
        guard let wholeValue = Int64(whole.isEmpty ? "0" : String(whole)), let fractionValue = Int64(padded) else { return nil }
        let micro = wholeValue * 1_000_000 + fractionValue
        return negative ? String(-micro) : String(micro)
    }
}

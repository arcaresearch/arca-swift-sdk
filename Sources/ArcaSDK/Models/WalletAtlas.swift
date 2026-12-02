import Foundation

// The wallet snapshot's Zero side (documents/contracts/atlas-user-owned-accounts.md,
// "The wallet snapshot" and "Times and staleness"): the owner's ATLAS wallet,
// whose Main account is a second Cash in USDT, and its ATLAS trading accounts.
// ATLAS is not available yet. `WalletSnapshot.cashBalances` and
// `WalletSnapshot.atlas` are present only for an owner with an ATLAS wallet;
// a snapshot without them decodes exactly as before, and every field below
// decodes with a default when absent.
//
// Cash balances retain their currencies. Use the optional server-composed
// usdTotals for a combined USD display; available money remains per side.
//
// Staleness: a Zero-side figure is only as fresh as Arca's last read of the
// venue, and no new snapshot is pushed when a reading only ages. A figure is
// current only while `current` is true and the device's clock is before
// `staleAt`; `isCurrent(at:)` applies that rule. Past it, keep showing the
// amount, marked as of `asOf`: an old balance, never zero and never hidden.

/// Which Cash a ``WalletCashBalance`` is.
public enum WalletCashSide: String, Sendable {
    /// The HyperEVM Cash, in USDC.
    case hyperevm
    /// The Zero-side Cash: the ATLAS wallet's Main account, in USDT.
    case zero
}

/// One of the owner's Cash balances with its currency. The `hyperevm` entry
/// repeats `cash.balances` and carries no times: its freshness is the `cash`
/// block's. On the `zero` entry, `asOf` is the venue's time for the figure
/// (nil when it gave none), `readAt` when Arca read the venue and `staleAt`
/// the instant after which the figure must not be shown as current.
public struct WalletCashBalance: Codable, Equatable, Sendable {
    public let side: String
    public let currency: String
    public let venue: String?
    public let address: String?
    public let arcaId: String?
    public let arcaPath: String?
    /// The ATLAS wallet's state, on the zero side only.
    public let state: String?
    /// Micro-units of `currency`, as an integer string.
    public let amountMicro: String
    public let availableMicro: String
    public let asOf: String?
    public let readAt: String?
    public let staleAt: String?
    /// Whether the figure was current when the snapshot was composed. Use
    /// ``isCurrent(at:)`` to decide on the device's clock.
    public let current: Bool

    /// Nil for a side this SDK predates.
    public var typedSide: WalletCashSide? { WalletCashSide(rawValue: side) }

    private enum CodingKeys: String, CodingKey {
        case side, currency, venue, address, arcaId, arcaPath, state, amountMicro, availableMicro, asOf, readAt, staleAt, current
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        side = try c.decodeIfPresent(String.self, forKey: .side) ?? ""
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? ""
        venue = try c.decodeIfPresent(String.self, forKey: .venue)
        address = try c.decodeIfPresent(String.self, forKey: .address)
        arcaId = try c.decodeIfPresent(String.self, forKey: .arcaId)
        arcaPath = try c.decodeIfPresent(String.self, forKey: .arcaPath)
        state = try c.decodeIfPresent(String.self, forKey: .state)
        amountMicro = try c.decodeIfPresent(String.self, forKey: .amountMicro) ?? "0"
        availableMicro = try c.decodeIfPresent(String.self, forKey: .availableMicro) ?? "0"
        asOf = try c.decodeIfPresent(String.self, forKey: .asOf)
        readAt = try c.decodeIfPresent(String.self, forKey: .readAt)
        staleAt = try c.decodeIfPresent(String.self, forKey: .staleAt)
        current = try c.decodeIfPresent(Bool.self, forKey: .current) ?? false
    }

    /// Whether the figure may be shown as current at `now`: `current` and,
    /// where the entry carries a `staleAt`, `now` before it. The HyperEVM
    /// entry carries none and returns `current`. A `staleAt` that does not
    /// parse is treated as passed.
    public func isCurrent(at now: Date = Date()) -> Bool {
        guard current else { return false }
        guard let staleAt else { return true }
        return atlasDeadlineNotPassed(staleAt, at: now)
    }
}

/// The snapshot's Zero side. `readAt` is when Arca read the venue for the
/// whole block; `staleAt` is when its first figure stops being current.
/// Figures are micro-USDT and never part of the snapshot's USDC `totals` or
/// `accounting`.
public struct WalletAtlas: Codable, Equatable, Sendable {
    public let venue: String
    public let currency: String
    public let wallet: WalletAtlasWallet
    public let accounts: [WalletAtlasAccount]
    public let slots: WalletAtlasSlots
    public let totals: WalletAtlasTotals
    public let readAt: String
    public let staleAt: String

    private enum CodingKeys: String, CodingKey { case venue, currency, wallet, accounts, slots, totals, readAt, staleAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        venue = try c.decodeIfPresent(String.self, forKey: .venue) ?? ""
        currency = try c.decodeIfPresent(String.self, forKey: .currency) ?? ""
        wallet = try c.decode(WalletAtlasWallet.self, forKey: .wallet)
        accounts = try c.decodeIfPresent([WalletAtlasAccount].self, forKey: .accounts) ?? []
        slots = try c.decodeIfPresent(WalletAtlasSlots.self, forKey: .slots) ?? WalletAtlasSlots(limit: 0, inUse: 0, setAside: 0)
        totals = try c.decode(WalletAtlasTotals.self, forKey: .totals)
        readAt = try c.decodeIfPresent(String.self, forKey: .readAt) ?? ""
        staleAt = try c.decodeIfPresent(String.self, forKey: .staleAt) ?? ""
    }

    /// The account with this `arcaId`, if the block lists it.
    public func account(arcaId: String) -> WalletAtlasAccount? {
        accounts.first { $0.arcaId == arcaId }
    }

    /// Whether the block's totals may be shown as current at `now`:
    /// `totals.current` and `now` before `staleAt`.
    public func isCurrent(at now: Date = Date()) -> Bool {
        totals.current && atlasDeadlineNotPassed(staleAt, at: now)
    }

    /// Whether one of the block's accounts may be shown as current at `now`:
    /// its `current` and `now` before the block's `staleAt`.
    public func isCurrent(_ account: WalletAtlasAccount, at now: Date = Date()) -> Bool {
        account.current && atlasDeadlineNotPassed(staleAt, at: now)
    }
}

/// The owner's ATLAS wallet.
public struct WalletAtlasWallet: Codable, Equatable, Sendable {
    public let address: String
    public let state: String
    public let termsCurrent: Bool
    public let cashKeys: String
    /// What stops money leaving the wallet; empty when nothing does.
    public let blockedBy: [WalletAtlasBlock]

    private enum CodingKeys: String, CodingKey { case address, state, termsCurrent, cashKeys, blockedBy }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? ""
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? ""
        termsCurrent = try c.decodeIfPresent(Bool.self, forKey: .termsCurrent) ?? false
        cashKeys = try c.decodeIfPresent(String.self, forKey: .cashKeys) ?? ""
        blockedBy = try c.decodeIfPresent([WalletAtlasBlock].self, forKey: .blockedBy) ?? []
    }
}

/// Something that stops money leaving the ATLAS wallet.
public struct WalletAtlasBlock: Codable, Equatable, Sendable {
    public let reason: String
    public let objectId: String?
}

/// One ATLAS trading account, set-aside ones included (`state == "set_aside"`).
/// `accountAddress` is empty until the venue has the account; `agentAddress`
/// is Arca's trading key for it, empty until one has been issued. `balances`
/// is nil when the account has no figure. Its `equityMicro` is Arca's ledger
/// figure: `totalMicro` plus the open profit and loss of the account's
/// positions at the marks Arca has stored, and `totalMicro` itself with no
/// position open. `asOf` is the time of the oldest mark that equity used, or,
/// with no position valued, the venue's time for its reading. `current` is
/// false when a position could not be valued.
public struct WalletAtlasAccount: Codable, Equatable, Sendable, Identifiable {
    public var id: String { arcaId }

    public let arcaId: String
    public let arcaPath: String
    public let labels: [String: String]
    public let accountAddress: String
    public let agentAddress: String
    public let state: String
    public let trading: String
    public let delegation: String
    public let balances: WalletAtlasBalances?
    public let asOf: String?
    public let current: Bool
    public let setAsideAt: String
    public let reusedAt: String

    private enum CodingKeys: String, CodingKey {
        case arcaId, arcaPath, labels, accountAddress, agentAddress, state, trading, delegation, balances, asOf, current, setAsideAt, reusedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        arcaId = try c.decodeIfPresent(String.self, forKey: .arcaId) ?? ""
        arcaPath = try c.decodeIfPresent(String.self, forKey: .arcaPath) ?? ""
        labels = try c.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        accountAddress = try c.decodeIfPresent(String.self, forKey: .accountAddress) ?? ""
        agentAddress = try c.decodeIfPresent(String.self, forKey: .agentAddress) ?? ""
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? ""
        trading = try c.decodeIfPresent(String.self, forKey: .trading) ?? ""
        delegation = try c.decodeIfPresent(String.self, forKey: .delegation) ?? ""
        balances = try c.decodeIfPresent(WalletAtlasBalances.self, forKey: .balances)
        asOf = try c.decodeIfPresent(String.self, forKey: .asOf)
        current = try c.decodeIfPresent(Bool.self, forKey: .current) ?? false
        setAsideAt = try c.decodeIfPresent(String.self, forKey: .setAsideAt) ?? ""
        reusedAt = try c.decodeIfPresent(String.self, forKey: .reusedAt) ?? ""
    }
}

/// An ATLAS account's balances, micro-USDT integer strings.
public struct WalletAtlasBalances: Codable, Equatable, Sendable {
    public let totalMicro: String
    public let availableMicro: String
    public let equityMicro: String
}

/// The wallet's trading accounts against the venue's allowance of sub-accounts.
public struct WalletAtlasSlots: Codable, Equatable, Sendable {
    public let limit: Int
    public let inUse: Int
    public let setAside: Int

    public init(limit: Int, inUse: Int, setAside: Int) {
        self.limit = limit
        self.inUse = inUse
        self.setAside = setAside
    }
}

/// `totalMicro = cashMicro + tradingMicro` in micro-USDT; set-aside accounts
/// are not counted.
public struct WalletAtlasTotals: Codable, Equatable, Sendable {
    public let cashMicro: String
    public let tradingMicro: String
    public let totalMicro: String
    public let complete: Bool
    public let current: Bool
}

/// True while `now` is before the RFC 3339 instant `deadline`; false for one
/// that does not parse, so an unreadable time never presents a figure as current.
private func atlasDeadlineNotPassed(_ deadline: String, at now: Date) -> Bool {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var parsed = formatter.date(from: deadline)
    if parsed == nil {
        formatter.formatOptions = [.withInternetDateTime]
        parsed = formatter.date(from: deadline)
    }
    guard let parsed else { return false }
    return now < parsed
}

/// The server-composed wallet total in micro-USD, counting USDC and USDT at par. Availability remains per side; respect complete, current and staleAt.
public struct WalletUSDTotals: Codable, Equatable, Sendable {
    public let currency: String
    /// Coherent source-wallet contribution. When present, totalMicro includes
    /// source + cash + moving + trading without changing Cash or availability.
    /// Nil on older custody-scope totals, which exclude the source wallet.
    public let sourceMicro: String?
    public let cashMicro: String
    public let movingMicro: String
    public let tradingMicro: String
    public let totalMicro: String
    public let complete: Bool
    public let current: Bool
    public let staleAt: String
}

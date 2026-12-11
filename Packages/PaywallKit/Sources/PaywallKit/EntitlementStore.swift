// PaywallKit — Chessmaster
// GPL-3.0-or-later

import Foundation
import Observation
import StoreKit

/// The subscription ladder. Platinum keeps the historical "premium"
/// product IDs so existing subscribers grandfather in unchanged.
public enum Plan: String, Sendable, Comparable {
    case free, platinum, diamond

    private var rank: Int {
        switch self { case .free: 0; case .platinum: 1; case .diamond: 2 }
    }

    public static func < (lhs: Plan, rhs: Plan) -> Bool { lhs.rank < rhs.rank }

    /// Matches by prefix, so a price-test product (`<base id>.<suffix>`,
    /// see `EntitlementStore.productID`) is the same plan as its base.
    public static func plan(forProductID id: String) -> Plan {
        if EntitlementStore.diamondIDs.contains(where: { id == $0 || id.hasPrefix($0 + ".") }) { return .diamond }
        if EntitlementStore.platinumIDs.contains(where: { id == $0 || id.hasPrefix($0 + ".") }) { return .platinum }
        return .free
    }
}

/// Single source of truth for subscription status. All gating in the app
/// reads `plan`/`isPremium`; server features additionally verify server-side.
@Observable @MainActor
public final class EntitlementStore {
    public nonisolated static let platinumIDs = [
        "com.chessmaster.premium.monthly", "com.chessmaster.premium.yearly",
    ]
    public nonisolated static let diamondIDs = [
        "com.chessmaster.diamond.monthly", "com.chessmaster.diamond.yearly",
    ]
    public nonisolated static let productIDs = diamondIDs + platinumIDs

    /// The base product for a tier and billing period.
    public nonisolated static func baseProductID(_ tier: Plan, annual: Bool) -> String {
        switch tier {
        case .diamond: annual ? "com.chessmaster.diamond.yearly" : "com.chessmaster.diamond.monthly"
        default:       annual ? "com.chessmaster.premium.yearly" : "com.chessmaster.premium.monthly"
        }
    }

    /// A price-test variant of a base product: the same id with the
    /// variant's suffix appended (`…diamond.yearly.b`). The suffix comes
    /// from the server (app_config `price_test`), so a new price needs a
    /// new store product but no new build.
    public nonisolated static func productID(_ base: String, variant: String?) -> String {
        guard let variant, !variant.isEmpty else { return base }
        return "\(base).\(variant)"
    }

    /// The active tier. `isPremium` means "any paid plan".
    public private(set) var plan: Plan = .free
    public var isPremium: Bool { plan != .free }
    /// The latest transaction JWS, for server verification after purchase.
    public private(set) var latestTransactionJWS: String?
    /// When the active plan's free trial ends; nil when not in a trial.
    public private(set) var trialEndsAt: Date?
    /// True when the player switched auto-renew off for the active plan
    /// (Settings → Subscriptions): it ends at the period's end unless they
    /// turn it back on.
    public private(set) var autoRenewOff = false
    /// When the active plan's current period ends (trial or paid); nil for
    /// the free plan and debug overrides.
    public private(set) var expiresAt: Date?

    private var updatesTask: Task<Void, Never>?

    public init() {
        applyDebugOverride()
        updatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                await self?.handle(update)
            }
        }
        Task { [weak self] in
            await self?.refresh()
        }
    }

    /// Re-reads current entitlements (offline-friendly: StoreKit caches).
    public func refresh() async {
        var best = Plan.free
        var trialEnd: Date?
        var viaCode = false
        var bestTransaction: Transaction?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.revocationDate == nil else { continue }
            if Self.isOfferCode(transaction) { viaCode = true }
            let productPlan = Plan.plan(forProductID: transaction.productID)
            if productPlan > best {
                best = productPlan
                latestTransactionJWS = result.jwsRepresentation
                trialEnd = Self.trialEnd(of: transaction)
                bestTransaction = transaction
            }
        }
        autoRenewOff = await Self.renewalOff(for: bestTransaction)
        trialEndsAt = trialEnd
        expiresAt = bestTransaction?.expirationDate
        redeemedOfferCode = viaCode
        apply(best)
    }

    /// True once a current subscription came from an App Store offer code
    /// (friend-game free month): the app then retires its reward card.
    public private(set) var redeemedOfferCode = false

    private static func isOfferCode(_ transaction: Transaction) -> Bool {
        if #available(iOS 17.2, macOS 14.2, *) {
            return transaction.offer?.type == .code
        }
        return transaction.offerType == .code
    }

    /// Whether the subscription behind this transaction will lapse instead
    /// of renewing. Unknown (offline, no group) counts as "will renew".
    private static func renewalOff(for transaction: Transaction?) async -> Bool {
        guard let group = transaction?.subscriptionGroupID,
              let statuses = try? await Product.SubscriptionInfo.status(for: group) else { return false }
        for status in statuses where status.state == .subscribed || status.state == .inGracePeriod {
            if case .verified(let info) = status.renewalInfo { return !info.willAutoRenew }
        }
        return false
    }

    /// The expiration of an introductory-offer (free trial) period.
    private static func trialEnd(of transaction: Transaction) -> Date? {
        let isIntro: Bool
        if #available(iOS 17.2, macOS 14.2, *) {
            isIntro = transaction.offer?.type == .introductory
        } else {
            isIntro = transaction.offerType == .introductory
        }
        return isIntro ? transaction.expirationDate : nil
    }

    /// Purchase with the Supabase user UUID as appAccountToken so the backend
    /// can attribute App Store notifications to this user.
    public func purchase(_ product: Product, appAccountToken: UUID?) async throws -> Bool {
        var options: Set<Product.PurchaseOption> = []
        if let appAccountToken {
            options.insert(.appAccountToken(appAccountToken))
        }
        let result = try await product.purchase(options: options)
        switch result {
        case .success(let verification):
            if case .verified(let transaction) = verification {
                latestTransactionJWS = verification.jwsRepresentation
                trialEndsAt = Self.trialEnd(of: transaction)
                await transaction.finish()
                apply(Plan.plan(forProductID: transaction.productID))
                return true
            }
            return false
        case .userCancelled, .pending:
            return false
        @unknown default:
            return false
        }
    }

    public func restore() async {
        try? await AppStore.sync()
        await refresh()
    }

    private func handle(_ update: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = update else { return }
        if Plan.plan(forProductID: transaction.productID) != .free {
            latestTransactionJWS = update.jwsRepresentation
            await transaction.finish()
            await refresh()
        }
    }

    private func apply(_ value: Plan) {
        plan = value
        applyDebugOverride()   // debug flags can only raise, never revoke
    }

    private func applyDebugOverride() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--diamond") {
            plan = .diamond
        } else if arguments.contains("--premium"), plan == .free {
            plan = .platinum
        }
    }
}

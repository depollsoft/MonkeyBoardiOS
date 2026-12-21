import BackgroundTasks
import Foundation
import Observation
import StoreKit

@MainActor
@Observable
final class ProStore {
    private(set) var products: [ProPlan: Product] = [:]
    private(set) var offersFreeWeek = false
    private(set) var access: ProAccess?
    private(set) var checkedAccess = false
    private(set) var busy = false
    private(set) var loading = false
    private(set) var syncFailed = false
    private(set) var message: String?
    private var revision = 0

    func listen() async {
        for await update in Transaction.updates {
            guard !Task.isCancelled else { return }
            await accept(update)
        }
    }

    nonisolated static let refreshID = "xyz.depollsoft.monkeykeyboard.refresh-pro"

    // The extension can't use StoreKit. Request a refresh after renewal even
    // when the app isn't open. iOS can defer it, so also refresh on activation.
    private func scheduleRenewal() {
        let scheduler = BGTaskScheduler.shared
        guard let expiration = access?.expiration else {
            scheduler.cancel(taskRequestWithIdentifier: Self.refreshID)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
        request.earliestBeginDate = expiration
        try? scheduler.submit(request)
    }

    @discardableResult
    func refresh() async -> Bool {
        // A purchase, foreground transition, and transaction update can overlap.
        revision += 1
        let request = revision
        var grants = [ProAccess]()
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  let plan = ProPlan.allCases.first(where: { $0.productID == transaction.productID }),
                  transaction.revocationDate == nil, !transaction.isUpgraded else { continue }
            var expiration = transaction.expirationDate
            if let end = expiration, end <= .now,
               let status = await transaction.subscriptionStatus, status.state == .inGracePeriod,
               case .verified(let renewal) = status.renewalInfo {
                expiration = renewal.gracePeriodExpirationDate
            }
            grants.append(ProAccess(plan: plan, expiration: expiration))
        }
        guard request == revision, !Task.isCancelled else { return false }
        access = ProAccess.current(from: grants)
        checkedAccess = true
        syncFailed = !SharedProAccess.save(access)
        scheduleRenewal()
        return !syncFailed
    }

    func loadProducts() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        offersFreeWeek = false
        do {
            let available = try await Product.products(for: ProPlan.allCases.map(\.productID))
            var loaded = [ProPlan: Product]()
            for plan in ProPlan.allCases {
                loaded[plan] = available.first { $0.id == plan.productID }
            }
            products = loaded
            if let subscription = loaded[.annual]?.subscription,
               let offer = subscription.introductoryOffer, offer.paymentMode == .freeTrial,
               offer.period.unit == .week, offer.period.value == 1, offer.periodCount == 1 {
                offersFreeWeek = await subscription.isEligibleForIntroOffer
            }
        } catch {
            products = [:]
        }
    }

    func purchase(_ plan: ProPlan) async {
        guard !busy, !loading, checkedAccess, access == nil, let product = products[plan] else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            switch try await product.purchase() {
            case .success(let result):
                await accept(result)
            case .pending:
                message = "Waiting for approval. Pro will unlock when Apple confirms your purchase."
            case .userCancelled:
                break
            @unknown default:
                message = "Check your purchase in the App Store, then restore purchases."
            }
        } catch {
            message = "Couldn’t complete the purchase. Please try again."
        }
    }

    private func accept(_ result: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = result else {
            message = "Apple couldn’t verify the purchase. Try restoring purchases."
            return
        }
        guard ProPlan.allCases.contains(where: { $0.productID == transaction.productID }) else { return }
        message = nil
        if await refresh() { await transaction.finish() }
    }

    func restore() async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            try await AppStore.sync()
            await refresh()
            message = access == nil ? "No active Pro purchase found for this Apple Account." : "Purchases restored."
            if access == nil { await loadProducts() }
        } catch {
            message = "Couldn’t restore purchases. Check your connection and try again."
        }
    }
}

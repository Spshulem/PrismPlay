import Foundation
import Observation
import StoreKit

@MainActor
@Observable
public final class TipJarStore {
    public private(set) var productsByID: [String: Product] = [:]
    public private(set) var isLoading = false
    public private(set) var purchasingProductID: String?
    public private(set) var tipsGivenCount: Int
    public private(set) var thankYouMessage: String?
    public private(set) var statusMessage: String?
    public var errorMessage: String?

    private let tipsCountKey = "prismplay.tipjar.count.v1"
    private var updatesTask: Task<Void, Never>?
    private var processedTransactionIDs: Set<UInt64> = []

    public var hasLoadedProducts: Bool {
        !productsByID.isEmpty
    }

    public init() {
        self.tipsGivenCount = UserDefaults.standard.integer(forKey: "prismplay.tipjar.count.v1")
    }

    public func product(for tier: TipTier) -> Product? {
        productsByID[tier.id]
    }

    public func start() {
        if updatesTask == nil {
            updatesTask = Task { [weak self] in
                for await verification in Transaction.updates {
                    guard let self else { return }
                    await self.handleTransactionVerification(verification, showThankYou: true)
                }
            }
        }
        Task { [weak self] in
            await self?.loadProducts()
        }
    }

    public func loadProducts() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let fetched = try await Product.products(for: AppBrandInfo.tipProductIDs)
            var mapping: [String: Product] = [:]
            for product in fetched where AppBrandInfo.tipProductIDSet.contains(product.id) {
                mapping[product.id] = product
            }
            productsByID = mapping
            statusMessage = nil
        } catch {
            statusMessage = "App Store Tip Jar is currently unavailable."
        }
    }

    public func purchase(
        _ product: Product,
        performPurchase: @MainActor () async throws -> Product.PurchaseResult
    ) async {
        guard purchasingProductID == nil else { return }
        purchasingProductID = product.id
        errorMessage = nil
        statusMessage = nil
        defer { purchasingProductID = nil }

        do {
            let result = try await performPurchase()
            await handlePurchaseResult(result, for: product)
        } catch is CancellationError {
            // Cancelled cleanly.
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func handlePurchaseResult(_ result: Product.PurchaseResult, for product: Product) async {
        switch result {
        case let .success(verification):
            await handleTransactionVerification(
                verification,
                displayNameOverride: product.displayName,
                showThankYou: true
            )
        case .userCancelled:
            statusMessage = nil
        case .pending:
            statusMessage = "Your tip is pending approval (for example, Ask to Buy). Thank you!"
        @unknown default:
            break
        }
    }

    private func handleTransactionVerification(
        _ verification: VerificationResult<Transaction>,
        displayNameOverride: String? = nil,
        showThankYou: Bool
    ) async {
        switch verification {
        case let .verified(transaction):
            guard AppBrandInfo.tipProductIDSet.contains(transaction.productID) else {
                await transaction.finish()
                return
            }
            let tierName = displayNameOverride
                ?? productsByID[transaction.productID]?.displayName
                ?? AppBrandInfo.tipTiers.first(where: { $0.id == transaction.productID })?.title
                ?? "Tip"
            recordTipIfNeeded(
                transactionID: transaction.id,
                displayName: tierName,
                showThankYou: showThankYou
            )
            await transaction.finish()
        case let .unverified(_, verificationError):
            errorMessage = "App Store verification failed: \(verificationError.localizedDescription)"
        }
    }

    private func recordTipIfNeeded(transactionID: UInt64, displayName: String, showThankYou: Bool) {
        if processedTransactionIDs.insert(transactionID).inserted {
            tipsGivenCount += 1
            UserDefaults.standard.set(tipsGivenCount, forKey: tipsCountKey)
        }
        if showThankYou {
            thankYouMessage = "Thank you for leaving a \(displayName)! Your support keeps \(AppBrandInfo.appName) free and open source."
        }
    }
}

import Foundation
import StoreKit

/// What the App Store says about this copy of the app, checked on the device. It depends
/// on the Apple ID that installed the app, never on a Penlift account, so signing out,
/// removing a device or deleting an account cannot change it.
enum LocalPurchase: Equatable {
    case notChecked
    case checking
    /// Apple's signature on the purchase record is good.
    case verified(purchased: Date, firstVersion: String, environment: String)
    /// There is a purchase record, and its signature did not check out.
    case unverified
    /// This copy did not come from the App Store or TestFlight, so there is nothing to check.
    case notFromAppStore
    case failed(String)

    var title: String {
        switch self {
        case .notChecked: return "Not checked yet"
        case .checking: return "Checking…"
        case .verified: return "Verified by Apple"
        case .unverified: return "Could not be verified"
        case .notFromAppStore: return "Not an App Store copy"
        case .failed: return "Could not be checked"
        }
    }

    var detail: String {
        switch self {
        case .notChecked:
            return "Choose Check again to ask the App Store."
        case .checking:
            return "Asking the App Store about this copy."
        case .verified(_, _, let environment):
            return environment == "Production"
                ? "This copy of Penlift was bought with the Apple ID on this device."
                : "This is a \(environment) copy of Penlift, signed by Apple."
        case .unverified:
            return "The App Store's record for this copy did not pass Apple's signature check."
        case .notFromAppStore:
            return "This copy was built or installed outside the App Store, so it has no App Store purchase to verify. Nothing is wrong and nothing is locked."
        case .failed(let message):
            return message
        }
    }
}

struct PurchaseResult: Equatable {
    var status: LocalPurchase
    /// Apple's signed record, for the account service to verify. Never stored by the app.
    var signedTransaction: String?
}

@MainActor
protocol PurchaseChecking {
    /// `asking` allows the App Store to prompt for the Apple ID's password. Only a press
    /// of Check again passes true.
    func check(asking: Bool) async -> PurchaseResult
}

/// StoreKit's record of the app purchase.
@MainActor
struct StoreKitPurchaseCheck: PurchaseChecking {
    func check(asking: Bool) async -> PurchaseResult {
        // Without a receipt, StoreKit would ask for the Apple ID's password out of the blue.
        guard asking || Self.hasReceipt else { return PurchaseResult(status: .notFromAppStore) }
        do {
            let result = asking && !Self.hasReceipt
                ? try await AppTransaction.refresh()
                : try await AppTransaction.shared
            switch result {
            case .verified(let transaction):
                return PurchaseResult(
                    status: .verified(
                        purchased: transaction.originalPurchaseDate,
                        firstVersion: transaction.originalAppVersion,
                        environment: Self.name(transaction.environment)
                    ),
                    signedTransaction: result.jwsRepresentation
                )
            case .unverified:
                return PurchaseResult(status: .unverified)
            }
        } catch {
            return PurchaseResult(status: Self.hasReceipt
                ? .failed("The App Store could not be reached. Try again later.")
                : .notFromAppStore)
        }
    }

    private static var hasReceipt: Bool {
        guard let url = Bundle.main.appStoreReceiptURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private static func name(_ environment: AppStore.Environment) -> String {
        switch environment {
        case .production: return "Production"
        case .sandbox: return "Sandbox"
        case .xcode: return "Xcode"
        default: return environment.rawValue
        }
    }
}

/// Answers from memory, for the fixtures and the rehearsal.
@MainActor
struct ScriptedPurchaseCheck: PurchaseChecking {
    var result: PurchaseResult

    func check(asking: Bool) async -> PurchaseResult { result }
}

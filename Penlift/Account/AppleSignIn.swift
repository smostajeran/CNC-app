import AuthenticationServices
import CNCCore
import CryptoKit
import Foundation

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Asks Apple who is signing in. What comes back goes to the account service unchanged,
/// to be checked there against Apple's keys; the app trusts none of it by itself.
@MainActor
protocol AppleSignInProviding {
    func credential() async throws -> AppleCredential
}

enum AppleSignInError: Error {
    case cancelled
    case failed
}

/// Sign in with Apple, through the system's own sheet.
@MainActor
final class SystemAppleSignIn: NSObject, AppleSignInProviding, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding {
    private var continuation: CheckedContinuation<AppleCredential, Error>?
    private var nonce = ""

    func credential() async throws -> AppleCredential {
        // One sheet at a time.
        guard continuation == nil else { throw AppleSignInError.failed }
        nonce = Self.randomNonce()
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = [.fullName, .email]
        // Apple signs the hash into its token, so a token made for another request is refused.
        request.nonce = SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            controller.performRequests()
        }
    }

    nonisolated func authorizationController(
        controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        let apple = authorization.credential as? ASAuthorizationAppleIDCredential
        let token = apple?.identityToken.flatMap { String(data: $0, encoding: .utf8) }
        let code = apple?.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        let first = apple?.fullName?.givenName
        let last = apple?.fullName?.familyName
        Task { @MainActor in
            guard let token else { return self.finish(.failure(AppleSignInError.failed)) }
            self.finish(.success(AppleCredential(
                identityToken: token, authorizationCode: code, nonce: self.nonce,
                firstName: first, lastName: last
            )))
        }
    }

    nonisolated func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        let cancelled = (error as? ASAuthorizationError)?.code == .canceled
        Task { @MainActor in
            self.finish(.failure(cancelled ? AppleSignInError.cancelled : AppleSignInError.failed))
        }
    }

    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            #if os(macOS)
            return NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
            #else
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first ?? ASPresentationAnchor()
            #endif
        }
    }

    private func finish(_ result: Result<AppleCredential, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }

    private static func randomNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Answers from memory, for the fixtures and the rehearsal.
@MainActor
final class ScriptedAppleSignIn: AppleSignInProviding {
    var next: Result<AppleCredential, Error>

    init(_ next: Result<AppleCredential, Error>) {
        self.next = next
    }

    func credential() async throws -> AppleCredential {
        try next.get()
    }
}

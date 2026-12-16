import XCTest
@testable import CNCCore

/// Making an account, signing in and out, token expiry, renewal and recovery.
final class AccountAuthTests: XCTestCase {
    func testEmailCodeMakesAnAccountAndSignsIn() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)

        let result = try await AccountTests.signIn(app, as: "mina@example.com", on: server)

        XCTAssertTrue(result.isNewAccount)
        XCTAssertTrue(result.customer.id.hasPrefix("cus_"))
        XCTAssertEqual(result.customer.profile.email, "mina@example.com")
        XCTAssertTrue(result.customer.profile.emailVerified)
        XCTAssertEqual(result.customer.identities.map(\.provider), [.email])
        XCTAssertEqual(result.customer.products.map(\.productId), ["penlift"])
        XCTAssertEqual(result.customer.createdAt, server.now)
        let state = await app.service.state
        XCTAssertEqual(state.customer?.id, result.customer.id)
        XCTAssertEqual(app.store.load()?.tokens, result.tokens)

        // The terms and the privacy policy the customer was shown are on record.
        let consents = try await app.service.consents()
        XCTAssertEqual(Set(consents.map(\.kind)), ["terms_of_service", "privacy_policy"])
        XCTAssertTrue(consents.allSatisfy { $0.granted && $0.policyVersion == "2026-12" })
    }

    func testSigningInAgainFindsTheSameAccount() async throws {
        let server = ReferenceAccountServer()
        let first = try await AccountTests.signIn(AccountTests.app(on: server), as: "mina@example.com", on: server)
        let second = try await AccountTests.signIn(AccountTests.app(on: server, platform: .iphone), as: "Mina@Example.com ", on: server)

        XCTAssertFalse(second.isNewAccount)
        XCTAssertEqual(second.customer.id, first.customer.id)
        XCTAssertEqual(server.customerCount, 1)
    }

    func testAStartAnswersTheSameForKnownAndUnknownAddresses() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        try await AccountTests.signIn(app, as: "known@example.com", on: server)
        await app.service.signOut()

        let known = try await app.service.startEmailSignIn("known@example.com")
        let unknown = try await app.service.startEmailSignIn("stranger@example.com")

        XCTAssertEqual(known.resendAfter, unknown.resendAfter)
        XCTAssertEqual(known.expiresAt, unknown.expiresAt)
        // Asking for a code makes no account.
        XCTAssertEqual(server.customerCount, 1)
    }

    func testWrongCodeIsRefusedAndTooManyTriesEndTheCode() async throws {
        let server = ReferenceAccountServer()
        server.codeGenerator = { "123456" }
        let app = AccountTests.app(on: server)
        let challenge = try await app.service.startEmailSignIn("mina@example.com")

        for _ in 0..<5 {
            let error = await thrownError(try await app.service.verifyEmail(challenge, code: "000000"))
            XCTAssertEqual(error, .codeInvalid)
        }
        // Even the right code is refused now.
        let error = await thrownError(try await app.service.verifyEmail(challenge, code: "123456"))
        XCTAssertEqual(error, .codeExpired)
        let state = await app.service.state
        XCTAssertNil(state.customer)
        XCTAssertEqual(server.customerCount, 0)
    }

    func testACodeWorksOnceAndRunsOut() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        let used = try await app.service.startEmailSignIn("mina@example.com")
        let code = try XCTUnwrap(server.latestCode(for: "mina@example.com"))
        try await app.service.verifyEmail(used, code: code)
        let again = await thrownError(try await app.service.verifyEmail(used, code: code))
        XCTAssertEqual(again, .codeExpired)

        let late = try await app.service.startEmailSignIn("other@example.com")
        let lateCode = try XCTUnwrap(server.latestCode(for: "other@example.com"))
        server.advance(by: 11 * 60)
        let expired = await thrownError(try await app.service.verifyEmail(late, code: lateCode))
        XCTAssertEqual(expired, .codeExpired)
    }

    func testCodesAreRateLimitedPerAddress() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        for _ in 0..<5 {
            _ = try await app.service.startEmailSignIn("mina@example.com")
        }
        let error = await thrownError(try await app.service.startEmailSignIn("mina@example.com"))
        guard case .rateLimited(let wait) = error else { return XCTFail("Expected a rate limit, got \(String(describing: error))") }
        XCTAssertEqual(wait, 3600)
        // Another address is not held up.
        _ = try await app.service.startEmailSignIn("other@example.com")
    }

    func testANonAddressIsRefusedBeforeAnythingIsSent() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        for bad in ["", "mina", "mina@", "@example.com", "mina@example", "mi na@example.com"] {
            let error = await thrownError(try await app.service.startEmailSignIn(bad))
            guard case .invalid = error else { return XCTFail("\(bad) was accepted") }
        }
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testAnExpiredAccessTokenIsRenewedWithoutSigningOut() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        let signedIn = try await AccountTests.signIn(app, as: "mina@example.com", on: server)

        server.advance(by: 16 * 60)
        let customer = try await app.service.refreshCustomer()

        XCTAssertEqual(customer.id, signedIn.customer.id)
        let kept = try XCTUnwrap(app.store.load())
        XCTAssertNotEqual(kept.tokens.accessToken, signedIn.tokens.accessToken)
        XCTAssertNotEqual(kept.tokens.refreshToken, signedIn.tokens.refreshToken)
        XCTAssertEqual(kept.tokens.sessionId, signedIn.tokens.sessionId)
    }

    func testAnExpiredAccessTokenAloneGetsNoAnswer() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        let signedIn = try await AccountTests.signIn(app, as: "mina@example.com", on: server)
        server.advance(by: 16 * 60)

        let error = await thrownError(
            try await AccountTests.client(server).call(AccountAPI.me, token: signedIn.tokens.accessToken, as: Customer.self)
        )
        XCTAssertEqual(error, .signedOut)
    }

    func testARefreshTokenWorksOnceAndReuseEndsTheSession() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        let signedIn = try await AccountTests.signIn(app, as: "mina@example.com", on: server)
        let api = AccountTests.client(server)

        let renewed: SessionTokens = try await api.call(AccountAPI.refresh(signedIn.tokens.refreshToken))
        // Someone presents the old refresh token again: it was copied.
        let reuse = await thrownError(try await api.call(AccountAPI.refresh(signedIn.tokens.refreshToken), as: SessionTokens.self))
        XCTAssertEqual(reuse, .sessionRevoked)
        // The session is over for the newest tokens too.
        let after = await thrownError(try await api.call(AccountAPI.me, token: renewed.accessToken, as: Customer.self))
        XCTAssertEqual(after, .sessionRevoked)
    }

    func testAnUnusedSessionRunsOut() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        try await AccountTests.signIn(app, as: "mina@example.com", on: server)

        server.advance(by: 61 * 24 * 60 * 60)
        let error = await thrownError(try await app.service.refreshCustomer())

        XCTAssertEqual(error, .signedOut)
        let state = await app.service.state
        XCTAssertEqual(state, .signedOut(.expired))
        XCTAssertNil(app.store.load())
    }

    func testSignOutEndsTheSessionOnTheService() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        let signedIn = try await AccountTests.signIn(app, as: "mina@example.com", on: server)

        await app.service.signOut()

        let state = await app.service.state
        XCTAssertEqual(state, .signedOut(.chosen))
        XCTAssertNil(app.store.load())
        let api = AccountTests.client(server)
        let access = await thrownError(try await api.call(AccountAPI.me, token: signedIn.tokens.accessToken, as: Customer.self))
        XCTAssertEqual(access, .signedOut)
        let refresh = await thrownError(try await api.call(AccountAPI.refresh(signedIn.tokens.refreshToken), as: SessionTokens.self))
        XCTAssertEqual(refresh, .signedOut)
    }

    func testTheNextLaunchIsStillSignedIn() async throws {
        let server = ReferenceAccountServer()
        let first = AccountTests.app(on: server)
        let signedIn = try await AccountTests.signIn(first, as: "mina@example.com", on: server)

        let relaunched = AccountTests.app(on: server, store: first.store, installation: first.installation)
        let before = server.requests.count
        let state = await relaunched.service.restore()

        XCTAssertEqual(state.customer?.id, signedIn.customer.id)
        XCTAssertEqual(server.requests.count, before, "Restoring a sign-in sent a request")
        let customer = try await relaunched.service.refreshCustomer()
        XCTAssertEqual(customer.id, signedIn.customer.id)
    }

    func testASignInThatCannotBeStoredIsNotKept() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        app.store.refusesToSave = true
        let challenge = try await app.service.startEmailSignIn("mina@example.com")
        let code = try XCTUnwrap(server.latestCode(for: "mina@example.com"))

        let error = await thrownError(try await app.service.verifyEmail(challenge, code: code))

        guard case .invalid = error else { return XCTFail("Expected a refusal") }
        let state = await app.service.state
        XCTAssertNil(state.customer)
    }

    // MARK: Sign in with Apple

    func testAppleSignInIsRefusedUntilAppleConfirmsIt() async throws {
        let server = ReferenceAccountServer()
        let app = AccountTests.app(on: server)
        let credential = AppleCredential(identityToken: "anything", nonce: "n")

        let error = await thrownError(try await app.service.signInWithApple(credential))

        guard case .invalid = error else { return XCTFail("An unverified Apple token signed in") }
        XCTAssertEqual(server.customerCount, 0)
    }

    func testAppleSignInMakesAnAccountAndFindsItAgain() async throws {
        let server = ReferenceAccountServer()
        server.appleVerifier = { credential in
            credential.identityToken == "apple-token-for-mina"
                ? .init(subject: "001234.abc", email: "relay@privaterelay.appleid.com") : nil
        }
        let mac = AccountTests.app(on: server)
        let credential = AppleCredential(identityToken: "apple-token-for-mina", nonce: "n", firstName: "Mina", lastName: "Rahimi")

        let first = try await mac.service.signInWithApple(credential)
        let again = try await AccountTests.app(on: server, platform: .ipad).service
            .signInWithApple(AppleCredential(identityToken: "apple-token-for-mina", nonce: "n2"))

        XCTAssertTrue(first.isNewAccount)
        XCTAssertEqual(first.customer.profile.firstName, "Mina")
        XCTAssertEqual(first.customer.identities.map(\.provider), [.apple])
        XCTAssertFalse(again.isNewAccount)
        XCTAssertEqual(again.customer.id, first.customer.id)
        XCTAssertEqual(again.customer.profile.shownName, "Mina Rahimi")
    }

    func testAnAppleIDJoinsTheAccountThatOwnsItsVerifiedAddress() async throws {
        let server = ReferenceAccountServer()
        server.appleVerifier = { _ in .init(subject: "001234.abc", email: "mina@example.com") }
        let byEmail = try await AccountTests.signIn(AccountTests.app(on: server), as: "mina@example.com", on: server)

        let byApple = try await AccountTests.app(on: server, platform: .iphone).service
            .signInWithApple(AppleCredential(identityToken: "t", nonce: "n"))

        XCTAssertEqual(byApple.customer.id, byEmail.customer.id)
        XCTAssertEqual(Set(byApple.customer.identities.map(\.provider)), [.email, .apple])
        XCTAssertEqual(server.customerCount, 1)
    }

    // MARK: Recovery

    func testRecoveryGetsBackInAndCanEndEveryOtherSession() async throws {
        let server = ReferenceAccountServer()
        let lost = AccountTests.app(on: server, platform: .iphone)
        let account = try await AccountTests.signIn(lost, as: "mina@example.com", on: server)

        let mac = AccountTests.app(on: server)
        let challenge = try await mac.service.startEmailSignIn("mina@example.com", purpose: .recovery)
        let code = try XCTUnwrap(server.latestCode(for: "mina@example.com"))
        let recovered = try await mac.service.verifyEmail(challenge, code: code, revokeOtherSessions: true)

        XCTAssertEqual(recovered.customer.id, account.customer.id)
        XCTAssertFalse(recovered.isNewAccount)
        let error = await thrownError(try await lost.service.refreshCustomer())
        XCTAssertEqual(error, .sessionRevoked)
        let sessions = try await mac.service.sessions()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertTrue(sessions[0].isCurrent)
    }
}

# Accounts in Penlift: handover for the Software Business OS developer

> **Superseded in part.** On 18 December 2026 the owner decided Penlift accounts live
> on the Sasan Platform. Read [platform.md](platform.md) first: it says how the app is
> connected now and what is still missing. This page still holds for Sign in with Apple,
> purchases and the release checklist, and describes the version 1 contract, which no
> longer ships.

Penlift (macOS, iPadOS, iOS) now has an optional customer account: sign-in, a profile, a
list of the customer's devices, a list of their plotters, purchase information, and
privacy controls. The app side is finished and tested. **The account service does not
exist yet.** Until it does, and its address is put in the app, accounts are switched off
and the app sends nothing.

Your job is to build the service that answers [the version 1 contract](api-v1.md).

## What is where

| Layer | Files | Notes |
|---|---|---|
| Contract and records | `CNCCore/Sources/CNCCore/Account/AccountAPI.swift`, `AccountModels.swift` | Every call and every JSON shape. Plain Swift, no Apple frameworks, runs on Linux. |
| Client logic | `CNCCore/Sources/CNCCore/Account/AccountService.swift` | Token renewal, sign-in and sign-out, device registration, all calls. Storage and network are protocols. |
| Reference server | `CNCCore/Sources/CNCCore/Account/ReferenceAccountServer.swift` | In-memory implementation of every rule in the contract. Tests and the app's demonstration mode use it. **Not a production server**: no database, no real email, Apple checks are stubs. |
| Tests | `CNCCore/Tests/CNCCoreTests/Account*.swift` | 57 tests: sign-in, authorization, devices, offline, profile. |
| App: platform | `Penlift/Account/AccountPlatform.swift`, `AppleSignIn.swift`, `PurchaseCheck.swift` | `URLSession` transport, Keychain, device facts, Sign in with Apple, StoreKit. |
| App: state | `Penlift/Account/AccountModel.swift` | What the screens show. |
| App: screens | `Penlift/Account/SettingsView.swift`, `SettingsPanes.swift`, `SignInViews.swift` | Settings: Profile, My Devices, My Plotters, Purchase Information, Privacy & Security, Sign Out. |
| App: rehearsal | `Penlift/Account/AccountFixtures.swift` | Scenes for screenshots, and an end-to-end rehearsal that runs in the built app. |

## Connecting a service

1. Build a service that answers `/v1` as described in [api-v1.md](api-v1.md).
2. Put its HTTPS address in both `Info.plist` files, key `PenliftAccountServiceURL`
   (`Penlift/Info.plist`, `PenliftMobile/Info.plist`). The app appends `/v1/...`.
   An empty value, or anything that is not HTTPS, leaves accounts off.
3. Nothing else in the app changes. There is no secret, key or client ID in the app, and
   none is needed: the service identifies a session by the tokens it issued.

To check a service against the contract before the app meets it, replay the test suite's
scenarios against it. `AccountTestSupport.swift` builds the client on any
`AccountHTTPTransport`, so a transport that forwards to your staging server turns the 57
tests into a conformance suite. The parts that read the reference server's internals
(the code it "emailed", its clock) need a staging-only equivalent on your side.

## What the service must do

The contract has the detail. The parts that are easy to get wrong:

**Ownership.** Every `/me/...` call is scoped to the session's customer by the service.
Another customer's record ID answers 404, never 403, and never the record.
`AccountAuthorizationTests` is the list of cases.

**Sessions.** 15-minute access tokens, single-use rotating refresh tokens, 60 days of
idleness. Revocation must take effect on the next call, not when the access token runs
out: check the session on every request. A reused refresh token ends the session.
Store tokens hashed.

**Email codes.** 6 digits, 10 minutes, 5 wrong tries, 5 codes per address per hour, and an
identical answer whether or not the address has an account. The same flow creates an
account, signs in, and recovers one.

**Sign in with Apple.** Verify the identity token with Apple's public keys, including the
SHA-256 nonce. Exchange the authorization code and keep Apple's refresh token so the
sign-in can be revoked when the account is deleted (App Store Review Guideline 5.1.1(v)).

**Devices.** `PUT /me/devices/by-installation/{installation_id}` is an upsert on
(customer, installation ID). A device record is not a session: signing out, expiry and
revocation leave it in place, and removing it must not touch entitlements.

**Purchases.** Verify the StoreKit `AppTransaction` JWS with Apple's certificate chain and
check the bundle ID `ae.one52.penlift`. An entitlement is a record for the customer to
see. No Penlift feature depends on it.

**Deletion.** `DELETE /me` ends every session, removes every record, revokes the Apple
sign-in, and leaves one anonymous `account_deleted` event.

**Audit.** Record the event kinds listed in the contract. They are shown to the customer
under Privacy & Security.

## What the app guarantees

These are tested, and the service can rely on them.

- **Accounts are optional.** Nothing in Penlift is gated on being signed in. Plotting,
  projects, calibration and Generate never call the account service.
- **Nothing is sent without an account action.** At launch the app only reads its own
  Keychain. It contacts the service when the customer opens Settings while signed in, or
  presses something in Settings. There is no background refresh and no analytics.
- **Signed out means silent.** A signed-out copy sends nothing at all.
- **Only account data is sent.** Never artwork, projects, G-code, the plotter's serial
  port, host name, address or Wi-Fi details, calibration, or the Claude API key. A plotter
  is described by six facts; the test `testAPlotterRecordCarriesNoConnectionOrCalibration`
  and the app rehearsal check the bytes sent.
- **Device identity.** A random UUID the app makes once and keeps in the Keychain. No
  serial number, MAC address, advertising identifier or fingerprint. Reinstalling the app
  on iOS can keep it (Keychain survives); erasing the device does not.
- **Credentials.** Tokens live only in the Keychain, readable only while the device is
  unlocked, never synced to iCloud, never written to logs, preferences or exports.
- **HTTPS only.** The client cannot be built on a non-HTTPS address, and the transport
  refuses one as well. App Transport Security is left at its defaults.
- **Remote sign-out is safe.** When the service answers `session_revoked`, the app forgets
  its tokens and tells the customer. Projects, plotter settings and the App Store purchase
  on that device are untouched.

## Demonstration mode

Debug builds accept a launch argument, `--account-demo`, which runs the whole feature
against the in-memory reference server inside the app. The sign-in card then shows the
code that would have been emailed. It is compiled out of Release builds (`#if DEBUG`),
makes no network connection, and grants nothing: there is nothing in Penlift for an
account to unlock.

## Verified

Run on 16 December 2026, Xcode 27.3, macOS 27.2.

| Check | Result |
|---|---|
| `swift test --package-path CNCCore` | 682 tests, 0 failures. 57 are the account's; the other 625 are the tests Penlift already had. |
| Mac app builds (`Penlift` scheme, Debug) | Succeeded. |
| iPhone and iPad app builds (`scripts/build-ios.sh simulator` and `device`) | Both succeeded. The device build is compiled unsigned and was not installed on a device. |
| Mac rehearsals (`Penlift --render-snapshots`) | All six pass: the five that existed before and the new account rehearsal. |
| iPhone and iPad rehearsals (`scripts/render-ios-snapshots.sh`, simulator) | All four pass: the three that existed before and the account rehearsal. |
| Screen-reader pass (Mac) | Every Settings scene is read, with all other screens. |
| Mac app launch with `--account-demo` | Starts and stays running. The Settings window, its menu command and the sidebar entry were not clicked through by hand. |

Screens, drawn by the built apps from the fixtures, are in [screenshots/](screenshots/):
Mac (sign-in, code, profile, devices, plotters, purchase, privacy, signed out remotely,
offline, error, unavailable, empty), iPhone (settings list, sign-in, profile, devices) and
iPad (profile, devices, privacy). The full sets are written to `build/snapshots` and
`build/ios-snapshots` by the two snapshot runs.

How each acceptance criterion is covered:

| # | Criterion | Evidence |
|---|---|---|
| 1 | Plotting works without login | Existing rehearsals and tests unchanged and passing; `AccountOfflineTests`; rehearsal step "open workspace unchanged". |
| 2 | Create account, sign in, update profile | `AccountAuthTests`, `AccountProfileTests`; app rehearsal. |
| 3 | Same profile on every platform | Rehearsal signs in as Mac then iPad and compares; `testTheProfileCanBeFilledInAndIsTheSameOnEveryDevice`. |
| 4 | Customers cannot reach each other's records | `AccountAuthorizationTests` (6 tests, every record type). |
| 5 | A device appears once | `AccountDeviceTests` (register twice, sign out and in again). |
| 6 | Current device identified | `AccountDeviceTests`; rehearsal checks exactly one `is_current`. |
| 7 | Remote revocation stops API access | `AccountAuthTests`, `AccountDeviceTests`: the next call fails with `session_revoked`, with an unexpired access token. |
| 8 | Removing a device keeps files and purchase | `AccountDeviceTests` (entitlements unchanged); the app has no code path from device removal to local files. |
| 9 | Outages do not stop plotting | `AccountOfflineTests`; rehearsal takes the server offline. |
| 10 | Nothing sent silently | `AccountOfflineTests` count requests while signed out and at launch; plotter payload test. |
| 11 | Deletion revokes sessions and removes data | `AccountProfileTests`; rehearsal checks zero customers and zero records afterwards. |
| 12 | All tests pass | See the first table. |
| 13 | Existing architecture intact | Core stays platform-neutral; app changes outside `Penlift/Account/` are a few lines each in ten files. |

Criteria 2, 3, 4, 7 and 11 are verified against the reference server. They need verifying
again against the real service.

## Unresolved dependencies

Nothing below can be closed from the app repository.

| # | Dependency | Owner | Blocks |
|---|---|---|---|
| 1 | The account service itself, with its database, at an HTTPS address. On 18 December 2026 the owner decided accounts live on the Sasan Platform; see [platform.md](platform.md) for what that still needs | Owner / Software Business OS | Everything online |
| 2 | Transactional email on the platform, for the confirmation link and the reset code (an email provider account, sender domain, SPF/DKIM) | Owner / Software Business OS | Creating an account |
| 3 | Apple: enable Sign in with Apple for `ae.one52.penlift`, a Services key for token exchange and revocation, new provisioning profiles | Owner (Apple Developer account) | Sign in with Apple |
| 4 | App: add the `com.apple.developer.applesignin` entitlement (value `Default`) to both targets and set `PenliftAppleSignInEnabled` to true. Left off on purpose: with the entitlement and no capability on the App ID, signing fails | App developer, after 3 | Sign in with Apple |
| 5 | App Store Server verification of `AppTransaction` (Apple root certificates, bundle ID check) | Software Business OS | Linked purchases |
| 6 | Pages at `https://penlifts.com/terms`, `/privacy` and `/support` | Owner | Release |
| 7 | An approved retention policy. The app and contract assume: everything deleted at once, one anonymous tombstone kept. Backups, legal holds and the tombstone's lifetime are undecided | Owner | Release |
| 8 | Privacy policy text and App Store privacy answers; drafts in [privacy.md](privacy.md) | Owner | Release |
| 9 | Policy version strings. The app sends `2026-12` for both; they should come from the published policies | Owner | Release |
| 10 | A privacy manifest for the Mac target if the Mac app goes to the Mac App Store (the iOS one is updated) | App developer | Mac App Store |
| 11 | Decision: may one App Store purchase be linked to more than one account? The reference server allows it | Owner | Linked purchases |
| 13 | An Anthropic API key for Penlift's AI, entered by the owner into the AI relay's settings and never into this repository | Owner | Penlift's AI |
| 14 | Penlift's AI limits. The rules default to 5 requests a day and 30 a month per account and a $50 monthly budget for everyone; the cost of a real request has not been measured | Owner | Penlift's AI |
| 12 | penlifts.com sign-in for the same accounts. The contract is client-neutral, but a web client needs its own session rules (cookies, CSRF) | Software Business OS | Web |

## Known limits

- Signing out with no connection clears the device at once, but the service's session
  lives on until it expires or is revoked from another device. The app says so.
- The profile's email address cannot be changed in version 1.
- The list of security events is the latest 50; there is no paging.
- Screens are English only, like the rest of Penlift. The preferred language is stored for
  the service's emails.
- The real Sign in with Apple sheet and a real StoreKit purchase record have not been
  exercised: both need the capability and a signed build. Their code paths are covered
  with scripted stand-ins.

**Not published.** Nothing has been submitted to the App Store or TestFlight, and nothing
should be until the owner approves.

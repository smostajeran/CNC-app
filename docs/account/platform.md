# Penlift accounts on the Sasan Platform

On 18 December 2026 the owner decided that Penlift accounts live on the **Sasan
Platform**, the Software Business OS back end the owner already runs, and not in a
separate Penlift account service. This page says what that means for the app, what is
done, and what is still missing. It replaces the plan in [handover.md](handover.md) for
everything except Sign in with Apple and purchases, which are unchanged there.

## What a customer sees

- **Sign in** with an email address and a password. **Create an Account** asks for a
  name, an email address and a password of at least 12 characters, then sends a link to
  confirm the address. **Forgot Password?** emails a one-time code and takes a new
  password.
- **Generate** and **Write** open on that sign-in. There is no API key to make. The key
  field is behind **Use my own Anthropic API key**, closed until someone asks for it.
- **Settings** shows Profile (name, address, change password), My Devices (listed when
  they sign in; remove one to sign it out), Purchase Information, and Privacy & Security.

Every part of Penlift still works with no account and no internet.

## How the app is connected

Two addresses, in both `Info.plist` files (`Penlift/Info.plist`,
`PenliftMobile/Info.plist`). Both are empty in this repository, which leaves accounts
and Penlift's AI switched off.

| Key | What it is |
|---|---|
| `PenliftAccountServiceURL` | The platform's HTTPS address. The app calls `/v1/customer/...` on it. |
| `PenliftAIServiceURL` | The Penlift AI relay's HTTPS address. Empty leaves Penlift's AI off while accounts still work. |

There is no secret, key or client ID in the app.

| Layer | Files |
|---|---|
| What a service offers | `CNCCore/Sources/CNCCore/Account/AccountBackend.swift` (`AccountBackend`, `AccountCapabilities`) |
| Client for the platform | `CNCCore/Sources/CNCCore/Account/Platform/PlatformAccountService.swift` |
| Stand-in for tests and the demonstration | `CNCCore/Sources/CNCCore/Account/Platform/ReferencePlatformServer.swift`, written from the platform's published contract. **Not the platform.** |
| Tests | `CNCCore/Tests/CNCCoreTests/PlatformAccountTests.swift` |
| Screens | `Penlift/Account/PasswordSignInViews.swift`, and the Settings panes, which show only what `AccountCapabilities` says the service offers |
| Run-through in the built app | `Penlift/Account/PlatformAccountFixtures.swift` (`PlatformAccountRehearsal`) |

The version 1 contract ([api-v1.md](api-v1.md)), its client (`AccountService`) and its
reference server are still in the repository and still tested. Nothing ships on them.
They hold the parts the platform has no place for yet, and can be removed once those are
settled.

## What the platform offers, and what the app hides

| | Platform today | In the app |
|---|---|---|
| Email and password sign-in, confirm address, reset and change password | Yes | Shown |
| Devices: one per sign-in, list, remove | Yes | Shown |
| Purchases checked with Apple | Yes, when configured | Shown read-only; linking is hidden until tried against the platform |
| Sign in with Apple | No | Hidden |
| Editing the profile, profile picture | No | Hidden |
| Plotters on the account | No | Section hidden |
| Renaming a device, signing another device out without removing it, list of sign-ins | No | Hidden |
| Email preferences, activity log | No | Hidden |
| Delete my account, with the password | Once the platform's deletion call is merged and deployed | Shown under Privacy & Security |
| Export my data | No | Replaced by "write to us" |
| AI for Generate and Write | No | Through the Penlift AI relay, below |

## Penlift's AI

A small relay, separate from the platform, so that a customer needs no Anthropic
account. It is in `PenliftAIRelay/`; [relay.md](relay.md) has its settings and how to host it.

1. The app sends the request with the customer's platform sign-in to
   `<relay>/v1/customer/products/penlift/ai/messages`. The body is the kind (drawing or
   summary) and the conversation; it carries no instructions for the model.
2. The relay asks the platform whether that sign-in is good, checks the customer's
   allowance and the monthly budget, adds Penlift's own instructions, and passes the
   request to Anthropic with a key only the relay holds.
3. The answer streams back unchanged. The relay keeps a count of requests and their size
   in tokens. It does not keep what was sent or what came back.

`GET <relay>/v1/customer/products/penlift/ai` answers the allowance left.

Defaults in the rules (`AILedger` in `CNCCore/Sources/CNCCore/Account/AccountAI.swift`):
5 requests a day and 30 a month per account, and a $50 monthly budget for everyone. At
the budget, AI stops and the app offers a key of one's own.

## Still missing

Nothing below can be closed from this repository.

| # | What | Who | Blocks |
|---|---|---|---|
| 1 | Customer sign-in switched on in the platform. On 18 December 2026 its public status call answered `not_configured` for sign-in, sign-up and password recovery | Owner / Software Business OS | Everything online |
| 2 | An email sender on the platform, for the confirmation link and the reset code. The platform has none built in | Software Business OS | Creating an account, resetting a password |
| 3 | Penlift switched on as a product on the platform, with its device limit | Owner | Signing in from Penlift |
| 4 | The Penlift AI relay hosted, with its address in the app. The relay is built and tested ([relay.md](relay.md)); it runs nowhere yet | Owner (hosting) | Penlift's AI |
| 5 | An Anthropic API key, entered by the owner into the relay's settings and never into this repository | Owner | Penlift's AI |
| 6 | Deleting an account from inside the app (App Store Review Guideline 5.1.1(v)). The app side is done; the platform's call (`POST /v1/customer/me/delete`, with the password) is written and tested but not merged or deployed. An account whose address was never confirmed cannot sign in, so it cannot be deleted this way | Owner (review and merge) | Release with accounts |
| 7 | Exporting the account's data | Software Business OS | Release with accounts |
| 8 | Sign in with Apple on the platform. Guideline 4.8 does not require it for an app's own email-and-password accounts, so it is optional | Software Business OS | Nothing |
| 9 | The cost of a real AI request, measured, before the allowance is opened to the public | App developer, with the relay | Public release of Penlift's AI |

## Not checked

- The app has only met the stand-in. No request from it has reached the real platform.
- No real email and no real Anthropic request. The relay has run only on a Mac, against
  stand-ins.

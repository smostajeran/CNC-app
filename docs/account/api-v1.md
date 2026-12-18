# Penlift account API, version 1

The contract between the Penlift apps (macOS, iPadOS, iOS) and Software Business OS, the
customer identity authority. The app side is implemented and tested against it. The
service side is to be built by the Software Business OS developer; see
[handover.md](handover.md).

Two things in the repository are the contract in executable form, and win over this page if
they ever disagree:

- `CNCCore/Sources/CNCCore/Account/AccountAPI.swift` and `AccountModels.swift`: every call
  and every record, as the app sends and reads them.
- `CNCCore/Sources/CNCCore/Account/ReferenceAccountServer.swift`: an in-memory
  implementation of every rule on this page, exercised by 57 tests.

## Conventions

| | |
|---|---|
| Base | `https://<host>/v1`. The app refuses any address that is not HTTPS. |
| Bodies | JSON, UTF-8, `snake_case` field names. |
| Dates | ISO 8601 in UTC, to the second: `2026-12-11T14:40:00Z`. |
| Auth | `Authorization: Bearer <access token>` on every call marked **auth**. |
| Client | `User-Agent: Penlift/<version> (<mac\|ipad\|iphone>)`. No cookies. |
| Lists | Wrapped: `{"items": [...]}`, so fields can be added beside the list later. |
| IDs | Opaque strings with a prefix: `cus_`, `ses_`, `dev_`, `plt_`, `ent_`, `con_`, `evt_`. Never reused. |
| Unknown fields | Ignored by the app. Adding a field is not a breaking change; removing or renaming one is, and needs `/v2`. |

### Errors

Every answer outside 2xx has this body:

```json
{ "error": { "code": "code_invalid", "message": "That code is not right.", "retry_after": 30 } }
```

`message` is shown to the customer for 400, 409, 413 and 422, so write it for them.
`retry_after` (seconds) is optional and used with 429.

| Status | `code` | The app's reaction |
|---|---|---|
| 400 | `code_invalid` | "That code is not right." |
| 400 | `apple_token_invalid`, `bad_request`, `confirmation_required` | Shows `message`. |
| 401 | `token_expired` | Renews the tokens once and repeats the call. |
| 401 | `session_revoked` | Forgets its tokens; tells the customer this device was signed out. |
| 401 | `unauthorized` | Forgets its tokens; shows the sign-in card. |
| 403 | `recent_sign_in_required` | "Sign in again before doing this." |
| 403 | `forbidden` | "The account service refused this request." |
| 404 | `not_found` | "That is no longer on your account." Also the answer for another customer's record. |
| 409 | `limit_reached` | Shows `message`. |
| 410 | `code_expired` | "That code can no longer be used. Ask for a new one." |
| 413 | `too_large` | Shows `message`. |
| 422 | `validation_failed`, `purchase_not_verified` | Shows `message`. |
| 429 | `rate_limited`, `too_many_attempts` | "Too many tries. Wait N seconds." |
| 5xx | any | "The account service had a problem." Nothing local changes. |

## Authorization rules (enforced by the service, never by the app)

1. A session belongs to one customer. Every `/me/...` call reads and writes that
   customer's records only.
2. A record ID that belongs to another customer answers **404**, the same as an ID that
   does not exist. The service must not reveal that it exists.
3. A copy of the app can register only itself: `PUT /me/devices/by-installation/{id}`
   answers **403** unless `{id}` equals the installation ID its session was opened with.
4. An access token is refused from the moment its session ends, whatever its own expiry
   says. Revocation is checked on every call.
5. Nothing in the app is trusted. Apple identity tokens and App Store purchase records are
   verified with Apple by the service.

## Sessions and tokens

- Access token: opaque or JWT, the app does not look inside. Lifetime **15 minutes**.
- Refresh token: opaque, single use, replaced on every refresh. A session ends when its
  refresh token has not been used for **60 days**.
- **Reuse detection:** presenting a refresh token that was already used ends the session
  (`session_revoked`) and records `refresh_token_reused`. It means the token was copied.
- A session records the installation ID, platform and app version it was opened with. It
  is tied to a registered device only by that installation ID, and only once the customer
  registers the device. Sessions come and go; device records stay.
- Session status: `active`, `signed_out` (ended on the device), `revoked` (ended from
  elsewhere, or by the service), `expired`.

The app keeps both tokens in the Apple Keychain (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`,
not synced). It renews the access token 30 seconds before it runs out, and once more on a
`token_expired` answer.

## Calls

### Signing in

#### `POST /auth/email/start`

Sends a 6-digit code to an address. The same call signs in an existing customer and makes
an account for a new one.

```json
{ "email": "mina@example.com", "purpose": "sign_in",
  "client": { "product_id": "penlift", "app_version": "1.3 (13)", "platform": "mac",
              "installation_id": "5c0e…", "locale": "en-AE" } }
```

`purpose` is `sign_in` or `recovery`. **202**:

```json
{ "challenge_id": "chl_…", "expires_at": "2026-12-11T14:50:00Z", "resend_after": 30 }
```

Rules: the answer is the same whether or not the address has an account (no enumeration).
Codes last **10 minutes**, allow **5** wrong tries, and at most **5** are sent per address
per hour (then 429 with `retry_after`). Addresses are compared case-insensitively.
A `recovery` code is sent only if the address has an account, and the answer still looks
the same.

#### `POST /auth/email/verify`

```json
{ "challenge_id": "chl_…", "code": "482913", "client": { … },
  "accepted_policies": { "terms": "2026-12", "privacy": "2026-12" },
  "revoke_other_sessions": false }
```

**200** `SignInResult`:

```json
{ "tokens": { "session_id": "ses_…", "access_token": "…",
              "access_token_expires_at": "2026-12-11T14:55:00Z", "refresh_token": "…" },
  "customer": { … },
  "is_new_account": true }
```

A new account records a consent for each accepted policy version. `revoke_other_sessions`
is honoured for a `recovery` challenge: every other session of the customer ends first.
A code works once and only for the challenge it was sent for.

#### `POST /auth/apple`

```json
{ "credential": { "identity_token": "<JWT from Apple>", "authorization_code": "…",
                  "nonce": "<raw nonce>", "first_name": "Mina", "last_name": "Rahimi" },
  "client": { … }, "accepted_policies": { … } }
```

**200** `SignInResult`. The service must verify `identity_token` against Apple's keys:
signature, `iss` = `https://appleid.apple.com`, `aud` = `ae.one52.penlift`, expiry, and
`nonce` claim = SHA-256 of the raw nonce, hex. The customer is found by Apple's `sub`. If
Apple shares a verified address that already has an account, the Apple identity is added to
that account rather than making a second one. Names arrive only on the first sign-in.
Keep the refresh token Apple returns for `authorization_code`: it is needed to revoke the
Apple sign-in when the account is deleted.

#### `POST /auth/token/refresh`

`{ "refresh_token": "…" }` → **200** `tokens` object as above, both tokens new.

#### `POST /auth/sign-out` (auth)

Ends the calling session (`signed_out`). **204**.

### The customer

#### `GET /me` (auth) → `Customer`

```json
{ "id": "cus_bdc594b0aa103", "created_at": "2026-12-11T14:40:00Z",
  "profile": { "first_name": "Mina", "last_name": "Rahimi", "display_name": "Mina Rahimi",
               "email": "mina@example.com", "email_verified": true,
               "country": "AE", "language": "en", "image_version": "3",
               "communication": { "product_updates": true, "tips_and_tutorials": false, "offers": false } },
  "identities": [ { "id": "idn_…", "provider": "email", "label": "mina@example.com",
                    "added_at": "…", "last_used_at": "…" } ],
  "products": [ { "product_id": "penlift", "product_name": "Penlift",
                  "first_used_at": "…", "last_used_at": "…" } ] }
```

`products` is the customer-product association: a row appears the first time a product's
app signs in (`client.product_id`). A second product needs no change to the contract.

#### `PATCH /me/profile` (auth) → `Customer`

Any of `first_name`, `last_name`, `display_name` (≤ 80 characters), `country` (ISO 3166-1
alpha-2), `language` (BCP 47), `communication`. A missing field is left alone; an empty
string clears `country` or `language`. The email address is not changed here. A change to
`communication` records a consent row per changed preference.

#### `GET | PUT | DELETE /me/profile/image` (auth)

`PUT` takes the raw bytes with `Content-Type: image/jpeg` or `image/png`, at most 1 MB, and
answers the `Customer` with a new `image_version`. `GET` answers the bytes. The app sends
a 512-pixel square JPEG with the original's metadata removed.

#### `POST /me/export` (auth) → `AccountExport`

Everything held about the customer: `format_version`, `exported_at`, `customer`,
`devices`, `sessions`, `plotters`, `entitlements`, `consents`, `security_events`. Never any
token or secret.

#### `DELETE /me` (auth)

Body `{ "confirmation": "delete my account" }` → **204**. Ends every session, removes every
record of the customer, revokes the Apple sign-in, and keeps one anonymous
`account_deleted` record (a time, no customer ID, no personal data) for the audit trail.
The service may answer 403 `recent_sign_in_required` if the session is older than its
policy allows; the app then asks the customer to sign in again.

### Devices and sessions

A device record is a copy of the app its owner chose to list. It is keyed on
(customer, `installation_id`). The installation ID is a random UUID the app makes for
itself and keeps in the Keychain; it is not a serial number, MAC address or fingerprint.

`RegisteredDevice`:

```json
{ "id": "dev_…", "installation_id": "5c0e…", "name": "Studio MacBook Pro",
  "platform": "mac", "model": "Mac15,6", "os_version": "macOS 27.2", "app_version": "1.3 (13)",
  "registered_at": "…", "last_authenticated_at": "…",
  "session_status": "active", "is_current": true }
```

`session_status` is that of the device's most recent session. `is_current` is true for the
record whose installation ID matches the calling session.

| Call | Does | Answer |
|---|---|---|
| `GET /me/devices` | Lists the customer's devices. | 200 list |
| `PUT /me/devices/by-installation/{installation_id}` | Registers this copy, or updates its record. Body: `name`, `platform`, `model?`, `os_version`, `app_version`. **Idempotent**: repeating it never makes a second record. | 201 new, 200 existing |
| `PATCH /me/devices/{id}` | `{ "name": "…" }` (≤ 60 characters). | 200 device |
| `DELETE /me/devices/{id}` | Removes the record and ends its sessions. Touches no entitlement. | 204 |
| `POST /me/devices/{id}/revoke-sessions` | Ends the device's sessions. The record stays, with `session_status` `revoked`. | 204 |
| `GET /me/sessions` | Lists sessions, each with `device_id` / `device_name` when its copy is registered. | 200 list |
| `DELETE /me/sessions/{id}` | Ends one session. | 204 |
| `POST /me/sessions/revoke-others` | Ends every session except the caller's. | 204 |

Signing in again on a registered device updates `last_authenticated_at` and
`app_version` on its record; it never creates a record.

### Plotters

Plotting hardware is separate from Apple devices. The app sends exactly six facts and
nothing about how the plotter is reached:

```json
{ "nickname": "Studio TA-4", "model": "TA-4", "controller": "1.3a.20211103",
  "travel_x_mm": 390, "travel_y_mm": 200, "pen_lift": "motor" }
```

| Call | Does | Answer |
|---|---|---|
| `GET /me/plotters` | Lists the customer's plotters. | 200 list |
| `POST /me/plotters` | Adds one. The service fills `compatibility` (`supported`, `unverified`, `unsupported`, with an optional `note`) from its own list of models. | 201 plotter |
| `PATCH /me/plotters/{id}` | `{ "nickname": "…" }` | 200 plotter |
| `DELETE /me/plotters/{id}` | Removes it. | 204 |

The service must not add fields for serial ports, host names, IP addresses, Wi-Fi names,
passwords or calibration values. The app would not send them.

### Purchases

An entitlement belongs to the customer, not to a device, and is never removed by removing
a device or ending a session.

| Call | Does | Answer |
|---|---|---|
| `GET /me/entitlements` | Lists the customer's entitlements. | 200 list |
| `POST /me/entitlements/app-store` | `{ "product_id": "penlift", "signed_app_transaction": "<JWS from StoreKit>" }`. The service verifies the JWS with Apple's certificates (App Store Server Library), checks the bundle ID, and stores the result. | 201 entitlement |

```json
{ "id": "ent_…", "product_id": "penlift", "source": "app_store", "status": "verified",
  "original_purchase_date": "…", "original_app_version": "1.0",
  "environment": "Production", "verified_at": "…" }
```

No Penlift feature is gated on an entitlement. The App Store, not this service, decides
whether a copy of the app may run.

### Penlift's AI

A signed-in customer can ask Penlift's AI for a drawing or a summary without a Claude key
of their own. The service holds the key and writes the instructions; the app sends only
the conversation.

| Call | What it does | Success |
|---|---|---|
| `GET /me/ai` (auth) | Whether this account can ask now, and what it has used. | 200 `AIAllowance` |
| `POST /me/ai/messages` (auth) | Asks Claude. Body: `{ "kind": "drawing" \| "summary", "turns": [{ "role": "user" \| "assistant", "text": "…" }] }`. | 200 `text/event-stream` |

`AIAllowance` is `{ available, reason?, daily_limit, daily_used, monthly_limit, monthly_used, resets_at? }`,
with `reason` one of `allowance_used`, `paused` or `not_configured`. Days and months are counted in UTC.

Rules for `POST /me/ai/messages`:

- The turns start with the customer, alternate, and end with the customer. At most 9 turns;
  at most 40,000 characters for a drawing and 120,000 for a summary.
- The service sets the model, the system prompt for the kind, and every other setting.
  Nothing in the body can change them.
- The answer is Claude's Messages API event stream, passed through unchanged, so the app
  reads it exactly as it reads Claude directly.
- A request counts against the allowance when it is accepted. If Claude returns nothing,
  it is given back.
- The service adds what each request cost to the month's spend. At the ceiling the AI
  pauses for every account until the next month.
- The service keeps who asked, when, and how many tokens. It does not keep the turns or the answer.

| Status | `code` | Meaning |
|---|---|---|
| 409 | `ai_allowance_used` | This account's day or month is used up. `message` says which; `retry_after` says when it returns. |
| 413 | `too_large` | The turns are too long. |
| 422 | `validation_failed` | The turns are empty, out of order or too many. |
| 503 | `ai_paused` | The service reached its monthly ceiling. |
| 503 | `ai_not_configured` | The service has no key for Claude. |
| 503 | `ai_unavailable` | Claude did not answer. The request was not counted. |

In code: `AccountAI.swift` for the types and checks, and `beginAI` / `finishAI` on the
reference server for a service that streams the answer.

### Consents and security events

- `GET /me/consents` → list of `{ id, kind, granted, policy_version?, recorded_at }`.
  Kinds: `terms_of_service`, `privacy_policy`, `product_updates`, `tips_and_tutorials`,
  `offers`. Rows are appended, never edited.
- `GET /me/security-events` → the latest 50 `{ id, kind, occurred_at, session_id?, detail? }`,
  newest first. Kinds the app has words for: `account_created`, `sign_in`, `sign_out`,
  `sign_in_failed`, `session_revoked`, `sessions_revoked`, `refresh_token_reused`,
  `device_registered`, `device_renamed`, `device_removed`, `profile_updated`,
  `plotter_added`, `plotter_removed`, `purchase_verified`, `data_exported`,
  `account_deleted`. An unknown kind is shown with its underscores as spaces.

## Data model

| Entity | Key fields | Notes |
|---|---|---|
| User (`Customer`) | `id`, `created_at` | One per person. |
| User profile | names, `email`, `email_verified`, `country`, `language`, `image_version`, `communication` | One per user. |
| Authentication identity | `provider` (`apple` \| `email`), subject or address, `added_at`, `last_used_at` | Many per user; unique per provider and subject. |
| Product | `id`, `name`, `platforms` | `penlift` is the first. |
| Customer-product association | `product_id`, `first_used_at`, `last_used_at` | Created at first sign-in from that product. |
| Registered device | `installation_id`, `name`, `platform`, `model`, `os_version`, `app_version`, `registered_at`, `last_authenticated_at` | Unique on (user, `installation_id`). |
| Authentication session | tokens (hashed at rest), `installation_id`, `platform`, `app_version`, `created_at`, `last_used_at`, `expires_at`, `status` | Independent of device records. |
| Purchase entitlement | `product_id`, `source`, `status`, Apple's original transaction ID, dates | Unique on (source, original transaction ID). |
| Plotter profile | the six facts, `compatibility`, `added_at` | Many per user. |
| Consent record | `kind`, `granted`, `policy_version`, `recorded_at` | Append-only. |
| Security audit event | `kind`, `occurred_at`, `session_id`, `detail` | Append-only; survives account deletion only as the anonymous tombstone. |

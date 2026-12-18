# Accounts: privacy policy and App Store disclosure drafts

Drafts for the owner to review, with legal advice where needed. **Neither is published.**
Both must be in place before a build with `PenliftAccountServiceURL` set is released.
Until then Penlift's current disclosures stay correct, because the app sends nothing.

## What the app does, as built

| | |
|---|---|
| Account | Optional. Every part of Penlift works without one and without the internet. |
| When the service is contacted | When the customer signs in, opens Settings while signed in, or presses something in Settings. Never at launch, never in the background. |
| Sent at sign-in | On the Sasan Platform ([platform.md](platform.md)): email address and password, the device's name and kind (Mac, iPad, iPhone), the app version, a random installation ID made by the app. Creating an account also sends the name typed. |
| Sent when the customer chooses | Name, display name, profile picture, country, language. Device name, model and system version when a device is registered. For a plotter: nickname, model, firmware version, drawing area and pen-lift type. Apple's signed purchase record when a purchase is linked. Email preferences. |
| Sent when the customer uses Penlift's AI | Only for a customer who is signed in, has no Claude key saved, and presses Generate or asks Write for a summary: the description typed, or the words to summarise, and the conversation so far. The service adds its instructions, passes the request to Anthropic and passes the answer back. It keeps a count of requests and their size in tokens for the allowance and the budget. It does not keep the words sent or the answer. |
| Never sent | Artwork, projects, G-code, how the plotter is reached (serial port, address, Wi-Fi), calibration, the Claude API key, contacts, location, usage or diagnostics. |
| Tracking | None. No analytics, no advertising identifiers, no third-party SDKs. |
| Stored on the device | Sign-in tokens and the installation ID, in the Keychain, not synced to iCloud. |
| Export | Not in the app yet: the platform has no call for it. The app says to write to support. |
| Deletion | Settings → Privacy & Security → Delete Account, with the password. The platform removes the account, every sign-in, the password, the device list and purchase records at once, and keeps nothing that names the customer. Needs the platform's deletion call deployed ([platform.md](platform.md), item 6). The AI relay keeps its request counts under the customer's random ID, which then matches nothing. |

## Privacy policy: text to add (draft)

This draft was written for the version 1 contract. With accounts on the Sasan Platform
the account keeps less: email address, name, password (stored hashed by the platform),
the devices that signed in, and purchase records. The paragraphs on pictures, plotters,
email preferences and sign-in codes do not apply until the platform has them. Revise
before publishing.

> **Penlift accounts**
>
> A Penlift account is optional. You can use every part of Penlift without one.
>
> If you make an account, we keep: your email address or your Sign in with Apple
> identifier; the name, picture, country and language you enter; the devices you choose
> to register (their name, model, system version and Penlift version); the plotters you
> choose to add (nickname, model, firmware version, drawing area and pen-lift type);
> Apple's record of your Penlift purchase, if you link it; your email preferences; the
> policy versions you accepted; and a log of security events on your account, such as
> sign-ins.
>
> We use this to run your account and show it to you on your devices. We send you product
> news only if you switch it on. Sign-in codes and security messages are always sent.
>
> If you use Penlift's AI while signed in, what you type for a drawing, or the text you
> ask us to summarise, is sent to our service and passed to Anthropic, our AI provider, to
> make the drawing or summary. We keep a count of your requests and their size. We do not
> keep what you sent or what came back. **[to confirm against Anthropic's retention terms
> for the API account used.]**
>
> Otherwise we do not collect your drawings, projects, plotter connection details or
> calibration, or your Claude API key. They stay on your devices. Penlift has no analytics and no
> advertising, and we do not sell or share your data.
>
> You can download everything we hold about you, or delete your account, in Penlift under
> Settings → Privacy & Security. Deleting your account removes your account data
> **[retention policy to be approved: state here what is kept, for how long, and why,
> including backups]**. Deleting your account does not affect your App Store purchase or
> anything stored on your devices.
>
> **[To complete: the legal entity and contact; where the data is hosted; the email
> delivery provider and any other processors; the legal bases; international transfers;
> how to complain.]**

## App Store Connect: App Privacy answers (draft)

"Data used to track you": **none**.

"Data linked to you", all for **App Functionality**, none used for tracking:

| Apple's category | Data type | What it is in Penlift |
|---|---|---|
| Contact Info | Name | First, last and display name |
| Contact Info | Email Address | Sign-in address. Also **Developer's Advertising or Marketing**, only when the customer switches on product updates, tips or offers |
| Identifiers | User ID | Customer ID |
| Identifiers | Device ID | The app's own installation ID (not a hardware or advertising identifier) |
| User Content | Photos or Videos | Profile picture |
| User Content | Other User Content | Device names, plotter nicknames and plotter facts |
| Purchases | Purchase History | Apple's purchase record, when linked |

Not collected: location, contacts, browsing or search history, usage data, diagnostics,
health, financial information, sensitive information.

`PenliftMobile/PrivacyInfo.xcprivacy` declares the same list and `NSPrivacyTracking`
false. The Mac target has no privacy manifest yet.

Other App Store requirements this feature touches:

- **Account deletion in the app** (Guideline 5.1.1(v)): present, under Privacy & Security.
  The service must also revoke the Sign in with Apple token on deletion.
- **Sign in with Apple** (Guideline 4.8): offered beside email sign-in once the capability
  is enabled. Email sign-in alone does not trigger the requirement, since it is not a
  third-party login.
- **Privacy policy link**: in the sign-in card and under Privacy & Security; also needed
  in App Store Connect.
- **Review notes**: App Review needs a way to sign in. An email address whose codes the
  owner can read is enough; no special account or bypass is built into the app.

# App Store submission package (draft)

## Metadata

- **Name:** Asray Split · **Subtitle:** Split trip costs with friends (30-char limit)
- **Category:** Finance (secondary: Travel) · **Age rating:** assigned by App Store Connect from the questionnaire (Messaging and Chat = Yes, Shared Location = Yes; all mature content, gambling, UGC, web access and ads = None/No)
- **Keywords:** split,expenses,travel,trip,group,receipt,bill,share,costs,settle,friends,vacation
- **Description (first lines):** Split trip costs fairly with friends. Scan a receipt and tap who had what, or add an
  expense in seconds — even offline. Asray Split keeps everyone's balance exact to the cent in any currency and
  shows the fewest payments needed to settle up.
- **Support URL:** https://asraysplit.asraygopa.com/support · **Privacy URL:** https://asraysplit.asraygopa.com/privacy
  · **Marketing URL:** https://asraysplit.asraygopa.com · **Support email:** asray@the-brik.com
- **Promotional text (170 max):** Scan a receipt, tap who had what, and see exactly who owes whom — to the cent, in
  any currency, even offline. Built for trips with friends.
- **Screenshots:** `appstore/screenshots/6.3/` (1206×2622, uploaded to ASC's 6.3" slot, resized from 6.7), `6.7/` (1290×2796) and `6.5/` (1242×2688), from `ScreenshotTests`
  in the public build's demo data. Regenerate: see "Screenshots" below.

### Description

Split trip costs fairly, without the spreadsheet.

Asray Split is made for trips with friends: add an expense in seconds, scan a receipt and tap who had what, and
always know who owes whom.

• Exact to the cent — every amount is stored as whole cents, never rounded floats, so balances always add up.
• Any currency — expenses in another currency are converted at the rate saved on that expense, so totals never
  drift when rates move.
• Receipt scanning on your iPhone — read a receipt, check the items, assign them to people, and split tax and tip
  fairly.
• Works offline — add expenses on a plane or abroad; they sync when you're back online, and nothing is ever
  silently overwritten.
• Settle up simply — see the fewest payments needed to get everyone even, and record payments when they happen.
• Built for the group — invite friends with a link, QR code or 8-letter code, chat, share trip photos, and see
  everyone on a map while you're together.
• Private by design — trips are visible only to the people you invite. Export or delete your data any time.

### What's new (1.0)

First release.

### Screenshots

```sh
TEST_RUNNER_SCREENSHOT_DIR=$PWD/appstore/screenshots/6.7 xcodebuild test -project AsraySplit.xcodeproj \
  -scheme AsraySplit -destination 'platform=iOS Simulator,name=Screens 6.7' \
  -only-testing:AsraySplitUITests/ScreenshotTests/testScreensDefaultSize
```
(and again with an iPhone 11 Pro Max simulator into `6.5/`).
- **Copyright / SKU / bundle ID:** © 2026 [legal entity] · ASRAYSPLIT1 · com.asray.AsraySplit

## Review notes

- **Sign in with Apple** with any Apple ID gives full access; no review credentials are needed. (The in-memory
  demo exists only in builds without a backend, so it is not in the App Store build.)
- Start by creating a trip (＋ → New trip). Add a traveler without an account to see splits and balances on one
  device. Invites: trip → gear → Invite people shows a link, QR code and 8-character code.
- Receipt scanning runs **on the device** (Apple Vision text recognition, plus Apple's on-device model where
  available). Results are always shown for review before saving. Use any receipt photo, or "Choose a photo".
- **Recording a payment does not move money.** Payment-app buttons only open Venmo/PayPal.
- Chat and photos are visible only to members of the same trip, who must be invited. Long-press someone else's
  message, or use ⋯ on their photo, to **Report** it. Owners can remove members.
- Location is shared only after turning on "Share my location" on a trip's map, only while the app is open.
- Account deletion: avatar → Settings → Delete account (type DELETE; Sign in with Apple users confirm with Apple so
  the token is revoked).
- Notifications are requested after creating or joining a first trip.

## App Privacy answers

| Data type | Collected | Linked to user | Tracking | Purpose |
| --- | --- | --- | --- | --- |
| Email address | Yes | Yes | No | App functionality (sign-in) |
| Name | Yes | Yes | No | App functionality (display name) |
| Precise location | Yes (only when the user shares it with a trip) | Yes | No | App functionality |
| Photos | Yes (receipts and trip album photos the user uploads) | Yes | No | App functionality |
| Other user content (chat messages) | Yes | Yes | No | App functionality |
| Other financial info (expenses) | Yes | Yes | No | App functionality |
| User ID | Yes | Yes | No | App functionality |
| Device ID (push token) | Yes | Yes | No | App functionality |
| Usage/diagnostics | No | — | — | — |

Matches `AsraySplit/Resources/PrivacyInfo.xcprivacy`. Export compliance: standard HTTPS only
(`ITSAppUsesNonExemptEncryption = NO`).

## Before submitting (blocking)

- [ ] Production Supabase: custom SMTP ✓, Apple provider ✓, Site URL ✓; still needed: SIWA revocation key
  (`APPLE_PRIVATE_KEY`/`APPLE_KEY_ID`/`APPLE_TEAM_ID`/`APPLE_CLIENT_ID` function secrets) and the pg_cron Vault setup
- [x] Apple Team ID in `web/.well-known/apple-app-site-association`; `web/` hosted on Vercel (`asraysplit-web`) at asraysplit.asraygopa.com
- [ ] Legal review of privacy policy and terms (support email placeholders replaced)
- [ ] Signed Release archive validated in Xcode Organizer; TestFlight internal → external
- [x] Screenshots in `appstore/screenshots/` (6.7" and 6.5")
- [ ] Physical-device pass of QA_AND_RELEASE.md (two devices, offline, push, SIWA, account deletion)
- [x] `SUPPORT_EMAIL` set in `Config/Base.xcconfig` (in-app Report goes there) and on the web pages
- [x] Apply migrations `20261202000100` and `20261202000200` to production; set the crew code (OPERATIONS.md)

# App Store submission package (draft)

## Metadata

- **Name:** AsraySplit · **Subtitle:** Split trip costs, receipt by receipt
- **Category:** Finance (secondary: Travel) · **Age rating:** 4+ (no objectionable content; no gambling; no UGC sharing beyond invited trip members)
- **Keywords:** split,expenses,travel,trip,group,receipt,bill,share,costs,settle,friends,vacation
- **Description (first lines):** Split trip costs fairly with friends. Scan a receipt and tap who had what, or add an
  expense in seconds — even offline. Asray Split keeps everyone's balance exact to the cent in any currency and
  shows the fewest payments needed to settle up.
- **Support URL:** https://asraysplit.app/support · **Privacy URL:** https://asraysplit.app/privacy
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

- [ ] Production Supabase project, Vault secrets, custom SMTP, APNs + SIWA keys (docs/OPERATIONS.md)
- [ ] Apple Team ID in `web/.well-known/apple-app-site-association`; host `web/` at the invite domain
- [ ] Support email + legal review of privacy policy and terms; replace placeholders in `web/`
- [ ] Signed Release archive validated in Xcode Organizer; TestFlight internal → external
- [ ] Screenshots: run `ScreenshotTests` with `TEST_RUNNER_SCREENSHOT_DIR` set on 6.7" and 6.1" simulators
- [ ] Physical-device pass of QA_AND_RELEASE.md (two devices, offline, push, SIWA, account deletion)
- [ ] `SUPPORT_EMAIL` set in `Config/Base.xcconfig` (in-app Report goes there) and on the web pages
- [ ] Apply migrations `20261202000100` and `20261202000200` to production; set the crew code (OPERATIONS.md)

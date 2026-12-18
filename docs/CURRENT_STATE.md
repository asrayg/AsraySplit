# Current state

Updated: 2026-12-16

## Verified in this environment

| Suite | Result | How to run |
| --- | --- | --- |
| iOS unit tests (74) | pass | `xcodebuild test -scheme AsraySplit -only-testing:AsraySplitTests -destination 'platform=iOS Simulator,name=iPhone 15'` |
| iOS UI tests (2, demo backend) | pass | `... -only-testing:AsraySplitUITests` |
| Database: 9 migrations + 153 pgTAP assertions | pass | `scripts/db-test.sh` (local Postgres 16 + pgTAP, Supabase shim) |
| Edge Function shared logic (15) | pass | `node --test supabase/functions/tests/` |
| Debug simulator build, Release device build (unsigned) | pass | Xcode 15.2 / Swift 5.9 |

Not yet verified (no access from this machine): the real Supabase stack (`supabase start` could not pull
Docker images — low disk), Deno type-checking of the Edge Functions, a Release archive with signing, physical
devices, APNs, Sign in with Apple, and the AI provider. CI (`.github/workflows/ci.yml`) runs the real stack.

## Done (by milestone)

**M0 baseline** — Debug/Staging/Release xcconfigs with separate bundle IDs; secrets only in git-ignored
`Config/Secrets.*.xcconfig`; DI composition root; typed `AppError`; redacting logger; CI workflow; demo data
lives only in the in-memory backend and cannot reach Supabase.

**M1 domain + database** — integer minor units everywhere; equal/exact/percentage/shares/adjustment/itemized
splits with deterministic largest-remainder rounding and property tests; ledger tables, transactional RPCs
with idempotency keys + request hashing and optimistic revisions; derived balances and debt simplification;
grants/RLS tests for anon, members, non-members and removed members.

**M2 auth + account lifecycle** — Sign in with Apple (nonce), email magic link (PKCE), Keychain sessions via
the SDK, profile setup, sign-out with unsynced-work warning and cache wipe, JSON data export, in-app account
deletion (ownership hand-off, anonymized labels, storage purge, Apple token revocation, auth user deletion).

**M3 trips + invites** — trip CRUD, archive, delete, leave rules (owner must transfer; unsettled balance must
be acknowledged), roles, removal, ownership transfer, guest participants and claiming; hashed expiring
revocable invites with link, short code, QR and share sheet; brute-force limiting; universal-link handling.

**M4 offline-first** — SwiftData cache + durable outbox with coalescing; backoff; failed/conflict states
with retry, discard, keep-mine/keep-theirs; keyset-paginated canonical sync with tombstones; Realtime
invalidation; settlements (partial, method, reference, note); search and filters; default trip splits;
duplicate expense; undo delete.

**M5 receipts** — VisionKit document camera (multi-page stitching), photo library, PDF/file import; local
normalization (orientation, resize, metadata stripped), SHA-256 + perceptual hash duplicate warnings;
background scan jobs; hardened Edge Function (membership, quotas, timeouts, retry, schema validation);
per-field confidence highlighting, reconciliation, unassigned-item warnings; on-device OCR + manual fallback;
receipt gallery, download/share and deletion; receipts captured offline are queued and uploaded +
attached (`attach_receipt`) once their expense syncs.

**M6** — stored historical rates (ECB via Frankfurter, cached), manual override; server trip summary;
explainable insights with charts; CSV export (formula-injection safe) and shareable summary.

**M7** — device registration, preferences, per-trip mute, de-duplicated push queue, APNs dispatcher with
quiet hours, privacy-safe payloads, dead-token cleanup; notification deep links; local daily reminders.

**Rides** — Uber and Lyft don't grant ride-history API access to new apps, so rides are imported from
receipts: an on-device ride parser (fare, fees, tolls, promotions, tip, route) feeds a "who was in the car"
equal split; a Share Extension accepts receipt screenshots, PDFs and text from any app.

**Email (Resend)** — auth emails via Resend SMTP; queued, idempotent settle-up reminder emails (daily after a
trip ends, plus a "Remind" action for the person owed) with signed one-click unsubscribe.

**Settle up** — "Remind" sends a push and/or email; Balances shares a plain-text settle-up summary (everyone's,
or just yours); "Record several payments" reads typed or dictated notes with the `parse-payments` AI function,
shows every payment for review and edit, then records each through the normal offline-safe settlement path.

**M8 (partial)** — adaptive light/dark + increased-contrast palette, Dynamic Type-friendly fonts, 44pt
targets, VoiceOver labels on custom controls, no color-only meaning for balances, original app icon,
privacy manifest, privacy/terms/support pages (`web/`).

## Release candidate status (2026-12-16)

- **Sign-in:** Sign in with Apple, plus email + password (sign up with email confirmation, sign in, forgot/change
  password, Keychain autofill via `webcredentials`). The email magic-link option was removed from the UI.
- **Navigation (App Store build):** the trip list opens each trip into a bottom tab bar (Money, Chat, Photos, Plan,
  Map) with a "‹ Trips" button; deep links and notifications open the right trip and tab.
- **New since 12-02:** trip icons (any emoji or an owner/admin photo, `trip-icons` bucket), itinerary import
  (Google Docs link, PDF, screenshots, pasted text; on-device parsing; review before save), torn-ticket app icon
  with alternates. Migrations `20261216000100_trip_icons` and `20261216000200_trip_itineraries` are applied to
  production.
- **Production checks:** cron jobs `maintenance-every-minute`, `purge-expired-records` and `settle-up-reminders`
  are active; `maintenance` ran 60 times in the last hour with 0% errors. Push delivery to a real device is not
  yet verified.
- **Receipts** are read entirely on the phone (Vision OCR → Apple on-device model where available → nearby
  iPhone → rule-based parser); `scan-receipt` (server AI) is not used.
- **Tests:** 171 unit tests; UI tests including the screenshot tour of every tab at default and AX5 text sizes.
- **Still open:** device testing of two real accounts end to end, push on device, GitHub CI iOS job (runner Xcode
  is older than local), legal review, App Review phone number and submission.

## Known gaps / next steps

- **Legal/ops placeholders:** support email, App Store ID, Apple Team ID in `web/.well-known/…`, privacy
  policy legal review, production Supabase project + Vault secrets (see `docs/OPERATIONS.md`).
- **Multiple payers per expense** are supported by the ledger but not exposed in the editor (deferred per
  product spec).
- **Recurring expense templates** are not built (duplicate covers the common case).
- **Localization:** strings use `String(localized:)`/`LocalizedStringKey`; a String Catalog will be
  populated by Xcode on the next IDE build. No translations yet.
- **Accessibility audit** with Accessibility Inspector and largest text sizes has not been performed on
  device; VoiceOver behaviour of charts is basic.
- **Share Extension** needs a signed build with the App Group (`group.<bundle id>`) registered in the
  developer account; unsigned/CI builds compile it but sharing is unavailable.
- **Home-screen widget** (`AsraySplitWidgets`, bundle id `$(APP_BUNDLE_ID).widgets`) shows the trip photo,
  "Day N of M" / "In N days", the next plan stop and the person's balance. The app writes a snapshot
  (`Widget/snapshot.json` + ≤500 KB photos) into the same App Group on every store reload and when it goes to
  the background; the widget never signs in or calls the network. Sign-out and account deletion wipe it.
  Plans are fetched for trips within two weeks and cached for 15 minutes. Not yet checked on a device:
  adding it from the gallery, lock-screen families, and timeline roll-over while the app stays closed.
- **Resend** needs a verified domain and secrets (docs/OPERATIONS.md).
- **Push** requires APNs keys as function secrets and the `maintenance` cron (pg_cron + pg_net + Vault).
- **AI provider fallback:** a single provider (OpenAI) with on-device OCR as the fallback.
- **Load testing** of RPCs/scan endpoint, Supabase advisors, TestFlight, App Store metadata/screenshots.

## Crew TestFlight build (2026-11-13)

- **Auth:** "Who are you?" picker (Asray, Anoop, Arjun, Justin) → Supabase anonymous sign-in + profile. RLS unchanged.
  Deleting the app loses that identity (rejoin the trip as a new member). Apple/email sign-in UI removed.
- **Trip guide:** bundled Puerto Rico itinerary, food, packing and info (`Features/Guide`); checklists stored per device.
- **Chat:** `trip_messages` table + `post_trip_message` / `list_trip_messages` (migration 20261113000100, pgTAP 010).
  Messages also go phone-to-phone over MultipeerConnectivity (`Features/Nearby/NearbyMesh.swift`), merged by client id.
- **Receipts:** no paid AI. Vision OCR → Apple Foundation Models on-device (iOS 26 + Apple Intelligence) → else ask a
  nearby Apple Intelligence iPhone → else regex parser. FoundationModels code compiles only with Xcode 26+
  (`#if canImport(FoundationModels)`); it is not exercised by tests on the Xcode 15.2 machine.
- **Backend:** project `djbpwnjzkfvnkmjcdzii`; all migrations applied; functions exchange-rates, delete-account,
  maintenance, email-unsubscribe deployed. scan-receipt not deployed (not used).

## Photo filters: automatic look per photo (revamp, 2026-12-01)

- **Looks:** seven, listed in `AsraySplit/Resources/Filters/photo_filters.json` (manifest version 2):
  - Beach Sunset (supplied .cube files).
  - Fitted from before/after sets: Rainforest, Nightlife, Snow Day, Old Town (colourful street, daylight) and Neon Glow
    (purple/blue club light). Each has a 33³ subject LUT and background LUT. All except Snow Day also have a face LUT
    (the edits lit faces differently from bodies). Snow Day, Rainforest, Old Town and Neon Glow have a fitted
    darkening vignette.
  - Food: no filter at all (passthrough).
- **How the fitted looks were made** (the photos are not in the repo):
  - Pairs aligned with SIFT + a similarity transform; Display P3 converted to sRGB.
  - Subject vs background split with GrabCut masks, mask edges excluded; faces marked by hand.
  - Each grade fitted as a luminance tone curve + colour matrix plus local corrections only near colours in the photo
    (unseen colours stay sane), with the setting chosen on held-out pixels.
  - Vignette fitted as linear-light gain 1 + a·r² + b·r⁴. Only darkening vignettes are kept: Nightlife's fitted
    corner brightening was that photo's club lights.
- **Accuracy vs the hand edits** (mean |error| 0–255, untouched → filter):

  | Look | Untouched | Filter | Faces |
  |---|---|---|---|
  | Rainforest | 17.4 | 6.7 | 9.0 |
  | Nightlife | 26.4 | 8.3 | 11.1 |
  | Snow Day | 16.2 | 9.4 | — |
  | Old Town | 19.4 | 3.0 | 5.2 |
  | Neon Glow | 19.2 | 6.0 | 7.5 |

  Not 0: a LUT can't reproduce the de-blurring in the night edits or brushed local edits.
- **Apple models used** (`VisionSceneAnalyzer`, all on-device, one pass on a ≤1536 px copy, each optional):
  - subject instances (`VNGenerateForegroundInstanceMaskRequest`), any number, merged into one mask;
  - accurate person segmentation (`VNGeneratePersonSegmentationRequest`), merged in when there are people;
  - face rectangles (`VNDetectFaceRectanglesRequest`), which drive the face grade;
  - human rectangles (`VNDetectHumanRectanglesRequest`): people even with no face visible;
  - scene classification (`VNClassifyImageRequest`) and animal recognition (`VNRecognizeAnimalsRequest`).
- **Food:** if the labels say food (score ≥ 0.5 over food words) and no person, face or animal was found, the Food
  look (no filter) is used. It is never picked by colour.
- **Picking the look:** `FilterSelector` scores each look by the distance between the photo's background/subject
  colour profile (64×64: luma, warmth, green, chroma, highlights) and the set's "before" photo, plus classifier
  labels matching the look's keywords (whole words, capped). Colour alone picks the right look for each set's full
  "before" photo, except the neon photo with no subject found, which leans to Nightlife by 0.05 (its people are
  always detected on a phone).
- **Beach Sunset's estimated profile:** its "before" photo wasn't available, so the profile is estimated and carries
  a 0.1 colour-distance penalty (`estimatedPenalty`). Without it, warm, bright daytime photos landed on Beach Sunset.
- **Rendering order:** background LUT → subject LUT through the subject mask → face LUT through soft face ellipses →
  vignette. A/B/C strength (50/75/100%) mixes each LUT with "no change" in sRGB and scales the vignette.
- **Downloads with the filter on:**
  - The viewer's save and share use the full-resolution best original (the Supabase full-quality copy if the phone
    doesn't have it), at quality 0.95, with the chosen strength and always the look the preview showed.
  - A save with no pick yet makes the preview first.
  - If filtering fails, nothing is saved and the user is told; it never silently falls back to the unfiltered photo.
  - Selection mode: "With filter <letter>" does the same for many photos.
- **Previews:**
  - Local ≤1024 px, full strength, never uploaded.
  - Previews and picks are stamped with the manifest version. Ones made with older looks are deleted on launch and
    remade; the first, Beach-Sunset-only build's previews were kept forever, which is why every preview showed
    Beach Sunset.
  - Settings → Photos → "Filter previews" (default on) stops automatic previews and deletes them. Tapping the wand
    still makes one for the photo on screen.
- **Tests:** `AsraySplitTests/PhotoFilterTests.swift`. The Vision models are faked in unit tests; check the real
  ones on a device.

## Photos toolbar (2026-12-01)

- Left: Add (+). Centre: "Photos" with the sort menu next to it (Recent first / Oldest first / Recently added,
  remembered on the phone; default Recently added). Right: the green pill "Select".
- No refresh button: photos sync on Wi-Fi automatically, and pulling down on the grid syncs now.
- "Recent first" and "Oldest first" use the date the photo was taken (EXIF), falling back to when it was added.

## Public App Store flavor (2026-12-02)

`main` now builds **two products** from one codebase, chosen by the `CREW_BUILD` compile flag (`BuildFlavor.isCrew`):

| | Public (default, App Store) | Crew (`crew-testflight` branch only) |
| --- | --- | --- |
| Sign-in | Sign in with Apple, email magic link | "Who are you?" picker (anonymous) |
| Home | Trip list; create, join by link/QR/code | The built-in Puerto Rico trip, tab bar |
| Trip | Money, balances, receipts, history, insights, chat, photos, map | Same, as tabs, plus Plan (guide) |
| Settings | Profile, notifications, photos, export, legal, sign out, delete account | Same minus sign out / delete account |
| Location | Per-trip, while the app is open only (no `location` background mode, no "Always") | Background updates as before |
| Extras | Share Extension; generic "Add sales tax…"; announcements by trip owner | Easter eggs, PR wake reminders, PR 11.5% tax, Asray-only announcements |

- **How the flavor is chosen:** `Config/Base.xcconfig` includes the git-ignored `Config/Crew.xcconfig`, which
  `ci_scripts/ci_post_clone.sh` writes only when `CI_BRANCH = crew-testflight`. Info.plist is preprocessed
  (`INFOPLIST_PREPROCESS`) so the crew-only location keys exist only in the crew build.
- **Server hardening** (`20261202000100_public_release_hardening.sql`):
  - Claiming a crew name now needs the crew code. Before, any signed-in user could call
    `join_crew_trip('Asray')` and take over that person's data.
  - Announcements are generalized to "trip owner".
  - Per-category push preferences are restored, and membership/receipt pushes are back.
  - The dispatcher hides money amounts unless "Show amounts on lock screen" is on; crew members get it on.
- **Data coverage** (`20261202000200_account_data_coverage.sql`): account deletion removes your messages, photos
  (both copies) and shared location. Trip deletion removes photo files. The export includes messages, photos and
  location.
- **UGC:** "Report" on others' chat messages and photos emails `SUPPORT_EMAIL` with the item and trip ids.
- **Privacy:** the manifest adds precise location and other user content; the privacy policy describes on-device
  receipt reading (no OpenAI), chat, photos, location and nearby-phone exchange.

### Verified 2026-12-02 (this Mac, Xcode 15.2, iPhone 15 simulator)

| Suite | Result |
| --- | --- |
| Public flavor: build, 134 unit tests (the photo-library smoke test skips without simulator photo access), 5 CoreFlow UI tests (3 run, 2 crew-only skipped) | pass |
| Crew flavor: build, 134 unit tests, CoreFlow UI tests (2 run, 3 public-only skipped) | pass (first run on a cold simulator timed out on both crew UI tests; re-run passed; unmodified `main` passes the same way) |
| Edge Function logic (16) | pass (`node --experimental-strip-types --test supabase/functions/tests/*.test.ts`) |
| Database: all 21 migrations apply on Postgres 16; 18 test files, 247 assertions | pass **with a pgTAP stand-in**. pgTAP isn't installed here (installing it was blocked), so a small replacement for `plan/ok/is/throws_ok/lives_ok/results_eq/finish` was used. CI (`supabase test db`) must confirm with real pgTAP. |

Not run: ScreenshotTests, Release archive/signing, physical devices, real Supabase, APNs, Sign in with Apple.

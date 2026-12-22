# App Store review: what MonkeyWorkout provides (#125)

## App Store Connect fields

| Field | Value |
|---|---|
| Privacy Policy URL | https://workout.monkeygrade.cloud/privacy |
| Support URL | https://workout.monkeygrade.cloud/support |
| License Agreement (EULA) | Custom: paste or link https://workout.monkeygrade.cloud/terms (or keep Apple standard EULA and add the Terms link to the description) |
| App description | Must end with links to Terms of Use and Privacy Policy once subscriptions ship (3.1.2) |
| Age rating | Answers in `listing.json` (alcohol references: infrequent/mild, drinks log #1039). Terms require 16+: set **Age Rating Override → 16+** in App Store Connect so the store rating matches (#975) |
| Sign-in required | Yes: give App Review a demo account (email + password) in App Review Information |

Staging copies for checking: https://workout-staging.monkeygrade.cloud/privacy, `/terms`, `/support`.

## Listing workflow (#882)

Store text lives in `ios/AppStore/listing.json` (name, subtitle, categories, description, keywords, promo text, URLs, age rating answers, App Review notes). Edit it there, then run **App Store listing** (`asc-listing.yml`): dry run first, then `apply`. It writes to the editable iOS version, so create the version in App Store Connect first (+ Version). Secrets read for App Review Information: `REVIEW_DEMO_EMAIL`, `REVIEW_DEMO_PASSWORD` (a production account with a gym, a plan and past workouts), `REVIEW_CONTACT_PHONE`; unset → fill those fields by hand.

App Store build: run **TestFlight (Staging)** with `backend = production` (#1075). It archives the `MonkeyWorkout` scheme in Release (API `workout.monkeygrade.cloud`); select that build on the App Store version. Default `staging` builds stay for testers.

Screenshots: run **App Store listing** with `screenshots` checked (uploads the `app-store-screenshots` branch `full/` sets, blank captures skipped). The set comes from **App Store screenshots** (`SCREENS` in `app-store-screenshots.yml`, demo mode, e.g. `film-session`); only the first 10 per size are uploaded, later ones are review captures. Description and screenshots only change on a new editable version (live version: promotional text only). Still by hand (no API): App Privacy labels (table below).

## First submission runbook (#1090)

1. Bundle shipped to prod; run **TestFlight (Staging)** with `backend = production` on the prod commit.
2. User: Paid Apps agreement + banking + tax Active; App Store Connect → + Version 1.1 (if missing; must match `MARKETING_VERSION` in `ios/project.yml`); secrets `REVIEW_DEMO_EMAIL` / `REVIEW_DEMO_PASSWORD` / `REVIEW_CONTACT_PHONE`; then **Review account** (staging, then production) creates the demo account: email verified, terms accepted, free Pro. Gym and plan come from the Coach setup on first sign-in.
3. **App Store subscriptions** dry run → apply; paywall review screenshot per product; attach subscriptions to version 1.1.
4. **App Store listing** dry run → apply.
5. By hand (Chrome): App Privacy labels (table below), Age Rating Override 16+, screenshots from `/mnt/project-files/app-store-screenshots/`, select the production build, encryption answer (none, `ITSAppUsesNonExemptEncryption` false), pricing Free + availability.
6. `SUBSCRIPTIONS = 'enforced'` + `SUBSCRIPTION_SANDBOX = 'on'` (App Review buys in sandbox against production) on production via the normal promote; keep the sandbox flag on (every App Review buys in sandbox against production).
7. Submit for review only after the owner's explicit OK. Release: manual after approval.
8. After approval: Cast receiver URL → `https://workout.monkeygrade.cloud/cast/receiver` + Publish (Google Cast console).

## Operator details (`[env]` in `backend/fly.*.toml`)

| Env | Used for |
|---|---|
| `LEGAL_OPERATOR` | Legal name of the person or company offering the app (seller name in App Store Connect) |
| `LEGAL_ADDRESS` | Postal address (required under FADP/GDPR for the controller) |
| `LEGAL_EMAIL` | Contact for privacy and support (falls back to `MODERATION_EMAIL`) |
| `LEGAL_LAW` | Governing law of the Terms (default `Switzerland`) |
| `LEGAL_VENUE` | Place of jurisdiction |

Set for staging and prod: MonkeyWorkout by Figiel, Schlieren, contact@monkeygrade.cloud, Swiss law, Zurich courts. Unset → yellow `[… to be completed]` placeholder.

## Guideline coverage

| Guideline | How |
|---|---|
| 5.1.1(i) privacy policy in app + ASC | Account → Legal & support → Privacy policy; sign-up and Sign in with Apple link it |
| 5.1.1(v) account deletion | Account → Delete account (server delete + Sign in with Apple revoke) |
| 5.1.2 data use | No tracking, no ads, no third-party SDKs (`NSPrivacyTracking` false) |
| 5.1.2(i) third-party AI | Privacy policy § AI features names Anthropic and what each feature sends (#973); the app asks before the first AI call (sheet with a switch per feature) and Settings → Account → AI & privacy keeps the switches; refused calls never leave the device (`APIClient.requireAI`, #972) |
| 5.1.1 purpose strings | Every `NS…UsageDescription` in `ios/project.yml` says what is sent where (camera: scans go to Anthropic, #974) |
| 5.1.3 health | HealthKit data not used for ads, not sold, not in iCloud; sleep, HRV and mood go to Anthropic only for Coach's week review (health management, disclosed in policy); usage strings in `ios/project.yml` |
| 1.2 user-generated content | Terms (zero tolerance), guidelines accepted on join, word filter + AI check refuse objectionable text and photos, report, block, auto-hide after 3 reports |
| 1.4.1 physical harm | Terms § Health and safety (not medical advice) |
| 1.5 developer contact | Support page |
| 3.1.2 subscriptions | Terms § Subscriptions (auto-renew, trial, cancel); paywall must show price, period, Terms + Privacy links (In-app subscriptions work) |
| Privacy manifest | App `ios/MonkeyWorkout/Resources/PrivacyInfo.xcprivacy`, Watch `ios/MonkeyWorkoutWatch/PrivacyInfo.xcprivacy`, widgets `ios/MonkeyWorkoutWidgets/PrivacyInfo.xcprivacy` (App Group UserDefaults: reason `1C8F.1`, #975) |

## App Privacy labels (ASC questionnaire)

Data used to track you: **none**. All below: linked to the user, purpose App Functionality only.

| Category | Type | Collected because |
|---|---|---|
| Contact Info | Email Address, Name | Account |
| Health & Fitness | Health, Fitness | Body metrics, sessions incl. avg/max heart rate, logged sets; sleep, HRV and mood sent for Coach's week review |
| User Content | Photos or Videos, Other User Content | Exercise photos, profile photo; community captions, bio, shared workouts |
| Identifiers | User ID | Account ID, community nickname |
| Purchases | Purchase History | Subscription status (already in the privacy manifest) |
| User Content | Customer Support | Report a problem / shake to report, optional screenshots (#1075) |
| Location | Coarse Location | Saved gym's map position stored with the account (#1075) |
| Diagnostics | Other Diagnostic Data | App version and device model sent with a problem report (#1075) |

Not collected (device only): precise location (gym search via Apple Maps; opt-in gym arrival region check, #1087), photo library (opt-in food photo check on device, #1087), Watch wrist motion for sips and meals (#1087), biometrics, audio (speech recognised on device), drinks log, MonkeyGrade token.

AI features send data to Anthropic as a service provider (processing for app functionality, not tracking); the labels above already cover those data types.

## Audit 2026-10-30 (#971)

Checked against the App Review Guidelines: privacy policy, labels and manifests, account creation and deletion, Sign in with Apple, HealthKit, camera and AI, subscriptions, UGC moderation and purpose strings. Gaps found: #972 (AI consent), #973 (policy AI section), #974 (camera string), #975 (listing text, widget manifest, age override, this doc). Still by hand: App Privacy labels, age rating override, review demo account (#882).

## Submitting a version from CI

Workflow **App Store listing** (`asc-listing.yml`), input `review` (writes need `apply`):

1. `prepare`, `version` = e.g. `1.3`, `build` = the production build number (`testflight.yml` with `backend=production`, VALID), `whats_new` = App Store text. Creates the version if missing (manual release), sets What's New on every locale, attaches the build and prints the age rating answers (new Apple questions show up there).
2. Plain listing sync (`review` = none, `apply`) for description, age rating and review info from `ios/AppStore/listing.json`.
3. `submit`, same `version`: sends it for review. `status` / `cancel` / `release` as before.

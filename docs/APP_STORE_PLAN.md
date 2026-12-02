# App Store plan (draft, 2026-12-02)

Order matters: each step unlocks the next. Nothing here is started yet (developer account = "later").

## 0. Decisions only you can make
| | Question | Why it matters |
|---|---|---|
| a | **Account as a person or as a business?** | With ads, Slash counts as a "trader" under the EU Digital Services Act. As a **person**, your address (or P.O. box), phone number and email are shown publicly on the EU App Store page. As an **organisation** (needs a D-U-N-S number, i.e. a registered business), its business address is shown instead. Options: a P.O. box / business address service, or registering a small business first. |
| b | **Tax / business registration** | Ad income in Germany is usually a Gewerbe (Kleingewerbe possible). Ask a tax advisor or the Gewerbeamt; I'm not giving tax advice. AdMob pays only to a verified account with tax info. |
| c | **Final name** | "Slash" alone is very likely taken in the store and possibly as a trademark. Store name can be "Slash – Video Compressor" (max 30 chars); check DPMA/EUIPO for class 9 before spending money on branding. |

## 1. Developer account (99 $/year)
- Enrol (person or organisation, see 0a). Organisation needs D-U-N-S, takes days to weeks.
- Then I need: **Team ID**, your chosen **bundle ID** (e.g. `de.<name>.slash`), an **App Store Connect API key** stored as GitHub secrets (never in chat).
- I switch CI to signed builds and **automatic TestFlight upload** for every green build.

## 2. TestFlight (1–2 weeks)
- Internal testing: you, immediately, no review.
- External testing: friends via a public link (up to 10,000), first build needs a short beta review.
- Turn on background compression: request the background-GPU permission (entitlement) and test it here.

## 3. Ads (AdMob), before or with the first store version
- AdMob account, create the app + two ad units (banner 300×250 during work, optional playable interstitial).
- **app-ads.txt** must be on a website you own (the developer website in the store listing) → needs a small site/domain.
- Consent: Google UMP (GDPR) and Apple ATT prompt are already built in; set texts and test in EU.
- Policy check: ads only during the work screen (already so). No ads before/after a job.

## 4. Store listing
- App icon (done), screenshots for 6.9" iPhone (required), optional 6.5"; I can render them from the simulator with real-looking content.
- Texts in EN / DE / TR: subtitle, description, keywords (≤ 100 chars), promo text, "What's new".
- Category: Photo & Video. Age rating questionnaire (all "none").
- URLs: support page + privacy policy (exists in the repo; better on the website from step 3).
- **App Privacy labels:** without ads "Data not collected". With AdMob: identifiers, usage data, diagnostics, "used to track you" if ATT is allowed. I fill the exact list from Google's SDK documentation when we get there.
- Export compliance: no own encryption → `ITSAppUsesNonExemptEncryption = NO`.

## 5. Review risks (what Apple may ask)
- Photo library full access: our usage strings explain it; the app is useless without it → fine.
- Deleting originals only through the iOS confirmation dialog → fine.
- Ads must not look like app content; the "play something" button must be clearly marked as an ad (it is).
- Must not mention other apps/competitors (we don't).

## 6. Launch
- Release EU + worldwide, phased release over 7 days.
- Growth without ad spend: Show HN / Reddit (r/iphone, r/apple), a short "I freed 40 GB" video, the share card, friends' TestFlight feedback first.
- Ask for ratings only after a big delete (already built: once per version).

## Rough timeline after the account exists
Week 1: signing + TestFlight internal · Week 2: friends on TestFlight, AdMob + website · Week 3: store listing, screenshots, privacy labels → submit · Review: usually 1–3 days.

## Costs
99 $/year Apple · domain ~10–15 €/year · optional P.O. box / business address · AdMob free.

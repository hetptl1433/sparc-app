# SPARC Tesla authorization callback

This small Vercel service owns the HTTPS callback registered with Tesla at `https://sparc.ipodeskai.com/auth/tesla/callback`. It validates the callback shape and redirects to `sparc://tesla/callback`. The paired iOS app sends the one-time code and state over the existing encrypted controller connection. The Pi validates the pending state and exchanges the code directly with Tesla.

The service contains no client secret, private key, refresh token, or token database. The key under `public/.well-known/appspecific/` is intentionally public; its private counterpart stays on the owner's Pi. Never replace this public key without coordinating the Pi's corresponding private key and Tesla registration.

Run `node test-callback.mjs` for the callback validation checks. Deploy this directory with the Vercel CLI to the existing `sparc-tesla-callback` project; the registered SPARC domain follows production deployments. Keep Vercel project-local metadata and any environment files out of Git.

The Pi's private setup helper is maintained at `scripts/tesla/prepare-private.py` in [sparc-pi](https://github.com/hetptl1433/sparc-pi). Run it on the Pi and enter credentials directly at its hidden prompt. Never pass a client secret as a command argument or put one in the iOS app, web source, repository, chat, screenshots, or diagnostic logs. Owner authorization and vehicle-key pairing are separate from developer registration.

## SPARC Admin (`/sparc/admin`)

A signed-in dashboard of every SPARC box: status, charging sessions, vehicle-specific command logs and scheduled departure reports. Code: `api/admin.js` and `lib/admin/`. Sign-in is `sparc` plus the `SPARC_ADMIN_PASSWORD` environment variable; changing it signs every browser out. Data sits in the project's private Vercel Blob store under `sparc-admin/v3/`.

Boxes report on their own (sparc-pi `controller/sparc_controller/admin_report.py`, `POST /sparc/admin/report`) with a random key each box makes for itself. A new box shows up as "New box wants to report"; click Add once. The controller queues one immutable report at the scheduled plug-out time. A failed delivery or pending enrollment remains queued until a matching car and departure receipt arrives. A report is a snapshot. It does not indicate current connectivity. The relay's account presence is separate.

Deploy this handler before enabling the new uploader. Versions without matching receipts cannot clear the queue. The admin car picker, JSON download and night views use a box-scoped pseudonymous identifier. Older unassigned records stay separate. Reapproving a replacement upload key starts fresh. Automatic notifications require the matching Supabase link and device ID.

Users (`/sparc/admin/users`) lists SPARC accounts from Supabase and sends them notifications; it needs `SUPABASE_URL` and `SUPABASE_SECRET_KEY` in Vercel (`lib/admin/accounts.mjs`). Notifications show in the app; they also buzz the iPhone when `APNS_KEY`, `APNS_KEY_ID` and `APNS_TEAM_ID` are set (`lib/admin/apns.mjs`). "Tell owners about new errors" sends a box's new failures to its verified owners (accounts the box linked itself to), at most once every 6 hours per box. An iPhone that only says it's paired with a box is shown as "not verified" and never gets automatic alerts.

Run `npm test` for the checks and `node dev-server.mjs 8796 --sample` for a local preview (sign in with `sparc` / `dev`).

### Software Updates

`/sparc/admin/updates` (`lib/admin/ota.mjs`, `lib/admin/ota-view.mjs`) keeps signed SPARC box releases and offers them to boxes. It never installs anything: the owner chooses on their iPhone, and the box verifies the signature against keys pinned on the box (sparc-pi `docs/OTA.md`).

- **Publish:** upload a `.sparc-release.json` built by `sparc_release.py`. The server checks the Ed25519 signature against `SPARC_RELEASE_KEYS` (public keys only, the same JSON as the boxes' `release-keys.json`), the manifest and the package hash. Releases are immutable; a fix is a new version with a higher counter. Packages are at most 3 MB.
- **Offer:** choose boxes on a release, review the exact list and package hash, then send. One open offer per box. Pause and resume a rollout, withdraw a release or an uninstalled offer, approve or decline owner requests, and offer a failed install again.
- **Boxes:** `POST /sparc/admin/ota/poll` and `GET /sparc/admin/ota/download?offer=` with the box's report key. A box only gets offers made to it. Box state is in `ota/box/<id>.json`, written only by the box; offers in `ota/offers/<id>.json`, written only by SPARC Admin.
- **Pushes:** one per offer, phone and event (available, request approved, installed, failed, rolled back) to the verified owner's iPhones on SPARC 0.3.5 or later that kept update notifications on. The payload only names the box and offer.

### Charging analytics

Open `/sparc/admin/analytics` or select **View analytics** on an account. An account view requires a matching device and remote account link. Under **Pending uploads**, administrators can inspect a standalone, read-only preview without attributing it to an account. A single matching pending upload is labeled as unverified. Reading it never enrolls the box. A vehicle selection scopes every comparison and cost.

Choose a Chicago evening, Monday-based week or calendar month. Supply comparisons use only matched nights with complete, final charging data. Hindsight preserves each night's total session duration and energy, using the mean power until departure or earlier unplugging. Best split assumes pauses are possible. Missing prices can be filled from the ComEd public history feed using full twelve-sample hours. Only the requested calendar date range goes to ComEd. The private upload remains unchanged. The fixed comparison uses the dated electric supply section of Illinois Plug In's ComEd rate page. Transmission, tax, delivery and wall losses are excluded. ComEd's hour-ending table is validated against Chicago daylight saving changes. Repricing requires complete hourly energy and settled prices, otherwise the box's final supply cost stands. Each failed event counts once. Missing logs and missing outcomes are displayed separately.

Tesla API costs are estimated from distinct session readings, logged commands, session starts and wake requests at US Fleet API list rates. The estimates precede developer-wide credits and invoice rounding. Current uploads omit some calls, failures and retries. The dashboard never calls a vehicle to calculate cost. Public price pages are cached for six hours and ComEd hourly tables for 15 minutes. If a page fails validation, the dashboard labels the fallback and uses verified rates from December 16, 2026. Fixed supply never extrapolates outside its effective dates.

Optional invoice overrides are stored separately in private Blob under `sparc-admin/v3/api-costs/`, scoped by device, enrollment hash, remote link and vehicle. Clear an override to restore automatic pricing. Net savings compare only nights with both supply savings and an API cost. Missing activity is left unknown.

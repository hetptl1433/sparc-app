# SPARC accounts and remote access (Supabase)

Optional. Phones and boxes that don't turn it on keep working nearby (Wi-Fi, Bluetooth) as before.

- People sign in with Apple. A box signs in anonymously and links to its owner with a one-time code the
  owner's phone hands it nearby (`create_box_link_code` → box calls `link_box`).
- Relay only: phone and box talk on the private Realtime channel `box:<boxes.id>` with the same sealed
  envelopes as Wi-Fi. The server never has the pairing key, charging data or Tesla sign-ins.
- The account keeps the owner's name and optional phone number (`profiles`), the iPhones signed in
  (`phones`: alert token and the boxes each is paired with) and messages from SPARC Admin (`notifications`).

## Relay messages (Broadcast on `box:<id>`)

| Event | From | Payload |
| --- | --- | --- |
| `req` | phone | `{rid, kind:"info"}` or `{rid, kind:"exchange", envelope}` |
| `res` | box | `{rid, info}` / `{rid, envelope}` / `{rid, error}` |

## One-time setup (owner of the Supabase project)

1. Create a Supabase project (free plan is enough).
2. Authentication → Sign In / Providers → Apple: turn on, Client IDs `com.hetpatel.sparc`. Native-only, so no
   OAuth secret is needed.
3. Authentication → Sign In / Providers → turn on **Anonymous sign-ins** (boxes use them).
4. Realtime → Settings: turn off **Allow public access**.
5. SQL Editor: run `migrations/20261214000000_sparc_remote.sql`, then `migrations/20261214120000_sparc_accounts.sql`.
6. Apple Developer → Identifiers → `com.hetpatel.sparc`: turn on Sign in with Apple and Push Notifications.
7. In the ignored file `ios/RemoteAccess.local.xcconfig`, set `SPARC_SUPABASE_PROJECT = <project-reference>`
   and `SPARC_SUPABASE_KEY = <sb_publishable_...>` on separate lines. Use only the project reference before
   .supabase.co. Xcode reads these settings for Debug and Release. CI can supply the same build settings.
   Rebuild the app. Without configuration Settings explains why access is unavailable. Keep all secret keys on the server.
8. SPARC Admin (Vercel project `sparc-tesla-callback`) → Environment Variables: `SUPABASE_URL` and
   `SUPABASE_SECRET_KEY` (Project Settings → API keys → secret key; never put it in the app). Redeploy.
9. Optional, so messages buzz the iPhone: Apple Developer → Keys → new key with Apple Push Notifications
   service. In Vercel add `APNS_KEY` (the .p8 file's text), `APNS_KEY_ID` and `APNS_TEAM_ID` (`VN6463GX9K`).
   Without them messages still show on Home.

## Status (2026-12-14)

Built and unit-tested, not yet run against a live project:
- Database: this schema and its rules.
- Pi (`sparc-pi`): `remote.py` (stdlib relay client), the `remote_link` / `remote_unlink` / `remote_status`
  operations and the `remote-relay` capability. The controller tests use a local relay fixture. A live pairing still needs a configured project and a nearby phone.
- App: Sign in with Apple (`Cloud/CloudAccount.swift`), the relay transport (`Cloud/RemoteRelay.swift`), the router
  falling back to the relay after Wi-Fi, the setup question, Settings → Remote access, and the Home offer.

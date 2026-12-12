# CallerReveal

Caller ID and spam protection app for Egypt (Flutter + Supabase).

## What works now

- Sign in with your phone number and a code
- Choose the name people see when you call them (changeable once every 30 days)
- Search any number: name, how sure we are, spam score and reason, other names, average calls
- Report a number as spam (with a reason), mark a call as useful, suggest a name
- Daily search limit (10), +5 per name you suggest that 3 users confirm

Coming next: caller ID on incoming calls (Android call screening).

## Change limits and rewards (no code change)

Open Supabase > **Table Editor**:

- `app_settings`: daily search limit, how many votes confirm or hide a name, spam score settings, invite download link.
- `reward_rules`: rewards per event. `every_n` = every how many (friends joined, names confirmed), `reward_type` = `points` or `daily_searches`, `amount`, `active` to switch a rule on or off. Add a row for a new reward.

Changes apply on the next request. If a number setting is deleted or mistyped, a safe default is used.

## Project layout

| Path | What it is |
| --- | --- |
| `lib/` | Flutter app (Arabic, right-to-left) |
| `supabase/migrations/` | Database tables and server logic, already applied to Supabase |
| `supabase/functions/api/` | The one API the app calls (Edge Function), already deployed |
| `.github/workflows/build-android.yml` | Builds the APK on every push to `main` |

## Build the app

1. Push to `main`, or run **Build Android APK** from the **Actions** tab.
   (The Supabase address is built into `lib/main.dart`; repo secrets `SUPABASE_URL` / `SUPABASE_ANON_KEY` can override it.)
2. Download the APK from the run's **Artifacts** section and install it.

## Sign in during testing

Phone sign-in needs Supabase's phone provider turned on, with test numbers:
**Authentication > Sign In / Providers > Phone**. See the setup steps in the chat.

## Security

- The app never reads tables. Every request goes through `supabase/functions/api`, which checks the login.
- Phone numbers are stored only as HMAC-SHA256 fingerprints. The key is the Edge Function
  secret `NUMBER_HASH_KEY`, outside the database, so a copy of the database alone reveals no numbers.
  Keep a copy of that key: without it, stored fingerprints can't be matched again.
- A user can only claim the number they verified by code.

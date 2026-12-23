# Connect web

Garmin's Personal API doesn't have everything. FitVault can get two more things from Garmin Connect web, the interface Garmin's own apps use:

- steps every 15 minutes
- sleep stages: when you were in deep, light or REM sleep, or awake

It's off by default. **This is not an official API.** Garmin can change or block it at any time, and its terms may not allow this kind of use. Turn it on only if you're fine with that.

## Signing in

Click **Sign in with Garmin…** in Settings > Connect web, or run `fitvault connect login`. You sign in on Garmin's page in your browser, so FitVault never sees your password. It only keeps the session, in your Keychain.

The sign-in lasts 30 days and renews itself while FitVault syncs. If Garmin ends it, FitVault asks you to sign in again.

## Older days

Garmin archives this data after a few months. FitVault asks Garmin to restore up to 20 archived days per day, newest first, and downloads them when they're ready. Two and a half years take about a month. You can see the progress in Settings > Connect web and turn it off there.

## If it stops working

Only the steps and sleep stages stop, everything else keeps syncing. When Garmin says there were too many requests, FitVault pauses Connect web for 6 hours.

`fitvault connect test` checks the sign-in without saving anything. `fitvault connect logout` signs out and keeps the data you already have.

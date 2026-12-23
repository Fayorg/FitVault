# FitVault

A macOS menu bar app that keeps a local copy of your Garmin Connect data, exposes it to AI apps on your Mac (Claude, Codex, Gemini CLI and others) through a local MCP server, and exports it to CSV, JSON or SQLite. Nothing is exposed to the internet.

Built on [swift-garmin-personal-api](https://github.com/Fayorg/swift-garmin-personal-api), an unofficial client. Not affiliated with Garmin.

Work in progress: the sync core, the `fitvault` command-line tool, the `fitvault-mcp` server, exports, backups and the menu bar app work today. Releases are signed and notarized, and the app updates itself.

## Install

**[Download FitVault](https://fayorg.github.io/FitVault/download/)** for macOS 14 or later (Apple silicon and Intel).

1. Open `FitVault-X.Y.Z.dmg` from your Downloads folder.
2. Drag FitVault onto the Applications folder.
3. Open FitVault from Applications. macOS asks once whether to open an app downloaded from the internet: click Open.
4. FitVault asks for your Garmin Personal API key and how much history to download.

If you open FitVault straight from the disk image or from Downloads, it offers to move itself to Applications and restarts from there. It needs to stay in one place so AI apps, the `fitvault` command and updates can find it.

FitVault checks for updates once a day and offers to install them. Settings > Updates shows the version and has a Check now button.

To try changes before they're released, turn on **Get beta updates** in Settings > Updates. FitVault then looks for a new build every hour and shows an Update button in the menu when there is one. The button always installs the newest beta. Betas can have bugs. When you turn it off, you stay on the beta you have until the next regular version is out.

The download link always gets the newest release whose disk image is ready, so it keeps working while a new release is being built. Every version is also on the [releases page](https://github.com/Fayorg/FitVault/releases).

### Uninstall

Open Settings > General and click **Uninstall…**. FitVault stops opening at login, disconnects from every AI app that uses it (backing up their configs first), removes the `fitvault` command from `~/.local/bin`, moves itself to the Trash and quits. It asks first what to do with your data: keep it on this Mac (the default), or also move the data folder to the Trash and delete the saved Garmin key, Connect web sign-in, backup passwords and backup key from the Keychain. Backups outside FitVault's data folder are always kept, and if some are encrypted it reminds you that you need your passphrase or recovery words to open them. Anything FitVault can't remove on its own, such as Zed's settings, is listed before it quits.

By hand:

1. Disconnect your AI apps in Settings > AI apps (or with `fitvault ai remove <app>`) and turn off Open FitVault at login.
2. Quit FitVault and move it to the Trash.
3. Delete `~/.local/bin/fitvault` if you installed the command.
4. To remove your data too, delete `~/Library/Application Support/FitVault` and the `ch.eliebaier.fitvault` items in Keychain Access.

## Requirements

- macOS 14 or later
- A Garmin Connect Personal API key
- Swift 6, only to build from source

## Menu bar app

FitVault lives in the menu bar and has no Dock icon. On first launch it asks for your API key and how much history to download, then:

- syncs in the background (every 3 hours by default, after waking from sleep, and when the network comes back);
- shows your 7-day weight trend, last night's sleep (with a timeline of its stages when Connect web is on), HRV status, resting heart rate and what you logged eating today;
- shows your live heart rate in the menu bar while your watch broadcasts it over Bluetooth, and more live metrics from a paired Garmin watch (see below);
- backs up to this Mac and any other place you add (NAS, cloud storage, another disk), encrypted if you want, and restores from any of them;
- exports any date range from the Export window;
- connects AI apps to the bundled `fitvault-mcp` in one click from Settings > AI apps (AI apps in the menu opens it), backing up any config file it changes, and lets you choose there whether AI apps may see GPS positions (off by default);
- installs the bundled `fitvault` command-line tool to `~/.local/bin`;
- reminds you before the API key expires and notifies you when syncing keeps failing;
- optionally signs in to Garmin Connect web for 15-minute steps and sleep stage timelines (Settings > Connect web, unofficial, see below);
- offers to move itself to Applications when opened from elsewhere, and uninstalls itself from Settings > General.

The app and the command-line tool share the same vault. If both try to sync at once, the second one waits for the next run.

### Live heart rate

Turn on Settings > Watch > Connect to my watch, start Broadcast Heart Rate on the watch (on most Garmin watches: Sensors & Accessories > Wrist Heart Rate), then pick the watch once from the list. From then on FitVault connects by itself whenever the watch broadcasts and shows ♥ and your heart rate in place of its menu bar icon. Any Bluetooth heart rate sensor works the same way.

- The watch stays connected to your phone and Garmin Connect.
- The broadcast runs until you press STOP on the watch and uses more battery. An activity's settings can start it automatically with the activity.
- Readings stay on your Mac and are not saved.
- macOS doesn't deliver Bluetooth data to menu bar apps in the background, so the bundled `fitvault-watch` helper talks to the watch and passes the readings to the app. It quits when FitVault quits.

#### Pairing a Garmin watch

Settings > Watch > Pair this Mac with the watch (off by default) lets FitVault read more from a Garmin watch through Garmin's private Bluetooth protocol, the one Garmin Connect uses:

- While the watch broadcasts, the menu also shows stress, Body Battery, respiration, steps, calories and floors, live.
- While your phone isn't connected to the watch (Bluetooth off, or the phone in another room), FitVault reads the same values every 30 seconds without the broadcast. Each read holds the connection for about a second, so the phone can always get back in. The menu bar shows an outlined ♥ for these readings.
- While the phone is connected and the watch isn't broadcasting, there is nothing to read: the watch doesn't accept a second connection then.
- The first time, macOS shows a pairing code. Check it matches the watch and accept it on both. The phone stays paired.
- To undo, turn the setting off and remove the watch under System Settings > Bluetooth.

Tested with a Descent G1 Solar. The protocol is undocumented, so a watch update could break it.

## Command-line tool

```sh
swift build -c release
.build/release/fitvault setup --history all
.build/release/fitvault sync
.build/release/fitvault status
```

| Command | What it does |
| --- | --- |
| `fitvault setup [--history 6m\|1y\|2y\|3y\|5y\|all\|YYYY-MM-DD]` | Choose how much history to download. Asks interactively when `--history` is omitted. Choosing an earlier date resumes the backfill. |
| `fitvault sync` | Fetch recent days and continue the history backfill. Safe to interrupt and rerun. |
| `fitvault sync --no-backfill` | Only fetch recent days. |
| `fitvault sync --dataset sleep --dataset weight` | Only sync some datasets. |
| `fitvault status` | Show where your data starts, per-dataset progress and row counts. |
| `fitvault export --format csv\|json\|raw\|sqlite\|fit\|summary [--from] [--to] [--out]` | Export the vault (see below). |
| `fitvault fit <id> [--section laps] [--max-points 300] [--from 600] [--to 1200] [--field heart_rate] [--gps]` | Decode an activity's original FIT file and print what `activity_fit` returns. `--messages` prints every decoded message instead. |
| `fitvault fit --check-all` | Decode every stored activity file and print counts only: files that failed, checksum mismatches and messages by type. |
| `fitvault backup` | Back up to every place now, or to one with `--to <place>`. |
| `fitvault backup places\|add\|test\|remove\|list` | Manage the places and see their backups. Passwords are asked for or read from stdin, never passed as an option. |
| `fitvault backup encryption on\|status\|change-passphrase\|recovery-words` | Set up encryption and show the recovery words. |
| `fitvault backup save-copy <file>` | Save one file with everything in it, activity files included. |
| `fitvault restore [<file>]` | Restore a backup file, or the newest backup of a place with `--from <place>`. `--undo` goes back. |
| `fitvault key status\|test\|set\|remove` | Find, test, or store the API key in the Keychain. The key is never printed. |
| `fitvault connect login\|status\|test\|restore\|logout` | Optional Garmin Connect web sign-in (unofficial, see below). |
| `fitvault ai [list\|add\|remove\|show] [<app>]` | Connect FitVault to AI apps (see below). |
| `fitvault db path` | Print the database path. |

The API key is read from, in order: `--key-file`, `GARMIN_PERSONAL_API_KEY`, the Keychain (`fitvault key set`), then `~/.config/garmin/connect-personal-api-key`.

## AI apps (MCP)

`fitvault-mcp` is a local [Model Context Protocol](https://modelcontextprotocol.io) server. AI apps on your Mac start it themselves and talk to it over stdio; it does not open a network port. When an app calls a tool, the result becomes part of your conversation and is sent to that app's provider (Anthropic, OpenAI, Google, xAI…) like anything else you type.

Connect an app in one click from Settings > AI apps in the menu bar app, or from a terminal:

```sh
fitvault ai                 # list apps and whether they are connected
fitvault ai add codex       # connect one
fitvault ai remove codex    # disconnect it
fitvault ai show zed        # print the config to add it by hand
```

| App | `fitvault ai add` | What FitVault changes |
| --- | --- | --- |
| Claude Desktop | `claude-desktop` | `~/Library/Application Support/Claude/claude_desktop_config.json` |
| Claude Code | `claude-code` | Runs `claude mcp add --scope user` |
| Codex (in the ChatGPT desktop app, or the CLI) | `codex` | Runs `codex mcp add` (the copy inside ChatGPT.app works), which writes `~/.codex/config.toml` |
| Gemini CLI | `gemini` | `~/.gemini/settings.json` |
| Antigravity (CLI and IDE) | `antigravity` | `~/.gemini/config/mcp_config.json` |
| Grok CLI | `grok` | Runs `grok mcp add` |
| VS Code (GitHub Copilot) | `vscode` | Opens VS Code's own install prompt |
| Cursor | `cursor` | `~/.cursor/mcp.json` |
| Windsurf | `windsurf` | `~/.codeium/windsurf/mcp_config.json` |
| LM Studio | `lm-studio` | Opens LM Studio's own install prompt |
| Zed | `zed` | Nothing: `fitvault ai show zed` prints the config to paste |

Config files are backed up next to the original (`*.bak-fitvault-YYYYMMDD-HHMMSS`) before they change, other servers and settings are kept, and a file that isn't plain JSON is never rewritten. Apps are pointed at `fitvault-mcp` inside FitVault.app, so updates cover them. `fitvault ai show other` prints a config for any other app that can run a local MCP server:

```json
{
  "mcpServers": {
    "fitvault": { "command": "/Applications/FitVault.app/Contents/MacOS/fitvault-mcp" }
  }
}
```

Apps whose chats run in the cloud (claude.ai, chatgpt.com, regular chats in the ChatGPT desktop app, the Gemini app) can only reach MCP servers on the internet, so they can't use FitVault. In the ChatGPT desktop app, use a Codex chat. The `summary` export is a short report you can paste into them instead.

Read tools use a read-only connection: `vault_overview`, `daily_metrics`, `weekly_summary`, `weight_trend`, `recovery`, `list_activities`, `activity_detail`, `activity_fit`, `sleep`, `sleep_stages`, `nutrition_log`, `strength_log`, `training_plan`, `coaching_context`, `weekly_checkin`, `describe_schema` and `run_sql` (a single SELECT statement, no ATTACH or PRAGMA, row-capped, stopped after 5 seconds).

`activity_fit` decodes the activity's original FIT file from the `activities` folder: session totals, laps, strength sets with rest and heart rate per set, splits, swim lengths, time in zones, events, devices, the workout followed and a downsampled time series with full-resolution statistics. It never calls Garmin. The answer is kept under about 60 KB by lowering the number of points. Ask for a window (`from_s`, `to_s`) or a few `fields` to get more detail.

GPS positions are not shared with AI apps unless you turn on "Share GPS locations with AI apps" in Settings > AI apps. While it is off, `activity_fit` leaves positions out, `run_sql` sees activity JSON in `raw_payload` without start and end coordinates, and queries that name the `main` schema or `sqlite_dbpage` are refused. The normalized tables have no coordinates.

Resources: `fitvault://schema` (tables, columns, units) and `fitvault://profile` (profile, goals, latest weight).

Write tools only touch the coaching tables: `log_meal`, `log_strength`, `set_goal`, `plan_training`, `update_training`, `plan_meals`, `save_grocery_list`, `add_note` and `delete_entry`. Garmin data is never modified.

Prompts: `weekly_checkin` reviews the last full week against your goals and proposes next week; `daily_log` turns a free-form description of your day into meal and lift entries. Apps that don't show MCP prompts, such as Codex, get the same check-in steps from the `weekly_checkin` tool.

## Exports

| Format | Output |
| --- | --- |
| `csv` | Zip with one CSV per table, plus weekly and per-day rollups |
| `json` | One JSON document with every normalized and coaching table |
| `raw` | Zip of the exact Garmin responses, one file per dataset and day, with an index |
| `sqlite` | A consistent copy of the whole database (`VACUUM INTO`) |
| `fit` | Zip of the original activity files |
| `summary` | A short Markdown report (12 weeks and the last 14 days) to paste into any chatbot |

`--from` and `--to` limit every format except `sqlite`. Files go to the `exports` folder unless `--out` is given.

## Backups

FitVault always keeps backups on this Mac. Add more places in Settings > Backups or with `fitvault backup add`:

| Place | Notes |
| --- | --- |
| Folder or disk | An external disk, or the folder of a sync app such as Google Drive, OneDrive or Dropbox |
| iCloud Drive | A FitVault folder in your iCloud Drive |
| NAS (SMB) | `smb://nas.local/backups`. FitVault connects on its own, nothing appears in Finder |
| SFTP | Password or SSH key. The server's key is remembered, and a different one is refused |
| S3 | Amazon S3, Google Cloud Storage, Backblaze B2, Cloudflare R2, Wasabi, or any compatible server |
| WebDAV | Nextcloud, ownCloud and others |

- **When**: every day, every week or only by hand, set per place. A place that can't be reached is tried again when the Mac wakes, the network changes or a disk is connected. Cloud places wait while the Mac is on a network with a data limit.
- **NAS at home and over a VPN**: by default FitVault backs up whenever it can reach the place, whichever network you're on. If the NAS has another address over your VPN, enter it as the second address. You can also limit a place to networks you choose.
- **Checks**: every copy is checked after it's written, and once a month a backup is downloaded and opened again.
- **How many**: the newest backup of each of the last 14 days, plus one per week for 8 weeks. Each place can have its own numbers. Activity files are stored once and shared by all backups in a place.
- **Smaller vault**: if the vault suddenly has much less data than the last backup, FitVault stops removing old backups and asks you to check.

On Backblaze B2, set the bucket's lifecycle to "Keep only the last version", or removed backups keep taking up space. Versioning with Object Lock on an S3 bucket keeps backups safe even from someone who gets hold of the key, but the bucket then needs a lifecycle rule to remove old versions.

### Encryption

Turn it on in Settings > Backups or with `fitvault backup encryption on`. You choose a passphrase and get 12 recovery words, and either one opens every backup. Encryption happens on your Mac, so the place never sees readable data. It can be turned off per place. Nobody can open the backups without the passphrase or the words, so keep the words somewhere other than this Mac.

The vault on your Mac itself isn't encrypted by FitVault. FileVault does that.

### Restoring

Open Settings > Backups > **Restore…**, double-click a `.fitvault` file, or choose **Restore from a backup…** on the welcome screen of a new Mac. FitVault shows what's in the backup before anything changes. Meals, notes, plans and sets you logged after the backup are kept unless you say otherwise. The current data is saved first, so **Undo restore…** brings it back. Backups made by FitVault 0.4 and older (`.sqlite` files) can be restored too.

Passwords and keys are never part of a backup, so a new Mac asks for the Garmin key again.

### Opening a backup without FitVault

A readable `.fitvault` file is a zip with `fitvault.sqlite`, `settings.json` and `manifest.json`. Rename it to `.zip` to open it. Activity files are in the `files` folder next to the backups, or inside the file if you used **Save a copy…**.

An encrypted one is the same zip inside an [Apple Encrypted Archive](https://developer.apple.com/documentation/applearchive) (HKDF-SHA256, AES-256-CTR, HMAC-SHA256), which macOS can open:

```sh
aea decrypt -i backup.fitvault -o backup.zip -key-value hex:<key>
```

`fitvault backup encryption recovery-words --to-key` turns your 12 words into `<key>`. Without FitVault, this does the same with [english.txt](https://github.com/bitcoin/bips/blob/master/bip-0039/english.txt) in the same folder:

```python
import getpass, hashlib, hmac
listed = open("english.txt").read().split()
words = getpass.getpass("12 recovery words: ").split()
bits = "".join(f"{listed.index(word):011b}" for word in words)
secret = int(bits[:128], 2).to_bytes(16, "big")
step = hmac.new(bytes(32), secret, hashlib.sha256).digest()
print(hmac.new(step, b"fitvault backup key v1\x01", hashlib.sha256).hexdigest())
```

The words follow [BIP39](https://github.com/bitcoin/bips/blob/master/bip-0039.mediawiki), like crypto wallets, and hold the 128-bit key itself. The word list is from the BIP39 authors (MIT license). In each encrypted file, the archive's authentication data holds a JSON header with the same key locked by your passphrase (PBKDF2-HMAC-SHA256 with 2,000,000 rounds, then AES key wrap).

## Where data lives

Everything is stored in `~/Library/Application Support/FitVault` (override with `--home` or `FITVAULT_HOME`):

- `fitvault.sqlite`: the vault (SQLite, WAL mode)
- `before-upgrade/`: a copy of the vault from before each of the last 3 database upgrades. If FitVault can't save this copy, it doesn't upgrade the vault. To go back, quit FitVault and copy one over `fitvault.sqlite`.
- `activities/<id>.zip`: original FIT files, decoded on demand by `activity_fit` and `fitvault fit`
- `backups`: the backups on this Mac
- `settings.json`, `token.json` (access token cache, mode 0600), `backup-state.json` (when each place was last backed up), `sync.lock`, `backup.lock`

The database has three layers:

- **Raw archive**: every API response, split per day for range endpoints and deduplicated by SHA-256 (`raw_payload`). Nothing is lost if the normalized tables change later.
- **Normalized tables**: `daily_summary`, `sleep`, `hrv`, `weight`, `vo2max`, `heart_rate_daily`, `activity`, `exercise_set`, `workout_step`, `nutrition_daily`, `food_log`, `weight_goal`, `profile`.
- **Coaching tables**: `goal`, `training_plan`, `meal_plan`, `grocery_list`, `note`, `meal_log`, `strength_log`, plus the `v_week`, `v_weight_daily` and `v_nutrition_daily` views.

## How syncing works

- Each run re-fetches the last three days, so late uploads and edits are picked up.
- The backfill walks backwards in the largest window each endpoint accepts and stops after a year with no data. If Garmin rejects a window, it is halved and retried. Progress is saved after every chunk.
- With "Everything Garmin has", FitVault finds where your data starts on its own; the app and `fitvault status` show that date.
- Intraday steps, stress, Body Battery, Pulse Ox and overnight HRV readings are kept as raw JSON. Daily totals for them are in `daily_summary`, `hrv` and `heart_rate_daily`.
- Per-day endpoints (intraday heart rate, Pulse Ox, overnight HRV) only go back as far as your daily summaries do.
- Activities are paged 500 at a time. New or changed activities also get their details, workout steps and original FIT file.
- One failing dataset does not stop the others. Authentication and rate-limit errors stop the run.
- A lock file makes sure only one sync runs at a time.

## Garmin Connect web (optional, unofficial)

Some data isn't available through the Personal API. FitVault can fetch it through Garmin Connect web, the interface Garmin's own apps use. For now this is 15-minute steps and the sleep stage timeline (when each stage of a night started and ended). It is off by default, and the Personal API stays the source for everything else.

This interface is not a public API. Garmin can change or block it at any time, and its terms may not allow automated access. FitVault identifies itself the way Garmin's mobile app does, as other open-source Garmin clients do. Turn it on only if you accept that.

- **Sign in** with `fitvault connect login` or Settings > Connect web. Garmin's sign-in page opens in your browser, including any two-factor step, then hands a one-time ticket to a listener on `127.0.0.1`. FitVault never sees your password. It keeps only the session tokens, in the Keychain item "FitVault Garmin Connect web session".
- **Session**: the access token renews itself. The sign-in lasts 30 days and is extended each time the access token renews, about once a day while FitVault syncs. If Garmin ends it, the app asks you to sign in again; FitVault never signs in on its own.
- **Data**: the `steps_interval` table holds one row per 15-minute bucket, with GMT and local start and end times and Garmin's activity level. `date` is the local day; summing `steps` by `date` matches `daily_summary.steps`. Garmin uses one UTC offset per day, so around daylight saving changes two days can share an hour of buckets; the key is `(date, start_gmt)`. The original JSON is in `raw_payload` under `stepsIntraday`.
- **Sleep stages**: the `sleep_stage` table holds one row per stretch of `deep`, `light`, `rem` or `awake` sleep, in order, with GMT and local start and end times and `duration_s`. `date` is the night's date (the morning it ended), the same as `sleep.date`, and the stretches add up to the stage totals in `sleep`. Local times use the offset Garmin recorded for that night. Garmin's full answer for the night, which also has heart rate, stress, Body Battery, HRV, breathing and movement during sleep, is kept in `raw_payload` under `sleepStages` (about 90 KB a night). The `sleep_stages` MCP tool returns one night or up to 14, with the time to the first deep and REM sleep, awake periods and the longest unbroken sleep, and says why a night has no timeline. The menu shows last night's stages under the sleep row.
- **History**: the first download makes one request per day back to where your daily summaries start for 15-minute steps (about 16 minutes for two and a half years), and one per night with sleep for sleep stages, at one request per second. Garmin archives both after a few months, and archived days come back empty; they are kept as raw JSON without rows.
- **Restoring archived days**: while this is on (the default; `fitvault connect restore on|off` or Settings > Connect web), each sync asks Garmin to restore a few archived days, newest first, and downloads them a few seconds later (or on a later sync if Garmin needs longer). Only days at least 30 days old are requested, when their daily summary has steps or their night has no stage timeline yet. One restore brings back both, so sleep stages need no extra requests. A night that started before midnight also asks for the evening's day, and each restored day re-checks its own night and the next one. Garmin limits how many restores it accepts per day, so FitVault asks for at most 20 in 24 hours (`connectWebRestoresPerDay` in `settings.json`) and pauses for a day if Garmin says the limit is reached. Restoring two and a half years takes about a month. `fitvault connect status` and Settings > Connect web show the progress, the restores used in the last 24 hours and an estimated finish date, and the `connect_web_restore` table tracks each day.
- **Failures stay contained**: if Connect web fails, needs a new sign-in or is rate-limited (FitVault then pauses it for 6 hours), only its datasets are skipped. The Personal API keeps syncing. The menu and Settings > Connect web show when Garmin is throttling FitVault and when it resumes, and during a download the menu shows the time left.
- `fitvault connect status [--show-account]` shows the sign-in state, `fitvault connect test [--date YYYY-MM-DD]` fetches one day's steps (compared with the daily summary) and that night's sleep stages without writing anything, and `fitvault connect logout` removes the Keychain item and turns Connect web off. Synced data stays.

## Development

```sh
swift build --build-tests -Xswiftc -warnings-as-errors
swift test
```

Tests use synthetic data only.

The app is an Xcode project generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
brew install xcodegen
cd App && xcodegen generate
open FitVault.xcodeproj
```

Builds are ad-hoc signed by default. To sign with your own team, create `App/Config/Signing.local.xcconfig` (it is ignored by git):

```
CODE_SIGN_STYLE = Automatic
CODE_SIGN_IDENTITY = Apple Development
DEVELOPMENT_TEAM = YOURTEAMID
```

## Releases and updates

The app checks this repository's GitHub releases once a day (every hour for betas) with [Sparkle](https://sparkle-project.org) and verifies each update's EdDSA signature before installing it. Development builds do not check for updates.

Pushing a `vX.Y.Z` tag runs the release workflow: it builds, signs with a Developer ID certificate, checks that the app starts and stays open, notarizes and staples it, packs it into a disk image that is signed, notarized and stapled too, signs the update for Sparkle and publishes `FitVault-X.Y.Z.dmg`, `FitVault-X.Y.Z.zip`, their SHA-256 checksums and `appcast.xml` to a GitHub release. People install from the disk image; Sparkle updates from the zip. The tag must match `Vault.version`. If the workflow creates the release, it is published only once every file is uploaded. If you create the release on GitHub and generate its notes there, choose the last version as the previous tag, not `beta`.

### Betas

Every push to `master` that passes CI is also built, signed and notarized as a beta, without a disk image. All betas share one GitHub prerelease with the tag `beta`: its `appcast.xml` points to the newest build, and the 10 newest zips are kept. Pushes that don't change the app (`App/`, `Sources/`, `Package.swift` or `Package.resolved`) are skipped, and if several pushes wait for a build, only the newest is built.

- **Versions**: a beta is named after the next version, such as `0.5.0-beta.120`. That is `Vault.version` if it isn't released yet, otherwise the next patch version.
- **Build numbers**: Sparkle compares these, not the version. A beta's build number is the number of commits (`120`) and a release's is the same with `.1` (`120.1`), so a release is newer than the beta of the same commit and older than the next beta.
- **A bad beta**: revert the change on `master`, and the revert goes out as the next beta. To stop a beta at once, delete `appcast.xml` from the `beta` prerelease.
- **Database migrations are final once they're on `master`**, because people on betas have already run them. Fix a mistake with a new migration, never by editing the old one.

### Secrets

The workflows need these repository secrets:

| Secret | Contents |
| --- | --- |
| `DEVELOPER_ID_CERTIFICATE_P12` | Base64 of the exported Developer ID Application certificate and key (.p12) |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | Password of that .p12 |
| `APPLE_TEAM_ID` | Apple Developer team ID |
| `NOTARY_API_KEY_P8` | Base64 of an App Store Connect API key (.p8) |
| `NOTARY_API_KEY_ID` | Its key ID |
| `NOTARY_API_ISSUER_ID` | Its issuer ID |
| `SPARKLE_PRIVATE_KEY` | Sparkle EdDSA private key (`generate_keys -x`) |

### Download page

The download page lives in `site/` and is published to GitHub Pages (Settings > Pages, source GitHub Actions) by the Download page workflow whenever `site/` changes on `master`. It doesn't need publishing for each release: when someone opens it, it asks the GitHub API for the newest published release with a `FitVault-*.dmg`, falls back to the newest zip, and if GitHub can't be reached it links to the releases page instead.

## License

GPL-3.0. See [LICENSE](LICENSE).

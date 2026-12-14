# FitVault

A macOS menu bar app that keeps a local copy of your Garmin Connect data, exposes it to Claude through a local MCP server, and exports it to CSV, JSON or SQLite. Nothing is exposed to the internet.

Built on [swift-garmin-personal-api](https://github.com/Fayorg/swift-garmin-personal-api), an unofficial client. Not affiliated with Garmin.

Work in progress: the sync core, the `fitvault` command-line tool, the `fitvault-mcp` server, exports, backups and a first version of the menu bar app are done. Signed releases with automatic updates are next.

## Requirements

- macOS 14 or later, Swift 6
- A Garmin Connect Personal API key

## Menu bar app

FitVault lives in the menu bar and has no Dock icon. On first launch it asks for your API key and how much history to download, then:

- syncs in the background (every 3 hours by default, after waking from sleep, and when the network comes back);
- shows your 7-day weight trend, last night's sleep, HRV status, resting heart rate and what you logged eating today;
- shows your live heart rate in the menu bar while your watch broadcasts it over Bluetooth, and more live metrics from a paired Garmin watch (see below);
- makes a verified backup once a day;
- exports any date range from the Export window;
- connects Claude Desktop and Claude Code to the bundled `fitvault-mcp` from Settings > Claude, showing the config change before writing it;
- installs the bundled `fitvault` command-line tool to `~/.local/bin`;
- reminds you before the API key expires and notifies you when syncing keeps failing.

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
| `fitvault backup` | Make a verified snapshot now. `backup list` shows them, `backup folder <path>` moves them (e.g. iCloud Drive or an external disk). |
| `fitvault key status\|test\|set\|remove` | Find, test, or store the API key in the Keychain. The key is never printed. |
| `fitvault db path` | Print the database path. |

The API key is read from, in order: `--key-file`, `GARMIN_PERSONAL_API_KEY`, the Keychain (`fitvault key set`), then `~/.config/garmin/connect-personal-api-key`.

## Claude integration (MCP)

`fitvault-mcp` is a local [Model Context Protocol](https://modelcontextprotocol.io) server that talks to Claude over stdio. It does not open a network port. When Claude calls a tool, the result becomes part of your conversation and is sent to Anthropic like anything else you type.

```sh
swift build -c release
cp .build/release/fitvault-mcp ~/.local/bin/
```

Claude Code:

```sh
claude mcp add --scope user fitvault -- ~/.local/bin/fitvault-mcp
```

Claude Desktop, in `~/Library/Application Support/Claude/claude_desktop_config.json`:

```json
{
  "mcpServers": {
    "fitvault": { "command": "/Users/you/.local/bin/fitvault-mcp" }
  }
}
```

Read tools use a read-only connection: `vault_overview`, `daily_metrics`, `weekly_summary`, `weight_trend`, `recovery`, `list_activities`, `activity_detail`, `sleep`, `nutrition_log`, `strength_log`, `training_plan`, `coaching_context`, `describe_schema` and `run_sql` (a single SELECT statement, no ATTACH or PRAGMA, row-capped, stopped after 5 seconds).

Resources: `fitvault://schema` (tables, columns, units) and `fitvault://profile` (profile, goals, latest weight).

Write tools only touch the coaching tables: `log_meal`, `log_strength`, `set_goal`, `plan_training`, `update_training`, `plan_meals`, `save_grocery_list`, `add_note` and `delete_entry`. Garmin data is never modified.

Prompts: `weekly_checkin` reviews the last full week against your goals and proposes next week; `daily_log` turns a free-form description of your day into meal and lift entries.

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

`fitvault backup` writes `fitvault-YYYYMMDD-HHMMSS.sqlite` with `VACUUM INTO`, checks it with `PRAGMA quick_check`, copies new activity files and `settings.json` next to it, and keeps the newest backup of each of the last 14 days plus one per week for 8 weeks. To restore, quit FitVault and copy a backup over `fitvault.sqlite`.

## Where data lives

Everything is stored in `~/Library/Application Support/FitVault` (override with `--home` or `FITVAULT_HOME`):

- `fitvault.sqlite`: the vault (SQLite, WAL mode)
- `activities/<id>.zip`: original FIT files
- `settings.json`, `token.json` (access token cache, mode 0600), `sync.lock`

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

The app checks this repository's GitHub releases once a day with [Sparkle](https://sparkle-project.org) and verifies each update's EdDSA signature before installing it. Development builds do not check for updates.

Pushing a `vX.Y.Z` tag runs the release workflow: it builds, signs with a Developer ID certificate, notarizes, staples, signs the update for Sparkle and publishes `FitVault-X.Y.Z.zip` and `appcast.xml` to a GitHub release. The tag must match `Vault.version`. The workflow needs these repository secrets:

| Secret | Contents |
| --- | --- |
| `DEVELOPER_ID_CERTIFICATE_P12` | Base64 of the exported Developer ID Application certificate and key (.p12) |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | Password of that .p12 |
| `APPLE_TEAM_ID` | Apple Developer team ID |
| `NOTARY_API_KEY_P8` | Base64 of an App Store Connect API key (.p8) |
| `NOTARY_API_KEY_ID` | Its key ID |
| `NOTARY_API_ISSUER_ID` | Its issuer ID |
| `SPARKLE_PRIVATE_KEY` | Sparkle EdDSA private key (`generate_keys -x`) |

## License

GPL-3.0. See [LICENSE](LICENSE).

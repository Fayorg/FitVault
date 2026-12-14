# FitVault

A macOS menu bar app that keeps a local copy of your Garmin Connect data, exposes it to Claude through a local MCP server, and exports it to CSV, JSON or SQLite. Nothing is exposed to the internet.

Built on [swift-garmin-personal-api](https://github.com/Fayorg/swift-garmin-personal-api), an unofficial client. Not affiliated with Garmin.

Work in progress: the sync core, the `fitvault` command-line tool and the `fitvault-mcp` server are done. Exports, backups and the menu bar app are next.

## Requirements

- macOS 14 or later, Swift 6
- A Garmin Connect Personal API key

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
| `fitvault status` | Show per-dataset progress and row counts. |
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

Read tools use a read-only connection: `vault_overview`, `daily_metrics`, `weekly_summary`, `weight_trend`, `list_activities`, `activity_detail`, `sleep`, `nutrition_log`, `strength_log`, `coaching_context`, `describe_schema` and `run_sql` (a single SELECT statement, row-capped).

Write tools only touch the coaching tables: `log_meal`, `log_strength`, `set_goal`, `plan_training`, `update_training`, `plan_meals`, `save_grocery_list`, `add_note` and `delete_entry`. Garmin data is never modified.

Prompts: `weekly_checkin` reviews the last full week against your goals and proposes next week; `daily_log` turns a free-form description of your day into meal and lift entries.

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

## License

GPL-3.0. See [LICENSE](LICENSE).

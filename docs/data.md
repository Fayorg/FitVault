# Your data

Everything is in `~/Library/Application Support/FitVault`:

| File | What it is |
| --- | --- |
| `fitvault.sqlite` | All your data |
| `activities/` | The original FIT file of each activity |
| `backups/` | The backups on this Mac |
| `exports/` | Exports from the command line |
| `before-upgrade/` | A copy of the database from before each of the last 3 upgrades |
| `settings.json` | Your settings |

Your Garmin key and passwords are in the Keychain, not in this folder. With the [lock](security.md) on, they are in this folder instead, and your data here is encrypted, except your exports and any older readable backups.

To use another folder, set `FITVAULT_HOME` or pass `--home` to the `fitvault` command.

To go back to a database from before an upgrade, quit FitVault and copy the one from `before-upgrade` over `fitvault.sqlite`.

## The database

It's a normal SQLite file, so you can open it with any SQLite tool, unless you [locked FitVault](security.md). It has these kinds of tables:

- **Raw answers** (`raw_payload`): every answer from Garmin, exactly as it came.
- **Clean tables**: `daily_summary`, `sleep`, `sleep_stage`, `hrv`, `weight`, `activity`, `steps_interval` and others.
- **Your own entries**: `goal`, `training_plan`, `meal_plan`, `grocery_list`, `note`, `meal_log` and `strength_log`.
- **What AI apps read** (`ai_read`): the [list](ai-apps.md#see-what-they-read) of the last 30 days.

The views `v_week`, `v_weight_daily` and `v_nutrition_daily` have weekly and daily totals.

## Syncing

FitVault syncs every 3 hours. If your Mac was asleep or offline, it catches up when it's back. You can change the interval in Settings > Data.

Each sync downloads the last three days again, so late uploads and edits are picked up. Then it continues with your older history. You can stop it at any time and it picks up where it left off.

If one kind of data fails, the others still sync.

## Exports

Click **Export** in the menu, or use `fitvault export`.

| Format | What you get |
| --- | --- |
| `csv` | A zip with one CSV per table, plus daily and weekly totals |
| `json` | One JSON file with all clean tables and your own entries |
| `raw` | A zip with Garmin's exact answers |
| `sqlite` | A copy of the whole database |
| `fit` | A zip with the original activity files |
| `summary` | A short report of the last 12 weeks to paste into any chatbot |

## Uninstalling by hand

**Uninstall…** in Settings > General does all of this for you. If you can't open the app:

1. Disconnect your AI apps with `fitvault ai remove <app>`.
2. Quit FitVault and move it to the Trash.
3. Delete `~/.local/bin/fitvault`, if you installed the command.
4. To delete your data too, delete `~/Library/Application Support/FitVault` and the `ch.eliebaier.fitvault` items in Keychain Access.

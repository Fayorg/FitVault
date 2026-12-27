# Command line

Install the `fitvault` command in Settings > General. It uses the same data as the app.

| Command | What it does |
| --- | --- |
| `fitvault setup` | Choose how much history to download |
| `fitvault sync` | Sync now |
| `fitvault status` | Show what you have and how syncing is going |
| `fitvault export --format csv` | Export your data, see [formats](data.md#exports) |
| `fitvault backup` | Back up to every place now |
| `fitvault backup add` | Add a [backup place](backups.md), also `places`, `list`, `test` and `remove` |
| `fitvault backup encryption on` | Set a password for your backups, also `change-password` and `recovery-words` |
| `fitvault backup save-copy <file>` | Save everything in one file |
| `fitvault restore` | Restore the newest backup, or a file. `--undo` goes back |
| `fitvault ai` | Connect [AI apps](ai-apps.md) |
| `fitvault connect` | Manage [Connect web](connect-web.md) |
| `fitvault key` | Check, test, set or remove your Garmin key |
| `fitvault fit <id>` | Show what's in the original file of an activity |
| `fitvault db path` | Print where the database is |

Add `--help` to any command to see its options.

FitVault looks for the Garmin key in this order:

1. the file you pass with `--key-file`
2. the `GARMIN_PERSONAL_API_KEY` environment variable
3. the Keychain (`fitvault key set`)
4. `~/.config/garmin/connect-personal-api-key`

## With the lock on

When FitVault has a [lock](security.md), only the FitVault app can open your data. The command asks the app, which opens by itself if it isn't running.

| Command | With the lock |
| --- | --- |
| `status`, `sync`, `backup`, `backup list`, `backup places` | Work as before |
| `export`, `fit` | Work after you click **Allow** in FitVault |
| `ai`, `db path` | Work as before |
| Everything else, like `key`, `restore`, `setup` and `connect` | Only in the app |

If FitVault still has to be unlocked, the command waits up to 10 minutes for you.

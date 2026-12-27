# AI apps

FitVault comes with `fitvault-mcp`, a small [MCP](https://modelcontextprotocol.io) server that AI apps on your Mac can start. It runs locally and doesn't open a network port.

Connect an app in Settings > AI apps, or from a terminal:

```sh
fitvault ai                 # list apps and whether they are connected
fitvault ai add codex       # connect one
fitvault ai remove codex    # disconnect it
fitvault ai show zed        # print the config to add it by hand
```

## Supported apps

| App | Name in `fitvault ai` | What changes |
| --- | --- | --- |
| Claude Desktop | `claude-desktop` | `~/Library/Application Support/Claude/claude_desktop_config.json` |
| Claude Code | `claude-code` | Runs `claude mcp add --scope user` |
| Codex (CLI or ChatGPT desktop app) | `codex` | Runs `codex mcp add` |
| Gemini CLI | `gemini` | `~/.gemini/settings.json` |
| Antigravity | `antigravity` | `~/.gemini/config/mcp_config.json` |
| Grok CLI | `grok` | Runs `grok mcp add` |
| VS Code | `vscode` | Opens VS Code's install prompt |
| Cursor | `cursor` | `~/.cursor/mcp.json` |
| Windsurf | `windsurf` | `~/.codeium/windsurf/mcp_config.json` |
| LM Studio | `lm-studio` | Opens LM Studio's install prompt |
| Zed | `zed` | Nothing, you paste the config yourself |

FitVault backs up a config file before changing it and keeps your other servers and settings.

For any other app that can run a local MCP server, use this:

```json
{
  "mcpServers": {
    "fitvault": { "command": "/Applications/FitVault.app/Contents/MacOS/fitvault-mcp" }
  }
}
```

Chats that run in the cloud (claude.ai, chatgpt.com, the Gemini app, regular chats in the ChatGPT desktop app) can't reach FitVault. In the ChatGPT desktop app, use a Codex chat. For the others, export a `summary` and paste it into the chat.

## What they can do

**Read** your metrics, sleep, recovery, weight, activities, food and training. The main tools are `vault_overview`, `daily_metrics`, `weekly_summary`, `sleep`, `recovery`, `list_activities` and `activity_fit`, which opens the original file of an activity with its laps, sets and heart rate. For anything else there is `run_sql`, limited to a single `SELECT`.

**Write** only to your own notes: meals, strength sets, goals, training plans, meal plans, grocery lists and notes. Your Garmin data is never changed.

There are also two prompts: `weekly_checkin` reviews your last full week and proposes the next one, and `daily_log` turns a description of your day into meals and sets.

## Ask before reading or changing

When an AI app wants something, a question opens under the menu bar, for example "Allow Claude to see your sleep from last night?" or "Allow Claude to log a meal?". The app gets nothing until you answer.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/ask-dark.png">
  <img src="images/ask-light.png" width="800" alt="Two questions: allow Claude to see your sleep from last night, and allow Claude to log a meal">
</picture>

This is on by default. To turn it off, use **Ask me before AI apps read or change data** in Settings > AI apps.

| Answer | Reading | Changing |
| --- | --- | --- |
| **Allow** | The same data for 10 minutes | This one change |
| **Allow longer** > 1 hour | The same kind of data, any date | All changes |
| **Allow longer** > Always | The same kind of data, any date | All changes |
| **Don't allow** | Refuses the same request for 10 minutes | Refuses the same change for 10 minutes |

Answers count for one app only. You can take back an "Always" and forget recent answers in the same settings.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/ask-settings-dark.png">
  <img src="images/ask-settings-light.png" width="560" alt="The privacy settings for AI apps, with Claude always allowed to see sleep and weight">
</picture>

Good to know:

- If you don't answer within 50 seconds, the app is told to wait for you. The question stays for 5 more minutes. Answer it, then tell the app to try again.
- FitVault has to be running to ask. If it isn't, it opens by itself. If it can't open, nothing is shared.
- Without asking, an app can still see today's date, the names of the tables, and for which dates you have data.
- After updating from a version that didn't ask, restart your AI apps once. FitVault shows which ones.
- If an AI app works for you while you're away, for example on a schedule, choose Always for it.
- Long texts are shortened in the question. For a training plan or meal plan you see the days and titles.
- The app's name comes from the app itself. FitVault also shows which Mac app it runs in.

This stops the FitVault tools, not every way to your files. An AI app that can run commands on your Mac, like Claude Code or Codex, could still open FitVault's files or use the `fitvault` command without a question. If you allow such an app to run commands on its own, keep that in mind.

## Privacy

What an app reads becomes part of your conversation and goes to its provider (Anthropic, OpenAI, Google…).

GPS positions are not shared unless you turn on **Share GPS locations with AI apps** in Settings > AI apps. Town names in activities stay visible.

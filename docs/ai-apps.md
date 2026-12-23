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

## Privacy

What an app reads becomes part of your conversation and goes to its provider (Anthropic, OpenAI, Google…).

GPS positions are not shared unless you turn on **Share GPS locations with AI apps** in Settings > AI apps. Town names in activities stay visible.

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

**Read** your data. There is one tool for each kind, so a question always names what the app will see:

| Kind of data | Tools |
| --- | --- |
| Sleep | `read_sleep` |
| Heart rate and HRV | `read_heart_rate` |
| Stress and Body Battery | `read_stress` |
| Steps and calories burned | `read_steps` |
| Weight and body composition | `read_weight` |
| Activity list | `list_activities` |
| Activity details | `read_activity` |
| Strength sets | `read_strength` |
| Food and water | `read_food` |
| Goals | `read_goals` |
| Training plan | `read_training_plan` |
| Meal plan and grocery lists | `read_meal_plan` |
| Notes | `read_notes` |
| Profile and fitness level | `read_profile` |
| Women's health | `run_sql` only |

The activity list is only a preview: type, time, distance, calories, average heart rate and training load. Laps and heart rate curves are details, and FitVault asks for them for each activity. Names and GPS positions are left out unless you [share them](#privacy).

`read_days` puts several kinds next to each other, per day or per week, and asks for each of them.

`run_sql` runs the app's own query, for what the other tools can't answer. The question says so, names the kinds of data and the days, and lets you look at the query. The query never runs on your vault: FitVault copies only those kinds and days into a temporary database in memory, runs it there, and throws the copy away. Without dates, a query sees the last 30 days. Garmin's original answers are there too, in one table for each kind.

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
| **Allow** | The same data and days for 10 minutes | This one change |
| **Allow longer** > 1 hour | The same kind of data, any date | Changes to the same kind of data |
| **Allow longer** > Always | The same kind of data, any date | Changes to the same kind of data |
| **Don't allow** | Refuses the same request for 10 minutes | Refuses the same change for 10 minutes |

To change the 10 minutes, use **How long Allow lasts** in Settings > AI apps. You can choose up to 1 day, and "1 hour" under **Allow longer** then grows with it. **Don't allow** stays at 10 minutes. Changing this setting forgets your recent answers.

With **Always ask**, you answer every request and FitVault remembers nothing. "Always" answers from before are not used until you choose a period again. Requests that come at the same moment share one question.

Deleting always asks, even after "Always". That includes replacing sessions or meals that are already planned.

Answers count for one app only. You can take back an "Always" and forget recent answers in the same settings.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/ask-settings-dark.png">
  <img src="images/ask-settings-light.png" width="560" alt="The privacy settings for AI apps, with Claude always allowed to see sleep and weight and to change the food log">
</picture>

Good to know:

- If you don't answer within 50 seconds, the app is told to wait for you. The question stays for 5 more minutes. Answer it, then tell the app to try again.
- FitVault has to be running to ask. If it isn't, it opens by itself. If it can't open, nothing is shared.
- Without asking, an app can still see today's date, the names of the tables, for which dates you have data, and when FitVault last synced.
- After updating from a version that didn't ask, restart your AI apps once. FitVault shows which ones.
- Tools can get new names in an update. If an app says a tool is unknown, restart it.
- If an AI app works for you while you're away, for example on a schedule, choose Always for it, and don't use **Always ask**.
- Long texts are shortened in the question. For a training plan or meal plan you see the days and titles.
- The app's name comes from the app itself. FitVault also shows which Mac app it runs in.

This stops the FitVault tools, not every way to your files. An AI app that can run commands on your Mac, like Claude Code or Codex, could still open FitVault's files or use the `fitvault` command without a question. To stop that too, [lock FitVault](security.md) with a password or PIN.

## See what they read

Settings > AI apps lists what AI apps read in the last 30 days: which app, when, which data and days, and whether you allowed it. Click **Show all…** for the full list.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/ai-reads-dark.png">
  <img src="images/ai-reads-light.png" width="600" alt="The list of what AI apps read, with five reads by Claude and two by Codex today">
</picture>

FitVault saves what was read, never the data itself or the text of a query. Reads are also listed when FitVault doesn't ask you, marked **Authorization was off**. If FitVault can't add a read to the list, the app doesn't get the data.

The list is in your vault, and AI apps can't see it. Entries are deleted after 30 days, or when you click **Clear history…**. Backups and the `sqlite` export contain it too. Restoring a backup on the same Mac keeps the current list.

Not in the list:

- Changes and requests you refused.
- What an app did with the data afterwards.
- Reads that go around the FitVault tools: apps that open FitVault's files, or use the `fitvault` command. With the [lock](security.md) on, the files are encrypted, and exports with the command are listed.
- When FitVault doesn't ask you, reads by an app that has been running since before you updated from 0.6.0 or older. Restart your AI apps once after the update.

## Privacy

What an app reads becomes part of your conversation and goes to its provider (Anthropic, OpenAI, Google…).

AI apps don't get GPS positions unless you turn on **Share GPS locations with AI apps** in Settings > AI apps. They don't get the names of your activities either, because Garmin puts the town in most of them. That includes names you chose yourself. The question about your activities says whether names and positions are included. It shows you the name of an activity in any case, but the app doesn't get it.

What you write yourself, such as notes and Garmin's description of an activity, is not checked for places.

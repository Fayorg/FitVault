# FitVault

FitVault is a Mac menu bar app that keeps a copy of your Garmin Connect data on your own computer. You can look at it, back it up, export it, or ask an AI app about it.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-dark.png">
    <img src="docs/images/menu-light.png" width="396" alt="The FitVault menu with last night's sleep, weight, calories, HRV and resting heart rate">
  </picture>
  <br>
  <sub>All screenshots use made-up data. The sleep chart needs the optional <a href="docs/connect-web.md">Connect web</a> sign-in.</sub>
</p>

- **Sync**: downloads your sleep, HRV, heart rate, weight, activities and more every few hours, as far back as Garmin has them.
- **AI apps**: lets Claude, Codex, Cursor and others on your Mac answer questions about your data.
- **Backups**: to your Mac, a NAS, another disk or the cloud, encrypted if you want.
- **Security**: a password, PIN or Touch ID locks your data, your backups and what AI apps can see, if you want.
- **Exports**: CSV, JSON, SQLite or the original activity files.
- **Live heart rate**: shows what your watch broadcasts over Bluetooth in the menu bar.

There is no FitVault account or server. Your data only leaves your Mac if you connect an AI app or add a backup place somewhere else.

## Install

You need macOS 14 or later and a Garmin Personal API key, which you can create [on Garmin Connect](https://connect.garmin.com/app/settings/personalApiToken).

1. **[Download FitVault](https://fayorg.github.io/FitVault/download/)**, open the disk image and drag FitVault to Applications.
2. Open it, paste your key and choose how much history to download.

FitVault keeps itself up to date. To get new features early, turn on **Get beta updates** in Settings > General.

To remove it, click **Uninstall…** in Settings > General. It asks whether to keep your data.

## Ask AI about your data

Open Settings > AI apps and click **Connect** next to the app you use.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/ai-apps-dark.png">
    <img src="docs/images/ai-apps-light.png" width="640" alt="The AI apps settings, with Claude and Codex connected">
  </picture>
</p>

Then ask it something like:

- How did I sleep this month compared to last month?
- Is my resting heart rate going down?
- Look at my last run and plan my training for next week.

What the AI reads goes to its provider, like anything else you type. GPS positions and the names of your activities are left out unless you turn them on. FitVault [asks you first](docs/ai-apps.md#ask-before-reading-or-changing) when an app wants to read or change something, and [lists what each app read](docs/ai-apps.md#see-what-they-read). You can also [lock FitVault](docs/security.md) with a password or PIN, so apps that run commands can't go around that question.

## Documentation

- [AI apps](docs/ai-apps.md): supported apps, and what they can read and write
- [Security](docs/security.md): the password, PIN and Touch ID lock
- [Backups](docs/backups.md): places, encryption and restoring
- [Live watch data](docs/watch.md): heart rate and more over Bluetooth
- [Connect web](docs/connect-web.md): 15-minute steps and sleep stages (optional, unofficial)
- [Your data](docs/data.md): where it is, how syncing works and exports
- [Command line](docs/command-line.md): the `fitvault` command
- [Development](docs/development.md): building, releases and betas

## License

GPL-3.0, see [LICENSE](LICENSE).

FitVault is built on [swift-garmin-personal-api](https://github.com/Fayorg/swift-garmin-personal-api), my unofficial Garmin client. It is not affiliated with Garmin.

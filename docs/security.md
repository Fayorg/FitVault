# Security

You can lock FitVault with a password or a PIN. It's one lock for everything: your data on this Mac, your backups, and what AI apps can see.

It's off by default. Set it up on the welcome screen or in Settings > **Security**.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/security-setup-dark.png">
  <img src="images/security-setup-light.png" width="500" alt="Setting a password, with the choice between a password and a PIN">
</picture>

You get 12 recovery words too. They open everything if you forget your password. **Keep them somewhere other than your Mac.** They stay hidden while you type them, and FitVault keeps the windows that show them out of screenshots.

## Password or PIN

| | Password | PIN |
| --- | --- | --- |
| Length | At least 12 characters | 4 to 6 digits |
| Opens FitVault on this Mac | Yes | Yes |
| Opens your backups on another Mac | Yes | No, use your recovery words |

A PIN has so few combinations that a computer can try them all. That's why it only works together with a key that never leaves your Mac's security chip, which needs about a second for each try. A password is still safer, and 6 digits are safer than 4.

With **Unlock with Touch ID**, your fingerprint opens FitVault too. If you add or remove a fingerprint on your Mac, FitVault asks for your password or PIN once before Touch ID works again.

After 5 wrong tries, you have to wait before the next one.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/unlock-dark.png">
  <img src="images/unlock-light.png" width="420" alt="The window that asks for your PIN or Touch ID when FitVault starts">
</picture>

## What changes

- FitVault asks for your password, PIN or fingerprint once each time it starts. Until then, it doesn't sync or answer AI apps.
- Your data, Garmin key and backup passwords are encrypted on this Mac. Only the FitVault app can open them.
- Every new backup is encrypted.
- AI apps always have to ask before they read or change data, even if they can run commands.
- The `fitvault` command goes through the app, and exports need your **Allow**. See [what still works](command-line.md#with-the-lock-on).
- Other SQLite tools can't open the database. [Export](data.md#exports) a copy instead.

Restart your AI apps after you turn it on, because an app that was already connected may still have the old file open.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/security-dark.png">
  <img src="images/security-light.png" width="540" alt="The Security settings with a PIN, Touch ID, and what the lock protects">
</picture>

An AI app that can control your mouse could click **Allow** by itself. If you use one, turn on **Use Touch ID to allow AI requests**.

## Only for backups

If you only want encrypted backups, choose a password and turn off **Ask for it when FitVault starts**. The data on your Mac then stays as it is. If you already had a passphrase for your backups, it keeps working. You can lock the rest later.

## What it can't do

- **Take things back.** What an app already read stays in its conversation, and your exports stay readable.
- **Remove every old copy.** FitVault shows the readable backups and key file it finds. Time Machine may still have older ones.
- **Stop a fake question.** Another program could ask for your password and pretend to be FitVault. Say no when you didn't expect it.
- **Protect your files from being deleted.** Keep a backup somewhere else.

FileVault is still a good idea, because it protects everything else on your Mac.

A PIN needs a Mac with Apple silicon or a T2 chip. A password works on every Mac.

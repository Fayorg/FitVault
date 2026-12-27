# Backups

FitVault always keeps backups on your Mac. You can add more places in Settings > Backups, so a broken or lost Mac doesn't take them with it.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/backups-dark.png">
    <img src="images/backups-light.png" width="640" alt="The backup settings, with four places and encryption turned on">
  </picture>
</p>

## Places

| Place | Notes |
| --- | --- |
| Folder or disk | An external disk, or the folder of an app like Google Drive or Dropbox |
| iCloud Drive | A FitVault folder in your iCloud Drive |
| NAS (SMB) | `smb://nas.local/backups`. Nothing shows up in Finder |
| SFTP | Password or SSH key |
| S3 | Amazon S3, Google Cloud Storage, Backblaze B2, Cloudflare R2, Wasabi or any compatible server |
| WebDAV | Nextcloud, ownCloud and others |

Each place is backed up every day, every week or only by hand. If it can't be reached, FitVault tries again later. If your NAS has another address over a VPN, add it as the second address.

FitVault keeps the newest backup of each of the last 14 days, plus one per week for 8 weeks. You can change this per place. Every backup is checked after it's written, and once a month one is downloaded and opened again.

If your data suddenly gets a lot smaller, FitVault stops removing old backups and asks you to check.

On Backblaze B2, set the bucket's lifecycle to "Keep only the last version". Otherwise removed backups keep taking up space.

## Encryption

Turn it on in Settings > Backups. You choose a passphrase and get 12 recovery words, and either one opens your backups. Everything is encrypted on your Mac first, so the place never sees readable data.

**Keep the words somewhere other than your Mac.** Without them or the passphrase, nobody can open the backups.

This covers backups only. To encrypt the data on your Mac too, [lock your vault](ai-apps.md#lock-your-vault). It uses the same words and passphrase, and then every new backup is encrypted. FileVault is still a good idea, because it protects everything else on your Mac.

## Restoring

Click **Restore…** in Settings > Backups, or double-click a `.fitvault` file. On a new Mac, choose **Restore from a backup…** on the welcome screen.

You see what's in the backup before anything changes. Meals, notes, plans and sets you logged after the backup are kept, unless you say otherwise. If you change your mind, **Undo restore…** brings the old data back for 7 days.

Passwords and keys are never in a backup, so a new Mac asks for your Garmin key again.

## Opening a backup without FitVault

A readable `.fitvault` file is a zip. Rename it to `.zip` and you get `fitvault.sqlite`, `settings.json` and `manifest.json`. Activity files are in the `files` folder next to the backups, or inside the file if you used **Save a copy…**.

An encrypted one is the same zip inside an [Apple Encrypted Archive](https://developer.apple.com/documentation/applearchive) (HKDF-SHA256, AES-256-CTR, HMAC-SHA256), which macOS can open:

```sh
aea decrypt -i backup.fitvault -o backup.zip -key-value hex:<key>
```

To turn your 12 words into `<key>`, run `fitvault backup encryption recovery-words --to-key`. If you don't have FitVault anymore, this script does the same. It needs [english.txt](https://github.com/bitcoin/bips/blob/master/bip-0039/english.txt) in the same folder:

```python
import getpass, hashlib, hmac
listed = open("english.txt").read().split()
words = getpass.getpass("12 recovery words: ").split()
bits = "".join(f"{listed.index(word):011b}" for word in words)
secret = int(bits[:128], 2).to_bytes(16, "big")
step = hmac.new(bytes(32), secret, hashlib.sha256).digest()
print(hmac.new(step, b"fitvault backup key v1\x01", hashlib.sha256).hexdigest())
```

The words follow [BIP39](https://github.com/bitcoin/bips/blob/master/bip-0039.mediawiki) (the word list is under the MIT license) and hold the 128-bit key itself. Each encrypted file also has a JSON header in the archive's authentication data, with the same key locked by your passphrase (PBKDF2-HMAC-SHA256 with 2,000,000 rounds, then AES key wrap).

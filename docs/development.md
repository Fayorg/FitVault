# Development

You need Swift 6. Build and test with:

```sh
swift build --build-tests -Xswiftc -warnings-as-errors
swift test
```

The tests only use made-up data.

The database can be encrypted for the [vault lock](ai-apps.md#lock-your-vault), so FitVault uses [SQLCipher](https://www.zetetic.net/sqlcipher/) instead of the SQLite in macOS. [GRDB](https://github.com/groue/GRDB.swift) needs a small change in its `Package.swift` for that, which is in [a fork](https://github.com/Fayorg/GRDB.swift). To update GRDB, put that one commit on top of the new release and tag it like `7.12.1-sqlcipher`.

The app is an Xcode project made with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
brew install xcodegen
cd App && xcodegen generate
open FitVault.xcodeproj
```

To sign it with your own team, create `App/Config/Signing.local.xcconfig` (git ignores it):

```
CODE_SIGN_STYLE = Automatic
CODE_SIGN_IDENTITY = Apple Development
DEVELOPMENT_TEAM = YOURTEAMID
```

Without a team, only Debug builds run. A Release build refuses to load its frameworks when they aren't signed by the same team.

## Releases

Push a `vX.Y.Z` tag that matches `Vault.version`. The workflow builds, signs and notarizes the app, then publishes a GitHub release with the disk image, a zip for updates, checksums and `appcast.xml`.

If you write the release on GitHub and generate its notes there, choose the last version as the previous tag, not `beta`.

The app updates itself with [Sparkle](https://sparkle-project.org). It checks once a day, or every hour for betas. Development builds don't check.

The [download page](https://fayorg.github.io/FitVault/download/) is in `site/`. It finds the newest release on its own, so it doesn't change with each version.

## Betas

Every push to `master` that passes CI and changes the app goes out as a beta. All betas are in one GitHub prerelease with the tag `beta`, which keeps the 10 newest builds.

- **Versions**: a beta is named after the next version, like `0.5.1-beta.120`. The number is the commit count. A release gets the same number with `.1`, so it's newer than the beta of the same commit.
- **A bad beta**: revert the change on `master`, and the revert goes out as the next beta. To stop a beta right away, delete `appcast.xml` from the `beta` prerelease.
- **Migrations are final once they're on `master`**, because people on betas have already run them. Fix a mistake with a new migration.

## Secrets

The workflows need these repository secrets:

| Secret | Contents |
| --- | --- |
| `DEVELOPER_ID_CERTIFICATE_P12` | Base64 of the Developer ID Application certificate and key (.p12) |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | Password of that .p12 |
| `APPLE_TEAM_ID` | Apple Developer team ID |
| `NOTARY_API_KEY_P8` | Base64 of an App Store Connect API key (.p8) |
| `NOTARY_API_KEY_ID` | Its key ID |
| `NOTARY_API_ISSUER_ID` | Its issuer ID |
| `SPARKLE_PRIVATE_KEY` | Sparkle EdDSA private key (`generate_keys -x`) |

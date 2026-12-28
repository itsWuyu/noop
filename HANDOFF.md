# Handoff: NOOP with direct Amazfit Helio Strap support

State on 2026-12-28, written on a Windows PC for the next session on a Mac. Read `AGENTS.md` too.

## How to work with the user

- Answer in **very simple, very short German**. They are not a developer: do the steps yourself, and
  explain the few they must do by hand one at a time.
- They like work split across subagents where that is faster.
- Never handle their Zepp login, Apple ID password or strap key. They type those themselves, in the app
  or in Xcode. This repository is public: no personal data in commits, and commit with the GitHub
  noreply address.

## Goal

An iPhone app with NOOP's design that reads the user's Helio Strap directly over Bluetooth.

- The Zepp app must not be needed for daily use.
- Health data stays on the iPhone. The only regular way out is a monthly export to the user's own
  iCloud Drive. No other cloud.
- Nothing is ever deleted from the strap: history is acknowledged with "keep" (`.keepOnDevice`, `03 09`),
  never `03 01`.

## What is built

| Part | Where |
|---|---|
| Strap protocol, unmodified from OpenCircuit (licences in its `NOTICE.md`) | `Packages/ZeppProtocol` |
| Connection, history sync, live heart rate, key storage, mapping to NOOP rows | `Strand/BLE/HelioSource.swift` |
| Routing, key change, background sync | `SourceCoordinator.swift`, `AppModel.swift`, `StrandiOSApp.swift` |
| Key setup: one-time Zepp sign-in or paste | `Strand/Screens/HelioKeySheet.swift`, opened from `AddDeviceWizard` and `DevicesView` |
| Scoring exceptions for Huami data | `IntelligenceEngine.swift`, `OuraRespScale.swift`, `DeviceBrandCatalog.swift`, `SettingsView.swift` |
| 30-day folder backup, database left out of the iOS device backup | `BackupSync.swift`, `BackupSyncView.swift`, `StorePaths.swift` |
| Tests | `StrandTests/HelioMapperTests.swift`, `StrandTests/BackupSyncTests.swift`, `Packages/ZeppProtocol/Tests` |
| Demo screenshots, unsigned IPA | `Tools/ios-screenshots.sh`, `.github/workflows/ios-screenshots.yml`, `sideload-ipa.yml` |

## What is verified, and what is not

- **Passed:** both apps compile on GitHub at `dc3ee9b`, iOS for the simulator (Debug) and macOS. The
  `ZeppProtocol` sources passed their tests on macOS in the OpenCircuit repository.
- **Not run yet:** `StrandTests`. The first attempt stopped at a compile error in `HelioMapperTests.swift`,
  which is fixed since, so the new mapper tests have still never run. Also the package tests in this
  repository and the screenshot script. GitHub is short of macOS
  runners and cancels jobs before their first step; check `gh run list -R itsWuyu/noop` first.
- **IPA:** the Release build and packaging passed at `dc3ee9b`; the file is the `NOOP-sideload` artifact of
  run 52311093610 (app and widget, no watch app). It has not been installed anywhere.
- **Never tested on hardware:** anything with a real strap, the real Zepp sign-in, background sync, and
  the layout of the new screens.

## Next steps on the Mac

1. Install Xcode with the iOS 26 SDK (open it once) and XcodeGen (`brew install xcodegen`).
2. Screenshots, which the user is waiting for: `bash Tools/ios-screenshots.sh de`. The pictures land in
   `build/screenshots`; `5-strap-key.png` is the new screen. They show synthetic demo data.
3. Tests:
   - `xcodegen generate && xcodebuild -scheme Strand -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test`
   - `swift test` in `Packages/ZeppProtocol` and `Packages/WhoopStore`
4. Install on the iPhone by cable: follow "Signing it under your own Apple ID" in `docs/IOS.md`
   (own prefix in the gitignored `Config/BundleIdSecrets.xcconfig`, then pick the team in Xcode). The user
   turns on Developer Mode on the iPhone and trusts the certificate. With a free Apple ID the app
   runs for 7 days per install. If signing complains about an entitlement or the watch app, check that
   first: neither was tried with a free account.
5. First start with the strap: add the device under Amazfit / Zepp, set the key, sync, then compare a
   night with what Zepp shows.
6. Backup: turn on the monthly auto-backup and pick a folder in the user's iCloud Drive. It is off by
   default, runs when NOOP is opened, and writes an unencrypted `.noopbak` file.

## Facts about the strap key

- Zepp's servers create the 16-byte key at pairing. The in-app sign-in works only for Zepp accounts with
  email and password. For Google or Apple sign-in the key has to be read on a computer and pasted; the
  sheet links a guide. Which kind the user has is **not known yet: ask**.
- Unpairing in Zepp or resetting the strap voids the key. Do not suggest either.
- The Zepp app can keep the strap busy. Turn off Bluetooth for Zepp in the iPhone settings.
- Signing in from NOOP can sign the Zepp app out.

## Known gaps

- `i18n-coverage` fails: the new texts exist in English and German only.
- `tools-python` fails: the derived parity authority counts 4571 functions, the code now has 4572.
  `python3 Tools/parity_ledger.py --refresh-derived` was rejected on Windows ("base authority cannot be
  reproduced"). Try it on the Mac. `dc3ee9b` briefly contained an unvalidated version of the two parity
  files; the commit that adds this file restores the originals.
- Pull to refresh does not trigger a Helio sync. Opening the app does, if the last one is older than five
  minutes.
- A lost iPhone loses everything since the last monthly backup.
- The daily update check asks GitHub for new versions and is on by default (no health data). It can be
  turned off in Settings.
- Delete this file before proposing anything upstream.

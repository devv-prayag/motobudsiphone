# Moto Buds Studio for iPhone (v1.1)

Native SwiftUI companion for Moto Buds Bass. Two ways to control the buds:

1. **Direct BLE** — scans for the buds' BLE control service
   (write characteristic ending `fc9d0002`, notify `fc9d0003`) and talks
   the same protocol as the Windows app. Buds usually only advertise BLE
   in pairing mode or with the case open, so the app includes a scanner
   and a diagnostics list of every service/characteristic it finds.
2. **Windows bridge** — guaranteed route at home: run
   `MotoBudsStudio.exe --lan` on the PC (or the LAN launcher bat), enter the PC's Wi-Fi IP in the app,
   and the iPhone controls the buds through Moto Buds Studio on Windows.

Features mirror the Windows app: battery, ANC/transparency, game mode,
volume boost, in-ear detection, Hi-Res, 10-band EQ with presets,
gesture remapping, find-my-buds, ear-tip fit test.

## Build the IPA (no Mac needed)

The included GitHub Actions workflow builds an unsigned IPA on a macOS
runner; Sideloadly then signs it with your Apple ID.

1. Create a new GitHub repository (private is fine), e.g. `moto-buds-studio-ios`.
2. Upload **the contents of this folder** to the repo root — including
   the hidden `.github` folder. Easiest from your PC:
   - install Git if needed, then in this folder run:
     ```
     git init
     git add .
     git commit -m "Moto Buds Studio iOS v1"
     git branch -M main
     git remote add origin https://github.com/<your-username>/moto-buds-studio-ios.git
     git push -u origin main
     ```
3. On GitHub, open the repo's **Actions** tab. The "Build IPA" workflow
   runs automatically. Wait for the green tick (~3-5 minutes).
4. Open the finished run and download the **MotoBudsStudio-IPA** artifact.
   Unzip it to get `MotoBudsStudio.ipa`.

## Install with Sideloadly

1. Connect iPhone to the PC by cable, unlock it, tap Trust if asked.
2. Open **Sideloadly**, drag in `MotoBudsStudio.ipa`, enter your Apple ID,
   click Start.
3. On the iPhone: Settings → General → VPN & Device Management → trust
   your developer certificate.
4. Open Moto Buds Studio and allow Bluetooth + Local Network when asked.

Free Apple ID signing expires after **7 days** — re-run Sideloadly with
the same IPA to refresh; app data and settings stay.

## First run checklist

- Direct BLE: buds in case, lid open, near the phone → Scan → tap the
  moto/buds device. Screenshot the Diagnostics section either way; it
  shows whether the `fc9d0002/fc9d0003` control characteristics exist.
- If Direct BLE finds nothing, use Windows bridge mode at home.
Bridge build

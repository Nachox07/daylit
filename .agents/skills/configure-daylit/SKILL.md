---
name: configure-daylit
description: Set up or uninstall Daylit (external-monitor brightness from the sun or Home Assistant, macOS and Windows). Use when the user asks to install, configure, add a monitor to, troubleshoot, or uninstall Daylit.
license: MIT
---

# Configure Daylit

The full guide is [AGENTS.md](../../../AGENTS.md) → *Set up Daylit for a user*. In short:

1. **Install** if the app is missing. Prefer the **latest release download** (AGENTS.md → *Install*
   has the commands): `gh release download -R Nachox07/daylit -p 'Daylit-mac-*.zip'` (or
   `'Daylit-windows-*.zip'`), unzip to `~/Applications` or `%LOCALAPPDATA%\Programs\Daylit`, then
   walk the user through the one-time OS prompt: macOS System Settings → Privacy & Security →
   **Open Anyway**; Windows SmartScreen **More info → Run anyway**, plus the .NET 10 Desktop Runtime
   (`winget install Microsoft.DotNet.DesktopRuntime.10`) if missing. If the user prefers not to run
   unsigned downloads, build from source instead: Windows .NET 10 SDK + `windows\build.ps1`; macOS
   `mac/build.sh`. For DDC monitors on Apple-silicon Macs also `brew install m1ddc` (Intel Macs: not supported by m1ddc).
2. **Detect** the monitors:
   - Windows: `& "$env:LOCALAPPDATA\Programs\Daylit\Daylit.exe" --list-monitors | Out-String`
   - macOS: `~/Applications/Daylit.app/Contents/MacOS/Daylit --list-monitors`

   Show the user the monitors and confirm which ones Daylit should manage and what to call them.
   Use each monitor's `match` (the model number) in the config.
3. **Ask** only what you can't detect: source (`off` / `sun` / `homeAssistant`), location at city
   level, the Home Assistant URL, the room's blind and lights entities, an optional daylight sensor (solar panel power or an
   outdoor lux sensor, for cloudy days), and the three
   `input_number` entities per monitor. Don't guess entity IDs. If the helpers don't exist yet,
   offer `homeassistant/daylit_helpers.yaml`; don't create them in Home Assistant without the
   user's go-ahead.
4. **Write** the config: Windows `%APPDATA%\Daylit\config.json`, macOS
   `~/.config/daylit/config.json`. Keep existing keys; edit, don't overwrite blindly.
   `config.example.json` shows every key.
5. **Validate** until `ok` is true, and explain any `notes`:
   - Windows: `& "$env:LOCALAPPDATA\Programs\Daylit\Daylit.exe" --check-config | Out-String`
   - macOS: `~/Applications/Daylit.app/Contents/MacOS/Daylit --check-config`
6. **Reload**: tell the user to use Settings → General → *Reload Config*, or start the app.

Never ask for, type, read or store the Home Assistant token. Both apps prompt the user for it on
first start (Settings → Home Assistant → *Token…* to change it); on macOS the user may instead run
`security add-generic-password -s daylit-home-assistant -a homeassistant -w` (it prompts).
`--check-config` reports only whether one is stored.

## Uninstall

1. **Turn off startup while Daylit is open.** In Settings → General, turn off **Open at login**
   (macOS) or **Open at sign-in** (Windows). If the app is gone, have the user remove Daylit from
   System Settings → General → **Login Items** (or **Login Items & Extensions**) → **Open at Login**
   on macOS, if listed. On Windows, have them delete the `Daylit` value in Registry Editor under
   `HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Run`.
2. **Ask about saved data before changing or removing it.** Ask together about `config.json`,
   macOS `layouts.json`, and `corrections.json` on either platform. Keep each file unless the user
   agrees to delete it. On macOS, look for `~/.config/daylit/config.json` and
   `~/.config/daylit/config.local-backup-<time>.json`. Apply the same rule to the file named by
   `DAYLIT_CONFIG`, even inside a Daylit folder.
   Deleting `~/Library/Mobile Documents/com~apple~CloudDocs/Daylit/config.json`
   removes the settings from other Macs that sync it. The Mac layouts and corrections are in
   `~/Library/Application Support/Daylit`. On Windows, the config is `%APPDATA%\Daylit\config.json`
   and corrections are in `%LOCALAPPDATA%\Daylit\corrections.json`.
3. **Color profile.** Quitting (step 4) puts back the profiles Daylit changed, so clearing the choice first
   is optional. If the user agreed to delete their config and wants the choice gone too, they can choose
   **Don't change** in Settings → Brightness → **More** for the monitor's profile (both modes if enabled),
   then click **Save**. On Windows, Daylit does not put back a profile while the monitor is in HDR; use step 5 for
   those monitors, and for any monitor that was not connected at quit.
4. **Restore USB power, then quit from the menu.** If the macOS USB switch has ports off, have the
   user choose **Turn On** for that switch in Daylit's gear menu. Wait for them to confirm all its
   ports are on and the devices are back. Keep `~/Library/Application Support/Daylit/usb-switch.json`
   until then. Choose **Quit Daylit** in the gear menu (or **Quit** in the Windows tray menu).
   Quitting restores screens Daylit turned off and the color tables it changed for software dimming.
   On macOS it also removes its virtual screens. It also puts back the profiles Daylit changed (on Windows the color
   preset too) for each connected monitor and deletes its record only after reading the original back; the log
   says `color: … not put back at quit` for a monitor it could not do (not connected, turned off, in HDR on Windows).
5. **Reset the profile by hand if the log said it was not put back.** On macOS, have the user select the monitor
   in System Settings → **Displays** → **Color profile** and choose its original or recommended
   profile. On Windows, have them turn off HDR temporarily for that monitor if it is on. In
   **Color Management** (`colorcpl`) → **Devices**, select the monitor and its original profile.
   Click **Set as Default Profile**. To use the system default, clear **Use my settings for this device**.
   Keep `%LOCALAPPDATA%\Daylit\color-undo.json` until the user confirms the reset. It records the
   previous profile and the associations Daylit added.
6. **Have the user remove the stored Home Assistant credential.** Settings → Home Assistant →
   **Token…** can replace it and shows its item name. Use the system store to remove it, even if
   Daylit is already gone. On macOS, use **Keychain Access** → **login** and delete the generic
   password `daylit-home-assistant` (usually account `homeassistant`). On Windows, use
   **Credential Manager** → **Windows Credentials** → **Generic Credentials** and remove
   `daylit-home-assistant`, and delete `token-daylit-home-assistant.bin` in `%LOCALAPPDATA%\Daylit` (the encrypted backup; without this the token is restored). Use `homeAssistant.tokenName` if the user set a custom name. Never
   read, print, paste or otherwise handle the token.
7. **Remove the app.** For a Homebrew install, use `brew uninstall --cask daylit`. Leave out
   `--zap` unless the user wants their local config deleted. For other Mac installs, remove
   `Daylit.app` from its install location (usually `/Applications` or `~/Applications`). On Windows,
   delete `Daylit.exe` and the files that came with it. Remove the folder itself only if it contains
   only Daylit's app files. The log is `daylit.log` in `~/Library/Logs/Daylit` on macOS and
   `%LOCALAPPDATA%\Daylit` on Windows. Remove any saved data the user agreed to delete in step 2.

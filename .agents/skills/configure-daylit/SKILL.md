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
2. **Restore any custom display profile before quitting.** Set the monitor's profile to **Don't change**
   in Daylit's Settings → Brightness → **More** (both modes if enabled), then **Save**. This tells
   Daylit to restore the previous profile if its choice is still active. If the config is shared in
   iCloud, use the manual reset after quitting to keep the shared profile settings.
3. **Quit from the menu.** On macOS, if the USB switch has ports off, have the user choose
   the **Turn On** item for their USB switch in Daylit's gear menu first. Then choose **Quit Daylit**
   in the gear menu (or **Quit** in the Windows tray menu). Quitting restores screens Daylit turned
   off and the color tables it changed for software dimming. On macOS it also removes its virtual screens.
   If a Daylit-chosen profile remains, have the user select the monitor in macOS System Settings →
   **Displays** → **Color profile** and choose its original or recommended profile. On Windows, use
   **Color Management** (`colorcpl`) → **Devices**, select the monitor and its original profile,
   and click **Set as Default Profile**. To use the system default, clear **Use my settings for this device**.
4. **Have the user remove the stored Home Assistant credential.** Settings → Home Assistant →
   **Token…** can replace it and shows its item name. Use the system store to remove it, even if
   Daylit is already gone. On macOS, use **Keychain Access** → **login** and delete the generic
   password `daylit-home-assistant` (usually account `homeassistant`). On Windows, use
   **Credential Manager** → **Windows Credentials** → **Generic Credentials** and remove
   `daylit-home-assistant`. Use `homeAssistant.tokenName` if the user set a custom name. Never
   read, print, paste or otherwise handle the token.
5. **Remove the app and its local files.** On macOS, remove `Daylit.app` from where it was
   installed (usually `/Applications` or `~/Applications`), `~/Library/Application Support/Daylit`
   and `~/Library/Logs/Daylit`. On Windows, remove the install folder (usually
   `%LOCALAPPDATA%\Programs\Daylit`) and `%LOCALAPPDATA%\Daylit`, which holds state and logs.
6. **Ask before deleting any config.** On macOS, check `~/.config/daylit/config.json` and any
   `~/.config/daylit/config.local-backup.json`. The iCloud file is
   `~/Library/Mobile Documents/com~apple~CloudDocs/Daylit/config.json`. If `DAYLIT_CONFIG` was set,
   it points to the config in use. Deleting the iCloud file removes the settings for other Macs
   that sync it. On Windows, keep `%APPDATA%\Daylit` until the user agrees to remove
   `%APPDATA%\Daylit\config.json`.

# Daylit: notes for AI agents

Daylit keeps external monitors at the right brightness through the day (sun, or Home Assistant with
a blind and room lights). This file tells an agent how to **set it up for a user** and how to
**work on the code**. Human docs: [README.md](README.md).

## Rules

- **Never handle the Home Assistant token.** Don't ask for it, type it, paste it, read it from the
  credential store or put it in any file. Both apps ask for it on first start (Settings →
  Home Assistant → *Token…* to change it) and the user pastes it.
  Agents may only check that one *is stored* (`--check-config` reports `tokenStored`).
- **Don't change Home Assistant** unless the user asks. Creating the helpers is the user's call;
  offer [`homeassistant/daylit_helpers.yaml`](homeassistant/daylit_helpers.yaml).
- The config holds no secrets, but it has the user's HA address and entity names: keep it out of
  commits and public places.

## Set up Daylit for a user

The short version of these steps is also an Agent Skill:
[`.agents/skills/configure-daylit/SKILL.md`](.agents/skills/configure-daylit/SKILL.md)
(`.claude/skills/configure-daylit` points Claude Code to it). Agents without skill support can
follow this section directly.

To remove Daylit, follow the [uninstall steps in the configure-daylit skill](.agents/skills/configure-daylit/SKILL.md#uninstall).

### 1. Install

Two ways. **Prefer the download**: no toolchain, a minute of work. Offer **building from source**
when the user would rather not run an unsigned app, or wants to change the code.

**Download the latest release** (the app is not signed by Apple or Microsoft, so the OS asks once):

macOS 14+ (one app for Apple silicon and Intel):

```sh
gh release download -R Nachox07/daylit -p 'Daylit-mac-*.zip' -D /tmp/daylit --clobber
# without gh: https://github.com/Nachox07/daylit/releases/latest
ditto -x -k /tmp/daylit/Daylit-mac-*.zip ~/Applications/
open ~/Applications/Daylit.app
```

The first open is blocked because the app is not notarized. Tell the user: System Settings →
Privacy & Security → scroll to the message about Daylit → **Open Anyway**, then confirm. For DDC
monitors on Apple silicon also `brew install m1ddc` (not available for Intel Macs: there only
monitors that accept macOS's own brightness control work). Then walk them through the permissions macOS asks for
(Accessibility for the keyboard's brightness keys, only when the user presses *Allow Brightness Keys…*; Local Network for Home Assistant).

Windows 10/11:

```powershell
gh release download -R Nachox07/daylit -p 'Daylit-windows-*.zip' -D $env:TEMP\daylit --clobber
Expand-Archive "$env:TEMP\daylit\Daylit-windows-*.zip" "$env:LOCALAPPDATA\Programs\Daylit" -Force
winget install Microsoft.DotNet.DesktopRuntime.10   # if `dotnet --list-runtimes` has no WindowsDesktop 10.x
& "$env:LOCALAPPDATA\Programs\Daylit\Daylit.exe"
```

If SmartScreen shows "Windows protected your PC", tell the user to click **More info → Run anyway**.

**Build from source** (needs the toolchain; the result is the same app):

| | |
|---|---|
| Windows | .NET 10 SDK (`winget install Microsoft.DotNet.SDK.10`), then `windows\build.ps1` → `%LOCALAPPDATA%\Programs\Daylit\Daylit.exe` |
| macOS | Xcode command-line tools, then `mac/build.sh` → `~/Applications/Daylit.app`; for DDC monitors on Apple silicon also `brew install m1ddc` |

### 2. Find the monitors

**Windows:** Daylit is a GUI app, so pipe its output to wait for it:

```powershell
& "$env:LOCALAPPDATA\Programs\Daylit\Daylit.exe" --list-monitors | Out-String
```

```json
{ "monitors": [ { "name": "Dell AW3821DW", "match": "AW3821DW", "hdr": true,
                  "control": "sdr-white-level", "brightness": 82, "controllable": true } ] }
```

Use `match` in the config (any case-insensitive part of `name`, or `=` plus the whole name for an exact match; the model number is the stable
choice). `controllable: false` means DDC/CI is off in the monitor's menu or the cable/dock blocks it.

**macOS:**

```sh
~/Applications/Daylit.app/Contents/MacOS/Daylit --list-monitors
```

Same JSON, with `control` `native` (macOS's own brightness, works with HDR on) or `ddc` (through
`m1ddc`), and `uuid` instead of `display`. Built-in screens are listed with `builtIn: true` and
their brightness: the panel shows them as a manual slider only, automatic mode leaves them to macOS.
`controllable: false` with `brightness: null` on a DDC monitor can also mean it accepts changes but
never reports its level; the panel handles that once the user moves its slider.

### 3. Pick a source and write the config

Windows `%APPDATA%\Daylit\config.json`, macOS `~/.config/daylit/config.json` (or in iCloud Drive
when the user turned on *Keep settings in iCloud Drive*: `--check-config` prints the `path` in use). Every key is
optional; [`config.example.json`](config.example.json) shows a sample configuration.

| `source` | needs | use when |
|---|---|---|
| `off` | nothing | sliders and hotkeys only |
| `sun` | `location` (lat/lon) | no Home Assistant |
| `homeAssistant` | `homeAssistant.url` (+ token, pasted by the user) | the user has HA; `location` adds a fallback when HA is down |

An optional `tuning` block holds every threshold (sun elevations, light/dark switch points, timing);
see [docs/setup.md → Tuning](docs/setup.md#tuning). Leave it out unless the user asks for a change.

Per monitor: `match`, optional `label`, local levels `day` / `blindDown` / `night` (0–100), an optional `nightLights` (0–100: the level after sunset with the room lights on; only with a Home Assistant lights entity), an
optional fixed `contrast` (0–100, DDC monitors only, set at start and after a display change), optional `inputs` (`[{ "value": 17, "name": "Mac" }]`, VCP 0x60 values: a monitor gets input switching only with these) and `switchTo` (one of them; the value the `⌃⌥⌘I` / `Ctrl+Alt+I` hotkey sends the monitor to; [docs/setup.md → input switching](docs/setup.md#switching-the-monitors-input)), an optional `dimBelow` (0–90: software dimming below the monitor's lowest level, one scale per monitor; off while a display is in HDR; docs/setup.md → Dim below minimum), an optional `softwareDim` (`true`: a monitor with no brightness control is dimmed in software, 100 = full picture down to 10 % of its light, off in HDR; docs/setup.md → Software brightness), an optional `warmth` (0–100) with `warmthNightOnly` (warmer colours after sunset, following the sun, off in HDR; docs/setup.md → Evening warmth), an optional color profile and (Windows) DDC color preset, each optionally per light and dark mode (`colorProfile`, `colorProfileDark`, `colorPreset`, `colorPresetDark`, `colorByAppearance`; [docs/setup.md → Color profile and color preset](docs/setup.md#color-profile-and-color-preset)), and with
Home Assistant a `homeAssistant` block naming three `input_number` entities (a fourth, `nightLights`, is optional), an optional `sensor`
to publish and an optional `set` helper (change it in HA to set the monitor now, even when idle or Automatic is off). HA-wide entities (`autoSwitch`, `sun`, `cover`, `lights`, and `light`: a daylight sensor such as solar panel power, which needs `location`) are all optional.
`homeAssistant.push` (on unless `false`) makes Home Assistant tell Daylit when one of those entities changes ([docs/setup.md → Push updates](docs/setup.md#push-updates-from-home-assistant); Settings → Home Assistant → Updates shows its state read-only and never rewrites the key); leave it on unless the user asks, or their proxy does not pass WebSockets.

`checkUpdates` (default on) is the daily check for a newer Daylit release (one request to GitHub's public
releases list, nothing about the user; [docs/setup.md → Updates](docs/setup.md#updates)); `false` turns it
off, as does Settings → General → *Automatically check for updates*.

Ask the user for: latitude/longitude (city level is enough), the HA URL, and which blind / lights
entities belong to the room. Don't guess entity IDs.

### 4. Validate

```powershell
& "$env:LOCALAPPDATA\Programs\Daylit\Daylit.exe" --check-config | Out-String   # exit 0 = ok
```

```sh
~/Applications/Daylit.app/Contents/MacOS/Daylit --check-config   # macOS; exit 0 = ok
```

It reports `problems` (must fix), `notes` (e.g. a configured monitor that is plugged into another
computer right now, or no token stored yet) and which config entry matched which monitor. Then use
**Reload Config** in Settings → General, or start the app.

### 5. Hand over to the user

- Home Assistant: the app asks for a long-lived token (HA profile → Security) and the user pastes it.
  Windows keeps it in Credential Manager (plus a DPAPI-encrypted backup in `%LOCALAPPDATA%\Daylit`), macOS in the keychain. On macOS the user can also store it
  from Terminal: `security add-generic-password -s daylit-home-assistant -a homeassistant -w` (it prompts);
  Daylit then copies it into a keychain item only Daylit can read (the original stays), and the panel asks once (**Use**) before
  sending it to the configured address (Windows asks the same way once for a token stored before this check). A
  `homeAssistant.url` or `tokenName` changed on another Mac (iCloud), by a sync tool or by hand in the file waits for
  the user to choose **Use** in the panel before the token goes there; a URL changed in the Settings window does not.
- Hotkeys default to `Ctrl+Alt+PgUp/PgDn` on Windows and `⌃⌥⌘↑/↓` on macOS (+Shift for steps of 1);
  gear menu → *Keyboard Shortcuts…* (the *Keyboard Shortcuts* pane of Settings; it also lists the fixed shortcuts: sleep, turn off, switch input, volume, USB
  Power; the list is `ShortcutList` in `Rules.swift` / `Rules.cs`, shared by the window and the menu labels). `⌃⌥⌘D` / `Ctrl+Alt+D` switch light and dark mode (same switch as the
  gear menu item). On macOS the keyboard's brightness keys also work once the user presses *Allow Brightness Keys…* (panel or
  Shortcuts pane; Daylit never asks at launch) and grants Accessibility permission; on Windows a keyboard's own brightness keys work with no setup.
- When a newer release is out the panel says so (*Download*, *What's new*, *Not now*); gear menu →
  *Check for Updates…* (or Settings → General → *Check Now*) checks right away. Daylit never installs anything itself. Settings → General → *About*
  shows the installed version; `--version` prints it.
- macOS only: an optional `usbSwitch` block (`{ "name": "Webcam & Mic", "devices": ["0fd9:0070", "046d:085c"] }`, or `hub` and `ports`) adds a gear-menu item, `⌃⌥⌘U` and `--usb status|off|on` that switch those USB devices off and on through `uhubctl` ([docs/setup.md → USB Power](docs/setup.md#usb-power-macos)). The feature is called USB Power; the key `usbSwitch` and the flag `--usb` keep their names for compatibility. Windows ignores the key. Settings → USB Power sets it without editing JSON (tick devices, Save; it writes only `devices` and `name` in the file's own text, checks the selection with the switch's own plan, never switches a port; a selection that would turn off a network adapter such as Ethernet shows a warning and asks to confirm on Save, and `--usb off` prints the same warning to stderr); without `uhubctl` the item and `⌃⌥⌘U` are not offered. `--usb off|on` changes the user's real devices (their mic and webcam): run it only when the user asks; `--usb status` only reads.
- Both apps: an optional `audio` block with two ordered lists, `inputs` and `outputs` (`{ "audio": { "inputs": [{ "match": "=MacBook Pro Microphone" }], "outputs": [{ "match": "Headphones" }] } }`; an entry has `match` as for monitors or an exact `uid`, an optional `name` and optional `when` conditions: `usb`, `usbAll`, `usbAbsent`, `input`, `output`, `lid`, `host`) makes Daylit set the default input and output to the first eligible entry when a device or USB device comes or goes, the lid moves or the computer wakes; the built-in mic is skipped with the lid closed, and without a list Daylit never touches that default ([docs/setup.md → Audio devices](docs/setup.md#audio-devices)). Keep Bluetooth headphones in `outputs`. `--mic` is a read-only dry run (use it to see what would be chosen); it never changes a device. On both apps, Settings → Audio edits the two lists (add from the devices connected now, remove, reorder, one `usb` prerequisite per entry, live *In use* / *Ready* / *Skipped* from the same check as `--mic`); every other condition and `uid` entry stays as written on save, and an empty list is removed from the file (`AudioDraft`, `ConfigPatch.setAudio`; Windows `AudioSetup.cs` / `AudioPane.cs`, which adds by `uid` when two devices share a name). Windows also takes `audio.communications` (same two lists, for the communication device; macOS ignores it), and sets the default through the undocumented `IPolicyConfig` (`AudioDevices.cs`), so a Windows update could break it: the device is then left alone. On Windows a `match` should be the device part of the name (the rest is localized).
- macOS only: `--tv on|off|status` is TV mode for streaming to a 16:9 TV ([docs/setup.md → TV mode](docs/setup.md#tv-mode-for-streaming-macos)).
  It takes over the screens, so run it only when the user asks, never during their stream. TV mode
  waits for display trials, restores the exact display modes, and keeps each brightness value until the restore write succeeds.
- macOS only: Settings → *Layouts* saves and applies screen arrangements (main screen, positions, mirroring, each mode) by display ID, with the 15-second *Keep* / *Go Back*. Independent screens must have their saved orientation. Settings → *Screens* has *Mirror* and *Turn Off (Keep USB)* per screen ([docs/setup.md → Display layouts](docs/setup.md#display-layouts-and-turning-a-display-off-macos)). Resolution and layout trials focus *Go Back* and announce the countdown in VoiceOver. Return goes back; to keep, Tab to Keep and press Space. Mirror mirrors the screen into the main one, for Daylit only; it is not a power-off. These change the user's real screens: never drive them from a script or test, only ask the user to try them.
- Turning a monitor's picture off keeping its USB on ([docs/setup.md → Turning a monitor's picture off](docs/setup.md#turning-a-monitors-picture-off-and-keeping-its-usb-on)): gear menu *Turn Off (Keep USB)* (in the monitor's submenu when there are several) / *Turn On <monitor>*, `⌃⌥⌘O` / `Ctrl+Alt+O` (acts on the screen with the active window, or on the one config `turnOffTarget` names: a monitor's `match`; `TurnOffTarget` / `ShortcutList.keyAction` in Rules, set in Settings → Keyboard Shortcuts), and on macOS `--display list | off <screen> | on <screen>`.
  *Sleep Screens* (gear menu, `⌃⌥⌘S` / `Ctrl+Alt+S`, `--display sleep` on both apps) puts every display to sleep with the computer awake (macOS `pmset displaysleepnow`, Windows `SC_MONITORPOWER`); a mouse move wakes them. The menu item and shortcut wait `sleepScreens.delay` seconds (default 5) first, put the screens back to sleep once when they wake within 2 s from a mouse move, and wake them when a keyboard or mouse that went away during the sleep comes back (`sleepScreens.wakeOnDevices`); `--display sleep` sleeps at once, with none of that (`SleepScreens.swift` / `SleepScreens.cs`, rules in `SleepScreensRule` / `DeviceWake`). It changes the user's real screens too: run it only when the user asks. Turning off the last screen that shows a picture does this instead of refusing (`DisplayOff.action`).
  It **changes the user's real screens** (a private macOS call; the monitor goes dark and windows move to another screen): run `--display off|on` only when the user asks, never from a script or test. `--display list` only reads. Daylit turns
  everything back on when it quits and at its next launch (a crash or kill leaves it off until then; if a screen stays dark, start Daylit again, or log out). When a signal (an update or `kill`) or a logout, restart or shutdown ends Daylit (any other quit forgets), it remembers the screens it had off and (macOS only) turns them off again at the next launch once each is seen active and identified, for up to 7 days; *Quit Daylit* and any Turn On forget it (`DisplayOff.launchPlan`, `rememberedStep`). The last active screen is never turned off (it sleeps the screens instead); the main screen can be, after another screen is made the main one (it gets the role back when the screen returns).
  Monitor volume (`0x62`) shows as a slider only for monitors that report it; never send DDC to a monitor to try it out unless the user asks.
- macOS only: Settings → Virtual Screens & TV Mode makes extra virtual screens and Settings → Screens (gear menu → *Screens…*) opens any screen in a floating window;
  `--screen add <width>x<height> [--hidpi] [--refresh <Hz>] [--force]`, `--screen list`, `--screen remove <number>` do the screens
  from a script ([docs/setup.md → Extra screens](docs/setup.md#extra-screens-and-picture-in-picture-macos)). Virtual screens vanish when
  Daylit quits. Run `add` only when the user asks: it changes their display arrangement. With no monitor plugged in it refuses
  unless `--force` (macOS may keep the screen until a restart). The macOS placeholder counts as no monitor. Do not pass `--force` without telling the user why. Never open a window or start a
  capture yourself: it needs the user's Screen Recording permission.
- On macOS, right-click or control-click on the menu-bar icon shows the gear menu's items (one list in
  `GearMenu.swift` feeds both); a left click opens the panel.
- The gear menu's *Settings…* window (sidebar: Brightness, Automatic, Home Assistant, Appearance; Screens, Resolution, Layouts, Virtual Screens & TV Mode, USB Power; Audio, Keyboard Shortcuts, General) lets the user change the source, location, levels, contrast (DDC
  monitors), dim below minimum, software brightness and Home Assistant entities later without editing JSON; it keeps every other key in the file.
  In Resolution, *Sharp text* can switch when the other pixel density has a usable mode.
- "Open at sign-in" / "Open at login" and *Pause on battery* are in Settings → General (they apply at once; so does
  *Automatically check for updates*); *Light or dark mode from daylight* is in the gear menu and in Settings → Appearance. The gear menu
  also has each monitor's own actions (*Turn Off (Keep USB)*, *Switch to <input>*: flat with one monitor, a submenu per monitor with more), light/dark mode,
  *Settings…*, *Keyboard Shortcuts…* (opens that pane of Settings) and *Check for Updates…*. The panel itself only has the monitor sliders, the link (sync) button
  and *Automatic*. A level set by hand keeps its distance from the
  automatic one until sunset (one set at night: until the sun has come up, even if the computer slept through it; at most 36 hours; without a location in the config: 18 hours at night, the calendar day by day), and survives a restart (for up to 12 hours). Repeated hand changes in the
  same situation make the panel offer a new level (*Apply* / *Not now*, [docs/setup.md → Suggested
  levels](docs/setup.md#suggested-levels)); the samples stay on that machine in `corrections.json`.
- "Pause on battery" (Settings → General; laptops only, on by default; config `pauseOnBattery`): no automatic work on
  battery. "Light or dark mode from daylight" (on by default on Windows, off on macOS; on macOS the
  first switch asks for the Automation permission for System Events).
- With no external monitor plugged in, the panel shows an empty state and nothing is polled. The
  built-in screen is never automated (on macOS it gets a manual slider while the lid is open;
  `"builtIn": false` hides it).
- Log: `%LOCALAPPDATA%\Daylit\daylit.log` (Windows) or `~/Library/Logs/Daylit/daylit.log` (macOS)
  shows automatic changes (`auto:`), publishes, idle/back, theme switches, battery pause/resume, suggested levels (`suggest:`), update checks (`update:`) and Home Assistant errors.

## Work on the code

- `windows/`: WPF on .NET 10 with the Fluent theme. `Rules.cs` decisions and the sun (pure, tested),
  `App.cs` the tick, `Ui.cs` windows, `Displays.cs` monitor IO, `Sources.cs` Home Assistant,
  `Config.cs`, `Cli.cs`, `Audio*.cs` default audio devices. Build: `dotnet build windows/Daylit.csproj -c Release`; tests:
  `dotnet test windows/tests/Daylit.Tests.csproj` (runs on any OS). Both green before pushing.
- `mac/`: a Swift package. `Sources/DaylitCore` decisions (pure, tested), `Sources/Daylit` the app.
  Tests: `cd mac && swift test`; build: `mac/build.sh` (0 errors and 0 warnings before pushing). `DAYLIT_CONFIG`
  overrides the config path, `DAYLIT_DEBUG=1` logs to stdout, `DAYLIT_NO_KEYS=1` skips the
  brightness-key tap, `DAYLIT_SHOW=panel` (or `settings`) and `DAYLIT_APPEARANCE=light|dark` are for screenshots, `DAYLIT_DEMO=1` plays the scripted demo for recordings.
- UI changes: CI compares offscreen renders of the panel and indicator with the baselines in
  `mac/Tests/Snapshots` and `windows/tests/Snapshots`. An intended change needs re-recorded
  baselines from CI (CONTRIBUTING.md → *UI snapshots*), so the PR shows the image diff.
- Keep the two apps behaving the same (README → *How it works*). The HDR rule matters: with HDR on,
  Windows brightness goes through the SDR white level (undocumented `DisplayConfigSetDeviceInfo`
  type `0xFFFFFFEE`), not DDC.

### Done means

Commands and the waiver format: [CONTRIBUTING.md](CONTRIBUTING.md) → *Checks: local and CI*. The order to
work in: the skill [`.agents/skills/change-daylit/SKILL.md`](.agents/skills/change-daylit/SKILL.md).

- `scripts/check.sh` passes **and** the pull request's CI is green (CI adds the UI snapshots, the universal
  Mac build and the Windows build on Windows).
- A behaviour change lands in both apps, in README → *How it works*, in docs/setup.md when a setting
  changes, and as a case in `tests/parity/`.
- A change right on one side only carries a waiver naming the file and the reason
  (`Parity: <file> — <why>`) in a commit message. `scripts/twins.json` tells you each file's twin. It is
  a map to read, not proof: the shared cases are the proof.

### Code layout and naming

- **Pure decisions** (no AppKit, WPF, Win32, network or files) go in `mac/Sources/DaylitCore` and the
  Windows files `Rules.cs`, `Config.cs`, `Suggest.cs`, `Update.cs`, `Push.cs`, `Light.cs`, `Chart.cs`, `Audio.cs`, `AudioScheduler.cs`, `AudioEngine.cs`, `AudioSetup.cs`, `JsonTextEdit.cs`. The
  app files (`Model.swift` / `App.cs`, displays, keys, windows, Home Assistant calls) only gather inputs,
  call those decisions and do the I/O. New logic in a controller is untestable on both sides: extract it.
- Twins share names in each language's style: Swift `lowerCamelCase` functions and properties
  (`Suggest.applyClearsOffset`), C# `PascalCase` methods, properties and types (`Suggest.ApplyClearsOffset`),
  `camelCase` private fields with no underscore. Types are `UpperCamelCase` on both sides.
- Comments say why, in plain sentences, at the top of each file and above a non-obvious rule. Match the
  surrounding style (`.editorconfig`: 4 spaces in code, 2 in JSON/YAML; C# braces on the same line,
  short one-line members kept on one line). Don't reformat code you are not changing.

### Pitfalls we have hit

Each of these shipped once. Check for them in any change that touches the same kind of code.

- **Await, then write.** After any `await` (Home Assistant, a DDC call, a sleep) the config may have been
  reloaded, the machine paused on battery or Automatic turned off. Recheck the generation and pause
  before writing a level, publishing or recording state.
- **Outside input is untrusted.** Bound every number from Home Assistant or GitHub (finite, in range)
  before arithmetic or `Int(...)`; a huge value crashed the Mac app.
- **Everything external gets a deadline.** Subprocesses (`m1ddc`), socket setup (auth *and* subscribe),
  HTTP calls. A call that never returns must not block the tick or other monitors.
- **The token goes only to an address approved on this machine** (`TokenGate` on both apps, the pure rule in
  `TokenDestinationRule`). Never approve an address the user did not see; never let a synced config pick the token name;
  Settings → Test sends no token to an address that is not the approved one (on both apps).
- **Settings never rewrites what the user didn't touch.** Keep unknown keys, keep values untouched in
  the window (no rounding or truncating on save), keep comments or refuse to save.
- **A first observation is not a command.** A Home Assistant helper's current value, seen for the first
  time or after an entity change, must not move a monitor.
- **A failed write is not a success.** Don't record a level, clear an offset or mark a suggestion
  applied unless the write went through.
- **Both apps, same rule.** When the two disagree, README → *How it works* decides; fix the other side
  and add the case to `tests/parity/`.

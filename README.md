# <img src="docs/icon.png" width="44" alt="" align="top"> Daylit

**External monitor brightness that follows your day.**

[![build](https://github.com/Nachox07/daylit/actions/workflows/build.yml/badge.svg)](https://github.com/Nachox07/daylit/actions/workflows/build.yml)
&nbsp;macOS 14+ · Windows 10/11 · MIT

A menu-bar app on macOS (SwiftUI) and a tray app on Windows (WPF with the Windows 11 Fluent theme).
Sliders and keys work from the first start. Add your location and brightness follows the sun. Add
[Home Assistant](https://www.home-assistant.io/) and the window blind and room lights move it too:
bright when daylight floods in, dimmer with the blind down, low at night.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/demo-dark.gif">
    <img src="docs/demo-light.gif" width="400" alt="Daylit's macOS panel: one monitor's slider moves alone, then the link button joins both monitors and they move together keeping their offset, then the link is turned off">
  </picture>
</p>

With HDR on, many monitors ignore the usual DDC brightness command. Daylit still dims them:
[how](docs/hdr.md).

**Stream your Mac to a TV in 16:9 (macOS).** An ultrawide or 16:10 monitor looks letterboxed on a TV.
`Daylit --tv on` gives the Mac a real 1920x1080 HiDPI screen for the stream (size, refresh rate and dimming
are configurable), puts every window on it and dims your monitor; `--tv off`, quitting the stream, or 90
seconds with no viewer puts everything back.
Hook it into Sunshine as a prep command and it just happens: [setup](docs/setup.md#tv-mode-for-streaming-macos).

**Extra screens and a screen in a window (macOS).** *Screens…* in the gear menu opens Settings → Screens, and Settings → Virtual Screens & TV Mode makes virtual screens of any
size (width, height, sharp HiDPI text, refresh rate) for screen sharing, recordings or a Mac with no monitor, and
shows any screen live in a resizable window that stays on top (picture in picture). Virtual screens disappear
when Daylit quits (on a headless Mac that started with only the macOS placeholder display, a virtual
screen can stay until you log out or restart). Nothing runs while there is no virtual screen and no window open
([details](docs/setup.md#extra-screens-and-picture-in-picture-macos)).

## Three ways to use it

| | You set up | Brightness follows |
|---|---|---|
| **Manual** | nothing | you: a slider and keys per monitor |
| **Sun** | your latitude and longitude | the sun's height, computed on your computer |
| **Home Assistant** | a URL and a token | the sun, a blind and the room lights; levels tunable from your dashboards |

With Home Assistant and a location, Daylit uses the sun when Home Assistant is unreachable, keeping the last levels and blind position Home Assistant gave, so a network blip doesn't move the screens. While Home Assistant is starting up again, a level helper it has no value for yet keeps its last one too.

## At a glance

The panel, the on-screen indicator and the brightness chart, on macOS (left) and Windows (right):

<table>
<tr><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/panel-two-linked-dark.png"><img src="mac/Tests/Snapshots/panel-two-linked-light.png" width="300" alt="The Daylit panel on macOS with two linked monitors, each with a brightness slider"></picture></td><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="windows/tests/Snapshots/panel-two-linked-dark.png"><img src="windows/tests/Snapshots/panel-two-linked-light.png" width="300" alt="The Daylit tray panel on Windows with two linked monitors, each with a brightness slider"></picture></td></tr>
<tr><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/hud-dark.png"><img src="mac/Tests/Snapshots/hud-light.png" width="300" alt="The on-screen indicator on macOS: monitor name, level and a bar"></picture></td><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="windows/tests/Snapshots/osd-dark.png"><img src="windows/tests/Snapshots/osd-light.png" width="300" alt="The on-screen indicator on Windows: monitor name, level and a bar"></picture></td></tr>
<tr><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/curve-today-dark.png"><img src="mac/Tests/Snapshots/curve-today-light.png" width="360" alt="The Automatic chart on macOS: today's brightness over the day, with handles for full brightness and night"></picture></td><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="windows/tests/Snapshots/curve-today-dark.png"><img src="windows/tests/Snapshots/curve-today-light.png" width="360" alt="The Automatic chart on Windows: today's brightness over the day, with handles for full brightness and night"></picture></td></tr>
</table>

The Settings window on macOS. Windows has the Brightness, Automatic, Home Assistant, Appearance,
Keyboard Shortcuts and General panes too (pictures in [docs/setup.md](docs/setup.md)); the screen,
layout, virtual screen, USB and Audio panes are macOS only. Click a name for the details.

<table>
<tr><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/settings-brightness-dark.png"><img src="mac/Tests/Snapshots/settings-brightness-light.png" width="360" alt="Settings, Brightness pane: day, blind closed and night level for each monitor"></picture><br><a href="docs/setup.md#settings-window"><b>Brightness</b></a></td><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/settings-automatic-dark.png"><img src="mac/Tests/Snapshots/settings-automatic-light.png" width="360" alt="Settings, Automatic pane: today's chart and the steps with their numbers"></picture><br><a href="docs/setup.md#when-the-screens-brighten"><b>Automatic</b></a></td></tr>
<tr><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/settings-homeassistant-dark.png"><img src="mac/Tests/Snapshots/settings-homeassistant-light.png" width="360" alt="Settings, Home Assistant pane: address, token and room entities"></picture><br><a href="docs/setup.md#home-assistant"><b>Home Assistant</b></a></td><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/settings-appearance-dark.png"><img src="mac/Tests/Snapshots/settings-appearance-light.png" width="360" alt="Settings, Appearance pane: light and dark mode from daylight"></picture><br><a href="docs/setup.md#light-and-dark-mode"><b>Appearance</b></a></td></tr>
<tr><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/settings-screens-dark.png"><img src="mac/Tests/Snapshots/settings-screens-light.png" width="360" alt="Settings, Screens pane: Mirror and Turn Off (Keep USB) per screen"></picture><br><a href="docs/setup.md#display-layouts-and-turning-a-display-off-macos"><b>Screens</b></a></td><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/settings-resolution-dark.png"><img src="mac/Tests/Snapshots/settings-resolution-light.png" width="360" alt="Settings, Resolution pane: size, sharp text and refresh rate per monitor"></picture><br><a href="docs/setup.md#resolution-sharp-text-and-refresh-rate-macos"><b>Resolution</b></a></td></tr>
<tr><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/settings-layouts-dark.png"><img src="mac/Tests/Snapshots/settings-layouts-light.png" width="360" alt="Settings, Layouts pane: saved screen arrangements"></picture><br><a href="docs/setup.md#display-layouts-and-turning-a-display-off-macos"><b>Layouts</b></a></td><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/settings-virtual-dark.png"><img src="mac/Tests/Snapshots/settings-virtual-light.png" width="360" alt="Settings, Virtual Screens & TV Mode pane: size, refresh rate and HiDPI"></picture><br><a href="docs/setup.md#extra-screens-and-picture-in-picture-macos"><b>Virtual screens and TV mode</b></a></td></tr>
<tr><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/settings-usb-dark.png"><img src="mac/Tests/Snapshots/settings-usb-light.png" width="360" alt="Settings, USB Power pane: devices to select behind each hub"></picture><br><a href="docs/setup.md#usb-power-macos"><b>USB Power</b></a></td><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/settings-audio-dark.png"><img src="mac/Tests/Snapshots/settings-audio-light.png" width="360" alt="Settings, Audio pane: ordered lists of microphones and speakers with what each is now"></picture><br><a href="docs/setup.md#audio-devices"><b>Audio</b></a></td></tr>
<tr><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/settings-shortcuts-dark.png"><img src="mac/Tests/Snapshots/settings-shortcuts-light.png" width="360" alt="Settings, Keyboard Shortcuts pane: every shortcut"></picture><br><a href="docs/setup.md#keys-and-shortcuts"><b>Keyboard shortcuts</b></a></td><td align="center" valign="top"><picture><source media="(prefers-color-scheme: dark)" srcset="mac/Tests/Snapshots/settings-general-dark.png"><img src="mac/Tests/Snapshots/settings-general-light.png" width="360" alt="Settings, General pane: battery, login, iCloud and update checks"></picture><br><a href="docs/setup.md#updates"><b>General</b></a></td></tr>
</table>

## Install

**With Homebrew** (macOS): `brew install --cask nachox07/tap/daylit` (also installs `m1ddc` on Apple
silicon). The first open still needs **Open Anyway** in System Settings → Privacy & Security.

**Or download** the latest build from [Releases](https://github.com/Nachox07/daylit/releases/latest).

- **macOS** (`Daylit-mac-<version>.zip`, Apple silicon and Intel): unzip and move `Daylit.app` to
  Applications. The app is not notarized by Apple, so the first open is blocked: open System
  Settings → Privacy & Security, scroll to the message about Daylit and click **Open Anyway**. For
  DDC monitors on Apple silicon also run `brew install m1ddc`; m1ddc does not support Intel Macs,
  where only monitors that accept macOS's own brightness control work. To update, quit Daylit (gear
  menu → Quit) before replacing the app: a copy left running loses its connection to Home Assistant.
- **Windows** (`Daylit-windows-<version>.zip`): unzip anywhere, for example
  `%LOCALAPPDATA%\Programs\Daylit`, and run `Daylit.exe`. SmartScreen may warn about an unknown
  publisher: **More info → Run anyway**. It needs the
  [.NET 10 Desktop Runtime](https://dotnet.microsoft.com/download/dotnet/10.0)
  (`winget install Microsoft.DotNet.DesktopRuntime.10`).
- To check a download against the release's `SHA256SUMS`: [Checking a download](docs/setup.md#checking-a-download).

**New versions.** Once a day Daylit asks GitHub's public releases list whether a newer version is out; the
request carries nothing about you, only `Daylit/<version>` as its User-Agent. When there is one, the panel
shows it with what changed, **Download** (the release page; with Homebrew, `brew upgrade --cask daylit`)
and **Not now**. Turn it off in Settings → General → *Automatically check for updates*, or with
`"checkUpdates": false` in the config; gear menu → **Check for updates…** still works ([details](docs/setup.md#updates)). Settings → General → *About* shows the version you have.

**Or build it yourself**, if you prefer not to run unsigned downloads:

```sh
mac/build.sh            # macOS 14+, Xcode command-line tools → ~/Applications/Daylit.app
```

```powershell
windows\build.ps1       # Windows 10/11, .NET 10 SDK → %LOCALAPPDATA%\Programs\Daylit\Daylit.exe
```

Then open the gear menu → **Settings…** for your location or Home Assistant ([details](docs/setup.md)). Using an AI coding
agent? Point it at [AGENTS.md](AGENTS.md); the same steps are an [Agent Skill](https://agentskills.io)
in [`.agents/skills/configure-daylit`](.agents/skills/configure-daylit/SKILL.md).

To remove Daylit, follow the [uninstall steps](docs/setup.md#uninstall).

## How it works

```mermaid
flowchart LR
    subgraph IN[What the light is like]
        SUN[Sun height<br/>from your location]
        HA[Home Assistant, optional<br/>sun · blind · room lights<br/>your day / blind / night levels]
    end
    IN --> R[Same rules on both apps<br/>every 30 s, 2 min on battery]
    YOU[Slider or keys] --> R
    R --> T[Target per monitor]
    T --> D{How to set it}
    D -- "HDR on" --> N[macOS: system brightness API<br/>Windows: SDR content brightness]
    D -- "HDR off" --> DDC[DDC/CI over the cable]
    T -. "optional" .-> P[Sensor back to Home Assistant]
```

Every 30 seconds, every 2 minutes on battery (and at once after wake, a display change or opening the panel; with
[push updates](docs/setup.md#push-updates-from-home-assistant), within about 2 seconds of a change in Home Assistant) each app works out
a target per monitor from three levels you choose: *day*, *blind closed* and *night*, in this order. Settings → Home Assistant → Updates shows whether push updates are connected (read-only); turning them off (`homeAssistant.push: false`, for a proxy that blocks WebSockets) is a config-file option that Settings leaves as you wrote it:

1. **The blind** picks the daytime level, between *blind closed* and *day*.
2. **The sun** blends it with *night*: night below −3° elevation, full daytime from 12°.
3. **Clouds**, optional: a daylight sensor in Home Assistant (solar panel power, or an outdoor light
   sensor) holds the sun's share down on an overcast day ([details](docs/setup.md#clouds-a-daylight-sensor)).
4. **Room lights** on around dusk keep it a little above *night*, so a lit room is not too dark. A monitor
   can have its own level for that instead, *lights on* (optional): then *night* is the dark-room level
   that clouds blend toward, and the lights slide it to *lights on* as the sun goes down
   ([details](docs/setup.md#lights-on-level)).
5. **Your hand.** A level you set keeps its distance from the target, so Daylit does not fight you:
   turn the screen 20 points down on a grey morning and it stays 20 below while the blind opens and the
   sun climbs. The distance fades out at sunset, so the next day starts clean (one you set at night ends once the sun has come up, even if the computer slept through it, and lasts through a polar night; none lasts more than 36 hours; without a location in the config, a night one ends after 18 hours); *Manual ✕* on the
   monitor's row goes back to automatic at once. When you keep correcting a monitor the same way
   on several days, the panel offers to change its level, with *Apply* and *Not now*; nothing changes
   without the click ([details](docs/setup.md#suggested-levels)).

**The token goes only to an address this computer approved.** Both apps remember the Home Assistant address and token name
they last used with the token (on Windows in local app data, on macOS in the app's preferences). If either changes in
`config.json` without going through the Settings window (a hand edit, a sync tool, iCloud on macOS), nothing is sent and
the panel asks *Send the token there?* with **Use** and **Not now**; the question names both the new address and the
new token name when both changed. The Settings window's *Test connection* sends the token only to the approved address:
an address typed there is tried without it until you save it
([details](docs/setup.md#security-notes)).

**When Home Assistant is away or restarting.** The sun takes over after 60 seconds without an answer (with a `location`),
checked at that moment whatever the polling interval is, or as soon as the computer wakes if it slept past it. When
Home Assistant answers again, a level helper without a value keeps the last one it gave, unavailable room lights keep
their last state for 5 minutes and then count as off, and the sensors Daylit publishes are sent again
([details](docs/setup.md#when-home-assistant-is-away-or-restarting)).

Settings → *Automatic* draws all of this for today, with handles to choose when full brightness starts
and when night starts, and shows each step with the numbers right now
([the chart](docs/setup.md#when-the-screens-brighten)). The sun's position is computed locally; the tests check it against NOAA reference values to within 0.05°.

- **Two computers, one set of monitors.** When a Mac and a PC share monitors through input
  switching, only the one in use changes brightness. The idle one catches up when you come back.
- **Battery.** A laptop on battery pauses all automatic work (Settings → General → *Pause on battery*).
- **Sync monitors.** With two or more monitors, the link button at the top of the panel makes them all move together: each keeps
  how much brighter or darker it was when you switched it on ([details](docs/setup.md#sync-monitors)).
- **A short panel.** It holds what you touch every day: a slider per monitor and *Automatic*.
  The gear menu (on macOS, right-click or control-click the menu-bar icon for the same menu) holds each monitor's own actions (turn its picture off, switch its input), light/dark mode and its daylight switch, **Settings…**, **Keyboard Shortcuts…** (it opens the Keyboard Shortcuts pane of Settings, which lists every shortcut; the shortcut also shows beside each menu item it acts on) and update checks. What is set once is in **Settings…**: source, location, levels per monitor, Home Assistant, pause on battery, open at login, iCloud, the keyboard shortcuts and the config file. Levels you set by hand survive a restart. Opening the panel leaves Daylit's other windows, such as Settings, where they are.
- **The built-in screen is left to the system**, whose light sensor does a better job than any
  schedule. On a Mac with the lid open, the panel still shows its slider for quick manual changes
  (on Windows, the quick-settings slider covers it).
- **Light and dark mode** can follow the same daylight and lights ([details](docs/setup.md#light-and-dark-mode)).
- **Contrast**, optional: a fixed value per monitor (Settings → Brightness → More, or `"contrast": 60` in the config), set over DDC/CI
  at start and after a display change, wake or config reload. It is never automated
  ([details](docs/setup.md#contrast)).
- **Color profile and color preset**, optional, per monitor (Settings → Brightness → More, or `colorProfile` / `colorPreset` in the config):
  pick the ICC profile (ColorSync on macOS, Windows Color System on Windows) and, on Windows, the monitor's own
  DDC color preset, from the ones it lists. Each can follow light and dark mode. Daylit never overrides a change
  you make by hand until the next switch. Quit puts back the profile (and preset) Daylit changed, once it has read the
  original back ([details](docs/setup.md#color-profile-and-color-preset)).
- **Input switching**, optional per monitor (`inputs` and `switchTo` in its config entry): when two computers share a
  monitor, the gear menu gets *Switch to HDMI 1*-style items (under the monitor's name with several monitors) and a hotkey sends the monitor to the input you set, over
  DDC/CI. Only inputs you list are offered; Windows also requires the monitor to report them in its capabilities, and
  macOS (`m1ddc` cannot read that list) trusts your list ([details](docs/setup.md#switching-the-monitors-input)).
- **Monitor volume**: a speaker slider in the monitor's card and `⌃⌥⌘→/←` (Windows `Ctrl+Alt+Right/Left`) keys, over DDC/CI, only
  for monitors that report a volume ([details](docs/setup.md#monitor-volume)).
- **Failures say so**: when a monitor does not take an input switch, a volume change or a turn off/on, the on-screen
  indicator shows one plain sentence with the next step (usually: check DDC/CI in the monitor's menu), for a few seconds.
- **Turn a monitor's picture off and keep its USB on**: the monitor's power button also kills its USB hub (webcam, Ethernet).
  *Turn Off (Keep USB)* in the gear menu (under the monitor's name when there are several), `⌃⌥⌘O` / `Ctrl+Alt+O` (on the screen with the active window, or on a monitor you choose in Settings → Keyboard Shortcuts) and on macOS `Daylit --display off <screen>` take the screen out
  of the desktop instead, so it goes to standby with USB on. Macs use a private call, Windows detaches the display; the last
  active screen is never turned off (a closed laptop lid leaves the Mac asleep and offline with no screen), so asking for it
  puts the screens to sleep instead, which keeps the computer awake, the same as *Sleep Screens* in the gear menu,
  `⌃⌥⌘S` / `Ctrl+Alt+S` and `Daylit --display sleep` (a mouse move or key wakes them). The menu and the shortcut wait 5 seconds
  first (`sleepScreens.delay`, 0 to 60, Settings → General) so you can switch off a Bluetooth keyboard or mouse; choosing it
  again cancels. A wake within 2 seconds from a mouse move or touch puts them back to sleep once, and a keyboard or mouse that
  disconnected within a minute of their going to sleep wakes them when it connects again (`sleepScreens.wakeOnDevices`); the main screen can be (another screen becomes the main one first and gets it back
  when the screen returns), and everything comes back when Daylit quits (a screen it had off when a signal or a logout or restart ended it rather than your own quit, is turned off again at the next launch on macOS, for up to 7 days; Windows brings it back)
  ([details](docs/setup.md#turning-a-monitors-picture-off-and-keeping-its-usb-on)).
- **Dim below the monitor's lowest level**, optional: a per-monitor `dimBelow` (Settings → Brightness → More, or `"dimBelow": 60` in the
  config) extends the one scale downwards. The slider and the automatic levels then run from a darkened picture
  (the display's gamma, with the monitor's own brightness held at 0) up through the monitor's own range, and
  nothing changes without the key. It is off while a display is in HDR ([details](docs/setup.md#dim-below-minimum)).
- **Software brightness for a monitor with no brightness control**, optional: `"softwareDim": true` on a monitor
  (Settings → Brightness shows the box only for such a monitor) lets the slider, the keys and automatic mode dim the
  picture itself: 100 is the full picture, 0 keeps 10 % of its light. It never turns the picture black, is off
  while the display is in HDR, and does nothing without the key ([details](docs/setup.md#software-brightness)).
- **Warmer colours in the evening**, optional: a per-monitor `warmth` (0–100, Settings → Brightness → More → *Evening warmth*, or
  `"warmth": 60` in the config, with `"warmthNightOnly": true` to wait until the sun has set) takes blue, and a little green, out
  of the picture as the sun goes down, and puts it back through dawn. It follows the sun's elevation only (not the blind or the
  room lights), glides slowly, adds to the monitor's dimming in the same colour table (so it also works with *Dim below
  minimum* and *Software brightness*), and is off while a display is in HDR, with the key missing, or in daylight. Use it or the
  system's own night mode (macOS Night Shift, Windows Night light) for a monitor, not both ([details](docs/setup.md#evening-warmth)).
- **USB Power (macOS)**, optional (`usbSwitch` in the config, `--usb` on the command line: the names stay for compatibility): one gear-menu item (`Turn Off <name>` / `Turn On <name>`), `⌃⌥⌘U` and
  `Daylit --usb status|off|on` switch the USB power of chosen devices (say a mic and a webcam on a monitor's hub) off and on
  together through `uhubctl`, refusing a port that also carries a device you did not select and warning (before Save, and on `--usb off`) when a
  network adapter such as Ethernet would go off with them. Daylit
  leaves the ports as they are when it quits. Settings → USB Power lists the devices behind each hub to select instead of editing the file; the item and
  shortcut are not offered without `uhubctl` ([details](docs/setup.md#usb-power-macos)). Windows ignores the key.
- **Audio devices**, optional (`audio` in the config: ordered `inputs` and `outputs` lists; `--mic` for a dry run): Daylit makes the first
  eligible entry of each list the default microphone or speaker when a device or a USB device comes or goes, the lid moves or the computer
  wakes. An entry can need conditions (a USB device, the lid, the computer's name), so a virtual input follows its hardware, and the
  built-in mic is skipped with the lid closed. Keep Bluetooth headphones in `outputs`, not `inputs`. A list that is missing means Daylit never
  touches that default. Windows also takes optional lists for the *communication* device; it sets defaults through an unofficial interface
  that a Windows update could break (the device is then left alone), and its Settings window has no Audio pane yet
  ([details](docs/setup.md#audio-devices)).
- **TV mode (macOS)** for streaming the Mac to a 16:9 TV: `Daylit --tv on` adds a 16:9 virtual screen,
  dims the monitors, then makes the TV screen main and mirrors the physical screens onto it. Extra virtual screens stay unmirrored.
  Automatic brightness pauses. When TV mode ends, Daylit restores the previous layout, display modes and brightness.
  It retries the layout on screen changes and brightness writes when monitors reconnect or wake
  ([details](docs/setup.md#tv-mode-for-streaming-macos)).
- **Extra virtual screens and picture in picture (macOS)**: Settings → Screens (gear menu → *Screens…*) and Settings → Virtual Screens & TV Mode, or `Daylit --screen add 1920x1080 [--hidpi]`,
  `--screen list`, `--screen remove <number>`. They use the same virtual screen code as TV mode and normally vanish when
  Daylit quits, and they cost nothing while none exists. Adding one with only the macOS placeholder online requires confirmation. On a headless Mac that only had the macOS placeholder display,
  you may need to log out or restart to remove a lingering virtual screen. A screen can be shown in a floating,
  resizable window (ScreenCaptureKit); macOS
  asks for the Screen Recording permission only when the first window is opened. The capture leaves out all of
  Daylit's windows and stops when the preview is closed
  ([details](docs/setup.md#extra-screens-and-picture-in-picture-macos)).
- **Resolution, sharp text and refresh rate (macOS)** per monitor in Settings → Resolution. *Sharp text* can switch when macOS offers a usable mode at the other pixel density. A change goes back by itself after 15 seconds unless you choose *Keep*. VoiceOver announces the trial and warns when five seconds remain. Return goes back; to keep, Tab to Keep and press Space. ([details](docs/setup.md#resolution-sharp-text-and-refresh-rate-macos))
- **Display layouts and turning a screen off (macOS)** in Settings → Screens and Settings → Layouts: save which screen is main, where each sits, what mirrors what and each screen's resolution, and apply it later with the same 15-second *Keep* / *Go Back*. Independent screens must have the same orientation as when saved. A layout that cannot be applied in full changes nothing. *Mirror* mirrors a screen into the main one, for Daylit only; *Turn Off (Keep USB)* turns its picture off with the USB hub kept on ([details](docs/setup.md#display-layouts-and-turning-a-display-off-macos)).

## Settings on more than one Mac

Settings → General → **Keep settings in iCloud Drive** moves `config.json` to iCloud Drive
(`~/Library/Mobile Documents/com~apple~CloudDocs/Daylit/config.json`), so every Mac signed in to
your iCloud uses the same file. A change saved on one Mac shows up on the others within seconds of
iCloud bringing it over. macOS only: Windows keeps its own file.

- **The first Mac** copies its settings there. **The next one** uses what is already there and keeps
  its own file as `~/.config/daylit/config.local-backup-<time>.json`, so nothing is lost.
- **Turning it off** copies the iCloud file back to `~/.config/daylit/config.json`, but only when it
  is a valid config; otherwise it refuses and keeps your local file. A different local file is kept as
  `config.before-icloud-off-<time>.json` (never overwritten). The iCloud copy stays for your other Macs.
- **Open Config File** never writes a starter over a file that iCloud is still downloading.
- **A changed Home Assistant address** (or token name) from another Mac is not used until you
  choose **Use** in the panel: until then this Mac's token goes nowhere and the sun stands in
  ([docs/setup.md → Security notes](docs/setup.md#security-notes)); Windows asks the same way.
- **What stays on each Mac:** the Home Assistant token (in that Mac's keychain), levels set by hand,
  *Automatic*, linked monitors, and the switches in Settings → General (pause on battery, open at login) and the daylight switch for light/dark mode.
- **Monitors match by name** (`match` is part of the display name), not by an id, so the same
  model is found on every Mac. The longest `match` that fits wins. Start a `match` with `=` for an exact
  one (`"=LG HDR"` fits only a monitor named exactly `LG HDR`, not `LG HDR 4K`); it beats any partial match.
  `--check-config` notes a `match` that fits several connected monitors. Everything else in the file is shared, `builtIn` and `ddcTool` too.
- If the file is broken or still downloading, Daylit keeps the last settings that loaded and shows
  the problem. `DAYLIT_CONFIG`, when set, wins and turns the switch off.

## Contributing

Build, test and screenshot steps for both apps are in [CONTRIBUTING.md](CONTRIBUTING.md). Both apps
share their rules and have unit tests that run in CI for affected platforms on pull requests and for both
platforms on pushes to `main`.

Daylit is built with [Claude Code](https://www.anthropic.com/claude-code) as a coding assistant,
which is why Claude shows up as a co-author on commits. Every change is tested on real monitors, on
a Mac and a Windows PC, before a release.

## License

[MIT](LICENSE). Home Assistant is a trademark of the Open Home Foundation; Daylit is not affiliated
with it. The Home Assistant icon in the settings window comes from
[Material Design Icons](https://pictogrammers.com/library/mdi/) (Apache-2.0).

# Setting up Daylit

Daylit runs with no setup: it finds your external monitors and gives you a slider and keys for each.
This page covers everything else: automatic mode, Home Assistant, permissions and troubleshooting.

## Uninstall

1. In Daylit's Settings → General, turn off **Open at login** (macOS) or **Open at sign-in** (Windows).
   If Daylit is gone, remove it from System Settings → General → **Login Items** (or **Login Items & Extensions**)
   → **Open at Login** on macOS, if listed. On Windows, delete the `Daylit` value in Registry Editor under
   `HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Run`.
2. Quit puts back the color profiles Daylit changed (step 3). You do not need to clear the profile choice first.
   If you want the choice gone too, set the profile to **Don't change** in Settings → Brightness → **More**
   (both modes if enabled) and click **Save**: that puts the profile back at once and clears your saved choices.
   Daylit does not put back a profile while a monitor is in HDR on Windows or is not connected; use step 4 for those.
3. If Daylit's USB Power has ports off on macOS, choose **Turn On** for that switch in the gear menu.
   Wait until you confirm all its ports are on and the devices are back. Keep
   `~/Library/Application Support/Daylit/usb-switch.json` until then. Choose **Quit Daylit** from
   the gear menu (or **Quit** from the Windows tray menu).
   Quitting restores screens Daylit turned off and the color tables it changed for software dimming.
   On macOS it also removes Daylit's virtual screens.
   Quitting also puts back the profiles Daylit changed (and on Windows the monitor's color preset) for each connected
   monitor; screens Daylit turned off come back first so they are included. A monitor's record is deleted only when the
   original was read back, or when a successful read showed you had changed it yourself (then Daylit leaves your choice
   and forgets). A monitor that was not connected, was in HDR on Windows, or did not answer keeps its record, and the log
   says so (`color: not put back at quit, kept for the next launch`; on Windows it names the monitor). A quit caused by
   the system (an update restart) puts nothing back.
4. If you need to restore a profile by hand (the log said it was not put back, or Daylit was killed and is gone), do it after quitting. On macOS, select the
   monitor in System Settings → **Displays** → **Color profile** and choose its original or
   recommended profile. On Windows, turn off HDR temporarily for that monitor if it is on. Open
   **Color Management** (`colorcpl`), select the monitor under **Devices**, and choose **Set as Default
   Profile** for the original profile. To use the system default, clear **Use my settings for this device**.
   Keep `%LOCALAPPDATA%\Daylit\color-undo.json` until you confirm the reset. It records the previous
   profile and the associations Daylit added.
   [Apple's display profile guide](https://support.apple.com/en-au/guide/mac-help/mchlf3ddc60d/mac) ·
   [Windows Color Management steps](https://learn.microsoft.com/en-us/answers/questions/3177255/windows-icc-profile-unable-to-persist-when-connect)
5. If you used Home Assistant, remove the stored credential after quitting. Settings → Home Assistant →
   **Token…** shows its name and can replace it. To delete it, use **Keychain Access** → **login** on macOS.
   Delete the generic password `daylit-home-assistant` (usually account `homeassistant`). On Windows, open
   **Credential Manager** → **Windows Credentials** → **Generic Credentials** and remove `daylit-home-assistant`.
   Also delete `token-daylit-home-assistant.bin` in `%LOCALAPPDATA%\Daylit` (the encrypted backup copy Daylit keeps on Windows); otherwise the token comes back.
   If you set `homeAssistant.tokenName`, use that name. You can delete the item with its password hidden.
   [Microsoft's Credential Manager guide](https://support.microsoft.com/en-us/windows/security/credential-manager-in-windows)
6. Keep your config, saved layouts and brightness corrections unless you want to erase them.
   On macOS, the local config is `~/.config/daylit/config.json`. Keep any
   `~/.config/daylit/config.local-backup-<time>.json` too. If you set `DAYLIT_CONFIG`, keep the file it
   points to even if it is inside a Daylit folder. If you use iCloud, deleting
   `~/Library/Mobile Documents/com~apple~CloudDocs/Daylit/config.json` removes the settings for
   other Macs that sync it. Keep `layouts.json` and `corrections.json` in
   `~/Library/Application Support/Daylit`. On Windows, keep `%APPDATA%\Daylit\config.json` and
   `%LOCALAPPDATA%\Daylit\corrections.json`.
7. On macOS, run `brew uninstall --cask daylit` if you installed Daylit with Homebrew. Leave out
   `--zap` unless you want to delete your local config. For other Mac installs, remove `Daylit.app`
   from its install location (usually `/Applications` or `~/Applications`). On Windows, delete
   `Daylit.exe` and the files that came with it. Remove the folder itself only if it contains only
   Daylit's app files. You can also remove `daylit.log` from `~/Library/Logs/Daylit` on macOS or
   `%LOCALAPPDATA%\Daylit` on Windows.

## Settings window

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/settings-brightness-dark.png"><img src="../mac/Tests/Snapshots/settings-brightness-light.png" width="440" alt="Settings, Brightness pane: levels, contrast and color per monitor on macOS"></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="../windows/tests/Snapshots/settings-brightness-dark.png"><img src="../windows/tests/Snapshots/settings-brightness-light.png" width="440" alt="Settings, Brightness pane: levels, contrast and color per monitor on Windows"></picture>
</p>

Gear menu → **Settings…** (also in the menu you get by right-clicking the menu-bar icon on macOS, or the tray icon on Windows) opens a window that sets the common things without
editing a file: what brightness follows (nothing, the sun or Home Assistant), your location (typed,
or **Locate me** asks the system once), the day / blind closed / night levels and name of each
connected monitor, and Home Assistant's URL, token and room entities, with a connection test.
Moving its sliders does not change the screen; a line under each monitor shows its level right now.

It saves into the config file below and keeps everything else in it (other monitors, per-monitor Home
Assistant helpers, keys it does not show). Comments in the file are not kept.

Your edits are a draft until you press **Save**. Switching between pages keeps them, and so do a monitor
being plugged in or out and the USB Power selection on macOS (USB Power saves with the same **Save**). Closing
the window (**Close** or **Cancel**, the red button, ⌘W, Alt+F4) with unsaved edits asks **Save**, **Discard** or
**Keep Editing**.

Save writes only the values you changed (each change is a set or a remove of one key), onto the file as it is then, in
one write. A value you did not touch is never written back, so a change made to the file meanwhile stays, and so do
keys the window does not show. If the file changed a value you changed too, removed the entry a monitor's levels live
in, or added a more specific one that now takes the monitor over, or changed the USB Power selection while you had
edited it, a banner lists every such value with **Use the File's** and **Save Mine**. Your values are written to the
entry they were made for, never to another. The answer covers exactly the values shown; if the file changes again
before the write, you are asked again. **Reload Config** with edits typed asks before it drops them, and so does the
iCloud Drive switch (your edits stay, and Save checks them against the file in its new place).
On macOS nothing is written until the USB Power page has checked its selection; then one write carries both.

When config.json does not load cleanly (it is not valid JSON, or a value fails a check), a banner at the top says
"config.json has a problem: …" with **Open File** and **Reload**, the pages show defaults, and Save is off until
the file loads. Settings never writes those defaults over the file, and refuses to write over a file that exists
but is empty. Numbers you did not touch (a level of 62.75, a latitude of 40.416775) stay as the file has them.

On macOS a USB Power selection that cannot be saved (the hub is gone) can be dropped with **Discard USB Changes**, so it does not hold up the other pages.

Two monitors of the same model that share one config entry show as one card ("Dell U2723QE ×2"). What you set
there applies to both, because the file has one entry for them.

## When the screens brighten

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/settings-automatic-dark.png"><img src="../mac/Tests/Snapshots/settings-automatic-light.png" width="440" alt="Settings, Automatic pane: today's brightness chart with the numbers right now on macOS"></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="../windows/tests/Snapshots/settings-automatic-dark.png"><img src="../windows/tests/Snapshots/settings-automatic-light.png" width="440" alt="Settings, Automatic pane: today's brightness chart with the numbers right now on Windows"></picture>
</p>

Settings → *Automatic* draws today for the monitor you pick: the time of day across, its brightness
up. The solid line is the blind open, the dashed one the blind closed (no blind, no dashed line), and
the dotted floor is the night level. The dot is where the monitor is right now; with *Automatic* off
or the computer idle it is the target, marked so, since nothing is being set. A linked monitor
that follows another ends on the group's level.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="chart-dark.gif">
    <img src="chart-light.gif" width="620" alt="The brightness chart: the day goes by and the dot follows the line, the blind closes and the dot drops toward the dashed line, clouds lower it, a hand-set +6 lifts it, the full-brightness handle is dragged and the full day gets shorter, then the date moves to midwinter and the day shrinks">
  </picture>
</p>

**The handles.** The orange one sets how high the sun must be for full brightness, the purple one how
low for the night level; in between, the level blends. Drag either end sideways: each handle is one
sun height, so its morning and evening times move together (they are not a mirror around noon: they
centre on the sun's highest point). While you drag, the label shows the height it saves
("sun 12° up"). Because it is saved as a height, the times shift through the year by themselves.
*Exact values* below the chart takes the degrees directly.

**How Daylit decides, right now.** The box under the chart shows each step with today's numbers, in
the order the rules apply:

1. **The blind** picks the daytime level, between *blind closed* and *day* (40% open: 40% of the way).
2. **The sun** blends that with *night*: 100% above the orange handle, 0% below the purple one.
3. **Clouds**, with a [daylight sensor](#clouds-a-daylight-sensor), can hold the sun's share down.
4. **Room lights** only count around dusk: on, they keep the screen at least 5 above *night*. A monitor with a *Lights on* level uses that instead ([below](#lights-on-level)).
5. **Your hand**: a level you set keeps its distance from the result until dusk.

The levels themselves are per monitor (Settings → *Brightness*, or Home Assistant's helpers).

### Lights on level

By default the room lights do two things for every monitor: after sunset they keep it 5 above *night*
(`tuning.brightness.lightsBoost`), and *night* is also where weak daylight (clouds, a low sun) blends to.
When your lit evening is far above the level you want on a dim morning, give that monitor a **Lights on**
level (Settings → Brightness, shown when a lights entity is set; or `"nightLights"` in the config, or a
Home Assistant helper). Then:

- **Lights off:** the blend goes toward *night*, with no boost.
- **Lights on:** the blend goes toward a point that slides from *night* (sun high) to *Lights on* (sun
  down), so the lights start to count before sunset, as the sun goes down, not only below the old boost cutoff. In daylight the lamps change nothing; after sunset the monitor sits at *Lights on*; there is no
  jump at dusk.

Example, day 95, blind closed 62, night 60, lights on 80: a cloudy morning (daylight counted at half) with
the blind 40% open gives 68, 58% open 71, the blind open with daylight at 55% gives 79, and a dark evening
with the lights on gives 80. Without *Lights on* nothing changes. With Home Assistant down, a monitor with
*Lights on* keeps the last lights state Home Assistant gave (others count the lights as off, as before); see
[When Home Assistant is away or restarting](#when-home-assistant-is-away-or-restarting).
[Suggestions](#suggested-levels) learn *Lights on* from your changes with the lights on, and changing
*Lights on* makes that monitor's older suggestion samples stale, so its evidence starts afresh.

### Suggested levels

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/panel-one-suggestion-dark.png"><img src="../mac/Tests/Snapshots/panel-one-suggestion-light.png" width="300" alt="The macOS panel offering a new level with Apply and Not now"></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="../windows/tests/Snapshots/panel-one-suggestion-dark.png"><img src="../windows/tests/Snapshots/panel-one-suggestion-light.png" width="300" alt="The Windows panel offering a new level with Apply and Not now"></picture>
</p>

When you keep correcting a monitor the same way, the panel offers new levels:

> You lower *Monitor* by about 12 with the blind partly or fully down. Set blind down 78 → 62?

- A change counts once it has held 5 minutes. Not counted: the Home Assistant `set` helper, a linked
  monitor following another, an idle or paused computer, the sun standing in while Home Assistant is
  down, the room-lights boost, a write to the monitor that failed, and levels at 0 or 100.
- A level is offered only with changes on at least 3 days in the situation where it counts most, when it
  moves by at least 5, and when the new level would have been at least 3 points closer to what you chose,
  on average. The situations: *blind down*, daylight with the blind mostly closed; *day*, mostly open (each
  needs 55% or more of the weight); *night*, when the room is dim: the evening, or a cloudy morning with
  daylight counted at about half or less; *Lights on* (monitors that have it), the lights on as the sun goes
  down and after dark. Night and *Lights on* need the largest share and at least 45%: with the lights on at
  dusk the two split what daylight leaves, so neither would reach 55%.
- On a monitor without *Lights on* whose room lights come from Home Assistant, a lower *night* comes with
  a new *Lights on* level at today's night + the lights boost, in the same Apply: *Set night 60 → 54,
  lights on 65 (new)?* Without it the lower night would also lower your lit evenings, which sit 5 above
  night; with it a lit evening stays where it is. The pair is scored with the *Lights on* rule and must
  also come 3 points closer to your changes, else the lower night is offered alone, as before; a higher
  night is always offered alone.
- **Apply** sets the level where it lives: its `input_number` in Home Assistant (rounded to the helper's
  step), otherwise `config.json` (`nightLights` for *Lights on*, like the others). A `config.json` with comments is not edited; set the level in
  Settings instead. Your hand-set distance is cleared at the same time, so it is not added twice; when the
  main level could not be set, the distance stays and the panel shows what failed.
  **Not now** hides that monitor's suggestions for 7 days.
- The changes stay on this computer for 14 days (macOS `~/Library/Application Support/Daylit/corrections.json`,
  Windows `%LOCALAPPDATA%\Daylit\corrections.json`); nothing goes to Home Assistant or iCloud. When a
  level changes (Apply, Settings, a Home Assistant helper), it starts again from new changes.
- The log shows `suggest:` lines.

**Short winter days and the far north.** When today's sun never reaches a handle's height, there is no
time to put it on: it rests on the day's highest (or lowest) point with a note such as *No full
brightness today: the sun stays under 12°*. Clicking it changes nothing. Dragging it away picks a
height the sun reaches today when the other handle leaves room (the full-day line always stays above
the night one); *Exact values* takes any height.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/curve-parked-dark.png">
    <img src="../mac/Tests/Snapshots/curve-parked-light.png" width="620" alt="The chart at 80° north in midwinter: both handles rest at noon, 'Night level all day: the sun stays under -3°' and 'No full brightness today'">
  </picture>
</p>

## Config file

- macOS: `~/.config/daylit/config.json`, or with Settings → General → *Keep settings in iCloud Drive*
  `~/Library/Mobile Documents/com~apple~CloudDocs/Daylit/config.json`
  ([one file for all your Macs](../README.md#settings-on-more-than-one-mac))
- Windows: `%APPDATA%\Daylit\config.json`

Settings → General → **Open Config File** creates one if it is missing. Every key is optional;
[`config.example.json`](../config.example.json) shows a sample configuration. After editing, use **Reload Config**
in the same place. On macOS Daylit also notices the change within a few seconds.

| Key | Meaning |
|---|---|
| `source` | `off`, `sun` or `homeAssistant`. Default: `homeAssistant` when a `homeAssistant.url` is set, else `sun` when a `location` is set, else `off`. |
| `location` | `latitude` and `longitude` (city level is enough). Needed for `sun`; with Home Assistant it is the fallback. |
| `monitors` | Per-monitor overrides, matched by `match` (any case-insensitive part of the monitor's name; the longest wins; a `match` starting with `=` is exact: `"=LG HDR"` fits only the monitor named `LG HDR`, not `LG HDR 4K`, and beats any partial match; `--check-config` notes a `match` that fits several connected monitors). `label`, the levels `day`, `blindDown`, `night` (0–100, defaults 70/40/20; a value outside that range is a config problem, and a Home Assistant value above 100 counts as 100), an optional `nightLights` (0–100, [Lights on level](#lights-on-level)), an optional fixed `contrast` (0–100, [details](#contrast)), optional `inputs` and `switchTo` ([input switching](#switching-the-monitors-input)), an optional `dimBelow` (0–90, [details](#dim-below-minimum)), the color keys `colorProfile`, `colorProfileDark`, `colorPreset`, `colorPresetDark` and `colorByAppearance` ([details](#color-profile-and-color-preset)), an optional `softwareDim` (`true`: [software brightness](#software-brightness) for a monitor with no brightness control), an optional `warmth` (0–100) with `warmthNightOnly` ([evening warmth](#evening-warmth)) and, on macOS, `control` (`native` or `ddc`). |
| `homeAssistant` | `url`, `tokenName` (default `daylit-home-assistant`) and the entities `autoSwitch`, `sun`, `cover`, `lights` and `light` (a daylight sensor, see [Clouds](#clouds-a-daylight-sensor)), each optional. |
| `checkUpdates` | `false` stops the daily check for a newer version and its line in the panel (default `true`; also Settings → General, [details](#updates)). |
| `pauseOnBattery` | Starting value of *Pause on battery* in Settings → General (default `true`); the app remembers your choice. |
| `ddcTool` | macOS only: path to `m1ddc` (Apple silicon only). Only Homebrew's `m1ddc` is run: `/opt/homebrew/bin/m1ddc` or `/usr/local/bin/m1ddc`, or the place one of those links points to under the Homebrew `Cellar`. Any other value (a bare `m1ddc` too: the app started at login has a shorter `PATH` than a terminal) is ignored, with a note in the panel, in `--check-config` and in the log. |
| `builtIn` | macOS only: `false` hides the built-in screen's slider (shown while the lid is open; manual only, automatic mode never changes it). |
| `sleepScreens` | `delay`: seconds *Sleep Screens* waits before sleeping the screens, 0 to 60 (default `5`); `wakeOnDevices`: `false` stops a keyboard or mouse that comes back from waking the screens (default `true`). Also Settings → General, [details](#sleeping-the-screens). |
| `usbSwitch` | macOS only: the USB devices the gear menu, `⌃⌥⌘U` and `Daylit --usb` switch off and on together ([USB Power](#usb-power-macos)). Windows ignores it. The key keeps its old name so existing files keep working. |
| `audio` | Two ordered lists, `inputs` and `outputs`; Daylit makes the first eligible entry of each the default input or output ([Audio devices](#audio-devices)). A missing or empty list = Daylit never changes that default. Windows also has an optional `audio.communications` with the same two lists. |
| `tv` | macOS only: the TV mode screen size, refresh rate, dimming and grace time ([TV mode](#changing-the-screen-the-dimming-and-the-grace-time)). |

Find the `match` text for your monitors with the built-in commands:

```sh
~/Applications/Daylit.app/Contents/MacOS/Daylit --list-monitors     # macOS
~/Applications/Daylit.app/Contents/MacOS/Daylit --check-config      # exit 0 = ok
```

```powershell
& "$env:LOCALAPPDATA\Programs\Daylit\Daylit.exe" --list-monitors | Out-String   # Windows
& "$env:LOCALAPPDATA\Programs\Daylit\Daylit.exe" --check-config | Out-String
```

`--check-config` lists problems to fix, notes (for example a configured monitor that is plugged
into another computer right now) and which config entry matched which monitor. It redacts the
Home Assistant URL.

See the [command-line reference](../CONTRIBUTING.md#cli-and-debug-switches) for the full list of flags.

**Exit codes.** `0`: done (`--help` and `--version` too). `1`: the command ran and found something to fix (a problem in
`--check-config`) or failed. `2`: usage error: an unknown flag, a missing argument or an extra one. The usage goes to
stderr and nothing starts: Daylit never opens the app because of a misspelled flag. The words after `--tv`, `--screen`,
`--display`, `--usb` and `--mic` (macOS) are checked by those commands and also exit 2. The arguments macOS adds when it opens an
app (`-psn_…`, `-NS…` and `-Apple…` pairs) are ignored, so a normal launch still starts the app.

## Home Assistant

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/settings-homeassistant-dark.png"><img src="../mac/Tests/Snapshots/settings-homeassistant-light.png" width="440" alt="Settings, Home Assistant pane: address, token and room entities on macOS"></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="../windows/tests/Snapshots/settings-homeassistant-dark.png"><img src="../windows/tests/Snapshots/settings-homeassistant-light.png" width="440" alt="Settings, Home Assistant pane: address, token and room entities on Windows"></picture>
</p>

1. Create the helpers: one `input_boolean` for automatic mode and three `input_number`s per monitor
   (day, blind closed, night). [`homeassistant/daylit_helpers.yaml`](../homeassistant/daylit_helpers.yaml)
   is a ready package. The blind and the lights are optional.
2. Create a long-lived access token: your Home Assistant profile → Security.
3. Store the token (it never goes in the config file):
   - macOS: the app asks on first start and saves it in the keychain. Settings → Home Assistant → *Token…* changes it. From Terminal instead:
     `security add-generic-password -s daylit-home-assistant -a homeassistant -w` (it prompts).
     The next time Daylit reads it, it copies the token into a keychain item only Daylit can read
     (macOS may ask once, naming `security`).
   - Windows: the app asks on first start and saves it in Credential Manager, plus an encrypted backup copy in `%LOCALAPPDATA%\Daylit`. Settings → Home Assistant → *Token…* changes it.
   Settings → *Home Assistant* shows whether a token is stored ("Token: stored"), never the token.
4. In the config, set `homeAssistant.url` and, per monitor, a `homeAssistant` block:

```json
"homeAssistant": {
  "sensor": "sensor.daylit_left_monitor",
  "day": "input_number.daylit_left_day",
  "blindDown": "input_number.daylit_left_blind_down",
  "night": "input_number.daylit_left_night",
  "set": "input_number.daylit_left_set",
  "nightLights": "input_number.daylit_left_night_lights"
}
```

- The three levels can then be tuned from any Home Assistant dashboard.
- `nightLights` is optional: a fourth `input_number` for the [Lights on level](#lights-on-level). Home Assistant's value wins when it is 0 or more.
- `sensor` is published by Daylit with what it applied (`target`, `manual`, `offset` (the hand-set distance), `daylight`,
  `light` (how clear the sky is, 0–1, with a daylight sensor), `blind`, `lights`, `source` attributes), so you can graph it.
- `set` is optional: changing that helper sets the monitor right away, even when the computer is
  idle or Automatic is off (dim it from your phone). It then counts as a level set by hand.
  A `set` the monitor does not take (the write fails) changes nothing Daylit remembers: the level and
  hand-set offset stay as they were and the next check tries it again.
- `autoSwitch`: Home Assistant's switch decides Automatic. When you turn Automatic on or off in Daylit,
  Daylit keeps your choice until Home Assistant shows it, and sends it to the switch (again, after an
  outage). It is kept for that server and switch only. An answer that was already on its way when you chose
  never undoes the choice. So turning Automatic off while Home Assistant is unreachable stays off when it comes back with
  its older "on". Only a change made in Home Assistant after Daylit's value arrived there is taken as a new choice.

With an `http://` URL the token travels unencrypted on your local network; use your `https://`
address if you have one. On macOS, plain `http://` works for local addresses only (an IP, `*.local`
or a single-word host name). `--check-config` warns when an `http://` URL points outside your local
network, where the token would cross the internet unencrypted.

Entity ids must be plain `domain.object_id` (lowercase letters, digits, `_`). Anything else is
reported as a config problem and Home Assistant is not contacted until it is fixed.

### When Home Assistant is away or restarting

- **No answer.** The levels and the screens stay as they are. After `timing.haFallbackSeconds` (60) the sun takes
  over, with a `location`; Daylit sets one check for that moment, so it does not wait for the next poll (5 minutes
  with push updates connected), and checks at once after a sleep that went past it. The sun uses the last levels,
  blind position and Automatic state Home Assistant gave. The saved Automatic state belongs to that server address
  and switch: another Home Assistant with the same switch name does not inherit it.
- **Helpers not there yet.** While Home Assistant starts, a level helper (*day*, *blind closed*, *night*,
  *lights on*) that is missing or unavailable keeps the last value the same server and helper gave since Daylit
  started. With none seen, the monitor's own number is used.
- **Room lights.** Unavailable can also mean a bulb switched off at the wall, so the last state is kept for only
  5 minutes, then the lights count as off.
- **Sensors.** Home Assistant forgets the states Daylit posted when it restarts, so Daylit sends them again after
  an outage, and each time the push connection subscribes again (after a drop, a wake, a network change, a pause,
  Automatic off or a config reload). With
  push updates off, a restart shorter than one poll is not noticed: the sensor comes back with the next change.

### Clouds: a daylight sensor

The sun's height says "bright day" on an overcast morning too. With `homeAssistant.light` set to a sensor
that measures daylight, Daylit knows the difference: on a cloudy day the daylight part of each target
shrinks, so the monitors stay dimmer.

- **Which sensor.** Solar panel power (W) works well; so does an outdoor lux sensor. Not an indoor one:
  the blind and the room lights already count, and they would count twice.
- **No calibration.** Daylit reads the sensor's last 10 days from Home Assistant's history when it starts,
  and again once a day. For each 2° step of the sun's height, mornings and afternoons apart, it takes what
  the sensor read on the clearest days (the 90th percentile). Panels that face east or sit in a morning
  shadow are fine: that becomes their normal. Needs a `location`, to know where the sun was at each reading.
  Changing the sensor's unit in Home Assistant (W to kW, lx to klx) starts the learning again from that
  moment, because older readings are in the other unit; until then the sun's height alone decides.
- **The effect.** Now ÷ clear sky gives how clear the sky is (0–1). That caps how much daylight counts:
  at most 35% under a fully overcast sky (`tuning.brightness.cloudyDaylight`), all of it under a clear one.
  At dawn and dusk the sun gives less than the cap anyway, so nothing changes there, and the level only
  ever rises as the sun climbs. It dims within about two minutes and brightens back over about five, so a
  passing cloud does not jump the screens.
- **When it can't tell.** No reading, a reading older than 15 minutes, or exactly 0 (an inverter that is
  off): the sun's height alone decides, as without a sensor. An export limit that caps the panels on
  sunny days reads as a clear sky, which is right; a hazy day under that limit looks a little clearer
  than it is.
- Light and dark mode and the fading of a hand-set level ignore it: a cloudy morning is still daytime.

The Settings window's *Home Assistant* pane has the field and shows what the sensor says now.

### Security notes

- **macOS keychain.** Daylit reads and writes the token itself, and its keychain item trusts only
  Daylit: another program asking for it gets a keychain prompt. The release builds are signed with
  the same certificate every time, but it has no Apple Team ID, so macOS also ties the item to the exact
  build: after an update the keychain asks once more (*Always Allow*), then not again for that version. A token saved by an
  older Daylit, or added from Terminal with `security add-generic-password`, trusts
  `/usr/bin/security` instead; Daylit reads it once that way (an older Daylit's item without a
  question, a Terminal one asks once, naming `security`), then copies it into an item only Daylit
  can read (the older item stays) and logs `token: copied to an app-only keychain item`. A build you sign ad-hoc yourself
  gets a new signature each time, so the keychain asks after every rebuild.
- **A changed Home Assistant address.** Each computer remembers the address (scheme, host, port
  and path) and the token name it last used with its token: on macOS in the app's preferences, on
  Windows in `%LOCALAPPDATA%\Daylit\token-approval.json` (local data, so a roaming profile does not carry an approval to another computer), never in `config.json`. If they change in the
  file underneath it (another Mac through *Keep settings in iCloud Drive*, a sync tool, or a hand edit),
  Daylit sends the token nowhere and the panel asks: "Home Assistant address changed to *address*. Send
  the token there?" When the token name changed too, the question names both: "Home Assistant address
  changed to *address* and token name to *name*. Send that token there?"
  **Use** approves it on this computer; **Not now** keeps waiting and asks again in an hour. Meanwhile
  the sun stands in, as when Home Assistant is down (with a `location`), and push updates stay off.
  A URL typed in the Settings window and saved is approved at once (the token name stays the one
  already approved, so a name changed in the file is still asked about), and so is the address shown in
  *Token…* when you paste a token there. A token stored before any address was
  approved on this computer (added from Terminal, or kept from a version without this check) is asked
  about once: "Send this computer's Home Assistant token *name* to *address*?" `--check-config` notes a pending
  question and never approves anything.
- **Test connection (Settings → Home Assistant).** Test sends the token only to the address already
  approved on this computer. An address you typed and have not saved is tried without a token: it says
  whether something answers there, and after you save it (which approves it) Test also checks the token
  and your entities.
- **Keychain items (macOS).** The keychain service is the config's `tokenName`, so it can match an item
  another program made. Daylit reads only its own items (they carry its marker) and older ones whose account is
  `homeassistant`. It never deletes or changes an item without its marker: an older item is read once and its token
  copied into a marked item, and the original stays where it was (delete it in Keychain Access if you want it gone).
- **Redirects.** Both apps refuse every redirect, on the push socket and on the REST calls, so the token cannot follow one to another host. A redirect fails the call, and the log says `HTTP 3xx (redirect refused)`.
- **The config file is trusted.** Whoever can edit `config.json` already runs code as you, so
  Daylit doesn't try to defend against a hostile config beyond rejecting malformed values (entity
  ids and the URL above).

## Keys and shortcuts

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/settings-shortcuts-dark.png"><img src="../mac/Tests/Snapshots/settings-shortcuts-light.png" width="440" alt="Settings, Keyboard Shortcuts pane: every shortcut on macOS"></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="../windows/tests/Snapshots/settings-shortcuts-dark.png"><img src="../windows/tests/Snapshots/settings-shortcuts-light.png" width="440" alt="Settings, Keyboard Shortcuts pane: every shortcut on Windows"></picture>
</p>

- macOS: the keyboard's brightness keys change the monitor holding the focused window (they need
  Accessibility permission, which Daylit explains in the panel and asks for only when you press *Allow Brightness Keys…*; the built-in screen keeps working as usual). `⌃⌥⌘↑/↓` work without that
  permission. Add `⇧` for steps of 1.
- Windows: `Ctrl+Alt+PgUp/PgDn`, plus `Shift` for steps of 1. A keyboard with its own brightness keys (the standard
  HID *brightness up/down* keys, often on `Fn`) works too, also with `Shift`, with no setup; held down, they repeat at the system keyboard delay and speed (Settings → Accessibility → Keyboard), like the shortcuts. Windows may still show its own
  brightness flyout, but it leaves external monitors alone. Keys that only work through the keyboard maker's
  software can't be seen.
- Both: `⌃⌥⌘D` (macOS) / `Ctrl+Alt+D` (Windows) switch between light and dark mode, as the gear menu item does.
- macOS's default is the key in the D position of a US keyboard, so on other layouts it may print another letter.
  On Windows, `Ctrl+Alt+D` is the same as AltGr+D on some layouts: change it if AltGr+D types a character you use.
- Both: gear menu → *Keyboard shortcuts…* (or Settings → *Keyboard shortcuts*) to change them; a new combination applies and is saved at once. The same pane lists every fixed shortcut below under *Fixed shortcuts*, one row each with its keys; *Switch input* is greyed with "Set up input switching to use this" until a monitor has `inputs` and `switchTo`, and the USB Power row (macOS) appears only with a `usbSwitch` block, under its configured name.
- The gear menu shows a shortcut beside the item it acts on, so you can see it without opening the window: light/dark mode, *Sleep Screens*, the `usbSwitch` item, and, for the screen that holds the active window when the menu opens, its *Turn Off (Keep USB)* and the *Switch to* item for its `switchTo` input. The labels are only a hint: the global shortcut does the work, and an item never shows a key that is not registered (taken by another app, or with nothing to act on).
- Fixed shortcuts (they cannot be changed; registered only while they can do something): `⌃⌥⌘I` / `Ctrl+Alt+I` switch input,
  `⌃⌥⌘→` / `⌃⌥⌘←` (Windows `Ctrl+Alt+Right/Left`) monitor volume up and down, `⌃⌥⌘O` / `Ctrl+Alt+O` turn a screen's
  picture off or back on, `⌃⌥⌘S` / `Ctrl+Alt+S` put every screen to sleep (always on), `⌃⌥⌘U` (macOS only, with a `usbSwitch` block) turns [USB Power](#usb-power-macos) off or on. Details under [volume](#monitor-volume) and [turning a screen off](#turning-a-monitors-picture-off-and-keeping-its-usb-on).

## Sync monitors

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/panel-two-linked-dark.png"><img src="../mac/Tests/Snapshots/panel-two-linked-light.png" width="300" alt="The panel with two linked monitors on macOS"></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="../windows/tests/Snapshots/panel-two-linked-dark.png"><img src="../windows/tests/Snapshots/panel-two-linked-light.png" width="300" alt="The panel with two linked monitors on Windows"></picture>
</p>

With two or more external monitors connected, a link button sits at the top of the panel, next to the
gear. It links every monitor, however many there are (click it again to unlink; while linked it is
filled with the accent colour and the monitor cards get an accent border).
With three or more monitors, each linked card also shows a small link icon: click it to take that
monitor out of the group (say a TV next to two matching monitors), and again to bring it back at
its current offset. While some are out, the header button is only outlined; clicking it links them all.
When you turn it on, Daylit remembers how far apart they are (say the Dell at 40 % and the other at
60 %: an offset of −20). From then on:

- Moving one monitor's slider, or using the keys on it, moves the others by the same amount. A
  monitor that hits 0 or 100 % stops there and lines up again when you come back.
- In automatic mode the first monitor's own target drives the group, and the others follow with
  their offsets. Their own day / blind closed / night levels are not used while sync is on.
- A monitor plugged in later joins at its current offset. A Home Assistant `set` helper on the
  first (lead) monitor moves the whole group, but only while Automatic is on and this computer is
  active (not idle); otherwise it moves only that monitor. On another linked monitor it moves only that
  monitor, and its place in the group changes to the new level. The built-in Mac screen is never part of the group.

Turn the switch off and on again to capture new offsets.

## Contrast

Optional and manual: the *Contrast* box under a monitor in Settings → Brightness (under *More*), or `"contrast": 60` in a
monitor's entry, sets its contrast (DDC/CI VCP code `0x12`)
once at start, and again after a display change, a wake from sleep or a config reload. Daylit never
changes it on its own and the panel has no contrast slider. The box is shown only for monitors driven
over DDC/CI; leaving it empty removes the key.

- Only monitors driven over DDC/CI get it: with HDR on (macOS's own brightness control, Windows's SDR
  content brightness) it is skipped, and HDR monitors usually ignore contrast anyway.
- Values are 0–100; outside that range they are clamped. Removing the key leaves the monitor at the
  last contrast it was given; set it in the monitor's menu or type the value you want.
- An idle computer leaves it for when you are back, like brightness, in case the monitor is showing
  another computer. A monitor that refuses it is noted in the log (`display: … did not take contrast`).

## Color profile and color preset

Optional and per monitor, under Settings → Brightness (under *More*). Daylit sets them when *you* choose them; it never picks a
profile for you, and "Don't change" (an empty key) leaves the monitor as it is.

| Key | What it is |
|---|---|
| `colorProfile` | The ICC profile to use. macOS: its name in ColorSync (`"Display P3"`; the picker lists the display profiles installed on the Mac plus the display's own). Windows: the file name in the Windows color folder (`"sRGB Color Space Profile.icm"`). |
| `colorPreset` | Windows only: the monitor's DDC color preset (VCP `0x14`), a number 0–255 (1 sRGB, 2 native, 5 6500 K, 8 9300 K, 11 User 1, …). The picker offers only the presets the monitor lists in its capabilities, and nothing at all when it lists none or has HDR on. |
| `colorByAppearance` | `true`: `colorProfile` and `colorPreset` are for light mode and `colorProfileDark` and `colorPresetDark` for dark mode, and Daylit switches when the appearance does (the system's, the gear menu or shortcut switch, or *Light or dark mode from daylight*). Default `false`: one choice, always. |

When it writes, and when it holds back (the same on both apps, `tests/parity/color.json`):

- A choice is written **once per stretch**: the whole run for a single choice, or one stretch of light or dark
  mode with `colorByAppearance`. It is written at start, after saving Settings, and at each switch of the appearance.
- Inside a stretch, a profile or preset that differs from your choice was changed by you (System Settings, Windows
  display settings or the monitor's own menu). Daylit leaves it alone: a wake, a display change or a config
  reload does not write it again. The next switch of light and dark mode writes the choice for the new mode.
- Choosing something else in Settings, or editing the file, is a new choice and is written once.
- A missing dark value means "don't change" in dark mode; it does not fall back to the light one.
- A write the display refuses is logged (`color: … did not take …`) and tried again after the next display change, wake or reload.
- Daylit applies your saved choice once each time it starts. A profile you changed by hand while it was not running is set back then.
- The preset goes over DDC, so an idle computer leaves it for when you are back, like contrast. Daylit sends only a
  value the monitor lists in its capabilities: when the list cannot be read, or the value is not on it (a typo such as
  256), nothing is sent and the log says so.
- What Daylit has settled is remembered per monitor for as long as it runs, so a monitor you unplug and plug back in during
  the same stretch is not written over a change you made by hand.
- Two monitors of the same model share one entry in `config.json` (the entry is found by name), so Settings shows the color
  pickers for the first one only and says so; both get that entry's choice. Give them different `match` text in the file to
  set them apart.
- Windows: a monitor whose screen name another display shares (Duplicate mode, or a laptop panel) gets no color pickers and is
  not changed, because the name no longer says which monitor is meant. The profile is set for your user (per-user color
  profiles are turned on for that monitor if they were off). If Windows refuses a step, what Daylit had already changed is put back.
- **Putting a profile back.** Choosing "Don't change" again (and, with the light and dark switch on, for both modes; the dark
  choice is not kept while the switch is off) puts back what was there before Daylit's first write, on both apps:
  - macOS: the custom profile you had set before (none: the display's own profile comes back).
  - Windows: the default profile you had before, the per-user setting, and removes only the associations Daylit added. When
    per-user profiles were off before, nothing is written into your user scope: Daylit turns them off again, which brings the
    system default back.
  - Ownership is checked by file on macOS (the display's custom profile must still be the file Daylit set, not just one with the
    same description) and by file name on Windows.
  - A config file that does not parse is not "cleared": until it parses again Daylit changes and restores nothing, and keeps
    its record. The same goes for a profile it cannot read right now: the record stays and it asks again later.
  - It happens only while the display still has the profile Daylit set. If you picked another one by hand since, that one stays
    (Daylit then only drops what it remembers, and on Windows keeps an association you made your default).
  - **Quit puts back what Daylit changed.** *Quit Daylit* (the gear menu or the tray) puts each connected monitor's original
    profile back, and on Windows its original color preset. A quit the system causes (macOS: a signal, an update restart, a
    logout; Windows: the installer) leaves the colors as they are, because the next start writes your saved choice again;
    the records stay. A crash or kill leaves them too.
  - **When Daylit owns a value.** After a write it reads the value back. Only a value equal to what Daylit asked for (after
    one short retry if it still shows the old one) is Daylit's to put back; anything else is yours or another program's and
    is never put back over. Before its first change on a monitor, every value it records as the original (per-user switch,
    default profile, associations, preset) must have been read successfully; if a read fails, Daylit leaves that monitor's
    colors alone this time and logs it. A monitor whose DDC preset cannot be read therefore never gets the preset change.
  - **A write not seen yet.** A slow monitor can take a while to show what Daylit sent. Until a read shows it, the value stays
    pending and the original stays recorded. Daylit remembers every value it has confirmed on a monitor (light and dark mode alternate), not only the last. While a value is pending and the monitor shows anything else (the original, or a value of the other mode), Quit (or a check) keeps the
    record and puts nothing back; a later read decides (if it shows the pending value, that is Daylit's). A user who picks exactly
    the value Daylit asked for is treated as Daylit's, because the two cannot be told apart. A pending value that is still
    unconfirmed after 7 days is dropped.
  - **When a record goes.** Only when the original was read back, or when a successful read showed something other than what
    Daylit installed (you changed it: Daylit leaves your choice and forgets the record). A failed or unclear read, a refusal or a
    timeout keeps the record. On Windows the profile, the per-user switch (Daylit turns it off again if it turned it on) and
    the preset are put back independently; an association that is already gone counts as removed; clearing only the preset
    (profile kept) puts the preset back while Daylit runs, once the PC is not idle.
  - **Quit budget (Windows).** Screens Daylit turned off are brought back first, then every monitor is put back at the same
    time, all within about 8 seconds of the Quit (once that is used up, Quit skips the rest and the exit-time screen restore starts nothing new): every wait (bringing screens back, locks, HDR checks) takes the smaller of its own
    timeout and the time left, and what does not fit keeps its record.
  - **What stays, and when it is tried again.** A monitor that is not connected at quit, one in HDR on Windows, or one that did
    not answer keeps its record, and the log says `color: not put back at quit, kept for the next launch`. The records are not
    put back at the next start while the choice is still set (the start writes the choice and keeps the record); they are used at the next *Quit Daylit*, or at
    once when you clear the choice with the monitor connected. Use the manual reset in the uninstall steps if you remove Daylit
    without that.
  - What Daylit remembers is kept on disk (macOS: in the app's preferences, by display; Windows:
    `%LOCALAPPDATA%\Daylit\color-undo.json`, by monitor), so a quit, a crash or a restart does not lose it.
- Windows: while a display is in HDR it gets no color profile or preset (no pickers, nothing written, nothing restored).
  A color preset left for later by an idle computer is written when you are back, and a switch of light and dark mode while
  idle still counts as a new stretch.
- Reading the monitor's capabilities for presets takes a few seconds, is done once per monitor and run, and is not repeated for
  5 minutes after a failure.

On macOS only the profile is supported: `m1ddc`, which Daylit uses for DDC, can neither read a monitor's capabilities nor
write the color preset code. `colorPreset` keys in the file are kept and ignored there.


## Switching the monitor's input

For a monitor two computers share. Daylit sends the monitor to another input over DDC/CI (VCP code `0x60`).
It is opt-in per monitor: a monitor gets this only when its entry in the config has `inputs`.

```json
"monitors": [
  { "match": "AW3821DW",
    "inputs": [ { "value": 15, "name": "Work PC" }, { "value": 17, "name": "Mac" } ],
    "switchTo": 15 }
]
```

- `inputs`: each entry is the input's VCP value (1–255) and an optional `name`. Usual values: 15 DisplayPort 1,
  16 DisplayPort 2, 17 HDMI 1, 18 HDMI 2, 27 USB-C. Without a `name` the menu uses that usual name, or `Input <value>`.
  An entry without a valid value (including `null`) is a config problem.
- `switchTo`: the value the hotkey sends this monitor to, normally the input of the *other* computer. It must be one of
  the monitor's `inputs`, otherwise it is a config problem.
- Menu: the gear menu gets one item per input (`Switch to Mac`). With one monitor the items are in the menu itself; with
  several, each monitor has a submenu named after it (`Left monitor` → `Switch to Mac`), and two monitors with the same name get `(1)` and `(2)`. On Windows the tray menu has
  them too. A monitor that refused DDC for brightness gets none.
- Hotkey: `⌃⌥⌘I` (macOS) / `Ctrl+Alt+I` (Windows; the same as AltGr+I on some layouts). It sends the monitor holding the
  focused window, else the first monitor with a `switchTo`, to that input. It is registered only while some monitor has
  a `switchTo` it may send, and it is fixed: the shortcuts window will not let another action take that combination.
  If another app owns it the log says so once; it is tried again after a config reload or a display change.
- **Daylit never sends a value the monitor did not list.**
  - Windows asks the monitor for its capabilities string (in the background, a few seconds after it is seen, once per
    monitor per session once it worked; a failed read is tried again by its own timer after 10 s, 60 s, then every 5
    minutes, also with Automatic off). The reply takes seconds and holds Daylit's DDC lock meanwhile, so a brightness
    change can wait that long, once and offers only the entries of `inputs` that the monitor
    also lists for `0x60`, named from the config. Until the string has been read, and if it never can be, **nothing**
    is offered for that monitor. The log says `display: <monitor> lists inputs …`.
  - macOS cannot read the list: `m1ddc` has no command for the capabilities string. The entries of `inputs` are trusted,
    so write only values your monitor supports (its manual, or the Windows log line above). It needs `m1ddc`, so Apple silicon.
- On Windows the monitor is identified by its device path, and the check and the DDC call happen together inside the
  DDC lock: the path is looked up again, and if another display (a laptop panel too) shares its screen name, or it is
  more than one physical monitor (Duplicate mode), nothing is read or sent. So in Duplicate mode neither monitor
  gets input switching.
- It changes only the input. Both computers keep their own Daylit; the one that is not showing sets brightness as
  before (an idle computer leaves it alone).
- The monitor must accept DDC/CI while showing the other input; some monitors ignore DDC from an input that is not
  active, in which case switching *back* from the computer that lost the screen does not work from that computer.
  LG monitors that address the input differently (m1ddc's `input-alt`) are not supported yet.
- The log shows `input: <monitor> switched to <name> (<value>)` or why it did not.
## Monitor volume

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/panel-one-volume-dark.png"><img src="../mac/Tests/Snapshots/panel-one-volume-light.png" width="300" alt="The macOS panel with a speaker slider under the brightness slider"></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="../windows/tests/Snapshots/panel-volume-dark.png"><img src="../windows/tests/Snapshots/panel-volume-light.png" width="300" alt="The Windows panel with a speaker slider under the brightness slider"></picture>
</p>

For monitors with speakers that report a volume over DDC/CI (VCP code `0x62`). Nothing to set up and nothing is
offered for a monitor that does not report it.

- The monitor's card in the panel gets a speaker slider under the brightness slider. `⌃⌥⌘→` / `⌃⌥⌘←` (Windows
  `Ctrl+Alt+Right/Left`) change the volume by 5 on the monitor holding the focused window, else the first with a volume;
  macOS shows the same indicator as for brightness. The keys are registered only while some monitor has a volume.
  When the monitor refuses a volume change, the indicator says so once ("... didn't change its volume. Check that DDC/CI is on in
  the monitor's menu."); the same goes for a refused input switch and a screen that does not turn off or on.
- **Offered only when a read works.** macOS asks `m1ddc get volume` after a monitor is detected (up to three tries per
  launch; a display change or wake tries again, so a monitor without speakers is not asked over and over). Windows needs
  the monitor to list `0x62` in its capabilities string (the same read as for [input switching](#switching-the-monitors-input),
  now done for every monitor, in the background, once per session once it worked) **and** to answer a volume read.
- The slider shows the new value at once and the write goes out on the DDC queue, one at a time, always the newest value.
  A refused write puts the slider back to what the monitor last had, and the log says `volume: <monitor> did not take N%`.
- The percent is scaled to the monitor's own maximum (`max volume`), usually 100.
- **Mute (`0x8D`) is not offered**: the slider at 0 does the job, and a second control would need its own state.
- **Standby and wake over DDC (`0xD6`) are not offered** either. The usual value, 5, is the power button: it switches the
  monitor's USB hub off too, which is exactly what [turning a picture off](#turning-a-monitors-picture-off-and-keeping-its-usb-on)
  avoids. Value 4 (off) behaves differently from monitor to monitor, and a monitor that is off ignores DDC, so Daylit could
  not wake it again. Two "off" controls that act differently would only confuse.

## Turning a monitor's picture off and keeping its USB on

The monitor's own power button also switches off its USB hub (webcam, microphone, Ethernet behind it); on a Dell S2725QC
the manual says the ports work only while the monitor is on or in standby. Taking the screen out of the desktop instead
leaves the monitor with no signal, so it goes to standby, with the hub (and laptop charging over USB-C) still on.

Daylit refuses, and switches nothing, when `uhubctl` or `ioreg` fails or answers partly, when only some of `devices` can be
seen (the saved ports could be stale), or when the layout or the `usbSwitch` config changes between the request and a write.

Use: gear menu → `Turn Off (Keep USB)` (in the monitor's submenu when there are several monitors) and, while a screen is off, `Turn On <monitor>`; the same in Settings →
Screens; the hotkey `⌃⌥⌘O` (Windows `Ctrl+Alt+O`: with any screen held off it turns them all back on, otherwise it turns
off the screen holding the focused window, unless you choose the screen it acts on, below); and on macOS `Daylit --display list | off <screen> | on <screen>`
(a part of the name or the UUID from `list`; Daylit must be running). Windows has the menu and the hotkey; its only command is
`Daylit.exe --display sleep`.

- **Choose the screen the hotkey acts on** (`turnOffTarget`). By default `⌃⌥⌘O` / `Ctrl+Alt+O` acts on the screen with the active
  window, so you have to focus a monitor to turn it off. Pick a monitor in Settings → Keyboard Shortcuts (*Turn Off shortcut acts
  on*, beside the Turn off row), or set `"turnOffTarget": "<match>"` in config.json (the monitor's `match`, or its name when it has no
  entry; it follows the entry, not the label). The key then toggles that monitor alone: off while it shows a picture, back on while
  Daylit holds it off, whichever screen has the focus and even when other screens are held off (they stay off). If the chosen
  monitor is not connected, the key does what it does without a choice. The last screen with a picture still sleeps the screens
  instead, as below. The list in Keyboard Shortcuts and the shortcut shown in the gear menu follow the choice.
- **Sleep Screens** (gear menu, `⌃⌥⌘S` / `Ctrl+Alt+S`, `Daylit --display sleep` on both) puts every screen to sleep, the way the
  computer does when idle. The computer stays awake, so Ethernet and the USB hubs behind a monitor keep working; a mouse move or a
  key wakes the screens. Measured on a MacBook with the lid closed and one external monitor: the monitor went to standby, the Mac
  stayed awake for 90 s and a mouse move woke it. macOS runs `/usr/bin/pmset displaysleepnow` (documented; no public IOKit call asks
  for display sleep); Windows sends `WM_SYSCOMMAND` / `SC_MONITORPOWER` (2) to all top-level windows with a timeout. It
  needs no running Daylit and changes nothing Daylit has to undo. `Daylit --display sleep` sleeps at once, with no wait and none of
  the three behaviours below; they belong to the gear menu item, the shortcut and the last-screen turn-off.

<a id="sleeping-the-screens"></a>

- **Wait before sleeping** (`sleepScreens.delay`, default 5 s, 0 to 60; Settings → General). Choosing Sleep Screens starts the wait, so
  the Bluetooth keyboard and mouse can be switched off first. During it the menu-bar icon (tray icon on Windows) is a moon and the
  item reads *Cancel Sleep Screens*; choosing it again, or pressing the shortcut again, cancels. With 0 the screens sleep at once.
- **Accidental wake guard.** A touch or nudge of the mouse right after the click woke the displays 1 s later (the power log,
  `pmset -g log`, showed a user-activity event from the mouse 1 s after "Display is turned off"). When the screens wake within 2 s of
  being put to sleep (measured at the wake itself) and no key press belongs to the wake, Daylit puts them back to sleep once. A key
  press belongs to it when it came since the wake or up to 1 s before it, even if the mouse moved after it; the check is made again
  right before the retry, so a key pressed in between cancels it. A key press is a real wake and is left alone. The decisions are
  `SleepScreensRule.keyDuringWake` and `shouldSleepAgain`. macOS reads the age of the last key event
  (`CGEventSourceSecondsSinceLastEventType`) when `screensDidWake` arrives; a touch on a Magic Mouse that does not move it leaves no
  event, so it counts as "no key" and is put back to sleep too. Windows watches raw input (only whether a keyboard sent something,
  never what) and the console display state (`GUID_CONSOLE_DISPLAY_STATE`); if Windows will not report the display state, neither
  the guard nor the device wake is installed, and the log says so. Every retry and timer belongs to one sleep: one left over from an
  earlier sleep does nothing. The calls that put the displays to sleep or wake them run off the UI thread.
- **Wake when a keyboard or mouse comes back** (`sleepScreens.wakeOnDevices`, default on). While the screens sleep from Sleep
  Screens, Daylit notes each keyboard or mouse that disconnects (macOS: `IOHIDManager` matching and removal callbacks for the keyboard
  and mouse usages, never opened, so no Input Monitoring permission and no keystrokes; Windows: raw input device notifications). When
  one of those connects again, it wakes the screens (macOS: `IOPMAssertionDeclareUserActivity` with `kIOPMUserActiveLocal`;
  Windows: `SC_MONITORPOWER` -1 and a zero mouse move). Only a device that disconnects within 60 s of the screens going to sleep is
  armed (`DeviceWake.armWindow`): that is you switching your devices off as you leave. A device that was connected the whole time, that
  disconnected before the sleep, or that drops later (a Bluetooth blip at 02:00) wakes nothing, so a keyboard that reconnects on its
  own at night leaves the screens asleep. Once the screens are awake, nothing
  stays armed. Each step is logged with a `display sleep:` line.
- **Turn Off on the last screen sleeps instead.** The last active screen is never taken out of the desktop: with the lid closed and no
  screen left the Mac sleeps within seconds and drops Ethernet. So when Turn Off (gear menu, `⌃⌥⌘O`, `--display off`, Layouts pane)
  is asked for a screen that is refused **only** because it is the last one showing a picture (a closed lid's built-in panel does not
  count), Daylit puts the screens to sleep instead and says "That's the only screen left, so Daylit put the screens to sleep
  instead; move the mouse to wake them." In the menu that screen's item reads `Sleep <monitor>` instead of being hidden. The
  decision is `DisplayOff.action` (shared `display-off.json` cases); every other refusal below stays.
- **Refused** for the built-in screen, a screen already off and a screen mirrored. The **last active screen** is slept instead
  (above), so a picture is left somewhere. The **main screen** can be turned off: Daylit first makes another active screen the main one
  (the largest by area, ties by the smaller UUID, so the same screens always give the same answer; virtual screens and screens
  in a mirror set are never picked), moving every screen by the same amount so the arrangement keeps its shape, and then
  turns the screen off. If that second step fails the main role is given back. The record names the screen that took over and
  where it was; when the screen comes back (*Turn On*, quit, a recovery after a crash, or by itself) it is made the main screen
  again **only if that same screen is still the main one**. A main screen you or a layout chose meanwhile is left alone, and
  the returning screen goes where the system puts it. With several screens off, they come back last-off first. Windows does the
  same in the one `SetDisplayConfig` call that detaches the display (the new main moves to 0,0, the others move with it), and
  puts the displays back the same way; the main-screen part is **not tested on a real Windows PC yet**. Also refused while TV mode is
  on, a layout or resolution change waits for *Keep*, or a screen is mirrored by Daylit.
- Also refused on macOS for a screen that is part of a mirror set made in System Settings (either end), and when another copy of
  Daylit holds the per-user lock (`daylit.lock` next to the state file): only one process may write the recovery file or answer
  `--display`; a second copy of Daylit hands over to the running one and exits. The recovery record must be written before the screen is turned off, or nothing is turned off.
- **macOS** uses the private SkyLight call `SLSConfigureDisplayEnabled` (`CGSConfigureDisplayEnabled` in CoreGraphics when
  that is missing), looked up at run time inside one display configuration "for the session". It is a private API: if
  the symbol is missing or the call fails Daylit says so (alert, log, or the command's error) and changes nothing.
  The DDC power value 5 is never used.
- **Windows** drops that monitor's display path with `SetDisplayConfig` for this session only (nothing is saved to Windows'
  display database, so a restart brings it back) and re-applies the saved path and modes to turn it on, falling back to the
  layout Windows keeps for that set of displays; it then checks the monitor really left or came back. Only the monitor with
  that device path is touched, and a screen without a device path cannot be turned off. **Not tested on a real monitor yet**:
  whether a detached display keeps the USB hub on depends on the monitor and the cable (DisplayPort / USB-C alt mode).
- **It always comes back.** Daylit turns everything it turned off back on when it quits (menu, `kill`, logout all end in a
  normal quit). The list is also written to `display-off.json` (macOS: `~/Library/Application Support/Daylit/`; Windows:
  `%LOCALAPPDATA%\Daylit\`) *before* the call and removed when empty, and the next start of Daylit turns those screens back on.
  A restart or logout brings every screen back by itself; the file carries no boot stamp, so a leftover entry is harmless: it is
  cleared only when that same monitor is seen active, and one whose identity cannot be confirmed is simply kept (the menu then
  offers *Turn On* for it until the monitor shows up or you turn it on).
  When no other screen is left active (the others were unplugged) everything comes back at once. A screen the system lists
  again by itself (cable replugged, woken) is dropped from the list after 10 seconds.
- **It stays off across restarts, unless you quit (macOS only).** Daylit still turns every screen back on when it quits, for safety. But when
  Daylit is ended by a signal (`kill`, an update or reinstall that stops it) or the Mac logs out, restarts or shuts down, it also writes the screens it had off as "remembered" in `display-off.json`. At the
  next launch Daylit turns a remembered screen off again once it is seen active and has the same hardware identity (vendor, model
  and serial; a screen with no identity is never remembered), unless that would leave no screen with a picture. The monitor may
  light up for a moment first. Windows does not do this yet: it cannot identify a monitor reliably enough to turn it off unattended,
  so there a screen always comes back at the next start. The memory is forgotten on any other quit (*Quit Daylit* in the menu, Cmd-Q, the Dock, Activity Monitor), when you turn that screen on (menu, `⌃⌥⌘O`, `--display on`, which also works for a screen that is on but waiting to be turned off at launch), and **7 days** after Daylit last held the screen off, so an old memory cannot surprise you.
  The log says `remembering …` at quit and `turning it off again` at launch.
- A screen is dropped from the list only once macOS shows that very monitor active again (not just because the call returned
  success, and never because another monitor now uses its old display number). All saved screens are loaded before the first
  one is restored, and ones macOS did not take yet (for example a dock that appears late) are retried after 5, 15 and 45 seconds and at every screen change, for as long as they are on the list. A screen is identified by its UUID: if it is visible but disabled under a new display number that number is used, and if the saved number now belongs to another monitor nothing is sent.
- **Display sleep (macOS):** while every display sleeps macOS lists no screen as active and refuses every change, so Daylit
  refuses to turn a screen off or on then and says why, writes no record, clears nothing and sends nothing; a turn-off whose
  last step fails because the displays fell asleep leaves no stale entry. Everything is looked at again 2 and 8 seconds after
  the displays wake. Windows keeps a monitor's display path active while it sleeps, so it needs no such rule (untested).
  If Daylit quits (a restart, a reinstall) while every display sleeps, it cannot turn the screens back on, so it notes that in
  `display-off.json`; the next launch then keeps those screens held off (*Turn On* in the menu, restored at the next quit) instead of lighting them when you wake the displays. After a crash, or a quit with the displays awake, it brings them back as above (and turns them off again if they are remembered).
- **If Daylit is killed hard and not started again** (a crash with no restart, `kill -9`) the screen stays off until you
  start Daylit again (it restores it at launch), restart or log out of the Mac, or unplug and replug the monitor. On Windows,
  Win+P → *Extend*, or Settings → System → Display, brings it back. Nothing needs the monitor's power button.
- While a screen is off Daylit does not treat it as unplugged: its brightness is not polled, and resolution changes, layouts
  and TV mode wait until it is back.
- **Mirror vs. Turn Off (Keep USB):** in Settings → Screens the old *Turn Off* is now called *Mirror*; it mirrors the screen into the
  main one (public API, the monitor stays lit). *Turn Off (Keep USB)* sits next to it for the case where you want the
  monitor dark. A screen is either mirrored or off, never both.
- Log lines start with `display off:`.

## USB Power (macOS)

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/settings-usb-dark.png"><img src="../mac/Tests/Snapshots/settings-usb-light.png" width="440" alt="Settings, USB Power pane: devices to select behind each hub on macOS"></picture>
</p>

Switches the USB power of a few devices off and back on together, for example a microphone and a webcam that hang off a
monitor's USB hub. Turning off a USB port disconnects everything it powers, so Daylit checks for other devices before it switches
and refuses a port that also carries a device you did not select. Network adapters are different: they can be selected on purpose,
with a warning (below). The feature used to be called "USB switch"; the config key `usbSwitch` and the command-line flag `--usb` keep
those names so existing files and scripts keep working. It uses [`uhubctl`](https://github.com/mvp/uhubctl)
(`brew install uhubctl`; Daylit looks in `/opt/homebrew/bin` and `/usr/local/bin`). Without it the menu item and the shortcut are not offered
(`--usb` says it is missing). It needs a hub that can switch each port's power on its own; `uhubctl` lists the ones it can. It ran without
`sudo` on the Mac this was built on; another Mac may differ.

### Setting it up from Settings

Settings → **USB Power** (in the *Screens* group) does the config for you. It lists the USB devices behind each hub whose ports
`uhubctl` can switch, one group per hub, titled with the monitor's name when Daylit can match it (otherwise `Hub 1-1.3`), one
checkbox per device with its product name (the `vendor:product` IDs and the hub and port are under *Technical details*). Under *Devices to turn off
and on together*, tick the devices to switch, check the menu name (default: the ticked product names joined with ` & `, at most
40 characters; shown under the field with the shortcut), and choose **Save** in the window's footer. Network adapters are listed too and labelled.

- Saving writes only `usbSwitch.devices` and `name`; a `hub` and `ports` you set by hand are kept. With nothing ticked the button
  (now *Remove USB Power*) removes `devices` and `name`, and the block when nothing else is in it (keys of your own and a hand-set `hub`/`ports` stay).
  **Saving never switches a port.** USB Power refuses a file with comments.
- Whether a selection can be saved is decided by the switch's own planning and last check, run on the config Save would write (read-only:
  `uhubctl` without `-a`): the same targets (hand-set `hub` and `ports` included), the same refusal for a port that also carries a
  device that is not ticked, on either USB half or behind a hub on that port, and a refusal when `uhubctl` cannot list what it would
  switch. The reason is shown under the name in plain words, with both device names ("Webcam and Desk Lamp share a power port. Move
  the webcam to another port, or select the lamp too to switch them together."); the raw text is under *Technical details*. A ticked
  device sharing a port with an unticked one says `Shares a power port with <device>`. Save stays off until you tick that device too or untick this one. A ticked device that is unplugged stays in the list, ticked.
- Saving edits only those lines of the file: other values keep their exact text. It refuses when the file changed while the window was
  open or while saving (an edit from another Mac is never overwritten), and the write runs off the main thread.
- Devices are matched by vendor:product only, so two connected devices with the same ID cannot be told apart: ticking one ticks both,
  and the pane says so. A configured device that is not plugged in stays listed under *Not connected now*.
- **Network adapters are warned about, not blocked.** A device counts as a network adapter when macOS gave it an Ethernet or
  Wi-Fi interface, it has a network-class USB interface (CDC ECM, NCM, EEM, MBIM) or a known NIC driver, or its product name says
  so (read from `ioreg -r -c IOUSBHostDevice -l -a`). If the selection would switch one off, including one on the companion
  USB3 hub that `uhubctl` switches with the same port number, the pane says "This also turns off <adapter>: your network connection
  will drop while the devices are off." before Save, and Save asks you to confirm. The menu item and `⌃⌥⌘U` never block; the first
  turn-off after such a save shows the same note once. `Daylit --usb off` prints it to stderr and goes ahead; when uhubctl's dry run
  cannot be read, it warns that a network adapter may be on the ports.
- Changing or removing the selection (*Save*, or nothing ticked and *Remove USB Power*) while the saved devices' ports are off, partly off or
  unreadable asks first: *Turn On and Save/Remove*, *Save/Remove Anyway* or Cancel, so devices are not left without power and without a way to
  turn them on. Turn On acts on the config the window showed; if the file changed since, nothing is switched and you are asked to reopen
  Settings. The network confirmation is asked for what is actually saved, after that. The rows are locked while a save is working.
- When the devices cannot be listed, the pane says whether uhubctl or ioreg failed or timed out (Try Again) or no hub can switch ports.
- With only one *Save* in the footer: when other Settings pages have unsaved edits, it writes the USB selection first and then those edits.
- While Daylit has not read the ports' state, the menu item says `Checking <name>…` and does nothing but look again; if the read
  failed it says `<name>: USB power unavailable` and opens this pane.
- Without `uhubctl` the pane explains what it needs, shows `brew install uhubctl` with *Copy*, *Open Terminal*, *Get Homebrew* and *Check Again*, and the gear-menu item and `⌃⌥⌘U` are not
  offered, even when `usbSwitch` is configured; Daylit looks again when it comes to the front and every 30 s.

### By hand

```json
{ "usbSwitch": { "name": "Webcam & Mic", "devices": ["0fd9:0070", "046d:085c"] } }
```

- `devices`: vendor:product IDs (`ioreg -p IOUSB -l` or System Information → USB show them). Daylit finds the hub and port each
  one sits behind. A device behind a hub that cannot switch ports is switched through the port above it, on the nearest hub that can.
  Daylit **refuses** (and says why in the log and in the message) when that port also carries a device that is not in `devices`:
  that is what keeps everything else on the hub up. `uhubctl -l HUB -p PORTS` also switches the same-numbered ports of
  the companion USB3 hub, so right before every write Daylit runs that command without `-a` (it only lists what it would act on) and
  checks every hub and port in the answer, both halves, against `devices`, again with what IORegistry shows below them.
- `hub` and `ports` (instead of `devices`, and they win if both are given): `{ "hub": "1-1.3", "ports": [2, 3] }`, the hub's
  location as `uhubctl` prints it. Use it when the devices cannot be seen. It goes through the same check as `devices`, so
  also list the devices in `devices`: they are what may sit on those ports, and anything else visible there (a network adapter, say)
  makes Daylit refuse.
- `name` (default "USB devices"): the menu text, `Turn Off <name>` / `Turn On <name>`.

Use: gear menu → `Turn Off <name>` / `Turn On <name>` (below *Sleep Screens*), the fixed shortcut `⌃⌥⌘U`, and
`Daylit --usb status | off | on` (works without Daylit running). The menu text follows `uhubctl`'s own port state, read in the background when the menu is
built; a device that IORegistry still lists is not proof it is working. After *on*, the devices need about 8 s to come back.

- A port that is off shows no device, so Daylit learns which ports a device is on while it is on and remembers that in
  `~/Library/Application Support/Daylit/usb-switch.json`. It is only written by a switch (never by `--usb status` or the menu), and
  a turn-off is refused if it cannot be saved. The remembered ports are used only when **none** of the devices is visible, and are
  checked again before every use. macOS keeps listing a device for a while after its port went off, so while `uhubctl` shows every saved port off, a listed device seen under one of them counts as not visible (this is what lets *on* work after *off*). Limit: `uhubctl` shows a device only on a powered port, so a device plugged into a saved port
  while it is off is seen only through IORegistry, and not at all if that does not list it either.
- If the mic is on and the webcam off (or the other way round), the item says `Turn On <name>` and turns everything on.
- The app and `--usb` take turns through a lock file (`usb-switch.lock` next to the saved mapping); every hub is read back after
  a switch, including after a failure part-way; the message then names the ports that did switch. If devices on two hubs left the
  second hub unswitched and the first one's device vanished, *Turn On* still works from the remembered ports (it never uses them to turn off).
- `uhubctl` runs off the main thread with a deadline. Each action and its result is a `usb switch:` line in the log.
- **Quitting Daylit leaves the ports as they are**: if you turned the devices off, they stay off until you turn them on
  (menu, shortcut or `Daylit --usb on`). Daylit never turns them back on by itself.
- `--check-config` validates the block and notes a missing `uhubctl`.

## Dim below minimum

Some monitors are still too bright at night with their own brightness at 0. `"dimBelow": 60` in a monitor's
entry (or the *Dim below minimum* box under it in Settings → Brightness, under *More*; empty is off) adds a software layer: the
picture is darkened further, with the monitor's own brightness held at 0, so one scale per monitor goes from
the brightest setting down to darker than the hardware allows. Without the key nothing changes.

- **The scale.** `dimBelow` is how many points of software dimming sit below hardware 0, 0–90 (above 90 is
  refused, so the picture never goes black). The slider, the keys, `day` / `blindDown` / `night` and the
  Home Assistant levels are all positions on this one 0–100 scale. With `dimBelow` 60 the scale covers
  60 points of dimming and then the 100 hardware points, so position 0 is 40 % of the light the monitor gives at hardware 0, 25 is 80 %,
  38 is hardware 0 with the picture untouched, 50 is hardware 20 and 100 is hardware 100. Turning it on
  therefore moves where a given number sits: `night: 20` is now below the hardware's lowest level.
- **Automatic levels and hand changes** both use it, and the monitor's reading goes back through the same
  mapping, so a level Daylit set is not mistaken for a change by hand.
- **macOS.** The display's colour tables are multiplied by the factor (the curve in force is saved the first
  time and put back when the level returns to the hardware range, on a display change, and on quit; macOS also
  restores them when the process ends, a crash included). Colour tables are ignored while a display is in
  HDR, so there `dimBelow` is off and the scale is the hardware level only; the Settings box stays and the log says so.
- **Windows.** The display's gamma ramp is scaled (`SetDeviceGammaRamp`). Windows refuses a ramp that darkens
  the picture by much more than half unless the policy value `GdiIcmGammaRange` (a `DWORD`, 256) is set under
  `HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ICM`: Daylit tries the configured
  value, and when Windows refuses it takes 50 and then 5 less each time, logging each step
  (`display: … refused software dimming`), down to off. A refused write counts as not applied. The ramp is put back
  on quit and at every other exit; a copy of it is kept in `%LOCALAPPDATA%\Daylit\gamma.json` while it is dimmed, so a Daylit
  that was killed puts it back at the next start (until then a sign-out or restart also resets it). The copy and the dimming
  are tied to the monitor's device path, not to `DISPLAY2` and the like, so a dock that renumbers the displays never puts one
  monitor's ramp on another; a copy whose monitor is not connected stays in the file until it is, and a copy is never
  replaced by a ramp that is already dimmed. Every ramp is read back after it is set: Windows can report success
  without installing it, and that counts as a refusal. No box and no dimming while the display is in HDR.
- A display or program that sets its own colour tables (a colour profile loader, night-light features
  on some systems) may undo it; a display change or a wake applies the dimming again.

## Software brightness

A monitor that Daylit cannot control at all has no brightness to change: on macOS control `none` (for example
a monitor that only answers brightness in HDR, with HDR off, and no DDC), on Windows a monitor that never
answers DDC/CI, with HDR off. `"softwareDim": true` in its entry (or the *Software brightness* box in Settings →
Brightness, which appears only for such a monitor; unticked is off) lets Daylit dim the picture itself instead.
Without the key nothing changes. It is not the same as `dimBelow`, which adds dimming below a monitor's
hardware range: here there is no hardware range, and the whole scale is the picture.

- **The scale.** It is the light of the picture: 100 is the full picture and 0 keeps 10 % of its light, in a straight
  line (position 50 is 55 %). A display's light is about its signal to the power 2.2, so the colour table is scaled by the
  2.2th root of that (position 45 is half the light with the table at 0.73, position 0 is a table at 0.35). The slider, the keys, `day` / `blindDown` / `night` and the Home Assistant levels are
  positions on it; the picture is never black. Both apps use the same floor.
- **Only when it makes sense.** Not while the display is in HDR (colour tables do nothing there, and a monitor
  that does have a control in HDR uses it). Switching HDR on puts the colour table back at once, and a
  monitor that gets a hardware control (DDC turned on, HDR on) goes back to using it: the picture is restored
  first, and the jump is not taken as a level set by hand. A DDC monitor counts as having no control after 3
  reads in a row fail, and only if it never answered one (one that did is showing another computer) and, when it
  accepts writes without reporting its level, only once its writes fail too. On the Mac the same rule lets
  a monitor with `m1ddc` installed but no DDC answer fall back to software. That decision is kept (on both apps) until a
  DDC read works again, HDR changes, or the config no longer asks for it; a reload with the same entry keeps it. Settings shows the box
  on both apps once the monitor has failed those reads.
- **The floor differs a little on Windows.** Windows refuses a ramp that darkens the picture by much more than half, so
  there the scale usually bottoms out near 22 % of the light instead of 10 % (unless the `GdiIcmGammaRange` policy below is
  set). Daylit steps straight to the next depth Windows takes, with no flash of full light, and logs it; macOS goes to 10 %.
- **Other programs.** If a profile loader or night shift replaces the colour table, Daylit takes the new table as the
  display's original once and dims on top of it (logged). If it changes again within 10 minutes, Daylit stops dimming that
  display until a display change or config reload, rather than fight, and says so in the log.
- **macOS and Windows** use the same table and ramp as [Dim below minimum](#dim-below-minimum): the curve in force is saved
  and put back on quit, on a display change or wake (then dimmed again), when the switch is turned off, and
  on Windows after a crash from `gamma.json`. Windows may refuse a ramp this dark (see above): Daylit then
  goes to 78 % depth (about 22 % of the light) and then 5 less each time, logging each step, and the scale shrinks to what it took.
- A level set by hand is kept at its distance from the automatic one, as with any monitor. After a restart the
  picture is put back at the level last set (otherwise it would read as a change by hand).
- If another program replaces the colour table (a profile loader, night shift), Daylit notices at the next regular
  check, after a display change or wake, and sets its own again; if that fails the monitor shows its full picture.

## Evening warmth

Blue light in the evening keeps some people awake. `"warmth": 60` in a monitor's entry (or the *Evening warmth* slider under
*More* in Settings → Brightness, far left is Off, with an *Only after sunset* switch once it is above 0) makes the picture
warmer after sunset and back to normal through dawn. Without the key nothing changes and Daylit never touches that monitor's
colour table.

- **The strength.** 0–100 (above 100 is refused). 100 is the full warm white point: red untouched, green at 75 % and blue at
  54 %, about 3400 K against a 6500 K screen. 50 is half way there (green 87.5 %, blue 77 %). Each channel of the display's colour
  table is multiplied by its own factor, so it is a tint, not a dimming.
- **It follows the sun, and only the sun.** The amount is 0 in daylight, rises smoothly (an ease in and out) as the sun's
  elevation falls from 4° to −8° and stays at the full strength below that; with `"warmthNightOnly": true` it waits until the sun
  has set (0° to −12°). Then it falls back the same way at dawn. The blind and the room lights, which move the brightness, do not
  move the warmth. The sun comes from `location` (the same sun as the brightness), or, with no location, from the last Home
  Assistant answer less than an hour old; with neither the warmth stays where it is.
- **It glides.** A change in the target (a start, a wake, a reload, HDR going off) takes up to two minutes for the whole range,
  and the sun's own change is far slower than that. Warmth runs by itself, also with no source, paused on battery and with
  Automatic off.
- **With dimming.** *Dim below minimum* and *Software brightness* share the display's colour table with the warmth: one
  write holds the dim factor times each channel's warmth, so the two do not undo each other. On Windows, a ramp that is too dark is
  refused (see [Dim below minimum](#dim-below-minimum)); Daylit then eases the warmth back by quarters until the ramp is taken, so the
  dimming wins.
- **HDR.** Colour tables do nothing in HDR, so there the warmth is off and the table goes back (the log says so); it glides in
  again when HDR is off. Windows uses its HDR state from the last display check; macOS uses the screen's extended-range
  headroom, as for dimming.
- **Duplicate mode (Windows).** Two monitors that show the same picture share one screen name, so one ramp: warmth is off for both
  while they do (a tint would reach the one that opted out), as the colour settings are.
- **A refused write.** If the display refuses the warmth, it is tried again a minute later; sunrise still clears a warmth that stayed on.
  Windows does not install warmth when it cannot save the copy of the original ramp (`gamma.json`), because a hard kill would then
  leave the tint with nothing to put back; after a hard kill the ramp comes back at the next start.
- **Restored** on quit, at every exit that Daylit can see, and, like dimming, by the system when the process ends (macOS), and from the saved copy at
  the next start after a crash (Windows). A display change or a wake puts the warmth back at the point the glide was.
- **Colour profile.** A colour profile Daylit sets (Settings → *Color profile*, [details](#color-profile-and-color-preset)) resets the
  colour table. Daylit checks the table right after it changes a profile; a table that is not the one it wrote is taken as the
  profile's, and the warmth and dimming go on top, without counting as another program's interference.
- **One at a time with the system's night mode.** macOS Night Shift and Windows Night light also change the colour table. Use one of them for a monitor, not both: turn the system's off for that monitor (Night Shift: System
  Settings → Displays → Night Shift → Schedule *Off*; Night light: Settings → System → Display → Night light off), or leave
  `warmth` unset. If another program replaces the table, Daylit takes the new table as the original once and puts its warmth on top; if
  it changes again within 10 minutes Daylit stops changing that display until a display change or reload (the log says so).

## Light and dark mode

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/settings-appearance-dark.png"><img src="../mac/Tests/Snapshots/settings-appearance-light.png" width="440" alt="Settings, Appearance pane: light and dark mode from daylight on macOS"></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="../windows/tests/Snapshots/settings-appearance-dark.png"><img src="../windows/tests/Snapshots/settings-appearance-light.png" width="440" alt="Settings, Appearance pane: light and dark mode from daylight on Windows"></picture>
</p>

Optional, with the sun or Home Assistant source: on by default on Windows, off by default on macOS.
Light mode when daylight comes in (sun above 4°, and with Home Assistant the blind at least 55 %
open) or when the room lights are bright and white; dark otherwise, including night with dim or
orange lights. Each condition has a gap between its on and off thresholds so it does not flip back
and forth, and a manual switch stays until the automatic decision next changes. After a start, a
config reload or turning the feature on, a reading inside a gap keeps the mode the computer already
shows; only a reading past a threshold switches it.

- Windows: it switches the apps theme (`AppsUseLightTheme`) only. The taskbar and Start theme
  (`SystemUsesLightTheme`) stays as you set it in Settings → Personalization → Colors. Daylit's own
  "is it dark now" check reads `AppsUseLightTheme` as well. If the wallpaper is one of Windows 11's
  stock light/dark pair, it is swapped too; a custom wallpaper is never touched.
- macOS: it switches the system appearance through System Events, so the first switch asks for the
  Automation permission.

Both apps: turn it on in Settings → *Appearance* (or the gear menu → *Light or Dark Mode from
Daylight*); the gear menu also has a manual *Switch to light/dark mode*. The Appearance pane sets
when it switches, and with Home Assistant *Count the blind and the room lights* can be turned off to
follow the sun only.

## Tuning

Every number behind the rules can be changed in the config file's optional `tuning` block. The
Settings window has the ones people change: when the screens brighten (*Automatic*, [the brightness chart](#when-the-screens-brighten)) and when light and dark mode switch (*Appearance*); the `timing` keys are file only. A missing key keeps the value below; values that make no
sense (night above day, a dark edge above its light edge) are refused with the key's name.

| Key | Default | What it does |
|---|---|---|
| `brightness.sunNight` | -3 | sun elevation (°) at or below which the night level applies |
| `brightness.sunDay` | 12 | elevation from which the full daytime level applies |
| `brightness.lightsBoost` | 5 | room lights on at dusk keep the monitor this many points above night (monitors without a `nightLights` level) |
| `brightness.lightsBoostSunBelow` | 1.5 | …while the sun is below this elevation |
| `brightness.cloudyDaylight` | 35 | with a daylight sensor: the most daylight counts (%) under a fully overcast sky |
| `theme.lightSunAbove` / `darkSunBelow` | 4 / 1 | light mode above, dark below (in between, no change) |
| `theme.lightBlindAbove` / `darkBlindBelow` | 55 / 35 | blind open (%) needed for light mode / dark at or below |
| `theme.whiteLightsAbove` / `whiteLightsBelow` | 78.4 / 66.6 | lights this bright (%) and white count as daylight / stop counting (HA brightness 200 / 170 of 255) |
| `theme.whiteSaturationMax` / `warmSaturationMin` | 35 / 45 | colour saturation for "white" / "warm" (0 white … 100 deep colour) |
| `theme.room` | true | false: light/dark follows the sun only |
| `timing.pollSeconds` / `batteryPollSeconds` | 30 / 120 | how often automatic mode checks (5 minutes while [push updates](#push-updates-from-home-assistant) are connected) |
| `timing.idleSeconds` | 300 | no input this long: another computer may be using the monitors |
| `timing.haFallbackSeconds` | 60 | Home Assistant down this long: the sun takes over |
| `timing.manualKeepHours` | 12 | hand-set levels survive a restart this long |

An idle computer, or one paused on battery, leaves the appearance alone.

## Push updates from Home Assistant

On by default when the source is Home Assistant. Settings → Home Assistant → Updates shows what it is doing
right now, for example *Live updates: connected — the screens follow Home Assistant within about a second.*,
*Live updates: reconnecting — checking every 30 seconds meanwhile.* or *Live updates need a token.* There is no
switch. If your proxy does not pass WebSockets, set `push: false` in the config file (Settings keeps the key as
you wrote it, and the line then says the updates are off in the config file and how often Daylit checks):

```json
"homeAssistant": {
  "url": "http://homeassistant.local:8123",
  "push": false
}
```

- **What it does.** Daylit keeps a WebSocket open to Home Assistant (`/api/websocket`, with the same
  token) and follows only the entities it reads: the blind, the lights, `autoSwitch`, the sun, the
  daylight sensor and each monitor's helpers. When one changes, the screens follow within about 2
  seconds instead of at the next check. The socket only says *when* to check; the check itself is the
  same as without it.
- **A burst of changes** runs one check: each new change waits 1 more second, but never more than 3
  seconds after the first.
- **The daylight sensor** moves the screens at most once a minute on its own (once per
  `batteryPollSeconds` on battery, if longer), because it can report every few seconds.
- **Checks still run** as a safety net: every 5 minutes while the connection is up (or your
  `timing.pollSeconds` / `batteryPollSeconds` if longer), and at the usual 30 seconds / 2 minutes while
  it is down.
- **When it is closed.** While the source is not Home Assistant, *Automatic* is off, the computer is
  paused on battery, or no external monitor is connected. Each change opens or closes it. With
  *Automatic* off the socket is closed, so turning it on again (also from Home Assistant) is picked up
  by the normal check, which reopens the socket.
- **Reconnecting.** After a drop it tries again after 2, 5 and 15 seconds, then every minute. It also
  reconnects after sleep and when the network changes, and it sends a ping every minute (every 2
  minutes on battery): no answer within 10 seconds counts as a drop, and so does no reply to the login
  within 10 seconds of connecting, or no answer to the subscription within 10 seconds of logging in.
- **A rejected token** stops it until you save a new token (Settings → Home Assistant → *Token…*) or the config changes; the panel says so.
- **The log** shows `push: connected (N entities)`, `push: lost (<reason>), retrying in Ns` (once, then
  every 10 minutes while it keeps failing), `push: reconnecting (wake)` or `(network change)`,
  `push: token rejected (<reason>), not retrying until the token or config changes`,
  `push: no token stored, waiting for one` and `push: off`. The token is never logged.
- **Behind a reverse proxy,** the proxy must pass WebSockets on `/api/websocket` (Home Assistant's own
  app needs that too).
- `--check-config` shows `"push": true` (or `false` when turned off) in its `homeAssistant` block.

- **Measuring it.** On battery, compare an hour with `push` on and an hour with it off: Activity
  Monitor's *Energy Impact* for Daylit, or `top -pid <Daylit pid> -stats pid,power` in Terminal (Windows:
  Task Manager's *Power usage* column). To time a change, switch a light or blind in Home Assistant and
  compare the time with the next `auto:` line in the log.

To stop it, turn the switch off or set the key to `false`. Without the key, or with `true`, it is on.

## Updates

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/settings-general-dark.png"><img src="../mac/Tests/Snapshots/settings-general-light.png" width="440" alt="Settings, General pane: battery, login, iCloud and update checks on macOS"></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="../windows/tests/Snapshots/settings-general-dark.png"><img src="../windows/tests/Snapshots/settings-general-light.png" width="440" alt="Settings, General pane: battery, login, iCloud and update checks on Windows"></picture>
</p>

Daylit does not update itself; it tells you when a new version is out.

**Which version you have:** Settings → General → *About* shows it ("Daylit 1.9.0", or "Daylit (local build)" for a
build from source) with a link to that version's release notes; `Daylit --version` prints the same line. On macOS, while a
Daylit window is open, the menu bar also has the Daylit menu with **About Daylit**.

- **What is sent.** A minute after start and then once a day, one request to
  `https://api.github.com/repos/Nachox07/daylit/releases?per_page=20`, GitHub's public list of releases.
  Nothing about you or your setup goes with it: the User-Agent is `Daylit/<version>`, and there are no
  cookies. Drafts and prereleases are skipped. A build from source (version `0.0.0`) never checks.
- **The line.** With a newer version the panel shows "Daylit X.Y.Z is available" with **Download** (opens
  the release page), **What's new** and **Not now**. What's new lists the changes of every release newer
  than yours, newest first, so skipping versions shows everything (the first 8, then "and N more"); they
  come from each release's *What's Changed* notes, shown as plain text. A Mac app installed with Homebrew
  shows `brew upgrade --cask daylit` and **Copy Command** instead of Download.
- **Not now** hides that version on this computer until a newer one comes out.
- **Check for updates…** in the gear menu (on Windows also the tray menu) checks right away and says
  "You're up to date", or shows the line, even for a version put off with Not now.
- **Turning it off.** Settings → General → *Automatically check for updates*, or `"checkUpdates": false` in the
  config: no automatic request and no line. Check for updates… still works.
- **When it fails** (offline, GitHub's rate limit), nothing shows in the panel; the log gets an
  `update: check failed` line, once and then every 10 minutes while it keeps failing, and Daylit tries
  again within the hour.

### Checking a download

Every release after 1.8.0 has a `SHA256SUMS` file next to the zips, written by the release workflow from
the zips it built. Download it into the same folder as the zip, then:

```sh
shasum -a 256 -c SHA256SUMS --ignore-missing      # macOS / Linux: "Daylit-mac-….zip: OK"
```

```powershell
Get-FileHash Daylit-windows-*.zip                 # Windows: compare the hash with the line in SHA256SUMS
```

The same hashes are in the release notes, and Homebrew and winget check theirs on install. The macOS app
is also always signed with the same Daylit certificate: `codesign -dv Daylit.app` shows its name
(today `Authority=Daylit Signing`). Neither replaces Apple notarization or a Windows code signature, which
Daylit does not have; building from source is the way to trust only what you have read.

## Resolution, sharp text and refresh rate (macOS)

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/settings-resolution-dark.png"><img src="../mac/Tests/Snapshots/settings-resolution-light.png" width="440" alt="Settings, Resolution pane on macOS"></picture>
</p>

Settings → *Resolution* has, for each external monitor: a slider over the sizes macOS offers for it
(*Looks like 2560 × 1440*), a *Sharp text* switch for double-density modes, and
the refresh rates that size offers. The slider applies when you let go.
VoiceOver reads the monitor name and the selected size in points.

- Every change starts as a trial: it is applied for Daylit only, so macOS puts the old mode back by itself
  if Daylit quits or crashes. The pane shows *Keep* and *Go Back*; with no answer in 15 seconds the screen
  goes back on its own (the case of a mode that leaves no picture), also while the menu is open or the slider
  is held. Going back is for Daylit only, so it never changes the saved setting; *Keep* saves it, and
  *Undo Last Change* steps back through the kept ones (10 per monitor, until Daylit quits). Only one monitor
  can wait for *Keep* at a time, because keeping one saves the whole layout. If a monitor drops out during
  the countdown, the trial goes on; a revert that macOS refuses stays queued and is retried every second and at each screen change until it works, you choose something else on that monitor, or Daylit quits. If the monitor is gone the queued revert is dropped (the change was for Daylit only, so macOS restores it itself). A change is refused when the monitor's current mode is not one macOS lists, because it could not be undone. *Go Back*, not *Keep*, answers Return. Other monitors cannot change meanwhile. Going back and *Undo* only use the exact saved mode, never a near one.
- The *Sharp text* switch shows the current density. It is disabled when macOS offers no usable mode
  at the other density. Set rotation in System Settings → Displays. The pane lists external monitors.
- Nothing is written to `config.json`; macOS remembers the mode itself.

The trial moves keyboard and VoiceOver focus to *Go Back*. Return goes back; to keep, Tab to Keep and press Space.
VoiceOver announces the trial and gives a warning near five seconds.

## Display layouts and turning a display off (macOS)

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/settings-screens-dark.png"><img src="../mac/Tests/Snapshots/settings-screens-light.png" width="440" alt="Settings, Screens pane: Mirror and Turn Off (Keep USB) per screen"></picture>
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/settings-layouts-dark.png"><img src="../mac/Tests/Snapshots/settings-layouts-light.png" width="440" alt="Settings, Layouts pane: saved screen arrangements"></picture>
</p>

Settings → *Layouts* saves the arrangement of your screens under a name and puts it back later (Settings → *Screens*, next to it, turns a screen off or mirrors it). A layout
holds, for every connected screen: which one is main, where each sits, what mirrors what, and its
resolution, sharp text and refresh rate. Screens are told apart by their macOS display ID, so a layout
stays right when cables move. It is kept on this Mac in `~/Library/Application Support/Daylit/layouts.json`
(not in `config.json`, not in iCloud). There are at most 20, and saving under an existing name replaces it.

- A layout applies only when it can be applied in full: every screen in it is connected, every connected
  screen is in it, each screen still lists the exact saved mode, the mirrors make sense, one unmirrored
  screen is main, every independent screen has its saved orientation, no two screens overlap (rotated screens are measured as they sit) and every screen touches another. Otherwise the pane says why and **nothing changes**. The
  change itself is one CoreGraphics configuration; a refusal at any step cancels all of it.
- Applying works like a resolution change: it is applied for Daylit only, the pane shows *Keep* and
  *Go Back* with the same VoiceOver announcements. Return goes back; to keep, Tab to Keep and press Space. With no answer in 15 seconds the screens go back to how they were. *Keep* closes the trial before saving, so it cannot revert mid-save; after applying, Daylit reads the screens back, and if macOS moved any, *Keep* saves what it did. If the screens change again during the countdown (a move in System Settings, a plug), *Keep* is refused and everything goes back. A screen whose original resolution is not listed is never unmirrored or put back at the wrong one: it stays turned off, or the rollback stays pending, and Daylit tries again. If a monitor is plugged or unplugged during the trial, the screens still connected are put back and the pane says the rest stays until Daylit quits. macOS also undoes it
  if Daylit quits or crashes before you keep it. *Keep* saves it for good. Layouts and resolution changes
  wait for each other, and a layout is not applied while TV mode is on.
- *Mirror* (per screen, in the same pane; it used to be called *Turn Off*) mirrors that screen into the main one. This is public
  macOS API and fully reversible, but it is not a power-off: the monitor stays lit and shows a copy of the
  main screen, while windows and the pointer leave it and it stops being a desktop (and a monitor Daylit
  dims). It is for Daylit only, so every turned-off screen comes back when Daylit quits or crashes, with
  *Turn On* (which restores its own and the main screen's resolution and its place; if the main screen changed meanwhile it goes at the right of the rightmost screen), or when it is unplugged. Daylit watches screen changes for as long as a screen is turned off, with or without the pane open. Resolution changes and TV mode wait while a screen is turned off or a layout waits for *Keep*, and the other way round. The main screen and the last active screen cannot be mirrored away, nor
  a screen another one mirrors, nor the built-in screen from here. While a screen is turned off, saving or
  applying a layout is refused, so a layout never keeps a screen Daylit turned off.
- *Turn Off (Keep USB)* sits next to *Mirror* in the same pane: it takes the screen out of the desktop with a private macOS
  call so the monitor goes to standby with its USB hub on ([details](#turning-a-monitors-picture-off-and-keeping-its-usb-on)).

## Audio devices

macOS and Windows do not always pick a usable microphone or speaker. A virtual input such as a mixer app's stays listed after its USB
hardware loses power, so a silent input stays selected; the built-in microphone is cut in hardware with the lid closed; and using a
Bluetooth headphone's mic drops its playback to the low-quality call codec. `audio` holds two independent ordered lists, and Daylit
makes the first eligible entry of each the default input or output.

```json
"audio": {
  "inputs": [
    { "name": "Desk mic", "match": "=Studio Mixer Stream", "when": { "usb": ["1234:5678"] } },
    { "match": "=MacBook Pro Microphone" }
  ],
  "outputs": [
    { "match": "Headphones" },
    { "match": "=MacBook Pro Speakers" }
  ]
}
```

- Each entry names a device with `match` (the rule of a monitor's: part of the name, any case; starting with `=` the whole name) or with its exact `uid`
  (`--mic` shows the uids). `name` is only a label for the log and `--mic`. A `match` that fits two devices is skipped, with a line in
  the log and in `--mic`: use `=Name` or a `uid`.
- `when` (optional; every condition given must hold): `usb` (any of these USB vendor:product IDs is attached), `usbAll` (all of them),
  `usbAbsent` (none of them), `input` or `output` (a device matching this name is present, say to use a noise filter only while the
  headset is connected), `lid` (`"open"` or `"closed"`) and `host` (this computer's name, any case: on macOS as System Settings shows it, on Windows as the `hostname`
  command prints it; one iCloud config can then serve several Macs). An unknown key in `audio`, an entry or `when` is a problem in `--check-config`.
- Eligible means: the device is live in that direction (on macOS with channels and one it lets be the default; on Windows an enabled, connected endpoint), its conditions hold (an `input` or `output` condition needs a different device), and it is not the built-in microphone
  with the lid closed. Virtual and aggregate devices count when an entry names them. With no eligible entry Daylit leaves the default alone.
- **Bluetooth:** list Bluetooth headphones under `outputs` and leave them out of `inputs`, or put them below a wired mic. Using
  their mic puts them into the call codec, and playback gets worse too.

Daylit looks at a list again at start, after a config change and after wake, and otherwise only when something that list depends on
changed: a device of its direction came or went, a USB device it names attached or left, the lid or the computer's name it uses
changed. Plugging in an unrelated USB device does nothing, so a choice you made in Sound settings stays. It decides one second after the
last event, and never later than 8 s after the first event of a burst, however often a device flaps. On macOS, the devices of your USB Power group
do not count as attached while Daylit knows that group is off (macOS keeps listing a powered-off device; Daylit re-reads the state every 30 s
and after each switch, `--usb` included). A device powered off by something else and still listed by macOS may count as attached. If the
default changes by itself while a decision is waiting (you or another app picked a device that was already there), that decision is dropped
and stays dropped until something the list depends on changes again; a newly connected device that macOS selected does not count as a
choice, and the list wins. A default device that dies makes Daylit look again. Daylit's own write starts nothing. It sets a default only
when the pick differs, and writes one log line (`audio: input A → B (why)`) per change, none otherwise. A mistake in the `audio` block (a wrong type, an unknown key) turns only the audio feature off and
is reported by `--check-config`; the rest of the config keeps working.

`Daylit --mic` (Windows: `Daylit.exe --mic | Out-String`) is a dry run of both lists: the devices, each entry with the device it found and whether it is eligible (and why not), and
the device Daylit would pick. It changes nothing, runs no other program, and works without Daylit running (on macOS it cannot tell that a USB group is off).

**Settings → Audio** (macOS and Windows) edits the two lists without touching the file by hand. Each row shows the entry, the device it names now and
whether Daylit would use it (*In use*: the first usable entry; *Ready*; or *Skipped* with the same reason `--mic` gives). *Add a device…*
lists the devices connected now and adds one as `match: "=<its exact name>"`; the arrow buttons move an entry and the minus button
removes it. Each entry has one optional prerequisite, *Only while this USB device is connected*, a picker of the USB devices attached now
that writes the `usb` condition. On Windows, when two connected devices of a list have the same name, *Add a device…* writes the chosen
one's `uid` instead (with its name as the label), and the block's `communications` lists are not shown: one line says they are set in the
config file. Anything else (`uid`, `usbAll`, `usbAbsent`, `input`, `output`, `lid`, `host`, `name`, several IDs in `usb`) is listed
as set in the config file and stays exactly as written when you save. Like the other pages, edits wait for Save (they count as unsaved
changes when you close the window, and Save asks about a list the file changed meanwhile); a list left empty is removed from the file, which
switches that direction off. Saving a file that has comments is refused, as for USB Power: edit it with Open Config File.

### On Windows

The same `inputs` and `outputs`, rules, reasons, log lines and Settings → Audio page, with these differences.

- **Roles.** Windows has three defaults in each direction. `inputs` and `outputs` set the *Default device* (the console and multimedia
  roles). The *Default communication device*, which calls use, is left alone unless you add `audio.communications` with its own lists,
  in the same entry shape. macOS ignores that block and everything in it.

```json
"audio": {
  "inputs": [ { "match": "Example USB Mic" }, { "match": "=Microphone (Example Mixer)" } ],
  "communications": {
    "inputs": [ { "match": "Example Headset" } ]
  }
}
```

- **Names.** Windows names a device "form (device)", and the form is in your language: `Speakers (Example Headset)` in English,
  `Altavoces (Example Headset)` in Spanish. `match` with the part inside (`Example Headset`) works in any language; `=` needs the whole
  localized name; `uid` is exact and is the endpoint ID that `--mic` shows. The same device name can be both an input and an output.
- **Built-in microphone.** Windows does not say which microphone is built in. Daylit counts any microphone on the computer's own sound
  hardware (HD Audio, Intel or SoundWire), so one plugged into the computer's own jack is skipped with the lid closed too. A built-in microphone that
  Windows lists as USB is not skipped: give its entry `"when": { "lid": "open" }`. A computer without a lid counts as open.
- **USB.** `usb`, `usbAll` and `usbAbsent` look at every USB device attached, audio or not; if Windows cannot list
  them, every entry with one of these conditions is skipped (the log and `--mic` say so). No administrator rights are needed.
- **Setting the default is not an official Windows feature.** Daylit uses the undocumented interface other tools use (`IPolicyConfig`),
  so a Windows update could break it. Daylit then leaves the device alone and writes one line in the log; `--mic` shows `canSetDefault`
  (whether the interface loads; a dry run never calls it). If Windows takes one role and not the other, that is logged and not retried.
- **A default that goes away.** When the default device is unplugged or switched off, Windows picks another by itself; that is not a
  choice of yours, and the list decides.

## TV mode for streaming (macOS)

For streaming the Mac to a 16:9 TV (for example with Sunshine) when its monitor is not 16:9.
Two prep commands in the streaming host turn it on before a stream and off after it:

```sh
~/Applications/Daylit.app/Contents/MacOS/Daylit --tv on     # before the stream
~/Applications/Daylit.app/Contents/MacOS/Daylit --tv off    # after it
~/Applications/Daylit.app/Contents/MacOS/Daylit --tv status # prints on or off
```

- `on` starts Daylit if it is not running, then adds a virtual screen named "Daylit TV" (1920x1080,
  HiDPI, 60 Hz unless the `tv` block below says otherwise), makes it the main screen and mirrors the
  physical screens onto it. Extra virtual screens stay unmirrored. The monitors go to brightness 0 first (or the
  `dim` level), and automatic brightness pauses (the panel says *TV mode*). Daylit stops startup
  before mirroring if it cannot confirm a monitor's original brightness or dim it. The command answers
  within 10 seconds. On timeout it asks Daylit to undo the session started by that request.
- `off` restores the layout and each screen's resolution, HiDPI setting and refresh rate. If a mode is
  temporarily unavailable, Daylit keeps the layout and retries on screen changes. The command reports when
  recovery is still pending. Daylit keeps each saved hardware brightness level until the monitor accepts the
  restore write, including after a reconnect, wake or restart. Automatic brightness resumes for each monitor
  once its level is restored.
- Finish any resolution or layout trial, including its rollback, before turning on TV mode. Resolution
  and layout trials wait until TV mode has finished restoring the screens.
- TV mode also ends by itself when the program that ran `on` exits (the streaming host, found by
  skipping the shells above the command), when the virtual screen goes away, or from the gear menu
  (*Turn Off TV Mode*). The same menu item says *Turn On TV Mode* while it is off: that starts TV mode
  with no program to watch, so it ends only from the menu, `--tv off` or the screen going away. If Daylit itself quits, macOS puts the screens back on its own, and Daylit
  puts the monitors' levels back the next time it starts.
- A client that disconnects without quitting the app keeps Sunshine's session open, and Sunshine runs
  no undo command. So while TV mode is on, Daylit follows the `sunshine.log` that host has open (from its
  end, woken by file changes, no polling): `CLIENT DISCONNECTED` starts a 90-second countdown (`grace`), a
  reconnect cancels it, and with no client by then TV mode ends. Sunshine still holds the session, and a
  resume runs no prep command, so Daylit keeps following the log (only while Sunshine runs, until the app
  is quit) and turns TV mode back on when the session resumes.
- While on, the hotkeys cannot reach the mirrored monitors: they are not screens of their own.
- It uses an undocumented macOS feature (`CGVirtualDisplay`, the one virtual-display apps use). On a
  macOS without it, `on` fails with "this macOS has no virtual screen support" and changes nothing.
- Sunshine needs version 2026.1202 or later: older versions lose the pointer on a virtual screen
  whose display id changes on each connect.
- Any program running as you can turn TV mode on or off, the same way it could run the command.

### Changing the screen, the dimming and the grace time

An optional `tv` block in `config.json` (macOS only; Windows ignores it) changes what TV mode does. Every
key is optional and the defaults are what TV mode always did. Settings → Virtual Screens & TV Mode edits the same
values.

| key | meaning | default | allowed |
|---|---|---|---|
| `width`, `height` | the screen's size in points | 1920, 1080 | whole numbers, 640–3840 and 480–2160 |
| `refresh` | refresh rate in Hz | 60 | 24–240 |
| `hiDPI` | twice the pixels in each direction | `true` | `true` or `false` |
| `dim` | the level the monitors get while TV mode is on | 0 | 0–100 |
| `grace` | seconds with no streaming client before TV mode ends | 90 | 10–3600 |

```json
{ "tv": { "width": 2560, "height": 1440, "refresh": 120, "dim": 10 } }
```

The pixels (twice the points with `hiDPI`) stay within 7680x4320. A value outside its range is reported by
`--check-config` under `problems`, and that key alone uses its default; the others still apply. A change
to the config applies the next time TV mode turns on, not while it is on. Not every size is one the
streaming client or the TV can show: if `--tv on` fails with "no ... mode", pick a size the TV supports.

## Extra screens and picture in picture (macOS)

<p align="center">
  <picture><source media="(prefers-color-scheme: dark)" srcset="../mac/Tests/Snapshots/settings-virtual-dark.png"><img src="../mac/Tests/Snapshots/settings-virtual-light.png" width="440" alt="Settings, Virtual Screens & TV Mode pane on macOS"></picture>
</p>

Two pages of Settings do this. Gear menu → *Screens…* opens Settings → Screens, which shows any screen in a window; Settings → Virtual Screens & TV Mode makes the virtual screens. Both are built on the virtual screen code TV mode uses.

**Virtual screens.** Pick a width and height in points (320x240 up to 7680x4320; with HiDPI the pixels are
doubled, so up to 3840x2160 points), a refresh rate (24–240 Hz) and whether to double the pixels for sharp text, then
*Add Virtual Screen*. It appears in System Settings → Displays like a monitor named "Daylit Screen 1", ready for
screen sharing, a recording or a Mac with no monitor attached. Up to four at a time. **They vanish when
Daylit quits** (that is how macOS virtual screens work) and Daylit does not bring them back, so the window says so.
Virtual screens get no brightness slider.

The command line asks the running app (starting it for `add`), like `--tv`:

```sh
~/Applications/Daylit.app/Contents/MacOS/Daylit --screen add 1920x1080 --hidpi --refresh 60 [--force]
~/Applications/Daylit.app/Contents/MacOS/Daylit --screen list      # number, name, size, display id; or "No virtual screens."
~/Applications/Daylit.app/Contents/MacOS/Daylit --screen remove 1
```

With no physical display online, `add` refuses with "No monitor is plugged in. macOS may keep
this screen until you restart, even after you remove it or quit Daylit." and exit 1 unless you pass `--force`; Settings → Virtual Screens & TV Mode
asks the same with *Add Anyway* / *Cancel*. With a monitor attached nothing changes. Daylit tells a real monitor from a virtual one
by the vendor and model it reports. The macOS placeholder and Daylit's virtual screens do not count as monitors.
A monitor without EDID data can trigger the warning too. `--force` or *Add Anyway* gets past it.

`add` prints the new screen's line and exits 1 with the reason if macOS refuses (size out of range, no virtual
screen support, the screen did not come up). Starting Daylit has its own wait; after that it waits up to 15 seconds for the
answer. Each command carries one request id and Daylit ignores an id it has seen, so a repeated request never makes a
second screen; if the command gave up, the screen may still exist (`--screen list`, and the log says so). While TV mode
is on, `add` and `remove` (and the buttons in Settings → Virtual Screens & TV Mode) are refused with a message: TV mode owns the arrangement, and it
does not mirror the extra screens.

The command line reads Daylit's answer from a file, not from the notification (any program can post one): Daylit writes
it to `~/Library/Application Support/Daylit/answers/<request id>.json` (folder 0700, file 0600) and the command refuses a file that is
not its own user's or is readable by others. This also applies to `--tv`. The threat model is other users and careless
programs; a program running as you can already do whatever the command can.

**Ending, and a Mac with no monitor.** Quitting Daylit, or ending it with `kill` (SIGTERM, SIGINT or SIGHUP, which Daylit turns
into a normal quit), releases every screen and waits a moment until macOS has removed it. A force kill (`kill -9`) or a crash
cannot do that: macOS drops the screens when the process dies, except, as live tests found, on a Mac with no monitor attached
(macOS shows a placeholder "Display 1" until a virtual screen exists): there every virtual screen stayed online after its
owner exited or released it, also for a bare test program that uses none of Daylit's code. The log then says "STILL ONLINE"
after a release (and "offline after the release" when it worked). Daylit
cannot remove a screen it no longer owns, and a new screen picks a serial number the leftover one does not hold (a failed
creation is logged with the settings tried and the reason macOS gave); if the log (`~/Library/Logs/Daylit/daylit.log`) says at start that displays "from an
earlier Daylit are still online", log out or restart the Mac. On such a Mac, a virtual screen can become the only real display,
so keep one around only while you need it. Virtual screens never get a brightness slider and are not listed by `--list-monitors`.

**A screen in a window.** *Open in Window* next to any screen shows it live in a resizable window that stays above
other windows. It uses ScreenCaptureKit, so macOS needs the **Screen Recording** permission: Daylit explains this and
asks only when you open the first window. After you allow it in System Settings → Privacy & Security → Screen
Recording, open the window again (macOS may ask you to quit and reopen Daylit first). Daylit leaves all its own
windows out of the picture, including windows opened during capture. Frames are never saved or sent anywhere.

Nothing runs while there is no virtual screen and no window: no timers, no capture. Closing a window stops its
capture; removing a screen closes the windows showing it.

## Permissions (macOS)

| Permission | Asked when | Needed for |
|---|---|---|
| Accessibility | when you press *Allow Brightness Keys…* (panel or Settings → Keyboard Shortcuts), never at launch | the keyboard's brightness keys only; `⌃⌥⌘↑/↓`, sliders and everything else work without it |
| Local Network | first contact with Home Assistant | reaching Home Assistant on your network |
| Automation (System Events) | first light/dark switch | light/dark mode |
| Screen Recording | opening a screen in a window (Settings → Screens) | the live picture in the window; nothing else records |

All of them are in System Settings → Privacy & Security. Without Local Network access Daylit cannot
reach Home Assistant; it holds the current levels for a minute, then uses the sun if a location is
set.

## Troubleshooting

- **A monitor shows "no brightness control".** Turn on DDC/CI in the monitor's own menu, and try
  another cable or port: some docks and adapters block DDC. On Apple-silicon Macs, `brew install m1ddc` if it is
  missing. m1ddc does not support Intel Macs; there only monitors that accept macOS's own
  brightness control work. If the panel says "ddcTool ignored", the `ddcTool` in `config.json` is not Homebrew's `m1ddc`: remove it or point it at `/opt/homebrew/bin/m1ddc`.
- **A monitor says "doesn't report its brightness".** Some monitors accept DDC changes but never
  answer reads. Move its slider once: if the monitor reacts, Daylit keeps it as write-only (the
  slider shows the last level sent, and automatic mode drives it). If it refuses, check DDC/CI in
  its menu.
- **Nothing changes automatically.** Check the *Automatic* switch and the status line under it;
  `--check-config` explains config problems. A computer with no input for 5 minutes stops changing
  brightness on purpose (see *Two machines* in the README), and so does a laptop on battery with
  *Pause on battery* on.
- **Home Assistant unreachable after an update on macOS.** If the panel says "macOS is blocking
  Daylit from your local network" (the log says `home assistant: blocked by macOS Local Network
  permission`), macOS dropped the Local Network permission, which happens when an update changes
  the app's signature. Click *Open Settings* in the panel (or System Settings → Privacy & Security
  → Local Network), turn Daylit off and on again, then wait a few seconds. (On macOS 27.2 and later you can also
  remove Daylit from the list and relaunch it so macOS asks again; earlier versions have no remove
  button.) Releases signed with a stable certificate keep the Accessibility and Automation grants
  and are expected to keep this one too (maintainers: [release-signing.md](release-signing.md)).
- **Logs:** `~/Library/Logs/Daylit/daylit.log` (macOS) and `%LOCALAPPDATA%\Daylit\daylit.log`
  (Windows) record automatic changes, publishes, idle/back, battery pause, theme switches and Home
  Assistant errors. On macOS, Daylit sets mode `0700` on the log folder and `0600` on both log files.

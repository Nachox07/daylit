# TV mode for streaming (macOS only)

## Goal

Stream the Mac to a 16:9 TV (Sunshine, Moonlight-style clients) when its only monitor is not 16:9.
`Daylit --tv on` gives the Mac a 16:9 virtual screen, makes it the main screen, mirrors the physical
monitors onto it and dims them. `Daylit --tv off` puts everything back. A streaming host's "prep
command" calls the two.

It replaces a third-party virtual-display app for this one job, and fixes what that setup cannot do
for free: windows left on the physical monitor are invisible on the TV.

Hard requirement: **no cost when TV mode is off.** No timer, no watcher, no extra process.

Windows has nothing to do: streaming hosts there ship their own virtual display.

## Command line

- `Daylit --tv on` — start TV mode. Exits 0 once the virtual screen is up, mirrored and main, within
  10 s. Any failure undoes what was done and exits 1 with one line on stderr. Already on: exits 0.
- `Daylit --tv off` — stop it. Exits 0. App not running or mode already off: exits 0 (nothing to undo).
- `Daylit --tv status` — prints `on` or `off`, exits 0.
- It follows the existing `--flag` style of `Cli.swift`. A streaming host calls the binary in the app
  bundle, like `--list-monitors`.

## How it works

1. **The app holds the screen.** A virtual screen lives only as long as the process that made it. The
   menu-bar app makes and holds it, so the command line only sends a request.
   - `--tv on` with the app not running launches it (`NSWorkspace`, the same bundle) and waits for it.
   - Request and answer travel as distributed notifications, the way a second launch already asks the
     running app to open the panel. The request carries a random id; the app answers with that id and
     `ok` or an error line. No answer within the deadline: exit 1.
2. **The virtual screen.** Made with `CGVirtualDisplay` (an undocumented CoreGraphics class that
   virtual-display apps use).
   - Name "Daylit TV", one mode: 1920x1080 points, HiDPI (3840x2160 pixels), 60 Hz. No HDR.
   - The class is looked up at run time. Missing (a future macOS removed it): `--tv on` fails with
     "this macOS has no virtual screen support" and nothing changes.
   - A small Objective-C target declares the class, so Swift can call it without guessing at selectors.
3. **Main screen and mirror.** One display configuration transaction, applied **for this app only**
   (`CGCompleteDisplayConfiguration(.forAppOnly)`):
   - the virtual screen moves to origin (0, 0), which makes it the main screen;
   - each physical external monitor mirrors it (`CGConfigureDisplayMirrorOfDisplay`). Every window ends
     up on the screen that is streamed.
   - After applying, the app reads the virtual screen's mode back. Not 1920x1080 HiDPI: undo and fail.
   - "For this app only" means macOS undoes the mirror and the main-screen change by itself if Daylit
     quits or crashes, and the virtual screen disappears with the process.
4. **Brightness while on.** Automatic changes stop, the way they stop on battery, but without touching
   the user's Automatic switch. Each mirrored monitor is set to level 0 (the config has no per-monitor
   minimum; nobody watches it during a stream). Hotkeys cannot reach a mirrored monitor: it is not a
   screen of its own while mirrored.
   On `off`, automatic changes resume and the next tick writes the normal level.
5. **Off.** Each screen's mirroring and place from before `on` are put back (app-only again;
   `CGRestorePermanentDisplayConfiguration` only if macOS refuses), then the virtual screen is
   released. The levels from before the dimming are saved (also on disk, so a crash during TV mode
   still restores them on the next start) and written back by the next tick, also with no source;
   that write is treated like a wake, not a hand change. Then automatic work resumes.
6. **Ending during a start** (off, the host exiting, the screen going away) only records why; the start
   checks after each step, undoes itself and answers with the reason.

## Safety

- **The streaming host dies.** On `on`, the command line passes the process id of its nearest
  ancestor that is not a shell (`sh`, `bash`, `zsh`, `env`); for a prep command that is the streaming
  host. The app watches that process with a kernel exit event (no polling) and turns TV mode off when
  it exits. A watch it cannot set up (process already gone) fails `on`.
  - **A client leaves without quitting the app.** The host keeps its session and runs no undo, so the
    exit watch alone would leave TV mode on all night. While TV mode is on (and only then), the app
    follows the log the watched host has open for writing (`sunshine.log`, found among its open files),
    from its end, with a kernel file event: `CLIENT DISCONNECTED` or `[active sessions: 0]` starts a
    90 s countdown, `CLIENT CONNECTED` or a new session cancels it, and at 0 TV mode turns off. A short
    drop and reconnect survives. A moved or deleted log ends the log watch (the exit watch stays); no
    log found: the exit watch alone, logged.
  - **The client resumes later.** The host still holds the session and a resume runs no prep command. After
    a no-client end the exit watch and the log stay (nothing else runs): the host starting to set up a
    session (`Testing for available encoders`, before it picks the screen to capture) or `CLIENT CONNECTED`
    turns TV mode back on the same way as `on`. `Executing Undo Cmd` (the app was quit), the host exiting,
    `off` or a moved log end the wait.
- **Daylit quits or crashes.** macOS undoes the mirror and main screen; the virtual screen goes away.
  The saved levels are written back when Daylit starts again.
- **Screens change underneath.** A display change that removes the virtual screen turns TV mode off.
- **Sleep.** Nothing special. On wake the mode is still on; the host decides when to quit.
- **The panel** says "TV mode" under *Automatic* while it is on, and the gear menu gains
  *Turn Off TV Mode*: an escape that needs no terminal (a menu item, so the UI snapshots do not change).

## Code layout

- `mac/Sources/DaylitCore/TV.swift` — pure decisions, unit-tested: parse `--tv` arguments, pick the
  monitors to mirror and the one to give main back to from a list of screens, pick the watched ancestor
  from a process chain, the request/answer message format.
- `mac/Sources/Daylit/TVMode.swift` — the controller: virtual screen, display transaction, exit watch,
  brightness pause. `Model.swift` asks it whether TV mode is on before any automatic write.
- `mac/Sources/VirtualDisplay/` — a small Objective-C wrapper (`DLVirtualScreen`). The private classes
  come from `NSClassFromString`, so the app still launches on a macOS that removed them.
- `scripts/twins.json` — the new files as `macOnly`: Windows hosts bring their own virtual display.
- Commit waiver: `Parity: TVMode.swift — macOS only, no Windows counterpart`.

## Testing

- **Unit tests** (`swift test`) for everything in `TV.swift`.
- **Live on the Mac**, with the owner's go and never while a stream is running, because it takes over the screen:
  1. `--tv on`: `system_profiler SPDisplaysDataType` and `--list-monitors` show "Daylit TV" as main at
     1920x1080 with 3840x2160 pixels, the monitor mirrored, its brightness at the minimum.
  2. `--tv off`: the monitor is main again, unmirrored, brightness back to the normal level.
  3. Kill the process that called `on`: TV mode turns off within a second.
  4. Kill Daylit while on: the monitor comes back on its own.
  5. With the streaming host: launch the TV app from the client, check the host log captures the
     virtual screen at 3840x2160@60, the TV shows the desktop, the pointer moves, quitting restores.
- **Not tested before merge** unless the owner runs step 5: cursor behaviour under a mirror set, and
  whether the host keeps capturing the virtual screen rather than the mirrored monitor.

## Docs

- README → *How it works*: a short TV mode paragraph.
- docs/setup.md: "Stream the Mac to a TV" with the two prep commands, the host version that copes with
  a virtual screen whose id changes on each connect (Sunshine 2026.1202 or later), and the limits above.

## Out of scope

HDR, Windows (other resolutions, refresh rates, the dim level and the grace time became config keys in
the follow-up: see "Settings" below), switching the
physical monitor fully off (needs a second undocumented call and can leave no picture if restoring
fails).

## Settings (follow-up)

The values above are the defaults of an optional `tv` block in `config.json` (macOS only): `width`, `height`
(points, 640–3840 by 480–2160), `refresh` (24–240 Hz), `hiDPI` (default true), `dim` (0–100, the level the
monitors get, default 0) and `grace` (10–3600 s, default 90). The checks are pure code in `TV.swift`; a key
out of range is reported by `--check-config` and falls back to its own default. The values are read when TV mode
turns on, so a reload applies at the next `on`. The virtual screen's mode list is still `[2/3 size, full size]`
for any size, and the app switches to the wanted mode afterwards. The gear menu item toggles
(*Turn On TV Mode* starts it with no watched process); Settings → App has a *TV mode* section.

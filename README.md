<p align="center">
  <img src="docs/icon.png" width="128" alt="Live Wallpaper icon">
</p>

<h1 align="center">Live Wallpaper</h1>

<p align="center">
  Video and animated wallpapers for macOS, with desktop widgets and switchable profiles.<br>
  Native Swift app · offline except an optional update check · no accounts, no tracking.
</p>

---

## Features

### Live wallpapers
- Play **videos** (MP4, MOV, M4V), **animated GIFs** or **still images** from your Mac as the desktop background.
- Sits behind your desktop icons and windows; clicks pass straight through to the desktop.
- Works on every connected display and adjusts when displays are plugged in or removed.
- **Fill, Fit or Stretch** scaling, with sound muted by default.
- **Transitions** between wallpapers: cut, crossfade, fade through black, or crossfade with a slow zoom, from 0.5 to 4 seconds.
- **Playback speed** from ¼× (calm slow motion) to 1½×, for videos and GIFs.
- **Multiple displays:** the same wallpaper everywhere, a different one on each display, mirrored (every other display flipped), or one wallpaper spanning all displays.
- Sets a still frame as the macOS wallpaper, so Mission Control, new desktops and the login screen match (on by default; **Settings › Startup**).
- Starts at login (on by default; turn it off in **Settings › Startup**).

### Screensaver
- A **Live Wallpaper screensaver** is included and installed automatically. Turn it on with **Use as Screen Saver** in the menu bar menu or in **Settings › Screensaver**, or choose it in **System Settings › Screen Saver**.
- It plays your current playlist (or all wallpapers) as moving video, changing every minute with your transition and speed.
- macOS runs screensavers in a locked-down helper that can't read Downloads, Desktop or Documents, so the app shares the playlist through `~/Library/Application Support/LiveWallpaper/Screensaver/` using hard links, which take no extra disk space. Wallpapers on another drive can't be shared this way.
- macOS saves the screensaver choice per display and per Space. **Use as Screen Saver** sets it on all of them at once (it updates macOS's wallpaper settings file and restarts the wallpaper agent, keeping a copy of the original as `Index.plist.livewallpaper-backup`).
- The lock screen itself always shows the still desktop picture; macOS only lets its own Aerials move there. The screensaver starts on top of it after the idle time you set, or straight away from a Hot Corner.

### Library and playlists
- Library window with thumbnails. Add files or whole folders, or drag them in.
- **Playlists:** build them from wallpapers already in the app or straight from files on your Mac. With no playlist chosen, everything in the library plays.
- **Rotation** every 5 minutes up to daily, in order or shuffled, with Previous / Next buttons. It waits while a fullscreen app hides the desktop, so Mission Control never shows an out-of-date wallpaper.

### Saves battery automatically
Playback pauses on its own:
- on battery power
- in Low Power Mode
- when the Mac is running hot
- while a camera is in use (it only asks macOS whether a camera is on; it never opens the camera)
- when windows cover the desktop, at a threshold you choose (75% by default). Settings shows which apps are covering it right now and lets you ignore some, such as apps with a transparent full-screen window.
- while the screen is asleep or locked

### Desktop widgets
Frosted-glass widgets that float above the wallpaper and below your windows. Drag them anywhere. Click a widget to open what it shows: System opens Activity Monitor, Now Playing opens Spotify or Music, Clock opens the Clock app, Countdown opens its settings, and a custom widget opens its link or app. To resize one (60–200%), double-click it (or right-click → **Resize**): a box with a handle on each corner appears. Drag any handle and the widget grows or shrinks while the opposite corner stays put. Click ↺ next to the size to go back to 100%, and click anywhere else (or press Esc) when you're done. Right-click a widget for **Resize**, **Actual Size** and **Remove Widget** (it stays in the Widgets window, so you can turn it back on there).

| Widget | What it shows |
|---|---|
| Clock & Date | Large time and date, with an optional second time zone |
| To-Do | Quick tasks typed right on the desktop |
| Focus Timer | Pomodoro focus and break timer with a session count |
| System Stats | CPU, memory, disk and battery |
| Now Playing | Track info and controls for Spotify or Apple Music |
| App Launcher | Your favourite apps, one click to open |
| Countdown | Days left until a date that matters |

You can still place Apple's own widgets (Weather and others) on the desktop with **Edit Widgets…**; they appear above the live wallpaper.

#### Custom widgets
Make your own widgets from any command or script, for data only you have: an internal dashboard, build status, open tickets, on-call rota. In **Library › Widgets › Custom Widgets**, click **New Widget…**, give it a name, an icon and a command, pick how often it refreshes and click **Run Test** to preview it.

- **Start from Example** fills in a working widget: a public weather API, a GitHub repository, an internal API with a token from the Keychain, service health checks, a JSON file on your Mac, every JSON field at once, or plain text. The API examples use `jq`, which is built into macOS 15 and later.
- **Copy AI Prompt** copies a ready-made prompt for ChatGPT, Claude or any assistant. It explains exactly how the widget runs and what to print, and ends with a few questions about your data. Paste it, answer the questions, then copy the assistant's whole reply and paste it into **Command** (⌘V or the **Paste** button): the name, icon, command, refresh and width are filled in and tested.

- The command runs in `zsh` from your home folder, as you, so it can use your VPN, internal CLIs and Keychain. It's stopped after 30 seconds.
- Plain text is shown as it is. For a richer widget, print one JSON object; every field is optional:

  ```json
  {
    "title": "Open tickets",
    "value": 12, "unit": "open",
    "subtitle": "3 due today",
    "status": "warn",
    "progress": 0.4,
    "items": [{"label": "P1", "value": 2, "status": "error"}],
    "text": "any extra lines",
    "link": "https://…",
    "app": "Activity Monitor"
  }
  ```
  `status` is `ok`, `warn` or `error` (green, orange, red). Clicking the widget (or its ↗ button) opens `link`, or `app` instead: an app's name, bundle id or path.
- **Hide from screen sharing, recordings and screenshots** is on by default, so internal data stays off shared screens.
- Custom widgets can be part of profiles and are listed in the menu bar's **Widgets** menu. They only run while they're on the desktop.
- Keep passwords and tokens out of commands: read them from the Keychain, for example `security find-generic-password -s my-service -w`.

### Profiles
Save a whole desktop setup and switch with one click. A profile covers the playlist, rotation, sound, widgets and whether desktop icons are hidden. Starter profiles (**Work**, **Chill**, **Presenting**) are included. Profiles can also switch:
- with **⌃⌥⌘1 – ⌃⌥⌘5**
- **on a schedule**, for example Work from 9:00 to 18:00 on weekdays
- **when an external display is connected**, switching back when it is unplugged

### Keyboard shortcuts (work in any app)

| Shortcut | Action |
|---|---|
| ⌃⌥⌘ → / ← | Next / previous wallpaper |
| ⌃⌥⌘ P | Pause / resume |
| ⌃⌥⌘ M | Mute / unmute |
| ⌃⌥⌘ W | Show / hide widgets |
| ⌃⌥⌘ L | Open the Library |
| ⌃⌥⌘ 1 – 5 | Switch to profile 1 – 5 |

## Requirements
- macOS 13 Ventura or later
- A Mac with Apple silicon (M1 or later) for the prebuilt download; build from source for Intel

## Install

1. Download `LiveWallpaper.dmg` from the [Releases](../../releases) page and open it (or download `LiveWallpaper.zip` and unzip it).
2. Drag **Live Wallpaper.app** to your **Applications** folder.
3. The app is not notarized by Apple, so macOS blocks it the first time. Try to open it, then go to **System Settings › Privacy & Security** and click **Open Anyway**. You can instead run this in Terminal:
   ```bash
   xattr -dr com.apple.quarantine "/Applications/Live Wallpaper.app"
   ```
4. Open it. The Library window appears; click **Add Wallpapers…** to get started.

Live Wallpaper lives in the menu bar and has no Dock icon. Open the app again from Launchpad, Spotlight or Finder at any time to bring back the Library window.

### Updates
From version 1.3 the app updates itself. Once a day it asks GitHub whether a newer release exists; if so, it offers **Install and Relaunch**. It downloads the release zip, checks its SHA-256 checksum, the app's identity, version and code signature, moves the old version to the Trash and restarts. Use **Check for Updates…** in the menu bar to check now, or turn automatic checks off in **Settings › Updates**. Versions before 1.3 need this one last manual install. Your version is shown in the menu bar menu (**About Live Wallpaper 1.x**) and in **Settings › Updates**.

Because the app is signed ad hoc rather than with a developer certificate, macOS treats each update as a new app and asks once again for permissions you granted before (for example to control Spotify or Music).

## Build from source

Only the Xcode **Command Line Tools** are needed (`xcode-select --install`). Full Xcode is not required.

```bash
git clone <this repo>
cd LiveWallpaper
./build.sh
open "build/Live Wallpaper.app"
```

`build.sh` compiles a release build with Swift Package Manager, bundles it as `build/Live Wallpaper.app` with its icon and `Info.plist`, and ad-hoc signs it. To install:

```bash
cp -R "build/Live Wallpaper.app" /Applications/
```

To package it as a drag-to-Applications disk image, run `./make-dmg.sh`, which writes `LiveWallpaper.dmg`.

The app icon is drawn in code by `Icon/make_icon.swift`. To change it, edit that script, delete `Icon/AppIcon.icns` and run `./build.sh` again.

## Privacy

Live Wallpaper's only network connection is the update check: once a day it asks `api.github.com` for the latest release of this repository, and downloads it from `github.com` if you choose to install. Nothing about you or your Mac is sent. Turn it off in **Settings › Updates** and the app makes **no network connections** at all. Everything stays on your Mac:
- Library, playlists, profiles, to-dos and settings are kept in the app's preferences (`local.livewallpaper.app`).
- Still frames are saved in `~/Library/Application Support/LiveWallpaper/`.
- Custom widgets run only the commands you give them. Those commands may use the network; the app itself does not.
- The Now Playing widget talks to Spotify or Music on your Mac through AppleScript. macOS asks once for permission. It shows the player's icon rather than album art, because album art would have to be downloaded.

## Project layout

```
Sources/LiveWallpaper/
├── main.swift             App entry point and command-line switches
├── AppDelegate.swift      Menu bar menu, windows, keyboard shortcuts
├── WallpaperStore.swift   Library, playlists, rotation and playback settings
├── WallpaperEngine.swift  Desktop-level windows, playback, transitions, display modes
├── Automation.swift       Smart pause (coverage, power, heat, camera), rotation, profile triggers
├── HotKeys.swift          System-wide shortcuts (Carbon, no permissions needed)
├── RemoteCommand.swift    Command-line control of the running app
├── LibraryView.swift      Library window, playlist editor, thumbnails
├── SettingsView.swift     Settings window
├── WidgetStore.swift      Widget data: to-dos, focus timer, system stats, Now Playing
├── WidgetViews.swift      The widgets themselves
├── WidgetManager.swift    Widget windows: placement, dragging, layering
├── WidgetScaling.swift    Widget window content and the resize box
├── WidgetGallery.swift    Library › Widgets page
├── CustomWidgets.swift    Custom widgets: model, command runner, view and editor
├── Updater.swift          Checks GitHub releases and installs updates
├── Profiles.swift         Profile model, applying, schedules, display trigger
├── ProfilesPage.swift     Library › Profiles page
└── ScreensaverSupport.swift  Installs the screensaver and shares the playlist with it
Saver/LiveWallpaperSaver.swift  The screensaver module (built by build.sh)
Icon/                      Icon generator script and AppIcon.icns
build.sh                   Builds and bundles the .app
make-dmg.sh                Packages the built app as LiveWallpaper.dmg
```

## Command-line switches

```bash
LW="/Applications/Live Wallpaper.app/Contents/MacOS/LiveWallpaper"

# Launch at login
"$LW" --enable-login-item
"$LW" --disable-login-item
"$LW" --login-item-status

# Control the running app (handy in Shortcuts or scripts)
"$LW" --next
"$LW" --previous
"$LW" --toggle-pause
"$LW" --speed 0.5                     # 0.1 to 2
"$LW" --transition crossfade          # cut, crossfade, fadeThroughBlack, zoom
"$LW" --display-mode independent      # same, independent, mirrored, span
"$LW" --open-library
"$LW" --open-widgets
"$LW" --open-settings
"$LW" --refresh-widgets               # re-run every custom widget now
"$LW" --check-for-updates
"$LW" --update                        # install a newer release without asking
```

## Tests

```bash
./test.sh
```

Runs the Swift Testing suite in `Tests/` (widget output and click targets, AI-reply import, the example widgets, resize maths, the screen-saver settings edit, updates, command-line switches, profile schedules, rotation and playlists, and older saved settings). Tests use a throwaway settings store, so they never touch your real settings.

## License

[MIT](LICENSE)

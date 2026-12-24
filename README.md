# ☕ ImAwake

**Keep your Windows PC awake — only while a small window is open.**

![Windows 10/11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4) ![PowerShell 5.1](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Tests: 310 Pester](https://img.shields.io/badge/tests-310%20Pester-2EA043) ![License: MIT](https://img.shields.io/badge/license-MIT-yellow)

ImAwake is a tiny console app for Windows. Open it and your PC will not go to sleep. Close it and everything goes back to normal. No settings to change, no installer to trust, nothing left running in the background.

![ImAwake running in Windows Terminal](docs/screenshot.png)

## Why

Long downloads, renders, backups and remote sessions die when Windows decides to sleep. The usual fixes are to change your power plan (and forget to change it back) or to install a tool that runs forever in the tray.

ImAwake takes a simpler approach: **the window is the switch.** While you can see it, your PC stays awake. When it is gone, so is the effect.

## Features

- **Window = switch.** Sleep is blocked only while ImAwake is open.
- **Safe by design.** It uses the official Windows API (`SetThreadExecutionState`). If the app crashes or is killed, Windows drops the request on its own. Your power settings are never touched.
- **Pause at any time.** Press `space` to let the PC sleep again without closing the window. The timer goes back to zero.
- **Screen on by default.** ImAwake keeps the display on as well. Press `d` to let the screen turn off while the PC still stays awake.
- **Auto-stop.** Press `t` to cycle off / 30 min / 1 h / 2 h / 4 h. When the time is up, ImAwake pauses itself and your PC can sleep. The time counts from the moment you choose it, and the box shows how much is left. Press `t` again while it counts down and it jumps to the nearest choice above the time left (1 h set, 35 min left: next press shows 1 h; 24 min left: 30 min). After 4 h the next press asks for a clock time (`HH:mm`, 24 h; the colon is added for you after the 2nd digit): ImAwake pauses itself then. A time that has passed means tomorrow.
- **Visible to Windows.** `powercfg /requests` (admin) lists the request as `ImAwake`.
- **Stay "Available" in chat apps.** Press `f` to have ImAwake press the unused F15 key every 59 seconds. Teams, Slack and similar apps then do not mark you as away. It is off when the app starts and stops while paused. Note: this counts as real activity for Windows, so the screen also stays on and the PC does not lock on its own, even with `d` off.
- **Live status.** A timer shows how long the PC has been awake, also in the window title, so you can see it in the taskbar. It counts in seconds during the first minute.
- **One at a time.** A second copy notices the first one and closes, so two windows never fight.
- **Terminal command.** `imawake`, `imawake window`, `imawake status` and `imawake until 18:00` from any terminal.
- **No admin, no .exe.** Plain PowerShell scripts that ship with Windows. Nothing to compile, nothing unsigned to run.

## Requirements

- Windows 10 or 11
- Windows PowerShell 5.1 (built into Windows)
- [Windows Terminal](https://aka.ms/terminal) (built into Windows 11) for the full look; a plain console gets a simple ASCII version

## Install

1. Download or clone this repository.
2. Open PowerShell in the repository folder and run:

   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\install.ps1 -SourceDir src
   ```

The installer:

- copies the app to `%USERPROFILE%\Apps\ImAwake`
- creates an **ImAwake** shortcut on your desktop
- adds the `imawake` command to your user PATH (a backup of the old PATH goes to `%LOCALAPPDATA%\ImAwake\path-backup.txt`)

Open a new terminal window afterwards to use the `imawake` command.

From WSL, `scripts/install.sh` does the same in one step.

## Usage

Double-click the **ImAwake** shortcut, or use the terminal:

| Command | What it does |
| --- | --- |
| `imawake` | Run ImAwake in the current terminal |
| `imawake window` | Open ImAwake in a new Windows Terminal window |
| `imawake status` | Tell whether ImAwake is running, and since when |
| `imawake until 18:00` | Run and pause at 18:00 (`HH:mm`, 24 h; a past time means tomorrow). Also `imawake até 18:00` and `imawake window until 18:00` |

Inside the window:

| Key | Action |
| --- | --- |
| `space` | Pause / resume |
| `d` | Keep the screen on (on / off) |
| `f` | Press F15 every 59 s to stay "Available" in chat apps (on / off) |
| `t` | Auto-stop: off / 30 min / 1 h / 2 h / 4 h / a clock time (`HH:mm`, asked after 4 h) |
| `l` | Change the language (English, Español, Français, Português, Русский, 中文); ImAwake remembers your choice |
| `Ctrl+U` | Uninstall ImAwake (asks first: `y` yes, `n` no) |
| `q`, `Esc` or `Ctrl+C` | Quit — the PC can sleep again |

## Language

ImAwake starts in the language of Windows: English, Spanish, French, Portuguese (Brazil), Russian or Chinese (Simplified). A regional variant uses the file with the same two-letter code (for example `es-MX` uses Spanish, and `zh-TW` uses Simplified Chinese). Any other Windows language starts in English. Arabic, Urdu, Hindi and Bengali are not available: Windows Terminal cannot draw right-to-left text, and it has no monospace font for the Indic scripts, so the box would break. Press `l` to change the language; ImAwake saves your choice in `%LOCALAPPDATA%\ImAwake\language.txt` and uses it the next time. The name **ImAwake** and the command `imawake` stay the same in every language.

To add a language, copy `src\lang\en.psd1` to a new file named after the language (for example `es.psd1`) and translate the texts. Keep every key and every `{0}` and `{app}` marker, and save the file as UTF-8 with a BOM. Add the file name to `Get-AppFiles` in `ImAwake.Uninstall.psm1`, so the installer copies it. The tests check all of this.

## How it works

Windows lets an app say "I need the system to stay awake" through `SetThreadExecutionState`. ImAwake makes that call when it starts and releases it when it pauses or quits. Because the request belongs to the app's own thread, Windows ends it automatically when the process ends — even after a crash.

The code is split so the logic can be tested without Windows:

| Module | Role |
| --- | --- |
| `ImAwake.Core.psm1` | State, timer, window title — pure logic, no console and no clock reads |
| `ImAwake.Frame.psm1` | Draws the box as text lines — pure, no console |
| `ImAwake.Text.psm1` | Fills a text, picks the language, picks the plural — pure; the app name is fixed here |
| `ImAwake.Language.psm1` | Reads `lang\*.psd1` and the saved language choice |
| `lang\*.psd1` (`en`, `es`, `fr`, `pt-BR`, `ru`, `zh-CN`) | The texts of each language |
| `ImAwake.Power.psm1` | The only place that calls Windows (power request, F15 key, single-instance mutex) |
| `ImAwake.Launch.psm1` | Helpers for the `imawake` command and the uninstall window |
| `ImAwake.Screen.psm1` | The console screen: alternate screen, frame write, title |
| `ImAwake.UserPath.psm1`, `ImAwake.Setup.psm1` | The user PATH: pure text rules, and the registry edit with backup |
| `ImAwake.Uninstall.psm1` | The file list, the uninstall steps and their order; the real effects (registry, files) come in from `uninstall.ps1` |
| `uninstall.ps1` | Removes ImAwake; started with `Ctrl+U` |
| `ImAwake.ps1` | The main loop: reads keys, draws the screen, applies the power state |

## Tests

Over 300 [Pester](https://pester.dev) tests cover the logic, the drawing, the launcher, a real call to the Windows power API and a real F15 keypress.

```powershell
Import-Module Pester -RequiredVersion 3.4.0   # the version built into Windows
Invoke-Pester -Script tests
```

From WSL: `scripts/test.sh` (add `--coverage` for a coverage report).

## Uninstall

Open ImAwake and press `Ctrl+U`, then `y` to confirm (`n` or `Esc` cancels). A new window shows a progress bar while ImAwake:

- removes `...\Apps\ImAwake\bin` from your user PATH (the old value goes to `%LOCALAPPDATA%\ImAwake\path-backup.txt`)
- deletes the desktop shortcut and the app files, then itself and the app folder

The log, the PATH backup and the saved language in `%LOCALAPPDATA%\ImAwake` stay. A file you added to the app folder stays too, with its folder. If a step fails, `uninstall.ps1` stays in the app folder; run it again from another folder (not from inside the app folder). Only a copy made by the installer can uninstall; a repository checkout never does.

To install again, for example on another PC, run the install command from the Install section: it replaces the old copy.

## License

[MIT](LICENSE) © 2026 Wellington Fonseca. You may use, change and share the code, also commercially, as long as you keep the copyright notice.

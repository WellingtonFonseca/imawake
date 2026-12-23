# CLAUDE.md

ImAwake: a Windows PowerShell 5.1 console app that keeps Windows awake while its window is open.
It runs in a new Windows Terminal window opened by a desktop shortcut.

## Stack, branches, commands
- Stack: Windows PowerShell 5.1 + Pester 3.4 (both ship with Windows). No installs.
- No .exe: Smart App Control blocks unsigned executables on this PC. A Go version was dropped for this reason.
- Base branch: `main`. Remote: `origin` on GitHub (public repository).
- Full suite: `scripts/test.sh` (runs Pester in Windows from WSL; includes a real SetThreadExecutionState call).
- Coverage: `scripts/test.sh --coverage` (Pester `-CodeCoverage` on `src/*.psm1`).
- One test file: run `scripts/test.sh` after editing; Pester 3.4 has no single-test filter here.
- Lint: none.
- Mutation tool: `scripts/mutate.sh [jobs]`. It reads `scripts/mutants.psd1`, runs each mutant alone in its own copy of the code (a temp folder, deleted at the end), several at once (default 4), and prints only the mutants that survive plus one summary line. Each mutant runs only the test files it lists. A new logic branch gets a new mutant in `mutants.psd1`; a surviving mutant gets a test. Code the tool cannot break (CSS/HTML-like strings, glyphs): break it by hand (global rule 6).
- The Windows app copy is the one the user runs: after each change run `scripts/install.sh`, then the user closes the window and opens it again.
- Install on Windows: `scripts/install.sh` (copies `src/` to `%USERPROFILE%\Apps\ImAwake`, makes the desktop shortcut, adds `...\ImAwake\bin` to the user PATH; the old PATH goes to `%LOCALAPPDATA%\ImAwake\path-backup.txt`).
- Terminal command: `imawake` (run in this terminal), `imawake window` (new window), `imawake status`. Both start forms say so and stop when the app already runs. Exit codes: 0 ok/running, 1 not running, 2 wrong arguments, 3 failure.

## Rules
- `src/*.psm1` and `src/*.ps1` stay ASCII. PowerShell 5.1 reads a file without a BOM as ANSI; build glyphs with `[char]::ConvertFromUtf32`.
- `ImAwake.Core.psm1`, `ImAwake.Frame.psm1` and `ImAwake.Text.psm1` are pure: no console, no clock, no file, no Windows calls. Time comes in as `NowMs`. The language table comes in as data (`View.Text`).
- Every user-visible text is a key in `src/lang/<language>.psd1`. The code reads it with `Format-Text $Text 'Key' @(args)`. A new text goes into every language file; a test compares the keys, the placeholders and the value types.
- The app name never goes in a language file: write `{app}` (and `{cmd}` for `imawake`). A test fails when a language file holds the name. Code gets the name from `Get-AppName` and `Get-CommandName`.
- The `src/lang/*.psd1` files are UTF-8 with BOM and use composed accents (NFC). They are the only non-ASCII files in `src/`. A test checks the BOM and that every `.ps1` and `.psm1` stays ASCII.
- A new language file goes into `Get-AppFiles` (`ImAwake.Uninstall.psm1`). Only `ImAwake.Language.psm1` reads the files and the Windows culture.
- Every Windows call (power, SendInput) comes from the main loop thread. Never use jobs, runspaces or event actions for it.
- Pester 3.4 syntax: `Should Be`, no dash; no `BeforeAll`.

## Traps
- `Start-Process -PassThru` in Windows PowerShell 5.1 gives an empty `ExitCode` unless the code reads `$process.Handle` first (`mutate.ps1`).
- A `.psd1` is restricted language: no `[char]`, no variables. The glyphs and the key letters stay in code; only labels are text.
- The language choice order is: `language.txt` in `%LOCALAPPDATA%\ImAwake`, then `Get-UICulture` (the Windows display language; Windows Terminal and the code page do not change it), then English. `pt-PT` gets `pt-BR` by the two-letter code.
- A function that gives a one-element array needs `, (...)`: Windows PowerShell 5.1 unrolls it to a string and `[0]` then gives one character (`Get-AvailableLanguages`).
- The help row stays narrower than the option rows, so the box never changes width on a pause or on the uninstall question. The `l` key is on the second help row. A test draws every language in every view and compares the box size.
- Tests never depend on the PC language: pass the culture name as a parameter, and write `en` to `language.txt` in the fake `LOCALAPPDATA` of a child process.
- `[Console]::Error` and `Write-Host` outside the app screen use the OEM code page (850). It has no Cyrillic or Chinese. The command, `Show-Fatal`, the already-running message and `Stop-WithMessage` call `Use-Utf8Output` and `Restore-Output` (`ImAwake.Screen.psm1`). The console code page is shared with the parent shell, so the code restores it in `finally`. With both streams redirected `Use-Utf8Output` does nothing and gives `$null`.
- Spanish and French texts use only letters of code page 850: no curly apostrophe, no `oe` ligature.
- `Select-PluralKey` knows two forms (one, many). Russian has three: its `UninstallFailedOne` and `UninstallFailedMany` hold the same text, built so the noun does not change.
- Chinese characters take two cells. `Get-DisplayWidth` counts the East Asian wide ranges (`$script:WideRanges`); any width code and any test measures with it, never with `.Length`. The help row of each language must stay narrower than its option rows, in cells.
- Not supported: Arabic and Urdu (Windows Terminal has no right-to-left text), Hindi and Bengali (no monospace font; combining marks have no width in `Get-DisplayWidth`). A new language of these needs a visual check in Windows Terminal first.
- `zh-TW` and `zh-HK` use `zh-CN` by the two-letter code.
- The saved language is only a preference: a locked or unreadable `language.txt` (the app writes it while the command reads it) never stops a host. `Get-LanguageSetup` returns the reason in `PreferenceError`; the host logs it.
- `uninstall.ps1` reads the language tables before any file goes. The language files are runtime files (kept after a failed step, like the modules); the `lang` folder is removed before `bin`.
- Windows Terminal resolves a bare `powershell.exe` through PATH; the shortcut uses the full path.
- `WScript.Shell.AppActivate` matches the title start. The title starts with the coffee glyph while running and with the sleeping glyph while paused.
- `powercfg /requests` needs admin; read the state with `CallNtPowerInformation(16)` instead.
- Only `bin\` is on PATH: in PowerShell a bare name finds `<name>.ps1` in a PATH folder before `.cmd`, so the app folder on PATH would run `ImAwake.ps1` in place.
- `bin\imawake.cmd` must keep CRLF (`.gitattributes`) and `exit /b %ERRORLEVEL%`.
- Write the user PATH through the registry with `DoNotExpandEnvironmentNames`; `[Environment]::SetEnvironmentVariable` expands `%VAR%` and changes the value type.
- Terminals already open keep the old PATH; Windows Terminal may need every window closed. The WSL shell never sees it.
- A named mutex `Local\ImAwake` allows one app per session; a second window says so and closes.
- `imawake status` and the already-running check test the mutex (no WMI), so an app with higher rights is found too. The app writes its start time to `%LOCALAPPDATA%\ImAwake\started.txt` and removes it at exit; a missing file only means "running, start time unknown".
- The named power request (`PowerCreateRequest`, reason text = the app name) is why `powercfg /requests` lists ImAwake. `SetThreadExecutionState` stays as well; a failure of the named request is ignored.
- Auto-stop (`t`): counts active time from the moment of the choice (`AutoStopBaseMs`); a pause resets it. The loop waits 1 s while paused and 200 ms while running, in 50 ms steps that end on a key.
- The log rotates to `imawake.log.old` above 1 MB.
- `INPUT` for SendInput must hold the `MOUSEINPUT` union member; a wrong `cbSize` makes SendInput return 0 (error 87).
- F15 resets the Windows idle timer: with it on, the screen stays on and auto-lock does not happen, even with `d` off.
- Windows PowerShell 5.1 `Import-Module src\X.psm1` (relative, no `.\`) searches only `PSModulePath`. `install.ps1` resolves `-SourceDir` to a full path first.
- A Pester test that runs a child `powershell.exe` with `2>&1` sets `$ErrorActionPreference = 'Continue'`; under `Stop` the first stderr line throws.
- SendInput fails or is ignored on a locked session; a failed press waits the full 59 s before it retries, so the log gets one line per minute.
- `installed.txt` in the app folder marks a copy made by the installer. The app (Ctrl+U) and `uninstall.ps1` act only with it. The installer writes it last.
- `uninstall.ps1` runs from the app folder and deletes it. PowerShell has read every file by then, so deleting works. The process folder must be `%TEMP%`, or the folder delete fails.
- `[Console]::TreatControlCAsInput` and `ReadKey` throw with no console. `uninstall.ps1 -Silent -SkipUserState` is the child-process test mode: it only picks the effects the host wires (no screen, no PATH, no shortcut, no mutex). The step logic is tested in process with fake effects (`Invoke-Uninstall`).
- A new file in `src/` must be in `Get-AppFiles` (`ImAwake.Uninstall.psm1`); a test compares the list with the folder.
- A row built with `, (Function)` disappears when the function gives no output. Use `, @(Function)` for a row that may be empty.
- `Get-KeyAction` takes a mode string (`run`, `confirm-uninstall`), checked by `ValidateSet`; a bool fails on purpose. `State.Mode` is the one place that says which screen shows.

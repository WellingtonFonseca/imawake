# ImAwake: keeps Windows awake while this window is open.
# Close the window, or press q, and Windows can sleep again.
# Even if the process is killed, Windows drops its power request.

param(
    # Plain ASCII frame for a console font without the box and emoji glyphs.
    [switch]$Plain,
    # HH:mm (24 h): the app pauses itself at that time; a past time means tomorrow.
    [string]$StopAt = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'ImAwake.Core.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ImAwake.Frame.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ImAwake.Power.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ImAwake.Screen.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ImAwake.Uninstall.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ImAwake.Launch.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ImAwake.Text.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ImAwake.Language.psm1') -Force

$script:KeyPollMs = 50
$script:StartPath = Join-Path $env:LOCALAPPDATA 'ImAwake\started.txt'
$script:UninstallRequested = $false
$script:LogPath = Join-Path $env:LOCALAPPDATA 'ImAwake\imawake.log'

function Write-Log([string]$Message) {
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path $script:LogPath) | Out-Null
        Invoke-LogRotation $script:LogPath | Out-Null
        $line = '{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $Message
        Add-Content -Path $script:LogPath -Value $line -Encoding UTF8
    }
    catch {
        [Console]::Error.WriteLine("ImAwake could not write the log $($script:LogPath): $_")
        # The message lands inside the frame; a full redraw removes it.
        Reset-Frame
    }
}

$script:SetPower = {
    param($Flags)
    $previous = Set-PowerState $Flags
    $requestError = Read-PowerRequestError
    if ($requestError) { Write-Log $requestError }
    $previous
}
$script:Log = { param($Message) Write-Log $Message }
$script:PressKey = { Send-F15Key }

# The wall clock is read here and passed in, so Core never reads it.
function Step-State($State, [string]$Action, [long]$NowMs) {
    Invoke-Transition $State $Action $NowMs $script:SetPower $script:Log (Get-Date)
}

function Step-AutoStop($State, [long]$NowMs) {
    Invoke-AutoStopTick $State $NowMs $script:SetPower $script:Log
}

function Step-StopAt($State, [long]$NowMs) {
    Invoke-StopAtTick $State $NowMs (Get-Date) $script:SetPower $script:Log
}

function Step-KeyPress($State, [long]$NowMs) {
    Invoke-KeyPressTick $State $NowMs $script:PressKey $script:Log
}

# The words follow State.Language, so the language key changes the screen on the next draw.
function Write-Screen($State, [long]$NowMs, [bool]$Fancy) {
    $width = [Console]::WindowWidth
    $height = [Console]::WindowHeight
    $text = $script:Language.Tables[$State.Language]
    Set-Title (Get-WindowTitle $State $NowMs $text)
    Write-Lines (Get-FrameLines (Get-ViewModel $State $NowMs $Fancy $text) $width $height) $width $height
}

# A failed save is logged with its path and never stops the app: the choice still holds until exit.
function Save-Language([string]$Code) {
    try { Save-LanguagePreference $script:Language.Preference $Code }
    catch { Write-Log "language $Code not saved to $($script:Language.Preference): $_" }
}

# Drains every pending key; gives the new state and whether to quit or uninstall.
# The mode of this pass picks the key map, because one drain can hold Ctrl+U and then y.
# KeyAvailable and ReadKey are the key source; the defaults read the console. A test passes its own.
function Read-Keys($State, [long]$NowMs, [scriptblock]$KeyAvailable = { [Console]::KeyAvailable }, [scriptblock]$ReadKey = { [Console]::ReadKey($true) }) {
    while (& $KeyAvailable) {
        $action = Get-KeyAction (& $ReadKey) $State.Mode
        if ($action -eq 'none') { continue }
        $State = Step-State $State $action $NowMs
        if ($action -eq 'cycle-language') { Save-Language $State.Language }
        if ($action -eq 'quit') { return @{ State = $State; Quit = $true; Uninstall = $false } }
        if ($action -eq 'uninstall') { return @{ State = $State; Quit = $true; Uninstall = $true } }
    }
    @{ State = $State; Quit = $false; Uninstall = $false }
}

# Waits up to DelayMs, in short steps, and returns early on a key: a longer wait while
# paused saves CPU and the app still answers a key at once.
function Wait-ForKey([int]$DelayMs) {
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($watch.ElapsedMilliseconds -lt $DelayMs -and -not [Console]::KeyAvailable) {
        Start-Sleep -Milliseconds ([math]::Min($script:KeyPollMs, [math]::Max($DelayMs - $watch.ElapsedMilliseconds, 1)))
    }
}

# Sets $script:UninstallRequested when the user chose to uninstall. A flag, not a return
# value: stray output from the loop must never start an uninstall.
function Start-Loop([bool]$Fancy) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $initial = New-AwakeState
    $initial.CanUninstall = Test-InstalledCopy $PSScriptRoot
    $initial.Language = $script:Language.Language
    $initial.Languages = $script:Language.Available
    $state = Step-State $initial 'toggle-pause' 0
    if ($StopAt) {
        $withStop = Set-StopAt $state $StopAt (Get-Date)
        if ($withStop.StopAt) { Write-Log ('stop time {0:HH:mm}' -f $withStop.StopAt) }
        else { Write-Log "stop time '$StopAt' ignored: not HH:mm or not running" }
        $state = $withStop
    }
    while ($true) {
        $now = $clock.ElapsedMilliseconds
        $read = Read-Keys $state $now
        $state = $read.State
        if ($read.Quit) {
            $script:UninstallRequested = [bool]$read.Uninstall
            return
        }
        $state = Step-AutoStop $state $now
        $state = Step-StopAt $state $now
        $state = Step-KeyPress $state $now
        Write-Screen $state $now $Fancy
        Wait-ForKey (Get-LoopDelayMs $state)
    }
}

# Opens uninstall.ps1 in a new window. The app is gone by then: power and mutex are released.
function Start-Uninstall {
    $script = Join-Path $PSScriptRoot 'uninstall.ps1'
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $terminal = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\wt.exe'
    Write-Log 'uninstall started'
    if (Test-Path $terminal) {
        Start-Process -FilePath $terminal -WorkingDirectory $env:TEMP `
            -ArgumentList (Get-UninstallArguments $powershell $script $env:TEMP)
        return
    }
    Start-Process -FilePath $powershell -WorkingDirectory $env:TEMP `
        -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`"")
}

# A fatal error stays on screen until a key press; otherwise the window closes and hides it.
function Show-Fatal($ErrorRecord) {
    Write-Log "fatal: $ErrorRecord`n$($ErrorRecord.ScriptStackTrace)"
    $previous = Use-Utf8Output
    try {
        [Console]::Error.WriteLine((Format-Text $script:Text 'AppStopped' @($ErrorRecord)))
        [Console]::Error.WriteLine((Format-Text $script:Text 'AppLogPath' @($script:LogPath)))
        [Console]::Error.WriteLine((Format-Text $script:Text 'PressAnyKeyMsg'))
        [Console]::ReadKey($true) | Out-Null
    }
    finally { Restore-Output $previous }
}

# The language files are missing or broken, so there is no text table: this one message is
# plain English. It stays on screen until a key press, because the window would close at once.
function Show-LanguageFailure($ErrorRecord) {
    Write-Log "language files failed: $ErrorRecord"
    [Console]::Error.WriteLine("$(Get-AppName) could not read its language files: $ErrorRecord")
    [Console]::Error.WriteLine('Press any key to close.')
    [Console]::ReadKey($true) | Out-Null
}

try { $script:Language = Get-LanguageSetup $PSScriptRoot }
catch {
    Show-LanguageFailure $_
    exit 1
}
$script:Text = $script:Language.Tables[$script:Language.Language]
if ($script:Language.PreferenceError) { Write-Log $script:Language.PreferenceError }

$instance = Lock-SingleInstance
if (-not $instance) {
    $previous = Use-Utf8Output
    try {
        Write-Host (Format-Text $script:Text 'AppAlreadyRunning')
        Start-Sleep -Seconds 5
    }
    finally { Restore-Output $previous }
    exit 0
}

$saved = Get-ScreenState
$fancy = (-not $Plain) -and [bool]$env:WT_SESSION
$failure = $null
try {
    Initialize-Native
    Write-Log 'start'
    # A start time that cannot be written never stops the app from keeping the PC awake.
    try { Save-StartTime $script:StartPath (Get-Date) }
    catch { Write-Log "start time not saved: $_" }
    Enter-Screen
    Start-Loop $fancy
}
catch {
    $failure = $_
}
finally {
    # Each step has its own try: a failed step never skips the ones after it.
    try { Set-PowerState (Get-PowerFlags (New-AwakeState)) | Out-Null }
    catch { Write-Log "release at exit failed: $_" }
    try { $requestError = Read-PowerRequestError; if ($requestError) { Write-Log $requestError } }
    catch { Write-Log "power request error not read: $_" }
    try { Close-PowerRequest }
    catch { Write-Log "power request close failed: $_" }
    try { Remove-Item -Path $script:StartPath -Force -ErrorAction SilentlyContinue }
    catch { Write-Log "start time file not removed: $_" }
    try { Unlock-SingleInstance $instance }
    catch { Write-Log "mutex release failed: $_" }
    try { Exit-Screen $saved }
    catch { Write-Log "screen restore failed: $_" }
    Write-Log 'stop'
}
if ($failure) {
    Show-Fatal $failure
    exit 1
}
if ($script:UninstallRequested) {
    try { Start-Uninstall }
    catch {
        Show-Fatal $_
        exit 1
    }
}

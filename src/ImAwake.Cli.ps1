# The imawake command (called by bin\imawake.cmd).
#   imawake          runs ImAwake in this terminal, or says it already runs
#   imawake window   opens ImAwake in a new window, or says it already runs
#   imawake status   says whether ImAwake runs
#   imawake until 18:00 (also with window)   pauses itself at that time
# Exit codes: 0 ok / running, 1 not running, 2 wrong arguments, 3 failure.
# No param() block: with -File an unknown -switch would be a binding error with the wrong exit code.

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'ImAwake.Core.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ImAwake.Launch.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ImAwake.Text.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ImAwake.Language.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ImAwake.Screen.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'ImAwake.Power.psm1') -Force

$script:CliArgs = @($args)
$script:StartPath = Join-Path $env:LOCALAPPDATA 'ImAwake\started.txt'
$script:AppScript = Join-Path $PSScriptRoot 'ImAwake.ps1'
$script:PowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$script:Terminal = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\wt.exe'
# No text table without the language files, so this one message is plain English.
try { $script:Language = Get-LanguageSetup $PSScriptRoot }
catch {
    [Console]::Error.WriteLine("$(Get-CommandName) failed: could not read the language files: $_")
    exit 3
}
$script:Text = $script:Language.Tables[$script:Language.Language]
$script:PreviousEncoding = Use-Utf8Output
if ($script:Language.PreferenceError) { [Console]::Error.WriteLine("$(Get-CommandName): $($script:Language.PreferenceError)") }

# Tells whether the app runs by its mutex (the app holds it while it runs), so an app with
# higher rights is found too. Gives $null when it does not run, else an object whose Start is
# the start time the app saved, or $null when the file is missing.
function Get-AppRunState {
    if (-not (Test-InstanceRunning)) { return $null }
    [pscustomobject]@{ Start = (Read-StartTime $script:StartPath) }
}

# The "running" line, with the time when the app saved it.
function Format-RunLine($RunState, [string]$Key, [string]$UnknownKey) {
    if ($RunState.Start) { return Format-Text $script:Text $Key @(Format-Since $RunState.Start (Get-Date)) }
    Format-Text $script:Text $UnknownKey
}

# The command words stay as they are; the words around them come from the language table.
function Show-Usage {
    $cmd = Get-CommandName
    Write-Host ((Format-Column (Format-Text $script:Text 'CliUsage') 7) + (Format-Column $cmd 17) + (Format-Text $script:Text 'CliUsageRun'))
    Write-Host ((Format-Column '' 7) + (Format-Column "$cmd window" 17) + (Format-Text $script:Text 'CliUsageWindow'))
    Write-Host ((Format-Column '' 7) + (Format-Column "$cmd status" 17) + (Format-Text $script:Text 'CliUsageStatus'))
    Write-Host ((Format-Column '' 7) + (Format-Column "$cmd until HH:mm" 17) + (Format-Text $script:Text 'CliUsageUntil'))
}

function Start-App {
    if (-not (Test-Path $script:Terminal)) {
        throw (Format-Text $script:Text 'CliNoTerminal' @($script:Terminal))
    }
    Start-Process -FilePath $script:Terminal -ArgumentList (Get-LaunchArguments $script:PowerShell $script:AppScript (Resolve-CliStop $script:CliArgs))
}

# True (after telling the user) when the app already runs, so no second copy starts.
function Test-AlreadyRunning {
    $state = Get-AppRunState
    if (-not $state) { return $false }
    Write-Host (Format-RunLine $state 'CliAlreadyRunning' 'CliAlreadyRunningUnknown')
    $true
}

# 0 when nothing more was asked; 1 (after saying so) when a stop time came with the command,
# because the running copy keeps its own stop time and this one was dropped.
function Get-AlreadyRunningCode {
    if (-not (Resolve-CliStop $script:CliArgs)) { return 0 }
    [Console]::Error.WriteLine((Format-Text $script:Text 'CliStopNotApplied'))
    1
}

# Runs the app as a child process in this console; it gets the same window and keys.
# Start-Process, not &: the caller captures this function's output, and & would then
# redirect the app's stdout to a pipe, so the app would have no console to draw on.
function Invoke-Here {
    if (Test-AlreadyRunning) { return Get-AlreadyRunningCode }
    $arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$script:AppScript`""
    $stop = Resolve-CliStop $script:CliArgs
    if ($stop) { $arguments += " -StopAt $stop" }
    $app = Start-Process -FilePath $script:PowerShell -ArgumentList $arguments -NoNewWindow -PassThru
    # Reading Handle first keeps the exit code readable (Windows PowerShell 5.1 gives an empty one).
    $null = $app.Handle
    $app.WaitForExit()
    $app.ExitCode
}

function Invoke-Window {
    if (Test-AlreadyRunning) { return Get-AlreadyRunningCode }
    Start-App
    Write-Host (Format-Text $script:Text 'CliStarted')
    0
}

function Invoke-Status {
    $state = Get-AppRunState
    if ($state) {
        Write-Host (Format-RunLine $state 'CliRunning' 'CliRunningUnknown')
        return 0
    }
    Write-Host (Format-Text $script:Text 'CliNotRunning')
    1
}

try {
    switch (Resolve-CliAction $script:CliArgs) {
        'here'   { $code = Invoke-Here }
        'window' { $code = Invoke-Window }
        'status' { $code = Invoke-Status }
        'help'   { Show-Usage; $code = 0 }
        default  {
            [Console]::Error.WriteLine((Format-Text $script:Text 'CliUnknownArgs' @($script:CliArgs -join ' ')))
            Show-Usage
            $code = 2
        }
    }
}
catch {
    [Console]::Error.WriteLine((Format-Text $script:Text 'CliFailed' @("$_")))
    $code = 3
}
finally {
    Restore-Output $script:PreviousEncoding
}
exit $code

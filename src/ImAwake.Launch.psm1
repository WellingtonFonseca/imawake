# Pure rules of how ImAwake is launched and found: the Windows Terminal arguments,
# the match of a running app process, the status text and the CLI arguments.
# Shared by the imawake command and the installer, so the launch rule lives in one place.

Set-StrictMode -Version Latest

# Arguments for wt.exe: a NEW window (never a tab), so the app keeps its own taskbar entry.
function Get-LaunchArguments([string]$PowerShellPath, [string]$ScriptPath) {
    "-w new `"$PowerShellPath`" -NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`""
}

# Arguments for wt.exe to run the uninstaller in a new window. -d sets the start folder,
# because wt.exe ignores the working folder of its own process; the app folder must not be it.
function Get-UninstallArguments([string]$PowerShellPath, [string]$ScriptPath, [string]$WorkDir) {
    "-w new -d `"$WorkDir`" `"$PowerShellPath`" -NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`""
}

# True when a process command line runs exactly ScriptPath with -File.
# Anchored on the full path, so ImAwake.Cli.ps1 or a dev copy elsewhere never match.
function Test-AppCommandLine([string]$CommandLine, [string]$ScriptPath) {
    if ([string]::IsNullOrEmpty($CommandLine)) { return $false }
    $pattern = '-File\s+"?' + [regex]::Escape($ScriptPath) + '"?(\s|$)'
    [regex]::IsMatch($CommandLine, $pattern, [Text.RegularExpressions.RegexOptions]::IgnoreCase)
}

# "10:31" for a start today; the date too for an older start, because a bare time would mislead.
function Format-Since([datetime]$StartTime, [datetime]$Now) {
    if ($StartTime.Date -eq $Now.Date) { return '{0:HH:mm}' -f $StartTime }
    '{0:yyyy-MM-dd HH:mm}' -f $StartTime
}

# The app writes its start time here while it runs; the command reads it for "status".
# Round-trip text, so the time zone and the clock survive the file.
function Save-StartTime([string]$Path, [datetime]$Time) {
    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    Set-Content -Path $Path -Value $Time.ToString('o') -Encoding ASCII
}

# Gives the saved start time, or $null when the file is missing or holds no time.
function Read-StartTime([string]$Path) {
    try {
        $text = (Get-Content -Path $Path -ErrorAction Stop | Select-Object -First 1)
        $time = [datetime]::MinValue
        if ([datetime]::TryParse([string]$text, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$time)) {
            return $time.ToLocalTime()
        }
    }
    catch { }
    $null
}

# Moves a log over MaxBytes to Path.old (the older .old file is replaced), so the log
# never grows without a limit. Gives $true when it rotated.
function Invoke-LogRotation([string]$Path, [long]$MaxBytes = 1048576) {
    if (-not (Test-Path $Path)) { return $false }
    if ((Get-Item $Path).Length -le $MaxBytes) { return $false }
    Move-Item -Path $Path -Destination "$Path.old" -Force
    $true
}

function Resolve-CliAction([string[]]$Arguments) {
    $list = @($Arguments | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($list.Count -eq 0) { return 'here' }
    if ($list.Count -gt 1) { return 'usage-error' }
    $word = $list[0].ToLowerInvariant()
    if ($word -eq 'window') { return 'window' }
    if ($word -eq 'status') { return 'status' }
    if (@('help', '-h', '--help', '-?', '/?') -contains $word) { return 'help' }
    'usage-error'
}

Export-ModuleMember -Function Get-LaunchArguments, Get-UninstallArguments, Test-AppCommandLine, Format-Since, Save-StartTime, Read-StartTime, Invoke-LogRotation, Resolve-CliAction

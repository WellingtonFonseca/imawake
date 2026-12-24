# Pure logic of ImAwake: state, time, texts and the frame.
# No console, no Windows API, no clock reads: the shell passes NowMs in.
# The file stays ASCII because Windows PowerShell 5.1 reads a file without a BOM as ANSI;
# every glyph is built from its code point.

Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot 'ImAwake.Text.psm1')

$script:HumorIntervalMs = 180000
$script:SecondsOnlyMs = 60000
$script:SpinnerStepMs = 200
# Under one minute, so chat apps that mark you away after 1 min of idle time never do.
$script:KeyPressIntervalMs = 59000
$script:KeyPressErrorPrefix = 'F15 keypress failed: '
# The auto-stop choices in minutes, in the order the t key cycles them. 0 is off.
$script:AutoStopChoices = @(0, 30, 60, 120, 240)

# SetThreadExecutionState flags (winbase.h).
$script:EsContinuous = [uint32]2147483648
$script:EsSystemRequired = [uint32]1
$script:EsDisplayRequired = [uint32]2

function Get-Glyph([int]$CodePoint) {
    [char]::ConvertFromUtf32($CodePoint)
}

$script:Glyph = @{
    Coffee   = Get-Glyph 0x2615
    Sleeping = Get-Glyph 0x1F634
    EnDash   = Get-Glyph 0x2013
}

# The BMP ranges (first, last) that a terminal draws two cells wide: Hangul Jamo, the coffee
# glyph, CJK and kana, Hangul syllables, CJK compatibility, full-width forms. Every range
# starts at WideStart or higher, so Get-DisplayWidth counts a lower character as one cell.
$script:WideStart = 0x1100
$script:WideRanges = @(
    @(0x1100, 0x115F), @(0x2615, 0x2615), @(0x2E80, 0xA4CF), @(0xAC00, 0xD7A3), @(0xF900, 0xFAFF),
    @(0xFE30, 0xFE4F), @(0xFF00, 0xFF60), @(0xFFE0, 0xFFE6)
)

function New-AwakeState {
    [pscustomobject]@{
        Running       = $false
        Display       = $true
        AccumulatedMs = [long]0
        ResumedAtMs   = [long]0
        KeyPress      = $false
        # Minutes of active time after which the app pauses itself; 0 is off.
        AutoStopMin   = 0
        # The active time when the choice was made, so a new choice counts from that moment.
        AutoStopBaseMs = [long]0
        # The wall-clock time (datetime) when the app pauses itself, or $null. Set by "until HH:mm".
        StopAt        = $null
        # The text typed so far while Mode is 'stop-time', and whether the last Enter was refused.
        StopInput     = ''
        StopInvalid   = $false
        Mode          = 'run'
        CanUninstall  = $false
        # The shell sets the start language and the list the language key cycles through.
        Language      = ''
        Languages     = @()
        LastKeyMs     = $null
        Error         = $null
    }
}

function Copy-AwakeState($State) {
    $State.PSObject.Copy()
}

function Get-ActiveMs($State, [long]$NowMs) {
    if (-not $State.Running) {
        return [long]$State.AccumulatedMs
    }
    [long]($State.AccumulatedMs + ($NowMs - $State.ResumedAtMs))
}

function Start-AwakeClock($State, [long]$NowMs) {
    $next = Copy-AwakeState $State
    if ($next.Running) {
        return $next
    }
    $next.Running = $true
    $next.ResumedAtMs = $NowMs
    $next
}

function Stop-AwakeClock($State, [long]$NowMs) {
    $next = Copy-AwakeState $State
    if (-not $next.Running) {
        return $next
    }
    $next.AccumulatedMs = Get-ActiveMs $State $NowMs
    $next.Running = $false
    $next
}

# A pause ends the session: the next resume counts from zero, so a long
# pause never comes back as a huge elapsed time.
function Reset-AwakeClock($State) {
    $next = Copy-AwakeState $State
    $next.AccumulatedMs = [long]0
    $next.AutoStopBaseMs = [long]0
    # A stop time belongs to the session too: after a pause it would be stale.
    $next.StopAt = $null
    $next
}

# ES_CONTINUOUS alone releases the request; it is the value for a paused state.
function Get-PowerFlags($State) {
    if (-not $State.Running) {
        return $script:EsContinuous
    }
    $flags = $script:EsContinuous -bor $script:EsSystemRequired
    if ($State.Display) {
        $flags = $flags -bor $script:EsDisplayRequired
    }
    [uint32]$flags
}

# While the stop time is typed: digits, the colon, Backspace, Enter and Esc count; Ctrl+C always quits.
function Get-StopTimeKeyAction([ConsoleKeyInfo]$Key) {
    # AltGr arrives as Ctrl+Alt: its digits and colon must still be typed. A plain Ctrl is ignored.
    $mods = $Key.Modifiers
    $plainCtrl = (($mods -band [ConsoleModifiers]::Control) -ne 0) -and (($mods -band [ConsoleModifiers]::Alt) -eq 0)
    if ($plainCtrl) { return 'none' }
    switch ($Key.Key) {
        ([ConsoleKey]::Enter)     { return 'stop-time-ok' }
        ([ConsoleKey]::Escape)    { return 'stop-time-cancel' }
        ([ConsoleKey]::Backspace) { return 'stop-time-back' }
    }
    if ($Key.KeyChar -match '^[0-9:]$') { return 'stop-time-char:' + $Key.KeyChar }
    'none'
}

# While the uninstall question shows, only y, n and Esc count; Ctrl+C always quits.
function Get-ConfirmKeyAction([ConsoleKeyInfo]$Key) {
    if (($Key.Modifiers -band [ConsoleModifiers]::Control) -ne 0) { return 'none' }
    switch ($Key.Key) {
        ([ConsoleKey]::Y)      { return 'uninstall' }
        ([ConsoleKey]::N)      { return 'uninstall-cancel' }
        ([ConsoleKey]::Escape) { return 'uninstall-cancel' }
    }
    'none'
}

function Get-RunKeyAction([ConsoleKeyInfo]$Key) {
    $ctrl = ($Key.Modifiers -band [ConsoleModifiers]::Control) -ne 0
    if ($ctrl -and $Key.Key -eq [ConsoleKey]::U) { return 'uninstall-ask' }
    if ($ctrl) { return 'none' }
    switch ($Key.Key) {
        ([ConsoleKey]::Spacebar) { return 'toggle-pause' }
        ([ConsoleKey]::D)        { return 'toggle-display' }
        ([ConsoleKey]::F)        { return 'toggle-keypress' }
        ([ConsoleKey]::L)        { return 'cycle-language' }
        ([ConsoleKey]::T)        { return 'cycle-autostop' }
        ([ConsoleKey]::Q)        { return 'quit' }
        ([ConsoleKey]::Escape)   { return 'quit' }
    }
    'none'
}

# ValidateSet makes an old caller that passes a bool fail, instead of falling back to 'run'.
function Get-KeyAction([ConsoleKeyInfo]$Key, [ValidateSet('run', 'confirm-uninstall', 'stop-time')][string]$Mode = 'run') {
    $ctrl = ($Key.Modifiers -band [ConsoleModifiers]::Control) -ne 0
    if ($ctrl -and $Key.Key -eq [ConsoleKey]::C) { return 'quit' }
    if ($Mode -eq 'confirm-uninstall') { return Get-ConfirmKeyAction $Key }
    if ($Mode -eq 'stop-time') { return Get-StopTimeKeyAction $Key }
    Get-RunKeyAction $Key
}

# Gives the state the action asks for. The shell applies its power flags,
# and keeps the old state when the Windows call fails.
function Get-NextState($State, [string]$Action, [long]$NowMs, [datetime]$Wall = [datetime]::MinValue) {
    if ($Action -like 'stop-time-char:*') { return Add-StopTimeChar $State $Action.Substring('stop-time-char:'.Length) }
    switch ($Action) {
        'toggle-pause' {
            if ($State.Running) { return Reset-AwakeClock (Stop-AwakeClock $State $NowMs) }
            return Start-AwakeClock $State $NowMs
        }
        'toggle-display' {
            $next = Copy-AwakeState $State
            $next.Display = -not $State.Display
            return $next
        }
        'toggle-keypress' {
            $next = Copy-AwakeState $State
            $next.KeyPress = -not $State.KeyPress
            # A null time makes the first press due at once, as feedback for the user.
            $next.LastKeyMs = $null
            return $next
        }
        'cycle-autostop' {
            $next = Copy-AwakeState $State
            $index = [array]::IndexOf($script:AutoStopChoices, [int]$State.AutoStopMin)
            $next.AutoStopBaseMs = Get-ActiveMs $State $NowMs
            $nearest = Get-NearestAutoStopChoice $State $NowMs
            if ($nearest -gt 0) {
                # A countdown is on: jump to the smallest choice above the time left.
                $next.AutoStopMin = $nearest
            }
            elseif ($State.StopAt) {
                # After "until": back to off.
                $next.StopAt = $null
                $next.AutoStopMin = 0
            }
            elseif ($index -eq $script:AutoStopChoices.Count - 1 -and -not $State.Running) {
                # Paused: a stop time would survive the resume, so the cycle goes back to off.
                $next.AutoStopMin = 0
            }
            elseif ($index -eq $script:AutoStopChoices.Count - 1) {
                # After the last fixed choice comes "until HH:mm", typed in the window.
                # The 4h countdown stays on (same base) so Esc gives it back; Enter turns it into the stop time.
                $next.AutoStopBaseMs = $State.AutoStopBaseMs
                $next.Mode = 'stop-time'
                $next.StopInput = ''
                $next.StopInvalid = $false
            }
            else {
                $next.AutoStopMin = $script:AutoStopChoices[$index + 1]
            }
            return $next
        }
        'stop-time-back' {
            $next = Copy-AwakeState $State
            if ($State.StopInput.Length -gt 0) { $next.StopInput = $State.StopInput.Substring(0, $State.StopInput.Length - 1) }
            $next.StopInvalid = $false
            return $next
        }
        'stop-time-cancel' {
            $next = Copy-AwakeState $State
            $next.Mode = 'run'
            $next.StopInput = ''
            $next.StopInvalid = $false
            return $next
        }
        'stop-time-ok' {
            $deadline = Get-StopDeadline $State.StopInput $Wall
            $next = Copy-AwakeState $State
            if (-not $deadline) { $next.StopInvalid = $true; return $next }
            # Only while running: a stop time set while paused would pause again right after the resume.
            if ($State.Running) { $next.StopAt = $deadline }
            $next.AutoStopMin = 0
            $next.Mode = 'run'
            $next.StopInput = ''
            $next.StopInvalid = $false
            return $next
        }
        'auto-stop' {
            if ($State.Running) { return Reset-AwakeClock (Stop-AwakeClock $State $NowMs) }
        }
        'cycle-language' {
            $next = Copy-AwakeState $State
            $next.Language = Get-NextLanguage $State.Language $State.Languages
            return $next
        }
        'quit' { return Stop-AwakeClock $State $NowMs }
        'uninstall-ask' {
            $next = Copy-AwakeState $State
            if ($State.CanUninstall) { $next.Mode = 'confirm-uninstall' }
            return $next
        }
        'uninstall-cancel' {
            $next = Copy-AwakeState $State
            $next.Mode = 'run'
            return $next
        }
        'uninstall' { return Stop-AwakeClock $State $NowMs }
    }
    Copy-AwakeState $State
}

# Moves to the next state and applies its power flags through SetPower.
# When SetPower throws, the old state stays with the error, so the screen
# never says "awake" while Windows can sleep.
function Invoke-Transition($State, [string]$Action, [long]$NowMs, [scriptblock]$SetPower, [scriptblock]$Log, [datetime]$Wall = [datetime]::MinValue) {
    $next = Get-NextState $State $Action $NowMs $Wall
    $next.Error = $null
    $flags = Get-PowerFlags $next
    if ($flags -eq (Get-PowerFlags $State)) { return $next }
    try {
        & $SetPower $flags | Out-Null
        return $next
    }
    catch {
        & $Log "action '$Action' failed: $_"
        $kept = Copy-AwakeState $State
        $kept.Error = "$_"
        return $kept
    }
}

# The auto-stop time left in ms: 0 when it is off or an until-time is set.
function Get-AutoStopRemainingMs($State, [long]$NowMs) {
    if ($State.StopAt -or $State.AutoStopMin -le 0) { return [long]0 }
    [long][math]::Max(0, $State.AutoStopMin * 60000 - ((Get-ActiveMs $State $NowMs) - $State.AutoStopBaseMs))
}

# The smallest choice strictly above the time left, or 0 when the cycle moves on as usual
# (no countdown, the last choice is set, a minute or less has passed since the choice, or the time left is above the largest choice).
function Get-NearestAutoStopChoice($State, [long]$NowMs) {
    if ($State.StopAt -or $State.AutoStopMin -le 0) { return 0 }
    if ($State.AutoStopMin -eq $script:AutoStopChoices[-1]) { return 0 }
    $left = Get-AutoStopRemainingMs $State $NowMs
    # Right after a set or reset the countdown is still full: keep the plain cycle so a double press advances.
    if ($State.AutoStopMin * 60000 - $left -lt $script:SecondsOnlyMs) { return 0 }
    foreach ($choice in $script:AutoStopChoices) {
        if ($choice -gt 0 -and $choice * 60000 -gt $left) { return [int]$choice }
    }
    0
}

# The countdown for the screen: rounded up (minute, or second under a minute) and padded to the
# widest preset ('4h 00min') so the box keeps its width as the text shrinks.
function Format-AutoStopLeft([long]$Ms) {
    $step = if ($Ms -le $script:SecondsOnlyMs) { 1000 } else { 60000 }
    $up = [long]([math]::Ceiling($Ms / $step) * $step)
    (Format-Elapsed $up).PadRight(8)
}

# True when the auto-stop is on and its time has passed while running.
function Test-AutoStopDue($State, [long]$NowMs) {
    if (-not $State.Running -or $State.AutoStopMin -le 0) { return $false }
    ((Get-ActiveMs $State $NowMs) - $State.AutoStopBaseMs) -ge ($State.AutoStopMin * 60000)
}

# Pauses through the transition when the auto-stop is due. When the power call fails the
# state stays running, so the auto-stop turns itself off: it must not retry every loop.
function Invoke-AutoStopTick($State, [long]$NowMs, [scriptblock]$SetPower, [scriptblock]$Log) {
    # Suspended while the stop time is typed: pausing now would lose the typed time on Enter.
    if ($State.Mode -eq 'stop-time') { return $State }
    if (-not (Test-AutoStopDue $State $NowMs)) { return $State }
    & $Log ('auto-stop after {0}' -f (Format-AutoStop $State.AutoStopMin))
    $next = Invoke-Transition $State 'auto-stop' $NowMs $SetPower $Log
    if ($next.Running) { $next.AutoStopMin = 0 }
    $next
}

# The next time of day HH:mm (24 h) on or after Wall: a time that is past or now means tomorrow.
# Gives $null when Time is not a valid HH:mm.
function Get-StopDeadline([string]$Time, [datetime]$Wall) {
    $match = [regex]::Match($Time, '^([01]?[0-9]|2[0-3]):([0-5][0-9])$')
    if (-not $match.Success) { return $null }
    $deadline = $Wall.Date.AddHours([int]$match.Groups[1].Value).AddMinutes([int]$match.Groups[2].Value)
    if ($deadline -le $Wall) { $deadline = $deadline.AddDays(1) }
    $deadline
}

# Gives the state with the stop time Time, or the same state when Time is not a valid HH:mm.
function Set-StopAt($State, [string]$Time, [datetime]$Wall) {
    if (-not $State.Running) { return $State }
    $deadline = Get-StopDeadline $Time $Wall
    if (-not $deadline) { return $State }
    $next = Copy-AwakeState $State
    $next.StopAt = $deadline
    $next
}

# Adds one typed character; the text holds at most 5 characters (HH:mm).
# The colon is forced: the 2nd digit adds it, a typed colon after it is ignored, and a digit typed
# at length 2 without a colon (after Backspace) puts it back. A delete never re-adds it by itself.
function Add-StopTimeChar($State, [string]$Char) {
    $next = Copy-AwakeState $State
    $text = $State.StopInput
    if ($Char -eq ':') {
        if (-not $text.Contains(':')) { $text += $Char }
    } else {
        if ($text.Length -eq 2 -and -not $text.Contains(':')) { $text += ':' }
        $text += $Char
        if ($text.Length -eq 2 -and -not $text.Contains(':')) { $text += ':' }
    }
    if ($text.Length -le 5) { $next.StopInput = $text }
    $next.StopInvalid = $false
    $next
}

# True when a stop time is set, the app runs and the wall clock has reached it.
function Test-StopAtDue($State, [datetime]$Wall) {
    if (-not $State.Running -or -not $State.StopAt) { return $false }
    $Wall -ge $State.StopAt
}

# Pauses through the transition when the stop time is due. Like the auto-stop, a failed power
# call turns the stop time off, so it never retries every loop.
function Invoke-StopAtTick($State, [long]$NowMs, [datetime]$Wall, [scriptblock]$SetPower, [scriptblock]$Log) {
    if (-not (Test-StopAtDue $State $Wall)) { return $State }
    & $Log ('stop time {0:HH:mm} reached' -f $State.StopAt)
    $next = Invoke-Transition $State 'auto-stop' $NowMs $SetPower $Log
    if ($next.Running) { $next.StopAt = $null }
    $next
}

# "30min", "1h", "2h": the choices are whole minutes or whole hours.
function Format-AutoStop([int]$Minutes) {
    if ($Minutes % 60 -eq 0) { return '{0}h' -f ($Minutes / 60) }
    '{0}min' -f $Minutes
}

# How long the loop waits before the next draw: a pause moves nothing but the window size.
function Get-LoopDelayMs($State) {
    if ($State.Running) { return 200 }
    1000
}

function Test-KeyPressDue($State, [long]$NowMs) {
    if (-not $State.KeyPress -or -not $State.Running) { return $false }
    if ($null -eq $State.LastKeyMs) { return $true }
    ($NowMs - $State.LastKeyMs) -ge $script:KeyPressIntervalMs
}

# Presses the key through PressKey when a press is due.
# A failure also records the time, so the retry waits a full interval
# instead of logging on every loop. A success clears only an F15 error,
# so a power error stays on the screen.
function Invoke-KeyPressTick($State, [long]$NowMs, [scriptblock]$PressKey, [scriptblock]$Log) {
    if (-not (Test-KeyPressDue $State $NowMs)) { return $State }
    $next = Copy-AwakeState $State
    $next.LastKeyMs = $NowMs
    try {
        & $PressKey | Out-Null
        if ($next.Error -and $next.Error.StartsWith($script:KeyPressErrorPrefix)) { $next.Error = $null }
    }
    catch {
        $next.Error = "$script:KeyPressErrorPrefix$_"
        & $Log $next.Error
    }
    $next
}

function Split-HoursMinutes([long]$Ms) {
    $totalMinutes = [long][math]::Floor([math]::Max($Ms, 0) / 60000)
    @([long][math]::Floor($totalMinutes / 60), [long]($totalMinutes % 60))
}

# The first minute counts in seconds, so a fresh start shows it is alive. The title is
# shorter than the screen text: "1h20" instead of "1h 20min".
$script:HourFormat = @{ screen = '{0}h {1:00}min'; title = '{0}h{1:00}' }

function Format-Elapsed([long]$Ms, [ValidateSet('screen', 'title')][string]$Style = 'screen') {
    if ($Ms -lt $script:SecondsOnlyMs) { return '{0}s' -f [long][math]::Floor([math]::Max($Ms, 0) / 1000) }
    $h, $m = Split-HoursMinutes $Ms
    if ($h -eq 0) { return '{0}min' -f $m }
    $script:HourFormat[$Style] -f $h, $m
}

# The glyph stays first in code: it is not part of the translated words.
function Get-WindowTitle($State, [long]$NowMs, $Text) {
    if (-not $State.Running) {
        return '{0} {1}' -f $script:Glyph.Sleeping, (Format-Text $Text 'TitlePaused')
    }
    '{0} {1} {2} {3}' -f $script:Glyph.Coffee, (Format-Text $Text 'TitleAwake'), $script:Glyph.EnDash, (Format-Elapsed (Get-ActiveMs $State $NowMs) 'title')
}

# The line follows the active time, not chance, so it never jumps between redraws.
# Lines comes from the language table, so each language can have its own number of lines.
function Get-HumorLine([long]$ActiveMs, [string[]]$Lines) {
    $index = [long][math]::Floor([math]::Max($ActiveMs, 0) / $script:HumorIntervalMs) % $Lines.Count
    $Lines[$index]
}

function Get-SpinnerFrames([bool]$Fancy) {
    if ($Fancy) {
        return @(0x280B, 0x2819, 0x2839, 0x2838, 0x283C, 0x2834, 0x2826, 0x2827, 0x2807, 0x280F) |
            ForEach-Object { Get-Glyph $_ }
    }
    @('|', '/', '-', '\')
}

# Driven by the active time, so the spinner freezes on pause with no extra state.
function Get-SpinnerFrame([long]$ActiveMs, [bool]$Fancy) {
    $frames = @(Get-SpinnerFrames $Fancy)
    $frames[[long][math]::Floor([math]::Max($ActiveMs, 0) / $script:SpinnerStepMs) % $frames.Count]
}

# The cells of one BMP character: 2 for a wide one, else 1.
function Get-CharWidth([int]$Code) {
    foreach ($range in $script:WideRanges) {
        if ($Code -ge $range[0] -and $Code -le $range[1]) { return 2 }
    }
    1
}

function Get-DisplayWidth([string]$Text) {
    $width = 0
    for ($i = 0; $i -lt $Text.Length; $i++) {
        if ([char]::IsHighSurrogate($Text[$i])) {
            $width += 2
            $i++
            continue
        }
        $code = [int]$Text[$i]
        if ($code -lt $script:WideStart) { $width++; continue }
        $width += Get-CharWidth $code
    }
    $width
}

# Pads by cells, not by characters: a Chinese character takes two cells.
function Format-Column([string]$Text, [int]$Width) {
    $Text + (' ' * [math]::Max(0, $Width - (Get-DisplayWidth $Text)))
}

# Everything the frame needs, already turned into text. Text is the language table: the
# frame reads its words from View.Text, so the frame never reads a file.
function Get-ViewModel($State, [long]$NowMs, [bool]$Fancy, $Text) {
    $activeMs = Get-ActiveMs $State $NowMs
    [pscustomobject]@{
        Running = [bool]$State.Running
        Display = [bool]$State.Display
        KeyPress = [bool]$State.KeyPress
        AutoStop = if ($State.StopAt -or $State.Mode -eq 'stop-time') { 1 } else { [int]$State.AutoStopMin }
        AutoStopText = if ($State.Mode -eq 'stop-time') { Format-Text $Text 'AutoStopUntil' @(($State.StopInput + '_').PadRight(5, '_')) } elseif ($State.StopAt) { Format-Text $Text 'AutoStopUntil' @(('{0:HH:mm}' -f $State.StopAt)) } elseif ($State.AutoStopMin -gt 0) { Format-AutoStopLeft (Get-AutoStopRemainingMs $State $NowMs) } else { '' }
        StopInput = [string]$State.StopInput
        StopInvalid = [bool]$State.StopInvalid
        Mode = $State.Mode
        CanUninstall = [bool]$State.CanUninstall
        Elapsed = Format-Elapsed $activeMs
        Humor   = Get-HumorLine $activeMs $Text.HumorLines
        Spinner = Get-SpinnerFrame $activeMs $Fancy
        Error   = $State.Error
        Fancy   = $Fancy
        Text    = $Text
        # The place of the language in the list (from 1) and the list size, for the [n/x] in the help.
        LanguageIndex = [array]::IndexOf(@($State.Languages), $State.Language) + 1
        LanguageCount = @($State.Languages).Count
    }
}

Export-ModuleMember -Function New-AwakeState, Get-ActiveMs, Start-AwakeClock, Stop-AwakeClock,
    Get-PowerFlags, Get-KeyAction, Get-NextState, Invoke-Transition, Test-KeyPressDue, Invoke-KeyPressTick, Test-AutoStopDue, Invoke-AutoStopTick, Get-StopDeadline, Set-StopAt, Test-StopAtDue, Invoke-StopAtTick, Format-AutoStop, Get-LoopDelayMs, Format-Elapsed, Get-WindowTitle,
    Get-HumorLine, Get-SpinnerFrame, Get-DisplayWidth, Format-Column, Get-ViewModel, Get-Glyph

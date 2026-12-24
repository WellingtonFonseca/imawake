Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot '..\src\ImAwake.Core.psm1') -Force
$text = Import-PowerShellDataFile -Path (Join-Path $PSScriptRoot '..\src\lang\en.psd1')

function New-Key([ConsoleKey]$Key, [char]$Char = [char]0, [switch]$Ctrl) {
    New-Object ConsoleKeyInfo $Char, $Key, $false, $false, ([bool]$Ctrl)
}

# Gives a list and a scriptblock that records each call in that list.
function New-Recorder {
    $calls = New-Object Collections.ArrayList
    $calls, { param($x) [void]$calls.Add($x) }.GetNewClosure()
}

$noLog = { param($m) }

function New-RunningState([long]$StartMs = 0) {
    Start-AwakeClock (New-AwakeState) $StartMs
}

$coffee = [char]::ConvertFromUtf32(0x2615)
$sleeping = [char]::ConvertFromUtf32(0x1F634)
$dash = [char]::ConvertFromUtf32(0x2013)

Describe 'New-AwakeState' {
    It 'starts stopped, with the screen option on and no time' {
        $s = New-AwakeState
        $s.Running | Should Be $false
        $s.Display | Should Be $true
        Get-ActiveMs $s 99999 | Should Be 0
        $s.Error | Should BeNullOrEmpty
    }
    It 'starts with F15 off and never pressed' {
        $s = New-AwakeState
        $s.KeyPress | Should Be $false
        $s.LastKeyMs | Should BeNullOrEmpty
    }
}

Describe 'Active time' {
    It 'counts while running' {
        $s = New-RunningState 1000
        Get-ActiveMs $s 61000 | Should Be 60000
    }
    It 'freezes while paused and goes on after resume' {
        $s = New-RunningState 0
        $s = Stop-AwakeClock $s 600000
        Get-ActiveMs $s 9999999 | Should Be 600000
        $s = Start-AwakeClock $s 2400000
        Get-ActiveMs $s 2700000 | Should Be 900000
    }
    It 'ignores a second start and a second stop' {
        $s = New-RunningState 0
        $s = Start-AwakeClock $s 300000
        Get-ActiveMs $s 600000 | Should Be 600000
        $s = Stop-AwakeClock $s 600000
        $s = Stop-AwakeClock $s 1200000
        Get-ActiveMs $s 1200000 | Should Be 600000
    }
    It 'never changes the state it receives' {
        $s = New-AwakeState
        $null = Start-AwakeClock $s 0
        $s.Running | Should Be $false
    }
}

Describe 'Get-PowerFlags' {
    It 'releases the request when stopped' {
        Get-PowerFlags (New-AwakeState) | Should Be 2147483648
    }
    It 'holds system and display when running with the screen option' {
        Get-PowerFlags (New-RunningState) | Should Be 2147483651
    }
    It 'holds only the system when the screen option is off' {
        $s = New-RunningState
        $s.Display = $false
        Get-PowerFlags $s | Should Be 2147483649
    }
    It 'releases the request when stopped even with the screen option on' {
        $s = Stop-AwakeClock (New-RunningState) 10
        Get-PowerFlags $s | Should Be 2147483648
    }
}

Describe 'Get-KeyAction' {
    It 'maps space to toggle-pause' { Get-KeyAction (New-Key Spacebar ' ') | Should Be 'toggle-pause' }
    It 'maps d to toggle-display' { Get-KeyAction (New-Key D 'd') | Should Be 'toggle-display' }
    It 'maps q to quit' { Get-KeyAction (New-Key Q 'q') | Should Be 'quit' }
    It 'maps Esc to quit' { Get-KeyAction (New-Key Escape) | Should Be 'quit' }
    It 'maps Ctrl+C to quit' { Get-KeyAction (New-Key C -Ctrl) | Should Be 'quit' }
    It 'ignores Ctrl with another key' { Get-KeyAction (New-Key D -Ctrl) | Should Be 'none' }
    It 'maps f to toggle-keypress' { Get-KeyAction (New-Key F 'f') | Should Be 'toggle-keypress' }
    It 'ignores Ctrl+F' { Get-KeyAction (New-Key F -Ctrl) | Should Be 'none' }
    It 'ignores other keys' { Get-KeyAction (New-Key X 'x') | Should Be 'none' }
}

Describe 'Get-NextState' {
    It 'pauses a running state and resets the timer' {
        $next = Get-NextState (New-RunningState 0) 'toggle-pause' 60000
        $next.Running | Should Be $false
        Get-ActiveMs $next 999999 | Should Be 0
    }
    It 'resumes a paused state with the timer from zero' {
        $paused = Get-NextState (New-RunningState 0) 'toggle-pause' 60000
        $next = Get-NextState $paused 'toggle-pause' 120000
        $next.Running | Should Be $true
        Get-ActiveMs $next 180000 | Should Be 60000
    }
    It 'flips the screen option and keeps the clock' {
        $next = Get-NextState (New-RunningState 0) 'toggle-display' 5000
        $next.Display | Should Be $false
        $next.Running | Should Be $true
    }
    It 'stops the clock on quit and keeps the time' {
        $next = Get-NextState (New-RunningState 0) 'quit' 5000
        $next.Running | Should Be $false
        Get-ActiveMs $next 999999 | Should Be 5000
    }
    It 'turns F15 on and makes a press due, keeping the clock and the screen option' {
        $s = New-RunningState 1000
        $s.LastKeyMs = 500
        $next = Get-NextState $s 'toggle-keypress' 5000
        $next.KeyPress | Should Be $true
        $next.LastKeyMs | Should BeNullOrEmpty
        $next.Running | Should Be $true
        $next.ResumedAtMs | Should Be 1000
        $next.Display | Should Be $true
    }
    It 'turns F15 off on the second toggle' {
        $s = Get-NextState (New-RunningState 0) 'toggle-keypress' 0
        $s = Get-NextState $s 'toggle-keypress' 0
        $s.KeyPress | Should Be $false
    }
    It 'keeps the state on an unknown action' {
        $s = New-RunningState 0
        $next = Get-NextState $s 'none' 5000
        $next.Running | Should Be $true
        $next.Display | Should Be $true
    }
}

Describe 'Invoke-Transition' {
    It 'applies the new flags and moves to the next state' {
        $applied, $set = New-Recorder
        $next = Invoke-Transition (New-AwakeState) 'toggle-pause' 0 $set $noLog
        $next.Running | Should Be $true
        $applied.Count | Should Be 1
        $applied[0] | Should Be 2147483651
    }
    It 'skips the Windows call when the flags do not change' {
        $applied, $set = New-Recorder
        $next = Invoke-Transition (New-AwakeState) 'toggle-display' 0 $set $noLog
        $next.Display | Should Be $false
        $applied.Count | Should Be 0
    }
    It 'keeps the old state with the error when the Windows call fails' {
        $logged, $log = New-Recorder
        $fail = { param($f) throw 'denied' }
        $running = New-RunningState 0
        $kept = Invoke-Transition $running 'toggle-pause' 5000 $fail $log
        $kept.Running | Should Be $true
        $kept.Error | Should Be 'denied'
        $logged[0] | Should Match "action 'toggle-pause' failed: denied"
    }
    It 'makes no Windows call for toggle-keypress' {
        $applied, $set = New-Recorder
        $next = Invoke-Transition (New-RunningState 0) 'toggle-keypress' 0 $set $noLog
        $next.KeyPress | Should Be $true
        $applied.Count | Should Be 0
    }
    It 'clears an old error on the next transition' {
        $s = New-RunningState 0
        $s.Error = 'old'
        $next = Invoke-Transition $s 'toggle-pause' 5000 { param($f) } $noLog
        $next.Error | Should BeNullOrEmpty
    }
}

Describe 'Format-Elapsed' {
    $cases = @(
        @{ Ms = -60000; Text = '0s' },
        @{ Ms = 0; Text = '0s' },
        @{ Ms = 999; Text = '0s' },
        @{ Ms = 1000; Text = '1s' },
        @{ Ms = 59999; Text = '59s' },
        @{ Ms = 60000; Text = '1min' },
        @{ Ms = 300000; Text = '5min' },
        @{ Ms = 3599000; Text = '59min' },
        @{ Ms = 3600000; Text = '1h 00min' },
        @{ Ms = 3900000; Text = '1h 05min' },
        @{ Ms = 94830000; Text = '26h 20min' }
    )
    It 'formats <Ms> ms as <Text>' -TestCases $cases {
        param($Ms, $Text)
        Format-Elapsed $Ms | Should BeExactly $Text
    }
}

Describe 'Format-Elapsed in the title style' {
    $cases = @(
        @{ Ms = -1; Text = '0s' },
        @{ Ms = 59999; Text = '59s' },
        @{ Ms = 60000; Text = '1min' },
        @{ Ms = 3599000; Text = '59min' },
        @{ Ms = 3600000; Text = '1h00' },
        @{ Ms = 7380000; Text = '2h03' }
    )
    It 'formats <Ms> ms as <Text>' -TestCases $cases {
        param($Ms, $Text)
        Format-Elapsed $Ms 'title' | Should BeExactly $Text
    }
    It 'rejects an unknown style' { { Format-Elapsed 1000 'wide' } | Should Throw }
}

Describe 'Get-WindowTitle' {
    It 'shows seconds in the first minute' {
        Get-WindowTitle (New-RunningState 0) 42000 $text | Should BeExactly "$coffee I'm awake! $dash 42s"
    }
    It 'still shows seconds at 59999 ms' {
        Get-WindowTitle (New-RunningState 0) 59999 $text | Should BeExactly "$coffee I'm awake! $dash 59s"
    }
    It 'switches to minutes at 60000 ms' {
        Get-WindowTitle (New-RunningState 0) 60000 $text | Should BeExactly "$coffee I'm awake! $dash 1min"
    }
    It 'shows minutes under one hour' {
        Get-WindowTitle (New-RunningState 0) 420000 $text | Should BeExactly "$coffee I'm awake! $dash 7min"
    }
    It 'shows hours and minutes' {
        Get-WindowTitle (New-RunningState 0) 4800000 $text | Should BeExactly "$coffee I'm awake! $dash 1h20"
    }
    It 'pads the minutes' {
        Get-WindowTitle (New-RunningState 0) 7380000 $text | Should BeExactly "$coffee I'm awake! $dash 2h03"
    }
    It 'says paused when stopped' {
        Get-WindowTitle (New-AwakeState) 0 $text | Should BeExactly "$sleeping ImAwake (paused)"
    }
    It 'takes the words from the text table and keeps the app name' {
        $other = @{ TitleAwake = 'Acordado!'; TitlePaused = '{app} (pausado)' }
        Get-WindowTitle (New-RunningState 0) 42000 $other | Should BeExactly "$coffee Acordado! $dash 42s"
        Get-WindowTitle (New-AwakeState) 0 $other | Should BeExactly "$sleeping ImAwake (pausado)"
    }
}

Describe 'Get-HumorLine' {
    $cases = @(
        @{ Ms = -1000; Line = "I'm awake! I'm awake!" },
        @{ Ms = 179999; Line = "I'm awake! I'm awake!" },
        @{ Ms = 180000; Line = 'Just resting my eyes...' },
        @{ Ms = 360000; Line = 'I was listening, I swear.' },
        @{ Ms = 540000; Line = 'Yes, I agree with the last point.' },
        @{ Ms = 720000; Line = "I'm awake! I'm awake!" }
    )
    It 'gives <Line> at <Ms> ms' -TestCases $cases {
        param($Ms, $Line)
        Get-HumorLine $Ms $text.HumorLines | Should BeExactly $Line
    }
    It 'picks from the list it gets, so a language can have another number of lines' {
        Get-HumorLine 180000 @('a', 'b', 'c') | Should BeExactly 'b'
        Get-HumorLine 540000 @('a', 'b', 'c') | Should BeExactly 'a'
    }
}

Describe 'Get-SpinnerFrame' {
    It 'moves every 200 ms, the same step as the main loop' {
        Get-SpinnerFrame 0 $false | Should Be '|'
        Get-SpinnerFrame 199 $false | Should Be '|'
        Get-SpinnerFrame 200 $false | Should Be '/'
        Get-SpinnerFrame 800 $false | Should Be '|'
    }
    It 'uses braille dots in fancy mode' {
        Get-SpinnerFrame 0 $true | Should Be ([char]0x280B).ToString()
        Get-SpinnerFrame 2000 $true | Should Be ([char]0x280B).ToString()
    }
    It 'freezes while paused, because the active time freezes' {
        $paused = Stop-AwakeClock (New-RunningState 0) 250
        $a = (Get-ViewModel $paused 1000 $false $text).Spinner
        $b = (Get-ViewModel $paused 5000 $false $text).Spinner
        $a | Should Be $b
    }
}

Describe 'Get-DisplayWidth' {
    It 'counts ASCII as one cell each' { Get-DisplayWidth 'abc' | Should Be 3 }
    It 'counts the coffee glyph as two cells' { Get-DisplayWidth "$coffee x" | Should Be 4 }
    It 'counts an emoji outside the BMP as two cells' { Get-DisplayWidth "$sleeping" | Should Be 2 }
    It 'counts box drawing as one cell' { Get-DisplayWidth ([char]0x2500).ToString() | Should Be 1 }
    It 'counts a Chinese character as two cells' { Get-DisplayWidth ([char]0x4E2D).ToString() | Should Be 2 }
    It 'counts a Chinese text as two cells per character, a space as one' {
        Get-DisplayWidth (([char]0x4E2D).ToString() + ([char]0x6587) + ' a') | Should Be 6
    }
    It 'counts a full-width form and a CJK punctuation mark as two cells' {
        Get-DisplayWidth ([char]0xFF1A).ToString() | Should Be 2
        Get-DisplayWidth ([char]0x3002).ToString() | Should Be 2
    }
    It 'counts a Hangul syllable as two cells' { Get-DisplayWidth ([char]0xAC00).ToString() | Should Be 2 }
    It 'counts the characters just outside each wide range as one cell' {
        foreach ($code in 0x10FF, 0x2E7F, 0xA4D0, 0xABFF, 0xD7A4, 0xF8FF, 0xFB00, 0xFE2F, 0xFE50, 0xFF61, 0xFFE7) {
            Get-DisplayWidth ([char]$code).ToString() | Should Be 1
        }
    }
    It 'counts the first and the last character of each wide range as two cells' {
        foreach ($code in 0x1100, 0x115F, 0x2E80, 0xA4CF, 0xAC00, 0xD7A3, 0xF900, 0xFAFF, 0xFE30, 0xFE4F, 0xFF00, 0xFF60, 0xFFE0, 0xFFE6) {
            Get-DisplayWidth ([char]$code).ToString() | Should Be 2
        }
    }
}

Describe 'Format-Column' {
    It 'pads a text with spaces up to the width' { Format-Column 'ab' 5 | Should Be 'ab   ' }
    It 'counts a Chinese character as two cells' { Format-Column ([char]0x7528).ToString() 5 | Should Be (([char]0x7528).ToString() + '   ') }
    It 'never cuts a text that is wider than the column' { Format-Column 'abcdef' 3 | Should Be 'abcdef' }
}

Describe 'Get-ViewModel' {
    It 'turns the state into text' {
        $s = New-RunningState 0
        $s.Error = 'boom'
        $v = Get-ViewModel $s 4800000 $false $text
        $v.Running | Should Be $true
        $v.Display | Should Be $true
        $v.Elapsed | Should Be '1h 20min'
        $v.Humor | Should Be 'I was listening, I swear.'
        $v.Error | Should Be 'boom'
        $v.Fancy | Should Be $false
        $v.KeyPress | Should Be $false
    }
    It 'carries the text table and takes the humor line from it' {
        $other = @{ HumorLines = @('x', 'y') }
        $v = Get-ViewModel (New-RunningState 0) 180000 $false $other
        $v.Humor | Should Be 'y'
        [object]::ReferenceEquals($v.Text, $other) | Should Be $true
    }
    It 'shows F15 on' {
        $s = Get-NextState (New-RunningState 0) 'toggle-keypress' 0
        (Get-ViewModel $s 0 $false $text).KeyPress | Should Be $true
    }
}

function New-KeyPressState([long]$StartMs = 0, $LastKeyMs = $null) {
    $s = Get-NextState (New-RunningState $StartMs) 'toggle-keypress' $StartMs
    $s.LastKeyMs = $LastKeyMs
    $s
}

Describe 'Test-KeyPressDue' {
    It 'is false with F15 off' {
        Test-KeyPressDue (New-RunningState 0) 999999 | Should Be $false
    }
    It 'is false while paused, even when a press is due' {
        $s = Stop-AwakeClock (New-KeyPressState 0) 1000
        Test-KeyPressDue $s 999999 | Should Be $false
    }
    It 'is true when running with F15 on and never pressed' {
        Test-KeyPressDue (New-KeyPressState 0) 0 | Should Be $true
    }
    It 'is false 1 ms before 59 s' {
        Test-KeyPressDue (New-KeyPressState 0 1000) 59999 | Should Be $false
    }
    It 'is true at 59 s' {
        Test-KeyPressDue (New-KeyPressState 0 1000) 60000 | Should Be $true
    }
    It 'waits for the rest of the 59 s after a short pause' {
        $s = New-KeyPressState 0 1000
        $s = Stop-AwakeClock $s 10000
        $s = Start-AwakeClock $s 20000
        Test-KeyPressDue $s 59999 | Should Be $false
        Test-KeyPressDue $s 60000 | Should Be $true
    }
}

Describe 'Invoke-KeyPressTick' {
    It 'presses once and records the time' {
        $pressed, $press = New-Recorder
        $next = Invoke-KeyPressTick (New-KeyPressState 0) 7000 $press $noLog
        $pressed.Count | Should Be 1
        $next.LastKeyMs | Should Be 7000
    }
    It 'does not press when not due' {
        $pressed, $press = New-Recorder
        $next = Invoke-KeyPressTick (New-KeyPressState 0 1000) 2000 $press $noLog
        $pressed.Count | Should Be 0
        $next.LastKeyMs | Should Be 1000
    }
    It 'does not press while paused' {
        $pressed, $press = New-Recorder
        $s = Stop-AwakeClock (New-KeyPressState 0) 1000
        $null = Invoke-KeyPressTick $s 999999 $press $noLog
        $pressed.Count | Should Be 0
    }
    It 'keeps F15 on with the error when the press throws, and waits 59 s to retry' {
        $logged, $log = New-Recorder
        $next = Invoke-KeyPressTick (New-KeyPressState 0) 7000 { throw 'blocked' } $log
        $next.Error | Should Match 'F15 keypress failed: blocked'
        $next.LastKeyMs | Should Be 7000
        $next.KeyPress | Should Be $true
        $logged.Count | Should Be 1
        $logged[0] | Should Match 'F15 keypress failed: blocked'
    }
    It 'clears its own F15 error on the next success' {
        $s = Invoke-KeyPressTick (New-KeyPressState 0) 7000 { throw 'blocked' } $noLog
        $next = Invoke-KeyPressTick $s 66000 { } $noLog
        $next.Error | Should BeNullOrEmpty
    }
    It 'keeps a power error on success' {
        $s = New-KeyPressState 0
        $s.Error = 'SetThreadExecutionState failed'
        $next = Invoke-KeyPressTick $s 7000 { } $noLog
        $next.Error | Should Be 'SetThreadExecutionState failed'
    }
    It 'never changes the state it receives' {
        $s = New-KeyPressState 0
        $null = Invoke-KeyPressTick $s 7000 { } $noLog
        $s.LastKeyMs | Should BeNullOrEmpty
    }
}

Describe 'Get-KeyAction for uninstall' {
    It 'maps Ctrl+U to uninstall-ask' { Get-KeyAction (New-Key U -Ctrl) | Should Be 'uninstall-ask' }
    It 'ignores a plain u' { Get-KeyAction (New-Key U 'u') | Should Be 'none' }
    It 'ignores Ctrl+X' { Get-KeyAction (New-Key X -Ctrl) | Should Be 'none' }
    It 'maps y to uninstall while confirming' { Get-KeyAction (New-Key Y 'y') 'confirm-uninstall' | Should Be 'uninstall' }
    It 'maps n to uninstall-cancel while confirming' { Get-KeyAction (New-Key N 'n') 'confirm-uninstall' | Should Be 'uninstall-cancel' }
    It 'maps Esc to uninstall-cancel while confirming' { Get-KeyAction (New-Key Escape) 'confirm-uninstall' | Should Be 'uninstall-cancel' }
    It 'ignores other keys while confirming' {
        Get-KeyAction (New-Key X 'x') 'confirm-uninstall' | Should Be 'none'
        Get-KeyAction (New-Key Enter) 'confirm-uninstall' | Should Be 'none'
        Get-KeyAction (New-Key Spacebar ' ') 'confirm-uninstall' | Should Be 'none'
        Get-KeyAction (New-Key Q 'q') 'confirm-uninstall' | Should Be 'none'
    }
    It 'ignores Ctrl+Y and Ctrl+U while confirming' {
        Get-KeyAction (New-Key Y -Ctrl) 'confirm-uninstall' | Should Be 'none'
        Get-KeyAction (New-Key U -Ctrl) 'confirm-uninstall' | Should Be 'none'
    }
    It 'keeps Ctrl+C as quit while confirming' { Get-KeyAction (New-Key C -Ctrl) 'confirm-uninstall' | Should Be 'quit' }
    It 'rejects a bool as the mode, so an old caller fails loudly' {
        { Get-KeyAction (New-Key Y 'y') $true } | Should Throw
    }
    It 'keeps Esc as quit when not confirming' { Get-KeyAction (New-Key Escape) 'run' | Should Be 'quit' }
}

Describe 'Get-NextState for uninstall' {
    function New-InstalledState { $s = New-RunningState 0; $s.CanUninstall = $true; $s }
    It 'starts with no confirm and no uninstall' {
        $s = New-AwakeState
        $s.Mode | Should Be 'run'
        $s.CanUninstall | Should Be $false
    }
    It 'asks for the confirm on an installed copy and keeps the clock' {
        $next = Get-NextState (New-InstalledState) 'uninstall-ask' 5000
        $next.Mode | Should Be 'confirm-uninstall'
        $next.Running | Should Be $true
    }
    It 'ignores the ask on a copy that is not installed' {
        $next = Get-NextState (New-RunningState 0) 'uninstall-ask' 5000
        $next.Mode | Should Be 'run'
    }
    It 'clears the confirm on cancel' {
        $asked = Get-NextState (New-InstalledState) 'uninstall-ask' 5000
        (Get-NextState $asked 'uninstall-cancel' 6000).Mode | Should Be 'run'
    }
    It 'stops the clock on uninstall and keeps the time' {
        $next = Get-NextState (New-InstalledState) 'uninstall' 5000
        $next.Running | Should Be $false
        Get-ActiveMs $next 999999 | Should Be 5000
    }
    It 'does not touch the power request for ask and cancel' {
        $calls, $set = New-Recorder
        $ask = Invoke-Transition (New-InstalledState) 'uninstall-ask' 5000 $set $noLog
        Invoke-Transition $ask 'uninstall-cancel' 6000 $set $noLog | Out-Null
        $calls.Count | Should Be 0
    }
    It 'releases the power request on uninstall' {
        $calls, $set = New-Recorder
        Invoke-Transition (New-InstalledState) 'uninstall' 5000 $set $noLog | Out-Null
        $calls.Count | Should Be 1
        $calls[0] | Should Be (Get-PowerFlags (New-AwakeState))
    }
}

Describe 'Get-ViewModel for uninstall' {
    It 'passes the confirm and the installed flag' {
        $s = New-RunningState 0
        $s.CanUninstall = $true
        $s.Mode = 'confirm-uninstall'
        $v = Get-ViewModel $s 0 $false $text
        $v.Mode | Should Be 'confirm-uninstall'
        $v.CanUninstall | Should Be $true
    }
}

Describe 'The language key' {
    It 'maps l to cycle-language on the run screen' {
        Get-KeyAction (New-Key ([ConsoleKey]::L) 'l') 'run' | Should Be 'cycle-language'
    }
    It 'ignores l while the uninstall question shows' {
        Get-KeyAction (New-Key ([ConsoleKey]::L) 'l') 'confirm-uninstall' | Should Be 'none'
    }
    It 'ignores ctrl+l' {
        Get-KeyAction (New-Key ([ConsoleKey]::L) 'l' -Ctrl) 'run' | Should Be 'none'
    }
    It 'starts with no language and no language list' {
        $s = New-AwakeState
        $s.Language | Should Be ''
        @($s.Languages).Count | Should Be 0
    }
    It 'moves to the next language' {
        $s = New-RunningState 0
        $s.Language = 'en'
        $s.Languages = @('en', 'pt-BR')
        (Get-NextState $s 'cycle-language' 0).Language | Should Be 'pt-BR'
    }
    It 'wraps around to the first language' {
        $s = New-RunningState 0
        $s.Language = 'pt-BR'
        $s.Languages = @('en', 'pt-BR')
        (Get-NextState $s 'cycle-language' 0).Language | Should Be 'en'
    }
    It 'changes nothing else, and keeps the clock running' {
        $s = New-RunningState 0
        $s.Language = 'en'
        $s.Languages = @('en', 'pt-BR')
        $next = Get-NextState $s 'cycle-language' 5000
        $next.Running | Should Be $true
        $next.Display | Should Be $s.Display
        $next.KeyPress | Should Be $s.KeyPress
        $next.Mode | Should Be $s.Mode
        $next.ResumedAtMs | Should Be $s.ResumedAtMs
    }
    It 'keeps the same language when only one exists' {
        $s = New-RunningState 0
        $s.Language = 'en'
        $s.Languages = @('en')
        (Get-NextState $s 'cycle-language' 0).Language | Should Be 'en'
    }
    It 'does not touch the power flags through Invoke-Transition' {
        $s = New-RunningState 0
        $s.Language = 'en'
        $s.Languages = @('en', 'pt-BR')
        $calls = New-Object System.Collections.ArrayList
        $setPower = { param($Flags) [void]$calls.Add($Flags) }.GetNewClosure()
        $next = Invoke-Transition $s 'cycle-language' 0 $setPower { param($m) }
        $next.Language | Should Be 'pt-BR'
        $calls.Count | Should Be 0
    }
}

Describe 'Get-ViewModel language position' {
    It 'gives the position in the list, counted from 1, and the total' {
        $s = New-RunningState 0
        $s.Language = 'es'
        $s.Languages = @('en', 'es', 'pt-BR')
        $v = Get-ViewModel $s 0 $false $text
        $v.LanguageIndex | Should Be 2
        $v.LanguageCount | Should Be 3
    }
    It 'follows the language key' {
        $s = New-RunningState 0
        $s.Language = 'pt-BR'
        $s.Languages = @('en', 'es', 'pt-BR')
        $next = Get-NextState $s 'cycle-language' 0
        (Get-ViewModel $next 0 $false $text).LanguageIndex | Should Be 1
    }
    It 'gives 0 of 0 when the shell set no language list' {
        $v = Get-ViewModel (New-RunningState 0) 0 $false $text
        $v.LanguageIndex | Should Be 0
        $v.LanguageCount | Should Be 0
    }
    It 'counts a list of one language as 1 of 1' {
        $s = New-RunningState 0
        $s.Language = 'en'
        $s.Languages = @('en')
        $v = Get-ViewModel $s 0 $false $text
        $v.LanguageIndex | Should Be 1
        $v.LanguageCount | Should Be 1
    }
}

function New-AutoStopState([int]$Minutes, [long]$StartMs = 0) {
    $s = New-RunningState $StartMs
    for ($i = 0; $i -lt 5 -and $s.AutoStopMin -ne $Minutes; $i++) { $s = Get-NextState $s 'cycle-autostop' $StartMs }
    $s
}

Describe 'Auto-stop timer' {
    It 'maps the t key to cycle-autostop' {
        Get-KeyAction (New-Key ([ConsoleKey]::T) 't') | Should Be 'cycle-autostop'
    }
    It 'cycles off, 30 min, 1 h, 2 h, 4 h and back to off' {
        $s = New-RunningState 0
        $seen = @()
        for ($i = 0; $i -lt 5; $i++) { $s = Get-NextState $s 'cycle-autostop' 0; $seen += $s.AutoStopMin }
        ($seen -join ',') | Should Be '30,60,120,240,0'
    }
    It 'is not due 1 ms before the time and is due at the time' {
        $s = New-AutoStopState 30
        Test-AutoStopDue $s (30 * 60000 - 1) | Should Be $false
        Test-AutoStopDue $s (30 * 60000) | Should Be $true
    }
    It 'counts from the moment of the choice, not from the start' {
        $s = New-RunningState 0
        $s = Get-NextState $s 'cycle-autostop' 600000
        Test-AutoStopDue $s (600000 + 30 * 60000 - 1) | Should Be $false
        Test-AutoStopDue $s (600000 + 30 * 60000) | Should Be $true
    }
    It 'is never due when off' {
        Test-AutoStopDue (New-RunningState 0) 99999999 | Should Be $false
    }
    It 'pauses the app and drops the power flags when due' {
        $calls, $setPower = New-Recorder
        $s = New-AutoStopState 30
        $next = Invoke-AutoStopTick $s (30 * 60000) $setPower $noLog
        $next.Running | Should Be $false
        $calls.Count | Should Be 1
        [uint32]$calls[0] | Should Be ([uint32](Get-PowerFlags $next))
    }
    It 'does nothing before the time' {
        $calls, $setPower = New-Recorder
        $next = Invoke-AutoStopTick (New-AutoStopState 30) 1000 $setPower $noLog
        $next.Running | Should Be $true
        $calls.Count | Should Be 0
    }
    It 'resets the clock on the pause, so a resume counts from zero' {
        $s = New-AutoStopState 30
        $next = Invoke-AutoStopTick $s (30 * 60000) { } $noLog
        $next.AutoStopBaseMs | Should Be 0
        $next = Start-AwakeClock $next 9000000
        Get-ActiveMs $next 9000000 | Should Be 0
    }
    It 'turns itself off and logs when the power call fails, so it does not retry every loop' {
        $logCalls, $log = New-Recorder
        $s = New-AutoStopState 30
        $next = Invoke-AutoStopTick $s (30 * 60000) { throw 'blocked' } $log
        $next.Running | Should Be $true
        $next.AutoStopMin | Should Be 0
        Test-AutoStopDue $next (31 * 60000) | Should Be $false
        $logCalls.Count | Should BeGreaterThan 0
    }
    It 'formats whole minutes and whole hours' {
        Format-AutoStop 30 | Should Be '30min'
        Format-AutoStop 60 | Should Be '1h'
        Format-AutoStop 240 | Should Be '4h'
    }
    It 'shows the choice in the view model' {
        $s = New-AutoStopState 120
        $v = Get-ViewModel $s 0 $false $text
        $v.AutoStop | Should Be 120
        $v.AutoStopText.Trim() | Should Be (Format-Elapsed (120 * 60000))
    }
    It 'waits 200 ms while running and 1 s while paused' {
        Get-LoopDelayMs (New-RunningState 0) | Should Be 200
        Get-LoopDelayMs (Stop-AwakeClock (New-RunningState 0) 10) | Should Be 1000
    }
}

Describe 'Stop at a set time' {
    $wall = [datetime]'2026-12-24 10:00:00'
    It 'a time later today stops today' {
        $d = Get-StopDeadline '18:00' $wall
        $d | Should Be ([datetime]'2026-12-24 18:00:00')
    }
    It 'a time already past (or now) stops tomorrow' {
        Get-StopDeadline '09:30' $wall | Should Be ([datetime]'2026-12-25 09:30:00')
        Get-StopDeadline '10:00' $wall | Should Be ([datetime]'2026-12-25 10:00:00')
    }
    It 'refuses text that is not HH:mm' {
        foreach ($bad in @('', '25:00', '18:60', '1800', 'ab:cd', '18:0')) {
            Get-StopDeadline $bad $wall | Should Be $null
        }
    }
    It 'Set-StopAt sets the deadline while running and ignores bad text' {
        $s = New-RunningState 0
        (Set-StopAt $s '18:00' $wall).StopAt | Should Be ([datetime]'2026-12-24 18:00:00')
        (Set-StopAt $s 'xx' $wall).StopAt | Should Be $null
    }
    It 'Set-StopAt does nothing while paused' {
        $p = Stop-AwakeClock (New-RunningState 0) 10
        (Set-StopAt $p '18:00' $wall).StopAt | Should Be $null
    }
    It 'is due only at or after the stop time' {
        $s = Set-StopAt (New-RunningState 0) '18:00' $wall
        Test-StopAtDue $s ([datetime]'2026-12-24 17:59:59') | Should Be $false
        Test-StopAtDue $s ([datetime]'2026-12-24 18:00:00') | Should Be $true
    }
    It 'is never due without a stop time or when paused' {
        Test-StopAtDue (New-RunningState 0) ([datetime]'2030-01-01') | Should Be $false
        $s = Set-StopAt (New-RunningState 0) '18:00' $wall
        $p = Stop-AwakeClock $s 10
        Test-StopAtDue $p ([datetime]'2030-01-01') | Should Be $false
    }
    It 'pauses through the transition when due and clears the stop time' {
        $s = Set-StopAt (New-RunningState 0) '18:00' $wall
        $calls, $setPower = New-Recorder
        $next = Invoke-StopAtTick $s 1000 ([datetime]'2026-12-24 18:00:00') $setPower $noLog
        $next.Running | Should Be $false
        $calls.Count | Should BeGreaterThan 0
    }
    It 'does nothing before the stop time' {
        $s = Set-StopAt (New-RunningState 0) '18:00' $wall
        $next = Invoke-StopAtTick $s 1000 ([datetime]'2026-12-24 17:00:00') { } $noLog
        $next.Running | Should Be $true
        $next.StopAt | Should Be ([datetime]'2026-12-24 18:00:00')
    }
    It 'turns the stop time off when the power call fails, so it never retries' {
        $s = Set-StopAt (New-RunningState 0) '18:00' $wall
        $due = [datetime]'2026-12-24 18:00:00'
        $next = Invoke-StopAtTick $s 1000 $due { throw 'blocked' } $noLog
        $next.StopAt | Should Be $null
        Test-StopAtDue $next $due.AddMinutes(1) | Should Be $false
    }
    It 'cycle past the last fixed choice opens the time entry; typing and Enter set the stop time' {
        $s = New-AutoStopState 240
        $s = Get-NextState $s 'cycle-autostop' 0 $wall
        $s.Mode | Should Be 'stop-time'
        foreach ($c in '1','8',':','3','0') { $s = Get-NextState $s "stop-time-char:$c" 0 $wall }
        $s = Get-NextState $s 'stop-time-ok' 0 $wall
        $s.Mode | Should Be 'run'
        $s.StopAt | Should Be ([datetime]'2026-12-24 18:30:00')
    }
    It 'Enter with invalid text keeps the entry open and flags it' {
        $s = Get-NextState (New-AutoStopState 240) 'cycle-autostop' 0 $wall
        $s = Get-NextState $s 'stop-time-char:9' 0 $wall
        $s = Get-NextState $s 'stop-time-ok' 0 $wall
        $s.Mode | Should Be 'stop-time'
        $s.StopInvalid | Should Be $true
        $s.StopAt | Should Be $null
    }
    It 'Esc cancels the entry without a stop time' {
        $s = Get-NextState (New-AutoStopState 240) 'cycle-autostop' 0 $wall
        $s = Get-NextState $s 'stop-time-cancel' 0 $wall
        $s.Mode | Should Be 'run'
        $s.StopAt | Should Be $null
    }
    It 'the entry holds at most 5 characters' {
        $s = Get-NextState (New-AutoStopState 240) 'cycle-autostop' 0 $wall
        foreach ($c in '1','2',':','3','4','5','6') { $s = Get-NextState $s "stop-time-char:$c" 0 $wall }
        $s.StopInput | Should Be '12:34'
    }
    It 'typing two digits adds the colon by itself' {
        $s = Get-NextState (New-AutoStopState 240) 'cycle-autostop' 0 $wall
        foreach ($c in '1','8') { $s = Get-NextState $s "stop-time-char:$c" 0 $wall }
        $s.StopInput | Should Be '18:'
    }
    It 'typing the colon after two digits does not double it' {
        $s = Get-NextState (New-AutoStopState 240) 'cycle-autostop' 0 $wall
        foreach ($c in '1','8',':','3','0') { $s = Get-NextState $s "stop-time-char:$c" 0 $wall }
        $s.StopInput | Should Be '18:30'
    }
    It 'a typed colon is ignored when the text already has one' {
        $s = Get-NextState (New-AutoStopState 240) 'cycle-autostop' 0 $wall
        foreach ($c in '1','8','3',':') { $s = Get-NextState $s "stop-time-char:$c" 0 $wall }
        $s.StopInput | Should Be '18:3'
    }
    It 'a digit typed after Backspace removed the colon puts the colon back' {
        $s = Get-NextState (New-AutoStopState 240) 'cycle-autostop' 0 $wall
        foreach ($c in '1','8') { $s = Get-NextState $s "stop-time-char:$c" 0 $wall }
        $s = Get-NextState $s 'stop-time-back' 0 $wall
        $s.StopInput | Should Be '18'
        $s = Get-NextState $s 'stop-time-char:3' 0 $wall
        $s.StopInput | Should Be '18:3'
    }
    It 'a typed digit clears the invalid flag' {
        $s = Get-NextState (New-AutoStopState 240) 'cycle-autostop' 0 $wall
        $s = Get-NextState $s 'stop-time-char:9' 0 $wall
        $s = Get-NextState $s 'stop-time-ok' 0 $wall
        $s.StopInvalid | Should Be $true
        $s = Get-NextState $s 'stop-time-char:1' 0 $wall
        $s.StopInvalid | Should Be $false
    }
    It 'cycle with a stop time set goes back to off' {
        $s = Set-StopAt (New-RunningState 0) '18:00' $wall
        $s = Get-NextState $s 'cycle-autostop' 0 $wall
        $s.StopAt | Should Be $null
        $s.AutoStopMin | Should Be 0
    }
    It 'cycle past the last choice while paused goes back to off and opens no entry' {
        $p = Stop-AwakeClock (New-AutoStopState 240) 10
        $p = Get-NextState $p 'cycle-autostop' 20 $wall
        $p.Mode | Should Be 'run'
        $p.AutoStopMin | Should Be 0
    }
    It 'keeps the auto-stop on in the view model while the stop-time prompt is open' {
        # Arrange
        $s = New-AutoStopState 240
        # Act
        $s = Get-NextState $s 'cycle-autostop' 0 $wall
        $v = Get-ViewModel $s 0 $false $text
        # Assert
        $s.Mode | Should Be 'stop-time'
        $v.AutoStop | Should Be 1
        $v.AutoStopText | Should Match '__'
    }
    It 'Esc from the stop-time prompt gives the 4h countdown back' {
        # Arrange
        $s = Get-NextState (New-AutoStopState 240) 'cycle-autostop' 0 $wall
        # Act
        $s = Get-NextState $s 'stop-time-cancel' 0 $wall
        # Assert
        $s.Mode | Should Be 'run'
        $s.AutoStopMin | Should Be 240
        $s.StopAt | Should Be $null
        (Get-ViewModel $s 0 $false $text).AutoStop | Should Be 240
    }
    It 'Enter with a valid time swaps the countdown for the stop time' {
        # Arrange
        $s = Get-NextState (New-AutoStopState 240) 'cycle-autostop' 0 $wall
        foreach ($c in '1','8',':','3','0') { $s = Get-NextState $s "stop-time-char:$c" 0 $wall }
        # Act
        $s = Get-NextState $s 'stop-time-ok' 0 $wall
        # Assert
        $s.AutoStopMin | Should Be 0
        $s.StopAt | Should Be ([datetime]'2026-12-24 18:30:00')
    }
    It 'the auto-stop does not pause while the stop-time prompt is open, even past the 4h deadline' {
        # Arrange
        $s = Get-NextState (New-AutoStopState 240) 'cycle-autostop' 0 $wall
        $calls, $setPower = New-Recorder
        # Act
        $next = Invoke-AutoStopTick $s (241 * 60000) $setPower $noLog
        # Assert
        $next.Running | Should Be $true
        $next.Mode | Should Be 'stop-time'
        $calls.Count | Should Be 0
    }
    It 'shows the typed stop time padded to 6 characters in the view model' {
        # Arrange
        $s = Get-NextState (New-AutoStopState 240) 'cycle-autostop' 0 $wall
        foreach ($c in '1','8') { $s = Get-NextState $s "stop-time-char:$c" 0 $wall }
        # Act
        $v = Get-ViewModel $s 0 $false $text
        # Assert
        $v.AutoStopText | Should Match '18:___'
    }
    It 'the t key can still turn the auto-stop off after the stop-time prompt was cancelled with Esc' {
        # Arrange
        $s = Get-NextState (New-AutoStopState 240) 'cycle-autostop' 0 $wall
        $s = Get-NextState $s 'stop-time-cancel' 0 $wall
        # Act
        for ($i = 0; $i -lt 3 -and $s.AutoStopMin -ne 0; $i++) {
            $s = Get-NextState $s 'cycle-autostop' 0 $wall
            if ($s.Mode -eq 'stop-time') { $s = Get-NextState $s 'stop-time-cancel' 0 $wall }
        }
        # Assert
        $s.AutoStopMin | Should Be 0
    }
    It 'shows the stop time in the view model' {
        $s = Set-StopAt (New-RunningState 0) '18:00' $wall
        (Get-ViewModel $s 0 $false $text).AutoStopText | Should Match '18:00'
    }
}


Describe 'Auto-stop countdown and smart t key' {
    It 'counts down the time left in the view model as the clock runs' {
        # Arrange
        $s = New-AutoStopState 60
        # Act
        $v = Get-ViewModel $s (25 * 60000) $false $text
        # Assert
        $v.AutoStopText.Trim() | Should Be (Format-Elapsed (35 * 60000))
    }
    It 'rounds the countdown up and shows seconds under a minute' {
        $s = New-AutoStopState 30
        $a = (Get-ViewModel $s 1 $false $text).AutoStopText.Trim()
        $b = (Get-ViewModel $s (30 * 60000 - 30000) $false $text).AutoStopText.Trim()
        $a | Should Be (Format-Elapsed (30 * 60000))
        $b | Should Be '30s'
    }
    It 'pads the countdown to a fixed width so the box does not move' {
        $short = (Get-ViewModel (New-AutoStopState 30) 0 $false $text).AutoStopText
        $long = (Get-ViewModel (New-AutoStopState 240) 0 $false $text).AutoStopText
        $short.Length | Should Be $long.Length
    }
    It 'jumps to 1h when t is pressed with 35 min left of a 1h timer' {
        $s = New-AutoStopState 60
        $next = Get-NextState $s 'cycle-autostop' (25 * 60000)
        $next.AutoStopMin | Should Be 60
    }
    It 'jumps to 30min when t is pressed with 24 min left of a 1h timer' {
        $s = New-AutoStopState 60
        $next = Get-NextState $s 'cycle-autostop' (36 * 60000)
        $next.AutoStopMin | Should Be 30
    }
    It 'restarts the countdown from the new choice after the jump' {
        $next = Get-NextState (New-AutoStopState 60) 'cycle-autostop' (36 * 60000)
        $v = Get-ViewModel $next (36 * 60000) $false $text
        $v.AutoStopText.Trim() | Should Be (Format-Elapsed (30 * 60000))
    }
    It 'advances the plain cycle on a quick double press' {
        $next = Get-NextState (New-AutoStopState 30) 'cycle-autostop' 1000
        $next.AutoStopMin | Should Be 60
    }
    It 'keeps the plain cycle from the last choice back to off' {
        $next = Get-NextState (New-AutoStopState 240) 'cycle-autostop' (3 * 3600000)
        $next.AutoStopMin | Should Be 0
    }
    It 'shows no countdown when the timer is off' {
        (Get-ViewModel (New-RunningState 0) 5000 $false $text).AutoStopText | Should Be ''
    }
}

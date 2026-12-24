Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot '..\src\ImAwake.Launch.psm1') -Force

$app = 'C:\Users\welli\Apps\ImAwake\ImAwake.ps1'
$ps = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'

Describe 'Get-LaunchArguments' {
    It 'gives the exact shortcut arguments: a new window and full paths' {
        Get-LaunchArguments $ps $app |
            Should BeExactly "-w new `"$ps`" -NoProfile -ExecutionPolicy Bypass -File `"$app`""
    }
}

Describe 'Test-AppCommandLine' {
    It 'matches the quoted path' {
        Test-AppCommandLine "`"$ps`" -NoProfile -ExecutionPolicy Bypass -File `"$app`"" $app | Should Be $true
    }
    It 'matches the unquoted path at the end' {
        Test-AppCommandLine "powershell.exe -File $app" $app | Should Be $true
    }
    It 'matches the path followed by more arguments' {
        Test-AppCommandLine "powershell.exe -File $app -Plain" $app | Should Be $true
    }
    It 'matches the path in another case' {
        Test-AppCommandLine "powershell.exe -file $($app.ToUpperInvariant())" $app | Should Be $true
    }
    It 'rejects the CLI script in the same folder' {
        Test-AppCommandLine 'powershell.exe -File "C:\Users\welli\Apps\ImAwake\ImAwake.Cli.ps1"' $app | Should Be $false
    }
    It 'rejects the same file name in another folder' {
        Test-AppCommandLine 'powershell.exe -File "C:\Temp\imawake-dev\src\ImAwake.ps1"' $app | Should Be $false
    }
    It 'rejects a path that only starts the same' {
        Test-AppCommandLine "powershell.exe -File ${app}x" $app | Should Be $false
    }
    It 'rejects a missing command line' {
        Test-AppCommandLine $null $app | Should Be $false
        Test-AppCommandLine '' $app | Should Be $false
    }
}

Describe 'Format-Since' {
    $now = Get-Date -Year 2026 -Month 11 -Day 13 -Hour 15 -Minute 0 -Second 0
    It 'gives only the time for a start today' {
        Format-Since $now.Date.AddHours(10).AddMinutes(31) $now | Should BeExactly '10:31'
    }
    It 'adds the date for a start on another day' {
        Format-Since $now.Date.AddDays(-1).AddHours(23).AddMinutes(5) $now | Should BeExactly '2026-11-12 23:05'
    }
}

Describe 'Resolve-CliAction' {
    $cases = @(
        @{ Words = @(); Action = 'here' },
        @{ Words = @(''); Action = 'here' },
        @{ Words = @('window'); Action = 'window' },
        @{ Words = @('Window'); Action = 'window' },
        @{ Words = @('status'); Action = 'status' },
        @{ Words = @('STATUS'); Action = 'status' },
        @{ Words = @('help'); Action = 'help' },
        @{ Words = @('-?'); Action = 'help' },
        @{ Words = @('/?'); Action = 'help' },
        @{ Words = @('--help'); Action = 'help' },
        @{ Words = @('foo'); Action = 'usage-error' },
        @{ Words = @('-foo'); Action = 'usage-error' },
        @{ Words = @('status', 'now'); Action = 'usage-error' }
    )
    It 'maps <Words> to <Action>' -TestCases $cases {
        param($Words, $Action)
        Resolve-CliAction $Words | Should Be $Action
    }
    It 'maps no arguments at all to here' {
        Resolve-CliAction $null | Should Be 'here'
    }
}

Describe 'Get-UninstallArguments' {
    It 'opens a new window that starts in the work folder and runs the script' {
        Get-UninstallArguments 'C:\ps\powershell.exe' 'C:\App Dir\uninstall.ps1' 'C:\Temp' |
            Should BeExactly '-w new -d "C:\Temp" "C:\ps\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "C:\App Dir\uninstall.ps1"'
    }
}

Describe 'Start time file' {
    It 'reads back the time that was saved' {
        $path = Join-Path ([IO.Path]::GetTempPath()) 'ImAwake.Launch.Tests\started.txt'
        $time = (Get-Date '2026-03-04T10:20:30').ToLocalTime().AddHours(0); $time = [datetime]::SpecifyKind((Get-Date '2026-03-04T10:20:30'), 'Local')
        try {
            Save-StartTime $path $time
            $read = Read-StartTime $path
            $read.ToString('o') | Should Be $time.ToString('o')
        }
        finally { Remove-Item (Split-Path $path) -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'gives null for a missing file' {
        Read-StartTime (Join-Path ([IO.Path]::GetTempPath()) 'ImAwake.Launch.Tests\missing.txt') | Should Be $null
    }
    It 'gives null when the file holds no time' {
        $dir = Join-Path ([IO.Path]::GetTempPath()) 'ImAwake.Launch.Tests'
        $path = Join-Path $dir 'garbage.txt'
        try {
            New-Item -ItemType Directory -Force $dir | Out-Null
            Set-Content $path 'not a time'
            Read-StartTime $path | Should Be $null
        }
        finally { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Invoke-LogRotation' {
    $dir = Join-Path ([IO.Path]::GetTempPath()) 'ImAwake.Launch.Tests.Log'
    It 'moves a log over the limit to .old and replaces the older .old' {
        try {
            New-Item -ItemType Directory -Force $dir | Out-Null
            $log = Join-Path $dir 'imawake.log'
            Set-Content "$log.old" 'ancient'
            Set-Content $log ('x' * 200)
            Invoke-LogRotation $log 100 | Should Be $true
            Test-Path $log | Should Be $false
            (Get-Content "$log.old") | Should Be ('x' * 200)
        }
        finally { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'leaves a log at or under the limit alone' {
        try {
            New-Item -ItemType Directory -Force $dir | Out-Null
            $log = Join-Path $dir 'imawake.log'
            [IO.File]::WriteAllText($log, ('x' * 100))
            Invoke-LogRotation $log 100 | Should Be $false
            Test-Path $log | Should Be $true
            Test-Path "$log.old" | Should Be $false
        }
        finally { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
    It 'does nothing when there is no log' {
        Invoke-LogRotation (Join-Path $dir 'none.log') | Should Be $false
    }
}

Describe 'CLI stop time' {
    $cases = @(
        @{ Words = @('until', '18:00'); Action = 'here' },
        @{ Words = @('UNTIL', '9:05'); Action = 'here' },
        @{ Words = @('ate', '18:00'); Action = 'here' },
        @{ Words = @(('at' + [char]0x00E9), '18:00'); Action = 'here' },
        @{ Words = @('window', 'until', '18:00'); Action = 'window' },
        @{ Words = @('until'); Action = 'usage-error' },
        @{ Words = @('until', '25:00'); Action = 'usage-error' },
        @{ Words = @('until', '18'); Action = 'usage-error' },
        @{ Words = @('until', '18:00', 'now'); Action = 'usage-error' },
        @{ Words = @('status', 'until', '18:00'); Action = 'usage-error' },
        @{ Words = @('help', 'until', '18:00'); Action = 'usage-error' }
    )
    It 'maps <Words> to <Action>' -TestCases $cases {
        param($Words, $Action)
        Resolve-CliAction $Words | Should Be $Action
    }
    It 'gives the stop time of valid arguments and none otherwise' {
        Resolve-CliStop @('until', '18:00') | Should Be '18:00'
        Resolve-CliStop @('window', 'until', '07:30') | Should Be '07:30'
        Resolve-CliStop @('window') | Should Be $null
        Resolve-CliStop @('until', '99:99') | Should Be $null
    }
    It 'passes the stop time to the new window' {
        Get-LaunchArguments $ps $app '18:00' | Should BeExactly "-w new `"$ps`" -NoProfile -ExecutionPolicy Bypass -File `"$app`" -StopAt 18:00"
    }
}

# The Windows calls of ImAwake: the power request, the F15 keypress and the console VT mode.
# SetThreadExecutionState holds its state per thread. The app is one single-threaded
# loop, so every call comes from one thread; a guard checks it, because a call from
# another thread would leave the first request held or released by mistake.

Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot 'ImAwake.Text.psm1')

$script:PowerThreadId = $null
# The named power request: powercfg /requests shows its reason text, so the user can see
# which app keeps the PC awake. SetThreadExecutionState alone shows no name.
$script:PowerRequest = [IntPtr]::Zero
$script:ReasonText = [IntPtr]::Zero
# Set once the request failed: it is not tried again every tick.
$script:RequestFailed = $false
# Why it failed, for the caller to log (this module has no log).
$script:RequestError = $null
$script:RequestKinds = @{ Display = 0; System = 1 }
$script:RequestSet = @{ Display = $false; System = $false }
$script:EsSystem = [uint32]1
$script:EsDisplay = [uint32]2

function Initialize-Native {
    if ('ImAwake.Native' -as [type]) { return }
    Add-Type -Namespace ImAwake -Name Native -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true)]
public static extern uint SetThreadExecutionState(uint esFlags);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern IntPtr GetStdHandle(int nStdHandle);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);
// REASON_CONTEXT with the simple string form (Flags = 1); the union is as large as the detailed form.
[StructLayout(LayoutKind.Sequential)]
public struct REASON_CONTEXT { public uint Version; public uint Flags; public IntPtr SimpleReasonString; public uint Pad1; public uint Pad2; public IntPtr Pad3; }
[DllImport("kernel32.dll", SetLastError = true)]
public static extern IntPtr PowerCreateRequest(ref REASON_CONTEXT context);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool PowerSetRequest(IntPtr request, int requestType);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool PowerClearRequest(IntPtr request, int requestType);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool CloseHandle(IntPtr handle);
// The three wrappers read the error code here, because PowerShell work after the call can overwrite it.
public static IntPtr CreateRequest(IntPtr reason, out int error) {
    REASON_CONTEXT context = new REASON_CONTEXT();
    context.Version = 0;
    context.Flags = 1;
    context.SimpleReasonString = reason;
    IntPtr handle = PowerCreateRequest(ref context);
    error = Marshal.GetLastWin32Error();
    return handle;
}
public static bool SetRequest(IntPtr request, int requestType, out int error) {
    bool ok = PowerSetRequest(request, requestType);
    error = Marshal.GetLastWin32Error();
    return ok;
}
public static bool ClearRequest(IntPtr request, int requestType, out int error) {
    bool ok = PowerClearRequest(request, requestType);
    error = Marshal.GetLastWin32Error();
    return ok;
}
// MOUSEINPUT is the largest union member; without it cbSize is wrong and SendInput fails.
[StructLayout(LayoutKind.Sequential)]
public struct MOUSEINPUT { public int dx; public int dy; public uint mouseData; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
[StructLayout(LayoutKind.Sequential)]
public struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }
[StructLayout(LayoutKind.Explicit)]
public struct InputUnion { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
[StructLayout(LayoutKind.Sequential)]
public struct INPUT { public uint type; public InputUnion U; }
[DllImport("user32.dll", SetLastError = true)]
public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);
// Key down, then key up (KEYEVENTF_KEYUP = 2); without the up event the key stays held.
public static INPUT[] NewKeyTap(ushort vk) {
    INPUT[] inputs = new INPUT[2];
    inputs[0].type = 1;
    inputs[0].U.ki.wVk = vk;
    inputs[1].type = 1;
    inputs[1].U.ki.wVk = vk;
    inputs[1].U.ki.dwFlags = 2;
    return inputs;
}
// Reads the error code here, because PowerShell work after the call can overwrite it.
public static uint TapKey(ushort vk, out int error) {
    uint sent = SendInput(2, NewKeyTap(vk), Marshal.SizeOf(typeof(INPUT)));
    error = Marshal.GetLastWin32Error();
    return sent;
}
'@
}

# Mirrors the flags in the named request: system and display. A failure here never stops the
# app, because SetThreadExecutionState already keeps the PC awake; the name is a bonus.
function Sync-PowerRequest([uint32]$Flags) {
    if ($script:RequestFailed) { return }
    if ($script:PowerRequest -eq [IntPtr]::Zero -and ($Flags -band 3) -eq 0) { return }
    try {
        if ($script:PowerRequest -eq [IntPtr]::Zero) {
            if ($script:ReasonText -eq [IntPtr]::Zero) {
                $script:ReasonText = [Runtime.InteropServices.Marshal]::StringToHGlobalUni((Get-AppName))
            }
            $code = 0
            $handle = [ImAwake.Native]::CreateRequest($script:ReasonText, [ref]$code)
            # Failure gives 0 or INVALID_HANDLE_VALUE (-1).
            if ($handle -eq [IntPtr]::Zero -or $handle -eq [IntPtr]::new(-1)) {
                $script:RequestFailed = $true
                $script:RequestError = "power request not created (Windows error $code); only the thread state keeps the PC awake"
                return
            }
            $script:PowerRequest = $handle
        }
        $want = @{
            System  = (($Flags -band $script:EsSystem) -ne 0)
            Display = (($Flags -band $script:EsDisplay) -ne 0)
        }
        foreach ($kind in @('System', 'Display')) {
            if ($want[$kind] -eq $script:RequestSet[$kind]) { continue }
            $code = 0
            if ($want[$kind]) { $ok = [ImAwake.Native]::SetRequest($script:PowerRequest, $script:RequestKinds[$kind], [ref]$code) }
            else { $ok = [ImAwake.Native]::ClearRequest($script:PowerRequest, $script:RequestKinds[$kind], [ref]$code) }
            if ($ok) { $script:RequestSet[$kind] = $want[$kind]; continue }
            Stop-PowerRequest "power request $kind change failed (Windows error $code)"
            return
        }
    }
    catch { Stop-PowerRequest "power request failed: $_" }
}

# Gives up on the named request: records why once and drops the handle, so the PC is not
# held awake by a request that can no longer be cleared (Close also removes it in Windows).
function Stop-PowerRequest([string]$Reason) {
    $script:RequestFailed = $true
    $script:RequestError = "$Reason; only the thread state keeps the PC awake"
    try { Close-PowerRequest } catch { $script:RequestError += "; close failed: $_" }
}

# Gives the error once and forgets it, so the caller logs it the moment it happens.
function Read-PowerRequestError { $e = $script:RequestError; $script:RequestError = $null; $e }

# Frees the named request at exit. Closing the handle also drops it in Windows.
function Close-PowerRequest {
    if ($script:PowerRequest -ne [IntPtr]::Zero) {
        [ImAwake.Native]::CloseHandle($script:PowerRequest) | Out-Null
        $script:PowerRequest = [IntPtr]::Zero
        $script:RequestSet = @{ Display = $false; System = $false }
    }
    if ($script:ReasonText -ne [IntPtr]::Zero) {
        [Runtime.InteropServices.Marshal]::FreeHGlobal($script:ReasonText)
        $script:ReasonText = [IntPtr]::Zero
    }
}

# Sets the flags and gives the flags that were active before the call.
function Set-PowerState([uint32]$Flags) {
    $threadId = [Threading.Thread]::CurrentThread.ManagedThreadId
    if ($null -eq $script:PowerThreadId) { $script:PowerThreadId = $threadId }
    if ($threadId -ne $script:PowerThreadId) {
        throw "power call from thread $threadId; the request belongs to thread $script:PowerThreadId"
    }
    $previous = [ImAwake.Native]::SetThreadExecutionState($Flags)
    if ($previous -eq 0) {
        $code = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        throw ('SetThreadExecutionState(0x{0:X8}) failed with Windows error {1}' -f $Flags, $code)
    }
    Sync-PowerRequest $Flags
    [uint32]$previous
}

# Taps F15 (VK 0x7E): it resets the Windows idle timer, and almost no keyboard or app uses it.
function Send-F15Key {
    $code = 0
    $sent = [ImAwake.Native]::TapKey(0x7E, [ref]$code)
    if ($sent -ne 2) {
        throw ('SendInput(F15) sent {0} of 2 events; Windows error {1}' -f $sent, $code)
    }
}

# Turns on ANSI escape handling. powershell.exe does not always do it in a classic console window.
function Enable-VirtualTerminal {
    $stdout = [ImAwake.Native]::GetStdHandle(-11)
    $mode = [uint32]0
    if (-not [ImAwake.Native]::GetConsoleMode($stdout, [ref]$mode)) {
        throw ('GetConsoleMode failed with Windows error {0}' -f [Runtime.InteropServices.Marshal]::GetLastWin32Error())
    }
    if (-not [ImAwake.Native]::SetConsoleMode($stdout, ($mode -bor 4))) {
        throw ('SetConsoleMode failed with Windows error {0}' -f [Runtime.InteropServices.Marshal]::GetLastWin32Error())
    }
}

# One ImAwake per Windows session: the app holds this mutex while it runs, so it also tells
# that the app is gone. Gives the mutex, or $null when another process holds it.
# An abandoned mutex (the last owner was killed) is taken over. A mutex made by an elevated
# app refuses a normal process: that also means "runs".
function Lock-SingleInstance([int]$TimeoutMs = 0, [string]$Name = 'Local\ImAwake') {
    $mutex = $null
    try {
        $mutex = New-Object Threading.Mutex($false, $Name)
        if ($mutex.WaitOne($TimeoutMs)) { return $mutex }
    }
    catch [Threading.AbandonedMutexException] {
        return $mutex
    }
    catch [UnauthorizedAccessException] {
        return $null
    }
    if ($mutex) { $mutex.Dispose() }
    $null
}

# True when the app's mutex exists. It only opens the mutex (never owns it), so an app that
# starts at the same moment still gets the lock. No access also means "runs" (elevated app).
function Test-InstanceRunning([string]$Name = 'Local\ImAwake') {
    $opened = $null
    try {
        if ([Threading.Mutex]::TryOpenExisting($Name, [Security.AccessControl.MutexRights]::Synchronize, [ref]$opened)) {
            $opened.Dispose()
            return $true
        }
        return $false
    }
    catch [UnauthorizedAccessException] { return $true }
}

function Unlock-SingleInstance($Mutex) {
    if (-not $Mutex) { return }
    $Mutex.ReleaseMutex()
    $Mutex.Dispose()
}

Export-ModuleMember -Function Close-PowerRequest, Read-PowerRequestError, Lock-SingleInstance, Test-InstanceRunning, Unlock-SingleInstance, Initialize-Native, Set-PowerState, Send-F15Key, Enable-VirtualTerminal

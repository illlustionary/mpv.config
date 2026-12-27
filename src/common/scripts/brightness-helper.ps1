# brightness-helper.ps1
# Resident brightness helper for mpv (Windows PowerShell 5.1 compatible, no third-party dependencies).
# Started on demand by scripts/right-wheel-volume.lua and communicates through temp files:
#   CmdFile  : single line "<id> <delta>" or "<id> exit"
#   RespFile : single line "<id> ok <level> <ddc|wmi>" / "<id> unsupported" / "<id> error <message>"
# Channel policy (reference: WuGesture BrightnessController):
#   1) DDC/CI (dxva2.dll) read of the primary monitor, valid when max > min.
#   2) On DDC read / write / readback failure: drop the cached channel and try WMI once.
#   3) WMI via root\WMI WmiMonitorBrightness / WmiMonitorBrightnessMethods.WmiSetBrightness.
#   4) Otherwise unsupported (never falls back to gamma).

param(
    [Parameter(Mandatory = $true)][string]$CmdFile,
    [Parameter(Mandatory = $true)][string]$RespFile,
    [int]$ParentPid = 0
)

$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'

$script:CmdFile = $CmdFile
$script:RespFile = $RespFile
$script:Channel = 'unsupported'

# ---------- DDC/CI native wrapper (dxva2.dll + user32.dll) ----------
$ddcSource = @'
using System;
using System.Runtime.InteropServices;

public static class MpvBrightnessDdc
{
    [StructLayout(LayoutKind.Sequential)]
    private struct POINT
    {
        public int X;
        public int Y;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct PHYSICAL_MONITOR
    {
        public IntPtr hPhysicalMonitor;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
        public string szPhysicalMonitorDescription;
    }

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromPoint(POINT pt, uint dwFlags);

    [DllImport("dxva2.dll", SetLastError = true)]
    private static extern bool GetNumberOfPhysicalMonitorsFromHMONITOR(IntPtr hMonitor, out uint pdwNumberOfPhysicalMonitors);

    [DllImport("dxva2.dll", SetLastError = true)]
    private static extern bool GetPhysicalMonitorsFromHMONITOR(IntPtr hMonitor, uint dwPhysicalMonitorArraySize, [Out] PHYSICAL_MONITOR[] pPhysicalMonitorArray);

    [DllImport("dxva2.dll", SetLastError = true)]
    private static extern bool GetMonitorBrightness(IntPtr hMonitor, out uint pdwMinimumBrightness, out uint pdwCurrentBrightness, out uint pdwMaximumBrightness);

    [DllImport("dxva2.dll", SetLastError = true)]
    private static extern bool SetMonitorBrightness(IntPtr hMonitor, uint dwNewBrightness);

    [DllImport("dxva2.dll", SetLastError = true)]
    private static extern bool DestroyPhysicalMonitors(uint dwPhysicalMonitorArraySize, [In] PHYSICAL_MONITOR[] pPhysicalMonitorArray);

    private static IntPtr handle = IntPtr.Zero;
    private static PHYSICAL_MONITOR[] opened = null;
    private static uint openedCount = 0;

    public static void Close()
    {
        if (opened != null && openedCount > 0)
        {
            DestroyPhysicalMonitors(openedCount, opened);
        }
        opened = null;
        openedCount = 0;
        handle = IntPtr.Zero;
    }

    // Open physical monitors of the primary monitor (MonitorFromPoint((0,0), MONITOR_DEFAULTTOPRIMARY=1)),
    // then pick the first physical monitor that reports a valid brightness range (max > min).
    public static bool OpenAndProbe()
    {
        Close();
        POINT pt;
        pt.X = 0;
        pt.Y = 0;
        IntPtr hmon = MonitorFromPoint(pt, 1);
        if (hmon == IntPtr.Zero) return false;
        uint count = 0;
        if (!GetNumberOfPhysicalMonitorsFromHMONITOR(hmon, out count) || count == 0) return false;
        if (count > 16) count = 16;
        PHYSICAL_MONITOR[] monitors = new PHYSICAL_MONITOR[count];
        if (!GetPhysicalMonitorsFromHMONITOR(hmon, count, monitors)) return false;
        opened = monitors;
        openedCount = count;
        for (int i = 0; i < monitors.Length; i++)
        {
            IntPtr h = monitors[i].hPhysicalMonitor;
            if (h == IntPtr.Zero) continue;
            uint min, cur, max;
            if (GetMonitorBrightness(h, out min, out cur, out max) && max > min)
            {
                handle = h;
                return true;
            }
        }
        Close();
        return false;
    }

    public static bool TryRead(out uint min, out uint current, out uint max)
    {
        min = 0;
        current = 0;
        max = 0;
        if (handle == IntPtr.Zero) return false;
        if (!GetMonitorBrightness(handle, out min, out current, out max)) return false;
        return max > min;
    }

    public static bool TryWrite(uint value)
    {
        if (handle == IntPtr.Zero) return false;
        return SetMonitorBrightness(handle, value);
    }
}
'@

try {
    if (-not ('MpvBrightnessDdc' -as [type])) {
        Add-Type -TypeDefinition $ddcSource -Language CSharp -ErrorAction Stop
    }
} catch {
    # Add-Type failed: DDC is unavailable, WMI may still work.
}

# ---------- Response file (atomic replace via .tmp + Move-Item) ----------
function Write-Resp([string]$text) {
    try {
        $tmp = $script:RespFile + '.tmp'
        [System.IO.File]::WriteAllText($tmp, $text)
        for ($attempt = 0; $attempt -lt 5; $attempt++) {
            try {
                if ([System.IO.File]::Exists($script:RespFile)) {
                    Remove-Item -LiteralPath $script:RespFile -Force -ErrorAction SilentlyContinue
                }
                Move-Item -LiteralPath $tmp -Destination $script:RespFile -Force -ErrorAction Stop
                return
            } catch {
                Start-Sleep -Milliseconds 10
            }
        }
        # Last resort: overwrite the destination directly.
        [System.IO.File]::WriteAllText($script:RespFile, $text)
    } catch {
    }
}

# ---------- WMI channel ----------
function Read-WmiBrightness {
    try {
        $inst = Get-CimInstance -Namespace 'root/WMI' -ClassName 'WmiMonitorBrightness' -ErrorAction Stop | Select-Object -First 1
        if ($null -eq $inst) { return $null }
        $v = $inst.CurrentBrightness
        if ($null -eq $v) { return $null }
        $n = [int]$v
        if ($n -lt 0) { return $null }
        if ($n -gt 100) { $n = 100 }
        return $n
    } catch {
        return $null
    }
}

function Set-WmiBrightness([int]$target) {
    try {
        if ($target -lt 0) { $target = 0 }
        if ($target -gt 100) { $target = 100 }
        $inst = Get-CimInstance -Namespace 'root/WMI' -ClassName 'WmiMonitorBrightnessMethods' -ErrorAction Stop | Select-Object -First 1
        if ($null -eq $inst) { return $false }
        $res = Invoke-CimMethod -InputObject $inst -MethodName 'WmiSetBrightness' -Arguments @{ Timeout = [uint32]1; Brightness = [byte]$target } -ErrorAction Stop
        if ($null -eq $res) { return $false }
        if ($null -ne $res.ReturnValue -and [int]$res.ReturnValue -ne 0) { return $false }
        return $true
    } catch {
        return $false
    }
}

# ---------- DDC helpers ----------
function Convert-DdcToPercent([uint32]$value, [uint32]$min, [uint32]$max) {
    if ($max -le $min) {
        $n = [int]$value
        if ($n -lt 0) { $n = 0 }
        if ($n -gt 100) { $n = 100 }
        return $n
    }
    $v = [double]$value
    if ($v -lt $min) { $v = $min }
    if ($v -gt $max) { $v = $max }
    $p = [math]::Round(($v - $min) * 100.0 / ($max - $min), [MidpointRounding]::AwayFromZero)
    if ($p -lt 0) { $p = 0 }
    if ($p -gt 100) { $p = 100 }
    return [int]$p
}

function Invoke-DdcAdjust([int]$delta) {
    $result = @{ ok = $false; level = 0 }
    try {
        if (-not ('MpvBrightnessDdc' -as [type])) { return $result }
        [uint32]$min = 0
        [uint32]$cur = 0
        [uint32]$max = 0
        if (-not [MpvBrightnessDdc]::TryRead([ref]$min, [ref]$cur, [ref]$max)) { return $result }
        if ($max -le $min) { return $result }

        if ($delta -eq 0) {
            # delta 0: read-only probe, never write.
            $result.ok = $true
            $result.level = Convert-DdcToPercent $cur $min $max
            return $result
        }

        [int64]$target = [int64]$cur + $delta
        if ($target -lt $min) { $target = $min }
        if ($target -gt $max) { $target = $max }
        if (-not [MpvBrightnessDdc]::TryWrite([uint32]$target)) { return $result }

        # Poll readback up to 7 times x 30ms (~200ms) until it matches target.
        $tol = [math]::Max(1, [int][math]::Floor(($max - $min) / 100))
        for ($i = 0; $i -lt 7; $i++) {
            if ($i -gt 0) { Start-Sleep -Milliseconds 30 }
            [uint32]$rmin = 0
            [uint32]$rcur = 0
            [uint32]$rmax = 0
            if ([MpvBrightnessDdc]::TryRead([ref]$rmin, [ref]$rcur, [ref]$rmax) -and $rmax -gt $rmin) {
                if ([math]::Abs([int64]$rcur - $target) -le $tol) {
                    $result.ok = $true
                    $result.level = Convert-DdcToPercent $rcur $rmin $rmax
                    return $result
                }
            }
        }
        return $result
    } catch {
        return $result
    }
}

# ---------- WMI adjust ----------
function Invoke-WmiAdjust([int]$delta) {
    $result = @{ ok = $false; level = 0; error = $null }
    $cur = Read-WmiBrightness
    if ($null -eq $cur) { return $result }
    $cur = [int]$cur

    if ($delta -eq 0) {
        # delta 0: read-only probe, never write.
        $result.ok = $true
        $result.level = $cur
        return $result
    }

    $target = $cur + $delta
    if ($target -lt 0) { $target = 0 }
    if ($target -gt 100) { $target = 100 }

    if (-not (Set-WmiBrightness $target)) {
        $result.error = 'wmi-write-failed'
        return $result
    }

    # Poll readback up to 15 times x 35ms (~500ms) until it matches target.
    for ($i = 0; $i -lt 15; $i++) {
        if ($i -gt 0) { Start-Sleep -Milliseconds 35 }
        $rb = Read-WmiBrightness
        if ($null -ne $rb -and [math]::Abs([int]$rb - $target) -le 1) {
            $result.ok = $true
            $result.level = [int]$rb
            return $result
        }
    }
    $result.error = 'wmi-readback-mismatch'
    return $result
}

# ---------- Command dispatch ----------
function Invoke-Adjust([int]$id, [int]$delta) {
    if ($script:Channel -eq 'ddc') {
        $r = Invoke-DdcAdjust $delta
        if ($r.ok) {
            return "$id ok $($r.level) ddc"
        }
        # DDC read/write/readback failed (loose cable, monitor OSD lock, ...):
        # drop the cached channel and try WMI once.
        try { [MpvBrightnessDdc]::Close() } catch { }
        $wmiCur = Read-WmiBrightness
        if ($null -ne $wmiCur) {
            $script:Channel = 'wmi'
            $w = Invoke-WmiAdjust $delta
            if ($w.ok) {
                return "$id ok $($w.level) wmi"
            }
            if ($null -ne $w.error) {
                return "$id error $($w.error)"
            }
        }
        $script:Channel = 'unsupported'
        return "$id unsupported"
    }

    if ($script:Channel -eq 'wmi') {
        $w = Invoke-WmiAdjust $delta
        if ($w.ok) {
            return "$id ok $($w.level) wmi"
        }
        if ($null -ne $w.error) {
            return "$id error $($w.error)"
        }
        return "$id unsupported"
    }

    return "$id unsupported"
}

# ---------- Startup: probe channel ----------
$ddcOk = $false
try {
    if ('MpvBrightnessDdc' -as [type]) {
        $ddcOk = [MpvBrightnessDdc]::OpenAndProbe()
    }
} catch {
    $ddcOk = $false
}

if ($ddcOk) {
    $script:Channel = 'ddc'
} elseif ($null -ne (Read-WmiBrightness)) {
    $script:Channel = 'wmi'
} else {
    $script:Channel = 'unsupported'
}

# ---------- Main loop ----------
$lastId = -1
$lastParentCheck = [DateTime]::MinValue
$missingPolls = 0
$lastCmdKey = ''

while ($true) {
    $now = Get-Date
    if (($now - $lastParentCheck).TotalMilliseconds -ge 1000) {
        $lastParentCheck = $now
        if ($ParentPid -gt 0) {
            $parent = Get-Process -Id $ParentPid -ErrorAction SilentlyContinue
            if ($null -eq $parent) { break }
        }
    }

    if ([System.IO.File]::Exists($script:CmdFile)) {
        $missingPolls = 0
        # Cheap idle check: only read / parse the command file when its metadata changed.
        $cmdKey = $null
        try {
            $fi = New-Object System.IO.FileInfo -ArgumentList $script:CmdFile
            $stamp = $fi.LastWriteTimeUtc.Ticks
            $len = $fi.Length
            $cmdKey = "$stamp/$len"
        } catch {
            $cmdKey = $null
        }

        if ($null -ne $cmdKey -and $cmdKey -ne $lastCmdKey) {
            $text = $null
            $fs = $null
            $sr = $null
            try {
                # Share ReadWrite so the Lua side can rewrite the file at any time.
                $fs = [System.IO.File]::Open($script:CmdFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                $sr = New-Object System.IO.StreamReader -ArgumentList $fs
                $text = $sr.ReadToEnd()
            } catch {
                $text = $null
            } finally {
                if ($null -ne $sr) { try { $sr.Close() } catch { } }
                if ($null -ne $fs) { try { $fs.Close() } catch { } }
            }

            if ($null -eq $text) {
                # Read failed (e.g. file briefly locked): keep $lastCmdKey unchanged, retry next poll.
            } elseif ($text -match '^\s*$') {
                # Empty command file (initial state): record the key so the idle loop stays cheap.
                $lastCmdKey = $cmdKey
            } else {
                $m = [regex]::Match($text, '^\s*(\d+)\s+(\S.*?)\s*$')
                if ($m.Success) {
                    $id = 0
                    if ([int]::TryParse($m.Groups[1].Value, [ref]$id)) {
                        if ($id -gt $lastId) {
                            $lastId = $id
                            $arg = $m.Groups[2].Value
                            if ($arg -eq 'exit') {
                                break
                            }
                            $delta = 0
                            if ([int]::TryParse($arg, [ref]$delta)) {
                                $resp = Invoke-Adjust $id $delta
                                Write-Resp $resp
                            }
                        }
                        # Parsed and handled successfully: remember this version of the file.
                        $lastCmdKey = $cmdKey
                    }
                }
                # Parse failed (possibly half-written content): keep $lastCmdKey unchanged so the next poll retries.
            }
        }
    } else {
        $missingPolls++
        if ($missingPolls -ge 60) { break }
    }

    Start-Sleep -Milliseconds 35
}

# ---------- Cleanup ----------
try { [MpvBrightnessDdc]::Close() } catch { }
Remove-Item -LiteralPath $script:CmdFile -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $script:RespFile -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath ($script:RespFile + '.tmp') -Force -ErrorAction SilentlyContinue
exit 0

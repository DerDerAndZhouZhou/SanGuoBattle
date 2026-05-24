# HeroDefense PC 内测启动脚本
# 关闭本窗口 = 同时关闭游戏（Windows Job Object KILL_ON_JOB_CLOSE 内核级保证）

$Host.UI.RawUI.WindowTitle = "HeroDefense Log ($env:USERNAME) - 关本窗口同时退出游戏"

$exe = Join-Path $PSScriptRoot 'HeroDefense.exe'
$log = Join-Path $env:TEMP 'HeroDefense_output.log'

# 清空旧日志
Set-Content -Path $log -Value '' -Encoding UTF8

# === Windows Job Object：把游戏绑到本 PS 的生命周期（内核级保证）===
# 用户 2026-05-21 反馈：try/finally 在 X 关窗时不跑（Windows 强杀 conhost → PS 无清理时间）
# 改用 Job Object + KILL_ON_JOB_CLOSE：PS 进程持有 Job 句柄，PS 任何原因死掉 → OS 自动杀光 Job 内进程
$jobApi = @'
using System;
using System.Runtime.InteropServices;
public static class JobApi {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern IntPtr CreateJobObject(IntPtr a, string lpName);
    [DllImport("kernel32.dll", SetLastError=true)]
    public static extern bool SetInformationJobObject(IntPtr hJob, int infoType, IntPtr lpJobObjectInfo, uint cbJobObjectInfoLength);
    [DllImport("kernel32.dll", SetLastError=true)]
    public static extern bool AssignProcessToJobObject(IntPtr hJob, IntPtr hProcess);
}
[StructLayout(LayoutKind.Sequential)]
public struct JOBOBJECT_BASIC_LIMIT_INFORMATION {
    public Int64 PerProcessUserTimeLimit;
    public Int64 PerJobUserTimeLimit;
    public UInt32 LimitFlags;
    public UIntPtr MinimumWorkingSetSize;
    public UIntPtr MaximumWorkingSetSize;
    public UInt32 ActiveProcessLimit;
    public Int64 Affinity;
    public UInt32 PriorityClass;
    public UInt32 SchedulingClass;
}
[StructLayout(LayoutKind.Sequential)]
public struct IO_COUNTERS {
    public UInt64 ReadOperationCount;
    public UInt64 WriteOperationCount;
    public UInt64 OtherOperationCount;
    public UInt64 ReadTransferCount;
    public UInt64 WriteTransferCount;
    public UInt64 OtherTransferCount;
}
[StructLayout(LayoutKind.Sequential)]
public struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION {
    public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
    public IO_COUNTERS IoInfo;
    public UIntPtr ProcessMemoryLimit;
    public UIntPtr JobMemoryLimit;
    public UIntPtr PeakProcessMemoryUsed;
    public UIntPtr PeakJobMemoryUsed;
}
'@

if (-not ('JobApi' -as [type])) {
    Add-Type -TypeDefinition $jobApi -Language CSharp | Out-Null
}

$job = [JobApi]::CreateJobObject([IntPtr]::Zero, "HeroDefenseJob_$PID")
if ($job -eq [IntPtr]::Zero) {
    $e = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
    Write-Host "[Launcher] CreateJobObject FAILED Win32Error=$e" -ForegroundColor Red
}
$info = New-Object JOBOBJECT_EXTENDED_LIMIT_INFORMATION
$info.BasicLimitInformation.LimitFlags = 0x2000   # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
$size = [System.Runtime.InteropServices.Marshal]::SizeOf([type]'JOBOBJECT_EXTENDED_LIMIT_INFORMATION')
$ptr  = [System.Runtime.InteropServices.Marshal]::AllocHGlobal($size)
[System.Runtime.InteropServices.Marshal]::StructureToPtr($info, $ptr, $false)
$setOk = [JobApi]::SetInformationJobObject($job, 9, $ptr, $size)   # 9 = JobObjectExtendedLimitInformation
if (-not $setOk) {
    $e = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
    Write-Host "[Launcher] SetInformationJobObject FAILED Win32Error=$e" -ForegroundColor Red
}
[System.Runtime.InteropServices.Marshal]::FreeHGlobal($ptr)

# === 启动游戏并绑入 Job ===
# ⚠️ 不能用 Start-Process —— 它默认 UseShellExecute=true，$game.Handle 返回 0 / 无效，
#    AssignProcessToJobObject 拿到无效句柄会失败，Job 形同虚设。
#    必须用 [Diagnostics.Process]::Start($psi) + UseShellExecute=$false 才能拿到真实进程句柄。
$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $exe
$psi.Arguments = '-logFile "' + $log + '"'
$psi.UseShellExecute = $false   # 关键：必须 false 才能拿到真实 Handle
$psi.CreateNoWindow = $false    # GUI 游戏不需要 console
$game = [System.Diagnostics.Process]::Start($psi)

$gameHandle = $game.Handle
$assigned = [JobApi]::AssignProcessToJobObject($job, $gameHandle)
$lastErr = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()

Write-Host "[Launcher] HeroDefense.exe started (PID=$($game.Id))" -ForegroundColor Cyan
Write-Host "[Launcher] Game.Handle = $gameHandle" -ForegroundColor Cyan
Write-Host "[Launcher] Job Handle   = $job" -ForegroundColor Cyan
Write-Host "[Launcher] 日志: $log" -ForegroundColor Cyan
if ($assigned) {
    Write-Host "[Launcher] Job AssignProcess = True ✓ (关本窗即内核自动杀游戏)" -ForegroundColor Green
} else {
    Write-Host "[Launcher] Job AssignProcess = False ✗ Win32Error=$lastErr" -ForegroundColor Red
    Write-Host "[Launcher] 警告：游戏未绑入 Job，关本窗时游戏不会自动关" -ForegroundColor Red
}
Write-Host "[Launcher] 关本窗口 → 自动关闭游戏（Job + Watcher 双保险）" -ForegroundColor Yellow
Write-Host ""

# === 兜底 Watcher：独立隐藏 PS 进程监听我们退出 ===
# Job Object 在某些 Tuanjie 配置下可能失效；watcher 用 Wait-Process 等我们死，
# 然后强杀游戏 PID。两层保险至少一层生效。
$watcherScript = @"
`$ourPid = $PID
`$gamePid = $($game.Id)
try { Wait-Process -Id `$ourPid -ErrorAction Stop } catch { }
Get-Process -Id `$gamePid -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
# 兜底再杀任何残留 HeroDefense 进程（防 Tuanjie 自启动恢复 / 多进程残留）
Get-Process -Name 'HeroDefense','TuanjieCrashHandler*' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
"@
$watcherPath = Join-Path $env:TEMP "HD_Watcher_$PID.ps1"
Set-Content -Path $watcherPath -Value $watcherScript -Encoding UTF8

$wpsi = New-Object System.Diagnostics.ProcessStartInfo
$wpsi.FileName = 'powershell.exe'
$wpsi.Arguments = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $watcherPath + '"'
$wpsi.UseShellExecute = $false
$wpsi.CreateNoWindow = $true
$watcher = [System.Diagnostics.Process]::Start($wpsi)
Write-Host "[Launcher] Watcher PID = $($watcher.Id) (隐藏 PS，我们退出后立即杀游戏)" -ForegroundColor Cyan
Write-Host ""

# 阻塞式 tail：PS 跑期间持续读日志显示
# PS 死 → ① Job KILL_ON_JOB_CLOSE 触发 + ② Watcher 检测到我们死，Stop-Process 杀游戏
Get-Content -Path $log -Wait -Tail 0

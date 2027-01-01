# AStockMA20 前向学习采集：一次性执行脚本（隔离修复候选）
# 修复项：新鲜度门禁、状态区分（SUCCESS/PRECHECK_BLOCKED/COLLECT_ERROR/DUPLICATE_RUN_BLOCKED）、EMPTY 处理、SkipGates 写入边界。
# 说明：本文件位于独立实验目录，不参与当前生产运行。
# -SkipGates 预演执行条件（路径竞态限制）：正式目录下的 _dryrun 子树必须由本次预演独占，
# 运行期间不得有其他进程、用户或同步工具创建/删除/替换其中的目录、文件或重解析点；若不能保证独占，预演结果作废并人工复核。

param(
    [string]$Date = (Get-Date -Format 'yyyyMMdd'),
    [string]$FormalRoot = 'C:\Users\西早\AStockMA20_DQI_LAB\POST_HOC_EXPERIMENT_01\forward_samples',
    [string]$OutRoot = '',
    [string]$ProdOutput = 'C:\Users\西早\AStockMA20\output',
    [string]$Earliest = '18:20',
    [switch]$SkipGates,
    [int]$StabilityWaitSec = 60,
    [string]$TaskSnapshotPath = '',
    [datetime]$NowOverride = [datetime]::MinValue
)

$ErrorActionPreference = 'Stop'
$py = "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe"
$tools = $PSScriptRoot
$taskName = 'AStock-FishScore-DailyMail'

function Get-NormalizedFullPath([string]$Path) {
    return [System.IO.Path]::GetFullPath($Path).TrimEnd('\')
}

function Test-PathWithinRoot([string]$Path, [string]$Root) {
    $p = Get-NormalizedFullPath $Path
    $r = Get-NormalizedFullPath $Root
    if ($p.Equals($r, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $p.StartsWith($r + '\', [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-PathStrictlyWithinRoot([string]$Path, [string]$Root) {
    $p = Get-NormalizedFullPath $Path
    $r = Get-NormalizedFullPath $Root
    return $p.StartsWith($r + '\', [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-ReparsePointInExistingPath([string]$Path) {
    $full = Get-NormalizedFullPath $Path
    $root = [System.IO.Path]::GetPathRoot($full)
    if (-not $root) { return $true }
    $cur = $root.TrimEnd('\')
    if ($cur -match '^[A-Za-z]:$') { $cur = $cur + '\' }
    $rootItem = Get-Item -LiteralPath $cur -Force -ErrorAction SilentlyContinue
    if ($null -eq $rootItem) { return $true }
    if (($rootItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $true }
    $rest = $full.Substring($root.Length).Trim('\')
    if ($rest) {
        foreach ($seg in ($rest -split '\\')) {
            if (-not $seg) { continue }
            $cur = Join-Path $cur $seg
            if (-not (Test-Path -LiteralPath $cur -ErrorAction SilentlyContinue)) { break }
            $item = Get-Item -LiteralPath $cur -Force -ErrorAction SilentlyContinue
            if ($null -eq $item) { return $true }
            if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { return $true }
        }
    }
    return $false
}

function Exit-SkipGatesBlocked([string]$Reason, [string]$OutPath) {
    [Console]::Error.WriteLine("[BLOCKED] SkipGates_ONLY_ALLOWED_UNDER_DRYRUN: $Reason；OutRoot=$OutPath；拒绝执行，正式目录未写入任何文件。")
    exit 2
}

function Assert-SkipGatesWritePath([string]$Path, [string]$Label) {
    if (-not $SkipGates) { return }
    if (-not (Test-PathStrictlyWithinRoot $Path $dryrunRoot)) {
        Exit-SkipGatesBlocked ("WRITE_TARGET_OUTSIDE_DRYRUN:{0}({1})" -f $Label, $Path) $OutRoot
    }
    if (Test-ReparsePointInExistingPath $Path) {
        Exit-SkipGatesBlocked ("REPARSE_POINT_WRITE_TARGET:{0}({1})" -f $Label, $Path) $OutRoot
    }
}

# Date 必须是合法 yyyyMMdd，禁止路径穿越、目录分隔符及其他格式。
if ($Date -notmatch '^\d{8}$') {
    if ($SkipGates) { Exit-SkipGatesBlocked 'INVALID_DATE_FORMAT' $OutRoot }
    [Console]::Error.WriteLine("[BLOCKED] INVALID_DATE_FORMAT: Date=$Date")
    exit 2
}
try {
    $parsedDate = [datetime]::ParseExact($Date, 'yyyyMMdd', [System.Globalization.CultureInfo]::InvariantCulture)
    if ($parsedDate.ToString('yyyyMMdd') -ne $Date) { throw 'roundtrip mismatch' }
} catch {
    if ($SkipGates) { Exit-SkipGatesBlocked 'INVALID_DATE_VALUE' $OutRoot }
    [Console]::Error.WriteLine("[BLOCKED] INVALID_DATE_VALUE: Date=$Date")
    exit 2
}

$FormalRoot = Get-NormalizedFullPath $FormalRoot
if ([string]::IsNullOrWhiteSpace($OutRoot)) {
    $OutRoot = $FormalRoot
} else {
    $OutRoot = Get-NormalizedFullPath $OutRoot
}
$dryrunRoot = Get-NormalizedFullPath (Join-Path $FormalRoot '_dryrun')
$outdir = Get-NormalizedFullPath (Join-Path $OutRoot $Date)
$blockedDir = Get-NormalizedFullPath (Join-Path $OutRoot '_blocked')
$logDir = Get-NormalizedFullPath (Join-Path $blockedDir 'logs')

# 安全边界：-SkipGates 仅允许最终输出目录严格位于 FormalRoot\_dryrun 内；
# 该检查在任何文件/日志写入之前完成，并拒绝任何已存在路径组件为符号链接/目录联接/重解析点。
if ($SkipGates) {
    if (-not (Test-PathStrictlyWithinRoot $outdir $dryrunRoot)) {
        Exit-SkipGatesBlocked "FINAL_OUTDIR_NOT_STRICTLY_UNDER_DRYRUN($outdir)" $OutRoot
    }
    if (-not (Test-PathStrictlyWithinRoot $blockedDir $dryrunRoot)) {
        Exit-SkipGatesBlocked "BLOCKED_DIR_NOT_STRICTLY_UNDER_DRYRUN($blockedDir)" $OutRoot
    }
    if (-not (Test-PathStrictlyWithinRoot $logDir $dryrunRoot)) {
        Exit-SkipGatesBlocked "LOG_DIR_NOT_STRICTLY_UNDER_DRYRUN($logDir)" $OutRoot
    }
    if ((Test-ReparsePointInExistingPath $dryrunRoot) -or (Test-ReparsePointInExistingPath $OutRoot) -or (Test-ReparsePointInExistingPath $outdir) -or (Test-ReparsePointInExistingPath $blockedDir) -or (Test-ReparsePointInExistingPath $logDir)) {
        Exit-SkipGatesBlocked 'REPARSE_POINT_PATH_COMPONENT' $OutRoot
    }
}

$stamp = (Get-Date).ToString('yyyyMMdd_HHmmss')
$transcriptPath = Join-Path $logDir "run_${Date}_$stamp.log"
Assert-SkipGatesWritePath $transcriptPath 'TRANSCRIPT_FILE'

if ($NowOverride -ne [datetime]::MinValue) {
    $now = $NowOverride
} else {
    $now = Get-Date
}

function Write-Utf8NoBom([string]$Path, [string]$Text) {
    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
}

function Write-RunRecord([string]$Prefix, [string]$RunStatus, [string]$Reason, [int]$Stage, [bool]$SnapshotDirCreated, [object[]]$PartialFiles) {
    $historyPath = Join-Path $blockedDir 'history.log'
    $p = Join-Path $blockedDir ("${Prefix}_${Date}_$stamp.json")
    Assert-SkipGatesWritePath $blockedDir 'BLOCKED_DIR'
    Assert-SkipGatesWritePath $p 'BLOCKED_RECORD_FILE'
    Assert-SkipGatesWritePath $historyPath 'BLOCKED_HISTORY_FILE'
    if (-not (Test-Path -LiteralPath $blockedDir)) {
        New-Item -ItemType Directory -Path $blockedDir -Force | Out-Null
    }
    Assert-SkipGatesWritePath $blockedDir 'BLOCKED_DIR'
    $noteText = if ($RunStatus -eq 'PRECHECK_BLOCKED') {
        '门槛未通过或前置条件不满足，未进入采集；未写入正式快照；不自动补跑、不绕过门槛、不改采其他日期。'
    } elseif ($RunStatus -eq 'COLLECT_ERROR') {
        '已进入采集阶段后失败；可能留下不完整的目标目录；该次不得视为成功，需人工审查；不自动补跑。'
    } else {
        '目标日期目录已存在，拒绝覆盖；本次未写入正式快照。'
    }
    $rec = [ordered]@{
        date                 = $Date
        run_status           = $RunStatus
        status               = $RunStatus
        blocked_at           = $now.ToString('yyyy-MM-dd HH:mm:ss')
        stage                = $Stage
        reason               = $Reason
        operator             = 'user_manual'
        execution_agent      = 'Doubao'
        trigger_mode         = 'SCHEDULED_TASK_ONCE（2027-01-04 18:20 一次性计划任务，由用户人工授权）'
        snapshot_dir_created = $SnapshotDirCreated
        partial_files        = $PartialFiles
        skipgates_used       = [bool]$SkipGates
        transcript           = $transcriptPath
        notes                = @($noteText)
    }
    Write-Utf8NoBom $p ($rec | ConvertTo-Json -Depth 6)
    Add-Content -LiteralPath $historyPath -Value ("{0}`t{1}`tstage={2}`t{3}" -f $rec.blocked_at, $RunStatus, $Stage, $Reason) -Encoding UTF8
    Write-Host "已登记：$p"
    return $p
}

# 0. 目标目录检查：重复运行单独登记，绝不覆盖既有证据。
if (Test-Path -LiteralPath $outdir) {
    $partial = @()
    try { $partial = @(Get-ChildItem -LiteralPath $outdir -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }) } catch { }
    Write-Host "[BLOCKED] DUPLICATE_RUN_BLOCKED：目标目录已存在，拒绝覆盖：$outdir"
    try { Write-RunRecord 'duplicate_run_blocked' 'DUPLICATE_RUN_BLOCKED' "目标目录已存在，拒绝覆盖：$outdir" 0 $true $partial | Out-Null } catch { Write-Host ("[WARN] 重复运行记录写入失败：{0}" -f $_.Exception.Message) }
    exit 3
}

$stage = 0
$src = @{}
$sourceMeta = @{}
$captureKind = ''
$lastCronExit = $null
$top12Verify = 'NOT_RUN'
$reg = $null
$st = $null
$v12 = $null
$transcriptStarted = $false

try {
    Assert-SkipGatesWritePath $logDir 'LOG_DIR'
    if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    Assert-SkipGatesWritePath $logDir 'LOG_DIR'
    Assert-SkipGatesWritePath $transcriptPath 'TRANSCRIPT_FILE'
    Start-Transcript -Path $transcriptPath -Force | Out-Null
    $transcriptStarted = $true

    Write-Host ("脚本启动：Date={0} OutRoot={1} ProdOutput={2} Earliest={3} SkipGates={4} 主机={5}" -f $Date, $OutRoot, $ProdOutput, $Earliest, [bool]$SkipGates, $env:COMPUTERNAME)

    # 1. 时间门槛
    $stage = 1
    Write-Host "== 1. 时间门槛（最早 $Earliest，仅当日）=="
    $today = $now.ToString('yyyyMMdd')
    if ($SkipGates) {
        Write-Host "[预演] 跳过时间与任务门槛"
    } else {
        if ($Date -ne $today) { throw "非当日采集：Date=$Date，今天=$today。不允许提前或补采。" }
        $gate = [datetime]::ParseExact("$Date $Earliest", 'yyyyMMdd HH:mm', $null)
        if ($now -lt $gate) { throw "未到最早采集时点 $Earliest（当前 $($now.ToString('HH:mm:ss'))）" }
        Write-Host "时间门槛通过：$($now.ToString('HH:mm:ss')) >= $Earliest"
    }

    # 2. 上游任务完成与退出状态门槛（任务状态 + cron.log 双重核对）
    $stage = 2
    Write-Host "== 2. 上游任务完成与退出状态门槛 =="
    if ($TaskSnapshotPath) {
        $snap = Get-Content -LiteralPath $TaskSnapshotPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $taskState = [string]$snap.State
        $taskLastRun = [datetime]$snap.LastRunTime
        $taskLastResult = [int]$snap.LastTaskResult
    } else {
        $task = Get-ScheduledTask -TaskName $taskName
        $tinfo = $task | Get-ScheduledTaskInfo
        $taskState = $task.State.ToString()
        $taskLastRun = [datetime]$tinfo.LastRunTime
        $taskLastResult = [int]$tinfo.LastTaskResult
    }
    Write-Host ("任务 {0}：State={1} LastRunTime={2} LastTaskResult={3}" -f $taskName, $taskState, $taskLastRun.ToString('yyyy-MM-dd HH:mm:ss'), $taskLastResult)

    $cronLog = Join-Path $ProdOutput 'fish_score\cron.log'
    if (-not $SkipGates) {
        if ($taskState -eq 'Running') { throw "上游任务仍在运行，不采集" }
        if ($taskLastRun.Date -ne $now.Date) { throw "上游任务今日尚未运行（LastRunTime=$($taskLastRun.ToString('yyyy-MM-dd HH:mm:ss'))）" }
        if ($taskLastResult -ne 0) { throw "上游任务退出码非 0（$taskLastResult），不采集" }
        if (-not (Test-Path -LiteralPath $cronLog -PathType Leaf)) { throw "缺少上游日志：$cronLog" }
        $cronItem = Get-Item -LiteralPath $cronLog
        if ($cronItem.LastWriteTime -lt $taskLastRun.AddSeconds(-2)) { throw "上游日志不新鲜：cron.log mtime=$($cronItem.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')) 早于任务启动 $($taskLastRun.ToString('yyyy-MM-dd HH:mm:ss'))" }
        if ($cronItem.LastWriteTime -gt $now.AddSeconds(5)) { throw "上游日志时间晚于当前时间：$($cronItem.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))" }
        $lines = @(Get-Content -LiteralPath $cronLog -Encoding UTF8 -Tail 400)
        $lastStart = -1
        $lastEnd = -1
        $lastExit = $null
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match 'fish daily start') { $lastStart = $i }
            if ($lines[$i] -match 'fish daily end \(exit (-?\d+)\)') {
                $lastEnd = $i
                $lastExit = [int]$Matches[1]
            }
        }
        if ($lastEnd -lt 0) { throw "cron.log 未找到 fish daily end (exit N) 结束标记" }
        if ($lastStart -ge 0 -and $lastEnd -lt $lastStart) { throw "cron.log 最后一次 start 之后没有结束标记，视为未完成" }
        if ($lastExit -ne 0) { throw "cron.log 最后一次结束退出码为 $lastExit，不采集" }
        $lastCronExit = $lastExit
        Write-Host "退出状态门槛通过：taskLastResult=0，cron.log 最后结束退出码=0"
    } else {
        Write-Host "[预演] 跳过任务状态和 cron.log 门槛"
    }

    # 3. 源文件状态与新鲜度门槛
    $stage = 3
    Write-Host "== 3. 源文件状态与新鲜度 =="
    $statusPath = Join-Path $ProdOutput "fish_score\鱼头模块状态_$Date.json"
    $statusItem = Get-Item -LiteralPath $statusPath -ErrorAction SilentlyContinue
    if (-not $statusItem -or $statusItem.PSIsContainer) { throw "缺少源文件：$statusPath" }
    $statusItem = Get-Item -LiteralPath $statusPath
    if (-not $SkipGates) {
        if ($statusItem.LastWriteTime -lt $taskLastRun.AddSeconds(-2)) { throw "源文件不新鲜（早于本次上游任务启动）：$statusPath mtime=$($statusItem.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')) taskLastRun=$($taskLastRun.ToString('yyyy-MM-dd HH:mm:ss'))" }
        if ($statusItem.LastWriteTime -gt $now.AddSeconds(5)) { throw "源文件时间晚于当前时间：$statusPath mtime=$($statusItem.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))" }
    }
    $st = Get-Content -LiteralPath $statusPath -Raw -Encoding UTF8 | ConvertFrom-Json

    if ($st.status -eq 'SCORED') {
        $captureKind = 'SCORED'
        $src = @{
            pool   = Join-Path $ProdOutput "fish_pick\鱼头候选_$Date.csv"
            plan   = Join-Path $ProdOutput "fish_score\鱼头评分计划_$Date.csv"
            regime = Join-Path $ProdOutput "market_regime\regime_$Date.json"
            status = $statusPath
        }
        foreach ($k in @($src.Keys)) {
            $p = $src[$k]
            $i = Get-Item -LiteralPath $p -ErrorAction SilentlyContinue
            if (-not $i -or $i.PSIsContainer) { throw "缺少源文件：$p（登记 PRECHECK_BLOCKED，不采集）" }
            $i = Get-Item -LiteralPath $p
            if (-not $SkipGates) {
                if ($i.LastWriteTime -lt $taskLastRun.AddSeconds(-2)) { throw "源文件不新鲜（早于本次上游任务启动）：$k path=$p mtime=$($i.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')) taskLastRun=$($taskLastRun.ToString('yyyy-MM-dd HH:mm:ss'))" }
                if ($i.LastWriteTime -gt $now.AddSeconds(5)) { throw "源文件时间晚于当前时间：$k path=$p mtime=$($i.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))" }
            }
            if ($i.Length -le 0) { throw "源文件为空：$k path=$p" }
            $sourceMeta[$k] = [ordered]@{
                path = $p
                bytes = [int64]$i.Length
                mtime = $i.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
                mtime_utc_ticks = [string]$i.LastWriteTimeUtc.Ticks
            }
            Write-Host ("  {0}: {1} bytes, mtime {2}" -f $k, $i.Length, $i.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))
        }
        $reg = Get-Content -LiteralPath $src.regime -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($reg.source -ne 'full_panel') { throw "regime.source=$($reg.source)，非 full_panel，按规则作废该日，不采集" }
        Write-Host "  status=SCORED，regime.source=full_panel，regime.level=$($reg.level)"
    } elseif ($st.status -eq 'EMPTY') {
        $captureKind = 'EMPTY'
        $calcMarker = Join-Path $ProdOutput "fish_score\_calculated_score_$Date.txt"
        $calcItem = Get-Item -LiteralPath $calcMarker -ErrorAction SilentlyContinue
        if (-not $calcItem -or $calcItem.PSIsContainer) { throw "EMPTY 状态缺少计算 marker：$calcMarker" }
        $calcItem = Get-Item -LiteralPath $calcMarker
        if (-not $SkipGates) {
            if ($calcItem.LastWriteTime -lt $taskLastRun.AddSeconds(-2)) { throw "EMPTY 计算 marker 不新鲜：$calcMarker mtime=$($calcItem.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))" }
            if ($calcItem.LastWriteTime -gt $now.AddSeconds(5)) { throw "EMPTY 计算 marker 时间晚于当前时间：$($calcItem.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))" }
        }
        $src = @{
            status      = $statusPath
            calc_marker = $calcMarker
        }
        foreach ($k in @($src.Keys)) {
            $p = $src[$k]
            $i = Get-Item -LiteralPath $p
            if ($i.Length -le 0) { throw "源文件为空：$k path=$p" }
            $sourceMeta[$k] = [ordered]@{
                path = $p
                bytes = [int64]$i.Length
                mtime = $i.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
                mtime_utc_ticks = [string]$i.LastWriteTimeUtc.Ticks
            }
            Write-Host ("  {0}: {1} bytes, mtime {2}" -f $k, $i.Length, $i.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))
        }
        $candCsv = Join-Path $ProdOutput "fish_pick\鱼头候选_$Date.csv"
        if (Test-Path -LiteralPath $candCsv -PathType Leaf) {
            if ((Get-Item -LiteralPath $candCsv).Length -gt 0) { throw "上游状态为 EMPTY，但存在非空候选 CSV：$candCsv，状态矛盾，不采集" }
        }
        Write-Host "  status=EMPTY，上游正常完成且无信号；按合法空池分支采集"
    } else {
        throw "模块状态不可采：$($st.status)（仅接受 SCORED 或 EMPTY），不采集"
    }

    # 4. 文件稳定性复核
    $stage = 4
    Write-Host "== 4. 文件稳定性复核（等待 $StabilityWaitSec 秒后比对 size/mtime）=="
    $before = @{}
    foreach ($k in @($src.Keys)) {
        $i = Get-Item -LiteralPath $src[$k]
        $before[$k] = "$($i.Length)|$($i.LastWriteTimeUtc.Ticks)"
    }
    if ($StabilityWaitSec -gt 0) { Start-Sleep -Seconds $StabilityWaitSec }
    $drift = @()
    foreach ($k in @($src.Keys)) {
        $i = Get-Item -LiteralPath $src[$k]
        if ("$($i.Length)|$($i.LastWriteTimeUtc.Ticks)" -ne $before[$k]) { $drift += $k }
    }
    if ($drift.Count -gt 0) { throw "源文件在复核窗口内发生变化（$($drift -join ',')），不采集" }
    Write-Host "稳定性复核通过"

    # 5. Top12 体检（仅 SCORED）
    $stage = 5
    if ($captureKind -eq 'SCORED') {
        Write-Host "== 5. Top12 体检（只读）=="
        $check = & $py (Join-Path $tools 'top12_extract.py') --date $Date --mode check --outdir $outdir --prod-dir $ProdOutput 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0) { throw "Top12 体检脚本退出码=$LASTEXITCODE" }
        Write-Host $check
        if ($check -match 'NOT_READY') { throw "Top12 体检 NOT_READY，不采集" }
        Write-Host "  Top12 体检通过"
    } else {
        Write-Host "== 5. Top12 体检：EMPTY 分支跳过 =="
    }

    # 6. 建目录 + 原始副本
    $stage = 6
    Write-Host "== 6. 建目录 + 原始副本（1:1，不覆盖）=="
    Assert-SkipGatesWritePath $outdir 'OUTDIR'
    New-Item -ItemType Directory -Path $outdir | Out-Null
    Assert-SkipGatesWritePath $outdir 'OUTDIR'
    if ($captureKind -eq 'SCORED') {
        $copies = @{
            pool   = "daily_pool_$Date.csv"
            plan   = "daily_pool_score_$Date.csv"
            regime = "daily_regime_$Date.json"
            status = "daily_pool_status_$Date.json"
        }
    } else {
        $copies = @{
            status      = "daily_pool_status_$Date.json"
            calc_marker = "daily_calc_marker_$Date.txt"
        }
    }
    $srcHash = @{}
    $copyHash = @{}
    foreach ($k in @($src.Keys)) {
        $dst = Join-Path $outdir $copies[$k]
        Assert-SkipGatesWritePath $dst 'SOURCE_COPY_FILE'
        if (Test-Path -LiteralPath $dst) { throw "副本已存在，拒绝覆盖：$dst" }
        Copy-Item -LiteralPath $src[$k] -Destination $dst
        $srcHash[$k] = (Get-FileHash -LiteralPath $src[$k] -Algorithm SHA256).Hash
        $copyHash[$k] = (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash
        if ($srcHash[$k] -ne $copyHash[$k]) { throw "复制后哈希不一致：$k" }
        Write-Host "  $k -> $($copies[$k])  SHA256=$($srcHash[$k])"
    }

    # 7. Top12 快照（仅 SCORED）
    $stage = 7
    if ($captureKind -eq 'SCORED') {
        Write-Host "== 7. Top12 快照（extract → verify）=="
        Assert-SkipGatesWritePath $outdir 'OUTDIR'
        & $py (Join-Path $tools 'top12_extract.py') --date $Date --mode extract --outdir $outdir --prod-dir $ProdOutput | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Top12 extract 失败（exit=$LASTEXITCODE）" }
        $verify = & $py (Join-Path $tools 'top12_extract.py') --date $Date --mode verify --outdir $outdir --prod-dir $ProdOutput 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0) { throw "Top12 verify 脚本退出码=$LASTEXITCODE" }
        if ($verify -notmatch '"result":\s*"PASS"') {
            Write-Host $verify
            throw "Top12 verify 未 PASS"
        }
        $top12Verify = 'PASS'
        Write-Host "  Top12 生成并通过复算核验（PASS）"
    } else {
        Write-Host "== 7. Top12 快照：EMPTY 分支不生成（不补造）=="
        $top12Verify = 'NOT_APPLICABLE_EMPTY'
    }

    # 8. V1 / V2 快照（两种分支都执行）
    $stage = 8
    Write-Host "== 8. V1 / V2 快照 =="
    Assert-SkipGatesWritePath $outdir 'OUTDIR'
    & $py (Join-Path $tools 'v1v2_snapshot.py') --date $Date --mode extract --outdir $outdir --prod-dir $ProdOutput | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "V1/V2 快照失败（exit=$LASTEXITCODE）" }
    $v12 = Get-Content -LiteralPath (Join-Path $outdir "daily_v1v2_snapshot_$Date.manifest.json") -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($v in @('V1', 'V2')) {
        $s = $v12.sources.$v
        Write-Host ("  {0}: {1}，records={2}" -f $v, $s.status, $s.records)
    }

    # 9. 状态登记 + 目录哈希清单
    $stage = 9
    Write-Host "== 9. 状态登记 + 目录哈希清单 =="
    $top12csv = Join-Path $outdir "daily_top12_$Date.csv"
    $overall = ''
    if ($captureKind -eq 'EMPTY') {
        $overall = 'EMPTY_POOL'
    } else {
        if ($v12.overall_status -eq 'OK' -and (Test-Path -LiteralPath $top12csv)) { $overall = 'EXTRACTED' } else { $overall = [string]$v12.overall_status }
    }
    $sourceMtime = [ordered]@{}
    foreach ($k in @($sourceMeta.Keys)) { $sourceMtime[$k] = $sourceMeta[$k].mtime }
    $poolRows = 0
    if ($null -ne $st -and $st.PSObject.Properties['total']) { $poolRows = [int]$st.total }
    $top12Rows = 0
    if ($captureKind -eq 'SCORED' -and (Test-Path -LiteralPath $top12csv)) { $top12Rows = @(Import-Csv -LiteralPath $top12csv -Encoding UTF8).Count }

    $statusObj = [ordered]@{
        date                         = $Date
        run_status                   = 'SUCCESS'
        capture_kind                 = $captureKind
        collected_at_actual          = $now.ToString('yyyy-MM-dd HH:mm:ss')
        operator                     = 'user_manual'
        execution_agent              = 'Doubao'
        trigger_mode                 = 'SCHEDULED_TASK_ONCE（2027-01-04 18:20 一次性计划任务，由用户人工授权）'
        roles                        = [ordered]@{
            '人工授权' = 'user_manual'
            '工具执行' = 'Doubao（first_collect.ps1 + top12_extract.py + v1v2_snapshot.py）'
            '数据生成' = "生产定时任务 $taskName"
        }
        gates                        = [ordered]@{
            earliest_time_gate = if ($SkipGates) { 'SKIPPED_REHEARSAL' } else { 'PASS' }
            task_state         = $taskState
            task_last_run_time = $taskLastRun.ToString('yyyy-MM-dd HH:mm:ss')
            task_last_result   = $taskLastResult
            cron_log_last_exit = $lastCronExit
            freshness_result   = if ($SkipGates) { 'SKIPPED_REHEARSAL' } else { 'PASS' }
            stability_wait_sec = $StabilityWaitSec
            stability_result   = 'PASS（源文件 size/mtime 未变）'
            top12_check        = if ($captureKind -eq 'SCORED') { 'PASS' } else { 'NOT_APPLICABLE_EMPTY' }
        }
        regime_source                = if ($null -ne $reg) { $reg.source } else { $null }
        regime_level                 = if ($null -ne $reg) { $reg.level } else { $null }
        regime_score                 = if ($null -ne $reg) { $reg.score } else { $null }
        regime_pos_cap               = if ($null -ne $reg) { $reg.pos_cap } else { $null }
        regime_breadth               = if ($null -ne $reg) { $reg.breadth } else { $null }
        pool_rows                    = $poolRows
        source_sha256                = $srcHash
        source_copy_sha256           = $copyHash
        source_copies                = $copies
        source_mtime                 = $sourceMtime
        source_meta                  = $sourceMeta
        top12_rows                   = $top12Rows
        top12_verify                 = $top12Verify
        v1                           = [ordered]@{ status = $v12.sources.V1.status; records = $v12.sources.V1.records }
        v2                           = [ordered]@{ status = $v12.sources.V2.status; records = $v12.sources.V2.records }
        v1v2_overall_status          = $v12.overall_status
        overall_status               = $overall
        skipgates_used               = [bool]$SkipGates
        transcript                   = $transcriptPath
        notes                        = @()
    }
    $statusPathOut = Join-Path $outdir "daily_status_$Date.json"
    $sumPathOut = Join-Path $outdir "SHA256SUMS_$Date.txt"
    Assert-SkipGatesWritePath $statusPathOut 'STATUS_FILE'
    Write-Utf8NoBom $statusPathOut ($statusObj | ConvertTo-Json -Depth 8)

    $files = Get-ChildItem -LiteralPath $outdir -File | Where-Object { $_.Name -ne "SHA256SUMS_$Date.txt" } | Sort-Object Name
    $sumLines = foreach ($f in $files) { "$((Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash)  $($f.Name)" }
    Assert-SkipGatesWritePath $sumPathOut 'SHA256SUMS_FILE'
    Write-Utf8NoBom $sumPathOut ((($sumLines -join "`n") + "`n"))

    Write-Host "== 完成 =="
    Write-Host ("目录：{0}" -f $outdir)
    Write-Host ("run_status=SUCCESS；capture_kind={0}；overall_status={1}；清单 {2} 行" -f $captureKind, $overall, $files.Count)
}
catch {
    $msg = $_.Exception.Message
    $runStatus = if ($stage -le 5) { 'PRECHECK_BLOCKED' } else { 'COLLECT_ERROR' }
    Write-Host "[BLOCKED] $runStatus（阶段 $stage）：$msg"
    try {
        $partial = @()
        if (Test-Path -LiteralPath $outdir) {
            $partial = @(Get-ChildItem -LiteralPath $outdir -File -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
        }
        $prefix = if ($runStatus -eq 'PRECHECK_BLOCKED') { 'precheck_blocked' } else { 'collect_error' }
        Write-RunRecord $prefix $runStatus $msg $stage (Test-Path -LiteralPath $outdir) $partial | Out-Null
    } catch {
        Write-Host ("[WARN] 阻塞记录写入失败：{0}" -f $_.Exception.Message)
    }
    if ($runStatus -eq 'PRECHECK_BLOCKED') { exit 2 } else { exit 4 }
}
finally {
    if ($transcriptStarted) {
        try { Stop-Transcript | Out-Null } catch { }
    }
}

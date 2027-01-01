# AStockMA20 首采前置条件隔离修复：离线夹具测试
# 运行：powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\run_fixture_tests.ps1
# 仅使用 tests\runs 下的临时夹具，不访问生产输出、不修改计划任务、不联网。

$ErrorActionPreference = 'Stop'
$labRoot = Split-Path -Parent $PSScriptRoot
$tools = Join-Path $labRoot 'isolated\forward_samples\_tools'
$firstCollect = Join-Path $tools 'first_collect.ps1'
$driftCheck = Join-Path $tools 'check_drift_2035.ps1'
$vbs = Join-Path $labRoot 'isolated\prod\run_hidden.vbs'
$bat = Join-Path $labRoot 'isolated\prod\12-鱼头评分邮件.bat'
$py = Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\python.exe'
$ps5 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$runsRoot = Join-Path $PSScriptRoot 'runs'
$date = '20270104'
$taskRunText = '2027-01-04 18:10:10'
$fileTime = [datetime]'2027-01-04 18:10:40'
$nowText = '2027-01-04T18:21:00'
$script:results = @()

function Write-Utf8NoBom([string]$Path, [string]$Text) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
}

function Add-Case([string]$Name, [bool]$Passed, [string]$Detail) {
    if ($Passed) { $tag = 'PASS' } else { $tag = 'FAIL' }
    $script:results += [pscustomobject]@{ test = $Name; result = $tag; detail = $Detail }
    Write-Host ("[{0}] {1} :: {2}" -f $tag, $Name, $Detail)
}

function Get-DirDigest([string]$Dir) {
    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { return 'NO_DIR' }
    $lines = @(Get-ChildItem -LiteralPath $Dir -File | Sort-Object Name | ForEach-Object { "$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)  $($_.Name)" })
    $joined = $lines -join "`n"
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($joined)
    return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '')
}

function Get-TreeDigest([string]$Dir) {
    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { return 'NO_DIR' }
    $base = (Get-Item -LiteralPath $Dir).FullName.TrimEnd('\')
    $lines = New-Object System.Collections.ArrayList
    $stack = New-Object System.Collections.Stack
    $stack.Push($Dir)
    while ($stack.Count -gt 0) {
        $cur = [string]$stack.Pop()
        foreach ($child in @(Get-ChildItem -LiteralPath $cur -Force -ErrorAction SilentlyContinue)) {
            $rel = $child.FullName.Substring($base.Length)
            if ($child.PSIsContainer) {
                [void]$lines.Add("D|$rel")
                if (($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) { $stack.Push($child.FullName) }
            } else {
                [void]$lines.Add("F|$rel|$((Get-FileHash -LiteralPath $child.FullName -Algorithm SHA256).Hash)")
            }
        }
    }
    $joined = (@($lines | Sort-Object) -join "`n")
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($joined)
    return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '')
}

function New-Fixture([string]$Name, [string]$Kind, [int]$TaskLastResult = 0, [int]$CronExit = 0, [bool]$StaleSources = $false) {
    $base = Join-Path $runsRoot $Name
    $prod = Join-Path $base 'prod_output'
    $root = Join-Path $base 'forward_samples'
    foreach ($d in @($base, $prod, $root, (Join-Path $prod 'fish_score'), (Join-Path $prod 'fish_pick'), (Join-Path $prod 'market_regime'), (Join-Path $prod 'daily'), (Join-Path $prod 'daily_v2'))) {
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }

    $v1csv = @(
        '代码,名称,板块,信号日期,现价,MA20,MA60,60日涨幅,距MA20,量比,20日均额(万元),总分,趋势25,强度25,回踩20,量能15,突破15,触发价,止损参考,止盈参考',
        '600001,甲,银行,20270104,10.0,9.5,9.0,5.0,2.0,1.5,5000,88.5,20,20,15,15,18.5,10.2,9.5,11.5',
        '600002,乙,科技,20270104,20.0,19.0,18.0,8.0,3.0,1.2,9000,85.0,19,19,14,15,18,20.3,19.0,23.0'
    ) -join "`r`n"
    $v2csv = @(
        '代码,名称,板块,信号日期,现价,MA20,MA60,60日涨幅,距MA20,量比,20日均额(万元),总分,趋势25,强度25,回踩20,量能15,突破15,触发价,止损参考,止盈参考',
        '600001,甲,银行,20270104,10.0,9.5,9.0,5.0,2.0,1.5,5000,88.5,20,20,15,15,18.5,10.2,9.5,11.5'
    ) -join "`r`n"

    $sources = @()
    if ($Kind -eq 'SCORED') {
        $plan = @(
            '排名,数据日期,代码,名称,评分,评级,第一盈亏比,20日均额(亿),鱼头类型,行业,环境档位,新仓仓位上限',
            '1,20270104,600001,甲,88.5,A,2.5,12.3,突破,银行,GREEN,0.8',
            '2,20270104,600002,乙,85.0,B,2.1,8.7,回踩,科技,GREEN,0.8',
            '3,20270104,600003,丙,81.2,B,1.8,6.5,趋势,医药,GREEN,0.8'
        ) -join "`r`n"
        $pool = @('代码,名称', '600001,甲', '600002,乙', '600003,丙') -join "`r`n"
        $regime = '{"date":"20270104","source":"full_panel","level":"GREEN","score":82.0,"pos_cap":0.8,"breadth":0.61,"index_ok":true}'
        $status = '{"date":"20270104","status":"SCORED","total":3,"score_json":"fish_score_20270104.json","preview":"preview_20270104.txt"}'
        Write-Utf8NoBom (Join-Path $prod "fish_score\鱼头评分计划_$date.csv") $plan
        Write-Utf8NoBom (Join-Path $prod "fish_pick\鱼头候选_$date.csv") $pool
        Write-Utf8NoBom (Join-Path $prod "market_regime\regime_$date.json") $regime
        Write-Utf8NoBom (Join-Path $prod "fish_score\鱼头模块状态_$date.json") $status
        Write-Utf8NoBom (Join-Path $prod "daily\选股结果_$date.csv") $v1csv
        Write-Utf8NoBom (Join-Path $prod "daily_v2\选股结果_$date.csv") $v2csv
        $sources = @(
            (Join-Path $prod "fish_score\鱼头模块状态_$date.json"),
            (Join-Path $prod "fish_score\鱼头评分计划_$date.csv"),
            (Join-Path $prod "fish_pick\鱼头候选_$date.csv"),
            (Join-Path $prod "market_regime\regime_$date.json")
        )
    } elseif ($Kind -eq 'EMPTY') {
        $status = '{"date":"20270104","status":"EMPTY","reason":"无信号，候选池为空"}'
        $calc = '2027-01-04 18:10:35 empty'
        Write-Utf8NoBom (Join-Path $prod "fish_score\鱼头模块状态_$date.json") $status
        Write-Utf8NoBom (Join-Path $prod "fish_score\_calculated_score_$date.txt") $calc
        # EMPTY 日 V1 仅留 XLSX 证据，V2 缺失；不伪造 Top12/候选 CSV。
        Write-Utf8NoBom (Join-Path $prod "daily\选股结果_$date.xlsx") 'DUMMY_XLSX_FIXTURE_FOR_COPY_ONLY'
        $sources = @(
            (Join-Path $prod "fish_score\鱼头模块状态_$date.json"),
            (Join-Path $prod "fish_score\_calculated_score_$date.txt")
        )
    } elseif ($Kind -eq 'BROKEN_V1') {
        $plan = @(
            '排名,数据日期,代码,名称,评分,评级,第一盈亏比,20日均额(亿),鱼头类型,行业,环境档位,新仓仓位上限',
            '1,20270104,600001,甲,88.5,A,2.5,12.3,突破,银行,GREEN,0.8'
        ) -join "`r`n"
        $pool = @('代码,名称', '600001,甲') -join "`r`n"
        $regime = '{"date":"20270104","source":"full_panel","level":"GREEN","score":82.0,"pos_cap":0.8,"breadth":0.61,"index_ok":true}'
        $status = '{"date":"20270104","status":"SCORED","total":1}'
        Write-Utf8NoBom (Join-Path $prod "fish_score\鱼头评分计划_$date.csv") $plan
        Write-Utf8NoBom (Join-Path $prod "fish_pick\鱼头候选_$date.csv") $pool
        Write-Utf8NoBom (Join-Path $prod "market_regime\regime_$date.json") $regime
        Write-Utf8NoBom (Join-Path $prod "fish_score\鱼头模块状态_$date.json") $status
        Write-Utf8NoBom (Join-Path $prod "daily\选股结果_$date.csv") "foo,bar`r`n1,2"
        Write-Utf8NoBom (Join-Path $prod "daily_v2\选股结果_$date.csv") $v2csv
        $sources = @(
            (Join-Path $prod "fish_score\鱼头模块状态_$date.json"),
            (Join-Path $prod "fish_score\鱼头评分计划_$date.csv"),
            (Join-Path $prod "fish_pick\鱼头候选_$date.csv"),
            (Join-Path $prod "market_regime\regime_$date.json")
        )
    }

    $cronLines = @(
        '==== 2027-01-04 18:10:10 fish daily start ====',
        'python run_fish_daily.py simulated',
        ("==== 2027-01-04 18:10:40 fish daily end (exit {0}) ====" -f $CronExit)
    ) -join "`r`n"
    $cronPath = Join-Path $prod 'fish_score\cron.log'
    Write-Utf8NoBom $cronPath $cronLines
    foreach ($p in $sources) { (Get-Item -LiteralPath $p).LastWriteTime = $fileTime }
    foreach ($p in @($cronPath, (Join-Path $prod "daily\选股结果_$date.csv"), (Join-Path $prod "daily\选股结果_$date.xlsx"), (Join-Path $prod "daily_v2\选股结果_$date.csv"))) {
        if (Test-Path -LiteralPath $p -PathType Leaf) { (Get-Item -LiteralPath $p).LastWriteTime = $fileTime }
    }
    if ($StaleSources) {
        $oldTime = [datetime]'2027-01-04 17:00:00'
        foreach ($p in $sources) { (Get-Item -LiteralPath $p).LastWriteTime = $oldTime }
    }

    $snapPath = Join-Path $base 'task_snapshot.json'
    $snapObj = [ordered]@{ State = 'Ready'; LastRunTime = $taskRunText; LastTaskResult = $TaskLastResult }
    Write-Utf8NoBom $snapPath ($snapObj | ConvertTo-Json)
    return @{ base = $base; prod = $prod; root = $root; snapshot = $snapPath; cron = $cronPath; sources = $sources }
}

function Invoke-FirstCollect($Fixture, [string[]]$ExtraArgs = @(), [string]$DateArg = $date) {
    $log = Join-Path $Fixture.base ("fc_out_{0}.txt" -f ([guid]::NewGuid().ToString('N').Substring(0, 6)))
    $argsList = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $firstCollect,
        '-Date', $DateArg,
        '-FormalRoot', $Fixture.root,
        '-ProdOutput', $Fixture.prod,
        '-TaskSnapshotPath', $Fixture.snapshot,
        '-NowOverride', $nowText,
        '-StabilityWaitSec', '0'
    ) + $ExtraArgs
    $oldEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $ps5 @argsList 2>&1 | Out-String
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldEAP
    }
    Write-Utf8NoBom $log $out
    return @{ code = $code; output = $out; log = $log }
}

function Invoke-Drift([string]$Root, [string]$ReportPath, [string]$Now = $nowText) {
    $oldEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & $ps5 -NoProfile -ExecutionPolicy Bypass -File $driftCheck -Date $date -OutRoot $Root -ReportPath $ReportPath -NowOverride $Now 2>&1 | Out-String
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldEAP
    }
    $report = $null
    if (Test-Path -LiteralPath $ReportPath -PathType Leaf) { $report = Get-Content -LiteralPath $ReportPath -Raw -Encoding UTF8 | ConvertFrom-Json }
    return @{ code = $code; output = $out; report = $report }
}

function Get-BlockedRecords([string]$Root, [string]$Prefix) {
    $dir = Join-Path $Root '_blocked'
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return @() }
    return @(Get-ChildItem -LiteralPath $dir -File -Filter "${Prefix}_${date}_*.json" -ErrorAction SilentlyContinue)
}

if (Test-Path -LiteralPath $runsRoot) { Remove-Item -LiteralPath $runsRoot -Recurse -Force }
New-Item -ItemType Directory -Path $runsRoot -Force | Out-Null

# T01 批处理退出码传播（静态检查 + 同模式最小夹具经 run_hidden.vbs 实测）
try {
    $batText = [System.IO.File]::ReadAllText($bat, [System.Text.Encoding]::UTF8)
    $lines = @($batText -split "`r?`n")
    $idxPy = -1; $idxRc = -1; $idxEchoEnd = -1; $idxExit = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match 'run_fish_daily\.py') { $idxPy = $i }
        if ($lines[$i] -match '^\s*set "RC=%ERRORLEVEL%"') { $idxRc = $i }
        if ($lines[$i] -match 'fish daily end \(exit %RC%\)') { $idxEchoEnd = $i }
        if ($lines[$i] -match '^\s*exit /b %RC%') { $idxExit = $i }
    }
    $staticOk = ($idxPy -ge 0 -and $idxRc -eq ($idxPy + 1) -and $idxEchoEnd -gt $idxRc -and $idxExit -gt $idxEchoEnd)
    $simDir = Join-Path $runsRoot 'bat_wrapper'
    New-Item -ItemType Directory -Path $simDir -Force | Out-Null
    # 用隔离的 run_hidden.vbs 调用同模式的最小批处理（绝不调用真实生产 bat）
    $simBat = Join-Path $simDir 'sim_rc7.bat'
    $simText = "@echo off`r`nchcp 65001 >nul`r`nset `"PY=%LOCALAPPDATA%\Programs\Python\Python312\python.exe`"`r`n`"%PY%`" -c `"import sys; sys.exit(7)`"`r`nset `"RC=%ERRORLEVEL%`"`r`necho exit %RC%`r`nexit /b %RC%`r`n"
    Write-Utf8NoBom $simBat $simText
    $p = Start-Process -FilePath 'wscript.exe' -ArgumentList @('//nologo', $vbs, $simBat) -Wait -PassThru
    $pass = $staticOk -and ($p.ExitCode -eq 7)
    Add-Case 'T01_bat_exit_code_propagation' $pass ("静态_ok={0}；vbs包装模拟rc7退出码={1}" -f $staticOk, $p.ExitCode)
} catch { Add-Case 'T01_bat_exit_code_propagation' $false ("异常：" + $_.Exception.Message) }

# T02 上游任务失败 → PRECHECK_BLOCKED
try {
    $f = New-Fixture 't02_task_failed' 'SCORED' -TaskLastResult 1
    $r = Invoke-FirstCollect $f
    $recs = Get-BlockedRecords $f.root 'precheck_blocked'
    $recOk = $false; $reason = ''
    if ($recs.Count -eq 1) {
        $j = Get-Content -LiteralPath $recs[0].FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        $reason = [string]$j.reason
        $recOk = ($j.run_status -eq 'PRECHECK_BLOCKED' -and $reason -match '上游任务退出码非 0')
    }
    $dr = Invoke-Drift $f.root (Join-Path $f.base 'reviews\drift.json')
    $pass = ($r.code -eq 2) -and $recOk -and (-not (Test-Path -LiteralPath (Join-Path $f.root $date))) -and ($dr.code -eq 2) -and ($dr.report.result -eq 'NOT_VERIFIABLE') -and ($dr.report.capture_state -eq 'PRECHECK_BLOCKED')
    Add-Case 'T02_upstream_task_failed_blocked' $pass ("exit={0}；记录={1}；原因={2}；漂移复核={3}/{4}" -f $r.code, $recOk, $reason, $dr.report.result, $dr.report.capture_state)
} catch { Add-Case 'T02_upstream_task_failed_blocked' $false ("异常：" + $_.Exception.Message) }

# T03 cron.log 退出码非 0（任务结果=0 也必须阻断）
try {
    $f = New-Fixture 't03_cron_nonzero' 'SCORED' -TaskLastResult 0 -CronExit 1
    $r = Invoke-FirstCollect $f
    $recs = Get-BlockedRecords $f.root 'precheck_blocked'
    $reason = ''
    if ($recs.Count -eq 1) { $reason = [string](Get-Content -LiteralPath $recs[0].FullName -Raw -Encoding UTF8 | ConvertFrom-Json).reason }
    $pass = ($r.code -eq 2) -and ($recs.Count -eq 1) -and ($reason -match 'cron.log 最后一次结束退出码为 1') -and (-not (Test-Path -LiteralPath (Join-Path $f.root $date)))
    Add-Case 'T03_cron_nonzero_blocked' $pass ("exit={0}；原因={1}" -f $r.code, $reason)
} catch { Add-Case 'T03_cron_nonzero_blocked' $false ("异常：" + $_.Exception.Message) }

# T04 旧文件冒充（mtime 早于本次任务启动）→ PRECHECK_BLOCKED
try {
    $f = New-Fixture 't04_stale_sources' 'SCORED' -StaleSources $true
    $r = Invoke-FirstCollect $f
    $recs = Get-BlockedRecords $f.root 'precheck_blocked'
    $reason = ''
    if ($recs.Count -eq 1) { $reason = [string](Get-Content -LiteralPath $recs[0].FullName -Raw -Encoding UTF8 | ConvertFrom-Json).reason }
    $pass = ($r.code -eq 2) -and ($recs.Count -eq 1) -and ($reason -match '源文件不新鲜') -and (-not (Test-Path -LiteralPath (Join-Path $f.root $date)))
    Add-Case 'T04_stale_old_artifacts_blocked' $pass ("exit={0}；原因={1}" -f $r.code, $reason)
} catch { Add-Case 'T04_stale_old_artifacts_blocked' $false ("异常：" + $_.Exception.Message) }

# T05 SCORED 正常首采 + 漂移复核 PASS + 复核只读
try {
    $f = New-Fixture 't05_scored_success' 'SCORED'
    $r = Invoke-FirstCollect $f
    $outDir = Join-Path $f.root $date
    $st = $null
    if (Test-Path -LiteralPath (Join-Path $outDir "daily_status_$date.json")) {
        $st = Get-Content -LiteralPath (Join-Path $outDir "daily_status_$date.json") -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    $digestBefore = Get-DirDigest $outDir
    $dr = Invoke-Drift $f.root (Join-Path $f.base 'reviews\drift.json')
    $digestAfter = Get-DirDigest $outDir
    $top12Ok = (Test-Path -LiteralPath (Join-Path $outDir "daily_top12_$date.csv")) -and (Test-Path -LiteralPath (Join-Path $outDir "daily_top12_$date.verify.json")) -and (Test-Path -LiteralPath (Join-Path $outDir "daily_V1_snapshot_$date.csv")) -and (Test-Path -LiteralPath (Join-Path $outDir "daily_V2_snapshot_$date.csv"))
    $pass = ($r.code -eq 0) -and ($null -ne $st) -and ($st.run_status -eq 'SUCCESS') -and ($st.capture_kind -eq 'SCORED') -and ($st.overall_status -eq 'EXTRACTED') -and ($st.gates.freshness_result -eq 'PASS') -and $top12Ok -and ($dr.code -eq 0) -and ($dr.report.result -eq 'PASS') -and ($digestBefore -eq $digestAfter)
    Add-Case 'T05_scored_success_and_drift_pass' $pass ("exit={0}；run_status={1}；overall={2}；top12/V1/V2齐备={3}；漂移={4}；只读摘要不变={5}" -f $r.code, $st.run_status, $st.overall_status, $top12Ok, $dr.report.result, ($digestBefore -eq $digestAfter))
} catch { Add-Case 'T05_scored_success_and_drift_pass' $false ("异常：" + $_.Exception.Message) }

# T06 合法 EMPTY → 成功且不伪造 Top12
try {
    $f = New-Fixture 't06_empty_success' 'EMPTY'
    $r = Invoke-FirstCollect $f
    $outDir = Join-Path $f.root $date
    $st = $null
    if (Test-Path -LiteralPath (Join-Path $outDir "daily_status_$date.json")) {
        $st = Get-Content -LiteralPath (Join-Path $outDir "daily_status_$date.json") -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    $noTop12 = -not (Test-Path -LiteralPath (Join-Path $outDir "daily_top12_$date.csv"))
    $markerOk = Test-Path -LiteralPath (Join-Path $outDir "daily_calc_marker_$date.txt")
    $dr = Invoke-Drift $f.root (Join-Path $f.base 'reviews\drift.json')
    $pass = ($r.code -eq 0) -and ($null -ne $st) -and ($st.run_status -eq 'SUCCESS') -and ($st.capture_kind -eq 'EMPTY') -and ($st.overall_status -eq 'EMPTY_POOL') -and $markerOk -and $noTop12 -and ($dr.code -eq 0) -and ($dr.report.result -eq 'PASS')
    Add-Case 'T06_empty_legal_success' $pass ("exit={0}；run_status={1}；kind={2}；overall={3}；marker={4}；无Top12={5}；漂移={6}" -f $r.code, $st.run_status, $st.capture_kind, $st.overall_status, $markerOk, $noTop12, $dr.report.result)
} catch { Add-Case 'T06_empty_legal_success' $false ("异常：" + $_.Exception.Message) }

# T07 采集阶段中断 → COLLECT_ERROR 独立记录，不冒充 PRECHECK_BLOCKED
try {
    $f = New-Fixture 't07_collect_error' 'BROKEN_V1'
    $r = Invoke-FirstCollect $f
    $recs = Get-BlockedRecords $f.root 'collect_error'
    $pre = Get-BlockedRecords $f.root 'precheck_blocked'
    $recOk = $false; $partialOk = $false; $reason = ''
    if ($recs.Count -eq 1) {
        $j = Get-Content -LiteralPath $recs[0].FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        $reason = [string]$j.reason
        $recOk = ($j.run_status -eq 'COLLECT_ERROR' -and $j.snapshot_dir_created -eq $true)
        $partialOk = (@($j.partial_files) -contains "daily_pool_$date.csv")
    }
    $dr = Invoke-Drift $f.root (Join-Path $f.base 'reviews\drift.json')
    $outDir = Join-Path $f.root $date
    $noFinal = -not (Test-Path -LiteralPath (Join-Path $outDir "daily_status_$date.json"))
    $pass = ($r.code -eq 4) -and $recOk -and $partialOk -and ($pre.Count -eq 0) -and $noFinal -and ($dr.code -eq 2) -and ($dr.report.result -eq 'NOT_VERIFIABLE') -and ($dr.report.capture_state -eq 'COLLECT_ERROR')
    Add-Case 'T07_first_capture_interrupted_collect_error' $pass ("exit={0}；COLLECT_ERROR记录={1}；部分文件={2}；无最终status={3}；漂移={4}/{5}" -f $r.code, $recOk, $partialOk, $noFinal, $dr.report.result, $dr.report.capture_state)
} catch { Add-Case 'T07_first_capture_interrupted_collect_error' $false ("异常：" + $_.Exception.Message) }

# T08 重复运行 → DUPLICATE_RUN_BLOCKED 且不覆盖既有证据
try {
    $f = New-Fixture 't08_duplicate' 'SCORED'
    $r1 = Invoke-FirstCollect $f
    $outDir = Join-Path $f.root $date
    $before = Get-DirDigest $outDir
    $r2 = Invoke-FirstCollect $f
    $after = Get-DirDigest $outDir
    $recs = Get-BlockedRecords $f.root 'duplicate_run_blocked'
    $recOk = $false
    if ($recs.Count -eq 1) {
        $j = Get-Content -LiteralPath $recs[0].FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        $recOk = ($j.run_status -eq 'DUPLICATE_RUN_BLOCKED')
    }
    $pass = ($r1.code -eq 0) -and ($r2.code -eq 3) -and $recOk -and ($before -eq $after)
    Add-Case 'T08_duplicate_run_blocked' $pass ("首次exit={0}；重复exit={1}；记录={2}；目录摘要不变={3}" -f $r1.code, $r2.code, $recOk, ($before -eq $after))
} catch { Add-Case 'T08_duplicate_run_blocked' $false ("异常：" + $_.Exception.Message) }

# T09 采集后上游源文件变化 → SOURCE_DRIFT
try {
    $f = New-Fixture 't09_source_drift' 'SCORED'
    $r = Invoke-FirstCollect $f
    $reg = Join-Path $f.prod "market_regime\regime_$date.json"
    Add-Content -LiteralPath $reg -Value ' ' -Encoding UTF8
    (Get-Item -LiteralPath $reg).LastWriteTime = [datetime]'2027-01-04 18:30:00'
    $dr = Invoke-Drift $f.root (Join-Path $f.base 'reviews\drift.json')
    $reasons = @($dr.report.reasons) -join ' | '
    $pass = ($r.code -eq 0) -and ($dr.code -eq 3) -and ($dr.report.result -eq 'SOURCE_DRIFT') -and ($reasons -match 'SOURCE_HASH_CHANGED') -and ($reasons -match 'SOURCE_MTIME_CHANGED')
    Add-Case 'T09_post_capture_source_drift' $pass ("首采exit={0}；漂移exit={1}；result={2}；原因={3}" -f $r.code, $dr.code, $dr.report.result, $reasons)
} catch { Add-Case 'T09_post_capture_source_drift' $false ("异常：" + $_.Exception.Message) }

# T10 正式快照被篡改 → NOT_VERIFIABLE（哈希清单不一致）
try {
    $f = New-Fixture 't10_snapshot_tamper' 'SCORED'
    $r = Invoke-FirstCollect $f
    $target = Join-Path (Join-Path $f.root $date) "daily_pool_$date.csv"
    Add-Content -LiteralPath $target -Value '' -Encoding UTF8
    $dr = Invoke-Drift $f.root (Join-Path $f.base 'reviews\drift.json')
    $reasons = @($dr.report.reasons) -join ' | '
    $pass = ($r.code -eq 0) -and ($dr.code -eq 2) -and ($dr.report.result -eq 'NOT_VERIFIABLE') -and ($reasons -match 'SNAPSHOT_HASH_MISMATCH')
    Add-Case 'T10_snapshot_tamper_not_verifiable' $pass ("漂移exit={0}；result={2}；原因={1}" -f $dr.code, $reasons, $dr.report.result)
} catch { Add-Case 'T10_snapshot_tamper_not_verifiable' $false ("异常：" + $_.Exception.Message) }

# T11 首采未启动/无证据 → NOT_VERIFIABLE + NOT_STARTED
try {
    $f = New-Fixture 't11_not_started' 'SCORED'
    $dr = Invoke-Drift $f.root (Join-Path $f.base 'reviews\drift.json')
    $reasons = @($dr.report.reasons) -join ' | '
    $pass = ($dr.code -eq 2) -and ($dr.report.result -eq 'NOT_VERIFIABLE') -and ($dr.report.capture_state -eq 'NOT_STARTED') -and ($reasons -match 'FIRST_CAPTURE_MISSING')
    Add-Case 'T11_missing_capture_not_started' $pass ("exit={0}；result={1}；capture_state={2}；原因={3}" -f $dr.code, $dr.report.result, $dr.report.capture_state, $reasons)
} catch { Add-Case 'T11_missing_capture_not_started' $false ("异常：" + $_.Exception.Message) }

# T12 -SkipGates 指向正式目录 → 退出2且零写入
try {
    $base = Join-Path $runsRoot 't12_skipgates_blocked'
    $root = Join-Path $base 'forward_samples'
    $prod = Join-Path $base 'prod_output'
    New-Item -ItemType Directory -Path $base -Force | Out-Null
    $f12 = @{ base = $base; root = $root; prod = $prod; snapshot = (Join-Path $base 'no_snapshot.json') }
    $r12 = Invoke-FirstCollect $f12 @('-OutRoot', $root, '-SkipGates')
    $entries = @(Get-ChildItem -LiteralPath $base -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike 'fc_out_*' })
    $pass = ($r12.code -eq 2) -and ($r12.output -match 'SkipGates_ONLY_ALLOWED_UNDER_DRYRUN') -and ($entries.Count -eq 0) -and (-not (Test-Path -LiteralPath $root)) -and (-not (Test-Path -LiteralPath $prod))
    Add-Case 'T12_skipgates_formal_blocked_no_write' $pass ("exit={0}；提示匹配={1}；除测试日志外写入条目数={2}；forward_samples存在={3}" -f $r12.code, ($r12.output -match 'SkipGates_ONLY_ALLOWED_UNDER_DRYRUN'), $entries.Count, (Test-Path -LiteralPath $root))
} catch { Add-Case 'T12_skipgates_formal_blocked_no_write' $false ("异常：" + $_.Exception.Message) }

# T13 -SkipGates 仅允许写入 FormalRoot\_dryrun（预演隔离路径）
try {
    $f = New-Fixture 't13_skipgates_dryrun' 'SCORED'
    $dry = Join-Path $f.root '_dryrun'
    $r = Invoke-FirstCollect $f @('-OutRoot', $dry, '-SkipGates')
    $st = $null
    if (Test-Path -LiteralPath (Join-Path (Join-Path $dry $date) "daily_status_$date.json")) {
        $st = Get-Content -LiteralPath (Join-Path (Join-Path $dry $date) "daily_status_$date.json") -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    $formalDate = Join-Path $f.root $date
    $pass = ($r.code -eq 0) -and ($null -ne $st) -and ($st.skipgates_used -eq $true) -and (-not (Test-Path -LiteralPath $formalDate))
    Add-Case 'T13_skipgates_dryrun_allowed' $pass ("exit={0}；skipgates_used={1}；正式日期目录不存在={2}" -f $r.code, $st.skipgates_used, (-not (Test-Path -LiteralPath $formalDate)))
} catch { Add-Case 'T13_skipgates_dryrun_allowed' $false ("异常：" + $_.Exception.Message) }

# T14 时间戳不合格（重算清单后仍应被时间戳校验识别）
try {
    $f = New-Fixture 't14_bad_timestamp' 'SCORED'
    $r = Invoke-FirstCollect $f
    $outDir = Join-Path $f.root $date
    $statusPath = Join-Path $outDir "daily_status_$date.json"
    $st = Get-Content -LiteralPath $statusPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $st.collected_at_actual = '2027-01-04 17:00:00'
    Write-Utf8NoBom $statusPath ($st | ConvertTo-Json -Depth 8)
    $files = Get-ChildItem -LiteralPath $outDir -File | Where-Object { $_.Name -ne "SHA256SUMS_$date.txt" } | Sort-Object Name
    $sumLines = @($files | ForEach-Object { "$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash)  $($_.Name)" })
    Write-Utf8NoBom (Join-Path $outDir "SHA256SUMS_$date.txt") (($sumLines -join "`n") + "`n")
    $dr = Invoke-Drift $f.root (Join-Path $f.base 'reviews\drift.json')
    $reasons = @($dr.report.reasons) -join ' | '
    $pass = ($r.code -eq 0) -and ($dr.code -eq 2) -and ($dr.report.result -eq 'NOT_VERIFIABLE') -and ($reasons -match 'COLLECTED_AT_BEFORE_1820')
    Add-Case 'T14_timestamp_invalid_detected' $pass ("漂移exit={0}；result={1}；原因={2}" -f $dr.code, $dr.report.result, $reasons)
} catch { Add-Case 'T14_timestamp_invalid_detected' $false ("异常：" + $_.Exception.Message) }

# T15 -SkipGates 指向正式目录之外的任意路径 → 拒绝且零写入
try {
    $base = Join-Path $runsRoot 't15_skipgates_outside'
    New-Item -ItemType Directory -Path $base -Force | Out-Null
    $formal = Join-Path $base 'forward_samples'
    $outside = Join-Path $base 'outside'
    $prod = Join-Path $base 'prod_output'
    New-Item -ItemType Directory -Path $outside -Force | Out-Null
    $outsideBefore = Get-TreeDigest $outside
    $f15 = @{ base = $base; root = $formal; prod = $prod; snapshot = (Join-Path $base 'no_snapshot.json') }
    $r15 = Invoke-FirstCollect $f15 @('-OutRoot', $outside, '-SkipGates')
    $outsideAfter = Get-TreeDigest $outside
    $pass = ($r15.code -eq 2) -and ($r15.output -match 'SkipGates_ONLY_ALLOWED_UNDER_DRYRUN') -and (-not (Test-Path -LiteralPath $formal)) -and ($outsideBefore -eq $outsideAfter)
    Add-Case 'T15_skipgates_outside_root_blocked' $pass ("exit={0}；提示匹配={1}；正式根不存在={2}；正式根外目录摘要不变={3}" -f $r15.code, ($r15.output -match 'SkipGates_ONLY_ALLOWED_UNDER_DRYRUN'), (-not (Test-Path -LiteralPath $formal)), ($outsideBefore -eq $outsideAfter))
} catch { Add-Case 'T15_skipgates_outside_root_blocked' $false ("异常：" + $_.Exception.Message) }

# T16 Date 路径穿越 → 拒绝且正式目录/目标路径均零写入
try {
    $f = New-Fixture 't16_date_traversal' 'SCORED'
    $dry = Join-Path $f.root '_dryrun'
    $formalBefore = Get-TreeDigest $f.root
    $escaped = Join-Path $f.base 'escaped'
    $r = Invoke-FirstCollect $f @('-OutRoot', $dry, '-SkipGates') '..\..\escaped'
    $formalAfter = Get-TreeDigest $f.root
    $pass = ($r.code -eq 2) -and ($r.output -match 'SkipGates_ONLY_ALLOWED_UNDER_DRYRUN') -and ($r.output -match 'INVALID_DATE_FORMAT') -and ($formalBefore -eq $formalAfter) -and (-not (Test-Path -LiteralPath $escaped))
    Add-Case 'T16_skipgates_date_traversal_blocked' $pass ("exit={0}；正式目录摘要不变={1}；逃逸目录不存在={2}" -f $r.code, ($formalBefore -eq $formalAfter), (-not (Test-Path -LiteralPath $escaped)))
} catch { Add-Case 'T16_skipgates_date_traversal_blocked' $false ("异常：" + $_.Exception.Message) }

# T17 正式目录大小写变体 → 拒绝且正式目录零写入
try {
    $f = New-Fixture 't17_case_variation' 'SCORED'
    $formalBefore = Get-TreeDigest $f.root
    $upper = $f.root.ToUpperInvariant()
    $r = Invoke-FirstCollect $f @('-OutRoot', $upper, '-SkipGates')
    $formalAfter = Get-TreeDigest $f.root
    $pass = ($r.code -eq 2) -and ($r.output -match 'SkipGates_ONLY_ALLOWED_UNDER_DRYRUN') -and ($formalBefore -eq $formalAfter) -and (-not (Test-Path -LiteralPath (Join-Path $f.root $date))) -and (-not (Test-Path -LiteralPath (Join-Path $f.root '_blocked')))
    Add-Case 'T17_skipgates_case_variation_blocked' $pass ("exit={0}；正式目录摘要不变={1}；日期/阻止目录不存在={2}" -f $r.code, ($formalBefore -eq $formalAfter), ((-not (Test-Path -LiteralPath (Join-Path $f.root $date))) -and (-not (Test-Path -LiteralPath (Join-Path $f.root '_blocked')))))
} catch { Add-Case 'T17_skipgates_case_variation_blocked' $false ("异常：" + $_.Exception.Message) }

# T18 _dryrun 下的目录联接指向正式目录 → 拒绝重解析点且正式目录零写入
try {
    $f = New-Fixture 't18_junction_escape' 'SCORED'
    $dry = Join-Path $f.root '_dryrun'
    New-Item -ItemType Directory -Path $dry -Force | Out-Null
    $link = Join-Path $dry 'link_to_formal'
    $null = New-Item -ItemType Junction -Path $link -Target $f.root
    $formalBefore = Get-TreeDigest $f.root
    $r = Invoke-FirstCollect $f @('-OutRoot', $link, '-SkipGates')
    $formalAfter = Get-TreeDigest $f.root
    $pass = ($r.code -eq 2) -and ($r.output -match 'SkipGates_ONLY_ALLOWED_UNDER_DRYRUN') -and ($r.output -match 'REPARSE_POINT_PATH_COMPONENT') -and ($formalBefore -eq $formalAfter) -and (-not (Test-Path -LiteralPath (Join-Path $f.root $date))) -and (-not (Test-Path -LiteralPath (Join-Path $f.root '_blocked')))
    Add-Case 'T18_skipgates_junction_escape_blocked' $pass ("exit={0}；重解析点被拒={1}；正式目录摘要不变={2}" -f $r.code, ($r.output -match 'REPARSE_POINT_PATH_COMPONENT'), ($formalBefore -eq $formalAfter))
} catch { Add-Case 'T18_skipgates_junction_escape_blocked' $false ("异常：" + $_.Exception.Message) }

# T19 非法日历日期 → 拒绝且正式目录零写入
try {
    $f = New-Fixture 't19_invalid_calendar_date' 'SCORED'
    $formalBefore = Get-TreeDigest $f.root
    $r = Invoke-FirstCollect $f @('-OutRoot', (Join-Path $f.root '_dryrun'), '-SkipGates') '20271340'
    $formalAfter = Get-TreeDigest $f.root
    $pass = ($r.code -eq 2) -and ($r.output -match 'SkipGates_ONLY_ALLOWED_UNDER_DRYRUN') -and ($r.output -match 'INVALID_DATE_VALUE') -and ($formalBefore -eq $formalAfter) -and (-not (Test-Path -LiteralPath (Join-Path $f.root '_dryrun')))
    Add-Case 'T19_skipgates_invalid_calendar_date_blocked' $pass ("exit={0}；正式目录摘要不变={1}；_dryrun未创建={2}" -f $r.code, ($formalBefore -eq $formalAfter), (-not (Test-Path -LiteralPath (Join-Path $f.root '_dryrun'))))
} catch { Add-Case 'T19_skipgates_invalid_calendar_date_blocked' $false ("异常：" + $_.Exception.Message) }

# T20 -SkipGates 下 _blocked\logs 为指向正式目录的目录联接 → 在任何日志写入前拒绝且正式目录零写入
try {
    $f = New-Fixture 't20_logdir_junction_escape' 'SCORED'
    $dry = Join-Path $f.root '_dryrun'
    $blocked = Join-Path $dry '_blocked'
    New-Item -ItemType Directory -Path $blocked -Force | Out-Null
    $logs = Join-Path $blocked 'logs'
    $null = New-Item -ItemType Junction -Path $logs -Target $f.root
    $formalBefore = Get-TreeDigest $f.root
    $r = Invoke-FirstCollect $f @('-OutRoot', $dry, '-SkipGates')
    $formalAfter = Get-TreeDigest $f.root
    $pass = ($r.code -eq 2) -and ($r.output -match 'SkipGates_ONLY_ALLOWED_UNDER_DRYRUN') -and ($r.output -match 'REPARSE_POINT_PATH_COMPONENT') -and ($formalBefore -eq $formalAfter) -and (-not (Test-Path -LiteralPath (Join-Path $f.root $date))) -and (-not (Test-Path -LiteralPath (Join-Path $f.root '_blocked')))
    Add-Case 'T20_skipgates_logdir_junction_blocked' $pass ("exit={0}；重解析点被拒={1}；正式目录摘要不变={2}；正式日期目录不存在={3}" -f $r.code, ($r.output -match 'REPARSE_POINT_PATH_COMPONENT'), ($formalBefore -eq $formalAfter), (-not (Test-Path -LiteralPath (Join-Path $f.root $date))))
} catch { Add-Case 'T20_skipgates_logdir_junction_blocked' $false ("异常：" + $_.Exception.Message) }

# T21 -SkipGates 下 _blocked 本身为指向正式目录的目录联接 → 拒绝且正式目录零写入
try {
    $f = New-Fixture 't21_blocked_junction_escape' 'SCORED'
    $dry = Join-Path $f.root '_dryrun'
    New-Item -ItemType Directory -Path $dry -Force | Out-Null
    $blocked = Join-Path $dry '_blocked'
    $null = New-Item -ItemType Junction -Path $blocked -Target $f.root
    $formalBefore = Get-TreeDigest $f.root
    $r = Invoke-FirstCollect $f @('-OutRoot', $dry, '-SkipGates')
    $formalAfter = Get-TreeDigest $f.root
    $pass = ($r.code -eq 2) -and ($r.output -match 'SkipGates_ONLY_ALLOWED_UNDER_DRYRUN') -and ($r.output -match 'REPARSE_POINT_PATH_COMPONENT') -and ($formalBefore -eq $formalAfter) -and (-not (Test-Path -LiteralPath (Join-Path $f.root $date))) -and (-not (Test-Path -LiteralPath (Join-Path $f.root 'logs')))
    Add-Case 'T21_skipgates_blocked_junction_blocked' $pass ("exit={0}；重解析点被拒={1}；正式目录摘要不变={2}；正式日期目录不存在={3}" -f $r.code, ($r.output -match 'REPARSE_POINT_PATH_COMPONENT'), ($formalBefore -eq $formalAfter), (-not (Test-Path -LiteralPath (Join-Path $f.root $date))))
} catch { Add-Case 'T21_skipgates_blocked_junction_blocked' $false ("异常：" + $_.Exception.Message) }

$passed = @($script:results | Where-Object { $_.result -eq 'PASS' }).Count
$failed = @($script:results | Where-Object { $_.result -eq 'FAIL' }).Count
if ($failed -eq 0) { $overallResult = 'PASS' } else { $overallResult = 'FAIL' }
$summary = [ordered]@{
    suite = 'FIRST_CAPTURE_PRECONDITION_FIX_01 offline fixture tests'
    run_at = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    total = $script:results.Count
    passed = $passed
    failed = $failed
    result = $overallResult
    tests = $script:results
}
Write-Utf8NoBom (Join-Path $PSScriptRoot 'test_results.json') ($summary | ConvertTo-Json -Depth 6)
Write-Host ("SUMMARY: total={0} passed={1} failed={2} result={3}" -f $script:results.Count, $passed, $failed, $overallResult)
if ($failed -eq 0) { exit 0 } else { exit 1 }

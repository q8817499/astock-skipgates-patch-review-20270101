# AStockMA20 -SkipGates 路径安全增量补丁 v2（日志目录缺口返修）

本仓库是 `skipgates_patch` 第 2 版（v2）的完整文本镜像，供外部独立审查直接读取代码、测试脚本和结果。v1 保留在 Git 提交历史中。

## v2 修复内容

1. `-SkipGates` 在任何目录创建、日志启动和文件写入前，将 `$logDir`（`<OutRoot>\_blocked\logs`）纳入 `FormalRoot\_dryrun` 严格子路径与重解析点检查。
2. 新增 `Assert-SkipGatesWritePath`，在实际写入前逐个复核：`logDir`、`transcriptPath`、`blockedDir`、阻断记录 JSON、`history.log`、`outdir`、源文件副本目标、状态 JSON、`SHA256SUMS` 文件，以及 Python 快照写入前的 `outdir`。
3. 新增 T20/T21：`_blocked\logs` 或 `_blocked` 本身为指向正式目录的目录联接时，`-SkipGates` 必须退出码 2，正式目录摘要不变且不创建正式日期目录。
4. 明确竞态限制：`-SkipGates` 预演要求独占 `FormalRoot\_dryrun` 子树；运行期间不允许其他进程、用户或同步工具创建、删除、替换其中目录、文件或重解析点。若不能保证独占，预演结果作废并人工复核。脚本在创建目录后、启动日志前、调用 Python 前及写状态/清单前重复校验，缩小窗口，但该预演不是可抵御并发恶意替换的原子隔离机制。

## 核心文件 SHA256

- `changed/isolated/forward_samples/_tools/first_collect.ps1`：`D9825301DC8573A5996C3B35F7895966623E2DAC1DBF74DA6EF13F9548D8543E`（27,970 字节）
- `changed/tests/run_fixture_tests.ps1`：`BC16A90B5C53882B2EC49A58D4CCC46700CF49DEA798D0EB66DE92D18D87EA6C`（35,602 字节）
- `changed/tests/test_results.json`：`932AFFB5A63B3271A4776436639FAF765B1699C7D72C64F4A877895B1FC4A9A8`（6,541 字节，21/21 PASS）

## 差异文件

- `diffs/from_v1_first_collect.ps1.diff`：v1 → v2 的 `first_collect.ps1` 差异。
- `diffs/from_v1_run_fixture_tests.ps1.diff`：v1 → v2 的测试脚本差异（新增 T20/T21）。

## 边界

仅补强第 6 项 `-SkipGates` 路径安全；未修改其他五项修复、`check_drift_2035.ps1`、生产代码、生产配置、计划任务、正式 `forward_samples` 目录、2027-01-04 首采产物或第二阶段内存优化相关文件。

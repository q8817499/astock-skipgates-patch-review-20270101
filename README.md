# AStockMA20 -SkipGates 路径安全增量补丁（独立审查用）

本仓库是增量补丁 `skipgates_patch.zip` 的完整文本镜像，供外部独立审查直接读取代码、测试脚本和结果。

## 文件

- `changed/isolated/forward_samples/_tools/first_collect.ps1`：路径安全补强后的完整采集脚本。
- `changed/tests/run_fixture_tests.ps1`：19 项离线夹具测试脚本（新增 T15–T19）。
- `changed/tests/test_results.json`：19/19 PASS 测试结果。
- `MIRROR_SHA256SUMS.txt`：本仓库三个核心文件的 SHA256。

## 核心文件 SHA256

- first_collect.ps1：`C73AB81D86322DB8FF760892093D771C6AF398C0B915423952674EBFCE9CE527`（26,122 字节）
- run_fixture_tests.ps1：`10D74F216F94AEFE08CB103871D94B063CD6047FB64B01BED0167C8F72B016B7`（32,993 字节）
- test_results.json：`0CB25129FC0D22C7AAB72A89F700AA46F1B4E88B21F31784476F59A603229F06`（5,952 字节）

## 补丁 ZIP

`skipgates_patch.zip`，25,432 字节，SHA256 `D2185FD9F92C939D667D0952A2166E585BA6608B5D6693491A3965EE25F5CEB9`。

## 修改摘要

1. `Date` 先校验 `^\d{8}$` 与合法日历日期（ParseExact 且回读一致），拒绝 `..\..\escaped`、`2027-01-04`、`20271340`。
2. `-SkipGates` 下最终 `$outdir` 与 `$blockedDir` 必须严格位于 `FormalRoot\_dryrun` 之下（`Test-PathStrictlyWithinRoot`，大小写不敏感且带路径分隔符边界）。
3. 对 `_dryrun`、`OutRoot`、`$outdir`、`$blockedDir` 的既有路径组件逐一检查 `ReparsePoint` 属性，拒绝目录联接、符号链接等重解析点。
4. 所有拒绝在任何日志/目录创建之前发生，退出码 2，消息 `SkipGates_ONLY_ALLOWED_UNDER_DRYRUN`。
5. 新增 T15–T19；T12 正式目录、T13 合法 `_dryrun` 预演保持 PASS。

## 边界

仅补强第 6 项；未改动其他五项修复、`check_drift_2035.ps1`、生产代码、计划任务、正式 `forward_samples` 目录或原始完整交付 ZIP。

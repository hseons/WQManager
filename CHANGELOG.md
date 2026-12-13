# Changelog

All notable changes to HD Manager are documented here.

## [0.7.1] — 2026-12-13

首个版本。UI、备份格式和恢复校验沿用 WQManager 0.7.1。

### 访问层

- 新 target `HDManager`，用 hotd0g 取代 worse_query。
- 覆盖 `Data/Application`、`Media`（读写）和 `Mobile Documents`（只读）。
- 最低系统降到 iOS 16.0，iOS 17/18/26 的 API 走 `@available` 降级。

### 签名

- 需要 `application-identifier = <TEAM>.<bundle id>`，否则 XPC 返回
  `CONNECTION_INTERRUPTED`。
- `scripts/sign_hdmanager_ldid.sh` 重签主 App 和扩展，产出
  `HDManager-<version>.ipa`、`.sha256`、`-dSYM.zip`。

### 限制

- `fid=`（Library inode 路线）在 27.0.1 上被拒。
- 27.3 RC / 27.3 正式版未真机回归。
- iOS 16/17 的降级 UI 未完整实测。

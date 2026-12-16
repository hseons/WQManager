# Changelog

All notable changes to HDmanager are documented here.

## [0.7.1-1] — 2026-12-14

### 跨 Bundle ID 激活

- 接入 blobswap / hotd0g 激活助手 Token 流程，设置页可生成并复制 App 容器、`Media`、`Library` 三个根目录的 Token。
- 目标 App 可从剪贴板导入 Token，启动时自动重新消费；访问层优先使用已消费根目录，不再要求目标 App 使用助手自己的 Bundle ID。
- 增加 Token 清除、活动路径展示、blobswap 与 Facet 项目入口，并补充 GPL 归属说明。
- README 增加胶囊式版本、系统、技术栈和许可证徽章。

## [0.7.1] — 2026-12-13

首个版本。UI、备份格式和恢复校验沿用 WQManager 0.7.1。

### 访问层

- 新 target `HDManager`，用 hotd0g 取代 worse_query。
- 覆盖 `Data/Application`、`Media`（读写）和 `Mobile Documents`（只读）。
- 直接列出 App 数据容器，先显示名称，再异步补齐大小，避免首次列表等待 inode 扫描。
- 最低系统降到 iOS 16.0，iOS 17/18/26 的 API 走 `@available` 降级。

### 签名

- 需要 `application-identifier = <TEAM>.<bundle id>`，否则 XPC 返回
  `CONNECTION_INTERRUPTED`。
- `scripts/sign_hdmanager_ldid.sh` 重签主 App 和扩展，产出
  `HDmanager-<version>.ipa`、`.sha256`、`-dSYM.zip`。
- 分享导入使用 `hdmanager://` 入口，主 App 与扩展配置相同 App Group。

### 限制

- `fid=`（Library inode 路线）在 27.0.1 上被拒。
- 27.3 RC / 27.3 正式版未真机回归。
- iOS 16/17 的降级 UI 未完整实测。
- iOS 16/17 真机分享导入与真机首屏速度尚未实测。

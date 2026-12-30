# Changelog

All notable changes to HDmanager are documented here.

## [0.7.3] — 2026-12-23

### 修复
- 导出备份改为单个 `.wqbackup` 文件（AppleArchive，保留符号链接），保存到“文件”后不再变成文件夹；导入同时兼容旧版 `.wqbackup` 文件夹。

- 备份和恢复校验无法创建目录枚举器时返回错误，不再把枚举失败当成空目录。
- 恢复写入失败后，自动回滚前再次核对目标容器和 App 运行状态。若目标正在运行，或状态未知且用户未确认关闭，保留恢复日志和安全备份，待关闭 App 后再修复。
- 读取目录和校验文件遇到权限错误时重试授权。
- 完整查找后未找到名称库的结果缓存一天，手动刷新可立即重试。共享容器列表在后台解析名称，滚动时不再同步查库。

## [0.7.2] — 2026-12-22

### 新增

- 空间透镜可以移动、复制文件和文件夹。同名可替换、保留两者或跳过，文件夹还可合并。
- 意外退出后，下次打开可在「记录」中查看并复制崩溃报告。扫描结果为空时可复制诊断信息。
- 备份完成页、详情和恢复确认页列出备份期间持续变化的文件数。

### 修复

- 在 LiveContainer 等无法连接 hotd0g 服务的环境里，访问层回落到 worse_query（仅限未修补该技术的 iOS 版本）；直接列 App 容器失败时改用标准枚举路径（LaunchServices 数据库 + 按容器授权），不再中止扫描；扫描诊断会记录失败原因。
- iOS 27.3.1 上按最新 LaunchServices 名称库布局读取 App 名称，直接列 App 容器时同样生效；扫描诊断新增名称库信息，工具菜单可复制诊断。
- 访问能力、扫描状态和诊断报告不再用 WQ 专属的系统限制解释 HD 的结果。刷新失败时保留上次索引。
- 访问报告和历史记录的导出文件名、致谢页维护者的项目名改用 HDManager。
- 开启「减弱动态效果」时，顶部进度提示不再被灵动岛遮挡。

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

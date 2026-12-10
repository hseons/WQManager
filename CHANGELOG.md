# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
semantic versioning once it reaches 1.0.

## [0.7.1] — 未发布

Version 0.7.1, build 10. 0.7.1 加入了备份加密，让首页扫描、大文件、搜文件快了很多，并重新整理了设置页。

### 备份加密

- 备份前可以选择「加密」（默认）或「不加密」。加密的备份只有这台手机能打开：密钥分两半，一半在
  钥匙串、一半在 App 自己的文件夹，支持安全隔区时还会再包一层。选不加密要勾选「我已了解风险」、
  按住 3 秒，再确认一次。批量备份开始前同样选择一次，并记住这次的选择。
- 第一次加密前会问是否开启「打开加密备份前验证」（面容 ID、触控 ID 或锁屏密码）。开启后，查看、
  恢复、导出加密备份前验证一次，同一次操作只验证一次。手机没有设置锁屏密码时会提醒。
- 加密备份可以照常校验、浏览、预览、找回单个文件、与其他备份对比、改备注和设为重要；只解密用到
  的部分，用完即删。
- 已有的未加密备份可以「改为加密」：边核对边加密，完成并回读确认后才删除原来的未加密备份。
- 新增设置 › 备份加密：密钥状态、打开前验证的开关、恢复密码、重置加密密钥。重置时先让每份加密
  备份都能用新密钥打开，再切换，中途被打断下次会接着完成。
- 恢复密码：手机上的密钥丢失时（换签名证书覆盖安装、钥匙串被清空、用整机备份换到新手机），用它
  重新打开以前的加密备份。它和备份放在一起；删除 WQManager 时备份会一起被删除，恢复密码也就用
  不上了。第一份加密备份完成后会提示设置一次。
- 导出加密备份时设一个导出密码，收到的人输入它才能导入；导出未加密备份时会先问是否用密码加密。
  导入时密码不对不会留下任何东西，连续输错要等的时间会加倍。
- Wi‑Fi 迁移改为加密传输：迁移码里带一把一次性钥匙，只有扫到这个码的手机能解开。加密备份到了
  新手机仍是加密备份，未加密的仍是未加密。录屏、投屏时迁移页会隐藏二维码，截屏后会提醒。接收的
  手机需要 0.7.1 或更高版本；收到 0.7.0 的迁移码时会提示发送的手机更新。
- 恢复改为两段式：加密备份先解密到暂存区并逐个核对，再写入 App；恢复前留下的安全备份只在核对来源
  后才用于回滚，别处拿来的备份不能冒充。

### 备份存储

- 备份从 App 的 Documents 移到 App 自己的支持目录，默认不在「文件」App 中显示，也不进入 iCloud
  与电脑备份；两者都可以在设置 › 备份存储里打开。从 0.7.0 升级时自动整理，原来的备份、回收站和
  记录都保留。
- 删除备份时先整体移出备份库再删除，不会留下删到一半的备份。

### 扫描与文件

- 建文件清单改用批量读取，真机上快 5–40 倍；大文件第一次打开从约 26 秒降到约 1.5 秒，搜文件和
  再次打开大文件时没变的 App 直接沿用，约 0.3–0.6 秒。
- 首页扫描从约 5.4 秒降到约 2.2 秒；最多同时处理 4 个 App。
- 「1 个受限」不再误报：批量读取被拒绝的文件夹改为逐个读取。

### 设置

- 设置页分为「备份」「安全」「应用」「存储与清理」「关于」五组；只有光看名称不知道做什么的项目才
  带一行说明，不再显示当前状态。
- 新增「备份加密」页，放密钥、验证、恢复密码和重置密钥；「备份存储」页只管备份放在哪里，「包含在
  iCloud 与电脑备份中」补了说明。
- 「App 索引」和「清除 App 索引缓存」合成一行；「检测更新」改为版本号旁的小按钮。

### 其他

- 单个 App 的备份页改为时间线，新增备份详情页；恢复改为一张面板，修复中断时写明事实。
- 批量备份的进度与结果页改版；选 App 页滑动不再掉帧。
- 应用图标在所有页面统一显示，App 更新后才重新获取。
- 备份时跳过套接字、管道等特殊文件；带韩文、日文浊音、重音字母的文件名备份与恢复后保持原样。
- 打开 App 时不再误弹「有操作正在进行」。

## [0.7.0] — 2026-12-08

Version 0.7.0, build 9. 0.7.0 全面重做了界面，接通了备份与记录的流程，并让恢复、回收站和
备份更安全、更可靠。

### 首页

- 顶部总览卡显示所有 App 的数据占用和 iPhone 已用空间，下方是「空间变化」「备份」两张小卡
  和工具入口。
- 轻点某个 App，操作面板会从底部弹出；面板上的「当前情况」显示 7 天变化、备份、缓存和
  回收站（回收站为空时显示数据大小），轻点任一格即可跳到对应页面。
- 列表新增多种排序方式；搜索时顶部卡片会自动收起，结果不再被键盘挡住。
- 备份、恢复、清理完成后只刷新受影响的 App，不再重扫整台设备。
- 名称较短的 App 现在显示真实名称。之前这类名称在系统 App 数据库里的存放方式没有被
  识别，部分 App 只能显示 Bundle ID。
- iOS 26 上，Apple 自带 App 改用系统渲染好的图标，不再只剩底色和玻璃层；之前缓存的残缺
  图标会被清掉。
- 图标加载时显示占位闪光，加载完成后弹入，不再先闪一下首字母。

### 工具

- 新增工具页，空间变化、大文件、搜文件、批量备份和共享数据都集中在这里。
- 搜文件的匹配和排序改在后台进行，扫描时输入也不再卡顿。

### 备份

- 备份总览可按 App 或按时间查看，每个 App 都有自己的备份列表。
- 新增「新建备份」和「备份当前数据」，不必再先回首页找 App。
- 选择「校验备份内容」即可核对备份是否完好，每个版本都会显示最近一次校验的时间。
- 无法读取的备份会集中显示在「异常备份」里，并说明原因。
- 现在可以直接从备份页恢复：会先按 Bundle ID 找到设备上的 App，再进入恢复工作台。
- 快速备份不再包含 `Library/Caches`，与 Apple 自己的备份一致；完整备份和自定义备份不变。
  恢复一份快速备份后，App 的缓存为空，由 App 重新生成。
- 备份期间有文件发生变化时，会重新读取这些文件（最多 3 次），不再导致整次备份失败；仍在
  变化的文件会记在备份清单里。之前部分 App 在真机上一直备份失败，提示
  「Library 在复制过程中发生变化或复制不完整」。
- 目标 App 正在运行时不再备份。
- 批量备份改为排队依次进行；备份或导入完成后，会提示接下来可以做什么。
- 批量备份页会自己加载 App 图标，不再只有在应用页加载过的 App 才有图标。

### 清理

- 已选的空间会在圆环和底栏中实时显示。
- 确认清理改为长按，避免误触；清理时按 App 逐个显示进度。
- 清理完成后，可直接查看操作记录。
- 从操作面板进入时只清理当前这个 App；其他页面改动数据后，清理页会自动重新扫描。
- 正在运行的 App 会被跳过。
- 切到其他标签页时，清理和扫描会在后台继续，不会再中途停下并提示「清理已停止」。

### 记录与设置

- 轻点一条记录即可查看操作详情；向左轻扫可删除记录，或复制路径和错误信息。
- 记录页、设置页和同意页换上了新样式；同意页按条目分段，并可打开完整文档。
- 英文界面下，空间透镜的导出和删除记录不再显示中文。

### 安全

- 恢复、修复中断的恢复、重复文件清理、移入或移出回收站时，如果目标 App 正在运行，操作会
  被拒绝。
- 系统无法判断 App 是否在运行时，会先请你确认已关闭，确认后才继续。之前「无法判断」会被
  当成「没在运行」直接放行，或者直接拒绝。
- 从不确定由哪些 App 使用的共享容器中移出项目，也需要先确认；之前会直接放行。
- 每次移入回收站前都会重新核对容器身份、路径和文件本身，绝不以复制代替移动。
- 回收站在删除前会校验项目，删除失败时会给出提示。

### 其他优化

- 标签栏会随滚动缩小，再次轻点当前标签即可回到顶部。
- 修复了 iOS 26.5 上无法列出 App、名称显示乱码的问题：系统 App 数据库的记录格式变了，
  新增 `26.5` 布局后，测试设备上 1354 个容器路径全部对上。
- 修复了 iOS 26 上应用页和备份页放置搜索按钮时崩溃的问题。
- 分享收件箱和回收站现在使用签名中实际的 App Group；用其他 App Group 签名的旧版本留下的
  回收站内容会自动搬到新位置。
- 修复了操作记录、图标服务在多线程下可能导致崩溃的问题。
- 读屏不再念出大文件页的调试信息。
- 日期和大小统一跟随 App 内选择的语言：系统为中文、App 选英文时，部分日期之前仍显示中文；
  各页面的大小写法也统一了。
- 切换浅色、深色模式后，文档页、致谢页和清理确认里的边框颜色会随之更新。
- 备份或恢复失败后点「访问能力」，会先切回发起操作的标签页，不再像没有反应一样。
- 从空间透镜返回上一页时，会立即停止后台测量。
- 修复了页面已经关闭时，在清空记录、空间透镜删除或共享容器移动的确认框里点「取消」
  可能导致崩溃的问题。

### 开发者相关

- 备份清单新增 `ExcludedPaths`（快速备份没有包含的目录）和 `ChangedDuringBackup` /
  `ChangedDuringBackupCount`（备份期间一直在变化的文件），旧版本读取时会忽略它们。
- 访问与扫描日志只输出到 stderr，带控制台启动（Xcode、`devicectl --console`）时可以直接
  看到；不再在内存里无限累积，也不落盘。
- 删除约 1100 行没有调用方的代码、56 条无用文案、重复的 `Resources/LICENSE`，以及 Xcode
  模板留下的 `Main.storyboard` 与 `ViewController`。
- 字体、底色、分割线、标签的重复实现合并到 `WQMTheme`；首页、清理页拆出独立的视图文件。
  圆形图标底座和胶囊按钮也改用 `WQMTheme` 里的共享函数，外观不变。
- 删除备份、清空记录、修复中断的恢复、空间透镜删除、共享容器移入回收站和恢复，六处
  二次确认改用同一个 `WQMTwoStepConfirmation`，文案和步骤不变。
- 新增 `WQMPerf` 扫描计时：只在 Debug 或以 `WQM_PERF=1` 编译的版本中生效，普通 Release
  中完全不编译，用法见 `docs/BUILDING.md`。
- UI 测试跟上 0.7.0 的界面，模拟器上 51 个用例全部通过；新增 LaunchServices 短名称和
  系统图标数据的单元测试。
- 修复 `tests/check_project.py` 把 `%% o` 误判为格式占位符的问题。
- 文档：README 截图换成 0.7.0 的九个页面（中英文），新增「0.7.0 新增内容」；安全说明、
  FAQ、`docs/ARCHITECTURE.md`、`docs/BUILDING.md` 更新到 0.7.0。

## [0.6.2] — 2026-12-01

Version 0.6.2, build 8. 新增恢复工作台、Wi‑Fi 分享与换机迁移。

### Added

- 恢复工作台：从「应用」里的某个 App 打开，按时间倒序列出它的备份，先校验
  备份内容，再列出恢复时会新增、替换、清空的目录。备份页也能直接进入，只是
  没有目标 App 时看不到与当前数据的差异。
- Wi‑Fi 分享：在「找回文件」里选中某个文件版本，生成二维码或链接，同一网络
  下的设备可直接下载；15 分钟失效，离开页面或切到后台立即停止。
- Wi‑Fi 迁移：备份操作菜单里的「Wi‑Fi 迁移」把整份备份打包成迁移包，新机扫
  码或粘贴迁移码接收，先核对 SHA-256，再校验清单与内容，最后进入恢复预检。
- 外部迁移码链接：系统相机扫到的 `wqmanager://receive` 链接会直接进入接收流
  程；只有通过 `WQMMigrationCode` 校验的链接才会被接受。
- 从照片识别迁移码：接收页新增入口，可从相册选截图或照片，用 Vision 找出其中
  的迁移码。识别只看二维码、只认通过 `WQMMigrationCode` 校验的内容；超过
  40 MB 的照片直接拒绝，超大图先降到 2400 像素再识别，不会一次性解码原图。

### Fixed

- `WQMReleaseVersion` 回到跟随 `MARKETING_VERSION`。build 7 的发布包里它还是
  `0.5.0`，导致检查更新时把 0.6.1 判成新版本。

### Changed

- 版本号前进到 0.6.2（build 8）。

## [0.6.1] — 2026-11-29

### Added
- 共享容器列出全机的 App Group：每个容器带真实标识符与大小，测试设备 244 个。归属仍只对本构建验证。
- 任意可读的共享容器都能清理，别人的容器先提示共用情况再移入回收站；长按单项可直接移到回收站。

### Fixed
- 编辑态第一行的勾选圆圈现在会显示，选中状态对 VoiceOver 可见。

### Changed
- 发布包改用 ldid 签名并携带 App Group，bundle id 保持 `mumu.pduola.WQManager`。

## [0.6.0] — 2026-11-28

Version 0.6.0, build 6. Adds shared-container cleanup — the second half of
issue #4 — on top of the 0.5.1 overview.

### Added

- Clean up the shared App Group this build owns: select files or folders in the
  container, review what moves, and send them to the recycle bin instead of
  unlinking them. Restore from Settings › Recycle Bin; every move is recorded.
  Other containers stay read-only, because their membership cannot be proven.

### Changed

- The storage trend chart now colours each segment by direction: growth in red,
  shrinkage in green. It prints the newest size and the latest comparable delta,
  keeps flat series off the edges, and thins long histories instead of packing
  samples together.
- The shared-container overview says when this build carries no App Group
  entitlement, instead of showing "0 containers" as if the device had none.

### Fixed

- A scan-history entry with an unreadable date can no longer empty the whole
  history: out-of-range samples are skipped on load and rejected on record.

## [0.5.1] — 2026-11-28

Version 0.5.1, build 5. The build number stays monotonic across the 0.5 line,
so installing this over build 4 is an update rather than a downgrade.

### Added

- Read-only overview of shared (App Group) and extension containers, split by
  evidence: verified, name-only, unknown, extensions. One row per container
  identity; browsing and selection export only.
- Directory snapshots: record a metadata-only snapshot per app, compare the
  newest two for folder growth, and open Space Lens at the folder.

### Fixed

- The Apps index scan keeps running when you switch tabs or open a detail page,
  and hands the progress banner back so it no longer hovers over another screen
  or blocks an operation started there.
- The structured-file inspector picks the format from the file header, cancel
  actually stops a working copy, and a page past the end reports the last page.
- Storage details show the newest measured size and break the trend at coverage
  changes instead of reporting them as growth.

## [0.5.0] — 2026-11-18

The app and share extension display version **0.5**, build **1**. The internal
release revision and Git tag are 0.5.0 / v0.5.0.

### Added

- Global file search across accessible apps: streamed scan results, file
  name/relative path/app name matching, type and minimum-size filters,
  path/size/newest sorting, in-place previews and jump-to-containing-folder.
- Space changes can compare the previous scan or the last 7/30 days, with a
  growth ranking, known-total/net-change footer and an all-app trend chart.
  Per-app detail shows current size, previous-scan change and 7-day change.
- Large-file and duplicate audit with SHA-256 confirmation and per-app
  duplicate groups. Cleanup keeps at least one copy per app and moves files to
  the Space Lens bin.
- Export center: choose files across apps, filter by type, then share the
  staged folder or save it through the system document picker. Export history
  is recorded only after the destination completes or the user cancels.
- Space Lens bin entries can be restored to their original folder, removed
  individually, or emptied together.

### Changed

- The Apps tools menu now exposes storage changes, batch backup, file audit and
  global search in one place.
- Duplicate buckets are grouped by app and size; a duplicate in another app is
  never treated as a replacement. The cleanup screen refuses to select the last
  remaining copy of an app.
- Export staging is cleaned on cancel, failure, a missing window or share
  completion; abandoned `WQMDataExport-*` trees are removed by housekeeping.
- History shows a record left Running by a previous process as Interrupted
  instead of a permanent in-progress state.

### Fixed

- Static-analyzer warnings in `wq_drop_grant` (NSNumber pointer used as a
  boolean) and the Space Lens path list (`nil` name passed to `addObject:`).
- Space changes ranking footers no longer sit under the floating tab bar.
- Export history no longer records success merely because the share sheet was
  presented.
- Unused localization keys were removed; English and Simplified Chinese remain
  at parity.

## [0.4.4] — 2026-11-16

The app and share extension display version **0.4**, build **16**. The internal
release revision and Git tag are 0.4.4 / v0.4.4.

### Fixed

- History rows no longer squeeze the status badge: the badge keeps its intrinsic
  width and the secondary line yields instead, so states such as 成功/已回滚 stay
  readable at every text size. Secondary text is capped at two lines.
- The stale-index notice on 应用 now reads "… · 下拉可重试" and uses the warning
  colour, so a failed refresh is visible instead of a neutral caption.

### Changed

- 清理 hides the selection count and the quick-filter row when nothing is
  eligible, and the empty card can be tapped to scan again.
- 备份 timestamps read 今天/昨天/日期 plus the time, making backups of the same app
  easier to tell apart.
- Date formatters are cached per locale instead of being rebuilt for every row in
  记录 and 备份.

## [0.4.3] — 2026-11-16

The app and share extension display version **0.4**, build **15**. The internal
release revision and Git tag are 0.4.3 / v0.4.3.

### Added

- Progressive app-list snapshots during scanning and a single-app refresh action
  that rechecks container identity. Cancelled scans keep the previous index;
  refreshing one app does not create a whole-scan history sample.
- Persistent serial backup jobs with explicit restart/resume and quick/full scope
  confirmation. Jobs store identifiers instead of container paths and resolve
  current apps before execution. Backgrounding pauses subsequent jobs.
- Direct access diagnostics from app actions and backup/restore failure dialogs.
- Read-only binary/XML plist trees and SQLite table/schema browsing with 100-row
  pages, plus user-selected CSV export. SQLite opens only a private working copy
  of the database and WAL; changing files and active rollback journals are rejected.
- GitHub Actions configuration/localization checks, 22 portable test programs,
  simulator builds and five UI regression flows. Hosted Xcode 26 builds use an
  isolated compatibility project generated from the main project's settings.

### Changed

- File catalogs sort once; searches debounce for 180 ms and filter in the
  background with stale-result checks.
- Text/JSON reads and image decoding move off the main thread. Text previews show
  at most 64 KiB, images use thumbnails capped at 4096 pixels, and truncated-text
  footers no longer conflict with the preview's bottom constraint.
- UTF-8 truncation preserves complete characters; expanded JSON must fit the
  display limit. Full source files remain available through sharing.

### Limits

- Plists: 8 MiB, 200 tree items/page. Database + WAL: 512 MiB; close the source
  app first. Each displayed/exported value is bounded to 4 KiB; BLOBs show sizes.
  CSV is limited to 10,000 rows / 16 MiB and incomplete exports are removed.
- Background grace is controlled by iOS. An interrupted active job is backed up
  again on explicit resume. Physical-device access/signing validation is pending.

## [0.4.2] — 2026-11-16

The app and share extension display version **0.4**, build **14**. The release
revision remains 0.4.2 for tags and update detection.

### Added

- Settings → Access capabilities: runtime signing evidence, usable App Group,
  exact OS build, device/simulator environment and protected-data availability.
- On-demand checks of one indexed app: token failure stage, current container
  identity, directory open/list results and bounded file-read samples for
  Documents, Library and tmp. Results include actionable failure explanations.
- User-initiated redacted JSON reports without app names, bundle IDs, paths,
  tokens, raw logs or file contents. Untested categories and write access remain
  explicit; no full-disk scan or target mutation is used for diagnostics.

### Changed

- Keep the visible version at 0.4 while increasing the build number. Compare
  the internal release revision when checking for updates.

## [0.4.1] — 2026-11-16

### Fixed

- Complete nullability contracts in the shared backup helpers, including optional
  output pointers and signatures that can fail.
- Use a typed implementation for the process-service lookup instead of
  `performSelector:`, and pass a measurement result for a missing Space Lens path.
- Keep the deletion menu action typed during construction and show a trash icon
  for file-deletion history records.
- Observe Space Lens appearance changes with trait registrations and let the
  image renderer choose its display scale without the deprecated main-screen API.

## [0.4.0] — 2026-11-15

### Added

- Storage changes: keep the last 60 scan snapshots, rank app growth, and show
  per-app history with a trend line. Unknown measurements and changed container
  identities break a series instead of producing misleading deltas.
- Find files: bounded, cancellable metadata indexing inside one app, size ranking,
  filename/path search, extension/minimum-size filters, previews and a direct
  jump to the containing folder in Space Lens. Partial scans are labeled.
- Batch backups: select apps, run quick/full backups sequentially, inspect results,
  retry failed items, and stop pending jobs after the active backup completes.
- Backup notes and important-backup protection, preserved through export/import.
  Protected backups are excluded from automatic retention and manual deletion
  until protection is explicitly removed.
- Browse backup contents and compare same-app, same-scope backups. Metadata
  comparison is the default; optional SHA-256 comparison reads equal-sized file
  contents. Incomplete scans do not produce a complete comparison result.
- Custom backups: select up to 128 directories inside Documents, Library or tmp.
  Format 3 records the exact requested paths; restore and automatic safety backup
  use that same scope, preserving unselected siblings. Format 2 stays readable.
- WQ extension research plan: capability diagnostics, read-only App Groups and
  extension-container overview, structured-file inspection and directory changes.

### Changed

- App action sheet scrolls to accommodate the additional tools and large text.
- New directory reads share the operation gate with mutations. An old banner
  dismissal no longer hides a newly started operation.
- Custom retention groups include the directory selection, keeping unrelated
  custom selections independent. Backup metadata writes are atomic and synced.

### Validation

- Added portable tests for scan history, file catalogs, serial queues, custom
  selection validation and real backup/restore services with an injected access
  bridge, including low-load restore, export/import and failure rollback.
- Container authorization, signing and power-loss behavior still need supported
  physical-device validation. The next-step plan records these gates.

## [0.3.2] — 2026-11-13

### Added

- Apps: filter by size (large / medium / small / unknown) and by source (system /
  third-party), sort by scan order, name, or size. Filters and sort survive a
  relaunch, every menu checks the active option, and a search or filter with no
  match gets its own empty state.
- Apps and Backups: search also matches pinyin initials, so `wx` finds 微信 and
  `zp` finds 照片.
- Backups: grouped per app (newest group first) with per-group totals and a
  search field. An optional retention policy (keep all / 1 / 3 / 5 / 10 per app
  and scope) runs at launch and on demand, never touches automatic safety
  backups, and reports how many old backups it removed.
- History: export every record as CSV, and show each status as a badge on the
  trailing edge of the row.
- Space Lens: browse an app container one level at a time as a bubble map whose
  area follows size. Drill into folder bubbles, tap a file bubble for a preview,
  jump anywhere through the breadcrumb, and switch to a precise list.
- Space Lens: bubbles are transparent rings of light with a type icon — folders,
  databases, videos, images, archives, documents — and the tint follows the
  interface style.
- Space Lens: select several items to export or delete, swipe a list row to
  delete one, or long-press a bubble for preview, share, copy path or delete.
  Deletions ask for scope acknowledgement, land in a bin, and are recorded.
- Space Lens: a file preview — pinch-zoom images, pretty-printed JSON,
  monospaced text up to 2 MB, inline video and audio, and a 4 KB hex dump for
  everything else, readable at full speed even for a multi-gigabyte file.
- Space Lens: a bin under Settings → 数据 that lists every deleted session with
  when and where it came from, restores items to their original folder (a
  same-name file is never overwritten), removes single items, or empties it.

### Fixed

- Space Lens: the back gesture walks the container path one level per swipe and
  only leaves the map at the container root; file bubbles no longer show the
  internal `file:` prefix.
- Restore picker popover is anchored to the table instead of the navigation bar,
  which now holds the filter buttons.

## [0.3.1] — 2026-11-12

- Storage panel: inspect and clean invalid or interrupted backups and temp files.
- Keep only the newest automatic safety backup per app.
- Clean up staging left behind by shared imports.

## [0.3.0] — 2026-11-12

### Added

- Low-load profile (Standard / Automatic / Low-load); Automatic follows thermal
  pressure, Low-load always runs slower and cooler.
- Long operations move into a top capsule; tap to expand, keep using the app.
- The app action sheet blurs the screen behind it.
- Telegram channel link in Settings → About.

### Changed

- Backup: 6 → 4 metadata passes. Restore: 6 → 5 full reads; Low-load: 3.
- Copying and hashing run in bounded batches with short pauses.

### Fixed

- Restore journals and backup manifests are fsync'd; corrupt journals block
  new restores.
- No invisible backup directory after a failed publish; stale temp files are
  cleaned at launch.
- Free-space check, delete protection for referenced backups, running-app check.

## [0.2.1] — 2026-11-11

### Added

- Settings → Check for Updates: reads the latest GitHub release and links to it,
  so users can see whether a newer build exists without leaving the app.
- Tab bar uses a dark-green highlight for the selected item.
- Scan diagnostics: `Documents/scan-diag-latest.log` records each app's
  `grant` / `label` / `measure` timings plus a watchdog line.

### Fixed

- Large scans no longer stall around the kernel sandbox-extension limit: each
  app's token is released right after measuring instead of being kept until the
  LRU evicts it.
- Scans no longer stall on a single huge or badly fragmented container: the
  quick pass budgets each tree (12,000 entries / 0.25 s) and deferred apps are
  measured afterwards with their own progress, so the app count keeps moving.
- The update check resolves `releases/latest` via its redirect, avoiding the
  unauthenticated GitHub API rate limit.

## [0.2.0] — 2026-11-11

### Fixed


- Remote icon lookups no longer treat network errors as a permanent "not on
  the store" result: transient failures get one retry, misses expire after
  24 hours, and requests are paced to avoid burst throttling. A late remote
  image can also no longer be overwritten by a letter fallback, and revisiting
  a fallback row reloads a previously downloaded icon from disk.

- The cleaner dashboard ring now re-resolves its colors when the interface
  style changes, so it stays visible in dark mode.

- Builds no longer fail on `Failed to write Objective-C generated asset symbols.`
  The project does not use the generated asset-symbol constants, so
  `ASSETCATALOG_COMPILER_GENERATE_ASSET_SYMBOLS` is now `NO` (Xcode's actool was
  denied writing `GeneratedAssetSymbols.h` into DerivedData on this machine).

- The share extension now asks the system to open WQManager after a successful
  import (responder-chain fallback when `NSExtensionContext.openURL:` refuses).
  If the system still keeps the share sheet open, the queued file is imported
  automatically the next time WQManager becomes active.

- Cleaner rows no longer clip text at large Dynamic Type sizes; every row uses
  intrinsic height and a `>= 52 pt` minimum.
- Dashboard progress ring no longer jitters when the selection changes.
- Cleaner drawers expand/collapse inside the table update transaction, so the
  app icon no longer jitters while the card resizes.

### Added

- Settings → About now links to the project on GitHub, with the star icon and a
  short "give it a star" line (0.2).

### Changed

- Version 0.2 (build 2).
- Cleaner list redesigned after the iOS 26 "storage" pattern: big selection
  circle, app icon, title + subtitle, right-aligned size, chevron, and a
  per-app drawer with `Library/Caches` / `tmp` as selectable sub-rows.
- Primary cleaner action shows the selected byte total: "Clean selected X".
- History records are grouped by day and operation type; groups collapse into a
  single card and expand on tap. Added "Expand all / Collapse all groups".
- Removed the sparkle emoji from the cleaner button and tab bar icons.
- New tab bar glyphs for Apps and Clean, plus a dedicated scan glyph for the
  loading state.
- Third-party credits are now an in-app screen with author avatars and links.

## [0.1.0] — 2026-11-11

First public source release.

### Added

- App data overview: container enumeration, sizes, identity status, display
  names from Launch Services.
- Quick and full app-data backups with staged publication and content hashes.
- Validated backup browser and `.wqbackup` export/import through the share
  extension and Files.
- Same-bundle-ID restore with automatic safety backup, recovery journal,
  post-write hash verification, rollback and crash recovery hints.
- Per-app cache cleaner for `Library/Caches` and `tmp`, with per-directory
  selection, container identity re-checks and cancellation.
- Two-stage confirmation for destructive actions; the typed stage can be
  disabled in Settings.
- Operation history with grouping by day and operation type.
- Icon resolver with local sources, generic-placeholder detection, App Store
  artwork fallback and disk cache.
- Localized interface (Simplified Chinese and English), legal gate, safety
  documentation, third-party credits with author avatars.
- Portable safety, backup store, operation store and archive tests runnable
  with `bash tests/run_tests.sh`.

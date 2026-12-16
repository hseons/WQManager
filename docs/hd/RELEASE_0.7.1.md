# HDmanager 0.7.1

HDmanager is a separately maintained iOS app data manager powered by [hotd0g](https://github.com/lostfnm/hotd0g). **Minimum deployment target: iOS 16.0.** The versions listed by hotd0g upstream are not a list of iOS versions tested with HDmanager.

- List app containers directly, show app names first, then fill in storage sizes.
- Fix the HDmanager share-import entry point and align the app/extension App Group configuration.
- Keep the `.wqbackup` format compatible with WQManager. The [README](https://github.com/hseons/HDManager#readme) now includes English and Simplified Chinese documentation and shared UI screenshots with sample data.

This release passed local tests, a simulator Debug build and an unsigned device-target Release build. **Share import on iOS 16/17 devices and device first-load speed have not been tested.** Re-signing must preserve the matching `application-identifier` and, for share import, the same App Group in both components.

Assets: `HDmanager-0.7.1.ipa`, its `.sha256`, and `HDmanager-0.7.1-dSYM.zip`.

---

HDmanager 是独立维护的 iOS App 数据管理工具，访问层依赖 hotd0g。**最低部署版本为 iOS 16.0**；hotd0g 上游覆盖范围不等于 HDmanager 已实测系统范围。

- 直接列出 App 容器，先显示名称，随后补齐占用大小。
- 修复 HDmanager 分享导入入口，统一主 App 与扩展的 App Group 配置。
- 保持 `.wqbackup` 格式与 WQManager 兼容；README 新增中英文说明和示例数据界面截图。

本次本地测试、模拟器 Debug 构建和设备目标无签名 Release 构建通过。**iOS 16/17 真机分享导入和真机首屏速度尚未测试。**重签时须保留匹配的 `application-identifier`；分享导入还需要主 App 和扩展使用相同 App Group。

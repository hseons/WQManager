# HDmanager 0.7.1-1

HDmanager is a separately maintained iOS app data manager powered by [hotd0g](https://github.com/lostfnm/hotd0g). **Minimum deployment target: iOS 16.0.** The versions listed by hotd0g upstream are not a list of iOS versions tested with HDmanager.

- Add blobswap / hotd0g sandbox-token activation for app containers, `Media`, and `Library`.
- Import issued tokens from the clipboard, consume them on launch, and use the activated roots before a normal hotd0g grant.
- Add token status and clearing controls, active-path display, project links, and GPL attribution.
- Add the release badge to the English and Simplified Chinese READMEs.

This release passed local tests, a simulator Debug build, and an unsigned device-target Release build. **Token lifetime across reboots, re-signing and individual iOS builds still needs device testing.** Re-signing must preserve the matching `application-identifier`; share import also needs the same App Group in both components.

Assets: `HDmanager-0.7.1-1.ipa`, its `.sha256`, and `HDmanager-0.7.1-1-dSYM.zip`.

---

HDmanager 是独立维护的 iOS App 数据管理工具，访问层依赖 hotd0g。**最低部署版本为 iOS 16.0**；hotd0g 上游覆盖范围不等于 HDmanager 已实测系统范围。

- 增加 blobswap / hotd0g 沙盒 Token 激活，覆盖 App 容器、`Media` 和 `Library`。
- 支持从剪贴板导入 Token、启动时重新消费，并优先使用已激活根目录。
- 增加 Token 状态与清除入口、活动路径展示、项目链接和 GPL 归属说明。
- README 增加版本、系统、技术栈和许可证徽章。

本次本地测试、模拟器 Debug 构建和设备目标无签名 Release 构建通过。**Token 在重启、重签和不同 iOS 构建上的有效期仍需真机回归。**重签时须保留匹配的 `application-identifier`；分享导入还需要主 App 和扩展使用相同 App Group。

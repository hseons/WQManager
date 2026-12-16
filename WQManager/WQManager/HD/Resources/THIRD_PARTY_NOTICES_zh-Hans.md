# 第三方项目与致谢

HDmanager 自身代码以 GNU GPL v3 或更高版本发布，完整 GPL v3 文本随应用提供于 `LICENSE`，不提供任何形式的保证。

## 包含或改编的 GPL 代码

### WQFiles

- 项目：Worse Query Files
- 作者：kolbicz
- 来源：https://github.com/kolbicz/WQFiles
- 许可证：GPL-3.0-or-later
- 包含或改编：容器访问、容器枚举、Launch Services 显示名称查询、文件系统安全检查及相关支持代码，涉及 `WQAccess`、`WQLaunchServices`、`WQAppsSupport` 和 `WQCacheSafety`；崩溃记录（`WQMCrashRecorder`）改编自 `WQCrash`。
- 原项目在源文件中保留的版权与许可声明继续保留。

### worse_query

- 项目：worse_query
- 作者/发布者：Taj C（forcequit / forcequitOS）
- 来源：https://github.com/forcequitOS/worse_query
- 许可证：以上游源文件声明为准，GPL-3.0-or-later
- 使用方式：WQFiles 与原 WQManager 容器访问层采用的沙盒扩展技术。HDmanager 的容器访问改用 hotd0g。

### hotd0g

- 项目：hotd0g
- 作者：Simon Münch（lostfnm）
- 来源：https://github.com/lostfnm/hotd0g
- 许可证：GPL-3.0
- 包含或改编：`Hotd0gShim.h` 和 `Hotd0gShim.m` 改编自上游客户端，用于 `siriactionsd` XPC 连接与 PhotosFileProvider bookmark 路线。
- 源文件中保留上游版权声明；上游完整副本与许可证保存在未发布的 `research/hotd0g-probe/` 目录。

### blobswap

- 项目：blobswap
- 作者：YangJiiii、rooootdev
- 来源：https://github.com/YangJiiii/blobswap
- 许可证：GPL-3.0
- 包含或改编：激活助手签发 Token、由另一个已签名进程消费并获跨 Bundle ID 沙盒访问的流程。HDmanager 的 Token 存储、剪贴板导入和激活页面是针对该接口的独立 Objective-C 实现。
- Token 导入交互参考了 Facet：https://github.com/huami1314/Facet，未复制其实现。

## 设计与流程参考

### KAMUI

- 项目：KAMUI
- 作者：murk-sus
- 来源：https://github.com/murk-sus/kamui-escape
- 使用方式：使用 `fsgetpath` 枚举容器的实现参考。
- 状态：HDmanager 未单独包含 KAMUI 源码包。

### GestaltX

- 项目：GestaltX
- 作者：huamidev
- 来源：https://github.com/huamidev/GestaltX
- 许可证：GPL-3.0
- 使用方式：关于页面、许可证展示、双语文档和安全说明组织方式的参考。
- 状态：HDmanager 未包含 GestaltX 的源代码或资源。

## 界面与维护

### JoiHouse

- 作者：JoiHouse
- 主页：https://github.com/JoiHouse
- 贡献：WQManager 的界面重做与日常维护；HDmanager 沿用该界面。

上述项目各自保留版权与许可证。列出项目名称不代表其为本项目背书，也不代表双方存在隶属关系。

## Apple 框架

HDmanager 仅链接 Apple 平台框架。Apple SDK、二进制文件和文档不随本仓库分发。

Apple、iOS 及相关名称是 Apple Inc. 的商标。HDmanager 与 Apple 及被管理的 App 开发者均无关联。


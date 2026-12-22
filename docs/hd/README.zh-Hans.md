<h1 align="center">HDmanager</h1>

<p align="center">
  <img src="../images/icon.png" width="120" alt="HDmanager icon">
</p>

<p align="center">
  <a href="https://github.com/hseons/HDManager/releases/latest"><img src="images/readme-badges.svg" width="760" alt="version 0.7.2 · iOS 16.0+ · Objective-C / UIKit · GPLv3"></a>
</p>

<p align="center">
  <strong>基于 hotd0g 沙盒逃逸的 iOS App 数据管理、备份与缓存清理工具。最低支持 iOS 16.0，无需越狱。</strong>
</p>

<p align="center">
  <a href="README.md">English</a>
  &nbsp;·&nbsp;
  <a href="IMPLEMENTATION.md">实现说明</a> ·
  <a href="SAFETY.md">安全</a> ·
  <a href="DISCLAIMER.md">免责声明</a> ·
  <a href="BUILDING.md">构建</a>
</p>

> HDmanager 与 Apple 无关。它能读取其他 App 的容器，完全依赖
> [hotd0g](https://github.com/lostfnm/hotd0g)（Simon Münch，GPL-3.0）公开的
> `siriactionsd` XPC 缺陷与 `PhotosFileProvider` 路径穿越。
>
> 读写其他 App 的数据有破坏风险。使用前先读 [SAFETY.md](SAFETY.md)，并对重要
> 数据做独立备份。

## 这是什么

HDmanager 和 WQManager 在同一个 Xcode 工程中维护，各有独立的主程序、分享扩展和发布版本。两个 App 可以单独安装或共存，使用相同的 `.wqbackup` 备份格式。

| | HDmanager | WQManager |
|---|---|---|
| 访问技术 | hotd0g | worse_query |
| 覆盖 | App 数据容器、Media、Mobile Documents | App Group 容器 |
| 最低系统 | iOS 16.0 | iOS 26.0 |
| 签名要求 | 证书签名时 Bundle ID 匹配描述文件；保留所需 entitlements | App Group |

## 截图

与 WQManager 相同的 0.7.1 界面，使用 iPhone 模拟器和**示例数据**拍摄。图片随 GitHub 浅色/深色主题切换；截图不代表 hotd0g 在真机上已经验证。

<table>
<tr>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="../images/screenshots/zh-Hans/home-dark.png"><img src="../images/screenshots/zh-Hans/home-light.png" width="240" alt="应用"></picture><br><sub>应用</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="../images/screenshots/zh-Hans/tools-dark.png"><img src="../images/screenshots/zh-Hans/tools-light.png" width="240" alt="工具"></picture><br><sub>工具</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="../images/screenshots/zh-Hans/space-changes-dark.png"><img src="../images/screenshots/zh-Hans/space-changes-light.png" width="240" alt="空间变化"></picture><br><sub>空间变化</sub></td>
</tr>
<tr>
<td align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="../images/screenshots/zh-Hans/large-files-dark.png"><img src="../images/screenshots/zh-Hans/large-files-light.png" width="240" alt="大文件"></picture><br><sub>大文件</sub></td>
<td align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="../images/screenshots/zh-Hans/file-search-dark.png"><img src="../images/screenshots/zh-Hans/file-search-light.png" width="240" alt="搜文件"></picture><br><sub>搜文件</sub></td>
<td align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="../images/screenshots/zh-Hans/batch-backup-dark.png"><img src="../images/screenshots/zh-Hans/batch-backup-light.png" width="240" alt="批量备份"></picture><br><sub>批量备份</sub></td>
</tr>
</table>

## hotd0g 怎么工作

hotd0g 是 Simon Münch（lostfnm）公开的 iOS 沙盒逃逸，**上游技术**声明覆盖
iOS 15.0 – 27.3 (RC)；这不是 HDmanager 的系统支持范围。为了更好地适配界面、
控制兼容性维护成本，**HDmanager 的最低系统版本是 iOS 16.0**，不支持 iOS 15。
HDmanager 用两条路线拿 sandbox extension：

**PhotosFileProvider 路径穿越**：从 App Group 的 `File Provider Storage`
出发，把 `../../../../Data/Application` 这类相对路径交给 FileProvider 解析，
跳出 App Group 后通过 `resolveBookmarkData` 换到 token。`/Media` 同理。

**siriactionsd XPC**：连接 `com.apple.siri.VoiceShortcuts.xpc`，用真实的
`VCVoiceShortcutManagerXPCInterface` 调用 `getVoiceShortcuts` 和 bookmark
解析。服务端的 `INHelperServiceAccessSpecifier` 只检查
`application-identifier` 是否为 `<TEAM>.<bundle id>` 的合法形状，不要求私有
entitlement。

拿到的都是 `FPSandboxingURLWrapper`，`sandbox_extension_consume` 之后就是
普通 POSIX 读写。实现细节见 [docs/IMPLEMENTATION.md](IMPLEMENTATION.md)。

## 跨 Bundle ID 激活（blobswap）

HDmanager 现在也能充当 [blobswap](https://github.com/YangJiiii/blobswap) / [Facet](https://github.com/huami1314/Facet) 这套流程里的一次性激活助手：先拿到沙盒扩展，再为 App 数据容器、`Media` 和 `Library` 三个根目录签发读写 Token，并复制到剪贴板。目标 App 导入后会在每次启动时重新消费这些 Token。

关键分工是：

```text
激活助手   必须与自己的描述文件 App ID 精确匹配，并能连上 hotd0g
目标 App   可以使用自己的签名/描述文件允许的任意 Bundle ID
```

操作路径：

```text
HDmanager 设置 → 沙盒 Token → 生成并复制 Token
Facet 关于 → Sandbox Token (blobswap) → 从剪贴板导入
```

同一组 Token 也可以导入其他 hotd0g 工具，因此不同 Bundle ID 的工具可以共存安装。

这不等于把一份显式 App ID 描述文件变成万能描述文件。助手本身仍需精确 App ID 和对应 entitlement；blobswap 说明部分系统构建要求证书带 `com.apple.developer.siri`。目标 App 仍需有能安装它自己 Bundle ID 的合法签名。分享扩展、App Group 和私有 entitlement 不会被 Token 补齐。Token 在重启、重签和不同 iOS 构建上的有效期仍需真机回归。

## 下载

```text
HDmanager-<version>.ipa
HDmanager-<version>.ipa.sha256
HDmanager-<version>-dSYM.zip
```

例如 0.7.1-1：

```text
HDmanager-0.7.1-1.ipa
HDmanager-0.7.1-1.ipa.sha256
HDmanager-0.7.1-1-dSYM.zip
```

`-dSYM.zip` 内含 `HDManager.app.dSYM` 和分享扩展的 `HDManagerShare.appex.dSYM`，
用于崩溃符号化。

## 安装

最低支持 **iOS 16.0**。hotd0g 上游的覆盖声明不等于 HDmanager 已逐版实测；
普通直接安装或重签时，需确保 **App 的 Bundle ID 与描述文件允许的 Bundle ID 匹配**。
App ID 不是 Bundle ID：显式 App ID 的形式是 `<App ID Prefix>.<Bundle ID>`。
这个前缀通常是 Team ID，但应以描述文件为准。
如果使用下面的跨 Bundle ID Token 流程，则只有激活助手需要精确 App ID；消费 Token 的目标 App 只需匹配它自己的签名/描述文件。
使用 **SideStore / AltStore / LiveContainer** 重签时也要核对这一点。
从分享菜单导入 `.wqbackup` 时，
主 App 与分享扩展必须拥有相同的 App Group。

HDmanager 需要 hotd0g 的 XPC 连接。连接层检查 `application-identifier`，
所以安装包必须带合法格式的 entitlements：`<TEAM>.<bundle id>`。

### 方式一：开发者证书

用 Xcode 或自己的开发者证书签名时，App 的 Bundle ID 应与描述文件对应的
Bundle ID 匹配；签名中的 `application-identifier` 则是 `<App ID Prefix>.<Bundle ID>`。

```text
CFBundleIdentifier      = <描述文件允许的 Bundle ID>
application-identifier  = <描述文件的 App ID Prefix>.<同一个 Bundle ID>
```

HDmanager 的直连路线不需要 `com.apple.siri.VoiceShortcuts.xpc`；但作为 blobswap 助手使用时，部分系统构建要求描述文件带 `com.apple.developer.siri`。

### 方式二：SideStore / AltStore / LiveContainer

这些工具会重新签名。重签后仍要检查 App 的 Bundle ID 是否与描述文件匹配、
签名是否包含对应的 `application-identifier`；不匹配可能导致安装失败，
缺少该 entitlement 则可能使 hotd0g 连接返回 `CONNECTION_INTERRUPTED`。
在 LiveContainer 这类访客环境里 hotd0g 服务可能无法连接，此时访问层会在
worse_query 尚未被系统修补的 iOS 版本上回落到 worse_query（iOS 27.3 beta 2 起已修补）。
LiveContainer 内 `NSFileManager` 给出的 App Group 目录是 LiveContainer 自己组下的替身目录，
而 worse_query 的访问令牌针对真实组目录签发；访问层会先通过令牌覆盖的目录（其次容器管理器）
解析出真实组根目录，再执行 `Library/Caches` 交换。

即使 App 容器父目录仍无法直接打开，扫描会继续用 LaunchServices 数据库和按容器授权来枚举 App，而不是停在“no app containers / failed”。

装好后启动，日志应出现：

```text
grant: hotd0g opened /private/var/mobile/Containers/Data/Application
```

## 覆盖范围

```text
/private/var/mobile/Containers/Data/Application    读 + 写
/private/var/mobile/Media                          读 + 写
/private/var/mobile/Library                        读 + 写（激活 Token 与 Facet 工具）
/private/var/mobile/Library/Mobile Documents       读
/private/var/mobile/Containers/Shared/AppGroup     读
```

`Library` 的 inode 路线（`fid=`）在 27.0.1 上被拒，未打通。不涉及钥匙串、TCC
和实时健康数据。

## 能做什么

1. **备份**：把 App 的 `Documents`、`Library`（可选 `tmp`）打包成带哈希的
   `.wqbackup`。
2. **恢复**：写回同一个 App，写前自动安全备份，写后哈希校验，失败回滚。
3. **清理**：只删 `Library/Caches` 与 `tmp`，按目录勾选，确认后执行。
4. **浏览**：按 App 查看容器、大文件、目录树、空间变化。

所有数据在本机处理，没有账号、统计或云端。

## 扫不出容器怎么排查

按顺序看：

```text
1. 启动日志有没有 "connect: ok=true"
   没有 -> XPC 没连上，先看 entitlements

2. entitlements 里 application-identifier 是不是 <TEAM>.<bundle>
   普通 ldid 签名默认不带这一项，必须用 scripts/sign_hdmanager_ldid.sh 签

3. 有没有 "grant: hotd0g opened ..."
   没有 -> 连接成功但 bookmark 解析被拒，看具体错误码

4. 容器列表为空但日志正常
   -> 当前系统把路径穿越修了，记录系统版本和 build
```

常见错误：

| 日志 | 原因 |
|---|---|
| `CONNECTION_INTERRUPTED` | XPC 准入被拒，entitlements 缺失或格式不对 |
| `no reply within 8s` | 连接建立但控制调用没回复，siriactionsd 状态异常 |
| `NSPOSIXErrorDomain 1` | bookmark 解析被拒，路径不在允许范围 |
| `listed 0 entries` | 授权成功但目录为空，目标 App 没数据 |

## 构建

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project WQManager/WQManager.xcodeproj \
  -target HDManager -configuration Release -sdk iphoneos -arch arm64 \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" clean build
```

产物：`WQManager/build/Release-iphoneos/HDManager.app`

### 打包发布（维护者）

```sh
./scripts/sign_hdmanager_ldid.sh <TEAM_ID>
```

脚本给发布包写 entitlements 并生成资产，不是面向普通用户的安装方式：

```text
1. 把 HDManager.entitlements 的 TEAM_ID 替换成参数
2. ldid -S 签主 App 和扩展，扩展使用自己的 app id
3. 打包 app 为 IPA，写 .sha256
4. 打包 HDManager.app.dSYM 和 HDManagerShare.appex.dSYM 为 -dSYM.zip
```

产物：

```text
dist/HDmanager-<version>.ipa
dist/HDmanager-<version>.ipa.sha256
dist/HDmanager-<version>-dSYM.zip
```

## 最低系统

`IPHONEOS_DEPLOYMENT_TARGET = 16.0`。源码里 60+ 处 iOS 17/18/26 的 API 都加了
`@available` 保护，低版本走降级：

```text
iOS 17  registerForTraitChanges -> 不注册
        UITextItem              -> API_AVAILABLE(ios(17.0))
        sceneCaptureState       -> 按未录制处理

iOS 18  listCellConfiguration   -> clearConfiguration
        headerConfiguration     -> groupedHeaderConfiguration
        isTabBarHidden          -> 按未隐藏处理

iOS 26  glassButtonConfiguration -> filledButtonConfiguration
        UIGlassEffect            -> UIBlurEffectStyleSystemThinMaterial
        hidesSharedBackground    -> 跳过
        UIBarButtonItemBadge     -> 跳过
        searchBarPlacement*      -> 跳过
        UIScrollEdge*            -> 跳过
        tabBarMinimizeBehavior   -> 跳过
        UIBarButtonItemStyleProminent -> Plain
```

编译后零 `-Wunguarded-availability-new`。16/17 真机 UI 未完整验证。

## 已验证

```text
iOS 27.0.1 / iPhone18,1 / 24A446
  /Data/Application   read-write   listed 372 entries
  /Media              read-write   listed 15 entries
  /Mobile Documents   read         listed 178 entries
  write probe         attempted=3 written=3 readback=3 removed=3 -> PASS

iOS 17.x
  可安装；ldid 未带 application-identifier 时扫不出容器
```

27.3 RC / 27.3 正式版尚未真机回归，代码里没有按系统版本分支的逻辑。

## 安全

- 清理只碰 `Library/Caches` 和 `tmp`
- 恢复前做安全备份，失败回滚
- 目标 App 运行中时拒绝备份、恢复和清理
- 分享扩展只读

## 许可

HDmanager 以 GPL-3.0 发布，与 WQManager 和 hotd0g 一致。

- hotd0g：Copyright (C) 2026 Simon Münch (lostfnm)，GPL-3.0
- WQManager：Copyright (C) 2026 hseons，GPL-3.0

改编与归属说明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

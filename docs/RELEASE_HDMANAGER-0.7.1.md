# HD Manager 0.7.1

HD Manager 首个版本。同一套 UI、备份格式和恢复校验，访问层换成 hotd0g，
可以读写其他 App 的数据容器，最低支持 iOS 16.0。

## hotd0g 是什么

[hotd0g](https://github.com/lostfnm/hotd0g) 是 Simon Münch（lostfnm）公开的
iOS 沙盒逃逸，上游声明覆盖 iOS 15.0 – 27.3 (RC)。HD Manager 用它的两条路线：

**一、PhotosFileProvider 路径穿越**

App 自己的 App Group 里有一个 `File Provider Storage` 目录。把
`File Provider Storage/../../../../Data/Application` 这样的相对路径交给
FileProvider 解析，就能跳出 App Group，落到其他 App 的容器上，再通过
`resolveBookmarkData` 换到 sandbox extension token。`/Media` 用同样的方式
往上跳。

**二、siriactionsd XPC（`com.apple.siri.VoiceShortcuts.xpc`）**

App 连上这个 XPC 服务后，用真实的 `VCVoiceShortcutManagerXPCInterface` 调用
`getVoiceShortcuts` 和 bookmark 解析接口。服务端的
`INHelperServiceAccessSpecifier` 只检查调用方签名里的
`application-identifier` 是否是 `<TEAM>.<bundle id>` 的合法形状，
不要求私有 entitlement `com.apple.siri.VoiceShortcuts.xpc`。

两条路线拿到的都是 `FPSandboxingURLWrapper`，`sandbox_extension_consume`
之后就是普通 POSIX 读写。

在 iOS 27.0.1 / iPhone18,1 / 24A446 上实测：

```text
/Data/Application   read-write   listed 372 entries
/Media              read-write   listed 15 entries
/Mobile Documents   read         listed 178 entries
write probe         attempted=3 written=3 readback=3 removed=3 -> PASS
```

## 覆盖范围

```text
/private/var/mobile/Containers/Data/Application    读 + 写
/private/var/mobile/Media                          读 + 写
/private/var/mobile/Library/Mobile Documents       读
/private/var/mobile/Containers/Shared/AppGroup     读
```

不涉及钥匙串、TCC 和实时健康数据。`Library` 的 inode 路线（`fid=`）在
27.0.1 上被拒，未打通。

## 安装

支持 **iOS 16.0 – 27.3 RC**，无需 App Group；自签名时需确保 **Bundle ID 与描述文件 App ID 一致**，或使用 **SideStore / AltStore / LiveContainer** 安装。

安装包必须带 `application-identifier = <TEAM>.<bundle id>`。缺这一项时，
XPC 会返回 `CONNECTION_INTERRUPTED`，App 能启动但扫不出任何容器。

### 方式一：开发者证书

用 Xcode 或自己的开发者证书签名时，把 Bundle ID 改成描述文件的 App ID：

```text
CFBundleIdentifier      = <profile 的 App ID>
application-identifier  = <TEAM_ID>.<profile 的 App ID>
```

例如描述文件是 `ABCDE12345.com.example.hdmanager`，就把 App 的 Bundle ID
改成 `com.example.hdmanager`，签名后 `application-identifier` 会自动变成
`ABCDE12345.com.example.hdmanager`。

不需要 `com.apple.siri.VoiceShortcuts.xpc` 这个私有 entitlement。

### 方式二：SideStore / AltStore / LiveContainer

这三个工具会用自己的证书重签。重签后 Bundle ID 必须与描述文件的 App ID
一致，否则 `application-identifier` 为空，hotd0g 连接会被拒
（`CONNECTION_INTERRUPTED`）。

## 装好之后怎么确认

启动后看日志，应该出现：

```text
connect: ok=true
grant: hotd0g opened /private/var/mobile/Containers/Data/Application
```

没有第一行，是签名或 entitlements 的问题；有第一行、没有第二行，是 bookmark
解析被拒，记录系统版本和错误码。

常见错误：

| 日志 | 原因 |
|---|---|
| `CONNECTION_INTERRUPTED` | XPC 准入被拒，`application-identifier` 缺失或格式不对 |
| `no reply within 8s` | 连接建立但控制调用没回复 |
| `NSPOSIXErrorDomain 1` | bookmark 解析被拒，路径不在允许范围 |
| `listed 0 entries` | 授权成功但目标 App 没数据 |

## 与 WQManager 的关系

两个 App 在同一仓库构建，可以同时安装，备份互读。

| | WQManager | HD Manager |
|---|---|---|
| 访问技术 | worse_query | hotd0g |
| 覆盖 | App Group 容器 | App 数据容器、Media、Mobile Documents |
| 最低系统 | iOS 26.0 | iOS 16.0 |
| 签名要求 | App Group | bundle id 匹配 profile，或 ldid 带 entitlements |

HD Manager 只走 hotd0g，不会回落到 worse_query。拿不到 token 就是失败。

## 已验证与限制

```text
iOS 27.0.1 / iPhone18,1 / 24A446   全部路线通过
iOS 17.x                           可安装；签名缺 application-identifier 时扫不出容器
```

- 27.3 RC / 27.3 正式版尚未真机回归。代码里没有按系统版本分支的逻辑。
- iOS 16 / 17 的降级 UI 编译通过，未完整实测。
- 目标 App 运行中时拒绝备份、恢复和清理；分享扩展只读。

## 维护者：ldid 打包

```sh
./scripts/sign_hdmanager_ldid.sh <TEAM_ID>
```

脚本给发布包写 entitlements，产出 IPA、`.sha256` 和 `-dSYM.zip`，不是面向
普通用户的安装方式。

## 发布资产

```text
HDManager-0.7.1.ipa
HDManager-0.7.1.ipa.sha256
HDManager-0.7.1-dSYM.zip
```

`-dSYM.zip` 内含 `HDManager.app.dSYM` 和 `WQManagerShare.appex.dSYM`，用于
崩溃符号化。

## 许可

GPL-3.0。

- hotd0g：Copyright (C) 2026 Simon Münch (lostfnm)，GPL-3.0
- WQManager / HD Manager：Copyright (C) 2026 hseons，GPL-3.0

改编与归属说明见 [THIRD_PARTY_NOTICES.md](https://github.com/hseons/WQManager/blob/main/THIRD_PARTY_NOTICES.md)。

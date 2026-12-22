# HDManager

独立 App，访问层优先走 hotd0g。hotd0g 在连接层失败（例如以 LiveContainer 访客运行）时，`WQAccess.m` 会在 worse_query 尚未被系统修补的 iOS 版本上回落到 worse_query；iOS 27.3 beta 2 起 worse_query 已修补，不再尝试。LiveContainer 访客里 `NSFileManager` 返回的 App Group 路径是 LiveContainer 自己组下的替身目录，而 worse_query 的访问令牌针对真实组目录签发；`wq_group_root()` 以令牌覆盖的真实目录（其次容器管理器报告的目录）为准，日志会写 `Access tokens are issued for …; using it instead of …`。

## 访问层

```text
wq_grant(path)
  -> hd_photos_grant(path)   /Containers、/Media 走 PhotosFileProvider 路径穿越
  -> hd_grant(path)          其他路径走普通 bookmark
  -> wq_query(path)          hotd0g 连接失败且 worse_query 未修补时回落
```

`WQManager/WQManager/WQAccess.m` 在 `HD_MANAGER` 下先调用 hotd0g；只有连接层失败（而非单个路径被拒）才会把 hotd0g 标记为本次运行不可用并转向 worse_query。

App 列表先在 `HD_MANAGER` 下尝试直接列 `/private/var/mobile/Containers/Data/Application`；如果打不开（例如 LiveContainer 访客里父目录不可读），不会直接判定失败，而是继续走标准枚举路径（LaunchServices 数据库、按容器逐个授权），并把直接列目录的失败原因写进扫描诊断。

## 覆盖范围

```text
/private/var/mobile/Containers/Data/Application   读 + 写
/private/var/mobile/Media                         读 + 写
/private/var/mobile/Library                       读 + 写（激活 Token 与 Facet 工具）
/private/var/mobile/Library/Mobile Documents      读
```

MCM 容器查询（container_query）只用于枚举路径，不再用于拿 token。

## 签名

hotd0g 直连路线只要求签名合法，bundle id 与 profile 的 App ID 一致：

```text
CFBundleIdentifier        = <profile 的 App ID>
application-identifier    = <TEAM_ID>.<profile 的 App ID>
```

直连路线在已测构建上不需要 `com.apple.siri.VoiceShortcuts.xpc`；blobswap 助手在部分构建上要求描述文件带 `com.apple.developer.siri`。

跨 Bundle ID 路线由 `WQMSandboxTokenStore` 管理：助手生成
`com.apple.app-sandbox.read-write` Token，目标 App 导入后调用
`sandbox_extension_consume`。`wq_grant` 检测到目标路径落在已消费的根目录下时，
直接走 POSIX 访问，不再连接 `siriactionsd`。Token 只替代访问通道，不替代目标
App 自己的 Bundle ID 签名、App Group 或扩展 entitlement。

## 已验证（iOS 27.0.1 / iPhone18,1 / 24A446）

```text
/Data/Application   read-write   listed 372 entries
/Media              read-write   listed 15 entries
/Mobile Documents   read         listed 178 entries
write probe         attempted=3 written=3 readback=3 removed=3 -> PASS
```

## 构建

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
xcodebuild -project WQManager/WQManager.xcodeproj \
  -target HDManager -configuration Release -sdk iphoneos -arch arm64 \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" clean build
```

产物：`WQManager/build/Release-iphoneos/HDManager.app`

## 签名后确认

启动后日志里应出现：

```text
grant: hotd0g opened /private/var/mobile/Containers/Data/Application
```

没有这行，或者容器列表只有自己，说明 hotd0g 没连上，先检查 bundle id 是否匹配 profile。


## 最低系统

`IPHONEOS_DEPLOYMENT_TARGET = 16.0`。改这一项不够：源码用了 60+ 处 iOS 17/18/26
的 API，逐个加了 `@available` 保护，低版本走降级实现。

```text
iOS 17   UITraitUserInterfaceStyle / UITraitPreferredContentSizeCategory
         registerForTraitChanges -> 17 以下不注册
         UITextItem               -> 方法标注 API_AVAILABLE(ios(17.0))
         sceneCaptureState        -> 17 以下按未录制处理

iOS 18   listCellConfiguration   -> clearConfiguration
         headerConfiguration     -> groupedHeaderConfiguration
         isTabBarHidden          -> 18 以下按未隐藏处理

iOS 26   glassButtonConfiguration / prominentGlassButtonConfiguration
                                 -> filledButtonConfiguration
         UIGlassEffect           -> UIBlurEffectStyleSystemThinMaterial
         hidesSharedBackground   -> 26 以下跳过
         UIBarButtonItemBadge    -> 26 以下跳过
         searchBarPlacement*     -> 26 以下跳过
         UIScrollEdge*           -> 26 以下跳过
         tabBarMinimizeBehavior  -> 26 以下跳过
         UIBarButtonItemStyleProminent -> Plain
```

编译后 `clean build` 零 `-Wunguarded-availability-new` 警告。16/17 真机未验证，
27.0.1 已验证。

## 与 WQManager 的关系

HDmanager 与 WQManager 在同一工程维护，共享界面、备份格式、恢复校验和清理规则。
HDManager 和 HDManagerShare 是独立的产品目标，版本与 WQManager 分别管理。HD 的访问层优先选择
hotd0g，在连接失败且 worse_query 未被系统修补时回落到 worse_query：

```text
HDManager target   hotd0g（连接失败时回落到 worse_query），覆盖 App 数据容器、Media、Mobile Documents
```

两个 App 可以同时安装，备份互读。

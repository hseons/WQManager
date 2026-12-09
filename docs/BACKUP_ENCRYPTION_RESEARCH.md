# 备份加密：性能与可靠性调研

- 日期：2026-12-08。
- 对象：`feature/backup-encryption` 分支，提交 `5e4e08b`（S4a 加并行加密之后）。文中的行号都以这个提交为准，之后代码有改动时先重新核对。
- 用途：交给实现备份加密的对话。本文只有调研结论和建议，没有改任何代码，也没有改 [计划](BACKUP_ENCRYPTION_PLAN.md)。
- 文中不写具体 App 名称，用「示例 App」。

每条结论标了来源，采用前请按标注判断可信度：

| 标注 | 含义 |
|---|---|
| 【实测】 | 在 Mac 上运行过，数字见 §2.2，方法见附录 A |
| 【代码】 | 读代码确认，给出文件与行号 |
| 【推断】 | 有依据但没有验证，需要真机数据 |
| 【资料】 | 外部资料，来源见 §7 |

## 1. 结论

**性能**

1. 别的备份工具几乎都把小文件打包进少数大文件，不是「一个文件一个密文文件」【资料】。
2. 但在 Mac 上，打包只比现有做法快约 1.6 倍；大文件上现有做法每秒能加密 2 GB 以上【实测】。加密算法和「每个文件一个数据块」都解释不了「非常慢」。
3. 更可疑的是：数据被完整读了两遍【代码】；发热后的负载节流在加密阶段同样生效【代码】；iPhone 上每建一个文件可能比 Mac 贵得多【推断】。
4. 没有真机的分阶段计时就无法定位。计时已经在 `5e4e08b` 里加好了，需要用户提供一次慢备份的日志（§6）。

**可靠性**

5. 恢复一侧（校验 → 安全备份 → 日志 → 写入 → 比对 → 回滚）已经达到业界做法。
6. 备份一侧有一个确定的缺口：加密容器写完后没有读回核对，也没有把数据块落盘，就删除了明文副本【代码】。
7. 另有三处较小的缺口：数据库文件成套一致性、关键小文件的落盘方式、缺少故意破坏的测试（§3.3）。

**建议顺序**

| 顺序 | 做什么 | 依据 |
|---|---|---|
| 1 | 拿到真机计时日志（§6） | 决定第 3、4 步做不做 |
| 2 | 哈希与加密合成一遍；小文件按实际大小申请缓冲；写完落盘并回读校验后再删明文 | 不依赖日志，都该做（§2.6、§3.4） |
| 3 | 日志显示「建数据块」「打开」占大头时：改成打包 | §2.5 |
| 4 | 日志显示「节流等待」占大头时：由用户决定加密阶段的节流策略 | §4 |
| 5 | 补随机中断与保真度两类测试 | §3.3 第 4 条 |

第 2、3 步会改动 §6 的容器格式和 §6.7 的写入流程，属于计划变更，动手前要先和用户确认。

## 2. 性能

### 2.1 现在一次加密备份做了什么

【代码】`WQMBackupService.m`：

1. 克隆到暂存区（`wq_copy_contents_paced_excluding`，:429）。
2. 逐项比对大小与修改时间，变了的重拷，最多 3 轮（`WQMBackupSettleCopy`，:118）。
3. **第一遍完整读取**：算内容签名（`WQAppsSupportTreeContentSignaturePaced`，:463；实现在 `WQAppsSupport.h:418` 附近，逐块读入并做 SHA‑256）。
4. 写清单。
5. **第二遍完整读取**：`encryptStaging:`（:187）调用 `WQMEncryptedBackup writeFromDirectory:`（`WQMEncryptedBackup.m:526`）。先遍历，再由最多 4 个线程处理文件，每个文件：打开源文件、读扩展属性与保护等级、在 `data/<前两位>/` 下新建一个数据块文件、SHA‑256 加 AES‑GCM 分段加密写入。
6. 写文件表、摘要、文件头，改名进 `_encrypted/<BackupID>`。
7. 删除明文暂存（:243）。

未加密备份到第 4 步为止，而且第 1 步是克隆，几乎不写入。所以加密备份至少多出：一遍完整读取、一遍完整写入、N 次建文件、N 次删除暂存文件。

计划 §6.7 第 3 步写的是「按排序后的路径单遍读暂存区，同一遍里完成：算 `PartHashes`、算每个文件的 SHA‑256、采集文件表、加密写入」。现在的实现是两遍，与计划不一致。

### 2.2 Mac 上的对比【实测】

机器：Apple M1 Pro，macOS 27.0.1，内置 SSD。Swift 以 `-O` 编译，Objective‑C 以 `-O2` 编译。数据为随机内容，不可压缩。每组跑两轮，下表给出两轮的范围。

对比对象：现有 `writeFromDirectory:`（4 线程），与系统自带的加密归档（AppleArchive + AEA，单个输出文件，4 线程，不压缩，带每个文件的 SHA‑256 与扩展属性）。

| 数据 | 只读一遍，不加密不写 | 现有做法 | 系统加密归档 | 系统加密归档，不算哈希 |
|---|---|---|---|---|
| 4 万个文件，共 318 MB | 1.30 秒 | 3.45–3.63 秒 | 2.14–2.19 秒 | 1.83–1.99 秒 |
| 10 万个文件，共 107 MB | 3.44 秒 | 8.56–10.45 秒 | 5.25–6.12 秒 | 4.33–4.73 秒 |
| 8 个文件，共 1 GB | 0.08 秒 | 0.29–0.46 秒 | 0.94–0.97 秒 | 0.41–0.47 秒 |

现有做法的分项（4 万个文件那组，第一轮；后三项是 4 个线程累加的时间，不是墙上时间）：

| 遍历 | 文件处理（墙上） | 文件表等 | 打开源文件 | 建数据块 | 加密加写入 |
|---|---|---|---|---|---|
| 0.23 秒 | 3.06 秒 | 0.14 秒 | 2.36 秒 | 3.82 秒 | 5.79 秒 |

删除一份加密容器：4 万个数据块 3.16–3.48 秒，10 万个 7.81–7.84 秒。

读法：

- 大文件：现有做法每秒 2 GB 以上，不比系统归档慢。AES‑GCM 与 SHA‑256 不是瓶颈。
- 小文件：打包快约 1.6 倍。平均 8 KB 的文件，真正加密只要几微秒，「加密加写入」却累计到每个文件约 145 微秒，说明主要是每个文件的固定开销。
- 这是 Mac 的结果。iPhone 的文件系统开销、数据保护、散热都不同，比例不能直接套用。
- `5e4e08b` 的提交说明里「2 万个小文件 1.56 秒」来自 `tests/run_tests.sh`，那里的 `swiftc` 没有加 `-O`，与本表不可直接比较。

### 2.3 更可疑的原因

**A. 数据读了两遍**【代码】见 §2.1。合成一遍后，加密备份少一遍完整读取和一遍 SHA‑256。

**B. 负载节流在加密阶段照样生效**【代码】

- `encryptStaging:` 把每段的字节数交给 `[load consumeBytes:]`（`WQMBackupService.m:223`）。第 3 步的哈希也是（:465）。两遍都计入节流。
- 默认档位是「自动」（`WQMPreferences.m:23`）。自动档在受限状态下每 2 MiB 停 0.15 秒（`WQMLoadController.m:62–64`），上限约 13 MiB/秒；「低负载」档每 4 MiB 停 0.08 秒，上限约 50 MiB/秒。
- 进入受限状态的条件：发热状态为「严重」（:110），或者第一次取样时开着低电量模式（:127–130）。
- 低电量模式只在第一次取样时生效：之后每 5 秒取样一次，发热状态正常的话 30 秒后回到标准档（:152–161）。所以单是低电量模式大约只影响开头 35 秒。这是有意还是疏漏，我不确定。
- 发热到「严重」并持续时：3 GB 的数据，两遍合计光停顿就约 7.7 分钟（3072 ÷ 13.3 × 2 秒）。
- 停顿发生在持有 `progressLock` 期间（`WQMEncryptedBackup.m:567–576`），其余线程下次报告进度时会一起等，所以 4 个线程都被限住。这与提交说明里的「节流行为不变」一致，不是缺陷。
- 4 个线程同时做哈希、加密和真实写入，比克隆更容易把手机推到发热状态【推断】。

**C. iPhone 上每建一个文件可能很贵**【推断】

- S1 把备份库和暂存区目录设成了 `NSFileProtectionCompleteUnlessOpen`（`WQMBackupStorage.m:193`），新建的数据块继承这一档。
- 苹果的平台安全文档说，这一档用 Curve25519 上的椭圆曲线密钥交换来包装每个文件的密钥，为的是锁屏时还能写；再次打开文件时也要做一次同样的运算【资料】。别的档位是对称密钥包装。
- 所以几万个数据块意味着几万次非对称运算，另加以后读取时的几万次。实际每次多少时间我没有数据。
- 验证办法：在真机上分别在这一档和「首次解锁后可读」档的目录里各建 2 万个小文件，比较耗时。`WQMSecurityProbe.m` 里加一项即可。
- 打包后这个问题自动消失。

**D. 每个小文件的固定开销**【代码】

- `WQMCrypto.swift:106`：`readFully` 每次调用都申请一块 1 MiB 的清零缓冲，再把长度改小。每个文件至少一次。
- `encryptStream`（:144–171）：文件头写一次，密文与校验值先拼成一块新数据（多一次拷贝）再写一次。
- `WQMEncryptedBackup.m:464–524`：每个文件做一次 HKDF、一次 16 字节随机数、一次 `open(O_CREAT|O_EXCL)`。
- 改法：按 `st_size` 决定缓冲大小；小文件整份读入后一次写出；文件头与第一段合并成一次写入。

**E. 删除成本**【实测】删除明文暂存要逐个删除 N 个文件；以后删除这份备份又是 N 个数据块。打包后两者都只有几个文件。

### 2.4 别人怎么做【资料】

| 项目 | 做法 |
|---|---|
| restic | 数据切块后逐块加密（AES‑256‑CTR 加 Poly1305‑AES），再把多个块装进包文件，包尾是索引 |
| Kopia | 小块合并成 20–40 MB 的包；默认 AES256‑GCM，可选 ChaCha20‑Poly1305 |
| Borg | 旧格式把对象连续写进约 5 MB（新版约 500 MB）的段文件；新格式有专门的包文件层，文档写明是为了避免每个块一个对象 |
| Seedvault（Android 系统级备份） | 大文件切块，小文件合并成 zip 块；AES‑GCM 加 SHA‑256，文档说选它们是因为 64 位 ARM 有硬件加速 |
| Neo Backup（Android 应用数据备份） | 每个 App 打成 tar.gz 再整体 AES‑GCM 加密（论坛帖子，二手资料） |
| iOS 电脑加密备份 | 每个文件单独加密，各有一把被包装的密钥（第三方解析库的说明）。它与我们现在的结构最接近 |
| Cryptomator、gocryptfs、rclone crypt | 一个文件对应一个密文文件，为同步盘设计；小文件多时慢是论坛上的常见反馈 |

共同点：算法都选有硬件加速的；小文件一律打包。

### 2.5 两条打包路线

**路线一：保留现有的分段加密，只改存放方式（我倾向这条）**

- 数据块不再各占一个文件，而是顺序写进少数几个包文件（比如每个 64 MB 封口）。文件表每行由 `Block` 改为「包编号、偏移、长度」。
- 每个文件仍用自己的密钥和自己的分段序列，现有的 STREAM 构造、每段校验、「换入别的文件的数据块被拒绝」等性质不变。
- 按需读取单个文件：打开对应的包，定位到偏移，解密这一段。
- 多线程：每个线程写自己的包文件，互不加锁。
- 改动集中在 `WQMEncryptedBackup` 的写入与读取，S3 的防篡改测试大多可以保留；「数据块被调换／缺失／多出」几条要改成对应包内偏移的版本。
- 落盘与回读校验（§3.3 第 1 条）变成对几个文件操作，成本很低。

**路线二：换成系统自带的加密归档（AEA）**

在本机 iOS SDK 的头文件里核对过（`usr/include/AppleArchive/`）【代码】：

- `AEAEncryptionOutputStreamOpen` 等接口自 iOS 14 起可用，C 接口，支持指定线程数。
- 配置 `AEA_PROFILE__HKDF_SHA256_AESCTR_HMAC__SYMMETRIC__NONE`：用我们给的对称密钥。另有 `…__SCRYPT__NONE`：用密码，scrypt 派生。
- AppleArchive 的条目字段有扩展属性（`XAT`）、每个文件的 SHA‑256（`SH2`）、文件标志（`FLG`）、硬链接与克隆关系（`HLC`、`CLC`）、条目偏移（`IDX`、`IDZ`）。**没有数据保护等级字段**，要自己另存。
- 有随机读取的解密流接口，配合条目偏移应该能做到按需读取单个文件，这一点我没有试。
- 工程里已经在用 AppleArchive（`WQMMigrationArchive.m`）。

取舍：

| | 路线一 | 路线二 |
|---|---|---|
| 小文件速度（Mac） | 预计与路线二接近，未实测 | 比现状快约 1.6 倍【实测】 |
| 大文件速度（Mac） | 现状已是 2 GB/秒以上 | 带哈希时反而慢一半【实测】 |
| 自己维护的密码学 | 现有的 STREAM 构造继续保留 | 交给系统；算法是 AES‑CTR 加 HMAC，不是计划里写的 AES‑GCM |
| 导出密码 | 仍是 PBKDF2 | 可用 scrypt，抗显卡破解更好，§8.4 的估算要重算 |
| 改动量 | 中：存放方式与读取 | 大：容器格式、S3 全部测试、计划 §6 重写 |
| 未知数 | 少 | 按需读取、保护等级另存、与 `PartHashes` 的关系都要验证 |

### 2.6 不依赖日志、现在就该做的

1. 哈希与加密合成一遍（回到计划 §6.7 第 3 步）。`PartHashes` 的编码要与现有的内容签名逐字节一致（计划 §13.1「保真」一条），所以是把现有签名的计算挪进加密那一遍，而不是换一种哈希。
2. §2.3 D 的三处小文件开销。
3. §3.3 第 1 条的落盘与回读校验。它会多读一遍密文，但读的是刚写入、仍在缓存里的数据，并且换来「显示为正常的备份一定能解开」。

## 3. 可靠性

### 3.1 别人怎么做【资料】

| 手段 | 例子 |
|---|---|
| 写完回读校验 | restic 的 `check` 默认只查结构，加 `--read-data` 才读出全部数据核对；Borg 的 `check --verify-data` 读出、解密并核对每一块 |
| 定期抽查 | restic 的 `--read-data-subset` 每次只查一部分（如 1/10），轮流查完，防止存储悄悄损坏 |
| 备份时保证一致 | SQLite 文档：事务进行中拷数据库文件，副本可能新旧内容混杂而损坏；只有没有任何进程在写时拷文件才安全；可靠做法是数据库自带的备份接口或 `VACUUM INTO` |
| 真实落盘 | 苹果的 `fsync(2)` 手册建议需要严格写入顺序的程序用 `F_FULLFSYNC`；第三方资料称普通 `fsync` 只刷到硬盘缓存 |
| 演练恢复 | Android 官方有自动化的「备份 → 恢复 → 核对」测试；AWS Backup 提供定时自动恢复测试 |
| 修复 | Borg 的 `--repair` 把坏块换成全零，文档警告可能丢数据。业界的重点是尽早发现，不是事后修复 |

### 3.2 我们已经有的【代码】

- 备份：复制后逐项比对并重拷，最多 3 轮；仍在变的记入清单（`WQMBackupSettleCopy`）。
- 发布：在暂存区写完，一次改名进备份库。
- 恢复：校验备份 → 安全备份 → 日志 → 写入 → 比对目标哈希 → 失败回滚。
- 防篡改：加密备份每段带认证；未加密备份用登记表里的指纹。

### 3.3 缺口

**1. 加密后没有回读校验、没有落盘就删除明文（最要紧）**【代码】

- `WQMBackupService.m:243`：`writeFromDirectory:` 返回成功后立即删除明文暂存。
- `WQMEncryptedBackup.m:464–524`：数据块只 `close`，没有 `fsync`。文件表、摘要、文件头经 `WQMReplaceFile` 落盘了，最后对 `_encrypted` 目录做了 `fsync`。
- 后果：加密过程有缺陷，或发布后不久手机强制重启，数据块可能不完整，而文件头与登记表都在，列表里显示正常。要到恢复时才发现，那时明文早已删除。
- 改法：发布前对容器跑一遍已有的 `verifyWithProgress:`（:786）；数据块（或打包后的包文件）落盘；都通过后再改名发布、再删明文。失败时保留明文暂存并报错。
- 界面 demo 里把这一步画成了「校验写好的备份」，用户尚未确认（§5）。

**2. 数据库文件可能不成套**【代码】【资料】

- `WQMBackupFactsMatch`（`WQMBackupService.m:88`）比的是每个文件各自的类型、权限、大小、修改时间。数据库主文件与它的 `-wal`、`-shm` 没有被当作一组。三者各自稳定，但不是同一时刻的状态时，就是 SQLite 文档描述的损坏情形。
- 我们停不了别的 App；业界靠停应用或快照。
- 可行的补救：备份完成后，把暂存区里的每个 SQLite 数据库连同 `-wal`、`-shm` 克隆一份（克隆不占空间），在克隆上执行 `PRAGMA quick_check`，结果记入清单并在界面上标出。不能在暂存区原件上直接打开，否则会做检查点、改动备份内容。
- 局限：自带加密的数据库查不了，只能标为「无法检查」。
- 这超出了加密计划的范围，要不要做由用户决定（§4）。
- 相关：备份前引导用户关闭 App 的界面已出 demo（§5）。

**3. 关键小文件的落盘方式**【代码】【资料】

- 恢复日志（`WQMRestoreService.m:120`，目录在 :68）、登记表、清单、加密容器的三个元数据文件都用 `fsync`。
- 这些文件很小，改用 `fcntl(fd, F_FULLFSYNC)` 几乎没有代价。iOS SDK 里有这个常量（`sys/fcntl.h:260`）；没有找到 `sync_volume_np` 的声明。
- 优先级不高：iPhone 很少突然断电，但强制重启和内核崩溃会发生。

**4. 缺少故意破坏的测试**

- 随机中断：现有测试覆盖取消与篡改，没有在写入中途随机杀进程、模拟磁盘写满，再断言「列表里绝不出现半成品，暂存区下次启动被清掉」。Mac 上用子进程加 `kill -9` 循环即可。
- 保真度：建一棵包含硬链接、文件标志、创建时间、超长文件名、空文件、稀疏文件、扩展属性的目录树，备份、恢复、逐项比较。
- 【代码】加密备份的文件表只有这些字段：路径、类型、大小、修改时间、权限、链接目标、扩展属性、保护等级、数据块、SHA‑256（`WQMEncryptedBackup.m:177–187`）。没有硬链接关系、文件标志、创建时间。未加密备份走克隆，这三项是保留的。真实 App 是否依赖它们我不确定，保真度测试会给出答案。

**5. 长期未校验的提示（锦上添花）**

已有「上次校验时间」（`WQMBackupStore.m:378`）。可以加一条「超过 N 天未校验」的提示，对应业界的定期抽查。恢复前本来就会校验，所以优先级最低。

### 3.4 建议

第 1 条与 §2 的性能改造一起做；第 4 条的两类测试在 S4b（读取与恢复加密备份）时补上，它们能直接验证第 1 条；第 3 条顺手改；第 2、5 条等用户决定。

## 4. 需要用户决定的事

1. **节流**：加密阶段是否沿用现有的负载节流（§2.3 B）。真机日志显示「节流等待」占大头时才需要问。
2. **打包路线**：§2.5 的路线一还是路线二。会改计划 §6。
3. **回读校验**：是否加「校验写好的备份」一步（§3.3 第 1 条）。我建议加。
4. **数据库完整性检查**：是否做（§3.3 第 2 条）。超出加密计划的范围。
5. **备份前关闭 App 的引导**：出现条件已定（§5）；界面与文案等用户看完 demo 确认。
6. **低电量模式的节流只影响开头约 35 秒**：是有意的还是要改（§2.3 B）。

## 5. 界面 demo

文件：`mu/WQManager-备份关闭应用与安全说明-demo.html`（在 `mu/` 根目录，不在仓库里）。用户还没有回复是否采用。

- 第 1 台：关闭 App 的引导 → 加密选择 → 备份进行中 → 完成，可以点到底。
- 第 2 台：引导出现的三种情况（第一次备份、检测到正在运行、备份中仍在变化），带四步动画，区分全面屏与有主屏幕按钮的机型，有减弱动态效果时的静止版本。
- 第 3 台：安全说明，五页。

demo 里有三处是我加的、还没有定：进行中页面轮流显示安全说明、「校验写好的备份」一步（橙色虚线标出）、安全说明在第一次加密备份前自动出现一次。

引导出现的条件（用户 2026-12-08 确定）：只在**第一次备份**和**检测到 App 正在运行**时出现，其余时候直接到加密选择。第一次只是教学，点「已关闭，继续」即可；检测到正在运行时不能继续，关闭后回到 WQManager 自动重新检查。这与恢复前的规则不同：恢复前在无法确认时每次都要用户确认（`WQMAppClosedPrompt`），备份前不这样做。

要注意的一点：真机上「是否在运行」很可能经常查不出来。那样的话第一次之后引导不会再出现，备份时 App 仍在运行只能靠复制后的比对发现（「备份中仍在变化」那一屏）。

## 6. 需要的真机数据

`5e4e08b` 已经把分阶段计时写进日志。请用户在慢的那个 App 上做一次加密备份，然后提供：

1. 日志里以 `backup.encrypt` 开头的那一行。格式：

   ```
   backup.encrypt <包名>: N files, B bytes, width W; wall Xs = walk As + files Bs + metadata Cs; summed per file: open Ds, create Es, encrypt+write Fs, pacing Gs
   ```

2. 整个备份从开始到完成的总时间，以及同一个 App 未加密备份的时间。
3. 当时是否开着低电量模式，手机是否发烫，设置里的负载档位。

判读：

| 现象 | 指向 | 对应 |
|---|---|---|
| `pacing` 接近 `files` 的墙上时间 | 节流 | §2.3 B |
| `create` 或 `open` 远大于 `encrypt+write` | 每个文件的建立成本 | §2.3 C、§2.5 |
| `encrypt+write` 占大头，而每秒字节数远低于几百 MB | 小文件固定开销或写入速度 | §2.3 D |
| `wall` 只占整个备份的一小部分 | 慢在加密之前的复制、核对、哈希 | §2.1 |

`summed per file` 的几项是各线程累加的，除以 `width` 才能与墙上时间比较。

## 7. 来源

- restic 设计文档：https://restic.readthedocs.io/en/latest/design.html
- restic check 手册：https://manpages.ubuntu.com/manpages/jammy/man1/restic-check.1.html
- restic 论坛，read-data-subset 的用法：https://forum.restic.net/t/read-data-read-data-subset-use-cases/1542
- Kopia 架构：https://kopia.io/docs/advanced/architecture/
- Kopia 加密：https://kopia.io/docs/advanced/encryption
- Borg 数据结构：https://borgbackup.readthedocs.io/en/latest/internals/data-structures.html
- Borg 包文件：https://borgbackup.readthedocs.io/en/master/internals/packs.html
- borg check：https://borgbackup.readthedocs.io/en/stable/usage/check.html
- Seedvault 存储设计：https://git.leafos.org/LeafOS-Project/android_packages_apps_Seedvault/+/1a20f6347652c208f10ef1cf86e4e06f31e4f7a2/storage/doc/design.md
- Neo Backup 的格式（hashcat 论坛，二手）：https://hashcat.net/forum/printthread.php?tid=13005
- iOS 备份解析库 crabapple：https://docs.rs/crate/crabapple/0.4.4/source/README.md
- Apple Platform Security，数据保护等级：https://support.apple.com/guide/security/secb010e978a/web
- Apple Platform Security，备份密钥包：https://support.apple.com/guide/security/sec6483d5760
- Apple Encrypted Archive（The Apple Wiki）：https://theapplewiki.com/wiki/Apple_Encrypted_Archive
- aea 命令手册：https://keith.github.io/xcode-man-pages/aea.1.html
- Cryptomator 与 gocryptfs 的本地对比：https://dataswamp.org/~solene/2026-02-19-local-encrypted-volume-comparison.html
- rclone 论坛，大量小文件：https://forum.rclone.org/t/lots-of-small-files/188
- SQLite，How To Corrupt An SQLite Database File：https://sqlite.org/howtocorrupt.html
- SQLite Backup API：https://sqlite.org/backup.html
- SQLite VACUUM INTO：https://www.sqlite.org/draft/lang_vacuum.html
- CommonsWare，备份时保持数据库关闭：https://commonsware.com/Room/pages/chap-backup-004
- Android，自动化备份与恢复测试：https://developer.android.com/studio/preview/backup-restore-testing
- Apple fsync(2) 手册（iPhoneOS 存档）：https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/fsync.2.html
- Apple 开发者论坛，rename 后目录项的持久性：https://developer.apple.com/forums/thread/849633
- SQLite 论坛，macOS 上的 F_FULLFSYNC：https://sqlite.org/forum/info/b94afa45dda82aae8cbf49f9d511a00b332870fc926cba18954acd889bbfb7cd
- AWS，用 AWS Backup 做恢复测试：https://aws.amazon.com/vi/blogs/storage/implementing-restore-testing-for-recovery-validation-using-aws-backup/

没有查到来源、因此没有写进正文的：Kopia 的纠错码、Kopia 的 `snapshot verify`、Neo Backup 是否在备份前停掉 App、iOS 电脑备份的目录布局。

## 附录 A：对比测试的方法

数据由程序生成：`small` 为 4 万个 200 字节到 16 KB 的文件，分在 300 个目录；`tiny` 为 10 万个 200 字节到 2 KB 的文件；`large` 为 8 个 128 MB 的文件。先把全部文件读一遍预热缓存，再依次计时。

编译与运行（`SRC` 为 `WQManager/WQManager`，在任意临时目录里）：

```sh
mkdir -p sw data
xcrun swiftc -O -parse-as-library -wmo -module-name WQManager -emit-object \
  -emit-objc-header-path sw/WQManager-Swift.h "$SRC"/*.swift -o sw/WQManagerSwift.o
SWIFT_LIBS="$(dirname "$(xcrun -f swiftc)")/../lib/swift/macosx"
clang -O2 -fobjc-arc -fblocks -fmodules -I"$SRC" -Isw \
  "$SRC/WQMEncryptedBackup.m" "$SRC/WQMKeyStore.m" "$SRC/WQMBackupStorage.m" bench.m sw/WQManagerSwift.o \
  -framework LocalAuthentication -framework Security -lAppleArchive -L"$SWIFT_LIBS" -o bench
./bench "$PWD/data" small; ./bench "$PWD/data" tiny; ./bench "$PWD/data" large
```

`bench.m`：

```objc
#import <Foundation/Foundation.h>
#import <AppleArchive/AppleArchive.h>
#import <mach/mach_time.h>
#import <sys/stat.h>
#import "WQMEncryptedBackup.h"
static double now(void){static mach_timebase_info_data_t t; if(!t.denom) mach_timebase_info(&t); return (double)mach_absolute_time()*t.numer/t.denom/1e9;}
static void purge(void){ sync(); }
static unsigned long long treeBytes(NSString *p){unsigned long long n=0; NSDirectoryEnumerator *e=[NSFileManager.defaultManager enumeratorAtPath:p]; for(NSString *f in e){struct stat s; if(lstat([p stringByAppendingPathComponent:f].fileSystemRepresentation,&s)==0 && S_ISREG(s.st_mode)) n+=s.st_size;} return n;}
static void makeSmall(NSString *root, int files, int maxKB){
  NSMutableData *buf=[NSMutableData dataWithLength:maxKB*1024]; arc4random_buf(buf.mutableBytes, buf.length);
  for(int i=0;i<files;i++){ NSString *d=[root stringByAppendingFormat:@"/Library/d%03d",i%300]; if(i<300) [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:NULL];
    size_t len=200+arc4random_uniform(maxKB*1024-200); int fd=open([d stringByAppendingFormat:@"/f%06d.dat",i].fileSystemRepresentation,O_WRONLY|O_CREAT,0644); write(fd,buf.bytes,len); close(fd);} }
static void makeLarge(NSString *root, int files, int mb){
  NSMutableData *buf=[NSMutableData dataWithLength:1<<20]; NSString *d=[root stringByAppendingString:@"/Documents"]; [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:NULL];
  for(int i=0;i<files;i++){ int fd=open([d stringByAppendingFormat:@"/big%02d.bin",i].fileSystemRepresentation,O_WRONLY|O_CREAT,0644); for(int m=0;m<mb;m++){arc4random_buf(buf.mutableBytes,buf.length); write(fd,buf.bytes,buf.length);} close(fd);} }
static double readAll(NSString *root){ double t=now(); NSMutableData *b=[NSMutableData dataWithLength:1<<20]; NSDirectoryEnumerator *e=[NSFileManager.defaultManager enumeratorAtPath:root]; for(NSString *f in e){int fd=open([root stringByAppendingPathComponent:f].fileSystemRepresentation,O_RDONLY); if(fd<0) continue; struct stat s; fstat(fd,&s); if(S_ISREG(s.st_mode)) while(read(fd,b.mutableBytes,b.length)>0){} close(fd);} return now()-t; }
static double current(NSString *root, NSString *work, WQMEncryptedBackupStats *stats){
  NSString *lib=[work stringByAppendingPathComponent:@"lib"], *stg=[work stringByAppendingPathComponent:@"stg"];
  [NSFileManager.defaultManager createDirectoryAtPath:lib withIntermediateDirectories:YES attributes:nil error:NULL];
  [NSFileManager.defaultManager createDirectoryAtPath:stg withIntermediateDirectories:YES attributes:nil error:NULL];
  NSMutableData *key=[NSMutableData dataWithLength:32]; arc4random_buf(key.mutableBytes,32); NSError *err=nil; double t=now();
  NSString *out=[WQMEncryptedBackup writeFromDirectory:root parts:@[@"Documents",@"Library"] summary:@{@"x":@1} deviceKey:key keyVersion:1 library:lib staging:stg stats:stats progress:nil error:&err];
  double d=now()-t; if(!out) NSLog(@"current failed %@",err); return d; }
static double aea(NSString *root, NSString *out, int threads, const char *fields){
  double t=now(); uint8_t key[32]; arc4random_buf(key,32);
  AEAContext ctx=AEAContextCreateWithProfile(AEA_PROFILE__HKDF_SHA256_AESCTR_HMAC__SYMMETRIC__NONE);
  AEAContextSetFieldUInt(ctx,AEA_CONTEXT_FIELD_COMPRESSION_ALGORITHM,AA_COMPRESSION_ALGORITHM_NONE);
  AEAContextSetFieldBlob(ctx,AEA_CONTEXT_FIELD_SYMMETRIC_KEY,AEA_CONTEXT_FIELD_REPRESENTATION_RAW,key,32);
  AAByteStream file=AAFileStreamOpenWithPath(out.fileSystemRepresentation,O_CREAT|O_RDWR|O_TRUNC,0600);
  AAByteStream enc=AEAEncryptionOutputStreamOpen(file,ctx,0,threads);
  AAArchiveStream ar=AAEncodeArchiveOutputStreamOpen(enc,NULL,NULL,0,threads);
  AAFieldKeySet keys=AAFieldKeySetCreateWithString(fields);
  AAPathList list=AAPathListCreateWithDirectoryContents(root.fileSystemRepresentation,NULL,NULL,NULL,0,threads);
  int rc=AAArchiveStreamWritePathList(ar,list,keys,root.fileSystemRepresentation,NULL,NULL,0,threads);
  AAArchiveStreamClose(ar); AAByteStreamClose(enc); AAByteStreamClose(file); AAPathListDestroy(list); AAFieldKeySetDestroy(keys); AEAContextDestroy(ctx);
  double d=now()-t; if(rc<0||!enc) NSLog(@"aea failed rc=%d",rc); return d; }
int main(int argc,char**argv){@autoreleasepool{
  NSString *base=@(argv[1]); NSString *kind=@(argv[2]); NSFileManager *fm=NSFileManager.defaultManager;
  NSString *root=[base stringByAppendingPathComponent:[@"src-" stringByAppendingString:kind]];
  if(![fm fileExistsAtPath:root]){ if([kind isEqual:@"small"]) makeSmall(root,40000,16); else if([kind isEqual:@"tiny"]) makeSmall(root,100000,2); else makeLarge(root,8,128); }
  unsigned long long bytes=treeBytes(root); NSUInteger count=[[fm subpathsAtPath:root] count];
  printf("== %s: %lu entries, %.0f MB\n",kind.UTF8String,(unsigned long)count,bytes/1048576.0);
  readAll(root);
  printf("read every file once (no crypto, no write): %.2fs\n",readAll(root));
  for(int run=0;run<2;run++){
    NSString *work=[base stringByAppendingPathComponent:@"work"]; [fm removeItemAtPath:work error:NULL]; [fm createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:NULL];
    WQMEncryptedBackupStats *s=[WQMEncryptedBackupStats new]; double c=current(root,work,s);
    printf("current (1 block file per file, %lu workers): %.2fs  [walk %.2f, files wall %.2f, metadata %.2f | summed: open %.2f create %.2f encrypt+write %.2f]\n",(unsigned long)s.width,c,s.walkSeconds,s.encryptWallSeconds,s.metadataSeconds,s.openSeconds,s.createSeconds,s.encryptSeconds);
    double t=now(); [fm removeItemAtPath:work error:NULL]; printf("   deleting that container: %.2fs\n",now()-t);
    [fm createDirectoryAtPath:work withIntermediateDirectories:YES attributes:nil error:NULL];
    printf("AEA single stream, 4 threads, with SHA-256+xattrs: %.2fs\n",aea(root,[work stringByAppendingPathComponent:@"a.aea"],4,"TYP,PAT,LNK,DEV,MOD,FLG,MTM,XAT,SH2,DAT"));
    printf("AEA single stream, 4 threads, no per-file hash: %.2fs\n",aea(root,[work stringByAppendingPathComponent:@"b.aea"],4,"TYP,PAT,LNK,DEV,MOD,FLG,MTM,XAT,DAT"));
    printf("AEA single stream, 1 thread, with SHA-256+xattrs: %.2fs\n",aea(root,[work stringByAppendingPathComponent:@"c.aea"],1,"TYP,PAT,LNK,DEV,MOD,FLG,MTM,XAT,SH2,DAT"));
    [fm removeItemAtPath:work error:NULL];
  }
} return 0;}
```

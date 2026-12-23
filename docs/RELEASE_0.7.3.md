# WQManager 0.7.3

发布日期：2026-12-23 · WQManager 构建 13 · HDManager 构建 15

## 修复

- 备份和恢复校验无法创建目录枚举器时返回错误，不再把枚举失败当成空目录。
- 恢复写入失败后，自动回滚前再次核对目标容器和 App 运行状态。若目标正在运行，或状态未知且用户未确认关闭，保留恢复日志和安全备份，待关闭 App 后再修复。
- 读取目录和校验文件遇到权限错误时重试授权。
- 完整查找后未找到名称库的结果缓存一天，手动刷新可立即重试；共享容器列表在后台解析名称，滚动时不再同步查库。

## 发布资产

- `WQManager-0.7.3.ipa`：0.7.3（构建 13），ldid 签名，App Group `group.mumu.wqmanager`
- `WQManager-0.7.3.ipa.sha256`：`4680d544a44b66a7a9eb721210d0915427673c71d76ab2c574d162ed4979331b`
- `WQManager-0.7.3-dSYM.zip`：调试符号
- `HDmanager-0.7.3.ipa`：0.7.3（构建 15），ldid 签名（Team `7CWD652HZ9`），App Group `group.mumu.wqmanager.hotd0g`
- `HDmanager-0.7.3.ipa.sha256`：`128e28e571e720069c0923f981f14e29a7a55b89c49b66806fb8858f394a867f`
- `HDmanager-0.7.3-dSYM.zip`：调试符号

构建验证：`tests/check_project.py`、`tests/run_tests.sh`、两套 Release 构建、签名与 `scripts/check_release.sh` 检查通过。

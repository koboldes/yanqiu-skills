# 运行与恢复

| 本机状态 | 位置 |
| --- | --- |
| 目标目录设置 | `%LOCALAPPDATA%\disk-guard\local.json` |
| 本机日志 | `%LOCALAPPDATA%\disk-guard\journal.jsonl` |
| 日志镜像 | `{DATA_ROOT}\journal.<计算机名>.jsonl` |
| 清理目标快照 | `%LOCALAPPDATA%\disk-guard\targets.runtime.json` |
| 批量迁移和哨兵日志 | `{DATA_ROOT}\move-ai.log` |

## 迁移中断

1. 退出涉及的应用及其后台进程。核对日志中的源路径、目标路径和最近状态。
2. 如果源路径已切换成 junction，用 `verify.ps1 -Deep` 检查日志里的链接及文件。打开应用验证会话或资源，再决定旧副本是否需要清理。
3. 如果出现 `.migrating-*` 或 `needs-manual-restore`，用 `emergency-undo.cmd` 或 `emergency-undo.ps1 -Id <id>` 进入交互恢复。保留包含数据的残留目录，直到核对已恢复的文件。
4. 用 `install-watchdog.ps1 -Uninstall` 移除清理哨兵（登录启动项 + 4 小时计划任务）。单独运行 `verify.ps1 -Confirm <id>` 会释放该项旧副本占用的空间。

迁移脚本复制时排除嵌套 junction，分别比对文件数和字节数，并在切换后验证链接可读。`selftest.ps1` 会创建和移除夹具，并测试启动入口，请在独立测试环境运行。

---
name: disk-guard
description: 扫描 Windows C 盘占用，预览和清理可再生缓存，或通过软件设置、环境变量及 NTFS junction 迁移选定数据。用于 C 盘告急、缓存增长、AI 工具数据迁移和迁移后排查。
license: MIT
metadata:
  author: Yanqiu
  version: "0.3.0"
---

# disk-guard · Windows C 盘治理

## 先查占用

在技能目录通过 `powershell.exe` 运行。系统、运行入口和磁盘要求见 [适用环境](README.md#适用环境)。`scan` 写入清理目标快照，`audit` 列出高占用路径和未分类项。

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\clean.ps1 scan
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\audit.ps1
```

根据结果说明目标、预计收益和恢复方式。实际删除、修改环境变量、迁移数据和注册清理哨兵前，取得相应授权。

## 选择动作

1. **用应用自带设置**。剪映草稿、微信和 WPS 等优先用应用提供的换盘入口。
2. **环境变量**。`relocate.ps1 -All` 查看计划，获准后加 `-Apply`。对配置了迁移规则的 Codex、Claude Code，脚本先迁移已有数据再设置用户变量。重启软件后检查会话与配置。
3. **清缓存**。先运行 `clean.ps1 clean -Only <id>` 预览单项，核对目标路径再加 `-Force`。执行清理会实际删除文件。
4. **目录搬迁**。用 `setup.ps1 -Show` 查看目标盘，必要时指定 `-DataRoot`。退出有关软件，运行 `move.ps1 -Id <id>` 预览并在获准后加 `-Apply`。数据类保留 `.old-*`，缓存类校验通过后可以删除源副本。
5. **仅报告**。未分类目录、软件本体、聊天数据和系统服务目录先报告。保留 `TMP` 与 `TEMP` 设置。

目标目录按 `DISK_GUARD_ROOT`、本机设置和 NTFS 数据盘自动发现顺序解析。单 C 盘可以审计和清理选定缓存。

## 验证和回退

- 迁移后运行 `verify.ps1 -Deep`，再重启软件，确认能打开原有配置和会话。
- 需要回退时先退出软件。用 `undo.ps1 -Id <id>` 预览，确认执行时加 `-Apply`。也可用 `scripts\emergency-undo.cmd`。
- `verify.ps1 -Confirm <id>` 会删除该项的旧副本。批量入口 `scripts\start-move-ai.cmd` 会注册清理哨兵（登录启动项 + 每 4 小时重复的用户计划任务，错过会补跑）。它在旧副本满 3 天、链接正常且旧副本无新增写入时自动清理并自行注销。用 `install-watchdog.ps1 -Uninstall` 移除哨兵。
- 遇到非空目的地、`.migrating-*` 残留或 `needs-manual-restore` 时，先读日志并按 [运行与恢复](references/operation.md) 处理。

工具配置位于 `config/tools.json`。上游和许可见 [README](README.md)。

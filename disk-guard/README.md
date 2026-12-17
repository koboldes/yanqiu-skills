# disk-guard

Windows C 盘空间治理技能。定位占用、预览缓存清理，并迁移选定的应用数据或缓存。

## 适用环境

- **系统**。面向 Windows 10 / 11 桌面版，已在 Windows 11 上验证扫描、目录迁移和回退。Windows 10 及其他 Windows 版本尚未做整套实测。
- **运行入口**。公开命令使用 Windows 10 / 11 自带的 `powershell.exe`（Windows PowerShell 5.1）。在 PowerShell 7 终端直接调用 `powershell.exe` 也能运行。使用 `pwsh.exe` 直接执行整套脚本尚未验证。
- **磁盘和权限**。只有 C 盘也能扫描和清理适用的缓存。目录搬迁需要另一个有足够空间的 NTFS 数据卷，部分系统清理项需管理员权限。

## 安装

把此目录链接发给支持 Agent Skills 的工具，或将整个 `disk-guard/` 目录复制到工具的技能目录。保留 `config/`、`scripts/`、`references/` 和 `vendor/`。

## 快速开始

通过 Git 克隆仓库后，在 `disk-guard/` 目录运行下面的命令。`-ExecutionPolicy RemoteSigned` 用于这次启动的 PowerShell 进程。

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\clean.ps1 scan
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\audit.ps1
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\scripts\setup.ps1 -Show
```

先用 [技能说明](SKILL.md) 确定操作范围。`clean -Force` 会实际删除缓存。批量 AI 数据搬迁会安装旧副本清理哨兵（登录启动项 + 每 4 小时用户计划任务），旧副本满 3 天后自动清理。迁移后请先验证应用和历史数据。[运行与恢复](references/operation.md)

## 许可与来源

- 晏秋的代码和文档采用 [MIT 许可](LICENSE)。
- 内附 [Huichao007/cguard](https://github.com/Huichao007/cguard)，版权声明见 [LICENSE-cguard](vendor/LICENSE-cguard)。
- 工具目录及策略参考 [HongJuZi/hjz-c-drive-cleaner](https://github.com/HongJuZi/hjz-c-drive-cleaner)，版权声明见 [LICENSE-hjz-c-drive-cleaner](vendor/LICENSE-hjz-c-drive-cleaner)。

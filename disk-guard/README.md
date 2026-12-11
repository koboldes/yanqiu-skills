# disk-guard

Windows C 盘空间治理技能。定位占用、预览缓存清理，并迁移选定的应用数据或缓存。

## 适用环境

Windows 和 Windows PowerShell 5.1。目录迁移需要另一块有足够空间的 NTFS 数据卷。

## 安装

把此目录链接发给支持 Agent Skills 的工具，或将整个 `disk-guard/` 目录复制到工具的技能目录。保留 `config/`、`scripts/`、`references/` 和 `vendor/`。

## 快速开始

在 `disk-guard/` 目录运行：

```powershell
powershell.exe -NoProfile -File .\scripts\clean.ps1 scan
powershell.exe -NoProfile -File .\scripts\audit.ps1
powershell.exe -NoProfile -File .\scripts\setup.ps1 -Show
```

先用 [技能说明](SKILL.md) 确定操作范围。`clean -Force` 会实际删除缓存。批量 AI 数据搬迁会安装登录时运行的旧副本清理哨兵。迁移后请先验证应用和历史数据。[运行与恢复](references/operation.md)

## 许可与来源

- 晏秋的代码和文档采用 [MIT 许可](LICENSE)。
- 内附 [Huichao007/cguard](https://github.com/Huichao007/cguard)，版权声明见 [LICENSE-cguard](vendor/LICENSE-cguard)。
- 工具目录及策略参考 [HongJuZi/hjz-c-drive-cleaner](https://github.com/HongJuZi/hjz-c-drive-cleaner)，版权声明见 [LICENSE-hjz-c-drive-cleaner](vendor/LICENSE-hjz-c-drive-cleaner)。

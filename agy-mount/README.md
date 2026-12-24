# agy-mount

Antigravity 全局与项目级技能挂载管家。用原生 `skills.json` 把技能库里的实体目录挂给 Antigravity，零副本、不建 Junction。

## 适用环境

- **客户端**。Antigravity。本技能写入它读取的 `skills.json`，不调用其他客户端。
- **运行入口**。Python 3 标准库，无第三方依赖。已在 Windows 11 上验证；macOS 和 Linux 未实测。
- **目录结构**。技能库是普通目录树，每个技能目录含 `SKILL.md`。脚本默认把本技能所在目录的父目录当作技能库根（例如 `~/.agents/skills/agy-mount` → `~/.agents/skills`）；多分类布局或目录层级不同时，用 `--lib "<技能库根>"` 显式指定。

## 安装

把完整的 `agy-mount/` 目录复制到客户端可调用的技能目录，保留 [SKILL.md](SKILL.md) 和 [scripts/mount.py](scripts/mount.py)。无需安装其他技能。

## 快速开始

在 `agy-mount/` 目录运行。`add` 和 `remove` 只改下列 `skills.json`，不会复制或删除技能文件。

```bash
# 查看全局和当前项目已挂载的技能，以及技能库内全部可选技能
python scripts/mount.py list --all

# 挂载到全局（写入 ~/.gemini/config/skills.json，所有项目可用）
python scripts/mount.py add <技能名> --scope global

# 挂载到指定项目（写入 <项目根>/.agents/skills.json，仅该项目可用）
python scripts/mount.py add <技能名> --scope project --project "<项目目录>"

# 卸载（只从 skills.json 移出条目，不删除技能库源文件）
python scripts/mount.py remove <技能名> --scope global

# 体检两份配置
python scripts/mount.py doctor
```

技能库根不在默认探测位置时，在子命令前指定：

```bash
python scripts/mount.py --lib "<技能库根>" add <技能名> --scope global
```

## 许可与来源

晏秋原创技能，采用 [MIT 许可](LICENSE)。脚本仅使用 Python 标准库。

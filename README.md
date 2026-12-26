**简体中文** · [English](README.en.md)

# 晏秋的 AI 技能库 · Yanqiu Skills

晏秋公开维护的 Agent Skills。每个技能有独立目录，含 `SKILL.md` 和所需资源。使用前可在技能说明里查看适用环境和操作范围。

## 技能目录

<!-- skills-index:start -->

| 技能 | 一句话 | 适用环境 |
| --- | --- | --- |
| [ad-burst-15s](ad-burst-15s/) | 创作 15 秒高爆发商品广告，编排镜头、口播和卖点大字，逐镜审片。支持二维贴片、GLSL 贴标与 Blender 局部修复。 | Agent Skills · Python 3.10+ · Optional: FFmpeg, imprint-glsl or Blender |
| [agy-mount](agy-mount/) | 把技能库实体目录挂载到 Antigravity 的全局或项目级 skills.json，零副本、不建 Junction。 | Antigravity · Python 3 |
| [disk-guard](disk-guard/) | 审计 Windows C 盘，预览缓存清理，迁移选定的数据或缓存。 | Windows 10/11 · Windows PowerShell 5.1 |

<!-- skills-index:end -->

## 安装方式

在支持 [Agent Skills](https://agentskills.io/) 的工具里，把技能目录链接发给 Agent。例如：

> 帮我安装这个技能：https://github.com/koboldes/yanqiu-skills/tree/main/disk-guard

也可以克隆仓库，把所需的**完整技能目录**放进工具读取的位置。Codex 常用 `~/.agents/skills/`，Claude Code 常用 `~/.claude/skills/`。复制时保留 `scripts/`、`references/` 和其他随附资源。

## 反馈与许可

有问题可以在 [Issues](https://github.com/koboldes/yanqiu-skills/issues) 提交技能名、系统版本和复现步骤。仓库采用 [MIT 许可](LICENSE)，第三方材料的许可与署名见各技能目录。

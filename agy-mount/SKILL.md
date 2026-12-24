---
name: agy-mount
description: >
  Antigravity 全局与项目级技能挂载管家（零副本、不踩 Windows 目录联接坑）。当用户说"挂一个技能""挂载到全局""挂到当前项目""给Antigravity加技能""斜杠命令看不到某个技能""卸载/取消挂载技能""看看全局挂了哪些技能""/agy-mount"时必须使用。自动从技能库按名字查找真身目录，用确定性脚本写入全局 `~/.gemini/config/skills.json` 或项目 `<项目根>/.agents/skills.json`，绝不复制副本、绝不破坏既有配置。
---

# agy-mount · Antigravity 技能挂载管家

> **核心原理**：Antigravity 扫描 `skills/` 时会跳过 Windows 目录联接（Junction），且不读取 `~/.agents/skills/`。本技能通过官方原生 **`skills.json`** 直接登记技能库内的实体父目录 + `include_only`，做到**零副本、永远同步、支持 `/` 斜杠命令直达**。

---

## 一、脚本命令一览（零依赖，自动定位技能库根）

所有操作一律调用本技能自带的 [scripts/mount.py](./scripts/mount.py)，**严禁手改 JSON 或创建 Windows Junction**：

```bash
# 1. 查看全局与当前项目已挂载技能（加 --all 列出技能库全部可选技能）
python scripts/mount.py list --all

# 2. 挂载一个或多个技能到全局（所有项目都能用 /技能名）
python scripts/mount.py add <技能名...> --scope global

# 3. 挂载一个或多个技能到指定项目（仅该项目可用 /技能名）
python scripts/mount.py add <技能名...> --scope project --project "<项目目录>"

# 4. 卸载技能（只移出 skills.json，绝不删除技能库真身）
python scripts/mount.py remove <技能名...> --scope global|project [--project "<项目目录>"]

# 5. 体检全局与项目挂载配置（校验 JSON 语法、SKILL.md 存在性与失效联接提醒）
python scripts/mount.py doctor [--project "<项目目录>"]
```

---

## 二、标准执行流程（用户说一句话即可办妥）

1. **先确认两件事（已说清则跳过不追问）**：
   - **挂哪个技能**：用户直接点名（支持目录名、技能名或关键词模糊匹配）；若用户没想好，先跑 `list --all` 列出分类供挑选。
   - **挂到哪里**：**全局**（`~/.gemini/config/skills.json`，任何工作区都生效）还是 **当前项目**（`<项目根>/.agents/skills.json`，只对本项目生效）。
2. **执行挂载/卸载**：调用 `python scripts/mount.py add|remove ...`，脚本会自动合并同父目录条目、去重并生成规范 UTF-8 JSON。
3. **跑体检验收**：每次改完立刻跑一次 `python scripts/mount.py doctor`，确认输出 `ALL PASS`。
4. **交付提示**：明确回报已写入的配置文件路径、新增/卸载的技能名，并提醒用户：**新开一个对话即可在 `/` 斜杠菜单中搜到（如未刷新重启一次客户端即可）**。

---

## 三、红线

- **零副本**：严禁把技能文件夹实体复制到 `~/.gemini/config/skills/` 或项目 `.agents/skills/`（会导致与技能库真身分叉）。
- **零联接**：严禁在 Antigravity 目录里建 Windows Junction（会被扫描器静默跳过）。
- **零误删**：卸载操作只移除 `skills.json` 中的条目，绝不删除技能库里的源文件；不触碰 `~/.gemini/config/config.json`。

**English** · [简体中文](README.md)

# Yanqiu Skills · 晏秋的 AI 技能库

Agent Skills maintained by Yanqiu (晏秋). Each skill has a directory with a `SKILL.md` entry point and the resources it needs. Check the skill documentation for system requirements before running commands.

## Skills

<!-- skills-index:start -->

| Skill | Summary | Environment |
| --- | --- | --- |
| [ad-burst-15s](ad-burst-15s/) | Script 15-second product ads with timed shots, voiceover and on-screen selling points. Review footage and fix details with 2D patches, GLSL or Blender. | Agent Skills · Python 3.10+ · Optional: FFmpeg, imprint-glsl or Blender |
| [agy-mount](agy-mount/) | Mount skill library folders in Antigravity's global or project skills.json with zero copies and no junctions. | Antigravity · Python 3 |
| [disk-guard](disk-guard/) | Audit the Windows C: drive, preview cache cleanup, and relocate selected data or caches. | Windows 10/11 · Windows PowerShell 5.1 |

<!-- skills-index:end -->

## Installation

In a tool that supports [Agent Skills](https://agentskills.io/), share the skill directory URL with your agent. For example:

> Install this skill: https://github.com/koboldes/yanqiu-skills/tree/main/disk-guard

You can also clone this repository and copy the **entire skill directory** into your agent's skills folder. Common locations include `~/.agents/skills/` for Codex and `~/.claude/skills/` for Claude Code. Include all bundled resources.

## Feedback and license

Report problems in [Issues](https://github.com/koboldes/yanqiu-skills/issues). Include the skill name, operating system, and steps to reproduce the problem. The repository uses the [MIT License](LICENSE). See individual skill directories for third-party notices.

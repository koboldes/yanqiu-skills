#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
agy-mount: Antigravity 全局 / 项目级技能挂载管理工具（零副本、零 Junction、纯标准库）。

原理：
  Antigravity 通过 skills.json（全局 ~/.gemini/config/skills.json，项目 <项目根>/.agents/skills.json）
  声明外部实体技能目录，跳过 Windows 目录联接（Junction）失效问题，且不产生任何副本。

用法：
  python mount.py list [--project <项目目录>] [--all]
  python mount.py add <技能名...> --scope global|project [--project <项目目录>]
  python mount.py remove <技能名...> --scope global|project [--project <项目目录>]
  python mount.py doctor [--project <项目目录>]
"""
import argparse
import json
import os
import re
import sys

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
if hasattr(sys.stderr, "reconfigure"):
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")


def find_skills_root(explicit_root=None):
    if explicit_root:
        return os.path.realpath(explicit_root)
    cur = os.path.dirname(os.path.realpath(__file__))
    for _ in range(8):
        if os.path.isfile(os.path.join(cur, "links.json")) and os.path.exists(os.path.join(cur, ".git")):
            return cur
        parent = os.path.dirname(cur)
        if parent == cur:
            break
        cur = parent
    # 通用回退：本技能的父目录即技能库根（如 ~/.agents/skills/agy-mount → ~/.agents/skills）
    skill_dir = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
    if os.path.isfile(os.path.join(skill_dir, "SKILL.md")):
        return os.path.dirname(skill_dir)
    raise RuntimeError("未能自动定位技能库根目录，请用 --lib 指定。")


def norm_posix(p):
    return os.path.realpath(p).replace("\\", "/")


def parse_skill_meta(skill_md):
    try:
        text = open(skill_md, "r", encoding="utf-8", errors="replace").read(4096)
    except OSError:
        return None, ""
    m = re.match(r"^---\s*\r?\n(.*?)\r?\n---", text, re.S)
    if not m:
        return None, ""
    fm = m.group(1)
    nm = re.search(r"^name:\s*['\"]?([^\r\n'\"]+?)['\"]?\s*$", fm, re.M)
    name = nm.group(1).strip() if nm else None
    desc = ""
    dm = re.search(r"^description:\s*(.+)$", fm, re.M)
    if dm:
        val = dm.group(1).strip()
        if val in (">", ">-", "|", "|-"):
            lines = []
            for line in fm[dm.end():].splitlines():
                if line.startswith((" ", "\t")):
                    lines.append(line.strip())
                elif line.strip():
                    break
            desc = " ".join(lines)
        else:
            desc = val.strip("'\"")
    return name, desc


def scan_library(skills_root):
    """扫描技能库内全部含 SKILL.md 的技能目录。"""
    found = []
    skip_dirs = {".git", "node_modules", "__pycache__", ".venv", "_shared", "_patches"}
    for root, dirs, files in os.walk(skills_root):
        dirs[:] = sorted(d for d in dirs if d not in skip_dirs and not d.startswith("."))
        if "SKILL.md" in files and os.path.realpath(root) != os.path.realpath(skills_root):
            folder_name = os.path.basename(root)
            parent_dir = os.path.dirname(root)
            rel_parent = os.path.relpath(parent_dir, skills_root).replace("\\", "/")
            fm_name, desc = parse_skill_meta(os.path.join(root, "SKILL.md"))
            found.append({
                "folder": folder_name,
                "name": fm_name or folder_name,
                "parent": norm_posix(parent_dir),
                "category": rel_parent,
                "rel_path": os.path.relpath(root, skills_root).replace("\\", "/"),
                "desc": desc[:100],
            })
            # 不继续递归已识别技能目录内部的子目录（如 references/assets/evals）
            dirs[:] = []
    return found


def config_path(scope, project_dir=None):
    if scope == "global":
        return os.path.join(os.path.expanduser("~"), ".gemini", "config", "skills.json")
    proj = os.path.realpath(project_dir or os.getcwd())
    return os.path.join(proj, ".agents", "skills.json")


def load_config(path):
    if not os.path.isfile(path):
        return {"entries": []}
    data = json.load(open(path, "r", encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"配置文件格式无效（顶层非对象）：{path}")
    if "entries" not in data or not isinstance(data["entries"], list):
        data["entries"] = []
    return data


def save_config(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.write("\n")


def same_dir(a, b):
    return os.path.normcase(a.replace("\\", "/").rstrip("/")) == os.path.normcase(b.replace("\\", "/").rstrip("/"))


def resolve_targets(queries, catalog):
    resolved = []
    errors = []
    for q in queries:
        ql = q.strip().lower()
        exact = [s for s in catalog if s["folder"].lower() == ql or s["name"].lower() == ql or s["rel_path"].lower() == ql]
        if len(exact) == 1:
            resolved.append(exact[0])
            continue
        if len(exact) > 1:
            errors.append(f"'{q}' 命中多个同名技能：{[s['rel_path'] for s in exact]}，请传相对路径消歧。")
            continue
        fuzzy = [s for s in catalog if ql in s["folder"].lower() or ql in s["name"].lower() or ql in s["rel_path"].lower()]
        if len(fuzzy) == 1:
            resolved.append(fuzzy[0])
        elif len(fuzzy) > 1:
            errors.append(f"'{q}' 模糊命中多个候选：{[s['rel_path'] for s in fuzzy]}，请写更精确的名称。")
        else:
            errors.append(f"技能库中未找到 '{q}'。")
    return resolved, errors


def cmd_list(args, catalog):
    for label, sc in [("全局", "global"), ("当前项目", "project")]:
        cfg_file = config_path(sc, args.project)
        print(f"=== {label}挂载 ({cfg_file}) ===")
        if not os.path.isfile(cfg_file):
            print("  (尚未配置 skills.json)")
            continue
        cfg = load_config(cfg_file)
        if not cfg["entries"]:
            print("  (空)")
            continue
        for ent in cfg["entries"]:
            p = ent.get("path", "")
            inc = ent.get("include_only")
            if inc:
                print(f"  - {p}  ->  {', '.join(inc)}")
            else:
                print(f"  - {p}  ->  (整目录全挂载)")
    if args.all:
        print(f"\n=== 技能库全部可挂载技能（共 {len(catalog)} 个） ===")
        by_cat = {}
        for s in catalog:
            by_cat.setdefault(s["category"], []).append(s)
        for cat in sorted(by_cat):
            names = [f"{s['folder']}" + (f"({s['name']})" if s["name"] != s["folder"] else "") for s in by_cat[cat]]
            print(f"  [{cat}] {', '.join(names)}")


def cmd_add(args, catalog):
    targets, errors = resolve_targets(args.skills, catalog)
    if errors:
        for e in errors:
            print("ERROR:", e, file=sys.stderr)
        sys.exit(1)

    cfg_file = config_path(args.scope, args.project)
    cfg = load_config(cfg_file)
    added = []
    skipped = []

    for s in targets:
        parent = s["parent"]
        folder = s["folder"]
        matched_entry = None
        for ent in cfg["entries"]:
            if same_dir(ent.get("path", ""), parent):
                matched_entry = ent
                break
        if matched_entry is None:
            cfg["entries"].append({
                "path": parent,
                "include_only": [folder],
            })
            added.append(s["rel_path"])
        else:
            if "include_only" not in matched_entry:
                # 整目录已全挂载，检查是否在 exclude 里
                exc = matched_entry.get("exclude", [])
                if folder in exc:
                    exc.remove(folder)
                    if not exc:
                        matched_entry.pop("exclude", None)
                    added.append(s["rel_path"])
                else:
                    skipped.append(f"{s['rel_path']}（父目录已全挂载）")
            else:
                if folder not in matched_entry["include_only"]:
                    matched_entry["include_only"].append(folder)
                    added.append(s["rel_path"])
                else:
                    skipped.append(f"{s['rel_path']}（已在挂载清单中）")

    save_config(cfg_file, cfg)
    print(f"目标文件：{cfg_file}")
    if added:
        print("已挂载：", ", ".join(added))
    if skipped:
        print("已存在跳过：", ", ".join(skipped))
    print("提示：新开对话（或重启 Antigravity 刷新菜单）后，输入 / 即可搜到新挂载的技能。")


def cmd_remove(args, catalog):
    cfg_file = config_path(args.scope, args.project)
    if not os.path.isfile(cfg_file):
        print(f"未找到配置文件，无需卸载：{cfg_file}")
        return
    cfg = load_config(cfg_file)
    targets, _ = resolve_targets(args.skills, catalog)
    wanted_names = {q.strip().lower() for q in args.skills}
    for s in targets:
        wanted_names.add(s["folder"].lower())

    removed = []
    new_entries = []
    for ent in cfg["entries"]:
        if "include_only" in ent and isinstance(ent["include_only"], list):
            kept = []
            for item in ent["include_only"]:
                if item.lower() in wanted_names:
                    removed.append(f"{ent.get('path')}/{item}")
                else:
                    kept.append(item)
            if kept:
                ent["include_only"] = kept
                new_entries.append(ent)
        else:
            new_entries.append(ent)

    cfg["entries"] = new_entries
    save_config(cfg_file, cfg)
    print(f"目标文件：{cfg_file}")
    if removed:
        print("已卸载（仅移出配置，技能库真身未动）：", ", ".join(removed))
    else:
        print("未匹配到可卸载的条目（如为整目录全挂载，请检查对应 entry）。")


def cmd_doctor(args, catalog):
    issues = 0
    for label, sc in [("全局", "global"), ("当前项目", "project")]:
        cfg_file = config_path(sc, args.project)
        print(f"=== 体检 {label} ({cfg_file}) ===")
        if not os.path.isfile(cfg_file):
            print("  OK 未建文件")
            continue
        try:
            cfg = load_config(cfg_file)
        except Exception as e:
            print(f"  FAIL JSON 解析失败：{e}")
            issues += 1
            continue
        for ent in cfg["entries"]:
            p = ent.get("path", "")
            if not os.path.isdir(p):
                print(f"  FAIL 父目录不存在：{p}")
                issues += 1
                continue
            inc = ent.get("include_only")
            if inc:
                for item in inc:
                    sp = os.path.join(p, item, "SKILL.md")
                    if os.path.isfile(sp):
                        print(f"  OK   {item} -> {p}/{item}")
                    else:
                        print(f"  FAIL 缺少 SKILL.md：{p}/{item}")
                        issues += 1
            else:
                print(f"  OK   整目录扫描 -> {p}")

    # 检查全局 skills/ 下被忽略的 Windows Junction
    legacy_dir = os.path.join(os.path.expanduser("~"), ".gemini", "config", "skills")
    if os.path.isdir(legacy_dir):
        juncs = []
        for name in os.listdir(legacy_dir):
            full = os.path.join(legacy_dir, name)
            try:
                st = os.lstat(full)
                if getattr(st, "st_reparse_tag", 0) or os.path.islink(full):
                    juncs.append(name)
            except OSError:
                pass
        if juncs:
            print(f"\n⚠ 提示：{legacy_dir} 中存在 Windows 联接 {juncs}，Antigravity 可能跳过联接；建议均改由 skills.json 挂载。")

    print(f"\n体检结果：{'ALL PASS' if issues == 0 else f'发现 {issues} 处问题'}")
    sys.exit(0 if issues == 0 else 1)


def main():
    ap = argparse.ArgumentParser(description="Antigravity 全局/项目级技能挂载工具（skills.json 零副本管理）")
    ap.add_argument("--lib", help="显式指定技能库根目录（默认自动向上探测）")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_list = sub.add_parser("list", help="查看已挂载技能（加 --all 同时列出库内全部技能）")
    p_list.add_argument("--project", help="项目目录（默认当前工作目录）")
    p_list.add_argument("--all", action="store_true", help="同时列出技能库全部可挂载技能")

    p_add = sub.add_parser("add", help="挂载一个或多个技能到全局或指定项目")
    p_add.add_argument("skills", nargs="+", help="技能目录名、frontmatter 名称或相对路径")
    p_add.add_argument("--scope", choices=["global", "project"], required=True, help="挂载作用域")
    p_add.add_argument("--project", help="项目目录（scope=project 时使用，默认当前目录）")

    p_rm = sub.add_parser("remove", help="从全局或指定项目卸载技能（不动真身）")
    p_rm.add_argument("skills", nargs="+", help="技能名")
    p_rm.add_argument("--scope", choices=["global", "project"], required=True, help="卸载作用域")
    p_rm.add_argument("--project", help="项目目录（scope=project 时使用，默认当前目录）")

    p_doc = sub.add_parser("doctor", help="校验全局与项目 skills.json 是否全绿有效")
    p_doc.add_argument("--project", help="项目目录（默认当前工作目录）")

    args = ap.parse_args()
    skills_root = find_skills_root(args.lib)
    catalog = scan_library(skills_root)

    if args.cmd == "list":
        cmd_list(args, catalog)
    elif args.cmd == "add":
        cmd_add(args, catalog)
    elif args.cmd == "remove":
        cmd_remove(args, catalog)
    elif args.cmd == "doctor":
        cmd_doctor(args, catalog)


if __name__ == "__main__":
    main()

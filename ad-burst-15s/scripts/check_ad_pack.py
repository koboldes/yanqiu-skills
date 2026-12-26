#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
15 秒信息流广告提示词检查（Python 3.10+）
  python scripts/check_ad_pack.py --self-test
  python scripts/check_ad_pack.py --direct15 <文件或-> --refs N --selling-point "核心卖点" [--voice-phrase "已核实的口语表达" | --no-voice] [--clean]
  不传 --selling-point 仅做历史基础检查。- 表示 UTF-8 标准输入。
"""
import argparse
import re
import sys
from pathlib import Path

for _s in (sys.stdout, sys.stderr):
    try:
        _s.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass

RE_LAZY_DITTO = re.compile(r"(氛围与画质|SCENE|基础设定)[^\n]{0,20}(同上|沿用上段|见上段|如前所述)")
RE_DRIVE = re.compile(r"(?<![A-Za-z0-9_])[CDEFG]:\\[^\s\"'`]+")
RE_HEX = re.compile(r"#[0-9A-Fa-f]{6}\b")


SHOT = re.compile(r"\[(\d+(?:\.\d+)?)s?\s*[-–—]\s*(\d+(?:\.\d+)?)s?\]")

def check_ending(text: str) -> list[str]:
    """Check written staging only. Ignore unrelated audio and lighting sections."""
    shots = list(SHOT.finditer(text))
    tail = []
    for i, m in enumerate(shots):
        start, end = map(float, m.groups())
        if start < 12 or end > 15:
            continue
        stop = shots[i+1].start() if i+1 < len(shots) else len(text)
        body = text[m.end():stop].split("【", 1)[0]
        tail.append((start, end, body))
    if not tail or tail[0][0] != 12 or tail[-1][1] != 15:
        return ["请从 [12s-15s] 单列产品展示，可分段写至15秒"]
    stage = " ".join(x[2] for x in tail)
    last = tail[-1][2]
    errors = []
    if tail[-1][0] > 14 or (tail[-1][0] < 14 and not re.search(r"末秒|最后[一1]秒|末[一1]秒|14\s*(?:s|秒)", last)):
        errors.append("请明确最后一秒的稳定展示，从14秒或更早开始")
    checks = [
        (stage, r"主[体角]|主画面|前景|占据画面|画面中[央心]|居中|特写", "产品主导构图"),
        (stage, r"连续|平滑|沿.{0,12}(?:轨迹|弧线|方向)|匀速|平稳|静持|静置|全程固定", "连续轨迹或静持"),
        (stage, r"减速|降速|放缓|缓停|渐停|静持|静置|全程固定", "运动减速或静持"),
        (stage, r"刚[性体]|比例.{0,4}(?:不变|稳定|保持)|不变形|保持.{0,5}(?:形状|比例)|回稳|恢复原形|形态稳定", "结构或比例保持"),
        (stage, r"(?:轮廓|外形|机身|产品|整机|瓶身|罐身).{0,5}完整|完整(?:入画|可见|轮廓|露出|展示)|不裁切|四周留边", "完整轮廓与留边"),
        (stage, r"(?:高光|反光|反射|强光|亮线|光带).{0,12}(?:避开|让开|不盖|不遮|绕开|只沿|仅沿|不过曝|不压)|无强反光|不过曝", "片尾反光避让或防过曝"),
        (last, r"稳定|静止|定格|固定|稳住|静持|静置|停稳", "末秒稳定"),
        (last, r"无遮挡|不遮|无遮盖|无遮挡物|不挡|完全露出", "末秒关键区域无遮挡"),
        (last, r"清晰|可读|清楚|清透|可辨", "末秒清晰可辨"),
        (last, r"标识|商标|品牌|标志|标签|正标|背标|正面|背板|识别面|镜头组|包装|字样|logo", "末秒具体识别面或标识"),
    ]
    if "动态大字" in text and not re.search(r"无动态大字|不要动态大字|禁止动态大字", text):
        checks.extend([
            (text, r"(?:动态大字|屏字|动字|大字).{0,70}(?:避开|不挡|不遮|让开).{0,18}(?:商标|标识|品牌|结构|产品|标签|字标|瓶盖|logo)", "动字避开产品关键位置"),
            (text, r"(?:末秒|最后[一1]秒|14\s*(?:s|秒)).{0,12}(?:清场|撤|退|消失|无字|清空|清屏)", "末秒动字清场"),
        ])
    for part, pattern, label in checks:
        if not re.search(pattern, part, re.I | re.S):
            errors.append("请写清"+label)
    return errors


def check_continuity(text: str) -> tuple[list[str], list[str]]:
    """Flag textual contradictions. Physical capability still needs reference evidence."""
    errors, warns = [], []
    no_music = r"\bno\s+bgm\b|无(?:背景音乐|配乐)|不加(?:配乐|背景音乐)"
    music = r"原创[^。，；\n]{0,15}(?:拨弦|配乐|旋律|音乐|鼓组|弦乐)|(?:加入|响起|配以)(?:配乐|背景音乐)|低音提琴拨弦"
    if re.search(no_music, text, re.I) and re.search(music, text):
        local = re.search(r"(?:片头|开场|片尾|末秒|此段|这一段|前奏|秒|s\])[^。；\n]{0,10}(?:"+no_music+r")", text, re.I)
        (warns if local else errors).append("声音：无配乐与音乐设计并存，核对整片与局部时段")
    if re.search(r"喷头|喷孔|喷雾|雾化", text):
        action = re.sub(r"(?:(?:禁止|不要|不许|不能|不得|不可|不)按(?:压|下|住)?(?:红色|球形)?瓶盖)", "", text)
        if re.search(r"通过瓶盖传|按(?:住|下|压)?(?:了)?(?:红色|球形|深红|亮面){0,4}瓶盖|压在瓶盖|盖子.{0,6}被按下", action):
            warns.append("结构：涉及压盖喷雾，核实是否有一体按压盖依据，否则取盖后按裸喷头")
        if re.search(r"开盖|取下.{0,5}盖|裸露.{0,4}喷头|裸喷头", text):
            if re.search(r"(?:最后一秒|末帧|片尾|定版)[^。\n]{0,40}(?:球形瓶盖|合盖|带盖)", text) and not re.search(r"盖回|重新盖|盖上|独立.{0,8}(?:产品|定版|展示)|切至.{0,6}合盖", text):
                warns.append("状态：开盖操作后出现带盖尾镜，核实复盖过程或独立产品镜头")
    for side in ("右手", "左手"):
        fingers = set(re.findall(side+r"(?:的)?(食指|中指|拇指|无名指|小指)(?=[^。；\n]{0,18}(?:按|扣|压|触|点))", text))
        if len(fingers) > 1:
            warns.append(f"手势：{side}涉及多个操作指，核实是否有意换指")
    if re.search(r"空(?:荡荡的|无一人的)?(?:剧院|会场|观众席)|台下空无一人", text) and re.search(r"(?:台下|第一排|观众席)[^。；\n]{0,12}(?:朋友|观众|坐着)", text):
        warns.append("人物：空场与台下有人并存，核对入场时点")
    if re.search(r"只剩[^。；\n]{0,8}呼吸", text) and re.search(r"只剩[^。；\n]{0,8}重拍", text):
        warns.append("声音：呼吸与重拍均要求独占声场，核对是否分属不同时间")
    if re.search(r"(?:雾|雾粒)[^。\n]{0,65}(?:贴附|推动|吹动|推开)[^。\n]{0,18}(?:幕|起伏|帘)", text):
        warns.append("物理：核对雾与幕布变化的动力来源，区分视觉比喻")
    return errors, warns


def audit_text(text: str, ref_count: int | None = None) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    warns: list[str] = []

    if RE_LAZY_DITTO.search(text):
        errors.append("检测到跨段懒写（同上/沿用上段），每段视觉/场景设定必须自包含")

    drives = sorted(set(m.group(0) for m in RE_DRIVE.finditer(text)))
    if drives:
        errors.append(f"含本机绝对盘符路径，禁止混入交付物: {', '.join(drives[:3])}")

    if not RE_HEX.search(text):
        warns.append("未检测到 #HEX 精确色值锁，建议锁定主辅点缀色防串色")

    conflicts, notes = check_continuity(text)
    errors.extend(conflicts)
    warns.extend(notes)
    refs = re.findall(r"(?:图\s*|@img\s*|\{\{\s*Mixed\s+)([0-9]+|[一二三四五六七八九十])", text, re.I)
    ids = {int(r) if r.isdigit() else "一二三四五六七八九十".index(r)+1 for r in refs}
    n = len(ids) if ref_count is None else ref_count
    if n < 1 or len(ids) != n or min(ids) != 1 or max(ids) != n:
        errors.append("参考编号应从图1连续覆盖所有实际绑定文件，不得虚构或漏用")
    spans = SHOT.findall(text)
    errors.extend(check_ending(text))
    cursor = 0.0
    for start, end in spans:
        if float(start) != cursor or float(end) <= cursor:
            errors.append("时间段有缺口、重叠或倒序")
            break
        cursor = float(end)
    if cursor != 15:
        errors.append("请用 [0s-3s] 格式连续覆盖 0 至 15 秒")
    if not re.search(r"动态大字|无字幕|no subtitles", text, re.I):
        errors.append("需指定动态大字或无字幕")
    if not re.search(r"无水印|禁止水印|no watermark", text, re.I):
        errors.append("缺少无水印声明")
    if not re.search(r"声音|音效|拟音|静音|配乐|音乐|audio", text, re.I):
        errors.append("缺少声音设计或静音要求")
    return errors, warns


def check_pitch(text: str, point: str, no_voice=False, clean=False, voice_phrase=None) -> list[str]:
    """Match a supplied product phrase inside timed cues, excluding end notes."""
    def compact(value):
        return re.sub(r'[\s，。！？、,.!?“”「」"：:]+', '', value).casefold()

    key = compact(point)
    if not key:
        return ["请提供资料中可核实的卖点短语"]
    spoken = compact(voice_phrase) if voice_phrase is not None else key
    if not spoken or (no_voice and voice_phrase is not None):
        return ["请提供非空口播短语，且不要同时关闭口播"]
    voice, titles, bodies = [], [], []
    cue = re.compile(r'(口播|旁白|画外音|男声|女声|动态大字|动字|屏字)(?:短促说|重读|说|喊出|响起|快速有力地说|加重语气)?\s*[：:]?\s*[“「"]([^”」"\n]+)[”」"]')
    shots = list(SHOT.finditer(text))
    for i, shot in enumerate(shots):
        stop = shots[i+1].start() if i+1 < len(shots) else len(text)
        body = text[shot.end():stop].split("【", 1)[0]
        bodies.append(body)
        for match in cue.finditer(body):
            label, phrase = match.groups()
            if label in ("动态大字", "动字", "屏字"):
                # 同一组分色排版，例如 动态大字“双层”白色、“中底”橙色。
                rest = re.split(r"[。！？；\n]|口播|旁白|画外音|男声|女声|动态大字", body[match.end():], 1)[0]
                parts = re.findall(r'[“「"]([^”」"]+)[”」"]', rest)
                titles.append(compact(phrase + "".join(parts)))
            else:
                voice.append(compact(phrase))

    errors = []
    for label, phrases, disabled, expected in (("口播", voice, no_voice, spoken), ("动态大字", titles, clean, key)):
        if disabled:
            if phrases:
                errors.append(f"已关闭{label}，时间轴仍含{label}文案")
        elif not any(expected in phrase for phrase in phrases):
            errors.append(f"时间轴缺含卖点“{expected}”的{label}，请按 {label}“原文” 标注")
    if no_voice and clean and not any(key in compact(body) for body in bodies):
        errors.append("无口播净版也要在时间轴写清卖点画面")
    return errors


def self_test() -> int:
    ending = "[12s-15s] 罐身占据前景，沿上抛弧线连续减速，罐体比例不变，轮廓完整。冰块退到罐后，高光避开标签。最后一秒正标稳定清晰，品牌与口味字无遮挡。"
    clip = " [0s-12s] 推近 "+ending+"【边界声明】无字幕 无水印 配乐 #123456"
    for phrase in ["前景","连续减速","比例不变","轮廓完整","高光避开标签","最后一秒","稳定","无遮挡","清晰"]:
        assert check_ending(ending.replace(phrase,"")), phrase
    assert check_ending("[0s-15s] 产品飞入")
    assert check_ending(ending.replace("高光避开标签","")+"【光影】高光避开标签")
    assert not check_ending(ending.replace("沿上抛弧线连续减速","静置"))
    hand = "[12s-14s] 手机占据前景，沿手腕转向平滑减速，机身保持刚性，整机完整入画。拇指只贴侧边，反光避开背标。[14s-15s] 背板稳定朝镜，双镜头与背标清晰无遮挡。"
    assert not check_ending(hand)
    assert check_ending(hand+"【边界声明】动态大字压住商标")
    assert not check_ending(hand+"【边界声明】动态大字避开商标，末秒清场")
    print("Direct15 ending tests PASS")
    for ref, count, ok in [("图1",1,True),("图1 图2",2,True),("{{Mixed 1}} {{Mixed 2}}",2,True),("图1 图3",2,False),("图1",2,False),("图1 图2",1,False),("图1 图2",None,True)]:
        errors, _ = audit_text(ref+clip, count)
        assert (not errors) == ok, (ref, count, errors)
    print("Direct15 reference tests PASS")
    assert check_continuity("原创低音提琴拨弦。No BGM")[0]
    assert not check_continuity("开场无配乐。第5秒原创弦乐进入。")[0]
    assert check_continuity("按住瓶盖，喷头喷雾。")[1]
    assert check_continuity("开盖按裸喷头。最后一秒带盖。")[1]
    assert len(check_continuity("右手食指扣着瓶盖。右手中指压喷头。空剧院。台下坐着朋友。只剩呼吸。只剩重拍。")[1]) == 3
    assert check_continuity("取下瓶盖，右手食指按裸喷头。片尾切至独立合盖产品展示。No BGM，仅拟音。") == ([], [])
    assert check_ending(hand+"【边界声明】动态大字压住产品，无字幕条。")
    pitched = '[0s-3s] 口播“双层中底！”动态大字“双层中底”下压。'
    assert not check_pitch(pitched, "双层中底")
    assert not check_pitch(pitched.replace('大字“双层中底”', '大字“双层”白色、“中底”橙色'), "双层中底")
    assert check_pitch('[0s-3s] 动态大字“双层”口播“双层中底”', "双层中底")
    assert len(check_pitch(pitched, "碳板")) == 2
    assert len(check_pitch('[0s-3s] 推近。【声音】'+pitched.split(']')[1], "双层中底")) == 2
    assert not check_pitch('[0s-3s] 口播“双层中底”', "双层中底", clean=True)
    assert not check_pitch('[0s-3s] 动态大字“双层中底”', "双层中底", no_voice=True)
    assert len(check_pitch(pitched, "双层中底", True, True)) == 2
    assert not check_pitch('[0s-3s] 双层中底压缩。', "双层中底", True, True)
    assert check_pitch('[0s-3s] 空镜。', "双层中底", True, True)
    natural = '[0s-3s] 画外音“上下两层中底！”动态大字“双层中底”'
    assert check_pitch(natural, "双层中底")
    assert not check_pitch(natural, "双层中底", voice_phrase="上下两层中底")
    assert check_pitch(natural, "碳板", voice_phrase="上下两层中底")
    assert check_pitch(natural, "双层中底", voice_phrase="碳板")
    assert check_pitch(natural, "双层中底", voice_phrase=" ")
    assert check_pitch(natural, "双层中底", no_voice=True, voice_phrase="上下两层中底")
    assert check_pitch('[0s-3s] 动态大字“双层中底”', "双层中底", voice_phrase="上下两层中底")
    print("Direct15 selling point tests PASS")
    print("Continuity tests PASS")
    return 0


def main() -> int:
    if len(sys.argv) < 2 or sys.argv[1] in ("-h", "--help"):
        print(__doc__.strip())
        return 0
    if sys.argv[1] == "--self-test":
        return self_test()

    parser = argparse.ArgumentParser()
    parser.add_argument("--direct15", action="store_true", help="按 15 秒广告检查（默认）")
    parser.add_argument("--selling-point")
    speech = parser.add_mutually_exclusive_group()
    speech.add_argument("--voice-phrase", help="已核实的口播卖点原文，动字仍按 --selling-point 检查")
    speech.add_argument("--no-voice", action="store_true")
    parser.add_argument("--clean", action="store_true")
    parser.add_argument("--refs", type=int)
    parser.add_argument("file", type=Path)
    args = parser.parse_args()
    if args.voice_phrase is not None and args.selling_point is None:
        parser.error("--voice-phrase 需要 --selling-point")
    if (args.no_voice or args.clean) and args.selling_point is None:
        parser.error("净版和无口播检查需要 --selling-point")
    target = args.file
    if target != Path("-") and not target.is_file():
        print(f"FAIL: 文件不存在 -> {target}", file=sys.stderr)
        return 2
    txt = sys.stdin.buffer.read().decode("utf-8-sig") if target == Path("-") else target.read_text(encoding="utf-8", errors="replace")
    errors, warns = audit_text(txt, args.refs)
    if args.selling_point is not None:
        errors.extend(check_pitch(txt, args.selling_point, args.no_voice, args.clean, args.voice_phrase))
    else:
        print("仅基础检查，正式稿请加 --selling-point 核对逐镜口播与动字")
    if args.voice_phrase is not None:
        warns.append("口播与动字分别核对字面，请确认二者表达同一卖点且无夸大")
    if errors:
        print(f"FAIL [{target.name}] — {len(errors)} 项红线阻断, {len(warns)} 项提醒:")
        for x in errors:
            print(f"  [错误] {x}")
        for x in warns:
            print(f"  [提醒] {x}")
        return 1
    print(f"PASS [{target.name}] — 0 错误, {len(warns)} 项提醒（仅文本规则，未验证画面、动作或创意）")
    for x in warns:
        print(f"  [提醒] {x}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

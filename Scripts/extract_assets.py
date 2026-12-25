#!/usr/bin/env python3
"""从 https://cat-cursor-xi.vercel.app/app.js 提取内联 Base64 MP3 音频并转码为精简 .m4a。

用法：
    python3 Scripts/extract_assets.py                      # 提取首期 14 段猫与共用动作音频
    python3 Scripts/extract_assets.py --all                # 提取并校验全部 43 段音频
    python3 Scripts/extract_assets.py --source ./app.js    # 从本地文件读取 app.js
"""

import argparse
import base64
import json
import os
import re
import subprocess
import sys
import urllib.request
from pathlib import Path

DEFAULT_URL = "https://cat-cursor-xi.vercel.app/app.js"

# 首期启用：8 段猫专属 + 6 段共用动作
CORE_KEYS = [
    "meow1", "meow2", "meow3", "meow4", "mew1", "mew2", "purr", "sleep",
    "pat", "pats", "rub", "drop", "fall", "roll",
]

# 预留扩展：犬类 14 + 仓鼠 8 + 兔子 7
RESERVED_KEYS = [
    "bark1", "bark2", "bark3", "bark4", "boof1", "boof2", "pant", "dogsleep",
    "arf1", "arf2", "arf3", "ruff1", "ruff2", "ruff3",
    "squeak1", "squeak2", "squeak3", "squeak4", "peep1", "peep2", "nibble", "hamsleep",
    "thump1", "thump2", "thump3", "thumplow1", "thumplow2", "munch", "rabbitsleep",
]


def load_source(source: str) -> str:
    if source.startswith("http://") or source.startswith("https://"):
        req = urllib.request.Request(source, headers={"User-Agent": "CatCursorAssetExtractor/1.0"})
        with urllib.request.urlopen(req, timeout=30) as resp:
            return resp.read().decode("utf-8")
    return Path(source).read_text(encoding="utf-8")


def extract_braced_block(text: str, start_brace_index: int) -> tuple[str, int]:
    depth = 0
    in_str = None
    escaped = False
    for i in range(start_brace_index, len(text)):
        ch = text[i]
        if in_str is not None:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == in_str:
                in_str = None
        else:
            if ch in ('"', "'"):
                in_str = ch
            elif ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    return text[start_brace_index:i + 1], i + 1
    raise ValueError("未能找到匹配的闭合大括号 }")


def parse_jv_and_loops(js_text: str) -> tuple[dict[str, str], dict[str, list[float]]]:
    m = re.search(r"const\s+JV\s*=\s*\{", js_text)
    if not m:
        raise RuntimeError("在 app.js 中未找到 `const JV={` 定义")
    brace_start = js_text.index("{", m.start())
    jv_block, jv_end = extract_braced_block(js_text, brace_start)

    audio_map: dict[str, str] = {}
    for pair in re.finditer(r'([A-Za-z0-9_]+)\s*:\s*"([^"]+)"', jv_block):
        audio_map[pair.group(1)] = pair.group(2)

    loops_map: dict[str, list[float]] = {}
    lm = re.search(r"JV\.loops\s*=\s*\{", js_text[jv_end:])
    if lm:
        lstart = jv_end + lm.end() - 1
        loops_block, _ = extract_braced_block(js_text, lstart)
        for lp in re.finditer(r'([A-Za-z0-9_]+)\s*:\s*\[\s*([0-9.]+)\s*,\s*([0-9.]+)\s*\]', loops_block):
            start_s = float(lp.group(2))
            dur_s = float(lp.group(3))
            loops_map[lp.group(1)] = [start_s, dur_s]

    return audio_map, loops_map


def convert_mp3_to_m4a(mp3_path: Path, m4a_path: Path) -> None:
    cmd = [
        "/usr/bin/afconvert",
        "-f", "m4af",
        "-d", "aac",
        "-b", "64000",
        str(mp3_path),
        str(m4a_path),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0 or not m4a_path.exists() or m4a_path.stat().st_size == 0:
        raise RuntimeError(f"afconvert 转码失败 ({mp3_path.name}): {proc.stderr.strip()}")


def main() -> int:
    parser = argparse.ArgumentParser(description="提取并转码 Cat Cursor 音频资源")
    parser.add_argument("--source", default=DEFAULT_URL, help="app.js URL 或本地路径")
    parser.add_argument("--all", action="store_true", help="提取全部 43 段音频（默认仅提取首期 14 段）")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    sounds_dir = repo_root / "Resources" / "Sounds"
    raw_dir = sounds_dir / ".raw"
    sounds_dir.mkdir(parents=True, exist_ok=True)
    raw_dir.mkdir(parents=True, exist_ok=True)

    print(f"正在读取来源: {args.source}")
    js_text = load_source(args.source)
    audio_map, loops_map = parse_jv_and_loops(js_text)
    print(f"解析到 JV 音频 {len(audio_map)} 段，loops 配置 {len(loops_map)} 条")

    targets = CORE_KEYS + (RESERVED_KEYS if args.all else [])
    missing = [k for k in targets if k not in audio_map]
    if missing:
        raise RuntimeError(f"来源中缺少音频 key: {missing}")

    total_mp3 = 0
    total_m4a = 0
    manifest_entries: dict[str, dict] = {}

    for key in targets:
        raw_bytes = base64.b64decode(audio_map[key])
        mp3_path = raw_dir / f"{key}.mp3"
        m4a_path = sounds_dir / f"{key}.m4a"
        mp3_path.write_bytes(raw_bytes)
        convert_mp3_to_m4a(mp3_path, m4a_path)

        mp3_size = len(raw_bytes)
        m4a_size = m4a_path.stat().st_size
        total_mp3 += mp3_size
        total_m4a += m4a_size

        loop_info = loops_map.get(key)
        entry: dict = {
            "file": f"{key}.m4a",
            "sourceMp3Bytes": mp3_size,
            "m4aBytes": m4a_size,
        }
        if loop_info is not None:
            entry["loopStart"] = loop_info[0]
            entry["loopDuration"] = loop_info[1]
            entry["loopEnd"] = round(loop_info[0] + loop_info[1], 5)
        manifest_entries[key] = entry

        loop_desc = f" loop=[{loop_info[0]:.2f}, +{loop_info[1]:.5f}s]" if loop_info else ""
        print(f"  {key:12s}  mp3={mp3_size:6d} B -> m4a={m4a_size:6d} B{loop_desc}")

    manifest = {
        "source": args.source,
        "format": "m4a (aac 64kbps)",
        "scope": "all" if args.all else "core-cat",
        "playbackRates": {
            "black": 1.06,
            "orange": 0.88,
            "default": 1.0,
        },
        "sounds": manifest_entries,
    }
    manifest_path = sounds_dir / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    ratio = (total_m4a / total_mp3 * 100.0) if total_mp3 else 0.0
    print(f"\n完成：{len(targets)} 段音频，MP3 合计 {total_mp3:,} B -> M4A 合计 {total_m4a:,} B ({ratio:.1f}%)")
    print(f"元数据已写入: {manifest_path}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"错误: {exc}", file=sys.stderr)
        raise SystemExit(1)

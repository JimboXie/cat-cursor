#!/usr/bin/env python3
"""Cat Cursor 本地音频校验与转码工具（使用 macOS 内置 /usr/bin/afconvert）。

用法：
    python3 Scripts/extract_assets.py --verify
    python3 Scripts/extract_assets.py --input-dir ./raw_audio
"""

import argparse
import json
import subprocess
import sys
from pathlib import Path

CORE_KEYS = [
    "meow1", "meow2", "meow3", "meow4", "mew1", "mew2", "purr", "sleep",
    "pat", "pats", "rub", "drop", "fall", "roll",
]

DEFAULT_LOOPS = {
    "purr": [0.1, 8.03263],
    "sleep": [0.1, 5.37363],
    "roll": [0.1, 0.46],
}


def convert_to_m4a(src_path: Path, m4a_path: Path) -> None:
    cmd = [
        "/usr/bin/afconvert",
        "-f", "m4af",
        "-d", "aac",
        "-b", "64000",
        str(src_path),
        str(m4a_path),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0 or not m4a_path.exists() or m4a_path.stat().st_size == 0:
        raise RuntimeError(f"afconvert 转码失败 ({src_path.name}): {proc.stderr.strip()}")


def verify_existing(sounds_dir: Path) -> int:
    manifest_path = sounds_dir / "manifest.json"
    if not manifest_path.exists():
        print(f"错误: 缺少清单文件 {manifest_path}", file=sys.stderr)
        return 1
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    sounds = manifest.get("sounds", {})
    missing = []
    total_bytes = 0
    for key in CORE_KEYS:
        entry = sounds.get(key)
        f_name = entry.get("file") if isinstance(entry, dict) else f"{key}.m4a"
        path = sounds_dir / f_name
        if not path.exists() or path.stat().st_size == 0:
            missing.append(f_name)
        else:
            total_bytes += path.stat().st_size
    if missing:
        print(f"错误: 缺少或损坏音频文件: {missing}", file=sys.stderr)
        return 1
    print(f"校验通过：{len(CORE_KEYS)} 段 .m4a 完整，总大小 {total_bytes:,} 字节")
    return 0


def transcode_directory(input_dir: Path, sounds_dir: Path) -> int:
    sounds_dir.mkdir(parents=True, exist_ok=True)
    manifest_entries: dict[str, dict] = {}
    total_m4a = 0
    for key in CORE_KEYS:
        candidates = [input_dir / f"{key}{ext}" for ext in (".wav", ".mp3", ".aiff", ".m4a")]
        src = next((p for p in candidates if p.exists()), None)
        if src is None:
            raise RuntimeError(f"输入目录中未找到 {key} 对应的音频文件")
        m4a_path = sounds_dir / f"{key}.m4a"
        if src.resolve() != m4a_path.resolve():
            convert_to_m4a(src, m4a_path)
        size = m4a_path.stat().st_size
        total_m4a += size
        entry: dict = {"file": f"{key}.m4a", "m4aBytes": size}
        if key in DEFAULT_LOOPS:
            start_s, dur_s = DEFAULT_LOOPS[key]
            entry["loopStart"] = start_s
            entry["loopDuration"] = dur_s
            entry["loopEnd"] = round(start_s + dur_s, 5)
        manifest_entries[key] = entry
        print(f"  {key:10s} <- {src.name:14s} -> m4a={size:6d} B")

    manifest = {
        "format": "m4a (aac 64kbps)",
        "scope": "core-cat",
        "playbackRates": {"black": 1.06, "orange": 0.88, "default": 1.0},
        "sounds": manifest_entries,
    }
    manifest_path = sounds_dir / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"\n完成：{len(CORE_KEYS)} 段音频，合计 {total_m4a:,} B -> {manifest_path}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Cat Cursor 本地音频校验与转码工具")
    parser.add_argument("--input-dir", help="包含源音频文件的本地目录")
    parser.add_argument("--verify", action="store_true", help="校验 Resources/Sounds 下现有资源完整性")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    sounds_dir = repo_root / "Resources" / "Sounds"

    if args.input_dir:
        return transcode_directory(Path(args.input_dir), sounds_dir)
    return verify_existing(sounds_dir)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"错误: {exc}", file=sys.stderr)
        raise SystemExit(1)

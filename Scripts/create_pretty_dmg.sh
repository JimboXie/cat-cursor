#!/bin/zsh
# 构建风格 B（猫猫专属暖调）精装 macOS DMG 安装镜像
# 用法: ./scripts/create_pretty_dmg.sh <app_path> <output_dmg> [volume_name]
set -euo pipefail

if (( $# < 2 )); then
  echo "用法: $0 <app_path> <output_dmg> [volume_name]" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_PATH="$1"
OUTPUT_DMG="$2"
VOL_NAME="${3:-Cat Cursor}"
APP_NAME="$(basename "$APP_PATH")"

if [[ ! -d "$APP_PATH" ]]; then
  echo "找不到应用包: $APP_PATH" >&2
  exit 1
fi

# 窗口与图标几何参数（可通过环境变量微调校准）
WIN_W="${DMG_WIN_W:-660}"
WIN_H="${DMG_WIN_H:-400}"
TITLEBAR_H="${DMG_TITLEBAR_H:-28}"
LEFT_X="${DMG_LEFT_X:-196}"
RIGHT_X="${DMG_RIGHT_X:-464}"
ICON_Y="${DMG_ICON_Y:-188}"
ICON_SIZE="${DMG_ICON_SIZE:-128}"
TEXT_SIZE="${DMG_TEXT_SIZE:-13}"
WIN_LEFT="${DMG_WIN_LEFT:-200}"
WIN_TOP="${DMG_WIN_TOP:-140}"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/catcursor_dmg.XXXXXX")"
ATTACH_DEV=""
MOUNT_DIR=""

cleanup() {
  if [[ -n "$ATTACH_DEV" ]]; then
    hdiutil detach "$ATTACH_DEV" -quiet >/dev/null 2>&1 || hdiutil detach "$ATTACH_DEV" -force -quiet >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

# 若同名卷已被挂载，先安全卸载避免挂载点冲突产生 "Cat Cursor 1"
EXISTING_DEV="$(hdiutil info 2>/dev/null | awk -v v="/Volumes/${VOL_NAME}" '
  /^\/dev\// { dev=$1 }
  $0 ~ v"$" { print dev; exit }
' || true)"
if [[ -n "$EXISTING_DEV" ]]; then
  echo "检测到已挂载同名卷 (${EXISTING_DEV})，正在卸载..."
  hdiutil detach "$EXISTING_DEV" -quiet || hdiutil detach "$EXISTING_DEV" -force -quiet
fi

# 1. 生成 1320×800 px @ 144 DPI 单张 Retina PNG（在 Finder 下精确等于 660×400 pt 且保持全 Retina 锐度）
BG_1X="$TMP_DIR/bg@1x.png"
BG_2X="$TMP_DIR/bg@2x.png"
BG_PNG="$TMP_DIR/background.png"
echo "正在生成精装 DMG Retina 背景图..."
swift "$SCRIPT_DIR/generate_dmg_bg.swift" "$BG_1X" "$BG_2X" "$LEFT_X" "$ICON_Y"
cp "$BG_2X" "$BG_PNG"

# 2. 准备 Staging 目录
STAGE="$TMP_DIR/stage"
mkdir -p "$STAGE/.background"
ditto "$APP_PATH" "$STAGE/$APP_NAME"
ln -s /Applications "$STAGE/Applications"
cp "$BG_PNG" "$STAGE/.background/background.png"

# 3. 创建 HFS+ 可写 DMG（预留充足空间保证 Finder 顺利写入 .DS_Store 与图标属性）
RW_DMG="$TMP_DIR/rw.dmg"
APP_MB="$(du -sm "$STAGE" | awk '{print $1}')"
SIZE_MB=$(( APP_MB + 48 ))
echo "正在创建可写镜像 (${SIZE_MB} MB)..."
hdiutil create \
  -srcfolder "$STAGE" \
  -volname "$VOL_NAME" \
  -fs HFS+ \
  -fsargs "-c c=64,a=16,e=16" \
  -format UDRW \
  -size "${SIZE_MB}m" \
  -ov \
  "$RW_DMG" >/dev/null

# 4. 挂载并先设置隐藏属性（自定义卷图标移至 Finder 关窗后写入，避免被 Finder 干扰）
ICON_SRC="$REPO_DIR/Resources/AppIcon.icns"
ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
ATTACH_DEV="$(echo "$ATTACH_OUT" | awk '/^\/dev\/disk/ { dev=$1 } END { print dev }')"
MOUNT_DIR="$(echo "$ATTACH_OUT" | awk -F'\t' '/\/Volumes\// { mp=$NF } END { print mp }')"
if [[ -z "$ATTACH_DEV" || -z "$MOUNT_DIR" ]]; then
  echo "挂载可写 DMG 失败: $ATTACH_OUT" >&2
  exit 1
fi
echo "已挂载至: $MOUNT_DIR ($ATTACH_DEV)"

if command -v SetFile >/dev/null 2>&1; then
  SetFile -a V "$MOUNT_DIR/.background" 2>/dev/null || true
  touch "$MOUNT_DIR/.metadata_never_index"
  SetFile -a V "$MOUNT_DIR/.metadata_never_index" 2>/dev/null || true
fi

# 5. 通过 Finder AppleScript 精确固化窗口尺寸、背景图与双图标位置（写入 .DS_Store）
WIN_RIGHT=$(( WIN_LEFT + WIN_W ))
WIN_BOTTOM=$(( WIN_TOP + WIN_H + TITLEBAR_H ))
echo "正在写入 Finder 精装布局 (${WIN_W}x${WIN_H}, 标题栏补偿 ${TITLEBAR_H}pt)..."
if ! osascript <<EOF
tell application "Finder"
  tell disk "$VOL_NAME"
    open
    delay 0.5
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    try
      set pathbar visible of container window to false
    end try
    try
      set sidebar width of container window to 0
    end try
    set the bounds of container window to {$WIN_LEFT, $WIN_TOP, $WIN_RIGHT, $WIN_BOTTOM}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to $ICON_SIZE
    set text size of viewOptions to $TEXT_SIZE
    set background picture of viewOptions to file ".background:background.png"
    set position of item "$APP_NAME" of container window to {$LEFT_X, $ICON_Y}
    set position of item "Applications" of container window to {$RIGHT_X, $ICON_Y}
    update without registering applications
    delay 2
    close
    open
    delay 1
    set the bounds of container window to {$WIN_LEFT, $WIN_TOP, $WIN_RIGHT, $WIN_BOTTOM}
    set position of item "$APP_NAME" of container window to {$LEFT_X, $ICON_Y}
    set position of item "Applications" of container window to {$RIGHT_X, $ICON_Y}
    update without registering applications
    delay 1
    close
  end tell
end tell
EOF
then
  echo "警告: Finder AppleScript 布局写入失败，继续生成基础压缩 DMG" >&2
fi

# Finder 关窗后写入自定义卷标，防止挂载期间被干扰
if [[ -f "$ICON_SRC" ]]; then
  cp "$ICON_SRC" "$MOUNT_DIR/.VolumeIcon.icns"
  chmod 644 "$MOUNT_DIR/.VolumeIcon.icns"
  if command -v SetFile >/dev/null 2>&1; then
    SetFile -a C "$MOUNT_DIR" || echo "警告: SetFile -a C 失败" >&2
  fi
fi

chmod -Rf go-w "$MOUNT_DIR" 2>/dev/null || true
sync
sleep 1

# 6. 安全卸载可写镜像（重试防 Finder 临时占用）
for attempt in 1 2 3 4 5; do
  if hdiutil detach "$ATTACH_DEV" -quiet >/dev/null 2>&1; then
    ATTACH_DEV=""
    break
  fi
  sleep 1
done
if [[ -n "$ATTACH_DEV" ]]; then
  hdiutil detach "$ATTACH_DEV" -force -quiet >/dev/null 2>&1 || true
  ATTACH_DEV=""
fi

# 7. 转换为只读高压缩 UDZO DMG
mkdir -p "$(dirname "$OUTPUT_DMG")"
rm -f "$OUTPUT_DMG"
echo "正在压缩生成最终只读 DMG: $OUTPUT_DMG"
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$OUTPUT_DMG" >/dev/null
ls -lh "$OUTPUT_DMG"

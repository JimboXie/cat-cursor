#!/bin/zsh
# 构建 Cat Cursor.app（离线预编译 Metal Shader，支持 Universal 二进制、可选签名公证、DMG 打包与安装）
set -euo pipefail
cd "$(dirname "$0")"

INSTALL=0
UNIVERSAL=0
DMG=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    --no-install) INSTALL=0 ;;
    --universal) UNIVERSAL=1 ;;
    --dmg) DMG=1 ;;
    *) echo "未知参数: $arg (支持 --no-install | --install | --universal | --dmg)"; exit 1 ;;
  esac
done

APP="build/Cat Cursor.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "build/metal"

# 1. 编译 Metal Shader（优先离线预编译 default.metallib，未装组件时回退打包源码）
METAL_FILES=(Shaders/*.metal(N))
if (( ${#METAL_FILES[@]} > 0 )); then
  if xcrun metal --version >/dev/null 2>&1; then
    echo "检测到 MetalToolchain，正在离线预编译 default.metallib..."
    AIR_FILES=()
    for mf in "${METAL_FILES[@]}"; do
      base="${mf:t:r}"
      air="build/metal/${base}.air"
      xcrun -sdk macosx metal -O2 -std=macos-metal2.4 -mmacosx-version-min=14.0 -IShaders -c "$mf" -o "$air"
      AIR_FILES+=("$air")
    done
    xcrun -sdk macosx metallib "${AIR_FILES[@]}" -o "$APP/Contents/Resources/default.metallib"
    read -r fmt_maj fmt_min _ os_maj os_min <<< "$(od -An -tu2 -j6 -N10 "$APP/Contents/Resources/default.metallib" | tr -s ' ')"
    echo "已生成: $APP/Contents/Resources/default.metallib (MTLB ${fmt_maj}.${fmt_min}, minOS ${os_maj}.${os_min})"
    if (( fmt_maj != 2 || fmt_min > 7 || os_maj > 14 || (os_maj == 14 && os_min > 0) )); then
      echo "错误: default.metallib 部署版本过高 (${os_maj}.${os_min}, MTLB ${fmt_maj}.${fmt_min})，将导致 macOS 14/15 无法加载" >&2
      exit 1
    fi
  else
    echo "未检测到 MetalToolchain，仅打包 .metal 与 .h 源码（运行时拼接编译）"
  fi
  # 始终一并打包着色器源码作为双保险回退（仅约 21 KB）
  mkdir -p "$APP/Contents/Resources/Shaders"
  cp Shaders/*.metal Shaders/*.h "$APP/Contents/Resources/Shaders/"
fi

# 2. 编译 Swift 源码（纯 AppKit + Metal，零重型框架）
SWIFT_FILES=(Sources/**/*.swift)
FRAMEWORKS=(
  -framework AppKit
  -framework Metal
  -framework QuartzCore
  -framework CoreGraphics
  -framework CoreAudio
  -framework AVFoundation
  -framework Carbon
  -framework ServiceManagement
)

compile_arch() {
  local arch="$1"
  echo "正在编译 Swift (${arch})..."
  swiftc -swift-version 5 -O -wmo \
    -target "${arch}-apple-macos14.0" \
    "${FRAMEWORKS[@]}" \
    -o "build/CatCursor-${arch}" \
    "${SWIFT_FILES[@]}"
}

if (( UNIVERSAL == 1 )); then
  compile_arch arm64 & pid1=$!
  compile_arch x86_64 & pid2=$!
  wait "$pid1" "$pid2"
  lipo -create build/CatCursor-arm64 build/CatCursor-x86_64 -output "$APP/Contents/MacOS/CatCursor"
else
  HOST_ARCH="$(uname -m)"
  compile_arch "$HOST_ARCH"
  cp "build/CatCursor-${HOST_ARCH}" "$APP/Contents/MacOS/CatCursor"
fi

# 3. 拷贝资源与 Info.plist
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi
if [[ -d Resources/Sounds ]]; then
  mkdir -p "$APP/Contents/Resources/Sounds"
  for f in Resources/Sounds/*.m4a(N) Resources/Sounds/manifest.json(N); do
    cp "$f" "$APP/Contents/Resources/Sounds/"
  done
fi

# 3.5. 预渲染全部 8 款外观静态头像 PNG（status / card / about 共 24 张）至 Resources/Avatars
codesign --force --sign - "$APP/Contents/MacOS/CatCursor" >/dev/null
mkdir -p "$APP/Contents/Resources/Avatars"
"$APP/Contents/MacOS/CatCursor" --avatars-dump "$APP/Contents/Resources/Avatars"

# 4. 清理构建机残留扩展属性后执行签名（支持 SIGN_IDENTITY 进行 Developer ID 正式签名，默认本地 ad-hoc）
xattr -cr "$APP" 2>/dev/null || true
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  echo "使用 Developer ID 签名: ${SIGN_IDENTITY}"
  codesign --force --deep --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
else
  codesign --force --deep --sign - -r='designated => identifier "local.catcursor"' "$APP"
fi

# 5. 输出架构与体积摘要
echo "构建完成: $APP"
lipo -info "$APP/Contents/MacOS/CatCursor"
ls -lh "$APP/Contents/MacOS/CatCursor" "$APP/Contents/Resources/default.metallib" 2>/dev/null || ls -lh "$APP/Contents/MacOS/CatCursor"

# 6. 可选 DMG 打包与公证（优先调用风格 B 精装 DMG 脚本，需设置 NOTARY_PROFILE 才提交公证）
if (( DMG == 1 )); then
  DMG_PATH="build/Cat-Cursor.dmg"
  echo "正在打包 DMG: $DMG_PATH"
  if [[ -x "Scripts/create_pretty_dmg.sh" ]]; then
    ./Scripts/create_pretty_dmg.sh "$APP" "$DMG_PATH" "Cat Cursor"
  else
    hdiutil create -volname "Cat Cursor" -srcfolder "$APP" -ov -format UDZO "$DMG_PATH"
  fi
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo "正在提交公证 (profile=${NOTARY_PROFILE})..."
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
  fi
  ls -lh "$DMG_PATH"
fi

if (( INSTALL == 1 )); then
  mkdir -p ~/Applications
  if pgrep -x CatCursor >/dev/null 2>&1; then
    pkill -TERM -x CatCursor 2>/dev/null || true
    for _ in {1..20}; do
      pgrep -x CatCursor >/dev/null 2>&1 || break
      sleep 0.1
    done
  fi
  rm -rf ~/Applications/"Cat Cursor.app"
  cp -R "$APP" ~/Applications/
  echo "已安装到: ~/Applications/Cat Cursor.app"
fi

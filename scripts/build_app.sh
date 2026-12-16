#!/usr/bin/env bash
# 构建 KKLogDog.app 并 ad-hoc 签名
#   ./scripts/build_app.sh            # 本机架构
#   UNIVERSAL=1 ./scripts/build_app.sh  # arm64 + x86_64 通用包
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-1.0.0}"
BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"
APP="build/KKLogDog.app"

echo "==> 编译 (release)"
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  swift build -c release --product KKLogDog --triple arm64-apple-macosx13.0
  swift build -c release --product KKLogDog --triple x86_64-apple-macosx13.0
  ARM_BIN="$(swift build -c release --triple arm64-apple-macosx13.0 --show-bin-path)/KKLogDog"
  X86_BIN="$(swift build -c release --triple x86_64-apple-macosx13.0 --show-bin-path)/KKLogDog"
else
  swift build -c release --product KKLogDog
  BIN="$(swift build -c release --show-bin-path)/KKLogDog"
fi

echo "==> 组装 $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  lipo -create "$ARM_BIN" "$X86_BIN" -output "$APP/Contents/MacOS/KKLogDog"
else
  cp "$BIN" "$APP/Contents/MacOS/KKLogDog"
fi
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" scripts/Info.plist > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> 生成图标"
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
if swift scripts/make_icon.swift "$ICONSET" >/dev/null 2>&1 && iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"; then
  echo "    ok"
else
  echo "    (跳过图标)"
fi

TOOLS_DIR="${TOOLS_DIR:-build/tools}"
if [[ -d "$TOOLS_DIR" ]] && ls "$TOOLS_DIR"/idevicesyslog >/dev/null 2>&1; then
  echo "==> 内置 libimobiledevice 工具（${TOOLS_DIR}）"
  mkdir -p "$APP/Contents/Helpers"
  cp "$TOOLS_DIR"/* "$APP/Contents/Helpers/"
  chmod 755 "$APP/Contents/Helpers/"*
  ls -la "$APP/Contents/Helpers"
else
  echo "==> 未内置工具（先运行 ./scripts/build_tools.sh 可打包进 App；否则使用 Homebrew 安装的版本）"
fi

echo "==> ad-hoc 签名"
# 先签内部的可执行文件，再签整个 App（不用 --deep）
if [[ -d "$APP/Contents/Helpers" ]]; then
  for f in "$APP/Contents/Helpers/"*; do codesign --force --sign - "$f"; done
fi
codesign --force --sign - "$APP"
codesign --verify --deep --strict --verbose=1 "$APP"

echo
echo "完成：$APP"
echo "安装：cp -R $APP /Applications/   或   make install   或   make dmg"

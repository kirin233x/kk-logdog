#!/usr/bin/env bash
# 把 build/KKLogDog.app 打成 DMG（拖到「应用程序」即可安装）
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/KKLogDog.app"
VERSION="${VERSION:-1.0.0}"
DMG="${DMG:-build/KKLogDog-$VERSION.dmg}"
[[ -d "$APP" ]] || { echo "先运行 ./scripts/build_app.sh"; exit 1; }

STAGE="build/dmg-stage"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/首次打开请看.txt" <<'TXT'
1. 把 KKLogDog 拖到「Applications / 应用程序」。
2. 本 App 为自签名（ad-hoc），首次打开如提示“无法验证开发者”或“已损坏”：
   打开「终端」执行下面这行后再打开即可：

   xattr -cr /Applications/KKLogDog.app

   （或：系统设置 → 隐私与安全性 → 仍要打开）
3. 用数据线连接 iPhone，在手机上点「信任此电脑」。
TXT

hdiutil create -volname "KK LogDog" -srcfolder "$STAGE" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG"
rm -rf "$STAGE"
echo "完成：$DMG"

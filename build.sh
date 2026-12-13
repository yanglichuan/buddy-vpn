#!/usr/bin/env bash
#
# BuddyVPN 构建脚本
# 纯 swiftc 编译（不依赖 Xcode / SPM），打包成 .app 并做 ad-hoc 签名。
#
#   ./build.sh              # release 构建 -> build/BuddyVPN.app
#   ./build.sh debug        # debug 构建
#   ./build.sh run          # 构建并启动
#   ./build.sh clean        # 清理
#
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="BuddyVPN"
BUNDLE_ID="com.buddyvpn.app"
VERSION="1.0.0"
MIN_MACOS="13.0"
BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"

MODE="${1:-release}"

if [[ "$MODE" == "clean" ]]; then
  rm -rf "$BUILD_DIR"
  echo "已清理 $BUILD_DIR"
  exit 0
fi

if [[ "$MODE" == "debug" || "$MODE" == "run" ]]; then
  OPT_FLAGS=(-Onone -g)
  echo "==> Debug 构建"
else
  OPT_FLAGS=(-O)
  echo "==> Release 构建"
fi

ARCH="$(uname -m)"
echo "==> 架构: $ARCH   最低系统: macOS $MIN_MACOS"

# ---------------------------------------------------------------- 编译
mkdir -p "$BUILD_DIR"
BIN="$BUILD_DIR/$APP_NAME"

SOURCES=$(find Sources -name '*.swift' | sort)
echo "==> 编译 $(echo "$SOURCES" | wc -l | tr -d ' ') 个源文件..."

swiftc \
  "${OPT_FLAGS[@]}" \
  -target "${ARCH}-apple-macos${MIN_MACOS}" \
  -swift-version 5 \
  -module-name BuddyVPN \
  -o "$BIN" \
  $SOURCES

echo "==> 编译完成: $BIN"

# ---------------------------------------------------------------- 打包
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp "$BIN" "$APP_DIR/Contents/MacOS/$APP_NAME"

# Info.plist
sed \
  -e "s/__APP_NAME__/$APP_NAME/g" \
  -e "s/__BUNDLE_ID__/$BUNDLE_ID/g" \
  -e "s/__VERSION__/$VERSION/g" \
  -e "s/__MIN_MACOS__/$MIN_MACOS/g" \
  Resources/Info.plist > "$APP_DIR/Contents/Info.plist"

# 图标（如果存在）
if [[ -f "Resources/AppIcon.icns" ]]; then
  cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

# ---------------------------------------------------------------- 签名
# ad-hoc 签名：本机可直接运行。分发给别人需要 Developer ID + 公证。
codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true
echo "==> 已打包: $APP_DIR"

# ---------------------------------------------------------------- 运行
if [[ "$MODE" == "run" ]]; then
  echo "==> 启动 $APP_NAME"
  open "$APP_DIR"
fi

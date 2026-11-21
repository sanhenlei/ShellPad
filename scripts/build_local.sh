#!/bin/bash
# ShellPad 本地打包脚本：Release 构建 → 组 .app → 清理 $HOME rpath → ad-hoc 签名 → 验证
# 仅限本机自用，产物未公证，严禁对外分发。
#
# 用法：
#   ./scripts/build_local.sh                # 打包到 .build/ShellPad.app
#   ./scripts/build_local.sh --install      # 直接安装到 /Applications（保留一次回滚备份）
#   ./scripts/build_local.sh --test         # 打包前先跑全量测试
#   ./scripts/build_local.sh 0.2.0          # 指定版本号（默认 0.1.0）

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="ShellPad"
BUNDLE_ID="com.shellpad.app"
VERSION="0.1.0"
RUN_TESTS=0
INSTALL=0

for arg in "$@"; do
  case "$arg" in
    --test) RUN_TESTS=1 ;;
    --install) INSTALL=1 ;;
    *) VERSION="$arg" ;;
  esac
done
BUILD="$(date +%Y%m%d)01"

echo "==> ShellPad $VERSION (build $BUILD) 本地打包"

# ---------- 1. 工具链探测（照搬 ApexTerm 已验证顺序） ----------
if [ -n "${DEVELOPER_DIR:-}" ]; then
  echo "==> 使用 DEVELOPER_DIR=$DEVELOPER_DIR"
elif [ -d /Applications/Xcode.app ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app
  echo "==> 使用 /Applications/Xcode.app"
elif [ -d "$HOME/Downloads/Xcode.app" ]; then
  export DEVELOPER_DIR="$HOME/Downloads/Xcode.app"
  echo "==> 使用 ~/Downloads/Xcode.app"
else
  # 仅 CLT 机器：26.5 SDK 的 SwiftUI 尚未宏化，可绕过 SwiftUIMacros 插件缺失问题
  FALLBACK_SDK="$(xcode-select -p)/Platforms/MacOSX.platform/Developer/SDKs/MacOSX26.5.sdk"
  if [ -d "$FALLBACK_SDK" ]; then
    export SDKROOT="$FALLBACK_SDK"
    echo "==> 仅 CLT 环境，回退 SDKROOT=$SDKROOT"
  else
    echo "==> 使用默认工具链（CLT）"
  fi
fi

# ---------- 2. 测试门禁（可选） ----------
if [ "$RUN_TESTS" -eq 1 ]; then
  echo "==> 运行全量测试"
  swift test --package-path "$ROOT"
fi

# ---------- 3. Release 构建（arm64 原生） ----------
echo "==> Release 构建"
swift build --package-path "$ROOT" -c release
BIN="$ROOT/.build/release/$APP_NAME"
[ -x "$BIN" ] || { echo "错误：未找到产物 $BIN"; exit 1; }

# ---------- 4. 组装 .app ----------
APP_ROOT="$ROOT/.build/$APP_NAME.app"
rm -rf "$APP_ROOT"
mkdir -p "$APP_ROOT/Contents/MacOS" "$APP_ROOT/Contents/Resources"
cp "$BIN" "$APP_ROOT/Contents/MacOS/$APP_NAME"

cat > "$APP_ROOT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict>
</plist>
PLIST

# 应用图标
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP_ROOT/Contents/Resources/AppIcon.icns"
else
  echo "警告：缺少 Resources/AppIcon.icns（可用 scripts/make_icon.swift 重新生成）"
fi

# ---------- 5. 清理 $HOME rpath（防止家目录路径泄漏进二进制） ----------
while IFS= read -r rpath; do
  if [[ "$rpath" == *"$HOME"* ]]; then
    echo "==> 删除含 \$HOME 的 rpath: $rpath"
    install_name_tool -delete_rpath "$rpath" "$APP_ROOT/Contents/MacOS/$APP_NAME" 2>/dev/null || true
  fi
done < <(otool -l "$APP_ROOT/Contents/MacOS/$APP_NAME" | awk '/LC_RPATH/{flag=1} flag && /path /{sub(/^ *path /,""); print; flag=0}')

# ---------- 6. ad-hoc 签名与验签 ----------
echo "==> ad-hoc 签名"
codesign --force --deep --sign - "$APP_ROOT"
codesign --verify --deep --strict "$APP_ROOT" && echo "==> 验签通过：valid on disk"

# ---------- 7. 安装（可选） ----------
if [ "$INSTALL" -eq 1 ]; then
  TARGET="/Applications/$APP_NAME.app"
  if [ -d "$TARGET" ]; then
    BACKUP="/Applications/$APP_NAME.backup.app"
    rm -rf "$BACKUP"
    mv "$TARGET" "$BACKUP"
    echo "==> 已备份旧版本到 $BACKUP"
  fi
  rm -rf "$TARGET"
  cp -R "$APP_ROOT" "$TARGET"
  echo "==> 已安装到 $TARGET"
fi

echo "==> 完成：$APP_ROOT"

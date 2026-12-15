#!/bin/bash
# ShellPad 本地打包脚本：Release 构建 → 组 .app → 清理 $HOME rpath → ad-hoc 签名 → 验证 → 安装
# 仅限本机自用，产物未公证，严禁对外分发。
#
# 用法：
#   ./scripts/build_local.sh                # 打包并安装到 /Applications（默认；运行中的应用会询问覆盖重启）
#   ./scripts/build_local.sh --no-install      # 只打包到 .build/ShellPad.app，不安装
#   ./scripts/build_local.sh --test            # 打包前先跑全量测试
#   ./scripts/build_local.sh --publish-library # 顺便同步 version.json 和 dmg 到资料库 updates/
#   ./scripts/build_local.sh --release         # 打包后自动创建/更新 GitHub Release (v<VERSION>)
#   ./scripts/build_local.sh 0.2.0             # 显式指定版本号（未指定时自动基于 version.json 递增修订号）

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="ShellPad"
BUNDLE_ID="com.shellpad.app"
VERSION=""
RUN_TESTS=0
NO_INSTALL=0
PUBLISH_LIBRARY=0
PUBLISH_RELEASE=0

for arg in "$@"; do
  case "$arg" in
    --test) RUN_TESTS=1 ;;
    --no-install) NO_INSTALL=1 ;;
    --publish-library) PUBLISH_LIBRARY=1 ;;
    --release) PUBLISH_RELEASE=1 ;;
    --install) ;; # 兼容旧参数：现在安装已是默认行为
    *) VERSION="$arg" ;;
  esac
done

# 未显式指定版本号时，自动读取 version.json 并递增修订号（如 0.1.0 -> 0.1.1）
if [ -z "$VERSION" ]; then
  if [ -f "$ROOT/version.json" ]; then
    PREV_VERSION="$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$ROOT/version.json" | head -n 1)"
    if [ -n "$PREV_VERSION" ]; then
      VERSION="$(echo "$PREV_VERSION" | awk -F. '{
        if (NF >= 3) { printf "%s.%s.%d", $1, $2, $3 + 1 }
        else if (NF == 2) { printf "%s.%s.1", $1, $2 }
        else { printf "%s.0.1", $1 }
      }')"
    fi
  fi
  VERSION="${VERSION:-0.1.0}"
fi
BUILD="$(date +%Y%m%d%H%M)"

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
    <key>CFBundleURLTypes</key><array>
        <dict>
            <key>CFBundleURLName</key><string>$BUNDLE_ID</string>
            <key>CFBundleURLSchemes</key><array><string>shellpad</string></array>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key><array>
        <dict>
            <key>CFBundleTypeName</key><string>Folder or File</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key><array>
                <string>public.folder</string>
                <string>public.item</string>
            </array>
        </dict>
    </array>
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

# ---------- 6.5 生成根目录 dmg（推 GitHub 供另一台电脑下载，拖拽安装式） ----------
STAGING=$(mktemp -d)
ln -s /Applications "$STAGING/Applications"
cp -R "$APP_ROOT" "$STAGING/$APP_NAME.app"
DMG_PATH="$ROOT/$APP_NAME.dmg"
rm -f "$DMG_PATH"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -ov -format UDZO "$DMG_PATH" >/dev/null
rm -rf "$STAGING"
DMG_SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
PUBLISHED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
VERSION_JSON="$ROOT/version.json"
DMG_URL="https://github.com/sanhenlei/ShellPad/raw/main/ShellPad.dmg"
if [ "$PUBLISH_RELEASE" -eq 1 ]; then
  DMG_URL="https://github.com/sanhenlei/ShellPad/releases/download/v${VERSION}/ShellPad.dmg"
fi
cat > "$VERSION_JSON" <<JSON
{
  "version": "$VERSION",
  "build": "$BUILD",
  "sha256": "$DMG_SHA256",
  "dmgURL": "$DMG_URL",
  "notes": "ShellPad $VERSION (build $BUILD)",
  "publishedAt": "$PUBLISHED_AT"
}
JSON
echo "==> dmg 已生成：$DMG_PATH (sha256: $DMG_SHA256)"
echo "==> version.json 已更新：$VERSION_JSON"

if [ "$PUBLISH_RELEASE" -eq 1 ] && command -v gh >/dev/null 2>&1; then
  TAG="v$VERSION"
  if gh release view "$TAG" --repo sanhenlei/ShellPad >/dev/null 2>&1; then
    gh release upload "$TAG" "$DMG_PATH" --repo sanhenlei/ShellPad --clobber
    gh release edit "$TAG" --repo sanhenlei/ShellPad --title "$APP_NAME $TAG (build $BUILD)"
  else
    gh release create "$TAG" "$DMG_PATH" --repo sanhenlei/ShellPad --title "$APP_NAME $TAG (build $BUILD)" --notes "ShellPad $VERSION (build $BUILD)"
  fi
  echo "==> 已发布到 GitHub Release：$TAG"
fi

if [ "$PUBLISH_LIBRARY" -eq 1 ]; then
  LIB_DIR="$(defaults read "$BUNDLE_ID" shellpad.library.workdirPath 2>/dev/null || true)"
  if [ -n "$LIB_DIR" ] && [ -d "$LIB_DIR" ]; then
    mkdir -p "$LIB_DIR/updates"
    cp "$VERSION_JSON" "$LIB_DIR/updates/version.json"
    cp "$DMG_PATH" "$LIB_DIR/updates/$APP_NAME.dmg"
    echo "==> 已同步更新包到资料库：$LIB_DIR/updates/"
  else
    echo "警告：未检测到已配置的资料库目录，跳过 --publish-library"
  fi
fi

# ---------- 7. 安装（默认执行，--no-install 跳过） ----------
if [ "$NO_INSTALL" -eq 1 ]; then
  echo "==> 跳过安装（--no-install），产物在 $APP_ROOT"
  echo "==> 完成：$APP_ROOT"
  exit 0
fi

TARGET="/Applications/$APP_NAME.app"
# 精确匹配可执行文件路径结尾（避免 pgrep/pkill -f 自匹配调用方命令行里的同名字符串）
RUN_PATTERN="$TARGET/Contents/MacOS/$APP_NAME$"
WAS_RUNNING=""
if [ -d "$TARGET" ]; then
  WAS_RUNNING=$(pgrep -f "$RUN_PATTERN" | head -1 || true)
fi
CONFIRMED=1

if [ -n "$WAS_RUNNING" ]; then
  if [ -t 0 ]; then
    printf "⚠️  检测到 %s 正在运行（PID %s）。\n覆盖安装需要先退出应用，完成后会自动重启。\n是否覆盖并重启？[y/N] " "$APP_NAME" "$WAS_RUNNING"
    read -r ANSWER
    case "$ANSWER" in
      [yY]|[yY][eE][sS]) CONFIRMED=1 ;;
      *) CONFIRMED=0 ;;
    esac
  else
    echo "==> ⚠️  应用正在运行且当前为非交互环境，跳过安装（请手动执行或退出应用后重试）"
    CONFIRMED=0
  fi
fi

if [ "$CONFIRMED" -eq 1 ]; then
  if [ -n "$WAS_RUNNING" ]; then
    echo "==> 退出正在运行的 $APP_NAME"
    osascript -e "tell application \"$APP_NAME\" to quit" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5; do
      pgrep -f "$RUN_PATTERN" >/dev/null || break
      sleep 0.5
    done
    pkill -f "$RUN_PATTERN" 2>/dev/null || true
    sleep 0.5
  fi

  BACKUP=""
  if [ -d "$TARGET" ]; then
    BACKUP="/Applications/$APP_NAME.backup.app"
    rm -rf "$BACKUP"
    mv "$TARGET" "$BACKUP"
    echo "==> 已备份旧版本到 $BACKUP"
  fi
  rm -rf "$TARGET"
  cp -R "$APP_ROOT" "$TARGET"
  echo "==> 已安装到 $TARGET"
  if [ -n "$BACKUP" ] && [ -d "$BACKUP" ]; then
    rm -rf "$BACKUP"
  fi

  if [ -n "$WAS_RUNNING" ]; then
    echo "==> 重新启动 $TARGET"
    open "$TARGET"
  fi
  echo "==> 完成：$TARGET"
else
  echo "==> 已跳过安装：新版本在 $APP_ROOT"
  echo "==> 完成：$APP_ROOT"
fi

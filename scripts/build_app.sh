#!/usr/bin/env bash
set -euo pipefail

# Psst! 一键可重复构建脚本：
# 1. 在本机 APFS 临时目录同步源码并执行 Release 编译（避免 SMB 网盘时钟偏差）
# 2. 嵌入 Sparkle 2 框架并配置 @executable_path/../Frameworks rpath
# 3. 使用工程内置透光跃步 10 档光栅化图标生成无损 Psst.icns，打包菜单栏模板图标
# 4. 签名前嵌入 LICENSE 与 NOTICE，写入完整 Sparkle 安全配置 Info.plist
# 5. 由内而外代码签名（默认 ad-hoc，可通过 PSST_CODESIGN_IDENTITY 指定 Developer ID）并严格校验

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$PROJECT_DIR/version.env"

APP_NAME="Psst!"
EXEC_NAME="Psst"
BUNDLE_ID="${PSST_OVERRIDE_BUNDLE_ID:-$PSST_BUNDLE_ID}"
VERSION="${PSST_OVERRIDE_VERSION:-$PSST_VERSION}"
BUILD_NUMBER="${PSST_OVERRIDE_BUILD_NUMBER:-$PSST_BUILD_NUMBER}"
FEED_URL="${PSST_OVERRIDE_FEED_URL:-$PSST_FEED_URL}"
PUBLIC_ED_KEY="${PSST_OVERRIDE_PUBLIC_ED_KEY:-$PSST_PUBLIC_ED_KEY}"
CODESIGN_ID="${PSST_CODESIGN_IDENTITY:--}"
ARCH="$(uname -m)"

BUILD_WORK_ROOT="${PSST_BUILD_ROOT:-${HOME}/.cache/psst-build-tmp}"
SPARKLE_CACHE_DIR="${PSST_SPARKLE_CACHE:-${HOME}/.cache/psst-sparkle-${PSST_SPARKLE_VERSION}}"
OUT_DIR="${1:-$PROJECT_DIR/build}"
OUT_APP="$OUT_DIR/$APP_NAME.app"
ASSET_ROOT="$PROJECT_DIR/Resources/PsstV2Assets/Assets.xcassets"

ensure_sparkle_framework() {
  local fw_path="$SPARKLE_CACHE_DIR/spm/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
  if [[ -d "$fw_path" ]]; then
    echo "$fw_path"
    return 0
  fi
  mkdir -p "$SPARKLE_CACHE_DIR/spm"
  local zip_path="$SPARKLE_CACHE_DIR/Sparkle-for-Swift-Package-Manager.zip"
  local url="https://github.com/sparkle-project/Sparkle/releases/download/${PSST_SPARKLE_VERSION}/Sparkle-for-Swift-Package-Manager.zip"
  echo "==> 下载并校验 Sparkle ${PSST_SPARKLE_VERSION} 框架" >&2
  curl -sSL "$url" -o "$zip_path"
  local actual_sha
  actual_sha="$(shasum -a 256 "$zip_path" | awk '{print $1}')"
  if [[ "$actual_sha" != "$PSST_SPARKLE_SPM_SHA256" ]]; then
    echo "ERROR: Sparkle SPM zip SHA-256 校验失败: $actual_sha != $PSST_SPARKLE_SPM_SHA256" >&2
    exit 1
  fi
  ditto -x -k "$zip_path" "$SPARKLE_CACHE_DIR/spm"
  echo "$fw_path"
}

echo "==> 准备本地编译目录: $BUILD_WORK_ROOT (版本 v${VERSION} Build ${BUILD_NUMBER}, 架构 ${ARCH})"
rm -rf "$BUILD_WORK_ROOT"
mkdir -p "$BUILD_WORK_ROOT/src" "$BUILD_WORK_ROOT/icon.iconset" "$OUT_DIR"

rsync -a --exclude '.build' --exclude 'build' --exclude '.git' --exclude '.DS_Store' "$PROJECT_DIR/" "$BUILD_WORK_ROOT/src/"

BIN_PATH=""
SPARKLE_FW_SRC=""
BUILD_LOG="$BUILD_WORK_ROOT/swift-build.log"

echo "==> 执行 Swift Release 编译 (${ARCH})"
if (cd "$BUILD_WORK_ROOT/src" && swift build -c release --product "$EXEC_NAME" --disable-sandbox >"$BUILD_LOG" 2>&1); then
  cat "$BUILD_LOG"
  BIN_PATH="$BUILD_WORK_ROOT/src/.build/release/$EXEC_NAME"
  SPARKLE_FW_SRC="$(find "$BUILD_WORK_ROOT/src/.build" -path '*/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework' -type d | head -n 1 || true)"
  if [[ -z "$SPARKLE_FW_SRC" ]]; then
    SPARKLE_FW_SRC="$(find "$BUILD_WORK_ROOT/src/.build" -name 'Sparkle.framework' -type d | head -n 1 || true)"
  fi
else
  if grep -qE "no member 'swiftLanguageMode'|PackageDescription\.Package\.__allocating_init" "$BUILD_LOG"; then
    echo "==> 检测到本机 CommandLineTools ManifestAPI 旧接口残留，自动切换至等效 swiftc Release 编译链路" >&2
    SPARKLE_FW_SRC="$(ensure_sparkle_framework)"
    FW_PARENT_DIR="$(dirname "$SPARKLE_FW_SRC")"
    SWIFTC_OUT="$BUILD_WORK_ROOT/swiftc-release"
    mkdir -p "$SWIFTC_OUT"
    TARGET="${ARCH}-apple-macosx${PSST_MIN_MACOS}"

    CORE_SRCS=()
    while IFS= read -r f; do CORE_SRCS+=("$f"); done < <(find "$BUILD_WORK_ROOT/src/Sources/PsstCore" -name '*.swift' | sort)

    swiftc -O -swift-version 5 -parse-as-library -emit-module -emit-object \
      -module-name PsstCore -target "$TARGET" \
      -F "$FW_PARENT_DIR" \
      -o "$SWIFTC_OUT/PsstCore.o" \
      -emit-module-path "$SWIFTC_OUT/PsstCore.swiftmodule" \
      -whole-module-optimization \
      "${CORE_SRCS[@]}"

    ar rcs "$SWIFTC_OUT/libPsstCore.a" "$SWIFTC_OUT/PsstCore.o"

    swiftc -O -swift-version 5 -target "$TARGET" \
      -I "$SWIFTC_OUT" -L "$SWIFTC_OUT" -lPsstCore \
      -F "$FW_PARENT_DIR" -framework Sparkle \
      -Xlinker -rpath -Xlinker "@executable_path/../Frameworks" \
      -o "$SWIFTC_OUT/$EXEC_NAME" \
      "$BUILD_WORK_ROOT/src/Sources/Psst/main.swift"

    BIN_PATH="$SWIFTC_OUT/$EXEC_NAME"
  else
    cat "$BUILD_LOG" >&2
    exit 1
  fi
fi

if [[ -z "$BIN_PATH" || ! -f "$BIN_PATH" ]]; then
  echo "ERROR: 未找到编译产物 $BIN_PATH" >&2
  exit 1
fi
if [[ -z "$SPARKLE_FW_SRC" || ! -d "$SPARKLE_FW_SRC" ]]; then
  SPARKLE_FW_SRC="$(ensure_sparkle_framework)"
fi

echo "==> 从透光跃步 10 档高清图标生成无损 Psst.icns"
APPICON_DIR="$ASSET_ROOT/AppIcon.appiconset"
ICONSET="$BUILD_WORK_ROOT/icon.iconset"
if [[ ! -d "$APPICON_DIR" ]]; then
  echo "ERROR: 未找到图标目录 $APPICON_DIR" >&2
  exit 1
fi

cp "$APPICON_DIR/AppIcon-16@1x.png"  "$ICONSET/icon_16x16.png"
cp "$APPICON_DIR/AppIcon-16@2x.png"  "$ICONSET/icon_16x16@2x.png"
cp "$APPICON_DIR/AppIcon-32@1x.png"  "$ICONSET/icon_32x32.png"
cp "$APPICON_DIR/AppIcon-32@2x.png"  "$ICONSET/icon_32x32@2x.png"
cp "$APPICON_DIR/AppIcon-128@1x.png" "$ICONSET/icon_128x128.png"
cp "$APPICON_DIR/AppIcon-128@2x.png" "$ICONSET/icon_128x128@2x.png"
cp "$APPICON_DIR/AppIcon-256@1x.png" "$ICONSET/icon_256x256.png"
cp "$APPICON_DIR/AppIcon-256@2x.png" "$ICONSET/icon_256x256@2x.png"
cp "$APPICON_DIR/AppIcon-512@1x.png" "$ICONSET/icon_512x512.png"
cp "$APPICON_DIR/AppIcon-512@2x.png" "$ICONSET/icon_512x512@2x.png"
iconutil -c icns "$ICONSET" -o "$BUILD_WORK_ROOT/Psst.icns"

echo "==> 组装标准 .app 应用包: $OUT_APP"
STAGE_APP="$BUILD_WORK_ROOT/$APP_NAME.app"
rm -rf "$STAGE_APP"
mkdir -p "$STAGE_APP/Contents/MacOS" "$STAGE_APP/Contents/Resources" "$STAGE_APP/Contents/Frameworks"

cp "$BIN_PATH" "$STAGE_APP/Contents/MacOS/$EXEC_NAME"
chmod +x "$STAGE_APP/Contents/MacOS/$EXEC_NAME"

# 确保主二进制包含 @executable_path/../Frameworks rpath（支持直接加载内嵌 Sparkle.framework）
if ! otool -l "$STAGE_APP/Contents/MacOS/$EXEC_NAME" | grep -q "@executable_path/../Frameworks"; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "$STAGE_APP/Contents/MacOS/$EXEC_NAME"
fi

# 嵌入 Sparkle.framework（严格保留 framework 符号链接结构）
ditto "$SPARKLE_FW_SRC" "$STAGE_APP/Contents/Frameworks/Sparkle.framework"

# 打包图标与菜单栏单色模板图
cp "$BUILD_WORK_ROOT/Psst.icns" "$STAGE_APP/Contents/Resources/Psst.icns"
cp "$ASSET_ROOT/MenuCollapsed.imageset/MenuCollapsed@1x.png" "$STAGE_APP/Contents/Resources/MenuCollapsed.png"
cp "$ASSET_ROOT/MenuCollapsed.imageset/MenuCollapsed@2x.png" "$STAGE_APP/Contents/Resources/MenuCollapsed@2x.png"
cp "$ASSET_ROOT/MenuExpanded.imageset/MenuExpanded@1x.png"   "$STAGE_APP/Contents/Resources/MenuExpanded.png"
cp "$ASSET_ROOT/MenuExpanded.imageset/MenuExpanded@2x.png"   "$STAGE_APP/Contents/Resources/MenuExpanded@2x.png"

# 签名前嵌入 LICENSE 与 NOTICE，确保二进制安装包内随时可查阅许可与第三方声明
for doc in LICENSE NOTICE; do
  if [[ ! -f "$PROJECT_DIR/$doc" ]]; then
    echo "ERROR: 缺少必需许可文件 $PROJECT_DIR/$doc" >&2
    exit 1
  fi
  cp "$PROJECT_DIR/$doc" "$STAGE_APP/Contents/Resources/$doc"
done

cat << PLIST_EOF > "$STAGE_APP/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleExecutable</key>
    <string>$EXEC_NAME</string>
    <key>CFBundleIconFile</key>
    <string>Psst</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>$PSST_MIN_MACOS</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 zalelew. All rights reserved.</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>SUFeedURL</key>
    <string>$FEED_URL</string>
    <key>SUPublicEDKey</key>
    <string>$PUBLIC_ED_KEY</string>
    <key>SUEnableAutomaticChecks</key>
    <true/>
    <key>SUScheduledCheckInterval</key>
    <integer>86400</integer>
    <key>SUVerifyUpdateBeforeExtraction</key>
    <true/>
    <key>SURequireSignedFeed</key>
    <true/>
    <key>SURequireFeedBundleIdentifier</key>
    <true/>
    <key>SUAllowsPackageUpdates</key>
    <false/>
</dict>
</plist>
PLIST_EOF

echo "==> 执行由内而外代码签名与严格校验 (identity=${CODESIGN_ID})"
SIGN_ARGS=(--force --sign "$CODESIGN_ID")
if [[ "$CODESIGN_ID" != "-" ]]; then
  SIGN_ARGS+=(--options runtime --timestamp)
fi

SPARKLE_DEST="$STAGE_APP/Contents/Frameworks/Sparkle.framework"
for nested in \
  "$SPARKLE_DEST/Versions/B/XPCServices/Installer.xpc" \
  "$SPARKLE_DEST/Versions/B/XPCServices/Downloader.xpc" \
  "$SPARKLE_DEST/Versions/B/Autoupdate" \
  "$SPARKLE_DEST/Versions/B/Updater.app" \
  "$SPARKLE_DEST"; do
  if [[ -e "$nested" ]]; then
    codesign "${SIGN_ARGS[@]}" "$nested"
  fi
done

codesign "${SIGN_ARGS[@]}" "$STAGE_APP"
codesign --verify --deep --strict --verbose=2 "$STAGE_APP"

rm -rf "$OUT_APP"
# 保留符号链接并跳过扩展属性，兼容本地 APFS 与 SMB 外置卷
cp -PRX "$STAGE_APP" "$OUT_APP"
codesign --verify --deep --strict --verbose=2 "$OUT_APP"

rm -rf "$BUILD_WORK_ROOT"
echo "==> 构建成功: $OUT_APP (v${VERSION} Build ${BUILD_NUMBER})"

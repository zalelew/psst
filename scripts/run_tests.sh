#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$PROJECT_DIR/version.env"

TEST_ROOT="${PSST_TEST_ROOT:-${HOME}/.cache/psst-test-tmp}"
SPARKLE_CACHE_DIR="${PSST_SPARKLE_CACHE:-${HOME}/.cache/psst-sparkle-${PSST_SPARKLE_VERSION}}"

ensure_sparkle_xcframework() {
  local fw_dir="$SPARKLE_CACHE_DIR/spm/Sparkle.xcframework/macos-arm64_x86_64"
  if [[ -d "$fw_dir/Sparkle.framework" ]]; then
    echo "$fw_dir"
    return 0
  fi
  mkdir -p "$SPARKLE_CACHE_DIR/spm"
  local zip_path="$SPARKLE_CACHE_DIR/Sparkle-for-Swift-Package-Manager.zip"
  local url="https://github.com/sparkle-project/Sparkle/releases/download/${PSST_SPARKLE_VERSION}/Sparkle-for-Swift-Package-Manager.zip"
  curl -sSL "$url" -o "$zip_path"
  local actual_sha
  actual_sha="$(shasum -a 256 "$zip_path" | awk '{print $1}')"
  if [[ "$actual_sha" != "$PSST_SPARKLE_SPM_SHA256" ]]; then
    echo "ERROR: Sparkle SPM zip SHA-256 校验失败: $actual_sha != $PSST_SPARKLE_SPM_SHA256" >&2
    exit 1
  fi
  ditto -x -k "$zip_path" "$SPARKLE_CACHE_DIR/spm"
  echo "$fw_dir"
}

rm -rf "$TEST_ROOT"
mkdir -p "$TEST_ROOT"
rsync -a --exclude '.build' --exclude 'build' --exclude '.git' --exclude '.DS_Store' "$PROJECT_DIR/" "$TEST_ROOT/"

LOG_FILE="$TEST_ROOT/swift-build.log"
if (cd "$TEST_ROOT" && swift build --product PsstTestRunner --disable-sandbox >"$LOG_FILE" 2>&1); then
  cat "$LOG_FILE"
  "$TEST_ROOT/.build/debug/PsstTestRunner"
else
  if grep -qE "no member 'swiftLanguageMode'|PackageDescription\.Package\.__allocating_init" "$LOG_FILE"; then
    echo "==> 检测到本机 CommandLineTools ManifestAPI 旧接口残留，自动切换至等效 swiftc 测试编译链路" >&2
    FW_DIR="$(ensure_sparkle_xcframework)"
    OUT_BIN_DIR="$TEST_ROOT/.swiftc-out"
    mkdir -p "$OUT_BIN_DIR"
    ARCH="$(uname -m)"
    TARGET="${ARCH}-apple-macosx${PSST_MIN_MACOS}"
    CORE_SRCS=()
    while IFS= read -r f; do CORE_SRCS+=("$f"); done < <(find "$TEST_ROOT/Sources/PsstCore" -name '*.swift' | sort)

    swiftc -swift-version 5 -parse-as-library -emit-module -emit-library \
      -module-name PsstCore -target "$TARGET" \
      -F "$FW_DIR" -framework Sparkle \
      -Xlinker -rpath -Xlinker "$FW_DIR" \
      -o "$OUT_BIN_DIR/libPsstCore.dylib" \
      -emit-module-path "$OUT_BIN_DIR/PsstCore.swiftmodule" \
      "${CORE_SRCS[@]}"

    swiftc -swift-version 5 -target "$TARGET" \
      -I "$OUT_BIN_DIR" -L "$OUT_BIN_DIR" -lPsstCore \
      -F "$FW_DIR" -framework Sparkle \
      -Xlinker -rpath -Xlinker "$OUT_BIN_DIR" \
      -Xlinker -rpath -Xlinker "$FW_DIR" \
      -o "$OUT_BIN_DIR/PsstTestRunner" \
      "$TEST_ROOT/Sources/PsstTestRunner/main.swift"

    "$OUT_BIN_DIR/PsstTestRunner"
  else
    cat "$LOG_FILE" >&2
    exit 1
  fi
fi

rm -rf "$TEST_ROOT"

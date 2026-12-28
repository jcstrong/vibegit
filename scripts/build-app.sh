#!/bin/bash
#
# 把 VibeGit（SwiftPM 可执行包）打包成可双击运行的 macOS 应用：dist/VibeGit.app
#
# 用法：
#   scripts/build-app.sh [--staged] [--skip-build]
#
# 选项：
#   --staged      先把源码快照同步到内置盘临时目录再构建。仓库放在外置卷、且终端运行在
#                 DSH 等受限沙箱里时必须使用（沙箱内的构建服务进程无法写外置卷）。
#   --skip-build  跳过 swift build，直接用已有产物重新组装 .app
#
# 可用环境变量覆盖默认值：
#   APP_NAME=VibeGit  BUNDLE_ID=com.vibegit.VibeGit  VIBEGIT_VERSION=0.1.0
#   VIBEGIT_BUILD_NUMBER   构建号，默认取 git 提交数
#   OUTPUT_DIR             输出目录，默认 <仓库>/dist
#   CODESIGN_IDENTITY      签名身份，默认 "-"（ad-hoc：仅本机可直接运行）。分发给他人时用
#                          "Developer ID Application: …" 并配合公证（notarization）
#   BUILD_SYSTEM           传给 swift build --build-system（默认用工具链默认值）
#   SWIFT_BUILD_FLAGS      追加给 swift build 的参数
#
set -euo pipefail

usage() {
  sed -n '3,/^set -euo pipefail/p' "$0" | sed '$d' | sed -e 's/^# \{0,1\}//' -e '/^$/d'
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="${APP_NAME:-VibeGit}"
BUNDLE_ID="${BUNDLE_ID:-com.vibegit.VibeGit}"
VERSION="${VIBEGIT_VERSION:-0.1.0}"
OUTPUT_DIR="${OUTPUT_DIR:-$ROOT/dist}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
CONFIGURATION="${CONFIGURATION:-release}"
PACKAGING_DIR="$ROOT/Packaging"

STAGED=0
SKIP_BUILD=0
for arg in "$@"; do
  case "$arg" in
    --staged) STAGED=1 ;;
    --skip-build) SKIP_BUILD=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数：${arg}（用 --help 查看用法）" >&2; exit 2 ;;
  esac
done

# 构建号：优先取环境变量，其次 git 提交数，不在仓库里则用时间戳
if [ -n "${VIBEGIT_BUILD_NUMBER:-}" ]; then
  BUILD_NUMBER="$VIBEGIT_BUILD_NUMBER"
elif git rev-list --count HEAD >/dev/null 2>&1; then
  BUILD_NUMBER="$(git rev-list --count HEAD)"
else
  BUILD_NUMBER="$(date +%Y%m%d%H%M)"
fi

# 最低系统版本与 Package.swift 的 platforms 保持一致
MIN_OS="$(sed -nE 's/.*\.macOS\(\.v([0-9]+)\).*/\1/p' Package.swift | head -n 1)"
MIN_OS="${MIN_OS:-14}.0"

case "$APP_NAME$BUNDLE_ID$VERSION$BUILD_NUMBER$MIN_OS" in
  *[|\&]*)
    echo "名称 / 版本号里含有 sed 替换不支持的字符（| 或 &）" >&2
    exit 1
    ;;
esac

TMP_ROOT="${TMPDIR:-/tmp}"
TMP_ROOT="${TMP_ROOT%/}"

SWIFT_FLAGS=()
read -r -a SWIFT_FLAGS <<< "${SWIFT_BUILD_FLAGS:-}"
# 在 DSH 等已受限的环境里，SwiftPM 无法再嵌套一层 manifest 沙箱
if ! /usr/bin/sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null; then
  SWIFT_FLAGS+=(--disable-sandbox)
fi
# 同样受限时，clang 默认的模块缓存目录（~/Library/Caches 下）可能不可写，manifest 编译会因此失败
user_cache_dir="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null || true)"
probe="$user_cache_dir.vibegit-write-probe"
if [ -z "${CLANG_MODULE_CACHE_PATH:-}" ] && [ -n "$user_cache_dir" ] && ! touch "$probe" 2>/dev/null; then
  export CLANG_MODULE_CACHE_PATH="$TMP_ROOT/vibegit-clang-module-cache"
  mkdir -p "$CLANG_MODULE_CACHE_PATH"
fi
rm -f "$probe"

# ---- 1. 构建 -----------------------------------------------------------
BUILD_ROOT="$ROOT"
if [ "$STAGED" -eq 1 ]; then
  STAGE_DIR="${STAGE_DIR:-$TMP_ROOT/vibegit-app-stage}"
  case "$STAGE_DIR" in
    /*/*/*) ;;
    *) echo "STAGE_DIR 必须是至少三层的绝对路径：$STAGE_DIR" >&2; exit 2 ;;
  esac
  BUILD_ROOT="$STAGE_DIR"
  mkdir -p "$STAGE_DIR"
  # 只清理暂存目录里的旧源码，防止已在仓库中删除的文件残留参与编译
  rm -rf "${STAGE_DIR:?}/Sources" "${STAGE_DIR:?}/Tests"
  tar -C "$ROOT" -cf - \
      --exclude=./.build --exclude=./.build/* \
      --exclude=./.git --exclude=./.git/* \
      --exclude=./.swiftpm --exclude=./.swiftpm/* \
      --exclude=./.idea --exclude=./.idea/* \
      --exclude=./dist --exclude=./dist/* \
      . | tar -C "$STAGE_DIR" -xf -
  # 复用仓库里已下载的依赖镜像，免去重新克隆
  if [ -d "$ROOT/.build/repositories" ]; then
    mkdir -p "$STAGE_DIR/.build/repositories"
    for mirror in "$ROOT"/.build/repositories/*/; do
      [ -d "$mirror" ] || continue
      ln -sfn "${mirror%/}" "$STAGE_DIR/.build/repositories/$(basename "$mirror")"
    done
  fi
fi

if [ "$SKIP_BUILD" -eq 0 ]; then
  build_args=(build -c "$CONFIGURATION" --product "$APP_NAME")
  if [ -n "${BUILD_SYSTEM:-}" ]; then
    build_args+=(--build-system "$BUILD_SYSTEM")
  fi
  (cd "$BUILD_ROOT" && swift "${build_args[@]}" ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"})
fi

BIN_DIR="$(cd "$BUILD_ROOT" && swift build -c "$CONFIGURATION" --show-bin-path ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"})"
EXECUTABLE="$BIN_DIR/$APP_NAME"
if [ ! -x "$EXECUTABLE" ]; then
  echo "找不到可执行文件：$EXECUTABLE" >&2
  exit 1
fi

# ---- 2. 组装 .app ------------------------------------------------------
case "$OUTPUT_DIR" in
  /*) ;;
  *) OUTPUT_DIR="$ROOT/$OUTPUT_DIR" ;;
esac
APP="$OUTPUT_DIR/$APP_NAME.app"
case "$APP" in
  /*/*.app) ;;
  *) echo "拒绝输出到可疑路径：$APP" >&2; exit 2 ;;
esac

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
ditto "$EXECUTABLE" "$APP/Contents/MacOS/$APP_NAME"

# SwiftPM 资源包（Package.swift 声明 resources 后会生成 *_*.bundle）；Bundle.module 要求它们位于 Resources/
for bundle in "$BIN_DIR"/*.bundle; do
  if [ -d "$bundle" ]; then
    ditto "$bundle" "$APP/Contents/Resources/"
  fi
done

sed \
  -e "s|__EXECUTABLE_NAME__|$APP_NAME|g" \
  -e "s|__APP_NAME__|$APP_NAME|g" \
  -e "s|__BUNDLE_IDENTIFIER__|$BUNDLE_ID|g" \
  -e "s|__VERSION__|$VERSION|g" \
  -e "s|__BUILD_VERSION__|$BUILD_NUMBER|g" \
  -e "s|__MINIMUM_SYSTEM_VERSION__|$MIN_OS|g" \
  "$PACKAGING_DIR/Info.plist" > "$APP/Contents/Info.plist"

if [ -f "$PACKAGING_DIR/AppIcon.icns" ]; then
  ditto "$PACKAGING_DIR/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

# ---- 3. 签名与校验 -----------------------------------------------------
sign_args=(--force --sign "$CODESIGN_IDENTITY")
if [ "$CODESIGN_IDENTITY" = "-" ]; then
  sign_args+=(--timestamp=none)
else
  sign_args+=(--options runtime --timestamp)
fi
codesign "${sign_args[@]}" "$APP"

plutil -lint "$APP/Contents/Info.plist" >/dev/null
codesign --verify --strict --verbose=2 "$APP" 2>&1 | sed 's/^/  /'

echo
echo "已生成 $APP"
echo "  版本 ${VERSION}（构建 ${BUILD_NUMBER}）｜Bundle ID ${BUNDLE_ID}｜最低 macOS ${MIN_OS}｜大小 $(du -sh "$APP" | cut -f1)"
echo "  签名：$CODESIGN_IDENTITY"
if [ "$CODESIGN_IDENTITY" = "-" ]; then
  echo "  提示：ad-hoc 签名只能在本机直接运行；要分发给他人，需用 Developer ID 签名并公证。"
fi
echo "  安装：cp -R \"$APP\" /Applications/    运行：open \"$APP\""

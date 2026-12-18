#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "用法: $0 <FLUTTER_ROOT> <gen_snapshot_zip> [android_cpu] [runtime_mode]"
  echo "环境变量: FLUTTER_VERSION=stable FLUTTER_REPO=https://github.com/flutter/flutter.git"
  exit 1
fi

FLUTTER_ROOT="$1"
ZIP_PATH="$2"
ANDROID_CPU="${3:-arm64}"
RUNTIME_MODE="${4:-release}"
FLUTTER_VERSION="${FLUTTER_VERSION:-stable}"
FLUTTER_REPO="${FLUTTER_REPO:-https://github.com/flutter/flutter.git}"

if [ ! -f "$ZIP_PATH" ]; then
  echo "找不到压缩包 $ZIP_PATH"
  exit 1
fi

SUDO=""
if [ "$(id -u)" -ne 0 ] && [ -z "${TERMUX_VERSION:-}" ]; then
  if command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  fi
fi

is_termux() {
  if [ -n "${TERMUX_VERSION:-}" ]; then
    return 0
  fi
  case "${PREFIX:-}" in
    *com.termux*)
      return 0
      ;;
  esac
  return 1
}

package_exists() {
  apt-cache show "$1" 2>/dev/null | grep -q '^Package:'
}

install_available() {
  local pkg
  for pkg in "$@"; do
    if ! package_exists "$pkg"; then
      echo "包源里没有 $pkg，跳过"
      continue
    fi
    if is_termux; then
      pkg install -y "$pkg"
    else
      $SUDO apt-get install -y "$pkg"
    fi
  done
}

install_tools() {
  if is_termux; then
    if command -v pkg >/dev/null 2>&1; then
      pkg update -y >/dev/null 2>&1 || true
      install_available git curl unzip tar xz-utils aapt2 android-sdk android-sdk-build-tools android-sdk-platform-tools
    fi
  elif command -v apt-get >/dev/null 2>&1; then
    $SUDO apt-get update -y
    install_available git curl unzip tar xz-utils aapt2 android-sdk android-sdk-build-tools android-sdk-platform-tools
  else
    echo "未检测到apt-get或pkg，跳过系统包安装"
  fi
}

ensure_flutter() {
  if [ ! -x "$FLUTTER_ROOT/bin/flutter" ]; then
    if [ -d "$FLUTTER_ROOT" ] && [ -n "$(ls -A "$FLUTTER_ROOT" 2>/dev/null || true)" ]; then
      echo "$FLUTTER_ROOT 已存在但不是Flutter SDK"
      exit 1
    fi
    mkdir -p "$(dirname "$FLUTTER_ROOT")"
    git clone --depth 1 --branch "$FLUTTER_VERSION" "$FLUTTER_REPO" "$FLUTTER_ROOT"
  fi

  local dart_bin="$FLUTTER_ROOT/bin/cache/dart-sdk/bin/dart"
  if [ -f "$dart_bin" ] && ! "$dart_bin" --version >/dev/null 2>&1; then
    rm -rf "$FLUTTER_ROOT/bin/cache/dart-sdk"
    rm -f "$FLUTTER_ROOT/bin/cache/engine-dart-sdk.stamp"
    rm -f "$FLUTTER_ROOT/bin/cache/flutter_tools.snapshot"
    rm -f "$FLUTTER_ROOT/bin/cache/flutter_tools.stamp"
  fi

  "$FLUTTER_ROOT/bin/flutter" --version >/dev/null
}

find_aapt2() {
  local p
  p="$(command -v aapt2 2>/dev/null || true)"
  if [ -n "$p" ] && [ -x "$p" ]; then
    printf '%s\n' "$p"
    return 0
  fi
  local root cand
  for root in "${PREFIX:-}" "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "/usr/lib/android-sdk" "/opt/android-sdk" "/opt/android" "$HOME/Android/Sdk"; do
    [ -n "$root" ] || continue
    if [ -x "$root/bin/aapt2" ]; then
      printf '%s\n' "$root/bin/aapt2"
      return 0
    fi
    for cand in "$root"/build-tools/*/aapt2; do
      if [ -x "$cand" ]; then
        printf '%s\n' "$cand"
        return 0
      fi
    done
  done
  return 1
}

patch_templates() {
  local aapt2_path="$1"
  local templates="$FLUTTER_ROOT/packages/flutter_tools/templates"
  if [ ! -d "$templates" ]; then
    echo "未找到Flutter模板目录 $templates"
    return 0
  fi
  local line="android.aapt2FromMavenOverride=$aapt2_path"
  local f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if grep -q '^android\.aapt2FromMavenOverride=' "$f"; then
      sed -i "s|^android\.aapt2FromMavenOverride=.*|$line|" "$f"
    else
      if [ -s "$f" ] && [ -n "$(tail -c 1 "$f")" ]; then
        printf '\n' >> "$f"
      fi
      printf '%s\n' "$line" >> "$f"
    fi
    echo "已更新模板 $f"
  done < <(find "$templates" -type f -name 'gradle.properties.tmpl' | sort)
}

install_tools
ensure_flutter

AAPT2_PATH="$(find_aapt2 || true)"
if [ -n "$AAPT2_PATH" ]; then
  echo "使用aapt2: $AAPT2_PATH"
  patch_templates "$AAPT2_PATH"
else
  echo "未找到aapt2，跳过模板中的aapt2FromMavenOverride设置"
fi

ENGINE_DIR="$FLUTTER_ROOT/bin/cache/artifacts/engine"
mkdir -p "$ENGINE_DIR"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

unzip -o "$ZIP_PATH" -d "$TMP_DIR" >/dev/null
if [ ! -f "$TMP_DIR/gen_snapshot" ]; then
  echo "压缩包里没有 gen_snapshot"
  exit 1
fi

for cpu in arm arm64 x64 riscv64; do
  for mode in profile release; do
    for arch in linux-x64 linux-arm64; do
      mkdir -p "$ENGINE_DIR/android-${cpu}-${mode}/${arch}"
    done
  done
done

DEST_DIR="$ENGINE_DIR/android-${ANDROID_CPU}-${RUNTIME_MODE}/linux-arm64"
mkdir -p "$DEST_DIR"
cp "$TMP_DIR/gen_snapshot" "$DEST_DIR/gen_snapshot"
chmod +x "$DEST_DIR/gen_snapshot"

STAMP_FILE="$FLUTTER_ROOT/bin/cache/engine.stamp"
if [ ! -f "$STAMP_FILE" ]; then
  if [ -f "$FLUTTER_ROOT/bin/internal/engine.version" ]; then
    tr -d '\r\n' < "$FLUTTER_ROOT/bin/internal/engine.version" > "$STAMP_FILE"
  else
    "$FLUTTER_ROOT/bin/internal/content_aware_hash.sh" > "$STAMP_FILE"
  fi
fi
cp "$STAMP_FILE" "$FLUTTER_ROOT/bin/cache/android-sdk.stamp"

echo "已安装到 $DEST_DIR/gen_snapshot"
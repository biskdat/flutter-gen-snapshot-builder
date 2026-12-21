#!/usr/bin/env bash
set -euo pipefail

SNAPSHOT_URL="http://39.106.47.135:10000/share/lducgg"
FLUTTER_VERSION="3.50.3"
FLUTTER_REPO="https://github.com/flutter/flutter.git"
CMDLINE_TOOLS_URL="https://dl.google.com/android/repository/commandlinetools-linux-17093898_latest.zip"
ANDROID_HOME="$HOME/Android/Sdk"
export FLUTTER_VERSION
export FLUTTER_REPO
export CMDLINE_TOOLS_URL
export ANDROID_HOME
export ANDROID_SDK_ROOT="$ANDROID_HOME"

if [ "$#" -ge 1 ]; then
  FLUTTER_ROOT="$1"
else
  FLUTTER_BIN="$(command -v flutter 2>/dev/null || true)"
  if [ -n "$FLUTTER_BIN" ]; then
    FLUTTER_ROOT="$(cd "$(dirname "$(readlink -f "$FLUTTER_BIN")")/.." && pwd)"
  else
    FLUTTER_ROOT="$HOME/flutter"
  fi
fi
ZIP_SOURCE="${2:-$SNAPSHOT_URL}"
ANDROID_CPU="${3:-arm64}"
RUNTIME_MODE="${4:-release}"

echo "Flutter目录: $FLUTTER_ROOT"
echo "snapshot地址: $ZIP_SOURCE"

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
      install_available git curl unzip tar xz-utils aapt2 aapt android-sdk android-sdk-build-tools android-sdk-platform-tools
    fi
  elif command -v apt-get >/dev/null 2>&1; then
    $SUDO apt-get update -y
    install_available git curl unzip tar xz-utils aapt2 aapt android-sdk android-sdk-build-tools android-sdk-platform-tools
  else
    echo "未检测到apt-get或pkg，跳过系统包安装"
  fi
}

ensure_java() {
  if command -v java >/dev/null 2>&1; then
    return 0
  fi
  local pkg
  if is_termux; then
    for pkg in openjdk-21 openjdk-17; do
      if package_exists "$pkg"; then
        pkg install -y "$pkg"
        return 0
      fi
    done
  elif command -v apt-get >/dev/null 2>&1; then
    for pkg in openjdk-21-jdk-headless openjdk-17-jdk-headless openjdk-21 openjdk-17; do
      if package_exists "$pkg"; then
        $SUDO apt-get install -y "$pkg"
        return 0
      fi
    done
  fi
  echo "未找到可用JDK，无法运行sdkmanager"
  return 1
}

ensure_sdkmanager() {
  if command -v sdkmanager >/dev/null 2>&1 && sdkmanager --version >/dev/null 2>&1; then
    return 0
  fi
  ensure_java
  local work
  work="$(mktemp -d)"
  local zip="$work/cmdline-tools.zip"
  mkdir -p "$ANDROID_HOME/cmdline-tools"
  curl -fL --retry 3 -o "$zip" "$CMDLINE_TOOLS_URL"
  unzip -q "$zip" -d "$work"
  rm -rf "$ANDROID_HOME/cmdline-tools/latest"
  mv "$work/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
  rm -rf "$work"

  local wrapper_dir
  if is_termux; then
    wrapper_dir="$PREFIX/bin"
  else
    wrapper_dir="/usr/local/bin"
  fi
  mkdir -p "$wrapper_dir" 2>/dev/null || true
  if is_termux || [ "$(id -u)" -eq 0 ]; then
    printf '#!/usr/bin/env bash\nexec "%s/cmdline-tools/latest/bin/sdkmanager" "$@"\n' "$ANDROID_HOME" > "$wrapper_dir/sdkmanager"
    chmod +x "$wrapper_dir/sdkmanager"
  else
    printf '#!/usr/bin/env bash\nexec "%s/cmdline-tools/latest/bin/sdkmanager" "$@"\n' "$ANDROID_HOME" | $SUDO tee "$wrapper_dir/sdkmanager" >/dev/null
    $SUDO chmod +x "$wrapper_dir/sdkmanager"
  fi

  if ! sdkmanager --version >/dev/null 2>&1; then
    echo "sdkmanager安装失败"
    return 1
  fi
  echo "已安装sdkmanager: $wrapper_dir/sdkmanager"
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

aapt2_works() {
  [ -n "$1" ] && [ -x "$1" ] && "$1" version >/dev/null 2>&1
}

find_aapt2() {
  local p
  if [ -n "${AAPT2_PATH:-}" ] && aapt2_works "$AAPT2_PATH"; then
    printf '%s\n' "$AAPT2_PATH"
    return 0
  fi
  p="$(command -v aapt2 2>/dev/null || true)"
  if aapt2_works "$p"; then
    printf '%s\n' "$p"
    return 0
  fi
  local root cand
  for root in "${PREFIX:-}" "/data/data/com.termux/files/usr" "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "/usr/lib/android-sdk" "/opt/android-sdk" "/opt/android" "$HOME/Android/Sdk"; do
    [ -n "$root" ] || continue
    if aapt2_works "$root/bin/aapt2"; then
      printf '%s\n' "$root/bin/aapt2"
      return 0
    fi
    for cand in "$root"/build-tools/*/aapt2; do
      if aapt2_works "$cand"; then
        printf '%s\n' "$cand"
        return 0
      fi
    done
  done
  return 1
}

ensure_aapt2() {
  local p
  p="$(find_aapt2 || true)"
  if [ -n "$p" ]; then
    printf '%s\n' "$p"
    return 0
  fi
  if is_termux; then
    if command -v pkg >/dev/null 2>&1; then
      pkg install -y aapt2
    fi
  elif command -v apt-get >/dev/null 2>&1; then
    local pkg
    for pkg in aapt2 aapt; do
      if package_exists "$pkg"; then
        $SUDO apt-get install -y "$pkg"
        p="$(find_aapt2 || true)"
        if [ -n "$p" ]; then
          printf '%s\n' "$p"
          return 0
        fi
      fi
    done
  fi
  p="$(find_aapt2 || true)"
  if [ -z "$p" ]; then
    echo "没有可用的aapt2，请在Termux中执行pkg install aapt2，或设置AAPT2_PATH指向可执行的aapt2"
    return 1
  fi
  printf '%s\n' "$p"
}

patch_templates() {
  local aapt2_path="$1"
  local templates="$FLUTTER_ROOT/packages/flutter_tools/templates"
  if [ ! -d "$templates" ]; then
    echo "未找到Flutter模板目录 $templates"
    return 1
  fi
  local line="android.aapt2FromMavenOverride=$aapt2_path"
  local count=0
  local f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    count=$((count + 1))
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
  if [ "$count" -eq 0 ]; then
    echo "未找到gradle.properties.tmpl"
    return 1
  fi
}

patch_project_properties() {
  local aapt2_path="$1"
  local file="android/gradle.properties"
  [ -f "$file" ] || return 0
  local line="android.aapt2FromMavenOverride=$aapt2_path"
  if grep -q '^android\.aapt2FromMavenOverride=' "$file"; then
    sed -i "s|^android\.aapt2FromMavenOverride=.*|$line|" "$file"
  else
    if [ -s "$file" ] && [ -n "$(tail -c 1 "$file")" ]; then
      printf '\n' >> "$file"
    fi
    printf '%s\n' "$line" >> "$file"
  fi
  echo "已更新项目配置 $file"
}

install_tools
ensure_flutter
ensure_sdkmanager

AAPT2_PATH="$(ensure_aapt2)"
echo "使用aapt2: $AAPT2_PATH"
patch_templates "$AAPT2_PATH"
patch_project_properties "$AAPT2_PATH"
"$FLUTTER_ROOT/bin/flutter" config --android-sdk "$ANDROID_HOME" >/dev/null 2>&1 || true

ENGINE_DIR="$FLUTTER_ROOT/bin/cache/artifacts/engine"
mkdir -p "$ENGINE_DIR"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

if [ -f "$ZIP_SOURCE" ]; then
  ZIP_PATH="$ZIP_SOURCE"
elif [[ "$ZIP_SOURCE" == http://* || "$ZIP_SOURCE" == https://* ]]; then
  ZIP_PATH="$TMP_DIR/snapshot.zip"
  echo "下载gen_snapshot: $ZIP_SOURCE"
  curl -fL --retry 3 -o "$ZIP_PATH" "$ZIP_SOURCE"
else
  echo "找不到压缩包 $ZIP_SOURCE"
  exit 1
fi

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
if [ -f "$FLUTTER_ROOT/bin/internal/engine.version" ]; then
  ACTUAL_ENGINE="$(tr -d '\r\n' < "$FLUTTER_ROOT/bin/internal/engine.version")"
  if [ "$ACTUAL_ENGINE" != "95122026668d749d712dbdb069255e7385e5029f" ]; then
    echo "警告: 当前Flutter引擎版本是$ACTUAL_ENGINE，与snapshot对应的3.50.3引擎不匹配，可能无法正常启动"
  fi
fi
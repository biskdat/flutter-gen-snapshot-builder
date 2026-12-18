#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "用法: $0 <FLUTTER_ROOT> <gen_snapshot_zip> [android_cpu] [runtime_mode]"
  exit 1
fi

FLUTTER_ROOT="$1"
ZIP_PATH="$2"
ANDROID_CPU="${3:-arm64}"
RUNTIME_MODE="${4:-release}"

ENGINE_DIR="$FLUTTER_ROOT/bin/cache/artifacts/engine"
if [ ! -d "$ENGINE_DIR" ]; then
  echo "找不到 $ENGINE_DIR"
  exit 1
fi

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
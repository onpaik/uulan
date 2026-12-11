#!/usr/bin/env bash
# 交叉编译 uulan-mobile-ffi 为 HarmonyOS NEXT (arm64-v8a) 静态库，并拷贝头文件到 mobile/ohos
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/target}"
cd "$ROOT"

export PATH="$HOME/.cargo/bin:$PATH"

NDK_DIR="${OHOS_NDK_HOME:-}"
if [[ -z "$NDK_DIR" ]]; then
  for cand in \
    "/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native" \
    "$HOME/huawei/command-line-tools/sdk/default/openharmony/native"; do
    if [[ -d "$cand/llvm/bin" ]]; then
      NDK_DIR="$cand"
      break
    fi
  done
fi

if [[ -z "$NDK_DIR" || ! -d "$NDK_DIR/llvm/bin" ]]; then
  echo "未找到 HarmonyOS NDK，请设置 OHOS_NDK_HOME 或安装 DevEco Studio / Command Line Tools" >&2
  exit 1
fi

LLVM="$NDK_DIR/llvm/bin"
export CC_aarch64_unknown_linux_ohos="$LLVM/aarch64-unknown-linux-ohos-clang"
export CXX_aarch64_unknown_linux_ohos="$LLVM/aarch64-unknown-linux-ohos-clang++"
export AR_aarch64_unknown_linux_ohos="$LLVM/llvm-ar"
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER="$CC_aarch64_unknown_linux_ohos"

echo "==> 编译 uulan-mobile-ffi (aarch64-unknown-linux-ohos)..."
cargo rustc --release -p uulan-mobile-ffi --lib --target aarch64-unknown-linux-ohos --crate-type staticlib --target-dir "$TARGET_DIR"

SRC_LIB="$TARGET_DIR/aarch64-unknown-linux-ohos/release/libuulan_mobile.a"
SRC_INC="$ROOT/crates/mobile-ffi/include/uulan_mobile.h"
OUT_LIB="$ROOT/mobile/ohos/entry/src/main/cpp/prebuilt/arm64-v8a"
OUT_INC="$ROOT/mobile/ohos/entry/src/main/cpp/include"
mkdir -p "$OUT_LIB" "$OUT_INC"

if [[ ! -f "$SRC_LIB" ]]; then
  echo "未找到源静态库：$SRC_LIB" >&2
  exit 1
fi
if [[ ! -f "$SRC_INC" ]]; then
  echo "未找到源头文件：$SRC_INC" >&2
  exit 1
fi

TMP_LIB="$OUT_LIB/libuulan_mobile.a.tmp.$$"
TMP_INC="$OUT_INC/uulan_mobile.h.tmp.$$"
trap 'rm -f "$TMP_LIB" "$TMP_INC"' EXIT

cp -f "$SRC_LIB" "$TMP_LIB"
cp -f "$SRC_INC" "$TMP_INC"
mv -f "$TMP_LIB" "$OUT_LIB/libuulan_mobile.a"
mv -f "$TMP_INC" "$OUT_INC/uulan_mobile.h"

ls -lh "$OUT_LIB/libuulan_mobile.a" "$OUT_INC/uulan_mobile.h"
echo "==> HarmonyOS Rust FFI 构建完成。"

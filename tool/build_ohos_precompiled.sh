#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${OHOS_SDK_HOME:?Set OHOS_SDK_HOME to the pinned OpenHarmony SDK}"
native="$OHOS_SDK_HOME/native"
export CC_aarch64_unknown_linux_ohos="$native/llvm/bin/clang"
export CXX_aarch64_unknown_linux_ohos="$native/llvm/bin/clang++"
export AR_aarch64_unknown_linux_ohos="$native/llvm/bin/llvm-ar"
export CFLAGS_aarch64_unknown_linux_ohos="--target=aarch64-linux-ohos --sysroot=$native/sysroot"
export CXXFLAGS_aarch64_unknown_linux_ohos="$CFLAGS_aarch64_unknown_linux_ohos"
export LIBCLANG_PATH="$native/llvm/lib"
resource_dir="$("$CC_aarch64_unknown_linux_ohos" -print-resource-dir)"
export BINDGEN_EXTRA_CLANG_ARGS="$CFLAGS_aarch64_unknown_linux_ohos -resource-dir=$resource_dir -isystem $native/sysroot/usr/include -isystem $native/sysroot/usr/include/aarch64-linux-ohos"
export CARGO_TARGET_DIR="$PWD/build/rust-ohos"
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER="$CC_aarch64_unknown_linux_ohos"
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_RUSTFLAGS="-C link-arg=--target=aarch64-linux-ohos -C link-arg=--sysroot=$native/sysroot"
cargo build --manifest-path libfjs/Cargo.toml --release --locked --target aarch64-unknown-linux-ohos
mkdir -p build/generation-ohos
cp "$CARGO_TARGET_DIR/aarch64-unknown-linux-ohos/release/libfjs.so" build/generation-ohos/aarch64-unknown-linux-ohos_libfjs.so

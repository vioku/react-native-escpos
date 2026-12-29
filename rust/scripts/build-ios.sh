#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUST_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${RUST_DIR}/.." && pwd)"

# Prefer rustup shims over standalone Homebrew rust if present.
for rustup_bin in "/opt/homebrew/opt/rustup/bin" "/usr/local/opt/rustup/bin" "${HOME}/.cargo/bin"; do
  if [ -x "${rustup_bin}/cargo" ] && [ -x "${rustup_bin}/rustup" ]; then
    export PATH="${rustup_bin}:${PATH}"
    break
  fi
done

export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-15.1}"

TARGETS=(
  "aarch64-apple-ios"
  "aarch64-apple-ios-sim"
  "x86_64-apple-ios"
)

echo "Building escpos-ffi staticlib for iOS (IPHONEOS_DEPLOYMENT_TARGET=${IPHONEOS_DEPLOYMENT_TARGET})..."
echo "Using cargo: $(command -v cargo) ($(cargo --version))"

if command -v rustup >/dev/null 2>&1; then
  INSTALLED_TARGETS="$(rustup target list --installed)"
  for target in "${TARGETS[@]}"; do
    if ! grep -qx "${target}" <<< "${INSTALLED_TARGETS}"; then
      echo "Missing Rust target '${target}'. Run: rustup target add ${target}" >&2
      exit 1
    fi
  done
fi

pushd "${RUST_DIR}" >/dev/null
for target in "${TARGETS[@]}"; do
  echo "==> cargo rustc --package escpos-ffi --release --target ${target} --lib --crate-type staticlib"
  cargo rustc --package escpos-ffi --release --target "${target}" --lib --crate-type staticlib
done
popd >/dev/null

DEVICE_LIB="${RUST_DIR}/target/aarch64-apple-ios/release/libescpos_ffi.a"
SIM_ARM64_LIB="${RUST_DIR}/target/aarch64-apple-ios-sim/release/libescpos_ffi.a"
SIM_X64_LIB="${RUST_DIR}/target/x86_64-apple-ios/release/libescpos_ffi.a"
HEADER_FILE="${RUST_DIR}/crates/escpos-ffi/include/escpos.h"

STAGING_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGING_DIR}"' EXIT

# Relink each single-arch archive into a single relocatable Mach-O object that:
#  1. Pulls only referenced members from the Rust archive (drops unused compiler_builtins/bitcode)
#  2. Exports only `_escpos_*` and `_tsc_*` symbols (iOS equivalent of Android's exports.map)
#  3. Strips debug info inside `ld -r -S` (avoids external `strip` breaking local EH personality refs)
optimize_staticlib() {
  local input_a="$1"
  local arch="$2"
  local output_a="$3"
  local work_dir
  work_dir="$(mktemp -d "${STAGING_DIR}/opt.${arch}.XXXXXX")"

  local main_objs=()
  while IFS= read -r member; do
    [ -n "${member}" ] && main_objs+=("${member}")
  done < <(ar t "${input_a}" | grep '^escpos_ffi.*\.rcgu\.o$')

  if [ "${#main_objs[@]}" -eq 0 ]; then
    echo "ERROR: Could not locate escpos_ffi object member inside ${input_a}" >&2
    exit 1
  fi

  pushd "${work_dir}" >/dev/null
  ar x "${input_a}" "${main_objs[@]}"
  xcrun ld -r -S -arch "${arch}" \
    -exported_symbol '_escpos_*' \
    -exported_symbol '_tsc_*' \
    "${main_objs[@]}" "${input_a}" \
    -o merged.o
  xcrun libtool -static -o "${output_a}" merged.o
  popd >/dev/null
}

mkdir -p "${STAGING_DIR}/device" "${STAGING_DIR}/sim" "${STAGING_DIR}/headers"
cp "${HEADER_FILE}" "${STAGING_DIR}/headers/escpos.h"

echo "==> Optimizing static archives (symbol hiding + dead-member & debug strip)"
optimize_staticlib "${DEVICE_LIB}" "arm64" "${STAGING_DIR}/device/libescpos_ffi.a"
optimize_staticlib "${SIM_ARM64_LIB}" "arm64" "${STAGING_DIR}/sim/libescpos_ffi_arm64.a"
optimize_staticlib "${SIM_X64_LIB}" "x86_64" "${STAGING_DIR}/sim/libescpos_ffi_x86_64.a"

echo "==> Creating universal iOS Simulator static library (arm64 + x86_64)"
lipo -create \
  "${STAGING_DIR}/sim/libescpos_ffi_arm64.a" \
  "${STAGING_DIR}/sim/libescpos_ffi_x86_64.a" \
  -output "${STAGING_DIR}/sim/libescpos_ffi.a"

OUT_DIR="${REPO_ROOT}/ios/Frameworks"
XCFRAMEWORK_PATH="${OUT_DIR}/EscposFfi.xcframework"
mkdir -p "${OUT_DIR}"
rm -rf "${XCFRAMEWORK_PATH}"

echo "==> Packaging ${XCFRAMEWORK_PATH}"
xcodebuild -create-xcframework \
  -library "${STAGING_DIR}/device/libescpos_ffi.a" -headers "${STAGING_DIR}/headers" \
  -library "${STAGING_DIR}/sim/libescpos_ffi.a" -headers "${STAGING_DIR}/headers" \
  -output "${XCFRAMEWORK_PATH}"

echo "==> Verifying C ABI symbol parity with include/escpos.h (per-architecture)"
HEADER_SYMS="$(grep -Eo '(escpos|tsc)_[a-z0-9_]+[[:space:]]*\(' "${HEADER_FILE}" | sed 's/[[:space:]]*($//' | sort -u)"
if [ -z "${HEADER_SYMS}" ]; then
  echo "ERROR: Failed to parse any C ABI function declarations from ${HEADER_FILE}" >&2
  exit 1
fi

verify_slice_symbols() {
  local lib="$1"
  local arch="$2"
  local lib_syms
  lib_syms="$(nm -arch "${arch}" -gUj "${lib}" | grep '^_' | sed 's/^_//' | sort -u)"

  # 1. Every symbol declared in escpos.h must be exported by this slice.
  while IFS= read -r sym; do
    [ -z "${sym}" ] && continue
    if ! grep -qx "${sym}" <<< "${lib_syms}"; then
      echo "ERROR: Header symbol '${sym}' missing from ${lib} (${arch})" >&2
      exit 1
    fi
  done <<< "${HEADER_SYMS}"

  # 2. Every exported global symbol in this slice must be declared in escpos.h.
  while IFS= read -r sym; do
    [ -z "${sym}" ] && continue
    if ! grep -qx "${sym}" <<< "${HEADER_SYMS}"; then
      echo "ERROR: Unexpected exported symbol '${sym}' in ${lib} (${arch}, not in escpos.h)" >&2
      exit 1
    fi
  done <<< "${lib_syms}"
}

verify_slice_symbols "${XCFRAMEWORK_PATH}/ios-arm64/libescpos_ffi.a" "arm64"
verify_slice_symbols "${XCFRAMEWORK_PATH}/ios-arm64_x86_64-simulator/libescpos_ffi.a" "arm64"
verify_slice_symbols "${XCFRAMEWORK_PATH}/ios-arm64_x86_64-simulator/libescpos_ffi.a" "x86_64"

du -sh "${XCFRAMEWORK_PATH}" "${XCFRAMEWORK_PATH}"/ios-*
echo "Done! Built ${XCFRAMEWORK_PATH}"

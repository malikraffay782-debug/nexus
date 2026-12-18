#!/usr/bin/env bash
set -euo pipefail

# Usage:
#   TARGET_TAG=bootstrap-2025.01.01 EXPECTED_SHA256=<64 hex chars> \
#     bash scripts/fetch-runtime.sh aarch64
#
# EXPECTED_SHA256 is mandatory and enforced (fail closed). A bootstrap that
# cannot be verified is never written to the assets directory, because the
# runtime it contains is executed inside the app.

ARCH="${1:-aarch64}"
ASSETS_DIR="studio/android/app/src/main/assets/bootstrap"
JNI_DIR="studio/android/app/src/main/jniLibs/arm64-v8a"
EXPECTED_SHA256="${EXPECTED_SHA256:-}"

if [ -z "${TARGET_TAG:-}" ]; then
  echo "ERROR: TARGET_TAG must be set for reproducible builds." >&2
  echo "Example:" >&2
  echo "  TARGET_TAG=\$(curl -fsSL https://api.github.com/repos/termux/termux-packages/releases/latest | python3 -c 'import json,sys; print(json.load(sys.stdin)[\"tag_name\"])')" >&2
  echo "  TARGET_TAG=\$TARGET_TAG EXPECTED_SHA256=<64 hex chars> bash scripts/fetch-runtime.sh aarch64" >&2
  exit 1
fi

EXPECTED_SHA256="$(printf '%s' "$EXPECTED_SHA256" | tr 'A-F' 'a-f')"
if [ -z "$EXPECTED_SHA256" ]; then
  echo "ERROR: EXPECTED_SHA256 must be set — refusing to fetch an unverified runtime." >&2
  echo "  TARGET_TAG=$TARGET_TAG EXPECTED_SHA256=<64 hex chars> bash scripts/fetch-runtime.sh $ARCH" >&2
  exit 1
fi
if ! printf '%s' "$EXPECTED_SHA256" | grep -Eq '^[0-9a-f]{64}$'; then
  echo "ERROR: EXPECTED_SHA256 must be 64 hex characters (got '${EXPECTED_SHA256}')." >&2
  exit 1
fi

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    return 127
  fi
}

if ! sha256_of /dev/null >/dev/null 2>&1; then
  echo "ERROR: no sha256 tool (sha256sum/shasum) available — cannot verify, refusing to continue." >&2
  exit 1
fi

echo "==> Using tag: $TARGET_TAG (arch=$ARCH)"

BOOTSTRAP_URL="https://github.com/termux/termux-packages/releases/download/${TARGET_TAG}/bootstrap-${ARCH}.zip"
OUT_FILE="${ASSETS_DIR}/bootstrap-${ARCH}.zip"

mkdir -p "$ASSETS_DIR" "$JNI_DIR"

echo "Downloading: $BOOTSTRAP_URL"
if ! curl -fsSL --fail -o "$OUT_FILE" "$BOOTSTRAP_URL"; then
  rm -f "$OUT_FILE"
  echo "ERROR: download failed: $BOOTSTRAP_URL" >&2
  exit 1
fi

echo "Verifying SHA-256..."
ACTUAL_SHA256="$(sha256_of "$OUT_FILE")"
if [ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]; then
  echo "ERROR: SHA-256 mismatch for $OUT_FILE" >&2
  echo "  expected: $EXPECTED_SHA256" >&2
  echo "  actual:   $ACTUAL_SHA256" >&2
  rm -f "$OUT_FILE"
  exit 1
fi
echo "✓ Checksum OK"

echo "✓ Bootstrap saved to: $OUT_FILE"
echo "Next: copy libproot.so + libproot-loader.so into $JNI_DIR/"

#!/usr/bin/env bash
# Prepare Termux bootstrap asset + Android-legal jniLibs for Nexus Studio.
#
# Uses ahmed-alnassif proot builds: Termux proot source + statically linked
# talloc. That combination is required on modern Android:
#   - Termux patches handle zygote seccomp (chmod/chdir/execve ENOSYS)
#   - Static talloc avoids the dynamic libtalloc SIGSEGV on Vivo/MTK
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck source=scripts/https_download.sh
source "$ROOT/scripts/https_download.sh"

TAG="${TARGET_TAG:-bootstrap-2026.11.01-r1+apt.android-7}"
ASSETS="studio/android/app/src/main/assets/bootstrap"
JNI="studio/android/app/src/main/jniLibs/arm64-v8a"

BOOTSTRAP_SHA="${BOOTSTRAP_SHA:-5a1429b6c68ee3bdc17b5fd6e47ba42933ec924cd7283fe74992574e1d5badae}"
PROOT_REL="${PROOT_REL:-v26.10.08-a179d3e}"
PROOT_URL="${PROOT_URL:-https://github.com/ahmed-alnassif/proot/releases/download/${PROOT_REL}/proot-aarch64.zip}"
PROOT_SHA="${PROOT_SHA:-d621d71fb68bf07accbada37ffc4208cf4a963eed70916ee68f848cbd9555cc3}"
BOOTSTRAP_SHA="$(printf '%s' "$BOOTSTRAP_SHA" | tr 'A-F' 'a-f')"
PROOT_SHA="$(printf '%s' "$PROOT_SHA" | tr 'A-F' 'a-f')"
for expected_hash in "$BOOTSTRAP_SHA" "$PROOT_SHA"; do
  if ! [[ "$expected_hash" =~ ^[0-9a-f]{64}$ ]]; then
    echo "ERROR: bootstrap/proot SHA-256 must be 64 hexadecimal characters." >&2
    exit 1
  fi
done

if ! [[ "$TAG" =~ ^[A-Za-z0-9._+-]+$ ]] || ! [[ "$PROOT_REL" =~ ^[A-Za-z0-9._+-]+$ ]]; then
  echo "ERROR: TARGET_TAG/PROOT_REL contain unsafe URL characters." >&2
  exit 1
fi
case "$PROOT_URL" in
  https://*) ;;
  *) echo "ERROR: PROOT_URL must use HTTPS." >&2; exit 1 ;;
esac

verify_sha() {
  local file="$1" expect="$2"
  local got
  got="$(sha256sum "$file" | awk '{print $1}')"
  if [ "$got" != "$expect" ]; then
    echo "SHA256 mismatch for $file" >&2
    echo "  expected: $expect" >&2
    echo "  got:      $got" >&2
    return 1
  fi
  echo "OK sha256 $(basename "$file")"
}

echo "==> Nexus runtime prepare (bootstrap=$TAG proot=$PROOT_REL)"
mkdir -p "$ASSETS" "$JNI"

# Fresh jniLibs: keep only README (docs), remove previous .so so stale ELF never ships
find "$JNI" -type f \( -name '*.so' -o -name '*.so.*' \) -delete

echo "==> Download Termux bootstrap (rootfs)"
BOOTSTRAP_OUT="$ASSETS/bootstrap-aarch64.zip"
BOOTSTRAP_PART="${BOOTSTRAP_OUT}.part"
trap 'rm -f -- "$BOOTSTRAP_PART"' EXIT
if ! https_download_part \
  "https://github.com/termux/termux-packages/releases/download/${TAG}/bootstrap-aarch64.zip" \
  "$BOOTSTRAP_PART"; then
  exit 1
fi
if ! verify_sha "$BOOTSTRAP_PART" "$BOOTSTRAP_SHA"; then
  rm -f -- "$BOOTSTRAP_PART"
  exit 1
fi
mv -f -- "$BOOTSTRAP_PART" "$BOOTSTRAP_OUT"
trap - EXIT

echo "==> Download Termux-based static proot (ahmed-alnassif)"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT
cd "$WORKDIR"
if ! https_download_part "$PROOT_URL" proot-aarch64.zip.part; then
  exit 1
fi
if ! verify_sha proot-aarch64.zip.part "$PROOT_SHA"; then
  exit 1
fi
mv -f -- proot-aarch64.zip.part proot-aarch64.zip
unzip -o proot-aarch64.zip
test -f proot
test -f loader

echo "==> Install Android-legal jni names (lib*.so only)"
cp -f proot  "$ROOT/$JNI/libproot.so"
cp -f loader "$ROOT/$JNI/libproot-loader.so"
if [ -f loader-m32 ]; then
  cp -f loader-m32 "$ROOT/$JNI/libproot-loader32.so"
fi
chmod 755 "$ROOT/$JNI"/libproot*.so

echo "==> Verify proot has no libtalloc dependency"
if ! command -v patchelf >/dev/null 2>&1; then
  # Do not silently download a build tool from the host's configurable apt
  # sources. Prepare patchelf separately from a trusted HTTPS source.
  echo "ERROR: patchelf is required; install it from a trusted HTTPS source first." >&2
  exit 1
fi
NEEDED="$(patchelf --print-needed "$ROOT/$JNI/libproot.so" 2>/dev/null || true)"
echo "NEEDED: ${NEEDED:-(none)}"
if echo "$NEEDED" | grep -qi talloc; then
  echo "ERROR: proot unexpectedly needs talloc — wrong binary?" >&2
  exit 1
fi
RPATH="$(patchelf --print-rpath "$ROOT/$JNI/libproot.so" 2>/dev/null || true)"
echo "RPATH: ${RPATH:-(empty)}"
if echo "$RPATH" | grep -q '/data/data/com.termux'; then
  echo "ERROR: Termux absolute RUNPATH present" >&2
  exit 1
fi

echo "==> Final jniLibs"
ls -lh "$ROOT/$JNI"
echo "==> Runtime prepare done (Termux-proot + static talloc)"

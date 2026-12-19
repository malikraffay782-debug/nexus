#!/usr/bin/env bash
# Post-download guard tests for scripts/ci-prepare-runtime.sh.
#
# ci-prepare-runtime.sh cds into the repository root that CONTAINS the
# script, so running the real script in-place would mutate this checkout.
# Every case therefore copies the script (and its sourced
# https_download.sh) into a sandbox fake-ROOT and runs it there with:
#   * a restricted PATH shim (deterministic on any host; patchelf is only
#     linked in for the cases that need it),
#   * a fake `curl` that replays queued body files (bootstrap zip bytes
#     and a real proot zip containing proot+loader),
#   * BOOTSTRAP_SHA/PROOT_SHA pinned to the sha256 of those bodies (or to
#     a wrong value for the mismatch cases).
#
# Covered: bootstrap verify_sha mismatch, proot verify_sha mismatch,
# missing patchelf, talloc dependency, Termux absolute RUNPATH, and the
# full success path. The pre-network guards are covered by
# ci-prepare.test.sh; the transport by https_download.test.sh.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }

REPO_STATUS_BEFORE="$(git -C "$ROOT" status --porcelain)"

# --- fixtures: body files for the fake curl -------------------------------
BODY_BOOT="$WORK/body-boot"
printf 'FAKE-BOOTSTRAP-BODY-NEXUS' > "$BODY_BOOT"
BOOT_SHA="$(sha256sum "$BODY_BOOT" | awk '{print $1}')"

mkdir -p "$WORK/prootsrc"
printf '#!/bin/sh\necho fake-proot\n' > "$WORK/prootsrc/proot"
printf '#!/bin/sh\necho fake-loader\n' > "$WORK/prootsrc/loader"
BODY_PROOT="$WORK/body-proot.zip"
(cd "$WORK/prootsrc" && zip -q "$BODY_PROOT" proot loader)
PROOT_SHA="$(sha256sum "$BODY_PROOT" | awk '{print $1}')"

# --- fake curl ------------------------------------------------------------
FAKEBIN="$WORK/fakebin"
mkdir -p "$FAKEBIN"
FAKE_CURL_QUEUE="$WORK/curl.queue"
cat > "$FAKEBIN/curl" <<'FAKE'
#!/bin/bash
set -uo pipefail
out=""
while [ $# -gt 0 ]; do
  case "$1" in
    --output) out="$2"; shift 2 ;;
    *) shift ;;
  esac
done
line="$(head -n 1 "$FAKE_CURL_QUEUE" 2>/dev/null || true)"
if [ -z "$line" ]; then
  echo "fake-curl: scenario queue empty" >&2
  exit 7
fi
tail -n +2 "$FAKE_CURL_QUEUE" > "$FAKE_CURL_QUEUE.tmp" && mv "$FAKE_CURL_QUEUE.tmp" "$FAKE_CURL_QUEUE"
case "$line" in
  FAIL*)
    echo "fake-curl: simulated transport failure" >&2
    exit 22
    ;;
esac
body="${line#OK }"
cp "$body" "$out"
printf '200\n'
exit 0
FAKE
chmod +x "$FAKEBIN/curl"

# Fake patchelf: answers --print-needed / --print-rpath from env.
cat > "$FAKEBIN/patchelf" <<'PE'
#!/bin/bash
case "$1" in
  --print-needed) printf '%s\n' "${FAKE_PATCHELF_NEEDED-}" ;;
  --print-rpath)  printf '%s\n' "${FAKE_PATCHELF_RPATH-}" ;;
  *) exit 1 ;;
esac
PE
chmod +x "$FAKEBIN/patchelf"

# --- PATH shims -----------------------------------------------------------
# Everything the script needs, symlinked explicitly, EXCEPT patchelf.
SHIM_BASE="$WORK/shim-base"
mkdir -p "$SHIM_BASE"
for tool in dirname tr sha256sum awk mktemp rm find cp chmod unzip grep ls mv basename head tail mkdir curl; do
  p="$(command -v "$tool")" || { echo "missing tool: $tool" >&2; exit 1; }
  ln -sf "$p" "$SHIM_BASE/$tool"
done
ln -sf "$FAKEBIN/curl" "$SHIM_BASE/curl"

# Same shim plus fake patchelf.
SHIM_PE="$WORK/shim-pe"
cp -r "$SHIM_BASE" "$SHIM_PE"
ln -sf "$FAKEBIN/patchelf" "$SHIM_PE/patchelf"

# --- harness --------------------------------------------------------------
FAKEROOT="$WORK/fakeroot"
LAST="$WORK/last.out"

setup_fakeroot() {
  rm -rf "$FAKEROOT"
  mkdir -p "$FAKEROOT/scripts"
  cp "$ROOT/scripts/ci-prepare-runtime.sh" "$ROOT/scripts/https_download.sh" "$FAKEROOT/scripts/"
}

reset_queue() { : > "$FAKE_CURL_QUEUE"; }
queue_ok() { printf 'OK %s\n' "$1" >> "$FAKE_CURL_QUEUE"; }

# run_prepare SHIMDIR ENV=VALUE... — runs the sandboxed script.
run_prepare() {
  local shim="$1"
  shift
  (
    export PATH="$shim" FAKE_CURL_QUEUE="$FAKE_CURL_QUEUE"
    for kv in "$@"; do export "$kv"; done
    /bin/bash "$FAKEROOT/scripts/ci-prepare-runtime.sh"
  ) > "$LAST" 2>&1
}

expect_rc()      { local n="$1" got="$2"; [ "$got" -eq 0 ] && pass "$n" || fail "$n (rc=$got want=0) :: $(cat "$LAST")"; }
expect_rc_not0() { local n="$1" got="$2"; [ "$got" -ne 0 ] && pass "$n" || fail "$n (rc=0, expected failure) :: $(cat "$LAST")"; }
expect_msg()     { local n="$1" m="$2"; grep -qiF -- "$m" "$LAST" && pass "$n" || fail "$n (missing '$m') :: $(cat "$LAST")"; }
expect_exists()  { local n="$1" f="$2"; [ -e "$f" ] && pass "$n" || fail "$n (missing: $f)"; }
expect_absent()  { local n="$1" f="$2"; [ ! -e "$f" ] && pass "$n" || fail "$n (should not exist: $f)"; }

ASSETS_ZIP="$FAKEROOT/studio/android/app/src/main/assets/bootstrap/bootstrap-aarch64.zip"
JNI_DIR="$FAKEROOT/studio/android/app/src/main/jniLibs/arm64-v8a"

# --- 1. bootstrap verify_sha mismatch -------------------------------------
echo "== suite: post-download guards =="
setup_fakeroot
reset_queue
queue_ok "$BODY_BOOT"
run_prepare "$SHIM_BASE" "BOOTSTRAP_SHA=$(printf '0%.0s' {1..64})"; rc=$?
expect_rc_not0 "reject bootstrap SHA-256 mismatch" "$rc"
expect_msg    "reject bootstrap SHA-256 mismatch (message)" "SHA256 mismatch"
expect_absent "reject bootstrap SHA-256 mismatch (zip never installed)" "$ASSETS_ZIP"
expect_absent "reject bootstrap SHA-256 mismatch (part removed)" "${ASSETS_ZIP}.part"

# --- 2. proot verify_sha mismatch (bootstrap already accepted) ------------
setup_fakeroot
reset_queue
queue_ok "$BODY_BOOT"
queue_ok "$BODY_PROOT"
run_prepare "$SHIM_BASE" "BOOTSTRAP_SHA=$BOOT_SHA" "PROOT_SHA=$(printf '0%.0s' {1..64})"; rc=$?
expect_rc_not0 "reject proot SHA-256 mismatch" "$rc"
expect_msg    "reject proot SHA-256 mismatch (message)" "SHA256 mismatch"
expect_exists "reject proot SHA-256 mismatch (bootstrap already installed)" "$ASSETS_ZIP"
expect_absent "reject proot SHA-256 mismatch (no jniLibs installed)" "$JNI_DIR/libproot.so"

# --- 3. missing patchelf (fail closed, no silent download of a tool) ------
setup_fakeroot
reset_queue
queue_ok "$BODY_BOOT"
queue_ok "$BODY_PROOT"
run_prepare "$SHIM_BASE" "BOOTSTRAP_SHA=$BOOT_SHA" "PROOT_SHA=$PROOT_SHA"; rc=$?
expect_rc_not0 "reject missing patchelf" "$rc"
expect_msg    "reject missing patchelf (message)" "patchelf is required"
expect_exists "reject missing patchelf (flow reached jniLibs install)" "$JNI_DIR/libproot.so"

# --- 4. proot unexpectedly needs talloc -----------------------------------
setup_fakeroot
reset_queue
queue_ok "$BODY_BOOT"
queue_ok "$BODY_PROOT"
run_prepare "$SHIM_PE" "BOOTSTRAP_SHA=$BOOT_SHA" "PROOT_SHA=$PROOT_SHA" \
  "FAKE_PATCHELF_NEEDED=libtalloc.so.2"; rc=$?
expect_rc_not0 "reject talloc dependency" "$rc"
expect_msg    "reject talloc dependency (message)" "unexpectedly needs talloc"

# --- 5. Termux absolute RUNPATH -------------------------------------------
setup_fakeroot
reset_queue
queue_ok "$BODY_BOOT"
queue_ok "$BODY_PROOT"
run_prepare "$SHIM_PE" "BOOTSTRAP_SHA=$BOOT_SHA" "PROOT_SHA=$PROOT_SHA" \
  "FAKE_PATCHELF_NEEDED=" "FAKE_PATCHELF_RPATH=/data/data/com.termux/files/usr/lib"; rc=$?
expect_rc_not0 "reject Termux absolute RUNPATH" "$rc"
expect_msg    "reject Termux absolute RUNPATH (message)" "Termux absolute RUNPATH present"

# --- 6. full success path -------------------------------------------------
setup_fakeroot
reset_queue
queue_ok "$BODY_BOOT"
queue_ok "$BODY_PROOT"
run_prepare "$SHIM_PE" "BOOTSTRAP_SHA=$BOOT_SHA" "PROOT_SHA=$PROOT_SHA" \
  "FAKE_PATCHELF_NEEDED=" "FAKE_PATCHELF_RPATH=/opt/fake/lib"; rc=$?
expect_rc   "accept clean install path" "$rc"
expect_msg  "accept clean install path (message)" "Runtime prepare done"
expect_exists "accept clean install path (libproot.so)" "$JNI_DIR/libproot.so"
expect_exists "accept clean install path (libproot-loader.so)" "$JNI_DIR/libproot-loader.so"
expect_exists "accept clean install path (bootstrap zip)" "$ASSETS_ZIP"

# --- repository must never have been touched ------------------------------
REPO_STATUS_AFTER="$(git -C "$ROOT" status --porcelain)"
if [ "$REPO_STATUS_BEFORE" = "$REPO_STATUS_AFTER" ]; then
  pass "real repository untouched by all cases"
else
  fail "real repository changed: before=[$REPO_STATUS_BEFORE] after=[$REPO_STATUS_AFTER]"
fi

echo
echo "ci-prepare-download tests: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
[ "$PASS" -gt 0 ] || { echo "ERROR: no test executed" >&2; exit 1; }
exit 0

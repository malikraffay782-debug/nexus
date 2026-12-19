#!/usr/bin/env bash
# Tests for the authenticated Packages-index chain:
#   * fixture pair self-consistency (signed InRelease entry == fixture bytes)
#   * scripts/fetch-packages.sh — input rejection, missing-signed-entry
#     refusal, download/size/hash failure paths (fake curl), atomic
#     verified-output behaviour
#   * optional live end-to-end run (LIVE=1) against the real mirror
#
# The fetch script runs from a sandbox copy so a missing-keyring case
# cannot succeed against the committed file, and all network I/O is
# replaced by a fake curl replaying queued body files in order
# (InRelease first, then the index).
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
KEYRING="$ROOT/scripts/termux-signing-key.gpg"
INRELEASE_FIXTURE="$ROOT/scripts/tests/fixtures/termux-InRelease-2026-12-19"
PACKAGES_FIXTURE="$ROOT/scripts/tests/fixtures/termux-Packages-aarch64.gz-2026-12-19"
SIGNED_PATH="main/binary-aarch64/Packages.gz"

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }

command -v gpg >/dev/null 2>&1 || { echo "ERROR: gpg required for this suite" >&2; exit 1; }
command -v sha256sum >/dev/null 2>&1 || { echo "ERROR: sha256sum required" >&2; exit 1; }

# --- 1. fixture pair self-consistency --------------------------------------
echo "== suite: fixture pair =="
[ -f "$INRELEASE_FIXTURE" ] && [ -s "$INRELEASE_FIXTURE" ] \
  && pass "InRelease fixture present" || fail "InRelease fixture missing"
[ -f "$PACKAGES_FIXTURE" ] && [ -s "$PACKAGES_FIXTURE" ] \
  && pass "Packages fixture present" || fail "Packages fixture missing"

# The signed SHA256 section must list exactly one entry for the fixture path.
SIGNED_ENTRY="$(awk -v p="$SIGNED_PATH" '
  NF == 3 && $1 ~ /^[0-9a-f]{64}$/ && $2 ~ /^[0-9]+$/ && $3 == p { print $1, $2 }
' "$INRELEASE_FIXTURE")"
if [ "$(awk 'END { print NR }' <<< "$SIGNED_ENTRY")" = "1" ]; then
  pass "signed InRelease lists exactly one entry for $SIGNED_PATH"
else
  fail "signed entry missing/ambiguous for $SIGNED_PATH :: '$SIGNED_ENTRY'"
fi
SIGNED_HASH="${SIGNED_ENTRY%% *}"
SIGNED_SIZE="${SIGNED_ENTRY##* }"
GOT_HASH="$(sha256sum "$PACKAGES_FIXTURE" | awk '{ print $1 }')"
GOT_SIZE="$(stat -c%s "$PACKAGES_FIXTURE")"
[ "$GOT_HASH" = "$SIGNED_HASH" ] \
  && pass "Packages fixture SHA256 matches the signed hash" \
  || fail "fixture hash $GOT_HASH != signed $SIGNED_HASH"
[ "$GOT_SIZE" = "$SIGNED_SIZE" ] \
  && pass "Packages fixture size matches the signed size ($SIGNED_SIZE)" \
  || fail "fixture size $GOT_SIZE != signed $SIGNED_SIZE"

# --- sandbox + fake curl for fetch-packages.sh -----------------------------
SB="$WORK/sb"
FAKEBIN="$WORK/fakebin"
mkdir -p "$SB/scripts" "$FAKEBIN"
cp "$ROOT/scripts/fetch-packages.sh" "$ROOT/scripts/fetch-inrelease.sh" \
   "$ROOT/scripts/https_download.sh" "$ROOT/scripts/verify-repo-signature.sh" \
   "$SB/scripts/"
cp "$KEYRING" "$SB/scripts/termux-signing-key.gpg"
chmod +x "$SB/scripts/fetch-packages.sh" "$SB/scripts/fetch-inrelease.sh" \
         "$SB/scripts/verify-repo-signature.sh"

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
[ -n "$line" ] || { echo "fake-curl: queue empty" >&2; exit 7; }
tail -n +2 "$FAKE_CURL_QUEUE" > "$FAKE_CURL_QUEUE.tmp" && mv "$FAKE_CURL_QUEUE.tmp" "$FAKE_CURL_QUEUE"
case "$line" in
  FAIL*) echo "fake-curl: simulated failure" >&2; exit 22 ;;
esac
cp "${line#OK }" "$out"
printf '200\n'
exit 0
FAKE
chmod +x "$FAKEBIN/curl"

SHIM="$WORK/shim"
mkdir -p "$SHIM"
# Tool set needed by fetch-packages.sh, fetch-inrelease.sh,
# https_download.sh and verify-repo-signature.sh under a restricted PATH.
for tool in bash dirname mktemp rm grep mv mkdir cp head tail curl \
            awk stat sha256sum sed cmp; do
  p="$(command -v "$tool")" || { echo "missing tool: $tool" >&2; exit 1; }
  ln -sf "$p" "$SHIM/$tool"
done
ln -sf "$FAKEBIN/curl" "$SHIM/curl"
for tool in gpgv gpg; do
  p="$(command -v "$tool" 2>/dev/null || true)"
  [ -n "$p" ] && ln -sf "$p" "$SHIM/$tool"
done
[ -e "$SHIM/gpg" ] || [ -e "$SHIM/gpgv" ] || { echo "gpgv/gpg required" >&2; exit 1; }

LAST="$WORK/last.out"
# run_chain [env VAR=VAL ...] [args...] — runs sandboxed fetch-packages.sh.
run_chain() {
  ( export PATH="$SHIM" FAKE_CURL_QUEUE="$FAKE_CURL_QUEUE"
    /bin/bash "$SB/scripts/fetch-packages.sh" "$@" ) > "$LAST" 2>&1
}
reset_queue() { : > "$FAKE_CURL_QUEUE"; }
queue_ok() { printf 'OK %s\n' "$1" >> "$FAKE_CURL_QUEUE"; }
queue_both() { queue_ok "$1"; queue_ok "$2"; }

expect_rc()      { local n="$1" want="$2" got="$3"; [ "$got" -eq "$want" ] && pass "$n" || fail "$n (rc=$got want=$want) :: $(cat "$LAST")"; }
expect_rc_not0() { local n="$1" got="$2"; [ "$got" -ne 0 ] && pass "$n" || fail "$n (rc=0, expected failure) :: $(cat "$LAST")"; }
expect_msg()     { local n="$1" m="$2"; grep -qiF -- "$m" "$LAST" && pass "$n" || fail "$n (missing '$m') :: $(cat "$LAST")"; }

# --- 2. input rejection (no download) --------------------------------------
echo "== suite: fetch-packages input rejection =="
reset_queue
run_chain "http://packages-cf.termux.dev/apt/termux-main"; rc=$?
expect_rc   "reject cleartext base URL (rc=2)" 2 "$rc"
expect_msg "reject cleartext base URL (message)" "must be HTTPS"

reset_queue
run_chain "https://packages-cf.termux.dev/apt/termux main"; rc=$?
expect_rc   "reject base URL with whitespace (rc=2)" 2 "$rc"
expect_msg "reject base URL with whitespace (message)" "whitespace or control"

reset_queue
export ARCH='../../etc'
run_chain; rc=$?
unset ARCH
expect_rc   "reject ARCH with slashes (rc=2)" 2 "$rc"
expect_msg "reject ARCH with slashes (message)" "ARCH must be a plain path segment"

reset_queue
export INDEX='a/b'
run_chain; rc=$?
unset INDEX
expect_rc   "reject INDEX with slashes (rc=2)" 2 "$rc"
expect_msg "reject INDEX with slashes (message)" "INDEX must be a plain path segment"

# Sandbox without the pinned keyring: must fail before any download.
SB_NOKEY="$WORK/sb-nokey"
mkdir -p "$SB_NOKEY/scripts"
cp "$ROOT/scripts/fetch-packages.sh" "$ROOT/scripts/fetch-inrelease.sh" \
   "$ROOT/scripts/https_download.sh" "$ROOT/scripts/verify-repo-signature.sh" \
   "$SB_NOKEY/scripts/"
chmod +x "$SB_NOKEY/scripts/fetch-packages.sh" "$SB_NOKEY/scripts/fetch-inrelease.sh" \
         "$SB_NOKEY/scripts/verify-repo-signature.sh"
reset_queue
( export PATH="$SHIM" FAKE_CURL_QUEUE="$FAKE_CURL_QUEUE"
  /bin/bash "$SB_NOKEY/scripts/fetch-packages.sh" ) > "$LAST" 2>&1; rc=$?
expect_rc   "reject missing pinned keyring (rc=2)" 2 "$rc"
expect_msg "reject missing pinned keyring (message)" "pinned keyring missing"

# --- 3. authenticated-entry refusals (InRelease verifies, path unsigned) ---
echo "== suite: signed-entry refusals =="
# ARCH not published in the repo: InRelease verifies, but the signed
# SHA256 section has no entry for it — refuse before downloading.
reset_queue
queue_ok "$INRELEASE_FIXTURE"
export ARCH=riscv64
run_chain; rc=$?
unset ARCH
expect_rc   "reject ARCH absent from signed index (rc=4)" 4 "$rc"
expect_msg "reject ARCH absent from signed index (message)" "not listed in signed InRelease"

reset_queue
queue_ok "$INRELEASE_FIXTURE"
# Packages.xz is not published by this repo — absent from the signed list.
export INDEX=Packages.xz
run_chain; rc=$?
unset INDEX
expect_rc   "reject INDEX absent from signed index (rc=4)" 4 "$rc"
expect_msg "reject INDEX absent from signed index (message)" "not listed in signed InRelease"

# --- 4. fetch failures, tampering, success (fake curl) ---------------------
echo "== suite: fetch-packages chain =="
# InRelease download failure.
reset_queue
printf 'FAIL\n' >> "$FAKE_CURL_QUEUE"
run_chain; rc=$?
expect_rc_not0 "reject InRelease download failure (rc!=0)" "$rc"
expect_msg    "reject InRelease download failure (message)" "could not obtain a verified InRelease"

# Index download failure (InRelease OK, then curl dies).
reset_queue
queue_ok "$INRELEASE_FIXTURE"
printf 'FAIL\n' >> "$FAKE_CURL_QUEUE"
run_chain; rc=$?
expect_rc   "reject index download failure (rc=4)" 4 "$rc"
expect_msg "reject index download failure (message)" "download failed"

# Empty index response.
reset_queue
queue_ok "$INRELEASE_FIXTURE"
: > "$WORK/empty-body"
queue_ok "$WORK/empty-body"
run_chain; rc=$?
expect_rc   "reject empty index response (rc=4)" 4 "$rc"
expect_msg "reject empty index response (message)" "empty Packages response"

# Tampered InRelease (signature must fail before any index fetch).
reset_queue
sed 's/^Suite:/Xuite:/' "$INRELEASE_FIXTURE" > "$WORK/tampered-inrelease"
queue_ok "$WORK/tampered-inrelease"
run_chain; rc=$?
expect_rc_not0 "reject tampered InRelease (rc!=0)" "$rc"
expect_msg    "reject tampered InRelease (message)" "could not obtain a verified InRelease"

# Index bytes that do not match the signed SHA256 (same size, one byte
# flipped) — the exact mirror-attack this chain exists to stop.
reset_queue
queue_ok "$INRELEASE_FIXTURE"
cp "$PACKAGES_FIXTURE" "$WORK/tampered-pkg"
printf 'X' | dd of="$WORK/tampered-pkg" bs=1 seek=500 conv=notrunc 2>/dev/null
queue_ok "$WORK/tampered-pkg"
run_chain; rc=$?
expect_rc   "reject index hash mismatch (rc=4)" 4 "$rc"
expect_msg "reject index hash mismatch (message)" "SHA256 mismatch"

# Existing OUTPUT must remain untouched when the chain fails.
reset_queue
SENTINEL="$WORK/existing-out"
printf 'sentinel-do-not-clobber\n' > "$SENTINEL"
queue_ok "$INRELEASE_FIXTURE"
queue_ok "$WORK/tampered-pkg"
run_chain "https://packages-cf.termux.dev/apt/termux-main" "$SENTINEL"; rc=$?
expect_rc_not0 "failed chain exits non-zero (rc!=0)" "$rc"
if [ "$(cat "$SENTINEL")" = "sentinel-do-not-clobber" ]; then
  pass "existing OUTPUT untouched on failed chain"
else
  fail "existing OUTPUT was modified on failed chain"
fi

# Full offline success: both fixtures served in order; output must be the
# exact signed bytes, written only after the full chain passes.
reset_queue
queue_both "$INRELEASE_FIXTURE" "$PACKAGES_FIXTURE"
run_chain "https://packages-cf.termux.dev/apt/termux-main" "$WORK/verified-pkg"; rc=$?
expect_rc   "accept verified chain with OUTPUT (rc=0)" 0 "$rc"
expect_msg "accept verified chain with OUTPUT (message)" "verified index saved to"
if cmp -s "$PACKAGES_FIXTURE" "$WORK/verified-pkg"; then
  pass "output bytes identical to signed fixture"
else
  fail "output differs from signed fixture"
fi

# Check-only mode (no OUTPUT) must also run the full chain.
reset_queue
queue_both "$INRELEASE_FIXTURE" "$PACKAGES_FIXTURE"
run_chain; rc=$?
expect_rc   "accept check-only mode (rc=0)" 0 "$rc"
expect_msg "accept check-only mode (message)" "check-only"

# --- 5. live end-to-end (opt-in) -------------------------------------------
if [ "${LIVE:-0}" = "1" ]; then
  echo "== suite: live chain (LIVE=1) =="
  # Real network path: default PATH (real curl), no fake shim.
  ( /bin/bash "$ROOT/scripts/fetch-packages.sh" \
      https://packages-cf.termux.dev/apt/termux-main "$WORK/live-pkg" ) > "$LAST" 2>&1
  rc=$?
  expect_rc   "live fetch+verify chain against real mirror (rc=0)" 0 "$rc"
  expect_msg "live fetch+verify chain against real mirror (message)" "verified index saved to"
  LIVE_SIZE="$(stat -c%s "$WORK/live-pkg" 2>/dev/null || echo 0)"
  [ "$LIVE_SIZE" -gt 0 ] && pass "live output is non-empty ($LIVE_SIZE bytes)" \
    || fail "live output missing or empty"
else
  echo "== suite: live chain skipped (set LIVE=1 to enable) =="
fi

echo
echo "packages-chain tests: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
[ "$PASS" -gt 0 ] || { echo "ERROR: no test executed" >&2; exit 1; }
exit 0

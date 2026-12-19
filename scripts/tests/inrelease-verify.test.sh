#!/usr/bin/env bash
# Tests for the InRelease verification wiring:
#   * scripts/termux-signing-key.gpg — pinned-key fingerprint contract
#   * offline fixture verification (real signature, real key, no network)
#   * scripts/fetch-inrelease.sh — input rejection, download/verification
#     failure paths (fake curl), atomic verified-output behaviour
#   * optional live end-to-end run (LIVE=1) against the real mirror
#
# The fetch script is executed from a sandbox copy so a missing-keyring
# case cannot accidentally succeed against the committed file, and all
# network I/O is replaced by a fake curl replaying queued body files.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
KEYRING="$ROOT/scripts/termux-signing-key.gpg"
FIXTURE="$ROOT/scripts/tests/fixtures/termux-InRelease-2026-12-19"
EXPECTED_FPR="CC72CF8BA7DBFA0182877D045A897D96E57CF20C"

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }

# --- 1. pinned keyring contract -------------------------------------------
echo "== suite: pinned keyring =="
if ! command -v gpg >/dev/null 2>&1; then
  echo "ERROR: gpg required for this suite" >&2
  exit 1
fi
[ -f "$KEYRING" ] && [ -s "$KEYRING" ] && pass "keyring file present and non-empty" \
  || fail "keyring file missing or empty: $KEYRING"
KEYS="$(gpg --show-keys --with-colons "$KEYRING" 2>/dev/null)"
PUB_COUNT="$(printf '%s\n' "$KEYS" | grep -c '^pub:' || true)"
if [ "$PUB_COUNT" = "1" ]; then
  pass "keyring contains exactly one key"
else
  fail "keyring contains $PUB_COUNT keys (want exactly 1 — adding keys must be deliberate)"
fi
FPR="$(printf '%s\n' "$KEYS" | awk -F: '/^fpr:/{print $10; exit}')"
if [ "$FPR" = "$EXPECTED_FPR" ]; then
  pass "key fingerprint is $EXPECTED_FPR"
else
  fail "key fingerprint is '$FPR', want '$EXPECTED_FPR'"
fi

# --- 2. offline fixture verification --------------------------------------
echo "== suite: offline fixture =="
[ -f "$FIXTURE" ] && [ -s "$FIXTURE" ] && pass "fixture present and non-empty" \
  || fail "fixture missing: $FIXTURE"
grep -q 'BEGIN PGP SIGNED MESSAGE' "$FIXTURE" && pass "fixture is clearsigned InRelease" \
  || fail "fixture is not clearsigned"

OUT="$(bash "$ROOT/scripts/verify-repo-signature.sh" --keyring "$KEYRING" --inrelease "$FIXTURE" 2>&1)"
rc=$?
[ "$rc" -eq 0 ] && pass "fixture verifies with pinned key (rc=0)" \
  || fail "fixture verification failed rc=$rc :: $OUT"
printf '%s' "$OUT" | grep -qF 'GOODSIG+VALIDSIG' && pass "verifier reports GOODSIG+VALIDSIG" \
  || fail "verifier output missing GOODSIG+VALIDSIG :: $OUT"

# Tampered copy must fail. NOTE: the tamper must land INSIDE the signed
# body — gpg ignores data appended after the signature armor.
sed 's/^Suite:/Xuite:/' "$FIXTURE" > "$WORK/tampered"
OUT="$(bash "$ROOT/scripts/verify-repo-signature.sh" --keyring "$KEYRING" --inrelease "$WORK/tampered" 2>&1)"
rc=$?
[ "$rc" -eq 4 ] && pass "tampered fixture rejected (rc=4)" \
  || fail "tampered fixture rc=$rc want=4 :: $OUT"

# Empty keyring must fail before any tool runs.
: > "$WORK/empty.gpg"
OUT="$(bash "$ROOT/scripts/verify-repo-signature.sh" --keyring "$WORK/empty.gpg" --inrelease "$FIXTURE" 2>&1)"
rc=$?
[ "$rc" -eq 2 ] && pass "empty keyring rejected (rc=2)" \
  || fail "empty keyring rc=$rc want=2 :: $OUT"

# --- sandbox + fake curl for fetch-inrelease.sh ---------------------------
SB="$WORK/sb"
FAKEBIN="$WORK/fakebin"
mkdir -p "$SB/scripts" "$FAKEBIN"
cp "$ROOT/scripts/fetch-inrelease.sh" "$ROOT/scripts/https_download.sh" \
   "$ROOT/scripts/verify-repo-signature.sh" "$SB/scripts/"
cp "$KEYRING" "$SB/scripts/termux-signing-key.gpg"
chmod +x "$SB/scripts/fetch-inrelease.sh" "$SB/scripts/verify-repo-signature.sh"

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
for tool in bash dirname mktemp rm grep mv mkdir cp head tail curl; do
  p="$(command -v "$tool")" || { echo "missing tool: $tool" >&2; exit 1; }
  ln -sf "$p" "$SHIM/$tool"
done
ln -sf "$FAKEBIN/curl" "$SHIM/curl"
# The verifier needs gpgv or gpg inside the sandboxed PATH (link whichever
# the host provides; verify-repo-signature.sh prefers gpgv).
for tool in gpgv gpg; do
  p="$(command -v "$tool" 2>/dev/null || true)"
  [ -n "$p" ] && ln -sf "$p" "$SHIM/$tool"
done
[ -e "$SHIM/gpg" ] || [ -e "$SHIM/gpgv" ] || { echo "gpgv/gpg required" >&2; exit 1; }

LAST="$WORK/last.out"
# run_fetch SANDBOX [args...] — runs sandboxed fetch with shim PATH.
run_fetch() {
  local sb="$1"
  shift
  ( export PATH="$SHIM" FAKE_CURL_QUEUE="$FAKE_CURL_QUEUE"
    /bin/bash "$sb/scripts/fetch-inrelease.sh" "$@" ) > "$LAST" 2>&1
}
reset_queue() { : > "$FAKE_CURL_QUEUE"; }
queue_ok() { printf 'OK %s\n' "$1" >> "$FAKE_CURL_QUEUE"; }

expect_rc()      { local n="$1" want="$2" got="$3"; [ "$got" -eq "$want" ] && pass "$n" || fail "$n (rc=$got want=$want) :: $(cat "$LAST")"; }
expect_rc_not0() { local n="$1" got="$2"; [ "$got" -ne 0 ] && pass "$n" || fail "$n (rc=0, expected failure) :: $(cat "$LAST")"; }
expect_msg()     { local n="$1" m="$2"; grep -qiF -- "$m" "$LAST" && pass "$n" || fail "$n (missing '$m') :: $(cat "$LAST")"; }

# --- 3. fetch-inrelease.sh input rejections (no download) -----------------
echo "== suite: fetch-inrelease input rejection =="
reset_queue
run_fetch "$SB" "http://packages-cf.termux.dev/apt/termux-main"; rc=$?
expect_rc   "reject cleartext base URL (rc=2)" 2 "$rc"
expect_msg "reject cleartext base URL (message)" "must be HTTPS"

reset_queue
run_fetch "$SB" "https://packages-cf.termux.dev/apt/termux main"; rc=$?
expect_rc   "reject base URL with whitespace (rc=2)" 2 "$rc"
expect_msg "reject base URL with whitespace (message)" "whitespace or control"

# Sandbox without the pinned keyring: must fail before any download.
SB_NOKEY="$WORK/sb-nokey"
mkdir -p "$SB_NOKEY/scripts"
cp "$ROOT/scripts/fetch-inrelease.sh" "$ROOT/scripts/https_download.sh" \
   "$ROOT/scripts/verify-repo-signature.sh" "$SB_NOKEY/scripts/"
chmod +x "$SB_NOKEY/scripts/fetch-inrelease.sh" "$SB_NOKEY/scripts/verify-repo-signature.sh"
reset_queue
run_fetch "$SB_NOKEY"; rc=$?
expect_rc   "reject missing pinned keyring (rc=2)" 2 "$rc"
expect_msg "reject missing pinned keyring (message)" "pinned keyring missing"

# --- 4. fetch-inrelease.sh download/verification paths (fake curl) --------
echo "== suite: fetch-inrelease download + verification =="
reset_queue
printf 'FAIL\n' >> "$FAKE_CURL_QUEUE"
run_fetch "$SB"; rc=$?
expect_rc_not0 "reject download failure (rc!=0)" "$rc"
expect_msg    "reject download failure (message)" "download failed"

reset_queue
: > "$WORK/empty-body"
queue_ok "$WORK/empty-body"
run_fetch "$SB"; rc=$?
expect_rc_not0 "reject empty InRelease response" "$rc"
expect_msg    "reject empty InRelease response (message)" "empty InRelease response"

reset_queue
sed 's/^Suite:/Xuite:/' "$FIXTURE" > "$WORK/tampered2"
queue_ok "$WORK/tampered2"
run_fetch "$SB"; rc=$?
expect_rc_not0 "reject tampered InRelease (rc!=0)" "$rc"
expect_msg    "reject tampered InRelease (message)" "verification failed"

# Full offline success: fake curl serves the real fixture; output must be
# written atomically only after verification.
reset_queue
queue_ok "$FIXTURE"
run_fetch "$SB" "https://packages-cf.termux.dev/apt/termux-main" "$WORK/verified-out"; rc=$?
expect_rc   "accept verified fetch with OUTPUT (rc=0)" 0 "$rc"
expect_msg "accept verified fetch with OUTPUT (message)" "saved to"
if cmp -s "$FIXTURE" "$WORK/verified-out"; then
  pass "output bytes identical to verified fixture"
else
  fail "output differs from fixture"
fi

# Check-only mode (no OUTPUT) must also verify and exit 0.
reset_queue
queue_ok "$FIXTURE"
run_fetch "$SB"; rc=$?
expect_rc   "accept check-only mode (rc=0)" 0 "$rc"
expect_msg "accept check-only mode (message)" "check-only"

# --- 5. live end-to-end (opt-in) ------------------------------------------
if [ "${LIVE:-0}" = "1" ]; then
  echo "== suite: live fetch (LIVE=1) =="
  # Real network path: default PATH (real curl), no fake shim.
  ( /bin/bash "$ROOT/scripts/fetch-inrelease.sh" https://packages-cf.termux.dev/apt/termux-main "$WORK/live-out" ) > "$LAST" 2>&1
  rc=$?
  expect_rc   "live fetch+verify against real mirror (rc=0)" 0 "$rc"
  expect_msg  "live fetch+verify against real mirror (message)" "GOODSIG+VALIDSIG"
else
  echo "== suite: live fetch skipped (set LIVE=1 to enable) =="
fi

echo
echo "inrelease-verify tests: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
[ "$PASS" -gt 0 ] || { echo "ERROR: no test executed" >&2; exit 1; }
exit 0

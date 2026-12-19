#!/usr/bin/env bash
# Tests for scripts/https_download.sh (the HTTPS-only, bounded-redirect
# transport) and the pre-network rejection paths of scripts/fetch-runtime.sh.
#
# Network-free by design: a fake `curl` shim stands in for the real binary
# and replays scripted responses from a queue file, so every branch of the
# redirect loop (success, downgrade, hop cap, bad status, transport failure,
# malformed redirect target) is exercised deterministically. The shim also
# records the flags it was called with, so the hardening flags
# (--location absent, --max-redirs 0, --proto =https, --proto-redir =https,
# --write-out present) are asserted against regression.
#
# The fake curl only mimics curl's *interface* (argv + stdout contract:
# "<http_code>\n<redirect_url>" plus --output body). It does not weaken or
# replace production code: https_download.sh itself is the code under test.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/https_download.sh
source "$ROOT/scripts/https_download.sh"

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }

FAKEBIN="$WORK/fakebin"
mkdir -p "$FAKEBIN"
FAKE_CURL_LOG="$WORK/curl.log"
FAKE_CURL_QUEUE="$WORK/curl.queue"
LAST="$WORK/last.out"
export FAKE_CURL_LOG FAKE_CURL_QUEUE

# --- fake curl -------------------------------------------------------------
cat > "$FAKEBIN/curl" <<'FAKE'
#!/usr/bin/env bash
set -uo pipefail
proto=""; protoredir=""; maxredirs=""; out=""; url=""; location=0; writeout=0
while [ $# -gt 0 ]; do
  case "$1" in
    --proto)         proto="${2:-}"; shift 2 ;;
    --proto-redir)   protoredir="${2:-}"; shift 2 ;;
    --max-redirs)    maxredirs="${2:-}"; shift 2 ;;
    --output)        out="${2:-}"; shift 2 ;;
    --write-out)     writeout=1; shift 2 ;;
    -L|--location)   location=1; shift ;;
    -*)              case "$1" in *L*) location=1 ;; esac; shift ;;
    *)               url="$1"; shift ;;
  esac
done
printf 'url=%s proto=%s protoredir=%s maxredirs=%s location=%s writeout=%s output=%s\n' \
  "$url" "$proto" "$protoredir" "$maxredirs" "$location" "$writeout" "$out" \
  >> "$FAKE_CURL_LOG"

line="$(head -n 1 "$FAKE_CURL_QUEUE" 2>/dev/null || true)"
if [ -z "$line" ]; then
  echo "fake-curl: scenario queue empty for $url" >&2
  exit 7
fi
tail -n +2 "$FAKE_CURL_QUEUE" > "$FAKE_CURL_QUEUE.tmp" && mv "$FAKE_CURL_QUEUE.tmp" "$FAKE_CURL_QUEUE"

st="${line%%|*}"
rest="${line#*|}"
red="${rest%%|*}"
body="${rest#*|}"

case "$st" in
  CURLFAIL*)
    code="${st#CURLFAIL}"
    code="${code#:}"
    code="${code:-22}"
    echo "fake-curl: simulated transport failure (exit $code)" >&2
    exit "$code"
    ;;
esac
if [ -n "$out" ]; then
  printf '%s' "$body" > "$out"
fi
if [ "$red" = "__MULTILINE__" ]; then
  printf '%s\n%s\n%s' "$st" "https://multi.example/a" "https://multi.example/b"
else
  printf '%s\n%s' "$st" "$red"
fi
exit 0
FAKE
chmod +x "$FAKEBIN/curl"

# --- helpers ---------------------------------------------------------------
reset_scenarios() {
  : > "$FAKE_CURL_LOG"
  : > "$FAKE_CURL_QUEUE"
}
queue() { printf '%s\n' "$1" >> "$FAKE_CURL_QUEUE"; }

# run_dl URL PART — runs the function with the fake curl first in PATH.
run_dl() {
  ( PATH="$FAKEBIN:$PATH" https_download_part "$1" "$2" ) > "$LAST" 2>&1
}

# run_fetch ARGS... — runs fetch-runtime.sh from $WORK with fake curl first,
# so any accidental download attempt would show up in the curl log.
run_fetch() {
  ( cd "$WORK" && PATH="$FAKEBIN:$PATH" bash "$ROOT/scripts/fetch-runtime.sh" "$@" ) > "$LAST" 2>&1
}

expect_rc()      { local n="$1" got="$2"; [ "$got" -eq 0 ] && pass "$n" || fail "$n (rc=$got want=0) :: $(cat "$LAST")"; }
expect_rc_not0() { local n="$1" got="$2"; [ "$got" -ne 0 ] && pass "$n" || fail "$n (rc=0, expected failure) :: $(cat "$LAST")"; }
expect_msg()     { local n="$1" m="$2"; grep -qiF -- "$m" "$LAST" && pass "$n" || fail "$n (missing '$m') :: $(cat "$LAST")"; }
expect_gone()    { local n="$1" f="$2"; [ ! -e "$f" ] && pass "$n" || fail "$n (file still exists: $f)"; }
expect_body()    { local n="$1" f="$2" want="$3"; got="$(cat "$f" 2>/dev/null || true)"; [ "$got" = "$want" ] && pass "$n" || fail "$n (body='$got' want='$want')"; }
expect_calls()   { local n="$1" want="$2"; got="$(wc -l < "$FAKE_CURL_LOG")"; [ "$got" -eq "$want" ] && pass "$n" || fail "$n (curl calls=$got want=$want)"; }
expect_log_has() { local n="$1" m="$2"; grep -qF -- "$m" "$FAKE_CURL_LOG" && pass "$n" || fail "$n (log missing '$m') :: $(cat "$FAKE_CURL_LOG")"; }
expect_log_lacks(){ local n="$1" m="$2"; grep -qF -- "$m" "$FAKE_CURL_LOG" && fail "$n (log must not contain '$m') :: $(cat "$FAKE_CURL_LOG")" || pass "$n"; }

PART="$WORK/out.part"

# --- A. scheme rejections happen before curl is ever invoked ---------------
echo "== suite: scheme rejections (no curl invocation) =="
reset_scenarios
run_dl "http://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc_not0 "reject cleartext http:// URL" "$rc"
expect_msg   "reject cleartext http:// URL (message)" "Refusing non-HTTPS download URL"
expect_calls "reject cleartext http:// URL (curl never called)" 0
expect_gone  "reject cleartext http:// URL (no output file)" "$PART"

reset_scenarios
run_dl "ftp://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc_not0 "reject ftp:// URL" "$rc"
expect_calls   "reject ftp:// URL (curl never called)" 0

reset_scenarios
run_dl "example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc_not0 "reject schemeless URL" "$rc"
expect_msg    "reject schemeless URL (message)" "Refusing non-HTTPS download URL"
expect_calls  "reject schemeless URL (curl never called)" 0

reset_scenarios
run_dl "file:///etc/passwd" "$PART"; rc=$?
expect_rc_not0 "reject file:// URL" "$rc"
expect_msg    "reject file:// URL (message)" "Refusing non-HTTPS download URL"
expect_calls  "reject file:// URL (curl never called)" 0

reset_scenarios
run_dl "" "$PART"; rc=$?
expect_rc_not0 "reject empty URL" "$rc"
expect_msg    "reject empty URL (message)" "Refusing non-HTTPS download URL"
expect_calls  "reject empty URL (curl never called)" 0

# Contract: the scheme check runs before the .part cleanup, so a stale file
# survives a scheme rejection (callers remove it via their own EXIT trap —
# fetch-runtime.sh does exactly that). Pin the actual behaviour.
reset_scenarios
printf 'stale' > "$PART"
run_dl "http://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc_not0 "scheme rejection leaves caller-managed stale part" "$rc"
expect_body   "scheme rejection leaves caller-managed stale part (contents)" "$PART" "stale"

# --- B. acceptance paths ---------------------------------------------------
echo "== suite: acceptance =="
reset_scenarios
queue "200||hello-body"
run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc   "direct 200 success" "$rc"
expect_body "direct 200 success (body)" "$PART" "hello-body"
expect_calls "direct 200 success (one call)" 1
expect_log_has  "hardening: --max-redirs 0" "maxredirs=0"
expect_log_has  "hardening: --proto =https" "proto==https"
expect_log_has  "hardening: --proto-redir =https" "protoredir==https"
expect_log_has  "hardening: --write-out present" "writeout=1"
expect_log_lacks "hardening: no --location/-L" "location=1"
expect_log_has  "hardening: https URL only" "url=https://example.com/pkg.tar.gz"

reset_scenarios
queue "204||"
run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc    "accept 204 success status" "$rc"
expect_calls "accept 204 success status (one call)" 1

reset_scenarios
queue "301|https://mirror.example/pkg.tar.gz|"
queue "200||redirected-body"
run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc   "https→https redirect success" "$rc"
expect_body "https→https redirect success (body)" "$PART" "redirected-body"
expect_calls "https→https redirect success (two calls)" 2
expect_log_has "second call used redirect target" "url=https://mirror.example/pkg.tar.gz"

# Every redirect status the script accepts must be followed through, not just 301.
for code in 301 302 303 307 308; do
  reset_scenarios
  queue "$code|https://hop.example/$code|"
  queue "200||via-$code"
  run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
  expect_rc   "follow redirect status $code" "$rc"
  expect_body "follow redirect status $code (body)" "$PART" "via-$code"
  expect_calls "follow redirect status $code (two calls)" 2
done

reset_scenarios
printf 'stale' > "$PART"
queue "200||fresh-body"
run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc   "stale .part is overwritten by success" "$rc"
expect_body "stale .part is overwritten by success (body)" "$PART" "fresh-body"

# --- C. redirect-loop rejections -------------------------------------------
echo "== suite: redirect loop rejections =="
reset_scenarios
queue "301|http://evil.example/pkg.tar.gz|"
run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc_not0 "reject HTTPS→HTTP redirect downgrade" "$rc"
expect_msg    "reject HTTPS→HTTP redirect downgrade (message)" "Refusing non-HTTPS redirect"
expect_calls  "reject HTTPS→HTTP redirect downgrade (one call)" 1
expect_gone   "reject HTTPS→HTTP redirect downgrade (part removed)" "$PART"

reset_scenarios
queue "301|"
run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc_not0 "reject redirect without target" "$rc"
expect_msg    "reject redirect without target (message)" "Redirect without a target"
expect_gone   "reject redirect without target (part removed)" "$PART"

reset_scenarios
queue "301|/relative/path|"
run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc_not0 "reject relative/unresolved redirect target" "$rc"
expect_msg    "reject relative/unresolved redirect target (message)" "Refusing non-HTTPS redirect"

reset_scenarios
queue "301|__MULTILINE__|"
run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc_not0 "reject redirect target with embedded newline" "$rc"
expect_msg    "reject redirect target with embedded newline (message)" "Invalid redirect target"

for ctrl in cr tab; do
  reset_scenarios
  case "$ctrl" in
    cr)  queue "$(printf '301|https://x.example/a\rsuffix|')" ;;
    tab) queue "$(printf '301|https://x.example/a\tsuffix|')" ;;
  esac
  run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
  expect_rc_not0 "reject redirect target with embedded $ctrl" "$rc"
  expect_msg    "reject redirect target with embedded $ctrl (message)" "Invalid redirect target"
  expect_gone   "reject redirect target with embedded $ctrl (part removed)" "$PART"
done

reset_scenarios
for i in 1 2 3 4 5 6; do queue "301|https://hop$i.example/x|"; done
run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc_not0 "reject >5 redirects (hop cap)" "$rc"
expect_msg    "reject >5 redirects (hop cap message)" "Too many HTTPS redirects"
expect_calls  "reject >5 redirects (6 calls made)" 6
expect_gone   "reject >5 redirects (part removed)" "$PART"

reset_scenarios
for i in 1 2 3 4 5; do queue "301|https://hop$i.example/x|"; done
queue "200||at-cap"
run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc   "exactly 5 redirects still accepted" "$rc"
expect_body "exactly 5 redirects still accepted (body)" "$PART" "at-cap"
expect_calls "exactly 5 redirects still accepted (6 calls)" 6

reset_scenarios
printf 'stale' > "$PART"
for status in 404 304 503 000 malformed; do
  queue "$status||body"
  run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
  expect_rc_not0 "reject unexpected HTTP status $status" "$rc"
  expect_msg    "reject unexpected HTTP status $status (message)" "Unexpected HTTP status $status"
  expect_gone   "reject unexpected HTTP status $status (stale part removed)" "$PART"
  printf 'stale' > "$PART"
done

reset_scenarios
queue "CURLFAIL||"
run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc_not0 "reject curl transport failure" "$rc"
expect_msg    "reject curl transport failure (message)" "HTTPS download failed"
expect_gone   "reject curl transport failure (part removed)" "$PART"

reset_scenarios
queue "CURLFAIL:28||"
run_dl "https://example.com/pkg.tar.gz" "$PART"; rc=$?
expect_rc_not0 "reject curl timeout (exit 28)" "$rc"
expect_msg    "reject curl timeout (exit 28) (message)" "HTTPS download failed"
expect_gone   "reject curl timeout (exit 28) (part removed)" "$PART"

# --- D. fetch-runtime.sh pre-network rejection paths ------------------------
echo "== suite: fetch-runtime pre-network rejections =="
reset_scenarios
( cd "$WORK" && PATH="$FAKEBIN:$PATH" TARGET_TAG='bootstrap-test' \
    bash "$ROOT/scripts/fetch-runtime.sh" aarch64 ) > "$LAST" 2>&1; rc=$?
expect_rc_not0 "fetch refuses missing EXPECTED_SHA256" "$rc"
expect_msg    "fetch refuses missing EXPECTED_SHA256 (message)" "EXPECTED_SHA256 must be set"
expect_calls  "fetch refuses missing EXPECTED_SHA256 (no download attempted)" 0
[ ! -e "$WORK/studio" ] && pass "fetch refuses missing EXPECTED_SHA256 (no dirs created)" \
  || fail "fetch refuses missing EXPECTED_SHA256 (created dirs in cwd)"

reset_scenarios
run_fetch 'bad;arch'; rc=$?
expect_rc_not0 "fetch rejects unsafe ARCH" "$rc"
expect_msg    "fetch rejects unsafe ARCH (message)" "ARCH must contain only letters"
expect_calls  "fetch rejects unsafe ARCH (no download attempted)" 0

reset_scenarios
TARGET_TAG_OUT=1
( cd "$WORK" && PATH="$FAKEBIN:$PATH" EXPECTED_SHA256="$(printf '%064d' 0)" \
    bash "$ROOT/scripts/fetch-runtime.sh" aarch64 ) > "$LAST" 2>&1; rc=$?
expect_rc_not0 "fetch rejects missing TARGET_TAG" "$rc"
expect_msg    "fetch rejects missing TARGET_TAG (message)" "TARGET_TAG must be set"
expect_calls  "fetch rejects missing TARGET_TAG (no download attempted)" 0

reset_scenarios
( cd "$WORK" && PATH="$FAKEBIN:$PATH" TARGET_TAG='../evil' \
    EXPECTED_SHA256="$(printf '%064d' 0)" \
    bash "$ROOT/scripts/fetch-runtime.sh" aarch64 ) > "$LAST" 2>&1; rc=$?
expect_rc_not0 "fetch rejects unsafe TARGET_TAG" "$rc"
expect_msg    "fetch rejects unsafe TARGET_TAG (message)" "TARGET_TAG contains unsafe"
expect_calls  "fetch rejects unsafe TARGET_TAG (no download attempted)" 0

reset_scenarios
( cd "$WORK" && PATH="$FAKEBIN:$PATH" TARGET_TAG='bootstrap-test' \
    EXPECTED_SHA256="$(printf 'z%.0s' {1..64})" \
    bash "$ROOT/scripts/fetch-runtime.sh" aarch64 ) > "$LAST" 2>&1; rc=$?
expect_rc_not0 "fetch rejects non-hex EXPECTED_SHA256" "$rc"
expect_msg    "fetch rejects non-hex EXPECTED_SHA256 (message)" "64 hex characters"
expect_calls  "fetch rejects non-hex EXPECTED_SHA256 (no download attempted)" 0

echo
echo "https_download tests: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
[ "$PASS" -gt 0 ] || { echo "ERROR: no test executed" >&2; exit 1; }
exit 0

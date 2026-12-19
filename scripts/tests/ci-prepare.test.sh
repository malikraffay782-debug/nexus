#!/usr/bin/env bash
# Tests for scripts/ci-prepare-runtime.sh — pre-network, pre-mutation
# rejection paths only.
#
# The script cds into the repository root and runs `mkdir`/`find -delete`
# before its first download, so a test that accidentally passed all guards
# would mutate the real checkout. Every case here therefore uses input that
# MUST fail in one of the three guards that run before any filesystem
# change, and every case asserts three things:
#   1. non-zero exit with the exact guard diagnostic,
#   2. a canary `curl` shim was never invoked (no download attempted),
#   3. `git status --porcelain` is byte-identical before/after and no
#      bootstrap zip/.part file appeared (repo untouched).
# The post-download guards (verify_sha, patchelf, talloc, RUNPATH) need
# real artifacts and are intentionally out of scope for this hermetic
# suite; the transport they sit behind is covered by
# https_download.test.sh.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }

# Canary curl: records any invocation. Must stay untouched in every case.
CANARY_BIN="$WORK/canary-bin"
mkdir -p "$CANARY_BIN"
CANARY="$WORK/curl-invoked"
cat > "$CANARY_BIN/curl" <<EOF
#!/usr/bin/env bash
echo "canary: curl was invoked: \$*" >> "$CANARY"
exit 99
EOF
chmod +x "$CANARY_BIN/curl"

LAST="$WORK/last.out"
BOOTSTRAP_OUT="$ROOT/studio/android/app/src/main/assets/bootstrap/bootstrap-aarch64.zip"

# run_prepare VAR=VALUE... — runs ci-prepare-runtime.sh with the canary
# curl first in PATH and captured output.
run_prepare() {
  ( cd "$WORK" && env "$@" PATH="$CANARY_BIN:$PATH" \
      bash "$ROOT/scripts/ci-prepare-runtime.sh" ) > "$LAST" 2>&1
}

# expect_reject NAME WANT_MSG VAR=VALUE...
expect_reject() {
  local name="$1" want_msg="$2"
  shift 2
  local status_before status_after rc
  status_before="$(git -C "$ROOT" status --porcelain)"
  run_prepare "$@"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    fail "$name (exit 0 — guard did not fire) :: $(cat "$LAST")"
    return
  fi
  if ! grep -qiF -- "$want_msg" "$LAST"; then
    fail "$name (missing '$want_msg') :: $(cat "$LAST")"
    return
  fi
  if [ -e "$CANARY" ]; then
    fail "$name (download was attempted — canary curl invoked)"
    rm -f "$CANARY"
    return
  fi
  status_after="$(git -C "$ROOT" status --porcelain)"
  if [ "$status_before" != "$status_after" ]; then
    fail "$name (repo status changed) :: before=[$status_before] after=[$status_after]"
    return
  fi
  if [ -e "$BOOTSTRAP_OUT" ] || [ -e "${BOOTSTRAP_OUT}.part" ]; then
    fail "$name (bootstrap zip/part appeared in the repo)"
    return
  fi
  pass "$name"
}

SHA_MSG="SHA-256 must be 64 hexadecimal characters"
UNSAFE_MSG="TARGET_TAG/PROOT_REL contain unsafe URL characters"
HTTPS_MSG="PROOT_URL must use HTTPS"

echo "== suite: SHA-256 format guards (fail before any mutation) =="
expect_reject "reject short BOOTSTRAP_SHA" "$SHA_MSG" \
  BOOTSTRAP_SHA='abc123'
expect_reject "reject non-hex 64-char BOOTSTRAP_SHA" "$SHA_MSG" \
  BOOTSTRAP_SHA="$(printf 'z%.0s' {1..64})"
expect_reject "reject short PROOT_SHA" "$SHA_MSG" \
  PROOT_SHA='deadbeef'
expect_reject "reject PROOT_SHA with whitespace" "$SHA_MSG" \
  PROOT_SHA="$(printf 'a%.0s' {1..63}) "

echo "== suite: unsafe URL characters guards =="
expect_reject "reject path-traversal TARGET_TAG" "$UNSAFE_MSG" \
  TARGET_TAG='../evil'
expect_reject "reject TARGET_TAG with space" "$UNSAFE_MSG" \
  TARGET_TAG='bad tag'
expect_reject "reject TARGET_TAG with shell metacharacter" "$UNSAFE_MSG" \
  TARGET_TAG='tag;rm -rf /'
expect_reject "reject path-traversal PROOT_REL" "$UNSAFE_MSG" \
  PROOT_REL='v1../../x'
expect_reject "reject PROOT_REL with slash" "$UNSAFE_MSG" \
  PROOT_REL='v1/x'

echo "== suite: PROOT_URL scheme guard =="
expect_reject "reject cleartext http:// PROOT_URL" "$HTTPS_MSG" \
  PROOT_URL='http://example.invalid/proot-aarch64.zip'
expect_reject "reject ftp:// PROOT_URL" "$HTTPS_MSG" \
  PROOT_URL='ftp://example.invalid/proot-aarch64.zip'
expect_reject "reject schemeless PROOT_URL" "$HTTPS_MSG" \
  PROOT_URL='example.invalid/proot.zip'

echo "== suite: normalization ordering =="
# Uppercase hex is normalized (tr A-F a-f) and must PASS the SHA guard —
# proven by the run failing at the NEXT guard (unsafe TARGET_TAG) instead.
# Still pre-mutation, so the repo stays untouched.
expect_reject "uppercase BOOTSTRAP_SHA normalized, fails later guard" "$UNSAFE_MSG" \
  BOOTSTRAP_SHA="$(printf 'A%.0s' {1..64})" TARGET_TAG='bad/tag'

echo
echo "ci-prepare tests: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
[ "$PASS" -gt 0 ] || { echo "ERROR: no test executed" >&2; exit 1; }
exit 0

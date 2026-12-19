#!/usr/bin/env bash
# Tests for scripts/verify-repo-signature.sh — acceptance and rejection paths.
#
# Uses fresh, ephemeral throwaway keys generated at run time. NO key material
# is committed to this repository, and the production script has no default
# key: these keys exist only inside a mktemp directory that is deleted on
# exit. The suite exercises the gpgv code path, the gpg code path, and the
# "no verification tool" hard failure, each under a restricted PATH so tool
# selection is deterministic.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
VERIFY="$ROOT/scripts/verify-repo-signature.sh"
[ -f "$VERIFY" ] || { echo "missing $VERIFY" >&2; exit 1; }

if ! command -v gpg >/dev/null 2>&1; then
  echo "ERROR: gpg is required to generate ephemeral test keys; cannot run this suite." >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT

PASS=0
FAIL=0
SKIP=0

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1" >&2; }
skip() { SKIP=$((SKIP + 1)); echo "  SKIP: $1"; }

# run_case NAME WANT_RC WANT_MSG PATH_OVERRIDE -- COMMAND...
# PATH_OVERRIDE empty = inherit the caller's PATH.
run_case() {
  local name="$1" want_rc="$2" want_msg="$3" path_override="$4"
  shift 4
  [ "${1:-}" = "--" ] && shift
  local out rc
  if [ -n "$path_override" ]; then
    out="$(PATH="$path_override" "$@" 2>&1)"
    rc=$?
  else
    out="$("$@" 2>&1)"
    rc=$?
  fi
  if [ "$rc" -ne "$want_rc" ]; then
    fail "$name: rc=$rc want=$want_rc :: $out"
    return
  fi
  if [ -n "$want_msg" ] && ! printf '%s' "$out" | grep -qiF -- "$want_msg"; then
    fail "$name: output missing '$want_msg' :: $out"
    return
  fi
  pass "$name"
}

# --- Ephemeral key material (never committed; deleted on exit). -------------
export GNUPGHOME="$WORK/gnupg-a"
mkdir -p "$GNUPGHOME"
chmod 700 "$GNUPGHOME"
gpg --batch --passphrase '' --quick-gen-key \
  'Nexus Signer A <signer-a@example.invalid>' ed25519 sign 0 >/dev/null 2>&1 \
  || { echo "ERROR: failed to generate ephemeral test key A" >&2; exit 1; }
FPR_A="$(gpg --list-keys --with-colons | awk -F: '/^pub:/{print $5; exit}')"
[ -n "$FPR_A" ] || { echo "ERROR: no fingerprint for test key A" >&2; exit 1; }
gpg --export "$FPR_A" > "$WORK/keyring-a.gpg"
[ -s "$WORK/keyring-a.gpg" ] || { echo "ERROR: empty exported keyring A" >&2; exit 1; }

GNUPGHOME="$WORK/gnupg-b"
export GNUPGHOME
mkdir -p "$GNUPGHOME"
chmod 700 "$GNUPGHOME"
gpg --batch --passphrase '' --quick-gen-key \
  'Nexus Signer B <signer-b@example.invalid>' ed25519 sign 0 >/dev/null 2>&1 \
  || { echo "ERROR: failed to generate ephemeral test key B" >&2; exit 1; }
FPR_B="$(gpg --list-keys --with-colons | awk -F: '/^pub:/{print $5; exit}')"
[ -n "$FPR_B" ] || { echo "ERROR: no fingerprint for test key B" >&2; exit 1; }
gpg --export "$FPR_B" > "$WORK/keyring-b.gpg"

# Sign everything with key A.
GNUPGHOME="$WORK/gnupg-a"
export GNUPGHOME
cat > "$WORK/Release" <<'EOF'
Origin: Nexus Test
Suite: stable
Components: main
Date: Sat, 19 Dec 2026 00:00:00 +0000
SHA256:
 0000000000000000000000000000000000000000000000000000000000000000
EOF
gpg --batch --yes --clearsign --output "$WORK/InRelease" "$WORK/Release" >/dev/null 2>&1 \
  || { echo "ERROR: clearsign failed" >&2; exit 1; }
gpg --batch --yes --detach-sign --output "$WORK/Release.gpg" "$WORK/Release" >/dev/null 2>&1 \
  || { echo "ERROR: detach-sign failed" >&2; exit 1; }
cp "$WORK/Release" "$WORK/Release.tampered"
printf '\n# tampered\n' >> "$WORK/Release.tampered"
: > "$WORK/empty.gpg"
head -c 64 /dev/urandom > "$WORK/garbage.gpg"
unset GNUPGHOME

# --- Tool shims: deterministic tool selection under a restricted PATH. ------
make_shim() {
  local dir="$1"
  shift
  mkdir -p "$dir"
  local bin path
  for bin in "$@"; do
    path="$(command -v "$bin" 2>/dev/null)" || return 1
    ln -sf "$path" "$dir/$bin"
  done
}

# Support binaries the verify script needs after tool detection.
SUPPORT=(bash mktemp rm grep)

SHIM_NOTOOL="$WORK/shim-notool"
make_shim "$SHIM_NOTOOL" bash

SHIM_GPG=""
if command -v gpg >/dev/null 2>&1; then
  SHIM_GPG="$WORK/shim-gpg"
  make_shim "$SHIM_GPG" "${SUPPORT[@]}" gpg || SHIM_GPG=""
fi

GPGV_BIN="$(command -v gpgv 2>/dev/null || true)"
if [ -z "$GPGV_BIN" ] && [ -n "${GPGV:-}" ] && [ -x "${GPGV:-}" ]; then
  GPGV_BIN="$GPGV"
fi
SHIM_GPGV=""
if [ -n "$GPGV_BIN" ]; then
  SHIM_GPGV="$WORK/shim-gpgv"
  mkdir -p "$SHIM_GPGV"
  for bin in "${SUPPORT[@]}"; do
    ln -sf "$(command -v "$bin")" "$SHIM_GPGV/$bin"
  done
  ln -sf "$GPGV_BIN" "$SHIM_GPGV/gpgv"
fi

# --- Cases that depend on the verification tool. ----------------------------
# suite LABEL PATH_OVERRIDE  (empty PATH = caller's environment)
suite() {
  local label="$1" path_override="$2"
  echo "== suite: $label =="
  run_case "$label accept clearsigned InRelease" 0 "GOODSIG" "$path_override" -- \
    "$VERIFY" --keyring "$WORK/keyring-a.gpg" --inrelease "$WORK/InRelease"
  run_case "$label accept detached Release.gpg" 0 "GOODSIG" "$path_override" -- \
    "$VERIFY" --keyring "$WORK/keyring-a.gpg" --release "$WORK/Release" --release-gpg "$WORK/Release.gpg"
  run_case "$label reject keyring without signer key" 4 "verification failed" "$path_override" -- \
    "$VERIFY" --keyring "$WORK/keyring-b.gpg" --inrelease "$WORK/InRelease"
  run_case "$label reject tampered Release" 4 "verification failed" "$path_override" -- \
    "$VERIFY" --keyring "$WORK/keyring-a.gpg" --release "$WORK/Release.tampered" --release-gpg "$WORK/Release.gpg"
  run_case "$label reject garbage keyring" 4 "verification failed" "$path_override" -- \
    "$VERIFY" --keyring "$WORK/garbage.gpg" --inrelease "$WORK/InRelease"
}

# --- Rejection paths independent of the tool. ------------------------------
echo "== suite: input rejection (no tool needed) =="
run_case "reject no arguments" 2 "keyring is required" "" -- "$VERIFY"
run_case "reject unknown argument" 2 "unknown argument" "" -- "$VERIFY" --bogus value
run_case "reject mixing InRelease and Release modes" 2 "cannot be combined" "" -- \
  "$VERIFY" --keyring "$WORK/keyring-a.gpg" --inrelease "$WORK/InRelease" \
  --release "$WORK/Release" --release-gpg "$WORK/Release.gpg"
run_case "reject incomplete Release mode" 2 "provide either" "" -- \
  "$VERIFY" --keyring "$WORK/keyring-a.gpg" --release "$WORK/Release"
run_case "reject missing keyring file" 2 "keyring not found" "" -- \
  "$VERIFY" --keyring "$WORK/does-not-exist.gpg" --inrelease "$WORK/InRelease"
run_case "reject empty keyring file" 2 "keyring is empty" "" -- \
  "$VERIFY" --keyring "$WORK/empty.gpg" --inrelease "$WORK/InRelease"
run_case "reject missing InRelease" 2 "InRelease not found" "" -- \
  "$VERIFY" --keyring "$WORK/keyring-a.gpg" --inrelease "$WORK/nope"
run_case "reject empty InRelease" 2 "InRelease is empty" "" -- \
  "$VERIFY" --keyring "$WORK/keyring-a.gpg" --inrelease "$WORK/empty.gpg"
run_case "reject missing Release.gpg (unsigned fallback)" 2 "Release.gpg not found" "" -- \
  "$VERIFY" --keyring "$WORK/keyring-a.gpg" --release "$WORK/Release" --release-gpg "$WORK/nope.gpg"
run_case "reject zero-byte Release.gpg (unsigned marker)" 2 "unsigned" "" -- \
  "$VERIFY" --keyring "$WORK/keyring-a.gpg" --release "$WORK/Release" --release-gpg "$WORK/empty.gpg"

# --- No verification tool at all: hard failure, no fallback. ---------------
echo "== suite: no verification tool =="
run_case "reject when neither gpgv nor gpg exists" 3 "gpgv" "$SHIM_NOTOOL" -- \
  "$VERIFY" --keyring "$WORK/keyring-a.gpg" --inrelease "$WORK/InRelease"

# --- Tool-specific suites. --------------------------------------------------
if [ -n "$SHIM_GPG" ]; then
  suite "gpg" "$SHIM_GPG"
else
  skip "gpg tool suite (gpg not found)"
fi

if [ -n "$SHIM_GPGV" ]; then
  suite "gpgv" "$SHIM_GPGV"
else
  skip "gpgv tool suite (set GPGV=/path/to/gpgv or install gpgv to enable)"
fi

# --- System-default suite: whichever tool the environment picks. -----------
suite "system" ""

echo
echo "verify-repo-signature tests: PASS=$PASS FAIL=$FAIL SKIP=$SKIP"
[ "$FAIL" -eq 0 ] || exit 1
if [ "$PASS" -eq 0 ]; then
  echo "ERROR: no test executed" >&2
  exit 1
fi
exit 0

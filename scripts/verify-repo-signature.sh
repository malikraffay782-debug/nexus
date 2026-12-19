#!/usr/bin/env bash
# Fail-closed OpenPGP verification for Debian-style repository metadata.
#
# Verifies either:
#   * a clearsigned InRelease file, or
#   * a detached Release.gpg signature over a Release file
# against an operator-supplied, explicitly pinned keyring, using the system
# `gpgv` (preferred) or `gpg`. Neither tool is bundled; availability is
# detected at run time and the script fails closed when both are absent.
#
# Trust rules enforced (there is intentionally no bypass flag):
#   * The keyring must be supplied by the caller. This script never
#     downloads, generates, or invents key material, and never consults an
#     ambient/default keyring: GNUPGHOME is redirected to a throwaway
#     directory and --keyring is always passed explicitly (gpgv falls back
#     to the ambient trustedkeys keyring only when --keyring is omitted).
#   * Unsigned metadata is an error. A missing or zero-byte signature file
#     is rejected before any tool runs.
#   * Verification must be non-empty and successful: tool exit status 0 AND
#     a GOODSIG + VALIDSIG status line, with no BADSIG/ERRSIG/NO_PUBKEY/
#     EXPSIG/EXPKEYSIG/REVKEYSIG line. Anything less fails.
#
# Usage:
#   scripts/verify-repo-signature.sh --keyring KEYRING --inrelease InRelease
#   scripts/verify-repo-signature.sh --keyring KEYRING \
#       --release Release --release-gpg Release.gpg
#
# Exit codes:
#   0  signature verified against the pinned keyring
#   2  usage/input error (missing or empty keyring or signature material)
#   3  no verification tool (gpgv/gpg) available
#   4  signature verification failed
set -euo pipefail

progname="verify-repo-signature"

fail() {
  local code="$1"
  shift
  echo "$progname: ERROR: $*" >&2
  exit "$code"
}

usage_die() {
  fail 2 "$@" "usage: $progname --keyring KEYRING (--inrelease FILE | --release FILE --release-gpg FILE)"
}

KEYRING=""
INRELEASE=""
RELEASE=""
RELEASE_GPG=""

while [ $# -gt 0 ]; do
  case "$1" in
    --keyring)
      [ $# -ge 2 ] || usage_die "--keyring requires a value"
      KEYRING="$2"
      shift 2
      ;;
    --inrelease)
      [ $# -ge 2 ] || usage_die "--inrelease requires a value"
      INRELEASE="$2"
      shift 2
      ;;
    --release)
      [ $# -ge 2 ] || usage_die "--release requires a value"
      RELEASE="$2"
      shift 2
      ;;
    --release-gpg)
      [ $# -ge 2 ] || usage_die "--release-gpg requires a value"
      RELEASE_GPG="$2"
      shift 2
      ;;
    -h|--help)
      echo "$progname: verify Debian repository metadata against a pinned keyring."
      echo "usage: $progname --keyring KEYRING --inrelease InRelease"
      echo "       $progname --keyring KEYRING --release Release --release-gpg Release.gpg"
      echo "exit codes: 0 verified, 2 bad input, 3 no gpgv/gpg, 4 bad signature"
      exit 0
      ;;
    *)
      usage_die "unknown argument: $1"
      ;;
  esac
done

[ -n "$KEYRING" ] || usage_die "--keyring is required (no default keyring is used)"

if [ -n "$INRELEASE" ]; then
  if [ -n "$RELEASE" ] || [ -n "$RELEASE_GPG" ]; then
    usage_die "--inrelease cannot be combined with --release/--release-gpg"
  fi
  MODE="inrelease"
else
  if [ -z "$RELEASE" ] || [ -z "$RELEASE_GPG" ]; then
    usage_die "provide either --inrelease FILE or both --release FILE and --release-gpg FILE"
  fi
  MODE="detached"
fi

# --- Pinned keyring: must exist and be non-empty. ---
[ -f "$KEYRING" ] || fail 2 "keyring not found: $KEYRING"
[ -s "$KEYRING" ] || fail 2 "keyring is empty: $KEYRING — refusing to verify against an empty keyring"

# Resolve the keyring to an absolute path: gpg resolves a relative --keyring
# against GNUPGHOME instead of the working directory.
case "$KEYRING" in
  */*) keyring_dir="${KEYRING%/*}"; keyring_base="${KEYRING##*/}" ;;
  *)   keyring_dir=".";            keyring_base="$KEYRING" ;;
esac
keyring_abs="$(cd -- "$keyring_dir" && pwd)/$keyring_base" \
  || fail 2 "cannot resolve keyring path: $KEYRING"
KEYRING="$keyring_abs"

# --- Signature material: unsigned metadata is refused, not downgraded. ---
if [ "$MODE" = "inrelease" ]; then
  [ -f "$INRELEASE" ] || fail 2 "InRelease not found: $INRELEASE"
  [ -s "$INRELEASE" ] || fail 2 "InRelease is empty: $INRELEASE — refusing unsigned/empty repository metadata"
else
  [ -f "$RELEASE" ] || fail 2 "Release not found: $RELEASE"
  [ -s "$RELEASE" ] || fail 2 "Release is empty: $RELEASE — refusing unsigned/empty repository metadata"
  [ -f "$RELEASE_GPG" ] \
    || fail 2 "Release.gpg not found: $RELEASE_GPG — unsigned repository metadata is refused"
  [ -s "$RELEASE_GPG" ] \
    || fail 2 "Release.gpg is empty (zero bytes): $RELEASE_GPG — an empty signature file marks an unsigned repository; refusing"
fi

# --- Tool detection: gpgv preferred, gpg fallback, otherwise hard fail. ---
if command -v gpgv >/dev/null 2>&1; then
  TOOL="gpgv"
elif command -v gpg >/dev/null 2>&1; then
  TOOL="gpg"
else
  fail 3 "neither gpgv nor gpg is available — cannot verify the signature; refusing (no unverified fallback)"
fi

# Throwaway homedir so neither tool can consult ambient key material.
hdir="$(mktemp -d)" || fail 3 "cannot create temporary directory for verification"
trap 'rm -rf -- "$hdir"' EXIT
errf="$hdir/stderr.log"

status=""
rc=0
if [ "$TOOL" = "gpgv" ]; then
  if [ "$MODE" = "inrelease" ]; then
    if status="$(GNUPGHOME="$hdir" gpgv --keyring "$KEYRING" --status-fd 1 \
        "$INRELEASE" 2>"$errf")"; then
      rc=0
    else
      rc=$?
    fi
  else
    if status="$(GNUPGHOME="$hdir" gpgv --keyring "$KEYRING" --status-fd 1 \
        "$RELEASE_GPG" "$RELEASE" 2>"$errf")"; then
      rc=0
    else
      rc=$?
    fi
  fi
else
  if [ "$MODE" = "inrelease" ]; then
    if status="$(gpg --homedir "$hdir" --no-default-keyring --keyring "$KEYRING" \
        --batch --status-fd 1 --verify "$INRELEASE" 2>"$errf")"; then
      rc=0
    else
      rc=$?
    fi
  else
    if status="$(gpg --homedir "$hdir" --no-default-keyring --keyring "$KEYRING" \
        --batch --status-fd 1 --verify "$RELEASE_GPG" "$RELEASE" 2>"$errf")"; then
      rc=0
    else
      rc=$?
    fi
  fi
fi

dump_stderr() {
  [ -s "$errf" ] || return 0
  echo "--- $TOOL stderr ---" >&2
  while IFS= read -r line || [ -n "$line" ]; do
    echo "$line" >&2
  done < "$errf"
}

# --- Strict post-conditions: non-empty, good, unambiguous verification. ---
if [ "$rc" -ne 0 ]; then
  echo "$progname: ERROR: signature verification failed (tool=$TOOL exit=$rc)" >&2
  dump_stderr
  exit 4
fi

printf '%s\n' "$status" | grep -q '^\[GNUPG:\] GOODSIG ' || {
  echo "$progname: ERROR: signature verification failed: no GOODSIG status line (tool=$TOOL)" >&2
  dump_stderr
  exit 4
}
printf '%s\n' "$status" | grep -q '^\[GNUPG:\] VALIDSIG ' || {
  echo "$progname: ERROR: signature verification failed: no VALIDSIG status line (tool=$TOOL)" >&2
  dump_stderr
  exit 4
}
if printf '%s\n' "$status" | grep -q \
    '^\[GNUPG:\] \(BADSIG\|ERRSIG\|NO_PUBKEY\|EXPSIG\|EXPKEYSIG\|REVKEYSIG\) '; then
  echo "$progname: ERROR: signature verification failed: negative status line present (tool=$TOOL)" >&2
  dump_stderr
  exit 4
fi

signer=""
while IFS= read -r line; do
  case "$line" in
    "[GNUPG:] VALIDSIG "*)
      signer="${line#*VALIDSIG }"
      signer="${signer%% *}"
      break
      ;;
  esac
done <<< "$status"

echo "$progname: OK: GOODSIG+VALIDSIG (tool=$TOOL keyring=$KEYRING signer=$signer)"
exit 0

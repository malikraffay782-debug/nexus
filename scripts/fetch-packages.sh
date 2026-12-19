#!/usr/bin/env bash
# Fetch and verify the Termux Packages index against the signed InRelease.
#
# This closes the host-side metadata chain fail-closed:
#   1. fetch + OpenPGP-verify InRelease (scripts/fetch-inrelease.sh,
#      pinned keyring, no override)
#   2. extract the SHA256/size entry for the requested index path from the
#      *authenticated* InRelease (a path absent from the signed list is
#      refused — unsigned metadata cannot be introduced)
#   3. bounded HTTPS fetch of the index (scripts/https_download.sh)
#   4. compare the downloaded bytes against the signed size and SHA256
#   5. only then expose the index to the caller (atomic move)
#
# Trust rules:
#   * The signing key is pinned in scripts/termux-signing-key.gpg
#     (fingerprint CC72CF8BA7DBFA0182877D045A897D96E57CF20C); there is no
#     key override and no --no-verify path.
#   * Only HTTPS base URLs are accepted; redirects are handled inside
#     https_download.sh with its existing cap/downgrade refusals.
#   * Every failure exits non-zero. A verified InRelease that does not
#     cover the requested index is a verification failure (rc=4), not a
#     reason to trust the download.
#
# Usage:
#   scripts/fetch-packages.sh [BASE_URL] [OUTPUT]
#     BASE_URL  default: https://packages-cf.termux.dev/apt/termux-main
#     OUTPUT    optional path; the verified index is moved there
#               atomically only after the full chain succeeds. Without
#               OUTPUT the chain is verified and the bytes are discarded
#               (check-only).
#
# Environment:
#     ARCH      default: aarch64   (must be a plain path segment)
#     INDEX     default: Packages.gz (must be a plain path segment)
#     The index path is always main/binary-$ARCH/$INDEX, relative to
#     dists/stable/, and must appear in the signed SHA256 section.
#
# Exit codes: 0 verified; 2 bad input; 4 fetch/verify/hash failed
# (same convention as fetch-inrelease.sh).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/https_download.sh
source "$SCRIPT_DIR/https_download.sh"

KEYRING="$SCRIPT_DIR/termux-signing-key.gpg"
FETCH_INRELEASE="$SCRIPT_DIR/fetch-inrelease.sh"
BASE="${1:-https://packages-cf.termux.dev/apt/termux-main}"
OUT="${2:-}"
ARCH="${ARCH:-aarch64}"
INDEX="${INDEX:-Packages.gz}"

fail() {
  local msg="$1"
  local code="${2:-4}"
  echo "fetch-packages: ERROR: $msg" >&2
  exit "$code"
}

case "$BASE" in
  https://*) ;;
  *) fail "base URL must be HTTPS: $BASE" 2 ;;
esac
if [[ "$BASE" =~ [[:cntrl:][:space:]] ]]; then
  fail "base URL contains whitespace or control characters" 2
fi
# ARCH/INDEX become one path segment each: letters, digits, dot, dash,
# underscore only — no slashes, so the path cannot escape
# dists/stable/main/binary-$ARCH/$INDEX.
if [[ ! "$ARCH" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
  fail "ARCH must be a plain path segment (got: $ARCH)" 2
fi
if [[ ! "$INDEX" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
  fail "INDEX must be a plain path segment (got: $INDEX)" 2
fi

[ -f "$KEYRING" ] && [ -s "$KEYRING" ] || fail "pinned keyring missing: $KEYRING" 2
[ -x "$FETCH_INRELEASE" ] || fail "fetch-inrelease.sh missing or not executable: $FETCH_INRELEASE" 2

META="$(mktemp)"
PART=""
cleanup() {
  rm -f -- "$META"
  if [ -n "$PART" ]; then
    rm -f -- "$PART"
  fi
}
trap cleanup EXIT

# --- 1. verified metadata --------------------------------------------------
set +e
"$FETCH_INRELEASE" "$BASE" "$META"
rc=$?
set -e
[ "$rc" -eq 0 ] || fail "could not obtain a verified InRelease (rc=$rc)" "$rc"

# --- 2. signed entry for the requested index -------------------------------
# Lines in the SHA256 section look like:
#   <64 hex> <size> <path>
# (leading space, exactly three fields; SHA1/SHA512 sections have 40/128
# hex digests and are excluded by the length check).
INDEX_PATH="main/binary-${ARCH}/${INDEX}"
entry="$(awk -v p="$INDEX_PATH" '
  NF == 3 && $1 ~ /^[0-9a-f]{64}$/ && $2 ~ /^[0-9]+$/ && $3 == p { print $1, $2 }
' "$META")"
[ -n "$entry" ] || fail "path not listed in signed InRelease: $INDEX_PATH" 4
entry_count="$(awk 'END { print NR }' <<< "$entry")"
[ "$entry_count" -eq 1 ] || fail "ambiguous signed entries for $INDEX_PATH ($entry_count matches)" 4
EXP_HASH="${entry%% *}"
EXP_SIZE="${entry##* }"

# --- 3. bounded HTTPS fetch of the index -----------------------------------
if [ -n "$OUT" ]; then
  mkdir -p "$(dirname "$OUT")"
  # Same-directory part file: the verified bytes become visible atomically.
  PART="${OUT}.part.$$"
else
  PART="$(mktemp)"
fi

URL="${BASE%/}/dists/stable/${INDEX_PATH}"
echo "fetch-packages: fetching $URL"
if ! https_download_part "$URL" "$PART"; then
  fail "download failed: $URL" 4
fi
[ -s "$PART" ] || fail "empty Packages response — refusing unsigned/blank metadata" 4

# --- 4. compare against the signed size and SHA256 -------------------------
GOT_SIZE="$(stat -c%s "$PART")"
if [ "$GOT_SIZE" != "$EXP_SIZE" ]; then
  fail "size mismatch for $INDEX_PATH: got $GOT_SIZE, signed size is $EXP_SIZE (index not covered by verified InRelease)" 4
fi
GOT_HASH="$(sha256sum "$PART" | awk '{ print $1 }')"
if [ "$GOT_HASH" != "$EXP_HASH" ]; then
  fail "SHA256 mismatch for $INDEX_PATH: got $GOT_HASH, signed hash is $EXP_HASH (index not covered by verified InRelease)" 4
fi

# --- 5. expose the verified index ------------------------------------------
if [ -n "$OUT" ]; then
  mv -f -- "$PART" "$OUT"
  PART=""
  trap - EXIT
  rm -f -- "$META"
  echo "fetch-packages: verified index saved to $OUT"
else
  echo "fetch-packages: verified OK (check-only, no output path given)"
fi
exit 0

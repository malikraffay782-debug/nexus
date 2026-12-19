#!/usr/bin/env bash
# Fetch and verify Termux repository metadata (InRelease) fail-closed.
#
# This is the host-side wiring of the OpenPGP chain:
#   bounded HTTPS fetch (https_download.sh)
#     -> pinned-key verification (verify-repo-signature.sh)
#     -> only then is the authenticated metadata available to the caller.
#
# Trust rules:
#   * The signing key is pinned in scripts/termux-signing-key.gpg
#     (single key, fingerprint CC72CF8BA7DBFA0182877D045A897D96E57CF20C,
#     extracted from the pinned-SHA256 Termux bootstrap and verified
#     against the live InRelease — see
#     embedded-runtime/docs/bootstrap-keyring-audit.md). There is no key
#     override flag: a pinned key is a pinned key.
#   * Only HTTPS base URLs are accepted; redirects are handled by
#     https_download.sh with its existing cap/downgrade refusals.
#   * Verification failure, a missing tool, or an unsigned/empty response
#     all exit non-zero. There is no --no-verify escape hatch.
#
# Usage:
#   scripts/fetch-inrelease.sh [BASE_URL] [OUTPUT]
#     BASE_URL  default: https://packages-cf.termux.dev/apt/termux-main
#     OUTPUT    optional path; the verified InRelease is moved there
#               atomically only after verification succeeds. Without
#               OUTPUT the file is verified and discarded (check-only).
#
# Exit codes: 0 verified; 2 bad input; 3 no gpgv/gpg; 4 verification or
# download failed (same convention as verify-repo-signature.sh).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/https_download.sh
source "$SCRIPT_DIR/https_download.sh"

KEYRING="$SCRIPT_DIR/termux-signing-key.gpg"
VERIFIER="$SCRIPT_DIR/verify-repo-signature.sh"
BASE="${1:-https://packages-cf.termux.dev/apt/termux-main}"
OUT="${2:-}"

fail() {
  local msg="$1"
  local code="${2:-4}"
  echo "fetch-inrelease: ERROR: $msg" >&2
  exit "$code"
}

case "$BASE" in
  https://*) ;;
  *) fail "base URL must be HTTPS: $BASE" 2 ;;
esac
# Reject whitespace/control characters before anything uses the URL.
if [[ "$BASE" =~ [[:cntrl:][:space:]] ]]; then
  fail "base URL contains whitespace or control characters" 2
fi

[ -f "$KEYRING" ] && [ -s "$KEYRING" ] || fail "pinned keyring missing: $KEYRING" 2
[ -x "$VERIFIER" ] || fail "verifier missing or not executable: $VERIFIER" 2

PART="$(mktemp)"
trap 'rm -f -- "$PART"' EXIT

INRELEASE_URL="${BASE%/}/dists/stable/InRelease"
echo "fetch-inrelease: fetching $INRELEASE_URL"
if ! https_download_part "$INRELEASE_URL" "$PART"; then
  fail "download failed: $INRELEASE_URL" 4
fi
[ -s "$PART" ] || fail "empty InRelease response — unsigned metadata is refused" 4

echo "fetch-inrelease: verifying against pinned keyring"
if ! "$VERIFIER" --keyring "$KEYRING" --inrelease "$PART"; then
  fail "InRelease verification failed" 4
fi

if [ -n "$OUT" ]; then
  mkdir -p "$(dirname "$OUT")"
  # Same-directory rename: the verified bytes become visible atomically.
  mv -f -- "$PART" "$OUT"
  trap - EXIT
  echo "fetch-inrelease: verified InRelease saved to $OUT"
else
  echo "fetch-inrelease: verified OK (check-only, no output path given)"
fi
exit 0

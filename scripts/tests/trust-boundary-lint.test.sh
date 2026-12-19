#!/usr/bin/env bash
# Trust-boundary lint (read-only) for the Nexus runtime install flow.
#
# Part 1 — insecure-pattern scan: fails when any of these appear in
#   executable sources (bash scripts + main Kotlin runtime sources):
#     * [trusted=yes] / trusted=yes   (apt "trust this source blindly")
#     * --allow-unauthenticated       (apt signature bypass flag)
#     * AllowUnauthenticated=true     (apt config bypass)
#     * AllowInsecureRepositories=true (apt config bypass)
#     * deb http:// / deb-src http:// (cleartext apt source)
#   Documentation (*.md) is intentionally not scanned: the security notes
#   discuss these patterns as things that are rejected.
#
# Part 2 — fail-closed pin checks: fails when a known guard disappears
#   (e.g. AllowUnauthenticated=false in PackageManager.kt, the mandatory
#   EXPECTED_SHA256 in fetch-runtime.sh).
#
# Out-of-scope directories (core/native, ...) are only READ, never modified.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"

FAIL=0
SCANNED=0
PINS=0

note_fail() {
  FAIL=$((FAIL + 1))
  echo "FAIL: $1" >&2
}

# --- Part 1: insecure patterns in executable sources. ----------------------
INSECURE_PATTERNS=(
  'trusted=yes'
  '--allow-unauthenticated'
  'AllowUnauthenticated=true'
  'AllowInsecureRepositories=true'
  'deb http://'
  'deb-src http://'
)

SCAN_DIRS=(
  "$ROOT/scripts"
  "$ROOT/embedded-runtime"
  "$ROOT/core/native/android/src/main"
)

for dir in "${SCAN_DIRS[@]}"; do
  if [ ! -d "$dir" ]; then
    note_fail "scan directory missing: $dir"
  fi
done

files=()
while IFS= read -r f; do
  [ "$f" = "$SELF" ] && continue # this file contains the patterns on purpose
  files+=("$f")
done < <(find "${SCAN_DIRS[@]}" -type f \( -name '*.sh' -o -name '*.kt' \) 2>/dev/null)

if [ "${#files[@]}" -eq 0 ]; then
  note_fail "no source files found to scan — check SCAN_DIRS"
fi

for f in "${files[@]}"; do
  SCANNED=$((SCANNED + 1))
  for pattern in "${INSECURE_PATTERNS[@]}"; do
    if grep -qiF -- "$pattern" "$f"; then
      note_fail "insecure pattern '$pattern' in ${f#"$ROOT"/}"
    fi
  done
done

# --- Part 2: fail-closed pins must stay present. ---------------------------
require_pin() {
  local file="$1" needle="$2" why="$3"
  PINS=$((PINS + 1))
  if [ ! -f "$file" ]; then
    note_fail "pin file missing: ${file#"$ROOT"/} ($why)"
  elif ! grep -qF -- "$needle" "$file"; then
    note_fail "missing fail-closed pin '$needle' in ${file#"$ROOT"/} ($why)"
  fi
}

require_pin "$ROOT/core/native/android/src/main/kotlin/com/nexus/runtime/PackageManager.kt" \
  'APT::Get::AllowUnauthenticated=false' \
  "guest apt must refuse unauthenticated packages"
require_pin "$ROOT/core/native/android/src/main/kotlin/com/nexus/runtime/PackageManager.kt" \
  'Acquire::AllowInsecureRepositories=false' \
  "guest apt must refuse insecure repositories"
require_pin "$ROOT/core/native/android/src/main/kotlin/com/nexus/runtime/AptSources.kt" \
  'Cleartext/non-HTTPS apt source rejected' \
  "apt sources must fail closed on cleartext"
require_pin "$ROOT/scripts/fetch-runtime.sh" \
  'EXPECTED_SHA256 must be set' \
  "bootstrap fetch must refuse unverified downloads"
require_pin "$ROOT/scripts/https_download.sh" \
  'Refusing non-HTTPS' \
  "downloader must refuse cleartext URLs"
require_pin "$ROOT/scripts/verify-repo-signature.sh" \
  'neither gpgv nor gpg is available' \
  "signature verifier must fail closed without a tool"

echo
echo "trust-boundary lint: files=$SCANNED pins=$PINS failures=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
exit 0

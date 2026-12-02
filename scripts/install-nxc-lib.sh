#!/usr/bin/env bash
# Puts the Nexus Coin wallet library into the Android app build (the library is not committed, like libproot).
# Usage: scripts/install-nxc-lib.sh /path/to/libnexus_coin.so [abi]      (abi defaults to arm64-v8a)
# Get the library from the nexus-coin project's "Android" workflow: Artifacts -> nexus-coin-android -> jniLibs/<abi>/.
set -euo pipefail
SRC="${1:?usage: $0 /path/to/libnexus_coin.so [abi]}"
ABI="${2:-arm64-v8a}"
[ -f "$SRC" ] || { echo "no such file: $SRC" >&2; exit 1; }
WANT="nxc_version nxc_wallet_open nxc_wallet_free nxc_wallet_address nxc_client_new nxc_client_free nxc_balance nxc_send"
NM=$(command -v llvm-nm || command -v nm || true)
if [ -n "$NM" ]; then
  EXPORTED=$("$NM" -D --defined-only "$SRC" 2>/dev/null | awk '{print $3}')
  for f in $WANT; do
    echo "$EXPORTED" | grep -qx "$f" || { echo "not a Nexus Coin wallet library: $f is not exported" >&2; exit 1; }
  done
  echo "ok: all 8 wallet functions are exported"
else
  echo "warning: nm not found, could not check the exports" >&2
fi
DEST="$(cd "$(dirname "$0")/.." && pwd)/studio/android/app/src/main/jniLibs/$ABI"
mkdir -p "$DEST"
cp "$SRC" "$DEST/libnexus_coin.so"
echo "installed: $DEST/libnexus_coin.so ($(wc -c < "$DEST/libnexus_coin.so") bytes)"
echo "Now build the app as usual; Settings -> Wallet switches on when the library is present."

package com.nexus.runtime

/**
 * The single Termux repository signer this app pins for guest apt.
 *
 * Provenance (audited in `embedded-runtime/docs/bootstrap-keyring-audit.md`):
 * the bootstrap zip is SHA-256-pinned before extraction (see
 * `scripts/fetch-runtime.sh` / `scripts/ci-prepare-runtime.sh`), and inside
 * that verified zip `share/termux-keyring/termux-autobuilds.gpg` contains
 * exactly one key whose primary fingerprint is [FINGERPRINT] — the key that
 * signs the live repository InRelease (GOODSIG+VALIDSIG against both
 * configured mirrors, verified 2026-12-19). The same key is pinned
 * host-side in `scripts/termux-signing-key.gpg`.
 *
 * Guest apt is pointed at this file with `signed-by=` (see [AptSources]),
 * so a source line that does not use the pinned keyring fails class-init
 * instead of silently trusting whatever key material a mirror or future
 * bootstrap ships. If a bootstrap ever drops or renames the file, apt
 * fails closed (missing keyring) rather than falling back to unverified
 * trust.
 */
internal object TermuxSignerKey {

    /**
     * Absolute path of the single-key ring inside the guest. Termux
     * binaries hard-code PREFIX=/data/data/com.termux/files/usr, which
     * ProotExecutor binds to the runtime prefix (BootstrapManager
     * ensures the symlink layout), so this path is stable under proot.
     */
    const val GUEST_KEYRING_PATH: String =
        "/data/data/com.termux/files/usr/share/termux-keyring/termux-autobuilds.gpg"

    /**
     * Primary fingerprint of the pinned signer
     * (termux-autobuilds — the live repo signer). Compared verbatim in
     * tests; adding a second key to the ring would change the file's
     * provenance and must be a deliberate, reviewed change.
     */
    const val FINGERPRINT: String = "CC72CF8BA7DBFA0182877D045A897D96E57CF20C"
}

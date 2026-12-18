# Security / Trust Model (Phase 0)

This runtime is **not** a hardened sandbox for untrusted code.

## Current trust assumptions

- The Flutter / app layer that calls `runCommand` / `installPackages` is **trusted**.
- Bootstrap zip comes from the app assets, or from `scripts/fetch-runtime.sh`, which refuses to run without a matching `EXPECTED_SHA256`.
- proot binds `/dev`, `/proc`, `/sys` for usability (same model as Termux).

## What is protected

- Zip Slip on extraction
- Symlink destination + resolved target must stay inside prefix
- Package names and `hasBinary` names are allowlisted / quoted
- apt sources are HTTPS-only (no cleartext mirror fallback)
- Host-downloaded `.deb` files are SHA-256 checked against the fetched `Packages`
  index before `dpkg -i`; a missing or mismatching hash fails the install
- HTTP redirects are manually capped and restricted to HTTPS; package bytes are
  verified in a `.part` file before an atomic rename
- Output size is capped
- Bootstrap init is locked against concurrent races
- Timeout tries to kill process tree (best-effort)

## What is intentionally open (for now)

- Arbitrary shell commands via `runCommand` (Studio needs this)
- Network package installs via pkg/apt
- No cryptographic verification of the bootstrap at runtime (the pin is enforced when fetching: `scripts/fetch-runtime.sh` / `scripts/ci-prepare-runtime.sh`)
- PATH still includes prefix + limited native lib dir for proot loader

## Remaining repository-signature boundary

The host Python/C++ installers fetch `Packages.gz` directly over HTTPS and use
its `SHA256:` values to authenticate package bytes. They do **not** fetch or
verify Debian `InRelease` or `Release.gpg`, and no repository signing key is
pinned in this repository. Therefore the current chain is:

`HTTPS mirror -> downloaded Packages index -> same-index SHA256 -> .deb`.

A compromised/malicious mirror can replace both the index and its hashes; the
per-file hash check does not protect against that. The guest apt path may use
apt's configured signature checks, but it is not a guaranteed on-device chain
because this repository does not configure a pinned `signed-by` key for these
sources. No `gpg` subprocess is used or implied as a solution.

Minimal next slice: pin the Termux archive public key and fingerprint, fetch
`InRelease` (or `Release` plus `Release.gpg`) through the same bounded HTTPS
transport, verify the OpenPGP signature on-device with an audited Android
OpenPGP library, and only then parse the authenticated `Packages` index. Use
the same pinned key as apt's `signed-by` option and fail closed when signature
verification or key material is unavailable.

## Planned hardening (later phases)

1. Optional command allowlist / capability model for non-dev builds
2. ~~Bootstrap SHA-256 pin in `fetch-runtime.sh`~~ — done (mandatory `EXPECTED_SHA256`, fail closed)
3. Stricter mount set (drop or fake more of /proc /sys if needed)
4. Stronger process-group isolation
5. Runtime teardown / reset API

Until those land, treat this as a **developer power tool**, not a multi-tenant sandbox.

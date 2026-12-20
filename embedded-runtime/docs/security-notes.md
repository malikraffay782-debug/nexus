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
- OpenPGP verification of Debian-style repository metadata is available as a
  fail-closed building block: `scripts/verify-repo-signature.sh` (see
  “OpenPGP verification slice” below)
- The trust boundary is guarded by tests:
  `scripts/tests/trust-boundary-lint.test.sh` rejects `[trusted=yes]`,
  `--allow-unauthenticated`, `AllowUnauthenticated=true`,
  `AllowInsecureRepositories=true`, and cleartext `deb http://` sources in
  executable code, and pins the existing fail-closed guards
  (`AllowUnauthenticated=false`, mandatory `EXPECTED_SHA256`, HTTPS refusal)
- Termux `InRelease` metadata can be fetched and verified fail-closed with
  a pinned signer key: `scripts/fetch-inrelease.sh` (key:
  `scripts/termux-signing-key.gpg`, fingerprint pinned by test; see
  `bootstrap-keyring-audit.md` for how the key was verified)
- The full metadata → index chain is authenticated: `scripts/fetch-packages.sh`
  only releases the `Packages` index after its size and SHA256 match the
  entry inside the already-verified InRelease (an index path not covered by
  the signature is refused, not fetched-and-trusted)
- The Kotlin host installers (`PythonInstaller`, `CppInstaller`,
  `OfflinePythonScript`) authenticate `Packages.gz` the same way before
  parsing it: guest `gpgv` against the pinned keyring + signed size/SHA256
  equality, with trust failures aborting the install (`RepoTrustException`)
  instead of falling back to another mirror

## What is intentionally open (for now)

- Arbitrary shell commands via `runCommand` (Studio needs this)
- Network package installs via pkg/apt
- No cryptographic verification of the bootstrap at runtime (the pin is enforced when fetching: `scripts/fetch-runtime.sh` / `scripts/ci-prepare-runtime.sh`)
- PATH still includes prefix + limited native lib dir for proot loader

## OpenPGP verification slice (this PR)

Audit of the current trust boundary (files read, not modified outside this
list: `scripts/fetch-runtime.sh`, `scripts/https_download.sh`,
`scripts/ci-prepare-runtime.sh`, `core/native/.../AptSources.kt`,
`PackageIntegrity.kt`, `CppInstaller.kt`, `PythonInstaller.kt`,
`PackageManager.kt`, `SecureHttp.kt`, `OfflinePythonScript.kt`):

- **Host fetch scripts** (`scripts/*.sh`) never invoke `apt`, `gpg` or
  `gpgv`; they authenticate the bootstrap with a mandatory SHA-256 pin over
  an HTTPS-only, redirect-bounded transport (PRs #11/#12, unchanged here).
- **Guest apt** (`PackageManager.kt`) runs `apt-get`/`pkg` with
  `APT::Get::AllowUnauthenticated=false`,
  `Acquire::AllowInsecureRepositories=false`, HTTPS peer/host verification
  and redirects disabled — apt's built-in keyring verification is therefore
  *in force* for guest installs, but only against whatever keyring the
  bootstrap ships (see blocker 3).
- **Host-side installers** (`PythonInstaller.kt`, `CppInstaller.kt`,
  `OfflinePythonScript.kt`) fetch `Packages.gz` directly over HTTPS and
  authenticate `.deb` bytes against its `SHA256:` fields. They do not fetch
  or verify `InRelease`/`Release.gpg`.
- **Tool availability**: `gpgv`/`gpg` are ordinary system packages (on
  Debian/Ubuntu `gpgv` normally ships with apt), but availability is not
  guaranteed — one verified development container had `gpg` (2.4.7) without
  `gpgv`. The Android host app ships no GnuPG binary, and adding an OpenPGP
  library would be a new dependency (forbidden in this slice). Nothing in
  this PR adds a Gradle or pubspec dependency.

What was added (fail-closed, zero new dependencies):

- `scripts/verify-repo-signature.sh` verifies a clearsigned `InRelease`, or
  a detached `Release.gpg` over `Release`, against an **operator-supplied**
  pinned keyring using system `gpgv` (preferred) or `gpg`:
  - no default/ambient keyring: `--keyring` is always passed explicitly
    (gpgv consults ambient `trustedkeys.gpg` only when it is omitted) and
    `GNUPGHOME` is redirected to a throwaway directory;
  - missing **or zero-byte** signature material is rejected before any tool
    runs — an unsigned repository is an error, not a warning;
  - success requires tool exit 0 **and** non-empty `GOODSIG` + `VALIDSIG`
    status output with no `BADSIG`/`ERRSIG`/`NO_PUBKEY`/`EXPSIG`/
    `EXPKEYSIG`/`REVKEYSIG`;
  - missing `gpgv` *and* `gpg` exits with code 3 — there is no unverified
    fallback mode;
  - the script never downloads, generates or embeds key material.
- `scripts/tests/verify-repo-signature.test.sh` (26 cases) covers the
  acceptance paths for both tools plus every rejection path: missing/empty
  keyring, garbage keyring, missing/empty `InRelease`, missing/zero-byte
  `Release.gpg`, tampered `Release`, wrong signer key, mode-mixing, and the
  no-tool hard failure. Keys are generated ephemerally at run time inside a
  temp directory and never committed.
- `scripts/tests/trust-boundary-lint.test.sh` greps executable sources for
  the insecure patterns listed above and pins the fail-closed guards.

Run them locally with:

```sh
bash scripts/tests/run-all.sh          # runs every scripts/tests/*.test.sh
LIVE=1 bash scripts/tests/inrelease-verify.test.sh   # opt-in live mirror check
LIVE=1 bash scripts/tests/packages-chain.test.sh     # opt-in live mirror check
```

## Remaining repository-signature boundary (exact blockers)

The host Python/C++ installers still authenticate the chain

`HTTPS mirror -> downloaded Packages index -> same-index SHA256 -> .deb`

without an OpenPGP layer: a compromised mirror can replace both the index
and its hashes, and the per-file hash check does not protect against that.
Status of the items that close that boundary:

1. ~~**No verified upstream signing key exists in this repository.**~~ —
   **CLOSED.** The signer key is pinned in `scripts/termux-signing-key.gpg`
   (single key, fingerprint
   `CC72CF8BA7DBFA0182877D045A897D96E57CF20C`), extracted from the
   pinned-SHA256 bootstrap and proven to verify the live `InRelease`
   (`embedded-runtime/docs/bootstrap-keyring-audit.md`). The exact
   fingerprint and key count are pinned by
   `scripts/tests/inrelease-verify.test.sh`, so silent key changes fail CI.
2. ~~**Nothing fetches `InRelease`/`Release.gpg` yet.**~~ — **CLOSED for
   the scripts flow and the Kotlin installers.**
   *Scripts:* `scripts/fetch-inrelease.sh` fetches through
   `scripts/https_download.sh` and verifies with
   `scripts/verify-repo-signature.sh --keyring scripts/termux-signing-key.gpg`
   (no key override, no `--no-verify`); `scripts/fetch-packages.sh` then
   extracts the requested index path from the *authenticated* InRelease
   (paths absent from the signed SHA256 section are refused), downloads
   the index over HTTPS, and compares size + SHA256 against the signed
   values before exposing the bytes atomically. Offline fixture tests for
   both, plus opt-in `LIVE=1` end-to-end tests.
   *Kotlin installers:* `PythonInstaller.kt` and `CppInstaller.kt` now
   run the same chain via `RepoIndexAuth.kt` — fetch `InRelease` over
   HTTPS → verify it **in the guest with `gpgv --keyring`** against
   `TermuxSignerKey.GUEST_KEYRING_PATH` (require GOODSIG + VALIDSIG of
   the pinned fingerprint) → extract the signed size/SHA256 entry →
   require the downloaded `Packages.gz` bytes to match both before any
   stanza is parsed; `OfflinePythonScript.kt` does the equivalent in
   guest shell. Trust failures raise `RepoTrustException` and abort —
   only *network* failures fall through to the next mirror, so
   verification can never be bypassed by fallback. **Still open:**
   end-to-end observation of this chain on a device/proot (no APK
   builds in this environment).
3. ~~**Guest apt sources are not pinned with `signed-by=`.**~~ —
   **closed in code; on-device measurement still pending.**
   `AptSources.kt` now emits
   `deb [signed-by=/data/data/com.termux/files/usr/share/termux-keyring/termux-autobuilds.gpg] https://…`
   for both mirrors, and class-init rejects any source that is not HTTPS
   *and* not pinned to that exact path (no `[trusted=yes]`, no foreign
   keyring, no option-position tricks). The pinned file is the
   single-key ring inside the SHA-256-verified bootstrap
   (fingerprint `CC72CF8B…CF20C`, identical to
   `scripts/termux-signing-key.gpg`; both configured mirrors verified
   GOODsig/VALIDSIG against it on 2026-12-19 — see
   `bootstrap-keyring-audit.md`). If the file is ever missing, apt fails
   closed (missing keyring). **Still open:** running `pkg update` on a
   device/proot to observe the verification succeed end-to-end (no APK
   builds in this environment); the `AllowUnauthenticated=false` flags
   keep the fail-closed direction either way.
4. **The Android host cannot verify OpenPGP on-device today**: no `gpg`
   binary exists there, and an audited Android OpenPGP library would be a
   new dependency. The host installers remain HTTPS + SHA-256 chained
   until they can consume the verified metadata from (2).
5. ~~**CI does not execute `scripts/tests/*.test.sh`.**~~ — **CLOSED.**
   `native-check.yml` runs `bash scripts/tests/run-all.sh` on every
   push/PR under `scripts/**`, `embedded-runtime/**`, `core/**` and
   `studio/android/**`, alongside the fail-closed `fetch-runtime.sh`
   guard and the Kotlin unit tests.

## Planned hardening (later phases)

1. Optional command allowlist / capability model for non-dev builds
2. ~~Bootstrap SHA-256 pin in `fetch-runtime.sh`~~ — done (mandatory `EXPECTED_SHA256`, fail closed)
3. Stricter mount set (drop or fake more of /proc /sys if needed)
4. Stronger process-group isolation
5. Runtime teardown / reset API
6. ~~Pin the Termux archive signing key~~ — done (`scripts/termux-signing-key.gpg`,
   fingerprint-pinned by test); ~~fetch and verify `InRelease` in the host
   fetch flow~~ — done for scripts (`scripts/fetch-inrelease.sh` +
   `scripts/fetch-packages.sh`); ~~add `signed-by=` to the guest apt
   sources~~ — done (`AptSources.kt` pins
   `share/termux-keyring/termux-autobuilds.gpg`, tests enforce it);
   ~~adopt the authenticated index chain in the Kotlin host installers~~
   — done (`RepoIndexAuth.kt` + installers, tests enforce the chain);
   remaining: measure `pkg update` and installer verification on a device

Until those land, treat this as a **developer power tool**, not a multi-tenant sandbox.

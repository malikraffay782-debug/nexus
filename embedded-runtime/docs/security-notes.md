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
bash scripts/tests/trust-boundary-lint.test.sh
bash scripts/tests/verify-repo-signature.test.sh   # GPGV=/path/to/gpgv also honoured
```

## Remaining repository-signature boundary (exact blockers)

The host Python/C++ installers still authenticate the chain

`HTTPS mirror -> downloaded Packages index -> same-index SHA256 -> .deb`

without an OpenPGP layer: a compromised mirror can replace both the index
and its hashes, and the per-file hash check does not protect against that.
Closing that boundary is blocked on exactly these items:

1. **No verified upstream signing key exists in this repository.** A pinned
   keyring requires the Termux archive public key fingerprint verified
   out-of-band from independent trusted sources; fabricating or pinning an
   unverified key is forbidden, so no key is shipped and none is trusted by
   default.
2. **Nothing fetches `InRelease`/`Release.gpg` yet.** Once (1) lands, the
   next slice is: fetch the metadata through `scripts/https_download.sh`,
   verify it with `scripts/verify-repo-signature.sh --keyring <pinned>`,
   and only then parse the authenticated `Packages` index — failing closed
   at every step.
3. **Guest apt sources are not pinned with `signed-by=`.**
   `core/native/.../AptSources.kt` emits plain `deb https://…` lines, so
   guest apt trusts whatever keyring the bootstrap ships; the bootstrap
   keyring contents are not audited in this PR, and that file lives outside
   this PR's scope (`core/native/`).
4. **The Android host cannot verify OpenPGP on-device today**: no `gpg`
   binary exists there, and an audited Android OpenPGP library would be a
   new dependency. Until (1)–(2) exist, the host installers remain
   HTTPS + SHA-256 chained as described above.
5. **CI does not execute `scripts/tests/*.test.sh`** (workflow changes are
   out of scope for this PR); they are run manually as shown above.
   `native-check.yml` still runs the fail-closed `fetch-runtime.sh` guard
   and the Kotlin unit tests on every change under `scripts/**` and
   `embedded-runtime/**`.

## Planned hardening (later phases)

1. Optional command allowlist / capability model for non-dev builds
2. ~~Bootstrap SHA-256 pin in `fetch-runtime.sh`~~ — done (mandatory `EXPECTED_SHA256`, fail closed)
3. Stricter mount set (drop or fake more of /proc /sys if needed)
4. Stronger process-group isolation
5. Runtime teardown / reset API
6. Pin the Termux archive signing key (verified out-of-band), fetch and
   verify `InRelease` in the host fetch flow, and add `signed-by=` to the
   guest apt sources

Until those land, treat this as a **developer power tool**, not a multi-tenant sandbox.

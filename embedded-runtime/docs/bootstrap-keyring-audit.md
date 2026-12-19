# Bootstrap apt keyring audit (2026-12-19)

Answers the open question behind blocker 3 of `security-notes.md`: **does the
Termux bootstrap actually ship apt trust material, and does that material
verify the live repository?**

## Method

- Artifact: `bootstrap-aarch64.zip` for tag
  `bootstrap-2026.11.01-r1+apt.android-7`, fetched over HTTPS from
  `github.com/termux/termux-packages/releases` — the exact URL used by
  `scripts/fetch-runtime.sh` / `scripts/ci-prepare-runtime.sh`.
- SHA-256 verified **before extraction** against the value pinned in
  `scripts/ci-prepare-runtime.sh`:
  `5a1429b6c68ee3bdc17b5fd6e47ba42933ec924cd7283fe74992574e1d5badae`
  — matched (33,095,305 bytes). Nothing below was read from an unverified
  artifact.
- Live `InRelease` fetched 2026-12-19 over HTTPS from
  `https://packages-cf.termux.dev/apt/termux-main/dists/stable/InRelease`
  (the first source in both the bootstrap `sources.list` and
  `AptSources.kt`).
- Signature checked with GnuPG 2.4.7 using a **fresh `GNUPGHOME`** and an
  explicit `--keyring` built only from the bootstrap's own key files (no
  ambient keyring, mirroring `scripts/verify-repo-signature.sh` semantics).

## Findings

### 1. apt configuration is clean

| Path in bootstrap | Content |
|---|---|
| `etc/apt/sources.list` | `deb https://packages-cf.termux.dev/apt/termux-main/ stable main` (HTTPS) + a commented HTTPS alternative — **no cleartext, no `[trusted=yes]`** |
| `etc/apt/sources.list.d/` | empty |
| `etc/apt/apt.conf.d/` | **empty** — no `AllowInsecureRepositories`, no `AllowUnauthenticated`, no bypass options |
| `etc/apt/preferences.d/` | empty |
| `etc/apt/trusted.gpg.d/` | **empty** (see finding 2) |

`AptSources.kt`'s two HTTPS sources match this configuration style (the
bootstrap activates the `packages-cf` mirror; `AptSources.kt` activates both).

### 2. Key material ships under `share/termux-keyring/`, not in apt's trust directory

- The zip's `etc/apt/trusted.gpg.d/` directory exists but contains **no
  files**.
- dpkg's manifest (`var/lib/dpkg/info/termux-keyring.list`, package
  `termux-keyring` 3.14, arch `all`) records **eight** `.gpg` files under
  `usr/etc/apt/trusted.gpg.d/` — i.e. the package intends keys to be in
  apt's default trust path.
- dpkg's `md5sums` for the package contains **zero** `etc/apt` entries; it
  covers only the `share/termux-keyring/` copies, whose checksums match the
  files in the zip (verified for `termux-autobuilds.gpg`, and the same
  files are what the audit used).

So as shipped, **apt's default trust directory is empty**; the same key
material is present at `share/termux-keyring/`.

### 3. Shipped key inventory (from the verified zip)

| File | Primary fingerprint | Role |
|---|---|---|
| `termux-autobuilds.gpg` | `CC72CF8BA7DBFA0182877D045A897D96E57CF20C` | **Termux Releases (automatic builds) — the live repo signer** |
| `2096779623.gpg` | `08A50EEBB629B189…` (4096) | maintainer key |
| `agnostic-apollo.gpg` | `BCCC0287E9DCCAED…` (4096) | maintainer key |
| `grimler.gpg` | `B0076E490B71616B…` (2048) | maintainer key |
| `kcubeterm.gpg` | `6F7DD85B65C5A5DE…` (2048) | maintainer key |
| `landfillbaby.gpg` | `8F688A3DB7869BFE…` (4096) | maintainer key |
| `mradityaalok.gpg` | `5A52117417798AC7…` (4096) | maintainer key |
| `thunder-coding.gpg` | `FDD928D965207016…` (Ed25519) | maintainer key |
| `termux-pacman.gpg` | `389CEED64573DFCA…` (3072) | pacman-only (not in apt trust set) |

(Short fingerprints as printed by `gpg --show-keys --with-colons`; full
fingerprints are reproducible with the commands below.)

### 4. The shipped keys DO verify the live repository metadata

`InRelease` (clearsigned, fetched 2026-12-19) verified against a keyring
built from the eight apt-trusted files above:

```
[GNUPG:] GOODSIG 5A897D96E57CF20C Termux Releases (Termux automatic builds) <contact@termux.dev>
[GNUPG:] VALIDSIG CC72CF8BA7DBFA0182877D045A897D96E57CF20C 2026-12-19 …
```

Exit status 0. The signer is `termux-autobuilds.gpg` exactly as shipped in
the zip. (`gpg` additionally prints "This key is not certified with a
trusted signature" — that is an ownertrust statement, not a validity
failure; the signature itself is cryptographically valid.)

### 5. Guest-side tooling and TLS anchor exist

- `bin/gpgv` — real aarch64 ELF (Android linker64, NDK r30, API 24):
  apt's verifier binary ships with the bootstrap.
- `bin/apt`, `bin/apt-get`, `bin/dpkg` present (Termux-prefixed builds).
- `etc/tls/cert.pem` present — matches the `SSL_CERT_FILE` /
  `CURL_CA_BUNDLE` values `PackageManager.kt` exports for guest apt.

## What this means for the trust boundary

**Closed by this audit (evidence now on file):**

1. The bootstrap's key material is authentic (pinned-SHA zip) and
   **cryptographically verifies the current live `InRelease`** — there is
   no need to invent or fetch an external "Termux key": the verified
   artifact already contains the correct signer key.
2. The bootstrap apt configuration contains no `[trusted=yes]`, no
   cleartext source, and no insecure apt options.
3. The guest has `gpgv` and a TLS anchor, so a fail-closed verification
   chain is *possible* on-device with zero new dependencies.

**Remaining gap (precise form of blocker 3):**

- As shipped, apt's default trust directory (`etc/apt/trusted.gpg.d/`)
  is **empty**, and neither `AptSources.kt` nor `PackageManager.kt` in
  this repository installs a keyring or adds a `signed-by=` option.
  Whether guest `apt-get` therefore verifies signatures **at runtime**
  cannot be established from the zip alone — it must be measured
  on-device (or inside proot). The fail-closed flags
  (`APT::Get::AllowUnauthenticated=false`,
  `Acquire::AllowInsecureRepositories=false`) mean the safe direction is
  guaranteed: if no key is found at runtime, apt rejects the repository
  instead of trusting it blindly.
- **Next slice:** copy/pin the `termux-autobuilds` key (fingerprint
  `CC72CF8BA7DBFA0182877D045A897D96E57CF20C`, taken from the
  pinned-SHA bootstrap — not from memory) into a repository-controlled
  keyring path, reference it with `signed-by=` in the guest sources, and
  confirm on-device that `apt-get update` reports verified signatures.

## Reproduction

```sh
TAG=bootstrap-2026.11.01-r1+apt.android-7
SHA=5a1429b6c68ee3bdc17b5fd6e47ba42933ec924cd7283fe74992574e1d5badae
curl -fLO "https://github.com/termux/termux-packages/releases/download/$TAG/bootstrap-aarch64.zip"
echo "$SHA  bootstrap-aarch64.zip" | sha256sum -c -
unzip -q bootstrap-aarch64.zip -d root
cat root/etc/apt/sources.list
ls root/etc/apt/trusted.gpg.d/          # empty
cat root/var/lib/dpkg/info/termux-keyring.list | grep trusted.gpg.d
cat root/share/termux-keyring/*.gpg > keyring.gpg
curl -fsS -o InRelease https://packages-cf.termux.dev/apt/termux-main/dists/stable/InRelease
gpgv --keyring "$PWD/keyring.gpg" InRelease   # or gpg --no-default-keyring --keyring … --verify
```

## Not covered here

- On-device runtime state (what apt actually sees after bootstrap
  extraction and any app-side setup).
- Host-side installers (`PythonInstaller.kt` / `CppInstaller.kt` /
  `OfflinePythonScript.kt`) — they do not use apt at all; their
  HTTPS + SHA-256 chain and the InRelease fetch+verify wiring remain
  tracked in `security-notes.md` (blockers 1–2).
- Mirror compromise analysis: a malicious mirror serving a differently
  signed `InRelease` fails verification only once the `signed-by` pin
  above is in place.

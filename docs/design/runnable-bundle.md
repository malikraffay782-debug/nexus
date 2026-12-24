# Runnable bundle export / import — design (draft)

Status: **proposal for review. No code yet.**
Date: 2026-12-17. Builds on the zip export (`ProjectExportPlugin`, PR #6).

## 1. Goal

Let a user move a Nexus project to another Nexus Studio install and run it
there with one import, without manual setup.

Zip export (done) only moves the files. A runnable bundle also records what
the project needs to run (language, entry file, packages) and checks it on
import.

## 2. Non-goals (v1)

- **No Python/proot runtime inside the bundle.** The runtime is roughly
  hundreds of MB, and it is per device: `BootstrapManager` hard-codes the
  Termux `PREFIX`, and the runtime is downloaded and installed on each phone.
  A bundle that carried it would be huge and would fail on other devices.
- **No standalone APK generation.** That is a separate, much larger project.
- **No signing or DRM.** Bundles are plain data; see §6 for the trust model.

## 3. Format

A bundle is a normal `.zip` with a new extension, `.nexusbundle`. It contains:

```
bundle.json          manifest (below)
project/...          the project folder, copied as-is
```

`bundle.json` (v1):

| Field | Meaning |
|---|---|
| `format` | `"nexus-bundle"` (constant) |
| `formatVersion` | `1`. Importers reject higher versions with a clear message. |
| `appVersion` | Studio version that wrote it (informational) |
| `createdAt` | UTC ISO-8601 |
| `project.name` | Display name |
| `project.type` | `game` or `app` (existing `ProjectType`) |
| `run.language` | Active language, e.g. `python` |
| `run.entry` | Entry file relative to project root, e.g. `src/main.py` |
| `packages` | List of package names the project needs (see §5) |
| `files` | Map of `path -> sha256`, for integrity checks on import |

Excluded from the bundle: `.nexus/` runtime state and caches, anything under
`cache/`, and symlinks (same rule as `ProjectZipper`).

## 4. Export

1. Build `bundle.json` in Dart from `Project` + `ProjectSettings`.
2. Hash every file in `project/` (sha256). Zip them with the existing
   `ProjectZipper` rules: symlinks skipped, file/size caps, atomic write.
3. Share through the existing share-sheet path (`com.nexus/export`).

Export needs no runtime, so it works even before "Initialize runtime".

## 5. Packages

**Gap found while writing this:** a project does not record which packages it
uses. `PackageManager` installs into the shared runtime, so there is no
per-project list today.

Proposed: add `packages` to `ProjectSettings` (list of validated names, same
regex as `PackageManager.validateName`). Filled by the Package installer UI
when the user installs one for the project. The bundle copies this list.

Until that exists, `packages` is empty and the importer tells the user the
project may need packages it does not know about.

## 6. Import and trust

Importing extracts data. It must **never run code** by itself.

Validation before anything is written:

- `bundle.json` present, `format` and `formatVersion` supported.
- Every zip entry is inside `project/` (zip-slip check), no symlinks, no
  absolute or `..` paths.
- Size and file-count caps (same as export).
- Every file's sha256 matches `files`. Mismatch = reject.
- `run.entry` exists in the extracted files.

On success:

- New project id is generated (never reuse the source id), so importing twice
  creates two projects and never overwrites one.
- Project is created in the normal projects root via `ProjectRepository`.
- The user sees a confirmation screen: name, language, entry, package list,
  and a warning that the project is code that will run on this device.

**First run is always user-initiated.** Import never auto-runs code. The
existing run gate (`confirmRunWithUnsavedChanges`) is used, and a first-run
prompt for imported projects is added.

## 7. Packages on import

If `packages` is non-empty, the importer offers "Install required packages"
through the existing `PackageManager.install` path (needs network and a
ready runtime). Running without them shows the normal import error. Import
itself does not need the network.

## 8. Entry point to receive bundles

- In-app: "Import bundle" button in the projects list (file picker).
- Android: intent filter for `ACTION_VIEW` on `.nexusbundle` and
  `application/zip` with that extension, so tapping a bundle in a file manager
  or chat app opens Nexus. Filter added to `AndroidManifest.xml`.

## 9. Phases

1. **P1 — Manifest + export.** `bundle.json` writer (pure Dart), tests for the
   manifest and hashing. Export button uses it.
2. **P2 — Validation + import (no packages).** Zip reader with all checks in
   §6, unit tests with malicious zips (zip-slip, symlink, bad hash, wrong
   format version). Import button and confirmation screen.
3. **P3 — Packages.** `ProjectSettings.packages`, installer UI writes it,
   importer offers install.
4. **P4 — Android open-with intent.**

Each phase is a separate PR with CI (`flutter-check`, `native-check`).

## 10. Open decisions (need owner input)

1. **Confirm no runtime in the bundle** (§2). Recommended: yes.
2. **Packages on import:** ask every time, or remember a per-user choice?
   Recommended: ask every time.
3. **Extension:** `.nexusbundle` (recommended) or plain `.zip`? — **decided in code:** export defaults to `.nexusbundle`; import accepts both.
4. **Bundle from other apps (P4):** wanted in v1, or later?

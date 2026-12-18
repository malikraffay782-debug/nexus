# Nexus

**Mobile game + code studio** on device: Flutter Studio UI, embedded Linux (proot) for Python/tools, and a **3D-oriented scene foundation** you fill yourself.

- **Repo:** https://github.com/malikraffay782-debug/nexus  
- **Where we are right now:** see **§0** (agent handoff, read first)  
- **Bug hunt / security audit:** see **§11** and **§12**  
- **Package ID:** `com.nexus.studio`  
- **Min SDK 26 · Target 34 · Compile 35** · primary ABI `arm64-v8a`

This README is for **humans and agents** continuing the project. Prefer small steps; do not treat the 3D stack as “done.”

---

## 0. Current status (agent handoff — read this first)

*Last updated: 2026-12-16. Update this section at the end of every working session.*

**Snapshot**

| Area | State |
| --- | --- |
| App | Flutter Studio + embedded proot runtime (Python + optional C++17 `clang++`). Projects, file tree, code editor, run panel, Language Manager (Settings), and scene editor (Soft/NDC/GPU) all working. |
| 3D | Scene view defaults to CPU wireframe (`CustomPainter`, Soft↔NDC). Optional GPU path (`SceneGl`) renders via GLES2 with LRU mesh cache, node/vertex/index caps, and CPU fallback. Play loop runs 60Hz fixed-timestep physics + interpolation (`ScenePlayController` / `ScenePlayState`, 60fps paint throttle). |
| CI | `Flutter check`, `Native check` (Kotlin compile + JUnit) and `Wallet check` green on `main` (`748401e`). `audit-deep.yml` is red only on 44 info-level lints (38 `material.dart` deprecations, 6 unnecessary imports) plus `dart format` drift; no errors or warnings. `build-debug-apk.yml` is manual. Flutter pinned to **3.50.2**. |
| Bugs | §11 list: all FIXED except **B25** (GPU mesh, intentional foundation gap). 2026-12-17 APK field report: **B30** (`@nexus:` bridge lost commands), **B31** (respawn forced Z=0), **B32** (GL drew wrong nodes when a mesh was missing), **B33** (Runtime tab never auto-checked) — all FIXED in §11.8, pending device verification. |
| Security | §12: proot download sha256-pinned, proot `.so` files untracked, workflows run with `contents: read`. |
| APK | Not built for latest `main` yet. Build only when the owner says "APK ready karo". |

**What was done most recently (newest first)**

1. **Project zip export (Option 1):** Workspace app bar has an *Export project* button. Native `ProjectExportPlugin` (`com.nexus/export`) zips the project folder off the main thread (symlinks skipped, max 5000 files / 200 MB, atomic write to `cache/exports/`) and opens the Android share sheet via FileProvider. Dart `ProjectExporter.zipFileName` makes a safe file name. Tests: `ProjectZipperTest.kt`, `project_exporter_test.dart`. Not yet verified on a device.
1. **APK field-report fixes (B30–B33, §11.8):** Scene `@nexus:` bridge now ingests only new stdout (line-carry buffer, no cursor against a trimmed window), so commands past 64 KB and commands split across native flushes run; respawn without a checkpoint restores spawn Z; GL pass 2 draws the first N drawable nodes instead of an index prefix; Runtime tab auto-checks status once after first frame. Regression tests: `spawn_z_respawn_test.dart`, rewritten `live_bridge_buffer_test.dart`.
2. **Stop latch fix + native CI (`748401e`):** `StopGate` scopes the stop flag to a run (idle stop expires after 5 s and fires once), so one Stop no longer cancels every later run. Checkpoint save errors are caught in `scene_play_controller.dart`. New `native-check.yml` compiles Kotlin and runs `StopGateTest` (5 JUnit tests). `wallet-check.yml` pinned to Flutter 3.50.2 with `contents: read`. README GPU notes synced.
3. **GPU play camera ID + Language Manager polish (`b5bba89`, `c598d74`, `18759dd`):** Fixed GPU play-follow to pass the selected camera node ID instead of scene filename; wired `LanguageManagerScreen` (Python + C++17) into Settings navigation.
4. **Edit UI performance (`b9774d2`):** Restored edit UI rebuilds without full `setState` flood and cached `Listenable.merge` in `workspace_scene_tab.dart`.
5. **60Hz fixed-timestep physics + interpolation (`2c926c1`):** Added 60Hz fixed-timestep accumulator (max 5 steps/frame), `_prevPositions` / `setInterpolation(alpha)`, and 60fps paint throttle.
6. **Optional C++17 (`clang++`) & proot timeout (`CppInstaller.kt`, `ProotExecutor.kt`):** Added C++17 installation path and increased proot max timeout to 15 minutes.
7. **3D core integration + `scene_sprite_cache.dart` + partial `widgets.dart` migration:** Soft/NDC/GPU selector, `SceneGlBridge` matrix parity, VBOs, texture clamp (360×640 default), and partial migration off `material.dart`.

**Not done yet (do not describe as finished)**

* GL spike / `SceneGlRenderer` / `SceneGlPlugin` have not been measured on a real phone (fps, PSS, GPU name, `dispose()` 1.5s thread-join check). Needs an APK.
* GPU mesh pipeline now has flat directional + ambient lighting and texture upload, but is not yet measured on a real device.
* Runnable bundle export (project + runtime). Zip export is done (see §0 "most recently").
* Remaining `package:flutter/material.dart` deprecation cleanup and `dart format` drift.

## 1. Product goal

Ship a practical **on-device studio** toward Unity-class capability **step by step**, with main focus on **3D**:

1. Stable Python run + project files + workspace  
2. Installable languages/packages on demand  
3. Strong camera / transform / scene foundation  
4. Real 3D loop + nodes that matter  
5. In-app run; later export/package flows  
6. Flexible workspace (folders, notes) with sandbox allow-lists  

**2D is secondary** — only when it supports the 3D path or stability.

### Stage philosophy (important)

New game scenes start as a **dark empty void**:

- No ground plane, no default level geometry, no forced 3D props  
- Grid **off** by default (user can toggle)  
- **You** add sprites, cameras, meshes, assets as the game needs  

NDC / soft projection, frustum cull, and matrices are **tools in the studio**, not a pre-built world.

---

## 2. Architecture

| Layer | Role |
|-------|------|
| **Flutter Studio** | Projects, editor, Scene / Code / Assets, play preview |
| **MethodChannel** `com.nexus/runtime` | Initialize runtime, run project, packages |
| **Kotlin + proot** | Bootstrap, Python, mount `projects/<id>` → `/home/project` |
| **Scene (Dart)** | Scene JSON, nodes, soft/NDC project, play sample loop |
| **Run (Python)** | `src/main.py` + `scene_draw.py` (ASCII / foundation) |

**Rule:** frame loop and scene chrome stay on **Flutter**. proot is for **code and tools**, not GPU Linux rendering.

### Paths

| Side | Path |
|------|------|
| Projects (Flutter) | app documents `/projects` |
| Guest mount | `/home/project` |
| Entry run | `python3 src/main.py` |

---

## 3. Repo layout (where things live)

```
nexus/
├── README.md
├── .github/workflows/
│   ├── flutter-check.yml                  ← push: analyze + test (no APK)
│   ├── native-check.yml                   ← push: Kotlin compile + JUnit (no APK)
│   ├── audit-deep.yml                     ← manual deep audit (no APK)
│   ├── build-debug-apk.yml                ← APK: workflow_dispatch ONLY
│   └── wallet-check.yml                   ← NXC wallet checks (owned separately)
├── core/native/…                          ← Kotlin runtime / proot / bootstrap
├── studio/                                ← Flutter app
│   ├── android/                           ← Manifest, MainActivity, native libs
│   │   └── app/src/main/kotlin/com/nexus/studio/gl/   ← GLES2 spike (render only, not proot)
│   └── lib/
│       ├── main.dart / app.dart
│       ├── core/                          ← router, theme, shell
│       ├── services/                      ← embedded_runtime bridge
│       └── features/
│           ├── projects/                  ← list / create / project model
│           ├── runtime_debug/             ← Initialize, Install Python, debug, GL spike button
│           ├── gl_spike/                  ← debug screen: native GL texture + fps/PSS
│           ├── settings/
│           └── workspace/
│               ├── presentation/
│               │   └── workspace_screen.dart   ← tabs + Run button + run panel host
│               ├── scene/
│               │   ├── scene_model.dart        ← SceneDoc, SceneNode, types
│               │   ├── scene_project.dart      ← soft / NDC projection
│               │   ├── scene_renderer.dart
│               │   └── scene_service.dart      ← load/save scene JSON
│               ├── files/
│               │   ├── workspace_paths.dart    ← sandbox allow-list (keep safe)
│               │   ├── workspace_files_*.dart
│               │   └── …
│               ├── run/
│               │   ├── run_session.dart
│               │   ├── run_session_controller.dart
│               │   └── run_gateway.dart
│               └── widgets/
│                   ├── workspace_scene_tab.dart  ← scene UI, play, phone docks
│                   ├── workspace_code_tab.dart
│                   ├── run_output_panel.dart     ← adaptive run console
│                   ├── run_guard.dart            ← unsaved-changes before Run
│                   ├── code_editor_panel.dart
│                   └── file_tree_panel.dart
└── scripts/
```

**Quick map for common work**

| Task | Primary files |
|------|----------------|
| Run panel / landscape height | `widgets/run_output_panel.dart`, `presentation/workspace_screen.dart` |
| Scene editor / play / inspector | `widgets/workspace_scene_tab.dart` |
| Projection / camera matrices | `scene/scene_project.dart`, `scene/scene_model.dart` |
| Path sandbox | `files/workspace_paths.dart` (`topDirs` + `rootFiles`) |
| File tree / root notes | `widgets/file_tree_panel.dart`, `files/workspace_file_service.dart` |
| proot / Python bootstrap | `core/native/…`, `runtime_debug/` |
| GL spike (GPU path) | `studio/android/app/src/main/kotlin/com/nexus/studio/gl/*.kt`, `features/gl_spike/gl_spike_screen.dart` |
| CI / audit | `.github/workflows/*.yml`, `scripts/ci-prepare-runtime.sh` |
| Unsaved guard before Run | `widgets/run_guard.dart` |
| Run session / panel close | `run/run_session_controller.dart` (`clear` vs `detach`) |

---

## 4. Scene / 3D foundation (current, partial)

| Piece | Status | Covered by tests? |
|-------|--------|-------------------|
| Scene JSON + nodes (sprite/camera, z, zDepth, fov, near, far) | Yes | Yes (`scene_model_test`) |
| Soft projection (default, low-end) | Yes | Yes (`scene_project_test` + golden) |
| NDC look **+Z** perspective (`w=+depth`) + lateral cull | Yes | Yes (sign + frustum + golden) |
| NDC size scale from 1/depth (not soft mix) | Yes | Yes |
| Camera rx/ry/rz orient NDC view matrix | Yes | Partial (rotated frustum test) |
| Node rotation rx/ry/rz on stage + handles | Yes | UI only (no widget test) |
| AABB frustum (flat + zDepth) | Yes | Yes |
| **ScenePlayState** real dt + steer XY+Z; draw sort by depth | Yes | Yes (`scene_play_state_test`) |
| Stick release does **not** snap Player back | Yes | Yes |
| Camera follows Player **runtime** center in play | Yes | Code path; on-device visual TBD |
| Mesh ids + wireframe + projected box/planar (crate/sword/chest) | Yes | Yes (`scene_mesh_wire_test`, `projectForWire`) |
| `scene_draw.py` asset + preferred camera | Yes | Python golden on CI |
| GLES2 texture spike (native rotating cube) | **Spike only** (compiles in CI, not run on device) | CI Kotlin compile |
| Full Unity camera / GPU mesh / animation | **No** | — |
| Auto ground / default level | **No** (by design) | — |

Play modes: **Soft** (default) or **NDC**. New cameras default to `z=-240` so sprites at `z≈0` sit in front of near. Shared Dart↔Python transform is **partial** (visibility golden), not full matrix parity for every rotation.

---

### 4b. GL spike (GPU path, experimental)

Goal: prove a cheap native OpenGL ES 2.0 path before building a real mesh pipeline.

- **Where:** `GlSpikeRenderer.kt` (EGL14 + GLES2 render thread), `GlSpikePlugin.kt` (channel `com.nexus/gl_spike`: `create` / `stats` / `dispose`), registered in `MainActivity.kt`. Flutter side: `features/gl_spike/gl_spike_screen.dart`, reached from Runtime debug → **GL spike**.
- **How it shows up:** Kotlin draws into a `SurfaceTexture`; Flutter displays it with a `Texture` widget. No PlatformView, no extra package (GLES ships with Android, ~0 install-size cost).
- **Low-end choices:** 512×512 texture (hard cap 1024), ~30 fps cap, one VBO + one IBO uploaded once, no per-frame allocation, RGBA8888 + 16-bit depth. RGB565 is a possible later optimisation.
- **Boundary:** rendering only. proot/Python never touches the GPU.
- **Camera convention (verified by `test/scene_gl_bridge_test.dart`):** the Dart scene (stage: x right, y down, z forward) already produces a GL-compatible clip space (`w = +depth`, NDC z −1…+1), so `SceneGlBridge.writeMvp` uploads `viewProjectionMatrix()` as-is with **no axis flip**. Front faces that are CCW from outside stay CCW on screen: use `GL_CCW` + back-face culling. (An earlier note here said `GL_CW`; that was wrong.)
- **Still to do:** run on a real low-end phone and record GPU name, fps and app PSS (shown on the spike screen); only then design mesh upload (indexed VBO, send once; per frame only a 16-float MVP).

---

### 4c. SceneGl (scene-view GPU path, added by owner in `1781ad3`)

- **Where:** `SceneGlRenderer.kt`, `SceneGlPlugin.kt` (channel `com.nexus/gl_scene`: `create`, `syncFrame`, `uploadMesh`, `unloadMeshes`, `dispose`), Dart `scene_gl_controller.dart`.
- **Low-end design already in place:** aspect-fit target, 360×640 by default (long side 640; clamped to 64…1024 per axis and ≤409,600 px by the same rule in Dart and Kotlin, so the size asked for is the size created), ~30 fps cap, max 128 nodes, max 16 cached meshes, max 2048 vertices / 4096 indices per mesh, LRU mesh cache, pre-allocated matrices. The packer builds the view-projection once per frame and reuses its buffer + mesh table; the Scene tab uploads each custom mesh's VBOs once per GL context (`isMeshUploaded`) instead of every ~33 ms.
- **State:** plugin registered in `MainActivity`; `SceneGlController` is **wired into the Scene tab** behind a default-OFF **Soft / NDC / GPU** mode selector in the stage toolbar (Soft first, GPU falls back to Soft + snackbar), with lifecycle pause/resume, ~30 fps sync cap in play, content-key dedupe and a CPU fallback + snackbar on any error. The native texture is the stage **background**, not a replacement for the canvas: edit chrome, gestures and the play HUD stay on top (the GPU path has no textures/lighting — solid-colour meshes only — while the editor grid is drawn as a Canvas overlay on top of the texture, so Soft/NDC/GPU look alike), and picking Soft/NDC drops the GPU preview so only one renderer is ever active.
- **Audit 2026-12-05:** see §12 (G1–G9). A syntax error in the controller had turned `Flutter check` red on `1781ad3`; fixed in commit `fix(gl)`.
- **Unified payload (Dart packs, Kotlin only draws via `syncFrame`):** `scene_gl_frame.dart` — `SceneGlFramePacker.pack(cam, doc, play)` returns one reusable `Float32List`: 16 floats view-projection, then per node 21 floats (model 16 column-major, rgba 4, mesh-table index 1) plus a small mesh-id table. Dart owns all conventions: node `(x, y)` is the **top-left** of its bounds (mesh placed at the bounds centre), `z` is the slab centre, flat nodes get 8 px thickness, `model = T · Rz·Ry·Rx · diag(w, −h, −d)` (proper rotation, so `GL_CCW` + back-face culling is correct), positive `rz` is clockwise like the editor. `fitStageCam(doc)` frames the whole stage plane. Covered by `scene_gl_frame_test.dart` (parity with CPU `toNdc`, winding for several rotations, rz direction, caps, buffer reuse) and `scene_gl_matrix_test.dart` (real doc + camera node → pack → `SceneGlBridge.writeMvp` → NDC matches the CPU projection for every corner, with a rotated camera and in play-follow). Kotlin consumes this payload (`SceneGlRenderer.updateFrame`) and keeps no camera/model math of its own (G7).
- **Known gaps:** no on-device fps/PSS numbers yet — that still needs an APK on a 2 GB phone (§10b).

---

## 5. UI stability (landscape / short height)

Implemented so daily use on phones in landscape does not bury the stage or code editor.

| Area | Behavior | File |
|------|----------|------|
| **Run output panel** | Height from available space (keyboard-aware): ~110 / 140 / 170 / 200. Compact header when short. | `widgets/run_output_panel.dart` → `heightFor()` |
| **Code tab Files sheet** | On short/landscape height, sheet height is capped instead of always 70% of screen. | `widgets/workspace_code_tab.dart` |
| **Scene phone inspector** | ~120–158 px depending on screen height. | `widgets/workspace_scene_tab.dart` → `_phoneInspector` |
| **Scene points pad** | ~180–320 px depending on screen height. | `widgets/workspace_scene_tab.dart` → `_pointsControlPad` |
| **Scene wide layout** | Side-by-side sidebar only if width ≥ 560 **and** height ≥ 300; else stacked phone layout. | `widgets/workspace_scene_tab.dart` build |
| **Zero-size scene guard** | `doc.width/height <= 0` → safe aspect; no NaN scale | `widgets/workspace_scene_tab.dart` → `_buildCanvas` |
| **Play ticker race** | Dispose old ticker before start; tick ignores if not playing | `widgets/workspace_scene_tab.dart` → `_togglePlay` |

AndroidManifest already allows orientation changes (`configChanges` includes orientation/screenSize). App does **not** lock to portrait.

---

## 5b. Workspace paths & flexibility

Sandbox stays closed; allow-lists grow **deliberately**.

| Rule | Detail |
|------|--------|
| **Top folders** | `src`, `assets`, `scenes`, `screens`, `notes` only |
| **Nested folders** | Allowed under those tops, max depth **8** (list + resolve) |
| **Root files** | Only `README.md` and `NOTES.md` at project root (not arbitrary root listing) |
| **Rejected** | `..`, absolute paths, empty segments (`a//b`), trailing `/`, symlinks, names with bad chars |
| **UI** | Files panel → note icon → “Add README.md / NOTES.md” when missing |

Primary code: `files/workspace_paths.dart`, `files/workspace_file_service.dart`, `widgets/file_tree_panel.dart`.

---

## 6. Build & APK (compute-safe)

**APK CI does not run on every push.**  
Workflow: `.github/workflows/build-debug-apk.yml` → **`workflow_dispatch` only**.

- Code push → no APK  
- APK only when someone **explicitly** runs the workflow (or asks for “APK ready”)

**Light CI on push** (studio paths): `.github/workflows/flutter-check.yml`  
→ `flutter analyze` + `flutter test` + python projection golden only (no APK).

**Workflows (all use `permissions: contents: read`; Flutter pinned to `3.50.2` in the first three):**

| Workflow | Trigger | What it does | Cost |
|----------|---------|--------------|------|
| `flutter-check.yml` | push / PR on `studio/**` | analyze (`--no-fatal-infos`), tests, python golden | small |
| `native-check.yml` | push / PR on `core/**`, `embedded-runtime/**`, `scripts/**`, `studio/android/**` | Kotlin `compileDebugKotlin` + `testDebugUnitTest` (`StopGateTest`), no APK | medium (~6 min) |
| `audit-deep.yml` | **manual** | secret scan (tree + full history, prints names only), shellcheck, workflow YAML parse, python golden, strict analyze (`--fatal-infos`), `dart format` drift (info only), **Kotlin `compileDebugKotlin`** (no APK), then a Verdict summary | medium (~5 min) |
| `build-debug-apk.yml` | **manual**, only on explicit owner request | prepares runtime (`scripts/ci-prepare-runtime.sh`: sha256-verified bootstrap + proot), builds arm64 debug APK, uploads artifact | heavy |
| `wallet-check.yml` | push | NXC wallet checks (owned separately; only toolchain pin + `contents: read` added 2026-12-16) | small |

**Why Flutter is pinned:** `channel: stable` alone drifts; the pinned 3.50.2 already marks `package:flutter/material.dart` as deprecated, so an unpinned CI could break without any repo change. Bump the pin deliberately and re-run `audit-deep`.

**Deep audit usage:** Actions → *Deep audit* → Run workflow (or the REST dispatch in §0). Read the **Verdict** step: only `kotlin`, `secrets`, `shell`, `yaml`, `python`, `analyze` gate the run; `format` is informational.

Local:

```bash
cd studio
flutter pub get
flutter test
flutter analyze
flutter build apk --debug
```

Bootstrap asset must exist for runtime Initialize (CI downloads it for workflow builds).

### Unit tests

| File | Covers |
|------|--------|
| `studio/test/scene_project_test.dart` | Soft/NDC project, frustum, AABB, perspective scale |
| `studio/test/scene_model_test.dart` | Node/doc JSON round-trip, degrees, foreshorten, mesh |
| `studio/test/scene_play_state_test.dart` | Real dt move, release no-snap, bounds, dt clamp |
| `studio/test/workspace_paths_test.dart` | Sandbox reject/allow path cases |
| `studio/test/projection_golden_test.dart` + `test/python/` | Shared visibility golden |

### Scene tab structure

| File | Role |
|------|------|
| `widgets/workspace_scene_tab.dart` | Scene tab orchestration + canvas/handles (~1.8k lines) |
| `widgets/play_touch_stick.dart` | Play-mode virtual stick |
| `widgets/scene_phone_inspector.dart` | Phone inspector + RX/RY/RZ steps |
| `widgets/scene_points_pad.dart` | Points edit dock (swipe pad) |
| `widgets/scene_node_list.dart` | Desktop node list + reorder |
| `widgets/scene_node_chrome.dart` | Edit handles (resize/rotate/points) |
| `scene/scene_play_controller.dart` | Play ticker, steer, Soft/NDC mode |
| `scene/scene_play_state.dart` | Runtime Player pose/velocity (no JSON write) |

---

## 6b. Wallet (Nexus Coin)
Settings → **Wallet** opens a real wallet: address, balance, and sending NXC. It is a *light client*: the phone never mines
or stores a chain; it talks to **one node you trust** (your own server), over an encrypted connection, with the node's key pinned
(a node with any other key is refused). Transfers are signed on the device; the secret key never leaves it.

- Code: `studio/lib/features/wallet/` (screen + backend), `studio/lib/services/nxc_ffi.dart` (dart:ffi bindings, no packages).
  `nxc_ffi.dart` is a verbatim copy of the file that is tested against the real library and a real node in the nexus-coin project's CI.
- The native library **`libnexus_coin.so` is not committed** (like libproot). Without it the screen says so and everything else works.
  To enable it: take `jniLibs/arm64-v8a/libnexus_coin.so` from the nexus-coin project's "Android" workflow artifact
  (`nexus-coin-android`) and run `scripts/install-nxc-lib.sh <path>`; then build the app as usual (APK workflow unchanged).
- Safety: no transfer without a confirmation dialog that shows recipient, amount and node; whole coins only, 1…10^12; recipient must be
  64 lowercase hex characters (a typo cannot burn coins); your own address is refused; sending is blocked until a node is saved.
  Every library call runs in its own short-lived isolate, so an unreachable node cannot freeze the UI.
- The wallet file lives in the app's private storage and is **not backed up** (`allowBackup=false`): losing the phone loses the coins.
  An export/backup flow is a separate step.
- Tests: `studio/test/nxc_wallet_test.dart` (validators + screen behaviour with a fake backend; the real library is covered in nexus-coin).
- Not done: showing a transfer as "confirmed" (the node only says "accepted"), a transaction history, wallet backup/export, games
  (Python in the runtime) using the wallet.

## 7. Device smoke

1. Install debug APK (uninstall older signed builds if needed).  
2. Runtime → Initialize → Install Python.  
3. Create **Game** project → Scene opens on a **starter stage** (ground slab, two crates, a sword, a camera) with the grid on, in Soft, NDC and GPU alike. A scene saved before this change shows an empty stage with an **Add starter scene** button.  
4. Add sprite/camera; rename a sprite to `Player` → Play → stick / WASD.  
5. Run → `src/main.py` in proot.  
6. **Landscape check:** rotate phone — Run panel and scene docks should shrink; stage/editor stay usable.

---

## 8. Working rules (stable)

1. One concrete step at a time unless asked otherwise.  
2. Small commits; push when asked. **No APK** unless explicitly requested.  
3. proot ≠ Flutter scene loop — don’t collapse the boundary.  
4. Keep workspace path sandboxing when adding folders (`workspace_paths.dart`).  
5. Prefer fixing blockers on the 3D path and daily usability.  
6. Core camera/render is **not** complete — don’t document it as finished.

---

## 9. Suggested next steps (priority order)

1. ~~**Finish scene-tab split**~~ **DONE** — stage sizing/toolbar/canvas → `scene_stage.dart`  
2. ~~**Extract node mutation helpers**~~ **DONE** — `SceneEditController`; tab ~657 lines (layout + wiring only)  
3. ~~**Deeper Dart↔Python golden**~~ **DONE** — soft/NDC sx/sy/scale vectors in `projection.json` v2 + both test harnesses  
4. ~~**Stick dead-zone + feel polish**~~ **DONE** — radial dead-zone + curve on touch stick; play-state dead 0.08  
5. **Phone mesh assign** — DONE (mesh chips on phone inspector; desktop already had them)  
6. ~~**Custom mesh JSON load**~~ **DONE** — `SceneMeshCache` + `assets/meshes/{id}.json` (≤64 edges, 16KB)  
7. Optional languages on demand / heavier mesh formats later  
8. **Build APK (owner says "APK ready karo") and measure GL on a real 2 GB phone** — fps, PSS, GPU name, `dispose()` join check, plus Run → Stop → Run on device.  
9. Make `audit-deep` green: migrate off deprecated `package:flutter/material.dart`, drop unnecessary imports, run `dart format` (needs a machine with Flutter; not available in Termux).  
8. **Pin Flutter in CI** — **DONE** (3.50.2).  
9. **GL spike on a real low-end phone** — a CI-built debug APK now exists (see 10b), so this is no longer blocked on a build, only on a device. Record GPU name, fps, app PSS from the spike screen. Decide GLES2 vs anything heavier **only after** these numbers.
   ```bash
   adb install -r nexus-debug-apk.apk
   adb shell getprop ro.hardware.egl          # GPU / driver family
   adb logcat -d -s SceneGlRenderer SceneGlPlugin | grep -iE "fps|egl|error|dispose"
   # open Scene tab, GPU mode ON, play ~30 s, then:
   adb shell dumpsys gfxinfo com.nexus.studio | head -30   # janky frames + framestats
   adb shell dumpsys meminfo com.nexus.studio | grep -E "TOTAL|Dalvik|Native|GL"
   # switch tabs / background the app, then check dispose joined within 1.5 s:
   adb logcat -d | grep -iE "SceneGlRenderer.*(dispose|join|stall|eglSwapBuffers)"
   ```
   Pass bar for a 2 GB phone: no jank spike on tab switch, PSS under ~250 MB, no ANR from `eglSwapBuffers` parking the render thread.  
10. **GL mesh path (priority D)** — **DONE** (2026-12-13): indexed VBO upload once per mesh + per-frame MVP only, +Z→GL convention (verified: no double-flip, existing VP/projection already correct), low-poly defaults (256 verts / 512 indices per mesh), hard caps (128 nodes, 32768 verts, 49152 indices per frame), mesh unload (Kotlin VBO cache with LRU eviction, Dart tracks meshIds). CI green: run 48732842959 on `44eceff`. 2 GB budget: ~256 KB verts + ~192 KB indices/frame, mesh cache 16 entries × 256 verts × 12 B = ~768 KB max. Kotlin SceneGlRenderer enforces caps in drawFrame with early-out.  
10b. **Best next big step — unify the GPU path** (part 1 DONE: `SceneGlFramePacker` + tests; part 2 DONE: Kotlin consumes the packed frame via `syncFrame`, old per-node Map path and Kotlin camera math removed (COMPILED IN CI 2026-12-09: `Build Nexus Debug APK` run 48314764621 on 9163731 succeeded, artifact `nexus-debug-apk` 77.3 MB; the earlier attempt on c15998e failed on `resume()` hiding `Thread.resume`); part 3 DONE: width×height render target (G11); part 4 DONE: back-face culling `GL_CCW`+`GL_BACK` + background pause/resume on the GL thread; part 5 DONE: `SceneGlController` wired into Scene tab behind a default-OFF GPU toggle + lifecycle pause; part 6 DONE: parity tests for node rotations + rotated camera node vs CPU `toNdc`. Remaining: APK measure fps/PSS on a 2 GB phone — owner must ask).  
11. Small hygiene (optional, no behaviour change): remove 3 unnecessary imports; migrate off deprecated `material.dart`; run `dart format`.  
12. Language downloader UX (priority E) — only after the 3D loop is stable.  
13. ~~**Populate the stage (no more dark void)**~~ **DONE** — `SceneDoc.starter()` = ground slab + 2 crates + sword + camera (5 nodes, built-in meshes) with the grid on; `SceneService.create()` and the Game template both write it, `SceneDoc` defaults `showGrid` to true, and scenes saved empty before this get a one-tap **Add starter scene** (`SceneEditController.addStarterStage`). GPU mode draws the identical grid as a Canvas overlay, so Soft/NDC/GPU agree.  

---

## 10. License / intent

Built to become a serious open or productized mobile studio. Keep the stage empty and dark so **large games are user-built**, not template-filled.

---

## 11. Bug hunt report — 2026-11-24 (static review; fixes tracked per item)

**Scope / method.** Read-only code review of commit `4dac66a` (`refactor(scene): extract SceneNodeChrome`),
done in Termux. Files reviewed: `workspace_paths.dart`, `workspace_file_service.dart`, `workspace_files_controller.dart`,
`code_text_controller.dart`, `run_session*.dart`, `run_gateway.dart`, `run_guard.dart`, `run_output_panel.dart`,
`workspace_screen.dart` (run part), `scene_project.dart`, `scene_play_state.dart`, `scene_play_controller.dart`,
`scene_service.dart`, `scene_renderer.dart` (allocation scan only), `ProotExecutor.kt`, `ProjectMount.kt`, `NexusRuntime.kt`,
`RuntimePlugin.kt`, manifest / gradle / CI / `.gitignore`.
**Not done:** no `flutter analyze` / `flutter test` / device run (heavy work stays in GitHub Actions). Not reviewed:
`workspace_scene_tab.dart` (1.8k lines), `scene_model.dart`, `BootstrapManager.kt`, `PackageManager.kt`, installers.
Items marked *(verify)* need a device check.
**Status (updated 2026-12-05):** the original review was read-only. Per-row status is in the tables; all items are now FIXED except **B25** (GPU mesh, intentional foundation gap, being addressed by the GL spike in §4b).

Severity: **H** = blocks stability / 3D / 2 GB phones, **M** = real bug or clear perf risk, **L** = small / hygiene.

### 11.1 Stability — run / stop (priority A)

| ID | Sev | Where | Problem | Suggested fix |
|----|-----|-------|---------|---------------|
| B1 | H | `RuntimePlugin.kt` / `ProotExecutor` | FIXED — stopRun on dedicated `nexus-stop` daemon thread; kill waits cut to ~400ms+300ms (was ~4s). | — |
| B2 | H | `ProotExecutor.spawnOnce` / `run_session_controller` | FIXED — stop always latches; spawn checks pre/post-start race; Dart forces cancelled if native reports idle while still stopping. | — |
| B28 | H | `ProotExecutor` / `StopGate` | FIXED (`748401e`) — the stop flag was never cleared after a run, so every later run was killed until app restart. Now run-scoped; idle stop has a 5 s one-shot grace. Regression: `StopGateTest`. | — |
| B29 | L | `scene_play_controller._persistCheckpoint` | FIXED (`748401e`) — fire-and-forget `savePlayCheckpoint` now has `catchError` + `debugPrint`. | — |
| B3 | H (2 GB) | `ProotExecutor.MAX_OUTPUT_CHARS` | FIXED — capped at 200_000 chars to match Dart `kMaxOutputChars` (was 2 MB per stream). | — |
| B14 | M | RuntimePlugin executors | FIXED — longExecutor for install/run; short pool for probes. | — |
| B24 | L | run_session_controller | FIXED — _launching cleared only by owning generation. | — |
| B27 | L | RuntimePlugin.onWorker | FIXED — always reply NATIVE_DETACHED if destroyed after work. | — |
| B23 | L | timeouts | FIXED — ProotExecutor MAX_TIMEOUT_SEC 3600→120 (matches clamps). | — |
| B22 | L | project_runner.dart | FIXED — dead code deleted. | — |

### 11.2 3D foundation (priority C / D)

| ID | Sev | Where | Problem | Suggested fix |
|----|-----|-------|---------|---------------|
| B4 | H | `scene_project.dart` `toNdc()` | FIXED — near/far uses clip w (view-space depth), not world `z - cz`. Rotated cameras correct. | — |
| B5 | H | `scene_project.dart` `aabbVisible()` | FIXED — NDC path uses 6-plane clip test on corners (large covering AABB no longer false-culled). | — |
| B7 | M | `SceneProject.perspectiveScale` | FIXED — scale tracks vertical FOV (`f/f60 * softRef/depth`); FOV 60 keeps legacy feel. | — |
| B8 | M | `scene_play_state.dart` `update()` | FIXED — clamp uses real player `w/h` from node, not hard-coded 64×64. | — |
| B9 | M | `scene_play_state.dart` `update()` | FIXED — dead-zone reshape; partial stick = slower speed. | — |
| B10 | M | `scene_play_controller.dart` | FIXED — clear keys on focus loss so steer does not stick. | — |
| B25 | gap | `ScenePlayState` | **Partial** — Player Z via Q/E + worldZ in play paint/projected mesh. Mesh GPU still later. | — |
| B26 | L | cull box / rotation | FIXED — rotated nodes use diagonal-inflated AABB for cull. | — |

### 11.3 Data safety & files (priority B)

| ID | Sev | Where | Problem | Suggested fix |
|----|-----|-------|---------|---------------|
| B6 | H (2 GB) | `scene_service.dart` `save()` / `create()` | FIXED — temp + rename atomic write (same pattern as WorkspaceFileService). | — |
| B20 | L | writeText / listTree | FIXED — hide *.nexus_tmp; unique tmp names. | — |
| B18 | L | workspace_paths | FIXED — symlink check uses unresolved _rawRoot. | — |
| B19 | L | validateName / safeWorkingDir | FIXED — only exact `.` / `..` segments rejected. | — |
| B21 | L | listTree | FIXED — truncation marker row when entry cap hit. | — |
| B28 | L | scene_service.load | FIXED — 2 MB size cap on scene JSON read. | — |

### 11.4 Low-end (2 GB) performance

| ID | Sev | Where | Problem | Suggested fix |
|----|-----|-------|---------|---------------|
| B11 | M | renderer / code highlight | FIXED — reused bg/grid Paint; CodeTextController caches spans per text. | — |
| B12 | M | maxEditableBytes | FIXED — 1 MB → 256 KB for 2 GB phones. | — |
| B13 | M | run_output_panel | FIXED — panel shows last 32k chars; Copy keeps full body. | — |
| B16 | M | AndroidManifest | FIXED — allowBackup=false. | — |
| B29 | L | jniLibs | FIXED — removed unused libtalloc.so + libandroid-shmem.so (static proot). | — |

### 11.5 Repo / CI hygiene

| ID | Sev | Where | Problem | Suggested fix |
|----|-----|-------|---------|---------------|
| B15 | M | .gitignore | FIXED — secrets/ and __pycache__ on separate lines. | — |
| B17 | info | `studio/android/keystore/debug.keystore` | Debug keystore is committed on purpose (stable CI installs). Fine for debug, **never** use it for release / Play Store. The repo is currently **public** (checked 2026-12-05), so treat this key as public. | — |

### 11.6 Checked and OK (no action)

- `SceneMat4.perspective()` math for look **+Z** is correct (near → −1, far → +1, `w = +depth`).
- `ProjectMount.resolve()` validation (id regex, canonical parent check, symlink rejects, entry check) is solid.
- `ProotExecutor.drainCapped` keeps draining after the cap, so a chatty child cannot block on a full pipe.
- `confirmRunWithUnsavedChanges` correctly handles an in-flight save (re-checks `dirty` after `save()`).
- `WorkspacePaths` allow-list (`topDirs`, `rootFiles`, depth 8, segment rules) is intact — nothing was widened.

### 11.7 Suggested fix order (one step per turn)

1. ~~**B1 + B2** — Stop path~~ **DONE** (this commit).
2. ~~**B3** — match Kotlin output cap to Dart~~ **DONE**.
3. ~~**B6** — atomic scene save~~ **DONE**.
4. ~~**B4 + B5** — NDC culling correctness~~ **DONE**.
5. **B15** — `.gitignore` newline fix (tiny; do early before any secrets are added).
6. ~~All listed bug-hunt items~~ **DONE** (B25 is intentional foundation gap).

*Update status of an item when it is fixed (add the commit hash).*

### 11.8 APK field report — 2026-12-17 (fixes this round)

| ID | Area | Finding | Fix | Status |
|----|------|---------|-----|--------|
| B30 | Scene bridge (`scene_code_bridge.dart`, `workspace_screen.dart`) | Bridge re-fed a front-trimmed 64 KB buffer through a length cursor: commands past 64 KB were dropped, cursor misaligned after trim, finish re-parsed whole run (double-run), commands split across native 4 KB/33 ms flushes lost. | Delta-only ingest with line-carry (≤4 KB); pending text flushed on 64 ms debounce; reset on run start; no full re-ingest at finish. | FIXED (needs device check) |
| B31 | Scene play (`scene_play_state.dart`) | `_spawnZ` never assigned; respawn (no checkpoint) and hazard respawn forced player Z to 0, so 3D-depth players lost hazard/ground alignment. | Capture spawn Z beside spawn position; respawn restores it. Test: `spawn_z_respawn_test.dart`. | FIXED |
| B32 | GL renderer (`SceneGlRenderer.kt`) | Pass 1 skipped nodes with no cached mesh, but pass 2 drew the first N *indices*, so later valid nodes vanished during init/teardown races. | Pass 2 draws the first N drawable nodes (`drawn` counter). Visual only. | FIXED (needs device check) |
| B33 | Runtime tab (`runtime_debug_screen.dart`) | Status stayed 'Checking…' until the user tapped Recheck. | Post-frame auto `_checkStatus()` once (keeps MethodChannel out of first frame). | FIXED |

---

## 12. Security audit — 2026-12-05

Read-only review of manifest, Gradle, workflows, scripts, Kotlin runtime and `WorkspacePaths`, plus the manual `audit-deep` run (secret scan over the whole git history).

**Good (no action):** `WorkspacePaths` (no `..`, no absolute paths, symlink rejects, depth cap, allow-list); `ProjectMount` project-id regex + canonical-parent check; bootstrap zip extraction has zip-slip and symlink-escape checks; `hasBinary` and package names are regex-validated (no shell injection); `allowBackup=false`; cleartext traffic blocked by default; scene/mesh size caps; no tokens or private keys in the tree or in history.

| ID | Sev | Finding | Status |
|----|-----|---------|--------|
| S1 | M | `proot-aarch64.zip` (third-party release, executed on device) was downloaded without a hash check. | **FIXED** — sha256 pinned in `scripts/ci-prepare-runtime.sh` (trust-on-first-use of the current release; re-pin deliberately when updating `PROOT_REL`). |
| S2 | L | `libproot*.so` were tracked although `.gitignore` ignores them (CI re-downloads them anyway). | **FIXED** — untracked (`git rm --cached`). |
| S3 | L | Workflows had no `permissions:` block (default token rights). | **FIXED** for `flutter-check`, `build-debug-apk`, `audit-deep` (`contents: read`). `wallet-check.yml` got the same on 2026-12-16 (plus Flutter pinned to 3.50.2). |
| S4 | info | `RuntimePlugin.runCommand` can run any shell string, inside proot, from the app only. Fine today; never feed it user/network input. | OPEN (by design) |
| S5 | info | NXC Dart wrappers are committed in a public repo. | OPEN — owner decision (§0) |
| S6 | info | Repo is public; `debug.keystore` is committed. Debug only, never for release. | OPEN — owner decision |
| S7 | info | CI Flutter version was unpinned. | **FIXED** — pinned to 3.50.2. |

**Token hygiene:** a PAT pasted in chat counts as exposed. Revoke it after the session and use a fine-grained token limited to this repo (Contents + Actions), 1-day expiry. Never put it in files, commits, logs, scripts or memory.

### 12b. GL code audit — 2026-12-05 (SceneGl + spike)

| ID | Sev | Finding | Status |
|----|-----|---------|--------|
| G1 | **High** | `scene_gl_controller.dart` had an invalid generic (`= >[]`), a compile error that made `Flutter check` fail on `1781ad3`. | **FIXED** (`<Map<String, Object>>[]`) |
| G2 | M | `SceneGlPlugin` created a `Surface` and never released it (native leak per create/dispose). | **FIXED** (plugin releases it after the render thread stops) |
| G3 | M | `uploadMesh` accepted unvalidated indices (could exceed vertex count; can crash GPU drivers) and `mapNotNull` silently dropped bad elements, corrupting triangles. | **FIXED** (strict parsing, NaN/Inf rejected, 0..65535, multiples of 3, bounds-check in renderer) |
| G4 | L | Node list was capped after parsing; Dart `dispose()` could raise an unhandled error. | **FIXED** |
| G5 | Perf | `syncScene` sends up to 128 Maps per call (≈17 fields each) through the message codec; GC churn on low-end phones. | FIXED — one packed `Float32List` per sync (`syncFrame`), and skipped when play/edit content is unchanged (`45e7bf4`) |
| G6 | Perf | No back-face culling (≈2× fill). | **FIXED** — `GL_CCW` + `GL_BACK` in `SceneGlRenderer` |
| G7 | Medium | Old Kotlin stage→GL math / `rz` invert. | **FIXED** — Dart owns all matrices via packer + `SceneGlBridge`; parity tests cover rotations |
| G10 | Medium | `SceneGlController` sent node `(x, y)` as the mesh **centre**, but in the editor `(x, y)` is the **top-left** of the bounds, so GPU meshes were shifted by `(w/2, h/2)`. | FIXED — controller now uses `SceneGlFramePacker` (centre from the top-left); old Map path and Kotlin matrix math removed |
| G11 | Low | Texture is square but the stage is 720×1280 (portrait): a square render target would stretch the image. Plugin only supports square sizes. | FIXED — `create` takes width×height (stage aspect kept, capped at 409,600 px); default 360×640 |
| G12 | Medium | Packer LOD (`97c3168`) measured on-screen size with `SceneProject.perspectiveScale` (the soft-path scale, ~0.4× of real size at the stage-fit camera), so sprites up to ~10–15 px wide vanished on the GPU path while the CPU painter drew them. | FIXED — LOD uses true pixels: `size · (stageH/2 / tan(fov/2)) / depth` (1:1 at the fit camera on z = 0); tests in `scene_budget_test.dart` |
| G13 | Medium | GPU preview failures were silent: EGL init / shader compile+link errors were never checked or reported (blank texture over a hidden CPU preview, partial EGL state leaked), and a failing `create` / `syncFrame` threw unhandled (`syncFrame` again every ~33 ms in play). | FIXED — Kotlin checks compile/link status and sets `lastError` + `ready`; new `status` method; Dart polls `startupError()`, and any GPU error falls back to the CPU preview with a snackbar; `dispose()` is idempotent; `_gpuStarting` guards double taps |
| G14 | Medium | GPU preview used the static doc camera in play: it ignored the Player-follow and the selected camera that the CPU painter applies, so the Player walked out of the GPU frame. The GPU content key also left out camera `fov/near/far/w/h`, so editing a camera lens left a stale GPU frame, and a stop within ~33 ms of the last frame could leave the GPU on the follow camera. | FIXED — `SceneGlFramePacker.cameraForPlay` (same pick + XY/Z follow as `SceneRenderer`), `syncScene(follow:, cameraId:)`, key covers lens/mode/pick, the play-end sync is never throttled; tests in `scene_gl_frame_test.dart` + `scene_gl_controller_test.dart` |
| G8 | Low | GL camera ignores `rx/ry/rz` (CPU NDC path supports them). | **FIXED** — `cameraFor` + packer VP use camera node Euler; parity test |
| G9 | Low | Both renderers keep drawing when backgrounded; EGL fail silent. | **FIXED** — pause/resume on SceneGl + GlSpike; `lastError` on SceneGl EGL init fail; play-path GPU sync throttled ~30 fps |

<!-- nexus-status:start -->
## Current Status & Implemented Features

> **Latest verified commits on `main`:** `Flutter check` [`22ce386`](https://github.com/malikraffay782-debug/nexus/actions/runs/50020735155) · `Native check` [`20e983d`](https://github.com/malikraffay782-debug/nexus/actions/runs/49995409083)

### Runtime & Studio
- **On-device Linux runtime (`proot`)**: Python `3.14.10` verified on-device via `PythonInstaller.kt` (per-package `dpkg` with `</dev/null`, `timeout 30`, `dpkg-deb -x` fallback, 90s wall-clock deadline, and multi-mirror fallback).
- **Multi-language Runner**: `Python 3` & `C++17` support via `LanguageRegistry`, `ProjectSettings`, and `ProjectSettingsSheet`.
- **Built-in Terminal & Package Manager**: Integrated `Terminal` tab (`TerminalController` + `WorkspaceTerminalTab`) and `PackageInstallerSheet`.
- **Dedicated Output Tab**: Full-screen `WorkspaceOutputTab` with ANSI SGR colors, lightweight auto-coloring for plain Python/scene output lines, red `stderr` block, and `Stop` / `Copy` / `Clear` actions.

### 3D Stage & Unity-Style Camera
- **Live Scene ↔ Code Bridge**: `proot` stdout commands (`@nexus:gravity|jump|steer|move|score|add_score|checkpoint|respawn`) wired to `ScenePlayState` with `.nexus/scene_state.json` snapshot.
- **Play HUD**: Compact `Score`, `Deaths`, `Grav: ON/OFF` HUD and `JUMP` control (`Space` key supported).
- **Real 3D Depth & Floor Grid**: Fixed `SceneDoc.starter` camera depth (`z: -500`), 3D `zDepth` on starter crates (`120`/`140`), and lightweight 15-line XZ perspective floor grid in `SceneStagePainter`.
- **Unity-Style Camera Controls (no arrow buttons)**:
  - **1-finger drag** on the Play stage to orbit (`yaw` / `pitch`).
  - **2-finger pinch** to zoom camera depth (`camZoomOffset`, clamped `-400..+350`).
  - **Corner 3D XYZ Axis Gizmo** (`SceneAxisGizmo`, `48×48`) rotating live with the camera; **tap once** to reset orbit and zoom.

### Low-End Device Optimizations (2 GB RAM Target)
- `NoSplash.splashFactory` and zero-duration tab/page transitions (`_NoTransitionsBuilder`).
- `RepaintBoundary` isolation around stage canvas, HUD, control pad, and 3D axis gizmo.
- Reused `static final Paint` objects and scratch buffers inside `SceneStagePainter` and `_AxisGizmoPainter`.

### Next Up
- Live `stdout` streaming via Android `EventChannel` (`ProotExecutor.kt` / `RuntimePlugin.kt`).
<!-- nexus-status:end -->

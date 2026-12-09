# Puppet Studio (`2DPuppetStudio`) — Agent Instructions & Context

## Workspace Overview & Targets
* **Repository**: `https://github.com/yourbartender/2DPuppetStudio.git` (`main` branch)
* **Primary Active Target**: `macos-native/` — zero-dependency native macOS 14+ app (Swift 5.9 / SwiftUI / AppKit / Apple Vision Neural Engine / AVFoundation / runtime NDI / UDP OSC).
  * Build Release `.app`: `./macos-native/build-app.sh` → creates & ad-hoc signs `macos-native/build/2D Puppet Studio.app`.
  * Launch: `open "macos-native/build/2D Puppet Studio.app"`
* **Secondary Parity Target**: `electron/` & `src/` — React 19 / Vite / Electron (`--no-asar`) / offline MediaPipe Vision WASM desktop app for Windows PC, Linux, and macOS.
  * Run locally: `npm run start:electron`
  * Package all 3 release zips into `release-zips/`: `npm run package:releases`
  * Policy: Both targets share the exact same `.puppet.json` (and `.puppetanim.json`) JSON schema, 4-tab workspace (`2D Puppet Studio`, `Animation`, `Full Stage Preview`, `Camera & OSC`), and semantic color system.

---

## Architectural & Technical Invariants

### 1. 2D Puppet Studio & Character Rigging
* **PSD & Sheet Importers**: Zero-dependency 8-bit RGB `.PSD` parser (`PSDImporter.swift` / `psdImporter.ts`) with English & Finnish UTF-8 auto-matching, `1:1` scale calibration, opaque-pixel overlap joint solver, multi-slot sharing, and remembered PSD state; plus connected-component paper puppet sheet auto-slicer.
* **Direct Stage Editing & `IK M+R`**: Pixel-alpha click-to-select, on-stage Free Transform box (move, 8 resize handles, lollipop rotate, right-click layer stack menu), and hierarchical parent-to-child Move/Rotate chains.
* **Canvas Pin Rigging**: Drag-and-drop pins on features/joints; double-click resets pin to default coordinates.
* **Fast Non-Blocking Persistence**:
  * `PuppetController` caches per-slot PNG Base64 encodings keyed by `ObjectIdentifier(NSImage)` so autosave (`0.45s` debounced + background JSON encode/write) takes `< 1ms` on the main thread instead of re-encoding all sprites synchronously.
  * `.puppet.json` stores backward-compatible optional `animations: [AnimationClip]?` and `activeAnimationId: String?`.
  * `~/Library/Application Support/2DPuppetStudio/` stores **only critical lightweight app data** (preferences/calibration/last-opened rig path + optional user-space `lib/libndi.dylib`), **never** puppet rigs, PNG caches, or PSD copies. Custom rigs live in `puppets/` (gitignored) while GitHub tracks only the default root `human_character.puppet.json`.
* **Undo/Redo**: Unified `⌘Z` / `⇧⌘Z` routed to `PuppetAnimationController` when Timeline/Animate editing is active, otherwise `PuppetController`.

### 2. Animation Timeline, Curves & Keyframe Simplification (`macos-native/`)
* **Key Files**:
  * `Models/AnimationModel.swift` — Canonical rig-relative `PuppetPose`, `AnimationClip`, 3-tier collapsible limb registry (`Body & Root`, `Head & Face`, `Left Arm`, `Right Arm`, `Left Leg`, `Right Leg`), `AnimationCurveEvaluator` (Newton-Raphson + bisection cubic Bézier timing, Fritsch-Carlson monotonic Hermite tangents preventing overshoot, `hold` steps, shortest-arc angular wrap across $\pm\pi$), `TimelinePlayheadClock`, and `PuppetAnimationController`.
  * `Models/PoseExtractor.swift` — Resolution-independent `TrackedFrame` → `PuppetPose` extractor (excluding procedural idle sway/auto-blink so resting limbs stay mathematically flat) + `PuppetPose.blend(live:timeline:armedGroups:)` for Overdub recording.
  * `Models/KeyframeSimplifier.swift` — 4-stage mocap keyframe reducer & tracking-glitch scrubber:
    1. Angle unwrapping + 1–5 frame pop-out-and-back glitch island detector & 5-point Hampel outlier scrubber (exempting blink peaks) + on-demand `deglitchClip`.
    2. Static/untracked channel pruning using fixed base resting deadzone (`0.85 * simplifyEpsilon`) so raising the simplification slider reduces density without wiping active limbs; discrete viseme/palm hysteresis debounce (`55ms`).
    3. Hold-plateau collapse, blink-peak locking, and recursive error-bounded cubic fitting (joint 2D `(ikX, ikY)` so X/Y share identical timestamps, plus 1D scalar fitting) with backward redundancy pruning.
    4. Optional $\pm 1$-frame sibling timestamp clustering; non-destructive re-simplification from the in-memory raw take buffer (`Minimal` / `Balanced` / `Detailed` / `Raw 30fps` + continuous slider).
  * `UI/AnimationTimelineView.swift` & `UI/AnimationCurveEditorView.swift` — Single compact zero-shift header bar (fixed-width mode/Rec/timecode pills), `Simplify` popover, `Ease` dropdown, **one unified vertical `ScrollView`** locking left limb rows 1:1 with right Dope Sheet lanes, summary diamonds on collapsed main limbs, marquee box-select, `Option+Drag` duplicate, selection time-stretch brackets, interactive Cubic Bézier Curve Editor, and `.puppetanim.json` import/export.
* **Performance & UX Invariants**:
  * **Isolated 60Hz Playhead Clock**: `TimelinePlayheadClock` (`@Published var time`) is driven by a dedicated 60Hz `RunLoop.main` timer and observed *only* by `PuppetStageView`, the 1.5px playhead needle overlay, and the timecode pill—keeping the limb tree, Dope Sheet diamonds, and Studio sidebar at `0` SwiftUI rebuilds/sec during playback.
  * **Head Fast-Path**: `buildHeadPart` skips the 24-strip clip deformation loop and uses a single draw call whenever `|jawOpenPx| < 0.25 && |browLiftPx| < 0.25`.
  * **Workspace Placement**: Dedicated **Animation** tab (resizable Camera + Stage + full Timeline & Curve Editor) plus optional collapsible Timeline Drawer in **Full Stage Preview** (automatically hidden in Clean Feed).
  * **Semantic UI Palette**: Animation = Violet/Indigo (Red strictly for Record/Stop/Delete); Rigging & Calibration = Cyan/Teal; PSD & Puppet Sheets = Amber/Orange; File Ops (New/Load/Save/Export) = Emerald Green; Utilities = Neutral Slate/Gray.
  * **Pose Countdown**: Default 10s (configurable 5s / 10s / 15s) for neutral pose calibration and countdown recording.
  * **Native Keyboard Shortcuts** (via local `NSEvent` monitor when Timeline is open, ignoring `NSTextView` focus): `Backspace`/`Delete` deletes selected keyframes; `←`/`→` steps ±1 frame; `Shift+←`/`→` jumps prev/next keyframe; `⌘←`/`⌘→` jumps start/end; `Space` play/pause; `K` inserts keyframe.
  * **Per-Clip Playback Toggles**: `applyIdleMotionDuringPlayback` and `applyAutoBlinkDuringPlayback` are toggleable in the Timeline `⚙` Options menu.
  * **Future-Proof Channels**: Sparse `scalarTracks`/`discreteTracks` dictionaries already reserve `armL.gesture`, `armR.gesture`, and `fingerCurl` for future finger/gesture sprite support.

### 3. Inverse Kinematics (IK), Face Tracking & Outputs
* **Outward 2-Bone IK Solver**: Circle-intersection candidates matched against live pose elbow vector via dot product; interactive on-stage L/R Hand & Foot IK target rings in `Animate` mode plus additive sub-part FK overrides (`Upper Arm`, `Forearm`, `Hand`, `Thigh`, `Shin`, `Foot`).
* **Local-Axis Hand Transforms**: Sprite intrinsic rotation occurs before palm flip, preserving thumb mirroring without twisting pointing direction; supports `L/R Hand (Back)` swap.
* **Face, Wink & Speech Tracking**: Skull-referenced Inter-Ocular Distance (IOD) normalization resilient to glasses/beards; independent wink-vs-blink isolation; real-time visemes (`Neutral`, `Ah`, `Oh`, `Smile`/`Ee`, `Wide`).
* **Outputs**: Character-Only **NDI Out** (`NDISenderService.swift` / `electron/ndiSender.cjs` checking `~/Library/Application Support/2DPuppetStudio/lib/libndi.dylib` first for non-admin installs, then `/usr/local/lib/libndi.dylib`) with straight-alpha `BGRA` / Match Stage / Chroma / White, and low-latency **UDP OSC** (`127.0.0.1:9000`). Timeline playback streams directly through NDI Out as well.

### 4. AppKit & CoreMediaIO Stability
* `refreshCameras()` must execute asynchronously on a background queue (`DispatchQueue.global(qos: .userInitiated)`) to prevent virtual camera extensions (e.g. OBS, DAL plugins) from blocking the UI thread.
* `ApplePersistenceIgnoreState = YES` stops AppKit restore loops after force quits.
* Camera daemon hung state cleanup:
  ```bash
  sudo killall -9 UVCAssistant appleh13camerad cameracaptured com.apple.cmio.registerassistantservice com.obsproject.obs-studio.mac-camera-extension
  ```

---

## Pending Roadmap & Next Steps
1. **Polish Animation Timeline (Native & Electron)**: Fine-tune UX based on real animation sessions; add optional audio reference waveform track and hand-gesture / finger sprite channels when character assets are ready.
2. **Direct Video Export & Syphon Output**: Export timeline clips directly to **MP4 / ProRes 4444 (with alpha)** and add native macOS **Syphon** GPU texture sharing alongside NDI.
3. **Hardware-Test Windows PC Build & Installers**: Verify `Puppet Studio.exe` on native Windows 10/11 (MediaPipe GPU FPS, `koffi-win32-x64` NDI alpha, high-DPI), plus Universal macOS (`arm64 + x86_64`), `.dmg`/NSIS installers, and code signing/notarization.
4. **OSC Receiver & Audio Lip-Sync**: Optional microphone lip-sync fallback and OSC input receiver mode.

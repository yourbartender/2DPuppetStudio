# Puppet Studio (Electron — Windows, Linux & macOS)

Cross-platform desktop build of **Puppet Studio** powered by **React 19 + Vite + Electron + Google MediaPipe Vision (offline WASM)** with real UDP OSC sockets and runtime NDI alpha video streaming.

Designed as a full cross-platform counterpart to `macos-native/` so **Windows / PC, Linux, and macOS** users get the complete **2D Puppet Studio** experience and load/save the exact same **`.puppet.json`** character files!

---

## Features Included in the Electron Build

- **Full 2D Puppet Studio (60 FPS Canvas Engine)**:
  - **4 Workspace Modes**: `Split: Camera + Puppet`, `2D Puppet Studio`, `Full Stage Preview` (with Clean Feed & collapsible Camera PiP for OBS Window Capture / Chroma Key), and `Camera & OSC`.
  - **On-Stage Click-to-Select & Free Transform Overlay**: Click directly on any body part on stage (pixel-alpha aware hit testing), drag to reposition, scale via 8 Free Transform handles (hold `Shift` for uniform scale), rotate around the joint pivot with the lollipop handle (hold `Shift` for 15° snap), and right-click for layer ordering, `Flip H/V`, `IK M+R`, and reset controls.
  - **Hierarchical `IK M+R` Bone Chains**: Toolbar toggle for **Children Follow Move** & **Children Follow Rotate** propagating parent transforms cleanly down `Torso → Head / Pelvis / Upper Arm → Forearm → Hand` and `Pelvis → Thigh → Shin → Foot`.
  - **Photoshop (`.PSD`) Multi-Layer Importer**: Zero-dependency client-side 8-bit RGB PackBits parser, UTF-8 multilingual English/Finnish slot auto-matcher (screen-side `bodyMidX` geometry + `Kämmenselkä` → `L/R Hand (Back)`), multi-slot layer sharing, opaque-pixel overlap joint pinning, pelvis-less torso hip pins, union-rect eye/mouth alignment, and **1:1 PSD proportion calibration** (`partWidthScale`, `partHeightScale`, `handScale`).
  - **Paper Puppet Sheet Auto-Slicer**: Perimeter flood-fill background remover, connected-component cut-out detector, and sheet generator from the current puppet.
  - **Interactive Rigging & Proportions Inspector**: Drag-and-drop Pin Editor (double-click pin to reset), layer order `↑/↓`, `"Copy From Part…"`, per-part Width / Height (`25%–350%`) / Rotate / Flip H / Flip V, Character & Limb proportion sliders, Undo/Redo (`Ctrl/⌘Z`, `Ctrl/⌘⇧Z`), and IndexedDB autosave.
  - **100% `.puppet.json` Interoperability**: Exported character packages from macOS Native load seamlessly on Windows/PC and vice versa.
- **MediaPipe Holistic Tracking (100% Offline, GPU with automatic CPU fallback)**:
  - **Hands** (`gesture_recognizer.task`): 2 × 21 landmarks, candidate hand gating, geometric screen-space L/R matching (arms never mirror-cross), local-axis `-Y` wrist rotation, palm flip & back-of-hand swap, and outward 2-bone Arm IK.
  - **Full-Body Pose** (`pose_landmarker_full.task`): 33 landmarks, torso lean, ground-anchored & lifted-leg / high-kick tracking (screen-X L/R matched).
  - **Face & Expressions** (`face_landmarker.task`): 478 landmarks + **52 ARKit blendshapes** driving jaw warp, brow lift, independent L/R winks, and speech visemes (`Neutral`, `Ah`, `Oh`, `Smile`, `Wide`).
  - **Input Sources**: Switch between **Live Camera**, **Video File** (`.mp4`/`.mov`/`.webm` with Play/Pause), and **Still Photo** (`.png`/`.jpg`) plus instant **Calibrate** & **`3s Pose`** countdown.
  - **Smooth Tracking Timeout**: Holds briefly on lost tracking, then glides smoothly back to neutral resting pose instead of snapping or leaving ghost skeletons.
- **Character-Only NDI Video Output (Windows, macOS & Linux)**:
  - Click **`NDI Out`** in the header bar to stream `1280×720` straight-alpha `BGRA` (Transparent), `Match Stage Background`, `Chroma Green`, or `Solid White` to OBS Studio, TouchDesigner, Resolume, or NDI Video Monitor.
  - Auto-detects the system NDI runtime (`Processing.NDI.Lib.x64.dll` on Windows, `/usr/local/lib/libndi.dylib` on macOS, `libndi.so` on Linux) dynamically via prebuilt `koffi` FFI with zero C++ build steps.
- **UDP OSC Broadcasting**:
  - Streams `/hand/L|R/*`, `/pose/*`, `/face/*`, and `/face/blendshape/*` to Max/MSP, TouchDesigner, Ableton Live, Resolume, VCV Rack, etc. (default `127.0.0.1:9000`).

---

## Quick Start (Download or Build on Windows PC, Linux & macOS)

### 1. Prebuilt GitHub Releases
Download the zip for your platform from **Releases**:
- **Windows 64-bit PC**: `Puppet-Studio-v1.0.0-Windows-PC-x64.zip` → unzip and run `Puppet Studio.exe`
- **macOS Apple Silicon (Electron)**: `Puppet-Studio-v1.0.0-macOS-Electron-arm64.zip` → unzip and open `Puppet Studio.app` (run `xattr -cr "Puppet Studio.app"` first if macOS Gatekeeper warns on first launch)

> **Optional for NDI Video Output**: Install free **NDI Tools / NDI Runtime** on Windows or macOS (`Processing.NDI.Lib.x64.dll` / `/usr/local/lib/libndi.dylib`) and click **`NDI Out`** in Puppet Studio's header bar.

### 2. Run from Source
Requires **Node.js 18+** (tested on Node 20–24) and **npm**.

```bash
npm install
npm run start:electron
```

### 3. Package Standalone Executables & Release Zips

```bash
# Windows 64-bit (.exe folder in electron-release/)
npm run package:win

# macOS (Apple Silicon / Intel .app in electron-release/)
npm run package:mac         # Apple Silicon (arm64)
npm run package:mac:intel   # Intel (x64)

# Linux 64-bit
npm run package:linux

# Build macOS Native + macOS Electron + Windows PC release .zips (bundles win32-x64 koffi FFI binary) into release-zips/
npm run package:releases
```

### 4. Browser-Only Development Server (Preview without UDP / NDI)
```bash
npm run dev
```

---

## Offline MediaPipe Assets

All models and WASM files live locally in `public/mediapipe/` and are bundled into `dist-electron/mediapipe/` during `npm run build:electron`:
- `public/mediapipe/gesture_recognizer.task`
- `public/mediapipe/pose_landmarker_full.task`
- `public/mediapipe/face_landmarker.task`
- `public/mediapipe/wasm/` (auto-synced from `node_modules/@mediapipe/tasks-vision/wasm/`)

No internet access is required at runtime!

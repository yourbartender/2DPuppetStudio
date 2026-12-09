# Puppet Studio (Native macOS Swift)

A high-performance, zero-dependency native macOS application built with Swift and SwiftUI. It tracks **hands**, **body pose**, and **face landmarks & expressions** using Apple's Neural Engine via the `Vision` + `AVFoundation` frameworks, drives a real-time **2D Puppet Animator** (`60 FPS`), imports **Photoshop (`.PSD`)** layered characters, streams **Character-Only NDI Video Output (with Alpha)**, and broadcasts normalized **OSC (Open Sound Control) over UDP**.

---

## Quick Start (Download or Build & Run)

### Option 1: Prebuilt GitHub Release
Download `Puppet-Studio-v1.0.0-macOS-Native.zip` from the repository's **Releases** page, unzip **Puppet Studio.app**, and run:
```bash
# If macOS Gatekeeper warns on first open of an ad-hoc signed GitHub download:
xattr -cr "/path/to/Puppet Studio.app"
open "/path/to/Puppet Studio.app"
```

### Option 2: Build from Source (`macOS 14+`)
```bash
# Build the native macOS .app bundle (release mode, ad-hoc codesigned)
./macos-native/build-app.sh

# Launch Puppet Studio
open "macos-native/build/Puppet Studio.app"
```

---

## Key Features & Capabilities

### 1. Photoshop (`.PSD`) Multi-Layer Import & Character Creation (`⌘N`)
* **Photoshop & Procreate (`.PSD`) Zero-Dependency Importer**:
  * Direct binary parser for 8-bit RGB multi-layer `.psd` files (PackBits RLE & Raw channels with clean straight alpha).
  * Automatic boundary trimming of transparent margins for each layer plus **1:1 canvas scale calibration** (`partWidthScale`, `partHeightScale`, `handScale`).
  * Intelligent multilingual layer-to-slot auto-mapping (Finnish & English UTF-8 names: `Pää`, `Vartalo`, `Olkavarsi`, `Kyynärvarsi`, `Kämmen`, `Kämmenselkä`, `Reisi`, `Sääri`, `Jalkaterä`, `Silmä`, `Suu`, `Häntä`, etc.).
  * **Multi-Slot Sharing & Remembered PSD**: Assign one PSD layer to multiple slots (e.g., sharing a mouth across visemes) and reopen the remembered PSD without re-picking the file.
  * **Smart Joint & Pin Solver**: Automatically derives exact joint pivots (neck mount, pupils, brows, mouth visemes, shoulders, elbows, wrists, hips, knees, ankles) from opaque pixel overlaps (`alpha > 48`) on your Photoshop canvas.
* **New Puppet Workflow (`⌘N`)**:
  * Start from **Import Layered Photoshop (`.PSD`)**, **Import Paper Puppet Sprite Sheet**, **Demo Character**, or **Blank Rig**.

### 2. 2D Puppet Studio, Free Transform & `IK M+R` Chains
* **On-Stage Click-to-Select & Free Transform Box**:
  * Click directly on any puppet body part on stage (pixel-alpha aware hit testing) to select it and drag to move, resize via 8 handles, rotate via the lollipop handle, or right-click to reorder layers front-to-back.
* **Hierarchical `IK M+R` Articulation**:
  * Toggle **Children Follow Move** and **Children Follow Rotate** per bone chain (`Torso → Head / Pelvis / Upper Arm → Forearm → Hand` and `Pelvis → Thigh → Shin → Foot`).
* **Paper Puppet Sheet Auto-Slicer & AI Guide**:
  * One-click import of cut-out sprite sheets with perimeter flood-fill background removal and connected-component island segmentation.
* **3-Part Limbs & Articulated Full Body**:
  * Full support for **Thigh / Shin / Foot**, **Upper Arm / Forearm / Hand / Hand (Back)**, **Pelvis**, and swaying **Tail**, with ground-tilt foot alignment.
* **Interactive Canvas Pin Editor**:
  * Zoom **100%–450%** with smooth pan, yellow active-pin highlight, **arrow-key micro-nudging**, and **double-click** to reset any pin to default coordinates.
* **Cross-Platform `.puppet.json` Persistence & Undo/Redo**:
  * **Save Character Package (`⌘S`)**: Self-contained `.puppet.json` with embedded base64 PNGs, pins, transforms, and layer stack — 100% compatible with the Windows/macOS/Linux Electron build.
  * **Export Rig Only (`⌥⌘S`)**, **Load Character / Rig (`⌘O`)**, debounced `350 ms` background autosave, and full **Undo (`⌘Z`) / Redo (`⇧⌘Z`)**.

### 3. Natural Outward 2-Bone Inverse Kinematics (IK) & Legs
* **Outward 2-Bone IK**: Matches circle-intersection elbow candidates against the user's camera pose elbow vector via dot product so raising hands near the head or ears bends elbows naturally outward/up rather than collapsing inward.
* **Ground-Anchored & Lifted Legs**: Keeps feet anchored to the floor during normal crouch/sway, and lifts/kicks naturally when raising legs in front of the camera.

### 4. Face, Wink, Brow & Speech Tracking
* **Glasses & Beard Resilient**: Normalizes expressions and 2.5D head pose by skull-referenced Inter-Ocular Distance (IOD) and vertical skull height rather than jawline contour.
* **Single-Eye Wink vs. Bilateral Blink**: Combines tilt-compensated Eye Aspect Ratio (EAR) asymmetry with per-side brow compression and suppresses sympathetic blinks on the open eye.
* **Speech Visemes & 24-Strip Jaw Warp**: Maps speaking mouth shapes dynamically to `Neutral`, `Ah`, `Oh`, and `Smile / Ee` with hybrid sprite swapping and jaw stretch.
* **Live Calibration & `3s Pose` Countdown**: Instant **Calibrate** button plus **`3s Pose`** hands-free countdown timer.

### 5. Hand Tracking & Local-Axis Palm Orientation
* **Outlier & False-Positive Rejection**: Hand candidate gating requires $\ge 11$ confident joints ($\ge 0.34$ average confidence) and enforces $\le 0.78$ distance from shoulders, plus smooth hold-and-glide recovery when tracking temporarily drops.
* **Local-Axis Palm Flip & Back-of-Hand Swap**: Detects palm facing camera vs. back-of-hand orientation, swaps in `L/R Hand (Back)` (`Kämmenselkä`) if present, or flips along the local finger axis without twisting pointing direction.

### 6. Animation Timeline, Recording & Bezier Curves (`⌘T`)
* **Single-Bar Collapsible Timeline Drawer**: Docked in **2D Puppet Studio** and **Full Stage Preview** (hidden in Clean Feed) with fixed-width mode badges (`LIVE TRACKING`, `REC`, `TIMELINE EDIT`, `OVERDUB`) and a `Rig Setup | Animate` stage toggle.
* **3-Tier Collapsible Limb Tree + Pixel-Locked Dope Sheet**: 6 main groups (**Body & Root**, **Head & Face**, **Left Arm**, **Right Arm**, **Left Leg**, **Right Leg**) share one unified vertical scroll view with Dope Sheet lanes. Collapsed limbs display unified **Summary Diamonds**; expanding reveals the main IK control (`★ L/R Hand IK`, `★ L/R Foot IK`) and individual bone sub-tracks (`Upper Arm`, `Forearm`, `Hand`, `Thigh`, `Shin`, `Foot`) for additive FK fine-tuning directly on stage.
* **Glitch-Scrubbing Keyframe Simplification**: 4-stage post-record pipeline filters 1–5 frame webcam tracking jumps, prunes resting limbs to `0` keys, locks blink peaks, debounces viseme flickers, and fits smooth 2D/1D cubic curves—tunable live inside the **`Simplify`** popover (`Minimal` / `Balanced` / `Detailed` / `Raw 30fps`, tolerance slider, `De-Glitch`).
* **Cubic Bezier Curve Editor & Shortcuts**: One-click easing (`Linear`, `Ease In-Out`, `Ease In`, `Ease Out`, `Hold`), interactive Bézier tangent handles, smooth 60fps isolated-clock playback, optional playback Idle Motion / Auto-Blink / Onion Skinning, `.puppetanim.json` import/export, and native shortcuts (`Space`, `←`/`→`, `Shift+←`/`→`, `⌘←`/`⌘→`, `Backspace`/`Delete`, `K`).

### 7. Character-Only NDI Video Output & Input Sources
* **Live Camera, Video File & Still Photo Inputs**: Switch directly between **Camera**, **Video** (`.mp4`/`.mov`), and **Photo** (`.png`/`.jpg`) reference inputs.
* **Direct NDI Streaming (`NDI Out`)**:
  * Streams `1280×720` live character-only video to **OBS Studio**, **TouchDesigner**, **Resolume**, or **NDI Video Monitor**.
  * Header mode selector: **Transparent (Alpha BGRA)** (straight alpha for compositing directly over backgrounds/paintings), **Match Stage Background**, **Chroma Green**, or **Solid White**.
  * Dynamically loads `/usr/local/lib/libndi.dylib` (NDI Runtime / NDI Tools) at runtime with zero compile-time SDK dependency.
* **4 Workspace Modes**: `Split: Camera + Puppet`, `2D Puppet Studio`, `Full Stage Preview` (with Clean Feed & collapsible Camera PiP), and `Camera & OSC`.

### 8. Low-Latency UDP OSC Broadcasting
* Broadcasts bundled, per-landmark, or axis-grouped float coordinates over UDP (`127.0.0.1:9000` default, up to `120 Hz`) using `/hand/L/...`, `/hand/R/...`, `/pose/...`, and `/face/...`.

---

## System Architecture

```text
macos-native/
├── Info.plist                       # App metadata, camera usage string, window restoration policies
├── Package.swift                    # Swift Package Manager manifest (macOS 14+)
├── build-app.sh                     # Release build & ad-hoc code-signing script
├── README.md                        # Native app documentation
├── Resources/                       # App icon & Aurora Fox bundled cutouts
└── Sources/2DPuppetStudio/
    ├── PuppetStudioApp.swift        # App entry point, lifecycle & AppKit window persistence overrides
    ├── Models/
    │   ├── AnimationModel.swift     # Canonical PuppetPose, AnimationClip, cubic Bezier curves & 60fps clock
    │   ├── KeyframeSimplifier.swift # 4-stage mocap keyframe reduction & tracking-glitch scrubber
    │   ├── PoseExtractor.swift      # Resolution-independent TrackedFrame -> PuppetPose extractor
    │   ├── PuppetModel.swift        # Rig state, pins, layer stack, cached PNG Base64 autosave & .puppet.json I/O
    │   ├── PSDImporter.swift        # Zero-dependency PSD parser, auto-matcher & 1:1 joint calibration
    │   └── TrackerSettings.swift    # Landmark models, calibration baseline & OSC preferences
    ├── OSC/
    │   └── OSCClient.swift          # UDP socket broadcasting for OSC packets
    ├── Output/
    │   └── NDISenderService.swift   # Runtime libndi.dylib loader & straight-alpha BGRA video sender
    ├── Tracking/
    │   ├── HolisticTracker.swift    # AVFoundation capture, Vision requests, video/photo feeds & smoothing
    │   ├── GestureClassifier.swift  # Face/wink measurements, 2.5D head pose, gestures & palm sign
    │   └── OneEuroFilter.swift      # 1 Euro filter for landmark jitter reduction
    └── UI/
        ├── AnimationCurveEditorView.swift # Interactive SwiftUI Canvas Cubic Bezier Graph Editor
        ├── AnimationTimelineView.swift    # Collapsible limb tree, unified Dope Sheet, transport & shortcuts
        ├── ContentView.swift              # Main container, workspace modes, NDI header controls & OSC UI
        ├── CameraPreviewView.swift        # Hardware-accelerated camera preview with skeleton overlays
        └── PuppetStudioView.swift         # Unified stage layout, IK handles, Free Transform, 2-bone IK & pin editor
```

---

## Troubleshooting: macOS Camera Extensions & CoreMediaIO

If your webcam preview fails to start or hangs on launch:

1. **Stuck Virtual Camera Extension (OBS / NDI / Elgato)**:
   * Third-party virtual camera extensions (e.g. `com.obsproject.obs-studio.mac-camera-extension` or legacy DAL plugins in `/Library/CoreMediaIO/Plug-Ins/DAL/`) can occasionally lock macOS's `CoreMediaIO` daemon in a Mach IPC trap.
   * **Fix (Recommended)**: Restart your Mac to clear all kernel Mach IPC ports.
   * **Quick Terminal Fix (Without Reboot)**:
     ```bash
     sudo killall -9 UVCAssistant appleh13camerad cameracaptured com.apple.cmio.registerassistantservice com.obsproject.obs-studio.mac-camera-extension
     ```
2. **Camera Permissions**:
   * Ensure **Puppet Studio** is enabled under **System Settings → Privacy & Security → Camera**.

---

## Roadmap

* [x] **Character-Only NDI Video Output (Alpha BGRA & Chroma)** via runtime `libndi.dylib` detection (`Output/NDISenderService.swift`).
* [x] **Cross-Platform Windows / Linux / macOS Electron Port** (`electron/` + `src/`) sharing the same `.puppet.json` rig format.
* [x] **In-App Animation Timeline & Keyframe Curves** (`AnimationModel.swift`, `KeyframeSimplifier.swift`, `AnimationTimelineView.swift`, `AnimationCurveEditorView.swift`).
* [ ] **Direct Video Export**: Render timeline clips directly to `.mp4` / ProRes 4444 (with alpha channel).
* [ ] **Syphon GPU Texture Output (macOS)** alongside NDI.
* [ ] **Audio Reference Track & Hand Gesture Sprites** on the timeline.

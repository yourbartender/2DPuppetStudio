import SwiftUI

public struct ContentView: View {
    @StateObject private var tracker = HolisticTracker()
    @StateObject private var puppet = PuppetController()
    @StateObject private var ndiSender = NDISenderService()
    @State private var viewMode: AppViewMode = .puppetStudio
    @State private var showFullStageCamera: Bool = true
    @State private var cleanStageFeed: Bool = false

    private let portFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .none
        f.minimum = 1
        f.maximum = 65535
        return f
    }()

    private let dimFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .none
        f.minimum = 1
        f.maximum = 16384
        return f
    }()

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            if !(viewMode == .fullStage && cleanStageFeed) {
                headerBar
                Divider().overlay(Color.white.opacity(0.08))
            }

            if viewMode == .fullStage {
                fullStagePreviewView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewMode == .puppetStudio {
                PuppetStudioView(
                    puppet: puppet,
                    tracker: tracker,
                    ndiSender: ndiSender,
                    onOpenFullStage: { viewMode = .fullStage },
                    onOpenAnimationTab: { viewMode = .animation }
                )
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewMode == .animation {
                AnimationWorkspaceHostView(
                    puppet: puppet,
                    anim: puppet.animationController,
                    tracker: tracker,
                    ndiSender: ndiSender,
                    onOpenFullStage: { viewMode = .fullStage }
                )
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(alignment: .top, spacing: 20) {
                    // Left column: Camera preview + Stats (Camera & OSC tab)
                    VStack(alignment: .leading, spacing: 14) {
                        CameraPreviewView(
                            session: tracker.captureSession,
                            frame: tracker.latestFrame,
                            mirror: tracker.settings.mirror,
                            isRunning: tracker.isRunning,
                            inputSource: tracker.inputSource,
                            mediaImage: tracker.mediaPreviewImage,
                            mediaFileName: tracker.mediaFileName,
                            isMediaPlaying: tracker.isMediaPlaying,
                            calibrationCountdown: tracker.calibrationCountdown,
                            onSelectLiveCamera: { tracker.switchToLiveCamera() },
                            onLoadVideo: { tracker.promptAndLoadVideoFile() },
                            onLoadPhoto: { tracker.promptAndLoadStillImage() },
                            onTogglePlayPause: { tracker.toggleMediaPlayback() }
                        )

                        // 5 Telemetry Tiles including Facial Expressions & Viseme
                        HStack(spacing: 10) {
                            StatTileView(label: "FPS", value: "\(tracker.stats.fps)")
                            StatTileView(label: "MSGS/S", value: "\(tracker.stats.msgsPerSec)")
                            StatTileView(
                                label: "DETECTED",
                                value: "H:\(tracker.stats.hands) P:\(tracker.stats.poses) F:\(tracker.stats.faces)"
                            )
                            StatTileView(label: "HAND GESTURES", value: formattedGestures)
                            StatTileView(label: "VISEME / FACE", value: tracker.latestFrame.faceMetrics.viseme.rawValue)
                        }

                        if let err = tracker.stats.lastError, !err.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.red)
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                Spacer()
                            }
                            .padding(10)
                            .background(Color.red.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.red.opacity(0.35), lineWidth: 1)
                            )
                        }

                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity)

                    // Right column: Controls sidebar
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(spacing: 14) {
                            smoothingAndRateSection
                            faceSection
                            handsSection
                            poseSection
                            cameraSection
                            oscSection
                            mappingSection
                        }
                        .padding(.bottom, 16)
                    }
                    .frame(width: 355)
                }
                .padding(20)
            }
        }
        .background(Color(red: 0.09, green: 0.11, blue: 0.14))
        .preferredColorScheme(.dark)
        .onReceive(NotificationCenter.default.publisher(for: .newPuppetRequested)) { _ in
            puppet.showNewPuppetModal = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .importPSDRequested)) { _ in
            puppet.showPSDImporter = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .saveCharacterPackageRequested)) { _ in
            puppet.exportCharacterPackage()
        }
        .onReceive(NotificationCenter.default.publisher(for: .exportRigOnlyRequested)) { _ in
            puppet.exportRigOnly()
        }
        .onReceive(NotificationCenter.default.publisher(for: .importCharacterRequested)) { _ in
            puppet.importRigFromFile()
        }
        .onReceive(NotificationCenter.default.publisher(for: .undoRequested)) { _ in
            if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.undoManager?.canUndo == true {
                tv.undoManager?.undo()
            } else if (viewMode == .animation || puppet.animationController.isTimelineDrawerOpen) && puppet.animationController.canUndoTimeline && (puppet.animationController.sourceMode != .live || puppet.animationController.stageEditMode == .animate) {
                puppet.animationController.undoTimeline()
            } else {
                puppet.undo()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .redoRequested)) { _ in
            if let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.undoManager?.canRedo == true {
                tv.undoManager?.redo()
            } else if (viewMode == .animation || puppet.animationController.isTimelineDrawerOpen) && puppet.animationController.canRedoTimeline && (puppet.animationController.sourceMode != .live || puppet.animationController.stageEditMode == .animate) {
                puppet.animationController.redoTimeline()
            } else {
                puppet.redo()
            }
        }
        .onChange(of: puppet.showPSDImporter) { syncModalTrackingPause() }
        .onChange(of: puppet.showSheetImporter) { syncModalTrackingPause() }
        .onChange(of: puppet.showNewPuppetModal) { syncModalTrackingPause() }
        .sheet(isPresented: $puppet.showSheetImporter, onDismiss: { syncModalTrackingPause() }) {
            PuppetSheetImporterModal(puppet: puppet)
                .onAppear { tracker.isModalPaused = true }
        }
        .sheet(isPresented: $puppet.showPSDImporter, onDismiss: { syncModalTrackingPause() }) {
            PuppetPSDImporterModal(puppet: puppet)
                .onAppear { tracker.isModalPaused = true }
        }
        .sheet(isPresented: $puppet.showNewPuppetModal, onDismiss: { syncModalTrackingPause() }) {
            NewPuppetModal(puppet: puppet)
                .onAppear { tracker.isModalPaused = true }
        }
    }

    private func syncModalTrackingPause() {
        tracker.isModalPaused = puppet.showPSDImporter || puppet.showSheetImporter || puppet.showNewPuppetModal
    }

    private var formattedGestures: String {
        var parts: [String] = []
        if let l = tracker.stats.gestureL { parts.append("L:\(l)") }
        if let r = tracker.stats.gestureR { parts.append("R:\(r)") }
        return parts.isEmpty ? "—" : parts.joined(separator: "  ")
    }

    private var smoothingLabelText: String {
        let pct = Int((tracker.settings.smoothing * 100).rounded())
        if pct <= 1 {
            return "Off (Instant / 0 Lag)"
        } else if pct < 25 {
            return "\(pct)% (Fast / Low Lag)"
        } else if pct < 60 {
            return "\(pct)% (Balanced)"
        } else {
            return "\(pct)% (Heavy Smooth)"
        }
    }

    private var fullStagePreviewView: some View {
        FullStagePreviewHostView(
            puppet: puppet,
            anim: puppet.animationController,
            tracker: tracker,
            ndiSender: ndiSender,
            showFullStageCamera: $showFullStageCamera,
            cleanStageFeed: $cleanStageFeed,
            onExitFullStage: {
                cleanStageFeed = false
                viewMode = .puppetStudio
            }
        )
    }

    private var headerBar: some View {
        HStack {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.25, green: 0.85, blue: 0.65),
                                    Color(red: 0.15, green: 0.60, blue: 0.90)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 36, height: 36)
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.black)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("2D Puppet Studio")
                        .font(.system(size: 15.5, weight: .bold))
                    Text("Rigging, Animation, Vision AI & OSC")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            // Workspace Mode Switcher (4 clean tabs; semantic Animation = Indigo, Studio/Stage/OSC = Teal)
            HStack(spacing: 4) {
                ForEach(AppViewMode.allCases) { mode in
                    let active = (viewMode == mode)
                    let activeBg: Color = (mode == .animation) ? .indigo : .teal
                    let activeFg: Color = (mode == .animation) ? .white : .black
                    Button {
                        viewMode = mode
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: mode.icon)
                                .font(.system(size: 11))
                            Text(mode.label)
                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(active ? activeBg : Color.clear)
                        .foregroundStyle(active ? activeFg : Color.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Color.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            Spacer()

            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Button {
                        puppet.undo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 11.5, weight: .semibold))
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!puppet.canUndo)
                    .help("Undo (⌘Z)")

                    Button {
                        puppet.redo()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                            .font(.system(size: 11.5, weight: .semibold))
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!puppet.canRedo)
                    .help("Redo (⇧⌘Z)")
                }

                ndiControlPill

                // Flat status indicator (clicking navigates to Camera & OSC settings)
                Button {
                    viewMode = .trackerOnly
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(tracker.isRunning ? Color.green : Color.secondary.opacity(0.45))
                            .frame(width: 6.5, height: 6.5)
                        Text("OSC UDP")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .help("Open Camera & OSC settings")

                Button {
                    tracker.isRunning.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "power")
                        Text(tracker.isRunning ? "Stop" : "Start tracking")
                            .fontWeight(.semibold)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(tracker.isRunning ? Color.red : Color.teal)
                    .foregroundStyle(tracker.isRunning ? Color.white : Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 11)
        .background(Color.black.opacity(0.25))
    }

    private var ndiControlPill: some View {
        let isLive = ndiSender.isEnabled
        let fg: Color = isLive ? .green : (ndiSender.isRuntimeAvailable ? .secondary : .gray.opacity(0.5))
        return HStack(spacing: 4) {
            Button {
                ndiSender.isEnabled.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isLive ? "antenna.radiowaves.left.and.right" : "video.badge.waveform")
                        .font(.system(size: 11))
                    Text(isLive ? "NDI Live" : "NDI Out")
                        .font(.system(size: 11, weight: .semibold))
                }
                .padding(.leading, 10)
                .padding(.trailing, 6)
                .padding(.vertical, 5)
            }
            .buttonStyle(.plain)
            .disabled(!ndiSender.isRuntimeAvailable)

            Menu {
                ForEach(NDIBackgroundMode.allCases, id: \.rawValue) { mode in
                    Button {
                        ndiSender.backgroundMode = mode
                    } label: {
                        Text(ndiSender.backgroundMode == mode ? "✓ \(mode.label)" : mode.label)
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .padding(.trailing, 8)
                    .padding(.vertical, 5)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .background(isLive ? Color.green.opacity(0.22) : Color.white.opacity(0.06))
        .foregroundStyle(fg)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(isLive ? Color.green.opacity(0.55) : Color.white.opacity(0.12), lineWidth: 1))
        .help(ndiSender.isRuntimeAvailable
              ? "Stream character via NDI (\(ndiSender.backgroundMode.label))"
              : "NDI Runtime not detected — place libndi.dylib in ~/Library/Application Support/2DPuppetStudio/lib/ or install NDI Runtime")
    }

    // MARK: - Sidebar Sections

    private var smoothingAndRateSection: some View {
        SectionCard(title: "Responsiveness & Send Rate", systemImage: "waveform.path.ecg") {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    FieldLabel("MOVEMENT SMOOTHING")
                    Spacer()
                    Text(smoothingLabelText)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(tracker.settings.smoothing <= 0.01 ? Color.orange : Color.teal)
                }
                Slider(value: $tracker.settings.smoothing, in: 0.0...1.0, step: 0.01)
                    .tint(.teal)
                HStack {
                    Text("← 0%: Instant (Zero Lag)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("100%: Max Smooth →")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
            }

            Divider().overlay(Color.white.opacity(0.07))

            SliderControlRow(
                label: "OSC SEND RATE",
                value: $tracker.settings.fps,
                range: 5...120,
                step: 1,
                format: "%.0f Hz"
            )
        }
    }

    private var faceSection: some View {
        let fm = tracker.latestFrame.faceMetrics
        return SectionCard(title: "Face & Expressions", systemImage: "face.smiling") {
            ToggleRow(label: "Track face & head pose", isOn: $tracker.settings.trackFace)
            if tracker.settings.trackFace {
                // Calibration button for glasses & beard
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Button {
                            tracker.calibrateNeutralFace()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "scope")
                                Text(tracker.calibrationBaseline.isCalibrated ? "Re-Calibrate Neutral Face" : "Calibrate Neutral Face")
                                    .fontWeight(.semibold)
                            }
                            .font(.system(size: 11.5))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(Color.teal)
                            .foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        if tracker.calibrationBaseline.isCalibrated {
                            Button("Reset") {
                                tracker.resetFaceCalibration()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    Text("Look straight ahead with a relaxed face & click Calibrate to set your personal zero baseline.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .padding(8)
                .background(Color.white.opacity(0.03))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                // Live Expression Bars
                VStack(alignment: .leading, spacing: 5) {
                    ExpressionBarRow(label: "Mouth / Jaw Open", value: Double(fm.mouthOpen), color: .orange)
                    ExpressionBarRow(label: "Smile / Width", value: Double(fm.mouthSmile), color: .green)
                    ExpressionBarRow(label: "Eyebrows Raise", value: Double(fm.browRaise), color: .cyan)
                    ExpressionBarRow(label: "Left Eye Wink", value: Double(fm.eyeBlinkL), color: .yellow)
                    ExpressionBarRow(label: "Right Eye Wink", value: Double(fm.eyeBlinkR), color: .yellow)
                    ExpressionBarRow(label: "Head Tilt (Roll)", value: Double(min(1, abs(fm.roll) / 0.5)), color: .purple)
                }
                .padding(.vertical, 4)

                SliderControlRow(
                    label: "MOUTH SENSITIVITY",
                    value: $tracker.settings.mouthSensitivity,
                    range: 0.4...3.0,
                    step: 0.05,
                    format: "%.2fx"
                )
                SliderControlRow(
                    label: "EYEBROW SENSITIVITY",
                    value: $tracker.settings.browSensitivity,
                    range: 0.4...3.0,
                    step: 0.05,
                    format: "%.2fx"
                )
                SliderControlRow(
                    label: "EYE BLINK SENSITIVITY",
                    value: $tracker.settings.blinkSensitivity,
                    range: 0.4...3.0,
                    step: 0.05,
                    format: "%.2fx"
                )

                Divider().overlay(Color.white.opacity(0.07))

                VStack(alignment: .leading, spacing: 6) {
                    FieldLabel("2D PUPPET FACIAL ANIMATION")

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Eyes & Eyebrows Mode")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Picker("", selection: $puppet.eyeAnimationMode) {
                            ForEach(EyeAnimationMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mouth Visemes Mode")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Picker("", selection: $puppet.mouthAnimationMode) {
                            ForEach(MouthAnimationMode.allCases) { mode in
                                Text(mode.label).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }

                    Toggle("Jaw Stretch Warp (Disable for Robot Head)", isOn: $puppet.jawWarpEnabled)
                        .font(.system(size: 10.5))
                        .toggleStyle(.checkbox)

                    Toggle("Auto-Blink When Gaze Still", isOn: $puppet.autoBlinkEnabled)
                        .font(.system(size: 10.5))
                        .toggleStyle(.checkbox)
                }

                Divider().overlay(Color.white.opacity(0.07))

                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("OSC LANDMARK COUNT")
                    Picker("", selection: $tracker.settings.faceTier) {
                        ForEach(FaceTier.allCases) { tier in
                            Text(tier.label).tag(tier)
                        }
                    }
                    .labelsHidden()
                }
                ToggleRow(
                    label: "/face/landmark/N (per-point)",
                    isOn: $tracker.settings.faceSendLandmarks
                )
                ToggleRow(
                    label: "/face bundled floats",
                    isOn: $tracker.settings.faceSendBundled
                )
                ToggleRow(
                    label: "/face/x|y|z (per axis)",
                    isOn: $tracker.settings.faceSendAxisGrouped
                )
                ToggleRow(
                    label: "/face/blendshape/* (expressions)",
                    isOn: $tracker.settings.faceSendBlendshapes
                )
            }
        }
    }

    private var handsSection: some View {
        SectionCard(title: "Hands", systemImage: "hand.raised") {
            ToggleRow(label: "Track hands", isOn: $tracker.settings.trackHands)
            if tracker.settings.trackHands {
                ToggleRow(
                    label: "/hand/L|R/landmark/0..20",
                    isOn: $tracker.settings.handsSendLandmarks
                )
                ToggleRow(
                    label: "/hand/L|R bundled floats",
                    isOn: $tracker.settings.handsSendBundled
                )
                ToggleRow(
                    label: "/hand/L|R/x|y|z (21 per axis)",
                    isOn: $tracker.settings.handsSendAxisGrouped
                )
                ToggleRow(
                    label: "/hand/L|R/gesture + /pinch",
                    isOn: $tracker.settings.handsSendGesture
                )
            }
        }
    }

    private var poseSection: some View {
        SectionCard(title: "Pose (body)", systemImage: "figure.stand") {
            ToggleRow(label: "Track pose", isOn: $tracker.settings.trackPose)
            if tracker.settings.trackPose {
                ToggleRow(
                    label: "/pose/landmark/0..32",
                    isOn: $tracker.settings.poseSendLandmarks
                )
                ToggleRow(
                    label: "/pose bundled floats",
                    isOn: $tracker.settings.poseSendBundled
                )
                ToggleRow(
                    label: "/pose/x|y|z (33 per axis)",
                    isOn: $tracker.settings.poseSendAxisGrouped
                )
            }
        }
    }

    private var cameraSection: some View {
        SectionCard(title: "Camera & Reference Media", systemImage: "video") {
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel("INPUT SOURCE")
                HStack(spacing: 6) {
                    Button {
                        tracker.switchToLiveCamera()
                    } label: {
                        Label("Camera", systemImage: "video.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(tracker.inputSource == .camera ? .teal : .gray.opacity(0.4))
                    .controlSize(.small)

                    Button {
                        tracker.promptAndLoadVideoFile()
                    } label: {
                        Label("Video…", systemImage: "film")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(tracker.inputSource == .videoFile ? .teal : .gray.opacity(0.4))
                    .controlSize(.small)

                    Button {
                        tracker.promptAndLoadStillImage()
                    } label: {
                        Label("Photo…", systemImage: "photo")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(tracker.inputSource == .stillImage ? .teal : .gray.opacity(0.4))
                    .controlSize(.small)
                }
            }

            if tracker.inputSource != .camera, let name = tracker.mediaFileName {
                HStack(spacing: 6) {
                    Image(systemName: tracker.inputSource == .videoFile ? "film" : "photo")
                        .foregroundStyle(.teal)
                    Text(name)
                        .font(.system(size: 11, design: .monospaced))
                        .lineLimit(1)
                    Spacer()
                    if tracker.inputSource == .videoFile {
                        Button {
                            tracker.toggleMediaPlayback()
                        } label: {
                            Image(systemName: tracker.isMediaPlaying ? "pause.fill" : "play.fill")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                FieldLabel("DEVICE")
                Picker("", selection: $tracker.selectedCameraId) {
                    ForEach(tracker.cameras) { cam in
                        Text(cam.name).tag(cam.id)
                    }
                }
                .labelsHidden()
            }
            ToggleRow(label: "Mirror horizontally", isOn: $tracker.settings.mirror)
        }
    }

    private var oscSection: some View {
        SectionCard(title: "OSC destination", systemImage: "dot.radiowaves.left.and.right") {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("HOST")
                    TextField("127.0.0.1", text: $tracker.settings.host)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                }
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("PORT")
                    TextField("9000", value: $tracker.settings.port, formatter: portFormatter)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .frame(width: 95)
                }
            }
            ToggleRow(
                label: "Send frame as atomic #bundle",
                isOn: $tracker.settings.sendAsOscBundle
            )
        }
    }

    private var mappingSection: some View {
        SectionCard(title: "Coordinate mapping", systemImage: "viewfinder") {
            VStack(alignment: .leading, spacing: 4) {
                FieldLabel("MODE")
                Picker("", selection: $tracker.settings.mapping) {
                    ForEach(MappingMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
            }

            if tracker.settings.mapping == .centeredAspect {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("SCREEN W")
                        TextField("1920", value: $tracker.settings.screenWidth, formatter: dimFormatter)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("SCREEN H")
                        TextField("1080", value: $tracker.settings.screenHeight, formatter: dimFormatter)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                    }
                }
            }
        }
    }
}

// MARK: - Reusable Subviews

private struct StatTileView: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 14.5, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct SectionCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.teal)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct FieldLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
    }
}

private struct ToggleRow: View {
    let label: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(label)
                .font(.system(size: 11.5, design: .monospaced))
                .lineLimit(1)
            Spacer()
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

private struct SliderControlRow: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                FieldLabel(label)
                Spacer()
                Text(String(format: format, value))
                    .font(.system(size: 11.5, design: .monospaced))
            }
            Slider(value: $value, in: range, step: step)
                .tint(.teal)
        }
    }
}

private struct FullStagePreviewHostView: View {
    @ObservedObject var puppet: PuppetController
    @ObservedObject var anim: PuppetAnimationController
    @ObservedObject var tracker: HolisticTracker
    var ndiSender: NDISenderService
    @Binding var showFullStageCamera: Bool
    @Binding var cleanStageFeed: Bool
    var onExitFullStage: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                PuppetStageView(
                    puppet: puppet,
                    frame: tracker.latestFrame,
                    isCalibrated: tracker.calibrationBaseline.isCalibrated,
                    onCalibrate: { tracker.calibrateNeutralFace() },
                    fillsWindow: true,
                    showOverlayControls: !cleanStageFeed,
                    allowPartEditing: anim.isTimelineDrawerOpen && !cleanStageFeed,
                    onToggleFullStage: onExitFullStage,
                    calibrationBaseline: tracker.calibrationBaseline,
                    calibrationCountdown: tracker.calibrationCountdown,
                    poseCountdownSeconds: $tracker.settings.poseCountdownSeconds,
                    onCountdownCalibrate: { tracker.startCountdownCalibration(seconds: tracker.settings.poseCountdownSeconds) },
                    ndiSender: ndiSender
                )

                // Bottom floating control & PiP camera bar
                HStack(alignment: .bottom, spacing: 14) {
                    if showFullStageCamera && !cleanStageFeed {
                        VStack(alignment: .leading, spacing: 6) {
                            CameraPreviewView(
                                session: tracker.captureSession,
                                frame: tracker.latestFrame,
                                mirror: tracker.settings.mirror,
                                isRunning: tracker.isRunning,
                                inputSource: tracker.inputSource,
                                mediaImage: tracker.mediaPreviewImage,
                                mediaFileName: tracker.mediaFileName,
                                isMediaPlaying: tracker.isMediaPlaying,
                                calibrationCountdown: tracker.calibrationCountdown,
                                onSelectLiveCamera: { tracker.switchToLiveCamera() },
                                onLoadVideo: { tracker.promptAndLoadVideoFile() },
                                onLoadPhoto: { tracker.promptAndLoadStillImage() },
                                onTogglePlayPause: { tracker.toggleMediaPlayback() }
                            )
                            .frame(width: 260)
                            .shadow(color: .black.opacity(0.6), radius: 10, x: 0, y: 4)
                        }
                    }

                    if !cleanStageFeed {
                        HStack(spacing: 10) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    anim.isTimelineDrawerOpen.toggle()
                                }
                            } label: {
                                Label(
                                    anim.isTimelineDrawerOpen ? "Hide Timeline" : "Timeline",
                                    systemImage: "timeline.selection"
                                )
                                .font(.system(size: 11.5, weight: .bold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(anim.isRecording ? .red : (anim.isTimelineDrawerOpen ? .teal : .indigo))
                            .controlSize(.small)

                            Button {
                                showFullStageCamera.toggle()
                            } label: {
                                Label(
                                    showFullStageCamera ? "Hide Camera" : "Show Camera",
                                    systemImage: showFullStageCamera ? "video.slash.fill" : "video.fill"
                                )
                                .font(.system(size: 11.5, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.teal)
                            .controlSize(.small)

                            Picker("", selection: $puppet.stageBackground) {
                                ForEach(PuppetStageBackground.allCases) { bg in
                                    Text(bg.label).tag(bg)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 170)
                            .controlSize(.small)

                            Button {
                                cleanStageFeed = true
                            } label: {
                                Label("Clean Feed (Hide UI)", systemImage: "eye.slash")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Hides all toolbars and camera preview for clean OBS / Syphon / NDI window capture")

                            Button {
                                onExitFullStage()
                            } label: {
                                Label("Back to Studio", systemImage: "slider.horizontal.3")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.72))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1)
                        )
                    } else {
                        Button {
                            cleanStageFeed = false
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "eye")
                                Text("Show Controls")
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.38))
                            .foregroundStyle(.white.opacity(0.75))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()
                }
                .padding(16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !cleanStageFeed && anim.isTimelineDrawerOpen {
                AnimationTimelineView(
                    puppet: puppet,
                    anim: anim,
                    tracker: tracker,
                    onClose: {
                        anim.isTimelineDrawerOpen = false
                    }
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
                .background(Color(red: 0.06, green: 0.07, blue: 0.10))
            }
        }
    }
}

// MARK: - Dedicated Animation Tab Workspace (Stage + Optional Camera + Full Resizable Timeline)

private struct AnimationWorkspaceHostView: View {
    @ObservedObject var puppet: PuppetController
    @ObservedObject var anim: PuppetAnimationController
    @ObservedObject var tracker: HolisticTracker
    var ndiSender: NDISenderService
    var onOpenFullStage: () -> Void

    @State private var showCameraPanel: Bool = true
    @State private var cameraWidth: CGFloat = 300
    @State private var timelineHeight: CGFloat = 300

    var body: some View {
        GeometryReader { geo in
            let maxTimelineH = max(200, geo.size.height - 220)
            let clampedTimelineH = min(maxTimelineH, max(190, timelineHeight))

            VStack(spacing: 0) {
                // Top Pane: Puppet Stage (+ optional resizable Camera panel)
                HStack(spacing: 0) {
                    if showCameraPanel {
                        VStack(spacing: 8) {
                            CameraPreviewView(
                                session: tracker.captureSession,
                                frame: tracker.latestFrame,
                                mirror: tracker.settings.mirror,
                                isRunning: tracker.isRunning,
                                inputSource: tracker.inputSource,
                                mediaImage: tracker.mediaPreviewImage,
                                mediaFileName: tracker.mediaFileName,
                                isMediaPlaying: tracker.isMediaPlaying,
                                calibrationCountdown: tracker.calibrationCountdown,
                                onSelectLiveCamera: { tracker.switchToLiveCamera() },
                                onLoadVideo: { tracker.promptAndLoadVideoFile() },
                                onLoadPhoto: { tracker.promptAndLoadStillImage() },
                                onTogglePlayPause: { tracker.toggleMediaPlayback() }
                            )
                            HStack(spacing: 8) {
                                Text("Smoothing")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Slider(value: $tracker.settings.smoothing, in: 0.0...0.90)
                                    .controlSize(.mini)
                                    .tint(.teal)
                                Text(String(format: "%.0f%%", tracker.settings.smoothing * 100))
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 32, alignment: .trailing)
                                Button {
                                    showCameraPanel = false
                                } label: {
                                    Image(systemName: "sidebar.left")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Hide Camera Panel")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.04))
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                        }
                        .frame(width: max(200, min(520, cameraWidth)))

                        // Vertical drag splitter between Camera & Stage
                        Rectangle()
                            .fill(Color.white.opacity(0.08))
                            .frame(width: 6)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 1)
                                    .onChanged { val in
                                        cameraWidth = max(200, min(520, cameraWidth + val.translation.width))
                                    }
                            )
                            .onHover { inside in
                                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                            }
                    }

                    ZStack(alignment: .topLeading) {
                        PuppetStageView(
                            puppet: puppet,
                            frame: tracker.latestFrame,
                            isCalibrated: tracker.calibrationBaseline.isCalibrated,
                            onCalibrate: { tracker.calibrateNeutralFace() },
                            allowPartEditing: true,
                            onToggleFullStage: onOpenFullStage,
                            calibrationBaseline: tracker.calibrationBaseline,
                            calibrationCountdown: tracker.calibrationCountdown,
                            poseCountdownSeconds: $tracker.settings.poseCountdownSeconds,
                            onCountdownCalibrate: { tracker.startCountdownCalibration(seconds: tracker.settings.poseCountdownSeconds) },
                            ndiSender: ndiSender
                        )

                        if !showCameraPanel {
                            Button {
                                showCameraPanel = true
                            } label: {
                                Label("Camera", systemImage: "video.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.black.opacity(0.7))
                                    .foregroundStyle(.secondary)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 70)
                            .padding(.leading, 10)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Horizontal drag splitter between Stage & Animation Timeline
                ZStack {
                    Color.white.opacity(0.04)
                    Capsule()
                        .fill(Color.indigo.opacity(0.55))
                        .frame(width: 48, height: 3.5)
                }
                .frame(height: 10)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { val in
                            timelineHeight = max(190, min(maxTimelineH, timelineHeight - val.translation.height))
                        }
                )
                .onHover { inside in
                    if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
                }

                AnimationTimelineView(
                    puppet: puppet,
                    anim: anim,
                    tracker: tracker,
                    isDedicatedTab: true
                )
                .frame(height: clampedTimelineH)
            }
        }
    }
}

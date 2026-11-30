import SwiftUI
import AppKit

/// Collapsible bottom Animation Timeline Drawer (shown in 2D Puppet Studio & Full Stage Preview).
/// Features 3-tier collapsible limbs, high-DPI Dope Sheet, Cubic Bezier Curve Editor,
/// Live / Recording / Timeline Edit mode indicators, and non-destructive Keyframe Simplification.
public struct AnimationTimelineView: View {
    @ObservedObject public var puppet: PuppetController
    @ObservedObject public var anim: PuppetAnimationController
    @ObservedObject public var tracker: HolisticTracker
    public var onClose: () -> Void

    @State private var drawerHeight: CGFloat = 250
    @State private var pixelsPerSecond: CGFloat = 110
    @State private var scrollOffsetX: CGFloat = 0
    @State private var verticalScrollOffset: CGFloat = 0
    @State private var recordCountdownTimer: Timer? = nil
    @State private var statusFlashText: String = ""

    // Dope Sheet interactive drag state
    @State private var dragMode: DopeDragMode = .none
    @State private var marqueeRect: CGRect? = nil
    @State private var keyDragStartSnapshot: AnimationClip? = nil
    @State private var keyDragAnchorX: CGFloat = 0
    @State private var keyDragIDs: Set<String> = []
    @State private var keyDragDuplicateDone: Bool = false
    @State private var stretchAnchorTime: Double = 0
    @State private var stretchStartSpan: Double = 1.0
    @State private var stretchIsLeftHandle: Bool = false
    @State private var dragHudLabel: String = ""

    private enum DopeDragMode {
        case none
        case scrubPlayhead
        case moveKeys
        case stretchKeys
        case marquee
    }

    private struct TimelineRowItem: Identifiable {
        let id: String
        let isGroupHeader: Bool
        let group: AnimationGroupID
        let subTrack: AnimationSubTrack?
        let title: String
        let isPrimary: Bool
        let channelIDs: [String]
    }

    private let rowHeight: CGFloat = 26
    private let rulerHeight: CGFloat = 24
    private let treeWidth: CGFloat = 232

    public init(
        puppet: PuppetController,
        anim: PuppetAnimationController,
        tracker: HolisticTracker,
        onClose: @escaping () -> Void
    ) {
        self.puppet = puppet
        self.anim = anim
        self.tracker = tracker
        self.onClose = onClose
    }

    private var visibleRows: [TimelineRowItem] {
        var rows: [TimelineRowItem] = []
        for group in AnimationGroupID.allCases {
            rows.append(
                TimelineRowItem(
                    id: "group:\(group.rawValue)",
                    isGroupHeader: true,
                    group: group,
                    subTrack: nil,
                    title: group.title,
                    isPrimary: true,
                    channelIDs: AnimationTrackRegistry.channelIDs(in: group)
                )
            )
            if anim.expandedGroups.contains(group) {
                let subs = AnimationTrackRegistry.subTracksByGroup[group] ?? []
                for sub in subs {
                    rows.append(
                        TimelineRowItem(
                            id: "sub:\(sub.id)",
                            isGroupHeader: false,
                            group: group,
                            subTrack: sub,
                            title: sub.title,
                            isPrimary: sub.isPrimaryControl,
                            channelIDs: sub.channelIDs
                        )
                    )
                }
            }
        }
        return rows
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Top Resize Drag Bar
            ZStack {
                Color.white.opacity(0.05)
                Capsule()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 44, height: 3.5)
            }
            .frame(height: 8)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { val in
                        let next = drawerHeight - val.translation.height
                        drawerHeight = max(185, min(520, next))
                    }
            )
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }

            // 1. Transport, Mode Switcher & Recording Strip
            transportHeaderBar

            Divider().overlay(Color.white.opacity(0.08))

            // 2. Easing / Keyframe Tools + Optional Quick Face Bar
            keyframeToolsBar

            // 3. Post-Record Non-Destructive Simplification Banner
            if anim.showSimplificationBanner, let stats = anim.lastSimplificationStats {
                simplificationBanner(stats: stats)
            }

            Divider().overlay(Color.white.opacity(0.08))

            // 4. Main Split Body: Collapsible Limb Tree + Dope Sheet / Curve Editor
            HStack(spacing: 0) {
                // Left Pane: Collapsible Limb Tree
                VStack(spacing: 0) {
                    // Corner Header above tree
                    HStack(spacing: 6) {
                        Text("LIMBS & PARTS")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            if anim.expandedGroups.count == AnimationGroupID.allCases.count {
                                anim.expandedGroups.removeAll()
                            } else {
                                anim.expandedGroups = Set(AnimationGroupID.allCases)
                            }
                        } label: {
                            Image(systemName: anim.expandedGroups.isEmpty ? "chevron.down.square" : "chevron.up.square")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(anim.expandedGroups.isEmpty ? "Expand All Limbs" : "Collapse All Limbs")
                    }
                    .padding(.horizontal, 10)
                    .frame(height: rulerHeight)
                    .background(Color.black.opacity(0.35))

                    Divider().overlay(Color.white.opacity(0.07))

                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 0) {
                            ForEach(visibleRows) { row in
                                treeRowView(row)
                                    .frame(height: rowHeight)
                            }
                        }
                    }
                }
                .frame(width: treeWidth)
                .background(Color(red: 0.08, green: 0.09, blue: 0.12))

                Divider().overlay(Color.white.opacity(0.10))

                // Right Pane: Dope Sheet OR Curve Editor
                if anim.showCurveEditor {
                    AnimationCurveEditorView(
                        anim: anim,
                        timeStart: 0.0,
                        pixelsPerSecond: pixelsPerSecond,
                        scrollOffsetX: scrollOffsetX
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    dopeSheetPane
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: drawerHeight)
        .background(Color(red: 0.07, green: 0.08, blue: 0.11))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(anim.isRecording ? Color.red.opacity(0.75) : Color.white.opacity(0.12), lineWidth: anim.isRecording ? 1.8 : 1)
        )
        .onDisappear {
            recordCountdownTimer?.invalidate()
            recordCountdownTimer = nil
        }
    }

    // MARK: - 1. Transport & Mode Header Bar

    private var transportHeaderBar: some View {
        HStack(spacing: 8) {
            // Unmistakable Live / Recording / Timeline Mode Badge
            modeStatusPill

            // Source Mode Segmented Switch (Live | Timeline | Overdub)
            HStack(spacing: 2) {
                ForEach(TimelineSourceMode.allCases) { m in
                    let active = (anim.sourceMode == m)
                    Button {
                        if anim.isRecording { _ = anim.stopRecordingAndSimplify() }
                        anim.sourceMode = m
                        if m == .timeline {
                            anim.stageEditMode = .animate
                        } else if m == .live {
                            anim.isPlaying = false
                        }
                    } label: {
                        Text(m.label)
                            .font(.system(size: 10, weight: active ? .bold : .medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(active ? sourceModeTint(m) : Color.clear)
                            .foregroundStyle(active ? .black : .secondary)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 6))

            Divider().frame(height: 16).overlay(Color.white.opacity(0.12))

            // Playback Transport Controls
            HStack(spacing: 3) {
                Button {
                    anim.isPlaying = false
                    anim.playheadTime = anim.activeClip.loopIn ?? 0.0
                } label: {
                    Image(systemName: "backward.end.fill").font(.system(size: 10))
                }
                .buttonStyle(.bordered).controlSize(.mini)
                .help("Jump to Start")

                Button {
                    if let prev = anim.activeClip.nearestKeyframeTime(from: anim.playheadTime, forward: false) {
                        anim.isPlaying = false
                        anim.sourceMode = .timeline
                        anim.playheadTime = prev
                    }
                } label: {
                    Image(systemName: "chevron.left.to.line").font(.system(size: 10))
                }
                .buttonStyle(.bordered).controlSize(.mini)
                .help("Previous Keyframe")

                Button {
                    if anim.isRecording {
                        _ = anim.stopRecordingAndSimplify()
                    } else {
                        if anim.sourceMode == .live {
                            anim.sourceMode = .timeline
                        }
                        if anim.playheadTime >= anim.activeClip.duration - 0.02 {
                            anim.playheadTime = 0.0
                        }
                        anim.isPlaying.toggle()
                    }
                } label: {
                    Image(systemName: anim.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 10.5))
                        .frame(width: 18)
                }
                .buttonStyle(.borderedProminent)
                .tint(anim.isPlaying ? .cyan : .teal)
                .controlSize(.mini)
                .help("Play / Pause Timeline")

                Button {
                    if let next = anim.activeClip.nearestKeyframeTime(from: anim.playheadTime, forward: true) {
                        anim.isPlaying = false
                        anim.sourceMode = .timeline
                        anim.playheadTime = next
                    }
                } label: {
                    Image(systemName: "chevron.right.to.line").font(.system(size: 10))
                }
                .buttonStyle(.bordered).controlSize(.mini)
                .help("Next Keyframe")

                Button {
                    anim.mutateActiveClip(recordUndo: false) { $0.loop.toggle() }
                } label: {
                    Image(systemName: "repeat")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(anim.activeClip.loop ? .cyan : .secondary)
                }
                .buttonStyle(.bordered).controlSize(.mini)
                .help("Loop Playback")
            }

            // Record & 3s Countdown Record Buttons
            HStack(spacing: 4) {
                Button {
                    if anim.isRecording {
                        _ = anim.stopRecordingAndSimplify()
                    } else {
                        startRecordingNow(overdub: anim.sourceMode == .overdub)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(anim.isRecording ? Color.white : Color.red)
                            .frame(width: 7, height: 7)
                        Text(anim.isRecording ? "Stop" : "Rec")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(anim.isRecording ? Color.red : Color.red.opacity(0.22))
                    .foregroundStyle(anim.isRecording ? .white : .red)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Color.red.opacity(0.65), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Record live camera/video motion onto armed limbs (auto-simplifies on Stop)")

                Button {
                    startCountdownRecord()
                } label: {
                    Text(anim.recordCountdown > 0 ? "\(anim.recordCountdown)s…" : "3s")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3.5)
                        .background(anim.recordCountdown > 0 ? Color.orange : Color.white.opacity(0.08))
                        .foregroundStyle(anim.recordCountdown > 0 ? .black : .orange)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(anim.isRecording)
                .help("3-second countdown before recording so you can get in frame")
            }

            // Timecode & Frame Display
            let frameNum = Int((anim.playheadTime * anim.activeClip.fps).rounded())
            Text(String(format: "%05.2fs · F%03d", anim.playheadTime, frameNum))
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.cyan)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.45))
                .clipShape(RoundedRectangle(cornerRadius: 5))

            Spacer()

            // Clip Picker & Options Menu
            Menu {
                ForEach(anim.clips) { clip in
                    Button {
                        anim.activeClipID = clip.id
                        anim.playheadTime = 0
                        anim.selectedKeyframeIDs.removeAll()
                    } label: {
                        HStack {
                            Text("\(clip.name) (\(clip.totalKeyframeCount) keys)")
                            if clip.id == anim.activeClipID { Image(systemName: "checkmark") }
                        }
                    }
                }
                Divider()
                Button { anim.createNewClip() } label: { Label("New Clip…", systemImage: "plus") }
                Button { anim.duplicateActiveClip() } label: { Label("Duplicate Clip", systemImage: "doc.on.doc") }
                Button(role: .destructive) { anim.deleteActiveClip() } label: { Label("Clear / Delete Clip", systemImage: "trash") }
                Divider()
                Button { anim.exportActiveClipToFile(characterName: puppet.characterName) } label: {
                    Label("Export Clip (.puppetanim.json)…", systemImage: "square.and.arrow.up")
                }
                Button { anim.importClipFromFile() } label: {
                    Label("Import Clip (.puppetanim.json)…", systemImage: "square.and.arrow.down")
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "film").font(.system(size: 10))
                    Text(anim.activeClip.name)
                        .font(.system(size: 10.5, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 8))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            // Playback Options Menu (Idle Motion, Auto-Blink, De-Glitch, FPS, Duration)
            Menu {
                Toggle("Idle Motion During Playback", isOn: Binding(
                    get: { anim.activeClip.applyIdleMotionDuringPlayback ?? false },
                    set: { v in anim.mutateActiveClip(recordUndo: false) { $0.applyIdleMotionDuringPlayback = v } }
                ))
                Toggle("Auto-Blink During Playback", isOn: Binding(
                    get: { anim.activeClip.applyAutoBlinkDuringPlayback ?? false },
                    set: { v in anim.mutateActiveClip(recordUndo: false) { $0.applyAutoBlinkDuringPlayback = v } }
                ))
                Divider()
                Button {
                    let removed = anim.deglitchActiveClip(strength: 1.0)
                    flashStatus(removed > 0 ? "Removed \(removed) tracking glitch keys" : "No tracking spikes found")
                } label: {
                    Label("De-Glitch Clip (Remove Spikes)", systemImage: "wand.and.stars")
                }
                Divider()
                Menu("Clip Duration (\(String(format: "%.0fs", anim.activeClip.duration)))") {
                    ForEach([3.0, 6.0, 10.0, 15.0, 30.0, 60.0], id: \.self) { dur in
                        Button("\(Int(dur)) seconds") {
                            anim.mutateActiveClip(recordUndo: false) { $0.duration = dur }
                        }
                    }
                }
                Menu("Frame Rate (\(Int(anim.activeClip.fps)) fps)") {
                    ForEach([24.0, 30.0, 60.0], id: \.self) { f in
                        Button("\(Int(f)) fps") {
                            anim.mutateActiveClip(recordUndo: false) { $0.fps = f }
                        }
                    }
                }
                Menu("Playback Speed (\(String(format: "%.2g×", anim.playbackSpeed)))") {
                    ForEach([0.25, 0.5, 1.0, 1.5, 2.0], id: \.self) { sp in
                        Button("\(String(format: "%.2g×", sp))") { anim.playbackSpeed = sp }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 10))
                    Text("Options").font(.system(size: 10.5, weight: .medium))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            // Close Drawer Button
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(5)
                    .background(Color.white.opacity(0.06))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Hide Timeline Drawer")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.28))
    }

    private var modeStatusPill: some View {
        let isRec = anim.isRecording
        let color: Color = isRec ? .red : sourceModeTint(anim.sourceMode)
        let text: String = isRec
            ? String(format: "REC %.1fs", anim.playheadTime)
            : (anim.isPlaying ? "PLAYING" : anim.sourceMode.badgeTitle)

        return HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(text)
                .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.14))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(color.opacity(0.55), lineWidth: 1))
        .fixedSize()
    }

    private func sourceModeTint(_ mode: TimelineSourceMode) -> Color {
        switch mode {
        case .live: return .green
        case .timeline: return .cyan
        case .overdub: return .orange
        }
    }

    // MARK: - 2. Keyframe Tools, Easing Presets & Quick Face Bar

    private var keyframeToolsBar: some View {
        HStack(spacing: 7) {
            // Auto-Key & Insert Key
            Button {
                anim.autoKeyEnabled.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "diamond.fill").font(.system(size: 8.5))
                    Text("Auto-Key").font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(anim.autoKeyEnabled ? Color.orange.opacity(0.24) : Color.white.opacity(0.06))
                .foregroundStyle(anim.autoKeyEnabled ? .orange : .secondary)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Automatically create/update keyframes when moving limbs on stage in Animate mode")

            Button {
                stampCurrentPoseForSelectedTrack()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "plus.diamond.fill").font(.system(size: 9.5))
                    Text("Key").font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.cyan.opacity(0.18))
                .foregroundStyle(.cyan)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Insert a keyframe at the current playhead for the selected limb/sub-track")

            Button {
                anim.onionSkinEnabled.toggle()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "square.on.square.dashed").font(.system(size: 9.5))
                    Text("Onion").font(.system(size: 10, weight: .medium))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(anim.onionSkinEnabled ? Color.purple.opacity(0.28) : Color.white.opacity(0.06))
                .foregroundStyle(anim.onionSkinEnabled ? .purple : .secondary)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Show translucent cyan/amber ghosts of previous & next keyframes on stage")

            Divider().frame(height: 14).overlay(Color.white.opacity(0.12))

            // Easing Quick-Buttons (apply to selected keyframes)
            let hasSel = !anim.selectedKeyframeIDs.isEmpty
            HStack(spacing: 3) {
                Text("Ease:")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                ForEach([EasingPreset.linear, .easeInOut, .easeIn, .easeOut, .hold], id: \.rawValue) { preset in
                    Button {
                        anim.mutateActiveClip(recordUndo: true) { clip in
                            clip.setEasing(ids: anim.selectedKeyframeIDs, easing: preset)
                        }
                        flashStatus("Set easing → \(preset.label)")
                    } label: {
                        Text(preset.shortLabel)
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(hasSel ? Color.white.opacity(0.11) : Color.white.opacity(0.04))
                            .foregroundStyle(hasSel ? .white : .secondary.opacity(0.5))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasSel)
                }
            }

            if hasSel {
                Button {
                    anim.mutateActiveClip(recordUndo: true) { clip in
                        clip.smoothSelectedKeyframes(ids: anim.selectedKeyframeIDs)
                    }
                    flashStatus("Smoothed \(anim.selectedKeyframeIDs.count) key(s)")
                } label: {
                    Label("Smooth", systemImage: "waveform.path")
                        .font(.system(size: 9.5, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.teal.opacity(0.22))
                        .foregroundStyle(.teal)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .help("Smooth out faulty glitch keyframe(s) between their neighbors")

                Button {
                    let ids = anim.selectedKeyframeIDs
                    anim.mutateActiveClip(recordUndo: true) { $0.deleteKeyframes(ids: ids) }
                    anim.selectedKeyframeIDs.removeAll()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.red.opacity(0.20))
                        .foregroundStyle(.red)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
                .help("Delete Selected Keyframes")
            }

            // Quick Face Viseme Stamp buttons when Head & Face is selected in Timeline mode
            if anim.selectedSubTrackID?.hasPrefix("headFace.") == true {
                Divider().frame(height: 14).overlay(Color.white.opacity(0.12))
                HStack(spacing: 3) {
                    Text("Mouth:")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach([(MouthViseme.neutral, "M"), (.ah, "Ah"), (.oh, "Oh"), (.smile, "Ee")], id: \.1) { item in
                        Button {
                            anim.sourceMode = .timeline
                            anim.mutateActiveClip(recordUndo: true) { clip in
                                clip.setDiscreteKeyframe(channelID: AnimationTrackRegistry.Ch.viseme, time: anim.playheadTime, value: item.0.rawValue)
                                let openVal: Double = (item.0 == .ah) ? 0.72 : (item.0 == .oh ? 0.45 : 0.0)
                                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.mouthOpen, time: anim.playheadTime, value: openVal)
                            }
                        } label: {
                            Text(item.1)
                                .font(.system(size: 9.5, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.18))
                                .foregroundStyle(.orange)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer()

            if !statusFlashText.isEmpty {
                Text(statusFlashText)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.teal)
                    .lineLimit(1)
            }

            // Dope Sheet / Curves View Switch
            HStack(spacing: 2) {
                Button { anim.showCurveEditor = false } label: {
                    Text("Dope Sheet")
                        .font(.system(size: 9.5, weight: !anim.showCurveEditor ? .bold : .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(!anim.showCurveEditor ? Color.cyan : Color.clear)
                        .foregroundStyle(!anim.showCurveEditor ? .black : .secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)

                Button { anim.showCurveEditor = true } label: {
                    Text("Curves")
                        .font(.system(size: 9.5, weight: anim.showCurveEditor ? .bold : .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(anim.showCurveEditor ? Color.cyan : Color.clear)
                        .foregroundStyle(anim.showCurveEditor ? .black : .secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)
            }
            .padding(2)
            .background(Color.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 5))

            // Horizontal Timeline Zoom
            HStack(spacing: 3) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                Slider(value: $pixelsPerSecond, in: 40...280)
                    .frame(width: 64)
                    .controlSize(.mini)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.18))
    }

    // MARK: - 3. Post-Record Simplification & Glitch Banner

    private func simplificationBanner(stats: SimplificationStats) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 11))
                .foregroundStyle(.teal)

            Text(
                String(
                    format: "Simplified %d frames → %d keys (%.0f%% fewer)%@",
                    stats.rawFrameCount,
                    stats.outputKeyframeCount,
                    stats.reductionPercent,
                    stats.scrubbedGlitchFrames > 0 ? " · \(stats.scrubbedGlitchFrames) glitches scrubbed" : ""
                )
            )
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)

            // Preset pills
            HStack(spacing: 3) {
                ForEach(SimplificationPreset.allCases) { preset in
                    let active = anim.simplificationOptions.preset == preset
                    Button {
                        var opts = anim.simplificationOptions
                        opts.preset = preset
                        opts.toleranceMultiplier = preset.toleranceMultiplier
                        _ = anim.reapplySimplificationToLastTake(options: opts)
                    } label: {
                        Text(preset.label)
                            .font(.system(size: 9.5, weight: active ? .bold : .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(active ? Color.teal : Color.white.opacity(0.08))
                            .foregroundStyle(active ? .black : .white.opacity(0.85))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            // Live continuous tolerance slider
            Slider(
                value: Binding(
                    get: { anim.simplificationOptions.toleranceMultiplier },
                    set: { v in
                        var opts = anim.simplificationOptions
                        opts.toleranceMultiplier = v
                        _ = anim.reapplySimplificationToLastTake(options: opts)
                    }
                ),
                in: 0.0...3.0
            )
            .frame(width: 78)
            .controlSize(.mini)
            .help("Slide left for more detail, right for fewer cleaner keyframes")

            Toggle("De-Glitch", isOn: Binding(
                get: { anim.simplificationOptions.enableGlitchFilter },
                set: { flag in
                    var opts = anim.simplificationOptions
                    opts.enableGlitchFilter = flag
                    _ = anim.reapplySimplificationToLastTake(options: opts)
                }
            ))
            .toggleStyle(.checkbox)
            .font(.system(size: 10))

            Spacer()

            Button {
                anim.showSimplificationBanner = false
            } label: {
                Text("Done")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(Color.teal.opacity(0.25))
                    .foregroundStyle(.teal)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.teal.opacity(0.11))
    }

    // MARK: - 4A. Left Collapsible Limb Tree Row

    private func treeRowView(_ row: TimelineRowItem) -> some View {
        let isExpanded = anim.expandedGroups.contains(row.group)
        let isSelectedSub = (!row.isGroupHeader && anim.selectedSubTrackID == row.subTrack?.id)
        let groupColor = Color(hexString: row.group.accentHex)

        return HStack(spacing: 5) {
            if row.isGroupHeader {
                Button {
                    if isExpanded {
                        anim.expandedGroups.remove(row.group)
                    } else {
                        anim.expandedGroups.insert(row.group)
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.plain)

                Image(systemName: row.group.icon)
                    .font(.system(size: 10))
                    .foregroundStyle(groupColor)
                    .frame(width: 14)

                Text(row.title)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)

                Spacer(minLength: 2)

                // Group Record Arm (●), Mute (M), Solo (S)
                let armed = anim.activeClip.armedGroupSet.contains(row.group)
                let muted = anim.activeClip.mutedGroupSet.contains(row.group)
                let solo = anim.activeClip.soloGroupSet.contains(row.group)

                Button {
                    toggleArmed(row.group)
                } label: {
                    Circle()
                        .fill(armed ? Color.red : Color.white.opacity(0.16))
                        .frame(width: 8, height: 8)
                        .padding(3)
                }
                .buttonStyle(.plain)
                .help("Arm \(row.title) for recording")

                Button {
                    toggleMute(row.group)
                } label: {
                    Text("M")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .frame(width: 15, height: 15)
                        .background(muted ? Color.orange : Color.white.opacity(0.06))
                        .foregroundStyle(muted ? .black : .secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
                .help("Mute \(row.title)")

                Button {
                    toggleSolo(row.group)
                } label: {
                    Text("S")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .frame(width: 15, height: 15)
                        .background(solo ? Color.yellow : Color.white.opacity(0.06))
                        .foregroundStyle(solo ? .black : .secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
                .help("Solo \(row.title)")
            } else {
                // Indented Sub-Track Row (Main IK control or individual bone fine-tune)
                Spacer().frame(width: 16)
                if row.isPrimary {
                    Image(systemName: "star.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(groupColor)
                } else {
                    Circle()
                        .fill(groupColor.opacity(0.55))
                        .frame(width: 5, height: 5)
                        .padding(.horizontal, 2)
                }

                Text(row.title)
                    .font(.system(size: 10.5, weight: row.isPrimary ? .semibold : .regular))
                    .foregroundStyle(isSelectedSub ? .cyan : .white.opacity(0.82))
                    .lineLimit(1)

                Spacer(minLength: 2)

                let hasKeyAtPlayhead = !anim.activeClip.keyframeIDs(inChannels: row.channelIDs, atTime: anim.playheadTime).isEmpty
                Button {
                    if let sub = row.subTrack {
                        anim.selectedSubTrackID = sub.id
                        if hasKeyAtPlayhead {
                            let ids = anim.activeClip.keyframeIDs(inChannels: row.channelIDs, atTime: anim.playheadTime)
                            anim.mutateActiveClip(recordUndo: true) { $0.deleteKeyframes(ids: ids) }
                        } else {
                            stampCurrentPose(forSubTrack: sub)
                        }
                    }
                } label: {
                    Image(systemName: hasKeyAtPlayhead ? "diamond.fill" : "diamond")
                        .font(.system(size: 9))
                        .foregroundStyle(hasKeyAtPlayhead ? .yellow : .secondary.opacity(0.65))
                }
                .buttonStyle(.plain)
                .help(hasKeyAtPlayhead ? "Remove keyframe at playhead" : "Insert keyframe at playhead")
            }
        }
        .padding(.horizontal, 8)
        .background(
            row.isGroupHeader
                ? Color.white.opacity(0.04)
                : (isSelectedSub ? Color.cyan.opacity(0.14) : Color.clear)
        )
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.05)).frame(height: 0.5)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if row.isGroupHeader {
                if isExpanded { anim.expandedGroups.remove(row.group) }
                else { anim.expandedGroups.insert(row.group) }
                if let primary = AnimationTrackRegistry.subTracksByGroup[row.group]?.first {
                    anim.selectedSubTrackID = primary.id
                }
            } else if let sub = row.subTrack {
                anim.selectedSubTrackID = sub.id
                if let slot = sub.associatedSlot {
                    puppet.selectedCategory = slot.category
                    puppet.selectedSlot = slot
                    puppet.showStageTransformBox = true
                }
            }
        }
    }

    // MARK: - 4B. Right High-DPI Interactive Dope Sheet Pane

    private var dopeSheetPane: some View {
        let rows = visibleRows
        let contentHeight = max(120, CGFloat(rows.count) * rowHeight)

        return GeometryReader { geo in
            let viewW = max(200, geo.size.width)
            let maxScroll = max(0, CGFloat(anim.activeClip.duration + 1.5) * pixelsPerSecond - viewW + 40)
            let timeToX: (Double) -> CGFloat = { t in
                CGFloat(t) * pixelsPerSecond - scrollOffsetX
            }
            let xToTime: (CGFloat) -> Double = { x in
                max(0.0, Double((x + scrollOffsetX) / max(10, pixelsPerSecond)))
            }

            VStack(spacing: 0) {
                // Scrubbable Time Ruler
                ZStack(alignment: .leading) {
                    Canvas { ctx, size in
                        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.black.opacity(0.38)))
                        let dur = anim.activeClip.duration
                        // Clip duration highlight
                        let endX = timeToX(dur)
                        if endX < size.width {
                            ctx.fill(
                                Path(CGRect(x: max(0, endX), y: 0, width: max(0, size.width - max(0, endX)), height: size.height)),
                                with: .color(Color.black.opacity(0.35))
                            )
                        }

                        // Major & minor ticks
                        let stepSec: Double = pixelsPerSecond >= 140 ? 0.25 : (pixelsPerSecond >= 80 ? 0.5 : 1.0)
                        let maxSec = dur + 2.0
                        var t = 0.0
                        while t <= maxSec {
                            let x = timeToX(t)
                            if x >= -20 && x <= size.width + 20 {
                                let isWhole = abs(t - t.rounded()) < 1e-4
                                var tick = Path()
                                tick.move(to: CGPoint(x: x, y: isWhole ? 6 : 14))
                                tick.addLine(to: CGPoint(x: x, y: size.height))
                                ctx.stroke(tick, with: .color(.white.opacity(isWhole ? 0.35 : 0.16)), lineWidth: 1)
                                if isWhole || stepSec <= 0.5 {
                                    let label = isWhole ? String(format: "%.0fs", t) : String(format: "%.1f", t)
                                    ctx.draw(
                                        Text(label)
                                            .font(.system(size: 9, design: .monospaced))
                                            .foregroundStyle(.white.opacity(isWhole ? 0.72 : 0.42)),
                                        at: CGPoint(x: x + 11, y: 8)
                                    )
                                }
                            }
                            t += stepSec
                        }

                        // Playhead cap
                        let phX = timeToX(anim.playheadTime)
                        var cap = Path()
                        cap.move(to: CGPoint(x: phX - 6, y: 2))
                        cap.addLine(to: CGPoint(x: phX + 6, y: 2))
                        cap.addLine(to: CGPoint(x: phX + 6, y: 12))
                        cap.addLine(to: CGPoint(x: phX, y: size.height))
                        cap.addLine(to: CGPoint(x: phX - 6, y: 12))
                        cap.closeSubpath()
                        ctx.fill(cap, with: .color(anim.isRecording ? .red : .cyan))
                    }
                    .frame(height: rulerHeight)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { val in
                                anim.isPlaying = false
                                anim.sourceMode = .timeline
                                anim.playheadTime = max(0.0, min(anim.activeClip.duration, xToTime(val.location.x)))
                            }
                    )
                }

                Divider().overlay(Color.white.opacity(0.08))

                // Dope Sheet Lanes Canvas
                ScrollView(.vertical, showsIndicators: true) {
                    ZStack(alignment: .topLeading) {
                        Canvas { ctx, size in
                            let dur = anim.activeClip.duration
                            let endX = timeToX(dur)
                            if endX < size.width {
                                ctx.fill(
                                    Path(CGRect(x: max(0, endX), y: 0, width: max(0, size.width - max(0, endX)), height: size.height)),
                                    with: .color(Color.black.opacity(0.28))
                                )
                            }

                            // Vertical second gridlines
                            let maxSec = Int(ceil(dur)) + 2
                            for s in 0...maxSec {
                                let x = timeToX(Double(s))
                                if x < 0 || x > size.width { continue }
                                var p = Path()
                                p.move(to: CGPoint(x: x, y: 0))
                                p.addLine(to: CGPoint(x: x, y: size.height))
                                ctx.stroke(p, with: .color(.white.opacity(0.05)), lineWidth: 1)
                            }

                            // Row lanes & keyframe glyphs
                            for (rowIdx, row) in rows.enumerated() {
                                let yTop = CGFloat(rowIdx) * rowHeight
                                let yMid = yTop + rowHeight * 0.5
                                let groupColor = Color(hexString: row.group.accentHex)

                                if row.isGroupHeader {
                                    ctx.fill(
                                        Path(CGRect(x: 0, y: yTop, width: size.width, height: rowHeight)),
                                        with: .color(.white.opacity(0.035))
                                    )
                                } else if anim.selectedSubTrackID == row.subTrack?.id {
                                    ctx.fill(
                                        Path(CGRect(x: 0, y: yTop, width: size.width, height: rowHeight)),
                                        with: .color(.cyan.opacity(0.08))
                                    )
                                }

                                var sep = Path()
                                sep.move(to: CGPoint(x: 0, y: yTop + rowHeight))
                                sep.addLine(to: CGPoint(x: size.width, y: yTop + rowHeight))
                                ctx.stroke(sep, with: .color(.white.opacity(0.05)), lineWidth: 0.5)

                                let summaryTimes = anim.activeClip.summaryTimestamps(forChannels: row.channelIDs)
                                for t in summaryTimes {
                                    let x = timeToX(t)
                                    if x < -14 || x > size.width + 14 { continue }
                                    let idsHere = anim.activeClip.keyframeIDs(inChannels: row.channelIDs, atTime: t)
                                    let isSel = !idsHere.isDisjoint(with: anim.selectedKeyframeIDs)

                                    if row.isGroupHeader {
                                        // Collapsed Summary Diamond
                                        drawDiamond(ctx: &ctx, center: CGPoint(x: x, y: yMid), radius: isSel ? 5.8 : 4.6, fill: isSel ? .yellow : groupColor.opacity(0.85), hollow: !isSel && anim.expandedGroups.contains(row.group))
                                    } else {
                                        let repEasing = representativeEasing(channels: row.channelIDs, atTime: t)
                                        drawKeyframeGlyph(
                                            ctx: &ctx,
                                            center: CGPoint(x: x, y: yMid),
                                            easing: repEasing,
                                            color: isSel ? .yellow : groupColor,
                                            selected: isSel
                                        )
                                        // Compact pill label for discrete viseme / palm flip keys
                                        if let badge = discreteBadgeLabel(channels: row.channelIDs, atTime: t) {
                                            ctx.draw(
                                                Text(badge)
                                                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                                                    .foregroundStyle(.white.opacity(0.85)),
                                                at: CGPoint(x: x + 15, y: yMid)
                                            )
                                        }
                                    }
                                }
                            }

                            // Selection Time-Stretch Brackets when >= 2 distinct timestamps selected
                            if let selSpan = selectedTimeSpan(), selSpan.maxT - selSpan.minT > 0.04 {
                                let xL = timeToX(selSpan.minT) - 9
                                let xR = timeToX(selSpan.maxT) + 9
                                for bx in [xL, xR] {
                                    var bp = Path()
                                    bp.move(to: CGPoint(x: bx, y: 4))
                                    bp.addLine(to: CGPoint(x: bx, y: size.height - 4))
                                    ctx.stroke(bp, with: .color(.yellow.opacity(0.55)), style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                                }
                            }

                            // Marquee Selection Box
                            if let mRect = marqueeRect {
                                ctx.fill(Path(mRect), with: .color(.cyan.opacity(0.14)))
                                ctx.stroke(Path(mRect), with: .color(.cyan.opacity(0.85)), lineWidth: 1)
                            }

                            // Playhead vertical line
                            let phX = timeToX(anim.playheadTime)
                            var ph = Path()
                            ph.move(to: CGPoint(x: phX, y: 0))
                            ph.addLine(to: CGPoint(x: phX, y: size.height))
                            ctx.stroke(ph, with: .color(anim.isRecording ? .red : .cyan), lineWidth: 1.5)
                        }
                        .frame(width: viewW, height: contentHeight)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { val in
                                    handleDopeSheetDragChanged(
                                        val: val,
                                        rows: rows,
                                        timeToX: timeToX,
                                        xToTime: xToTime
                                    )
                                }
                                .onEnded { val in
                                    handleDopeSheetDragEnded(
                                        val: val,
                                        rows: rows,
                                        timeToX: timeToX,
                                        xToTime: xToTime
                                    )
                                }
                        )
                        .contextMenu {
                            dopeSheetContextMenu
                        }

                        if !dragHudLabel.isEmpty {
                            Text(dragHudLabel)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.yellow.opacity(0.95))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .padding(6)
                                .allowsHitTesting(false)
                        }
                    }
                }

                // Bottom Horizontal Scrollbar
                if maxScroll > 2 {
                    HStack(spacing: 6) {
                        Slider(value: $scrollOffsetX, in: 0...maxScroll)
                            .controlSize(.mini)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.32))
                }
            }
        }
    }

    @ViewBuilder
    private var dopeSheetContextMenu: some View {
        let hasSel = !anim.selectedKeyframeIDs.isEmpty
        Menu("Set Easing") {
            ForEach([EasingPreset.easeInOut, .easeIn, .easeOut, .linear, .hold], id: \.rawValue) { preset in
                Button(preset.label) {
                    anim.mutateActiveClip(recordUndo: true) { $0.setEasing(ids: anim.selectedKeyframeIDs, easing: preset) }
                }
            }
        }
        .disabled(!hasSel)

        Button {
            anim.mutateActiveClip(recordUndo: true) { $0.smoothSelectedKeyframes(ids: anim.selectedKeyframeIDs) }
        } label: {
            Label("Smooth Out Glitch Key(s)", systemImage: "waveform.path")
        }
        .disabled(!hasSel)

        Button {
            let newIDs = anim.activeClip.duplicateKeyframes(ids: anim.selectedKeyframeIDs, deltaTime: 0.25)
            anim.mutateActiveClip(recordUndo: true) { clip in
                _ = clip.duplicateKeyframes(ids: anim.selectedKeyframeIDs, deltaTime: 0.25)
            }
            _ = newIDs
        } label: {
            Label("Duplicate Selected (+0.25s)", systemImage: "doc.on.doc")
        }
        .disabled(!hasSel)

        Divider()

        Button(role: .destructive) {
            let ids = anim.selectedKeyframeIDs
            anim.mutateActiveClip(recordUndo: true) { $0.deleteKeyframes(ids: ids) }
            anim.selectedKeyframeIDs.removeAll()
        } label: {
            Label("Delete Selected Keyframes", systemImage: "trash")
        }
        .disabled(!hasSel)
    }

    // MARK: - Dope Sheet Drawing & Hit-Testing Helpers

    private func drawDiamond(ctx: inout GraphicsContext, center: CGPoint, radius r: CGFloat, fill: Color, hollow: Bool) {
        var p = Path()
        p.move(to: CGPoint(x: center.x, y: center.y - r))
        p.addLine(to: CGPoint(x: center.x + r, y: center.y))
        p.addLine(to: CGPoint(x: center.x, y: center.y + r))
        p.addLine(to: CGPoint(x: center.x - r, y: center.y))
        p.closeSubpath()
        if hollow {
            ctx.fill(p, with: .color(Color(red: 0.08, green: 0.09, blue: 0.12)))
            ctx.stroke(p, with: .color(fill), lineWidth: 1.6)
        } else {
            ctx.fill(p, with: .color(fill))
            ctx.stroke(p, with: .color(.black.opacity(0.85)), lineWidth: 1.0)
        }
    }

    private func drawKeyframeGlyph(
        ctx: inout GraphicsContext,
        center: CGPoint,
        easing: EasingPreset,
        color: Color,
        selected: Bool
    ) {
        let r: CGFloat = selected ? 5.8 : 4.6
        switch easing {
        case .hold:
            let rect = CGRect(x: center.x - r * 0.85, y: center.y - r * 0.85, width: r * 1.7, height: r * 1.7)
            ctx.fill(Path(rect), with: .color(color))
            ctx.stroke(Path(rect), with: .color(.black), lineWidth: 1.0)
        case .easeInOut, .bezier:
            let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            ctx.fill(Path(ellipseIn: rect), with: .color(color))
            ctx.stroke(Path(ellipseIn: rect), with: .color(.black), lineWidth: 1.0)
        case .easeIn:
            var p = Path()
            p.move(to: CGPoint(x: center.x + r, y: center.y - r))
            p.addLine(to: CGPoint(x: center.x + r, y: center.y + r))
            p.addLine(to: CGPoint(x: center.x - r, y: center.y))
            p.closeSubpath()
            ctx.fill(p, with: .color(color))
            ctx.stroke(p, with: .color(.black), lineWidth: 1.0)
        case .easeOut:
            var p = Path()
            p.move(to: CGPoint(x: center.x - r, y: center.y - r))
            p.addLine(to: CGPoint(x: center.x - r, y: center.y + r))
            p.addLine(to: CGPoint(x: center.x + r, y: center.y))
            p.closeSubpath()
            ctx.fill(p, with: .color(color))
            ctx.stroke(p, with: .color(.black), lineWidth: 1.0)
        case .linear:
            drawDiamond(ctx: &ctx, center: center, radius: r, fill: color, hollow: false)
        }
    }

    private func representativeEasing(channels: [String], atTime t: Double) -> EasingPreset {
        let tol = anim.activeClip.frameStep * 0.48
        for ch in channels {
            if let k = anim.activeClip.scalarTracks[ch]?.first(where: { abs($0.time - t) <= tol }) {
                return k.easing
            }
        }
        for ch in channels {
            if anim.activeClip.discreteTracks[ch]?.contains(where: { abs($0.time - t) <= tol }) == true {
                return .hold
            }
        }
        return .easeInOut
    }

    private func discreteBadgeLabel(channels: [String], atTime t: Double) -> String? {
        let tol = anim.activeClip.frameStep * 0.48
        for ch in channels {
            if let k = anim.activeClip.discreteTracks[ch]?.first(where: { abs($0.time - t) <= tol }) {
                if ch == AnimationTrackRegistry.Ch.viseme {
                    if let v = MouthViseme(rawValue: k.value) {
                        switch v {
                        case .neutral: return "M"
                        case .ah: return "Ah"
                        case .oh: return "Oh"
                        case .smile: return "Ee"
                        case .wideOpen: return "AA"
                        }
                    }
                } else if ch == AnimationTrackRegistry.Ch.armLPalmFlip || ch == AnimationTrackRegistry.Ch.armRPalmFlip {
                    return k.value == "back" ? "Back" : "Palm"
                }
            }
        }
        return nil
    }

    private func selectedTimeSpan() -> (minT: Double, maxT: Double)? {
        guard anim.selectedKeyframeIDs.count >= 2 else { return nil }
        var lo = Double.infinity
        var hi = -Double.infinity
        for keys in anim.activeClip.scalarTracks.values {
            for k in keys where anim.selectedKeyframeIDs.contains(k.id) {
                lo = min(lo, k.time); hi = max(hi, k.time)
            }
        }
        for keys in anim.activeClip.discreteTracks.values {
            for k in keys where anim.selectedKeyframeIDs.contains(k.id) {
                lo = min(lo, k.time); hi = max(hi, k.time)
            }
        }
        guard lo.isFinite, hi.isFinite else { return nil }
        return (lo, hi)
    }

    private func handleDopeSheetDragChanged(
        val: DragGesture.Value,
        rows: [TimelineRowItem],
        timeToX: (Double) -> CGFloat,
        xToTime: (CGFloat) -> Double
    ) {
        let optHeld = NSEvent.modifierFlags.contains(.option)
        let shiftHeld = NSEvent.modifierFlags.contains(.shift)

        if dragMode == .none {
            // Check 1: Time-stretch brackets if >= 2 timestamps selected
            if let span = selectedTimeSpan(), span.maxT - span.minT > 0.04 {
                let xL = timeToX(span.minT) - 9
                let xR = timeToX(span.maxT) + 9
                if abs(val.startLocation.x - xL) <= 8 {
                    dragMode = .stretchKeys
                    keyDragStartSnapshot = anim.activeClip
                    keyDragIDs = anim.selectedKeyframeIDs
                    stretchAnchorTime = span.maxT
                    stretchStartSpan = span.maxT - span.minT
                    stretchIsLeftHandle = true
                    anim.pushUndoSnapshot(anim.activeClip)
                    return
                } else if abs(val.startLocation.x - xR) <= 8 {
                    dragMode = .stretchKeys
                    keyDragStartSnapshot = anim.activeClip
                    keyDragIDs = anim.selectedKeyframeIDs
                    stretchAnchorTime = span.minT
                    stretchStartSpan = span.maxT - span.minT
                    stretchIsLeftHandle = false
                    anim.pushUndoSnapshot(anim.activeClip)
                    return
                }
            }

            // Check 2: Hit a keyframe / summary diamond
            let rowIdx = Int(val.startLocation.y / rowHeight)
            if rowIdx >= 0 && rowIdx < rows.count {
                let row = rows[rowIdx]
                let summaryTimes = anim.activeClip.summaryTimestamps(forChannels: row.channelIDs)
                if let hitT = summaryTimes.first(where: { abs(timeToX($0) - val.startLocation.x) <= 9 }) {
                    let hitIDs = anim.activeClip.keyframeIDs(inChannels: row.channelIDs, atTime: hitT)
                    if shiftHeld {
                        if hitIDs.isSubset(of: anim.selectedKeyframeIDs) {
                            anim.selectedKeyframeIDs.subtract(hitIDs)
                        } else {
                            anim.selectedKeyframeIDs.formUnion(hitIDs)
                        }
                    } else if hitIDs.isDisjoint(with: anim.selectedKeyframeIDs) {
                        anim.selectedKeyframeIDs = hitIDs
                    }
                    if let sub = row.subTrack { anim.selectedSubTrackID = sub.id }
                    dragMode = .moveKeys
                    keyDragStartSnapshot = anim.activeClip
                    keyDragAnchorX = val.startLocation.x
                    keyDragIDs = anim.selectedKeyframeIDs
                    keyDragDuplicateDone = false
                    anim.pushUndoSnapshot(anim.activeClip)
                    return
                }
            }

            // Check 3: Empty space -> Marquee Box Select
            dragMode = .marquee
        }

        switch dragMode {
        case .moveKeys:
            guard let base = keyDragStartSnapshot else { return }
            let dx = val.location.x - keyDragAnchorX
            if abs(dx) < 2 { return }
            let dt = Double(dx / max(10, pixelsPerSecond))
            var next = base
            if optHeld {
                let newIDs = next.duplicateKeyframes(ids: keyDragIDs, deltaTime: dt, snapToFrame: true)
                anim.selectedKeyframeIDs = newIDs
                dragHudLabel = String(format: "Duplicate %+.2fs", dt)
            } else {
                next.moveKeyframes(ids: keyDragIDs, deltaTime: dt, snapToFrame: !optHeld)
                dragHudLabel = String(format: "Move %+.2fs", dt)
            }
            anim.activeClip = next

        case .stretchKeys:
            guard let base = keyDragStartSnapshot else { return }
            let curT = xToTime(val.location.x)
            let newSpan = stretchIsLeftHandle
                ? max(0.05, stretchAnchorTime - curT)
                : max(0.05, curT - stretchAnchorTime)
            let scale = newSpan / max(0.05, stretchStartSpan)
            var next = base
            next.stretchKeyframes(ids: keyDragIDs, anchorTime: stretchAnchorTime, scaleFactor: scale, snapToFrame: !optHeld)
            anim.activeClip = next
            dragHudLabel = String(format: "Stretch %.0f%%", scale * 100)

        case .marquee:
            let x0 = min(val.startLocation.x, val.location.x)
            let y0 = min(val.startLocation.y, val.location.y)
            let w = abs(val.location.x - val.startLocation.x)
            let h = abs(val.location.y - val.startLocation.y)
            marqueeRect = CGRect(x: x0, y: y0, width: w, height: h)

        case .scrubPlayhead, .none:
            break
        }
    }

    private func handleDopeSheetDragEnded(
        val: DragGesture.Value,
        rows: [TimelineRowItem],
        timeToX: (Double) -> CGFloat,
        xToTime: (CGFloat) -> Double
    ) {
        if dragMode == .marquee {
            if let rect = marqueeRect, rect.width > 4 || rect.height > 4 {
                let tMin = xToTime(rect.minX)
                let tMax = xToTime(rect.maxX)
                let rStart = max(0, Int(floor(rect.minY / rowHeight)))
                let rEnd = min(rows.count - 1, Int(floor(rect.maxY / rowHeight)))
                var found: Set<String> = NSEvent.modifierFlags.contains(.shift) ? anim.selectedKeyframeIDs : []
                if rStart <= rEnd {
                    for r in rStart...rEnd {
                        for ch in rows[r].channelIDs {
                            for k in anim.activeClip.scalarTracks[ch] ?? [] where k.time >= tMin && k.time <= tMax {
                                found.insert(k.id)
                            }
                            for k in anim.activeClip.discreteTracks[ch] ?? [] where k.time >= tMin && k.time <= tMax {
                                found.insert(k.id)
                            }
                        }
                    }
                }
                anim.selectedKeyframeIDs = found
            } else {
                // Pure click on empty space: clear selection & jump playhead
                anim.selectedKeyframeIDs.removeAll()
                anim.isPlaying = false
                anim.sourceMode = .timeline
                anim.playheadTime = max(0.0, min(anim.activeClip.duration, xToTime(val.location.x)))
            }
        }
        dragMode = .none
        marqueeRect = nil
        keyDragStartSnapshot = nil
        dragHudLabel = ""
    }

    // MARK: - Actions (Recording, Arm/Mute/Solo, Key Stamping)

    private func startRecordingNow(overdub: Bool) {
        if !tracker.isRunning {
            tracker.isRunning = true
        }
        anim.beginRecording(atMediaTime: CACurrentMediaTime(), overdub: overdub)
    }

    private func startCountdownRecord() {
        recordCountdownTimer?.invalidate()
        anim.recordCountdown = 3
        let isOverdub = (anim.sourceMode == .overdub)
        recordCountdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { timer in
            if anim.recordCountdown > 1 {
                anim.recordCountdown -= 1
            } else {
                timer.invalidate()
                recordCountdownTimer = nil
                anim.recordCountdown = 0
                NSSound.beep()
                startRecordingNow(overdub: isOverdub)
            }
        }
    }

    private func toggleArmed(_ group: AnimationGroupID) {
        anim.mutateActiveClip(recordUndo: false) { clip in
            var set = clip.armedGroupSet
            if set.contains(group) { set.remove(group) } else { set.insert(group) }
            clip.armedGroups = set.map(\.rawValue)
        }
    }

    private func toggleMute(_ group: AnimationGroupID) {
        anim.mutateActiveClip(recordUndo: false) { clip in
            var set = clip.mutedGroupSet
            if set.contains(group) { set.remove(group) } else { set.insert(group) }
            clip.mutedGroups = set.isEmpty ? nil : set.map(\.rawValue)
        }
    }

    private func toggleSolo(_ group: AnimationGroupID) {
        anim.mutateActiveClip(recordUndo: false) { clip in
            var set = clip.soloGroupSet
            if set.contains(group) { set.remove(group) } else { set.insert(group) }
            clip.soloGroups = set.isEmpty ? nil : set.map(\.rawValue)
        }
    }

    private func stampCurrentPoseForSelectedTrack() {
        let sub = AnimationTrackRegistry.subTracks.first(where: { $0.id == anim.selectedSubTrackID })
            ?? AnimationTrackRegistry.subTracks.first!
        stampCurrentPose(forSubTrack: sub)
    }

    private func stampCurrentPose(forSubTrack sub: AnimationSubTrack) {
        let curPose: PuppetPose = (anim.sourceMode == .live)
            ? PoseExtractor.extract(from: tracker.latestFrame, calibration: tracker.calibrationBaseline, rig: puppet).pose
            : anim.activeClip.evaluate(at: anim.playheadTime)
        let t = anim.playheadTime
        anim.mutateActiveClip(recordUndo: true) { clip in
            for chID in sub.channelIDs {
                guard let spec = AnimationTrackRegistry.channelByID[chID] else { continue }
                if spec.isDiscrete {
                    clip.setDiscreteKeyframe(channelID: chID, time: t, value: curPose.discreteValue(for: chID))
                } else {
                    clip.setScalarKeyframe(channelID: chID, time: t, value: curPose.scalarValue(for: chID))
                }
            }
        }
        flashStatus("Keyed \(sub.title) @ \(String(format: "%.2fs", t))")
    }

    private func flashStatus(_ text: String) {
        statusFlashText = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if statusFlashText == text { statusFlashText = "" }
        }
    }
}

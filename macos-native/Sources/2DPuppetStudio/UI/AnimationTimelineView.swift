import SwiftUI
import AppKit

// MARK: - Isolated 60fps Playhead Observers (Keep Dope Sheet & Toolbar at 0 Rebuilds/s During Playback!)

public struct TimelinePlayheadLineView: View {
    @ObservedObject public var clock: TimelinePlayheadClock
    public var isRecording: Bool
    public var timeStart: Double = 0.0
    public var pixelsPerSecond: CGFloat
    public var scrollOffsetX: CGFloat

    public init(
        clock: TimelinePlayheadClock,
        isRecording: Bool,
        timeStart: Double = 0.0,
        pixelsPerSecond: CGFloat,
        scrollOffsetX: CGFloat
    ) {
        self.clock = clock
        self.isRecording = isRecording
        self.timeStart = timeStart
        self.pixelsPerSecond = pixelsPerSecond
        self.scrollOffsetX = scrollOffsetX
    }

    public var body: some View {
        Canvas { ctx, size in
            let phX = CGFloat(clock.time - timeStart) * pixelsPerSecond - scrollOffsetX
            guard phX >= -4 && phX <= size.width + 4 else { return }
            var ph = Path()
            ph.move(to: CGPoint(x: phX, y: 0))
            ph.addLine(to: CGPoint(x: phX, y: size.height))
            ctx.stroke(ph, with: .color(isRecording ? .red : .cyan), lineWidth: 1.5)
        }
    }
}

private struct TimelinePlayheadCapView: View {
    @ObservedObject var clock: TimelinePlayheadClock
    var isRecording: Bool
    var pixelsPerSecond: CGFloat
    var scrollOffsetX: CGFloat

    var body: some View {
        Canvas { ctx, size in
            let phX = CGFloat(clock.time) * pixelsPerSecond - scrollOffsetX
            guard phX >= -10 && phX <= size.width + 10 else { return }
            var cap = Path()
            cap.move(to: CGPoint(x: phX - 5.5, y: 2))
            cap.addLine(to: CGPoint(x: phX + 5.5, y: 2))
            cap.addLine(to: CGPoint(x: phX + 5.5, y: 12))
            cap.addLine(to: CGPoint(x: phX, y: size.height))
            cap.addLine(to: CGPoint(x: phX - 5.5, y: 12))
            cap.closeSubpath()
            ctx.fill(cap, with: .color(isRecording ? .red : .cyan))
        }
    }
}

private struct PlayheadTimecodePillView: View {
    @ObservedObject var clock: TimelinePlayheadClock
    var fps: Double

    var body: some View {
        let frameNum = Int((clock.time * fps).rounded())
        Text(String(format: "%05.2fs · F%03d", clock.time, frameNum))
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(.cyan)
            .frame(width: 92, alignment: .center)
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)
            .background(Color.black.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }
}

private struct ModeStatusPillView: View {
    @ObservedObject var clock: TimelinePlayheadClock
    var isRecording: Bool
    var isPlaying: Bool
    var sourceMode: TimelineSourceMode

    private var tint: Color {
        if isRecording { return .red }
        switch sourceMode {
        case .live: return .green
        case .timeline: return .cyan
        case .overdub: return .orange
        }
    }

    private var label: String {
        if isRecording {
            return String(format: "REC %04.1fs", clock.time)
        }
        if isPlaying { return "PLAYING" }
        return sourceMode.badgeTitle
    }

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 6.5, height: 6.5)
            Text(label)
                .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .frame(width: 112, alignment: .center)
        .padding(.vertical, 3.5)
        .background(tint.opacity(0.14))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(tint.opacity(0.55), lineWidth: 1))
    }
}

// MARK: - Main Collapsible Animation Timeline Drawer

/// Compact single-bar Animation Timeline Drawer (shown in 2D Puppet Studio & Full Stage Preview).
/// Uses ONE unified vertical ScrollView so left limb rows and right Dope Sheet lanes stay 100% pixel-aligned.
public struct AnimationTimelineView: View {
    @ObservedObject public var puppet: PuppetController
    @ObservedObject public var anim: PuppetAnimationController
    @ObservedObject public var tracker: HolisticTracker
    public var isDedicatedTab: Bool = false
    public var onClose: (() -> Void)? = nil

    @State private var drawerHeight: CGFloat = 250
    @State private var pixelsPerSecond: CGFloat = 110
    @State private var scrollOffsetX: CGFloat = 0
    @State private var recordCountdownTimer: Timer? = nil
    @State private var showSimplifyPopover: Bool = false
    @State private var statusFlashText: String = ""
    @State private var keyMonitor: Any? = nil

    // Dope Sheet interactive drag state
    @State private var dragMode: DopeDragMode = .none
    @State private var marqueeRect: CGRect? = nil
    @State private var keyDragStartSnapshot: AnimationClip? = nil
    @State private var keyDragAnchorX: CGFloat = 0
    @State private var keyDragIDs: Set<String> = []
    @State private var keyDragDidMove: Bool = false
    @State private var stretchAnchorTime: Double = 0
    @State private var stretchStartSpan: Double = 1.0
    @State private var stretchIsLeftHandle: Bool = false
    @State private var dragHudLabel: String = ""

    private enum DopeDragMode {
        case none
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
    private let treeWidth: CGFloat = 228

    public init(
        puppet: PuppetController,
        anim: PuppetAnimationController,
        tracker: HolisticTracker,
        isDedicatedTab: Bool = false,
        onClose: (() -> Void)? = nil
    ) {
        self.puppet = puppet
        self.anim = anim
        self.tracker = tracker
        self.isDedicatedTab = isDedicatedTab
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
            // Top Resize Handle (only in drawer mode; Animation tab uses its own splitter)
            if !isDedicatedTab {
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
                            drawerHeight = max(180, min(540, drawerHeight - val.translation.height))
                        }
                )
                .onHover { inside in
                    if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
                }
            }

            // Single Compact Zero-Shift Control Bar (maximizes vertical space for tracks & curves!)
            singleCompactHeaderBar

            Divider().overlay(Color.white.opacity(0.08))

            // Main Body: Curves View OR Unified Row-Locked Tree + Dope Sheet
            if anim.showCurveEditor {
                curveEditorSplitBody
            } else {
                unifiedDopeSheetBody
            }
        }
        .frame(height: isDedicatedTab ? nil : drawerHeight)
        .frame(maxWidth: .infinity, maxHeight: isDedicatedTab ? .infinity : nil)
        .background(Color(red: 0.07, green: 0.08, blue: 0.11))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(anim.isRecording ? Color.red.opacity(0.75) : Color.indigo.opacity(0.32), lineWidth: anim.isRecording ? 1.8 : 1)
        )
        .onAppear {
            installKeyboardMonitor()
        }
        .onDisappear {
            removeKeyboardMonitor()
            recordCountdownTimer?.invalidate()
            recordCountdownTimer = nil
        }
    }

    // MARK: - Single Compact Zero-Shift Header Bar

    private var singleCompactHeaderBar: some View {
        HStack(spacing: 6) {
            // 1. Fixed-width Mode Badge (never shifts horizontally!)
            ModeStatusPillView(
                clock: anim.playheadClock,
                isRecording: anim.isRecording,
                isPlaying: anim.isPlaying,
                sourceMode: anim.sourceMode
            )

            // 2. Fixed-width Source Switcher (Live | Timeline | Overdub)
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
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(active ? sourceModeTint(m) : Color.clear)
                            .foregroundStyle(active ? .black : .secondary)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 6))

            Divider().frame(height: 15).overlay(Color.white.opacity(0.12))

            // 3. Transport Controls
            HStack(spacing: 2.5) {
                Button { anim.jumpToStart() } label: {
                    Image(systemName: "backward.end.fill").font(.system(size: 9.5))
                }
                .buttonStyle(.bordered).controlSize(.mini)
                .help("Jump to Start (⌘←)")

                Button { anim.jumpToAdjacentKeyframe(forward: false) } label: {
                    Image(systemName: "chevron.left.to.line").font(.system(size: 9.5))
                }
                .buttonStyle(.bordered).controlSize(.mini)
                .help("Previous Keyframe (⇧←)")

                Button {
                    togglePlayPause()
                } label: {
                    Image(systemName: anim.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 10))
                        .frame(width: 16)
                }
                .buttonStyle(.borderedProminent)
                .tint(anim.isPlaying ? .cyan : .teal)
                .controlSize(.mini)
                .help("Play / Pause (Space)")

                Button { anim.jumpToAdjacentKeyframe(forward: true) } label: {
                    Image(systemName: "chevron.right.to.line").font(.system(size: 9.5))
                }
                .buttonStyle(.bordered).controlSize(.mini)
                .help("Next Keyframe (⇧→)")

                Button {
                    anim.mutateActiveClip(recordUndo: false) { $0.loop.toggle() }
                } label: {
                    Image(systemName: "repeat")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(anim.activeClip.loop ? .cyan : .secondary)
                }
                .buttonStyle(.bordered).controlSize(.mini)
                .help("Loop Playback")
            }

            // 4. Fixed-width Rec / Stop + 3s Countdown (never shifts!)
            HStack(spacing: 3) {
                Button {
                    if anim.isRecording {
                        _ = anim.stopRecordingAndSimplify()
                        flashStatus("Recorded & simplified (\(anim.activeClip.totalKeyframeCount) keys)")
                    } else {
                        startRecordingNow(overdub: anim.sourceMode == .overdub)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(anim.isRecording ? Color.white : Color.red)
                            .frame(width: 6.5, height: 6.5)
                        Text(anim.isRecording ? "Stop" : "Rec")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .frame(width: 54)
                    .padding(.vertical, 3.5)
                    .background(anim.isRecording ? Color.red : Color.red.opacity(0.22))
                    .foregroundStyle(anim.isRecording ? .white : .red)
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Color.red.opacity(0.65), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Record armed limbs from camera/video")

                Button { startCountdownRecord() } label: {
                    Text(anim.recordCountdown > 0 ? "\(anim.recordCountdown)s" : "\(max(5, tracker.settings.poseCountdownSeconds))s")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .frame(minWidth: 28)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 3.5)
                        .background(anim.recordCountdown > 0 ? Color.red : Color.indigo.opacity(0.25))
                        .foregroundStyle(anim.recordCountdown > 0 ? .white : Color(red: 0.78, green: 0.72, blue: 1.0))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(anim.isRecording)
                .help("\(max(5, tracker.settings.poseCountdownSeconds))-second countdown record")
            }

            // 5. Fixed-width Timecode Readout (observes ONLY playheadClock!)
            PlayheadTimecodePillView(clock: anim.playheadClock, fps: anim.activeClip.fps)

            Divider().frame(height: 15).overlay(Color.white.opacity(0.12))

            // 6. Compact Keying, Delete, Easing & Simplify Popover (Violet/Indigo animation palette)
            Button {
                anim.autoKeyEnabled.toggle()
            } label: {
                Image(systemName: "diamond.fill")
                    .font(.system(size: 9.5))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(anim.autoKeyEnabled ? Color.indigo.opacity(0.35) : Color.white.opacity(0.06))
                    .foregroundStyle(anim.autoKeyEnabled ? Color(red: 0.80, green: 0.72, blue: 1.0) : .secondary)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Auto-Key: \(anim.autoKeyEnabled ? "ON" : "OFF")")

            Button {
                stampCurrentPoseForSelectedTrack()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "plus.diamond.fill").font(.system(size: 9))
                    Text("Key").font(.system(size: 9.5, weight: .semibold))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3.5)
                .background(Color.indigo.opacity(0.28))
                .foregroundStyle(Color(red: 0.80, green: 0.72, blue: 1.0))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Insert Keyframe at Playhead (K)")

            // Explicit Delete Selected Keyframes Button (always visible & reliable!)
            let hasSel = !anim.selectedKeyframeIDs.isEmpty
            Button {
                let count = anim.selectedKeyframeIDs.count
                anim.deleteSelectedKeyframes()
                flashStatus("Deleted \(count) key(s)")
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "trash").font(.system(size: 9))
                    if hasSel {
                        Text("\(anim.selectedKeyframeIDs.count)").font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3.5)
                .background(hasSel ? Color.red.opacity(0.25) : Color.white.opacity(0.05))
                .foregroundStyle(hasSel ? .red : .secondary.opacity(0.5))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!hasSel)
            .help("Delete Selected Keyframes (Backspace / Delete)")

            // Easing & Keyframe Actions Menu (compact dropdown, zero bar clutter!)
            Menu {
                ForEach([EasingPreset.easeInOut, .easeIn, .easeOut, .linear, .hold], id: \.rawValue) { preset in
                    Button("Easing: \(preset.label)") {
                        anim.mutateActiveClip(recordUndo: true) { $0.setEasing(ids: anim.selectedKeyframeIDs, easing: preset) }
                        flashStatus("Easing → \(preset.label)")
                    }
                    .disabled(!hasSel)
                }
                Divider()
                Button("Smooth Selected Glitch Key(s)") {
                    anim.mutateActiveClip(recordUndo: true) { $0.smoothSelectedKeyframes(ids: anim.selectedKeyframeIDs) }
                    flashStatus("Smoothed \(anim.selectedKeyframeIDs.count) key(s)")
                }
                .disabled(!hasSel)

                Button("Duplicate Selected (+0.25s)") {
                    anim.mutateActiveClip(recordUndo: true) { clip in
                        let newIDs = clip.duplicateKeyframes(ids: anim.selectedKeyframeIDs, deltaTime: 0.25)
                        anim.selectedKeyframeIDs = newIDs
                    }
                }
                .disabled(!hasSel)

                Button(role: .destructive) {
                    anim.deleteSelectedKeyframes()
                } label: {
                    Label("Delete Selected (⌫)", systemImage: "trash")
                }
                .disabled(!hasSel)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.system(size: 9.5))
                    Text(hasSel ? "Ease (\(anim.selectedKeyframeIDs.count))" : "Ease")
                        .font(.system(size: 9.5, weight: .semibold))
                    Image(systemName: "chevron.down").font(.system(size: 7.5))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3.5)
                .background(hasSel ? Color.yellow.opacity(0.20) : Color.white.opacity(0.07))
                .foregroundStyle(hasSel ? .yellow : .white.opacity(0.8))
                .clipShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            // Simplify & De-Glitch Popover (hidden under 1 clean button until clicked!)
            Button {
                showSimplifyPopover.toggle()
                if showSimplifyPopover {
                    anim.beginSimplifySession()
                } else {
                    anim.endSimplifySession()
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "sparkles").font(.system(size: 9.5))
                    Text("Simplify").font(.system(size: 9.5, weight: .semibold))
                    if anim.showSimplificationBanner {
                        Circle().fill(Color.teal).frame(width: 5, height: 5)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3.5)
                .background(showSimplifyPopover || anim.showSimplificationBanner ? Color.teal.opacity(0.22) : Color.white.opacity(0.07))
                .foregroundStyle(showSimplifyPopover || anim.showSimplificationBanner ? .teal : .white.opacity(0.8))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showSimplifyPopover, arrowEdge: .top) {
                simplifyPopoverContent
            }
            .help("Simplify keyframes & scrub tracking glitches")

            Spacer(minLength: 4)

            if !statusFlashText.isEmpty {
                Text(statusFlashText)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.teal)
                    .lineLimit(1)
            }

            // 7. Dope Sheet / Curves Toggle
            HStack(spacing: 2) {
                Button { anim.showCurveEditor = false } label: {
                    Text("Dope")
                        .font(.system(size: 9.5, weight: !anim.showCurveEditor ? .bold : .medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(!anim.showCurveEditor ? Color.cyan : Color.clear)
                        .foregroundStyle(!anim.showCurveEditor ? .black : .secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                .buttonStyle(.plain)

                Button { anim.showCurveEditor = true } label: {
                    Text("Curves")
                        .font(.system(size: 9.5, weight: anim.showCurveEditor ? .bold : .medium))
                        .padding(.horizontal, 6)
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

            // 8. Clip Selector Menu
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
                HStack(spacing: 3) {
                    Image(systemName: "film").font(.system(size: 9.5))
                    Text(anim.activeClip.name)
                        .font(.system(size: 9.5, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 7.5))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3.5)
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            // 9. Compact Options Menu (Onion Skin, Idle Motion, Auto-Blink, Face Stamp, Zoom, Duration, FPS)
            Menu {
                Toggle("Onion Skinning (Paused)", isOn: $anim.onionSkinEnabled)
                Toggle("Idle Motion on Playback", isOn: Binding(
                    get: { anim.activeClip.applyIdleMotionDuringPlayback ?? false },
                    set: { v in anim.mutateActiveClip(recordUndo: false) { $0.applyIdleMotionDuringPlayback = v } }
                ))
                Toggle("Auto-Blink on Playback", isOn: Binding(
                    get: { anim.activeClip.applyAutoBlinkDuringPlayback ?? false },
                    set: { v in anim.mutateActiveClip(recordUndo: false) { $0.applyAutoBlinkDuringPlayback = v } }
                ))
                Divider()
                Menu("Stamp Mouth Viseme @ Playhead") {
                    ForEach([(MouthViseme.neutral, "Neutral (M)"), (.ah, "Ah (Open)"), (.oh, "Oh (Round)"), (.smile, "Smile (Ee)")], id: \.1) { item in
                        Button(item.1) {
                            anim.sourceMode = .timeline
                            anim.mutateActiveClip(recordUndo: true) { clip in
                                clip.setDiscreteKeyframe(channelID: AnimationTrackRegistry.Ch.viseme, time: anim.playheadTime, value: item.0.rawValue)
                                let openVal: Double = (item.0 == .ah) ? 0.72 : (item.0 == .oh ? 0.45 : 0.0)
                                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.mouthOpen, time: anim.playheadTime, value: openVal)
                            }
                        }
                    }
                }
                Divider()
                Menu("Timeline Zoom (\(Int(pixelsPerSecond)) px/s)") {
                    Button("Zoom Out (50 px/s)") { pixelsPerSecond = 50 }
                    Button("Normal (110 px/s)") { pixelsPerSecond = 110 }
                    Button("Zoom In (190 px/s)") { pixelsPerSecond = 190 }
                    Button("Close-Up (260 px/s)") { pixelsPerSecond = 260 }
                }
                Menu("Clip Duration (\(Int(anim.activeClip.duration))s)") {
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
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(5)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Circle())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Timeline Options (Idle Motion, Auto-Blink, Onion Skin, Zoom, FPS, Duration)")

            if let onClose, !isDedicatedTab {
                Button { onClose() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .padding(5)
                        .background(Color.white.opacity(0.06))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Hide Timeline Drawer (⌘T)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.30))
    }

    // MARK: - Simplify & De-Glitch Popover

    private var simplifyPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Keyframe Simplification & De-Glitch", systemImage: "sparkles")
                    .font(.system(size: 12, weight: .bold))
                Spacer()
                Text("\(anim.activeClip.totalKeyframeCount) keys")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.teal)
            }

            if let stats = anim.lastSimplificationStats, anim.hasLastRawTake {
                Text(
                    String(
                        format: "Fresh take: %d raw frames → %d keyframes (%.0f%% reduced)%@",
                        stats.rawFrameCount,
                        stats.outputKeyframeCount,
                        stats.reductionPercent,
                        stats.scrubbedGlitchFrames > 0 ? " · \(stats.scrubbedGlitchFrames) glitches scrubbed" : ""
                    )
                )
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            } else {
                Text("Simplifies current visible keyframes in place — preserves all manual edits and deletions. Press ⌘Z to undo.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            // Preset pills (works on fresh take OR current edited timeline clip!)
            HStack(spacing: 5) {
                ForEach(SimplificationPreset.allCases) { preset in
                    let active = anim.simplificationOptions.preset == preset
                    Button {
                        var opts = anim.simplificationOptions
                        opts.preset = preset
                        opts.toleranceMultiplier = preset.toleranceMultiplier
                        anim.simplificationOptions = opts
                        _ = anim.reapplySimplificationToLastTake(options: opts)
                    } label: {
                        Text(preset == .raw && !anim.hasLastRawTake ? "Original" : preset.label)
                            .font(.system(size: 10.5, weight: active ? .bold : .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(active ? Color.teal : Color.white.opacity(0.08))
                            .foregroundStyle(active ? .black : .primary)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Simplification Tolerance")
                        .font(.system(size: 10.5, weight: .medium))
                    Spacer()
                    Text(String(format: "%.2f×", anim.simplificationOptions.toleranceMultiplier))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.cyan)
                }
                Slider(
                    value: Binding(
                        get: { anim.simplificationOptions.toleranceMultiplier },
                        set: { v in
                            var opts = anim.simplificationOptions
                            opts.toleranceMultiplier = v
                            anim.simplificationOptions = opts
                            _ = anim.reapplySimplificationToLastTake(options: opts)
                        }
                    ),
                    in: 0.0...3.0
                )
                .disabled(anim.activeClip.totalKeyframeCount == 0 && !anim.hasLastRawTake)
            }

            Toggle("Auto-Scrub Tracking Glitches on Record", isOn: Binding(
                get: { anim.simplificationOptions.enableGlitchFilter },
                set: { flag in
                    var opts = anim.simplificationOptions
                    opts.enableGlitchFilter = flag
                    anim.simplificationOptions = opts
                    if anim.hasLastRawTake {
                        _ = anim.reapplySimplificationToLastTake(options: opts)
                    }
                }
            ))
            .font(.system(size: 11))

            Divider()

            HStack {
                Button {
                    let removed = anim.deglitchActiveClip(strength: 1.0)
                    flashStatus(removed > 0 ? "Scrubbed \(removed) glitch keys" : "No spikes detected")
                } label: {
                    Label("De-Glitch Active Clip Now", systemImage: "wand.and.stars")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
                .controlSize(.small)

                Spacer()

                Button("Close") {
                    anim.showSimplificationBanner = false
                    showSimplifyPopover = false
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 340)
    }

    private func sourceModeTint(_ mode: TimelineSourceMode) -> Color {
        switch mode {
        case .live: return .green
        case .timeline: return .cyan
        case .overdub: return .orange
        }
    }

    // MARK: - Unified Row-Locked Body (ONE Single Vertical ScrollView = 100% Pixel-Exact Row Alignment!)

    private var unifiedDopeSheetBody: some View {
        let rows = visibleRows
        let totalRowsHeight = max(rowHeight * 6, CGFloat(rows.count) * rowHeight)

        return GeometryReader { geo in
            let laneW = max(200, geo.size.width - treeWidth - 1)
            let maxScroll = max(0, CGFloat(anim.activeClip.duration + 1.5) * pixelsPerSecond - laneW + 40)
            let timeToX: (Double) -> CGFloat = { t in
                CGFloat(t) * pixelsPerSecond - scrollOffsetX
            }
            let xToTime: (CGFloat) -> Double = { x in
                max(0.0, Double((x + scrollOffsetX) / max(10, pixelsPerSecond)))
            }

            VStack(spacing: 0) {
                // Fixed Top Header Row: Left "LIMBS & PARTS" + Right Time Ruler
                HStack(spacing: 0) {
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
                    .frame(width: treeWidth, height: rulerHeight)
                    .background(Color.black.opacity(0.36))

                    Rectangle()
                        .fill(Color.white.opacity(0.10))
                        .frame(width: 1, height: rulerHeight)

                    // Time Ruler (Static ticks + isolated 60fps Playhead Cap!)
                    ZStack(alignment: .leading) {
                        Canvas { ctx, size in
                            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.black.opacity(0.38)))
                            let dur = anim.activeClip.duration
                            let endX = timeToX(dur)
                            if endX < size.width {
                                ctx.fill(
                                    Path(CGRect(x: max(0, endX), y: 0, width: max(0, size.width - max(0, endX)), height: size.height)),
                                    with: .color(Color.black.opacity(0.35))
                                )
                            }
                            let stepSec: Double = pixelsPerSecond >= 140 ? 0.25 : (pixelsPerSecond >= 80 ? 0.5 : 1.0)
                            var t = 0.0
                            while t <= dur + 2.0 {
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
                        }
                        .id("\(Int(anim.activeClip.duration * 10))-\(Int(pixelsPerSecond))-\(Int(scrollOffsetX))")

                        TimelinePlayheadCapView(
                            clock: anim.playheadClock,
                            isRecording: anim.isRecording,
                            pixelsPerSecond: pixelsPerSecond,
                            scrollOffsetX: scrollOffsetX
                        )
                        .allowsHitTesting(false)
                    }
                    .frame(width: laneW, height: rulerHeight)
                    .contentShape(Rectangle())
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

                // ONE UNIFIED VERTICAL SCROLLVIEW: Left Limb Tree + Right Dope Sheet move together 1:1!
                ScrollView(.vertical, showsIndicators: true) {
                    HStack(alignment: .top, spacing: 0) {
                        // Left Pane: Collapsible Limb Tree
                        VStack(spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                                treeRowView(row, rowIndex: idx)
                                    .frame(width: treeWidth, height: rowHeight)
                            }
                        }
                        .background(Color(red: 0.08, green: 0.09, blue: 0.12))

                        Rectangle()
                            .fill(Color.white.opacity(0.10))
                            .frame(width: 1, height: totalRowsHeight)

                        // Right Pane: Pixel-Aligned Dope Sheet Lanes + Isolated 60fps Playhead Line
                        // IMPORTANT: Never attach dynamic `.id(...)` to the gesture host or SwiftUI cancels active drags!
                        ZStack(alignment: .topLeading) {
                            Canvas { ctx, size in
                                // Explicit dependency reads trigger clean Canvas redraws without tearing down view identity
                                let _ = (anim.clipRevision, anim.selectedKeyframeIDs, anim.selectedSubTrackID, pixelsPerSecond, scrollOffsetX, marqueeRect)
                                let clip = anim.activeClip
                                let dur = clip.duration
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

                                // Row backgrounds & keyframe glyphs (exact 1:1 rowHeight match!)
                                for (rowIdx, row) in rows.enumerated() {
                                    let yTop = CGFloat(rowIdx) * rowHeight
                                    let yMid = yTop + rowHeight * 0.5
                                    let groupColor = Color(hexString: row.group.accentHex)

                                    if row.isGroupHeader {
                                        ctx.fill(
                                            Path(CGRect(x: 0, y: yTop, width: size.width, height: rowHeight)),
                                            with: .color(.white.opacity(0.045))
                                        )
                                    } else if anim.selectedSubTrackID == row.subTrack?.id {
                                        ctx.fill(
                                            Path(CGRect(x: 0, y: yTop, width: size.width, height: rowHeight)),
                                            with: .color(.cyan.opacity(0.09))
                                        )
                                    } else if rowIdx % 2 == 1 {
                                        ctx.fill(
                                            Path(CGRect(x: 0, y: yTop, width: size.width, height: rowHeight)),
                                            with: .color(.white.opacity(0.015))
                                        )
                                    }

                                    var sep = Path()
                                    sep.move(to: CGPoint(x: 0, y: yTop + rowHeight))
                                    sep.addLine(to: CGPoint(x: size.width, y: yTop + rowHeight))
                                    ctx.stroke(sep, with: .color(.white.opacity(0.06)), lineWidth: 0.5)

                                    let summaryTimes = clip.summaryTimestamps(forChannels: row.channelIDs)
                                    for t in summaryTimes {
                                        let x = timeToX(t)
                                        if x < -14 || x > size.width + 14 { continue }
                                        let idsHere = clip.keyframeIDs(inChannels: row.channelIDs, atTime: t)
                                        let isSel = !idsHere.isDisjoint(with: anim.selectedKeyframeIDs)

                                        if row.isGroupHeader {
                                            drawDiamond(
                                                ctx: &ctx,
                                                center: CGPoint(x: x, y: yMid),
                                                radius: isSel ? 5.8 : 4.7,
                                                fill: isSel ? .yellow : groupColor.opacity(0.90),
                                                hollow: !isSel && anim.expandedGroups.contains(row.group)
                                            )
                                        } else {
                                            let repEasing = representativeEasing(clip: clip, channels: row.channelIDs, atTime: t)
                                            drawKeyframeGlyph(
                                                ctx: &ctx,
                                                center: CGPoint(x: x, y: yMid),
                                                easing: repEasing,
                                                color: isSel ? .yellow : groupColor,
                                                selected: isSel
                                            )
                                            if let badge = discreteBadgeLabel(clip: clip, channels: row.channelIDs, atTime: t) {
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

                                // Selection Time-Stretch Brackets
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

                                // Marquee Box Select
                                if let mRect = marqueeRect {
                                    ctx.fill(Path(mRect), with: .color(.indigo.opacity(0.18)))
                                    ctx.stroke(Path(mRect), with: .color(.indigo.opacity(0.90)), lineWidth: 1.2)
                                }
                            }
                            .frame(width: laneW, height: totalRowsHeight)
                            .allowsHitTesting(false)

                            // Stable transparent pointer/gesture layer (never recreated mid-drag!)
                            Color.clear
                                .frame(width: laneW, height: totalRowsHeight)
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { val in
                                            handleDopeSheetDragChanged(val: val, rows: rows, timeToX: timeToX, xToTime: xToTime)
                                        }
                                        .onEnded { val in
                                            handleDopeSheetDragEnded(val: val, rows: rows, timeToX: timeToX, xToTime: xToTime)
                                        }
                                )
                                .contextMenu { dopeSheetContextMenu }

                            // Isolated 60fps Playhead Vertical Needle (redraws ONLY this 1.5px line during playback!)
                            TimelinePlayheadLineView(
                                clock: anim.playheadClock,
                                isRecording: anim.isRecording,
                                pixelsPerSecond: pixelsPerSecond,
                                scrollOffsetX: scrollOffsetX
                            )
                            .frame(width: laneW, height: totalRowsHeight)
                            .allowsHitTesting(false)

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
                        .frame(width: laneW, height: totalRowsHeight)
                    }
                }

                // Horizontal Scrollbar (only when timeline exceeds viewport width)
                if maxScroll > 2 {
                    HStack(spacing: 6) {
                        Spacer().frame(width: treeWidth)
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

    // MARK: - Curves View Split Body

    private var curveEditorSplitBody: some View {
        let rows = visibleRows
        return HStack(spacing: 0) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { idx, row in
                        treeRowView(row, rowIndex: idx)
                            .frame(width: treeWidth, height: rowHeight)
                    }
                }
            }
            .frame(width: treeWidth)
            .background(Color(red: 0.08, green: 0.09, blue: 0.12))

            Rectangle().fill(Color.white.opacity(0.10)).frame(width: 1)

            AnimationCurveEditorView(
                anim: anim,
                timeStart: 0.0,
                pixelsPerSecond: pixelsPerSecond,
                scrollOffsetX: scrollOffsetX
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Left Tree Row View

    private func treeRowView(_ row: TimelineRowItem, rowIndex: Int) -> some View {
        let isExpanded = anim.expandedGroups.contains(row.group)
        let isSelectedSub = (!row.isGroupHeader && anim.selectedSubTrackID == row.subTrack?.id)
        let groupColor = Color(hexString: row.group.accentHex)

        return HStack(spacing: 5) {
            if row.isGroupHeader {
                Button {
                    if isExpanded { anim.expandedGroups.remove(row.group) }
                    else { anim.expandedGroups.insert(row.group) }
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

                let armed = anim.activeClip.armedGroupSet.contains(row.group)
                let muted = anim.activeClip.mutedGroupSet.contains(row.group)
                let solo = anim.activeClip.soloGroupSet.contains(row.group)

                Button { toggleArmed(row.group) } label: {
                    Circle()
                        .fill(armed ? Color.red : Color.white.opacity(0.16))
                        .frame(width: 7.5, height: 7.5)
                        .padding(3)
                }
                .buttonStyle(.plain)
                .help("Arm \(row.title) for recording")

                Button { toggleMute(row.group) } label: {
                    Text("M")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .frame(width: 15, height: 15)
                        .background(muted ? Color.orange : Color.white.opacity(0.06))
                        .foregroundStyle(muted ? .black : .secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
                .help("Mute \(row.title)")

                Button { toggleSolo(row.group) } label: {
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
                Spacer().frame(width: 14)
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

                Button {
                    if let sub = row.subTrack {
                        anim.selectedSubTrackID = sub.id
                        let ids = anim.activeClip.keyframeIDs(inChannels: row.channelIDs, atTime: anim.playheadTime)
                        if !ids.isEmpty {
                            anim.mutateActiveClip(recordUndo: true) { $0.deleteKeyframes(ids: ids) }
                        } else {
                            stampCurrentPose(forSubTrack: sub)
                        }
                    }
                } label: {
                    Image(systemName: "diamond")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary.opacity(0.75))
                }
                .buttonStyle(.plain)
                .help("Toggle keyframe at playhead")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: rowHeight)
        .background(
            row.isGroupHeader
                ? Color.white.opacity(0.045)
                : (isSelectedSub ? Color.cyan.opacity(0.14) : (rowIndex % 2 == 1 ? Color.white.opacity(0.015) : Color.clear))
        )
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color.white.opacity(0.06)).frame(height: 0.5)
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

    // MARK: - Context Menu & Drawing Helpers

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
            anim.mutateActiveClip(recordUndo: true) { clip in
                let newIDs = clip.duplicateKeyframes(ids: anim.selectedKeyframeIDs, deltaTime: 0.25)
                anim.selectedKeyframeIDs = newIDs
            }
        } label: {
            Label("Duplicate Selected (+0.25s)", systemImage: "doc.on.doc")
        }
        .disabled(!hasSel)

        Divider()

        Button(role: .destructive) {
            anim.deleteSelectedKeyframes()
        } label: {
            Label("Delete Selected Keyframes (⌫)", systemImage: "trash")
        }
        .disabled(!hasSel)
    }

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

    private func representativeEasing(clip: AnimationClip, channels: [String], atTime t: Double) -> EasingPreset {
        let tol = clip.frameStep * 0.48
        for ch in channels {
            if let k = clip.scalarTracks[ch]?.first(where: { abs($0.time - t) <= tol }) { return k.easing }
        }
        for ch in channels {
            if clip.discreteTracks[ch]?.contains(where: { abs($0.time - t) <= tol }) == true { return .hold }
        }
        return .easeInOut
    }

    private func discreteBadgeLabel(clip: AnimationClip, channels: [String], atTime t: Double) -> String? {
        let tol = clip.frameStep * 0.48
        for ch in channels {
            if let k = clip.discreteTracks[ch]?.first(where: { abs($0.time - t) <= tol }) {
                if ch == AnimationTrackRegistry.Ch.viseme, let v = MouthViseme(rawValue: k.value) {
                    switch v {
                    case .neutral: return "M"
                    case .ah: return "Ah"
                    case .oh: return "Oh"
                    case .smile: return "Ee"
                    case .wideOpen: return "AA"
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

    // MARK: - Dope Sheet Pointer Manipulation

    private func handleDopeSheetDragChanged(
        val: DragGesture.Value,
        rows: [TimelineRowItem],
        timeToX: (Double) -> CGFloat,
        xToTime: (CGFloat) -> Double
    ) {
        let optHeld = NSEvent.modifierFlags.contains(.option)
        let shiftHeld = NSEvent.modifierFlags.contains(.shift)

        if dragMode == .none {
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

            let rowIdx = Int(val.startLocation.y / rowHeight)
            if rowIdx >= 0 && rowIdx < rows.count {
                let row = rows[rowIdx]
                let summaryTimes = anim.activeClip.summaryTimestamps(forChannels: row.channelIDs)
                // Pick the NEAREST keyframe within an 11pt hit radius (never arbitrarily the first match!)
                let nearestHit = summaryTimes
                    .map { (time: $0, dist: abs(timeToX($0) - val.startLocation.x)) }
                    .filter { $0.dist <= 11 }
                    .min { $0.dist < $1.dist }

                if let hitT = nearestHit?.time {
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
                    keyDragDidMove = false
                    return
                }
            }
            dragMode = .marquee
        }

        switch dragMode {
        case .moveKeys:
            guard let base = keyDragStartSnapshot, !keyDragIDs.isEmpty else { return }
            let dx = val.location.x - keyDragAnchorX
            if abs(dx) < 3 { return }
            if !keyDragDidMove {
                anim.pushUndoSnapshot(base)
                keyDragDidMove = true
            }
            let dt = Double(dx / max(10, pixelsPerSecond))
            var next = base
            if optHeld {
                let newIDs = next.duplicateKeyframes(ids: keyDragIDs, deltaTime: dt, snapToFrame: true)
                anim.selectedKeyframeIDs = newIDs
                dragHudLabel = String(format: "Duplicate %+.2fs", dt)
            } else {
                next.moveKeyframes(ids: keyDragIDs, deltaTime: dt, snapToFrame: true)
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
            marqueeRect = CGRect(x: x0, y: y0, width: abs(val.location.x - val.startLocation.x), height: abs(val.location.y - val.startLocation.y))

        case .none:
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
                anim.selectedKeyframeIDs.removeAll()
                anim.isPlaying = false
                anim.sourceMode = .timeline
                anim.playheadTime = max(0.0, min(anim.activeClip.duration, xToTime(val.location.x)))
            }
        }
        dragMode = .none
        marqueeRect = nil
        keyDragStartSnapshot = nil
        keyDragDidMove = false
        dragHudLabel = ""
    }

    // MARK: - Native macOS Keyboard Shortcuts (Arrows, Shift+Arrows, Cmd+Arrows, Delete/Backspace, Space, K)

    private func installKeyboardMonitor() {
        removeKeyboardMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak anim] event in
            guard let anim, (isDedicatedTab || anim.isTimelineDrawerOpen) else { return event }
            // Never hijack keystrokes while typing inside a TextField / NSTextView or when modal sheets are open
            if NSApp.keyWindow?.firstResponder is NSTextView { return event }
            if puppet.showPSDImporter || puppet.showSheetImporter || puppet.showNewPuppetModal { return event }

            let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
            switch event.keyCode {
            case 51, 117: // Backspace / Forward Delete -> Delete selected keyframes
                if !anim.selectedKeyframeIDs.isEmpty {
                    let count = anim.selectedKeyframeIDs.count
                    anim.deleteSelectedKeyframes()
                    flashStatus("Deleted \(count) key(s)")
                    return nil
                }
            case 123: // Left Arrow
                if mods.contains(.command) {
                    anim.jumpToStart()
                } else if mods.contains(.shift) {
                    anim.jumpToAdjacentKeyframe(forward: false)
                } else {
                    anim.stepFrame(delta: -1)
                }
                return nil
            case 124: // Right Arrow
                if mods.contains(.command) {
                    anim.jumpToEnd()
                } else if mods.contains(.shift) {
                    anim.jumpToAdjacentKeyframe(forward: true)
                } else {
                    anim.stepFrame(delta: 1)
                }
                return nil
            case 49: // Space -> Play / Pause
                if mods.isEmpty {
                    togglePlayPause()
                    return nil
                }
            case 40: // K -> Insert Keyframe
                if mods.isEmpty {
                    stampCurrentPoseForSelectedTrack()
                    return nil
                }
            default:
                break
            }
            return event
        }
    }

    private func removeKeyboardMonitor() {
        if let mon = keyMonitor {
            NSEvent.removeMonitor(mon)
            keyMonitor = nil
        }
    }

    // MARK: - Actions

    private func togglePlayPause() {
        if anim.isRecording {
            _ = anim.stopRecordingAndSimplify()
        } else {
            if anim.sourceMode == .live {
                anim.sourceMode = .timeline
            }
            if anim.playheadTime >= anim.activeClip.duration - 0.02 {
                anim.playheadTime = anim.activeClip.loopIn ?? 0.0
            }
            anim.isPlaying.toggle()
        }
    }

    private func startRecordingNow(overdub: Bool) {
        if !tracker.isRunning {
            tracker.isRunning = true
        }
        anim.beginRecording(atMediaTime: CACurrentMediaTime(), overdub: overdub)
    }

    private func startCountdownRecord() {
        recordCountdownTimer?.invalidate()
        anim.recordCountdown = max(5, tracker.settings.poseCountdownSeconds)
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

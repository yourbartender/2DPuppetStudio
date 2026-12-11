import SwiftUI
import AppKit
import UniformTypeIdentifiers
import QuartzCore

// MARK: - Reusable Part Replace Menu (From Paper Puppet Sheet / From Finder)

public struct PuppetPartReplaceMenu: View {
    @ObservedObject public var puppet: PuppetController
    public let slot: PuppetPartSlot
    public var title: String = "Replace…"
    public var font: Font = .system(size: 10)

    public init(puppet: PuppetController, slot: PuppetPartSlot, title: String = "Replace…", font: Font = .system(size: 10)) {
        self.puppet = puppet
        self.slot = slot
        self.title = title
        self.font = font
    }

    private var copyableSlots: [PuppetPartSlot] {
        PuppetPartSlot.allCases.filter { $0 != slot && puppet.partImages[$0] != nil }
    }

    public var body: some View {
        Menu {
            Button {
                puppet.showSheetImporter = true
            } label: {
                Label("From Paper Puppet Sheet…", systemImage: "scissors")
            }

            Button {
                puppet.showPSDImporter = true
            } label: {
                Label("From Layered PSD…", systemImage: "photo.stack")
            }

            Button {
                openFinderImagePanel()
            } label: {
                Label("From Finder (PNG/JPG)…", systemImage: "folder")
            }

            copyFromPartSection
        } label: {
            Label(title, systemImage: "photo.badge.plus")
                .font(font)
        }
        .help("Replace graphic from sprite sheet, PSD, Finder, or copy from another part")
    }

    @ViewBuilder
    private var copyFromPartSection: some View {
        let slots = copyableSlots
        if !slots.isEmpty {
            Divider()
            Menu {
                ForEach(slots, id: \.rawValue) { srcSlot in
                    Button {
                        puppet.copyPartGraphic(from: srcSlot, to: slot)
                    } label: {
                        Label("\(srcSlot.title)  —  \(srcSlot.category.shortLabel)", systemImage: srcSlot.systemIcon)
                    }
                }
            } label: {
                Label("Copy From Another Part…", systemImage: "doc.on.doc")
            }
        }
    }

    private func openFinderImagePanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Graphic for \(slot.title)"
        panel.allowedContentTypes = [.png, .jpeg, .tiff, UTType(filenameExtension: "webp")].compactMap { $0 }
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            puppet.loadImage(from: url, for: slot)
        }
    }
}

// MARK: - Live 2D Puppet Stage View

public struct PuppetStageView: View {
    @ObservedObject public var puppet: PuppetController
    @ObservedObject public var anim: PuppetAnimationController
    @ObservedObject public var playheadClock: TimelinePlayheadClock
    public let frame: TrackedFrame
    public let onCalibrate: () -> Void
    public let isCalibrated: Bool
    public var fillsWindow: Bool = false
    public var showOverlayControls: Bool = true
    public var allowPartEditing: Bool = true
    public var onToggleFullStage: (() -> Void)? = nil
    public var calibrationBaseline: FaceCalibrationBaseline = FaceCalibrationBaseline()
    public var calibrationCountdown: Int = 0
    public var poseCountdownSeconds: Binding<Int>? = nil
    public var onCountdownCalibrate: (() -> Void)? = nil
    public var ndiSender: NDISenderService? = nil

    @State private var zoomScale: CGFloat = 1.0
    @GestureState private var livePuppetDrag: CGSize = .zero
    @State private var isPoseFrozen: Bool = false
    @State private var frozenPoseFrame: TrackedFrame? = nil
    @State private var frozenPoseTime: TimeInterval = 0
    @State private var activeTransformSession: FreeTransformDragSession? = nil
    @State private var transformDragCursorView: CGPoint = .zero
    @State private var transformDragStatusText: String = ""
    @State private var lastTimelineTick: TimeInterval = 0
    @State private var activeIKDragKind: StageIKHandleKind? = nil
    @State private var ikDragHudText: String = ""
    @State private var ikDragHudPos: CGPoint = .zero

    private enum StageIKHandleKind: String, CaseIterable, Identifiable {
        case leftHand, rightHand, leftFoot, rightFoot
        var id: String { rawValue }
        var label: String {
            switch self {
            case .leftHand: return "L Hand IK"
            case .rightHand: return "R Hand IK"
            case .leftFoot: return "L Foot IK"
            case .rightFoot: return "R Foot IK"
            }
        }
        var color: Color {
            switch self {
            case .leftHand: return Color(hexString: "#34d399")
            case .rightHand: return Color(hexString: "#a78bfa")
            case .leftFoot: return Color(hexString: "#fb923c")
            case .rightFoot: return Color(hexString: "#f472b6")
            }
        }
        var subTrackID: String {
            switch self {
            case .leftHand: return "leftArm.ik"
            case .rightHand: return "rightArm.ik"
            case .leftFoot: return "leftLeg.ik"
            case .rightFoot: return "rightLeg.ik"
            }
        }
    }

    private struct StageIKMetrics {
        let leftShoulder: CGPoint
        let rightShoulder: CGPoint
        let leftWrist: CGPoint
        let rightWrist: CGPoint
        let leftArmSpan: CGFloat
        let rightArmSpan: CGFloat
        let leftGroundedAnkle: CGPoint
        let rightGroundedAnkle: CGPoint
        let leftAnkle: CGPoint
        let rightAnkle: CGPoint
        let leftLegSpan: CGFloat
        let rightLegSpan: CGFloat
        let showLegs: Bool
    }

    private enum FreeTransformHandleKind: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, rotate, moveBodyPart
    }

    private struct FreeTransformDragSession {
        let slot: PuppetPartSlot
        let handle: FreeTransformHandleKind
        let startWidth: Double
        let startHeight: Double
        let startRotationDeg: Double
        let startOffset: CGSize
        let startViewTransform: CGAffineTransform
        let startInvViewTransform: CGAffineTransform
        let startBoxSize: CGSize
        let startPivotLocal: CGPoint
        let startPivotView: CGPoint
        let startDragView: CGPoint
        let startDragAngle: CGFloat
        let frozenFrame: TrackedFrame
        let frozenTime: TimeInterval
        let isAnimateKeyMode: Bool
    }

    private struct PlacedStagePart {
        let slot: PuppetPartSlot
        let image: NSImage?
        let localBounds: CGRect
        let localToStage: CGAffineTransform
        let boxSize: CGSize
        let boxToStage: CGAffineTransform
        let pivotInBox: CGPoint
        let drawAction: (inout GraphicsContext) -> Void
    }

    private struct StageLayoutResult {
        let parts: [PlacedStagePart]
        let stagePins: [(point: CGPoint, color: Color)]
        let trackedHandChains: [(wristStage: CGPoint, hand: TrackedHand, visualScale: CGFloat)]
        var ikMetrics: StageIKMetrics? = nil
    }

    public init(
        puppet: PuppetController,
        frame: TrackedFrame,
        isCalibrated: Bool,
        onCalibrate: @escaping () -> Void,
        fillsWindow: Bool = false,
        showOverlayControls: Bool = true,
        allowPartEditing: Bool = true,
        onToggleFullStage: (() -> Void)? = nil,
        calibrationBaseline: FaceCalibrationBaseline = FaceCalibrationBaseline(),
        calibrationCountdown: Int = 0,
        poseCountdownSeconds: Binding<Int>? = nil,
        onCountdownCalibrate: (() -> Void)? = nil,
        ndiSender: NDISenderService? = nil
    ) {
        self.puppet = puppet
        self.anim = puppet.animationController
        self.playheadClock = puppet.animationController.playheadClock
        self.frame = frame
        self.isCalibrated = isCalibrated
        self.onCalibrate = onCalibrate
        self.fillsWindow = fillsWindow
        self.showOverlayControls = showOverlayControls
        self.allowPartEditing = allowPartEditing
        self.onToggleFullStage = onToggleFullStage
        self.calibrationBaseline = calibrationBaseline
        self.calibrationCountdown = calibrationCountdown
        self.poseCountdownSeconds = poseCountdownSeconds
        self.onCountdownCalibrate = onCountdownCalibrate
        self.ndiSender = ndiSender
    }

    private var isTimelinePoseActive: Bool {
        anim.sourceMode == .timeline || anim.sourceMode == .overdub
    }

    private var isAnimateKeyingActive: Bool {
        allowPartEditing && anim.stageEditMode == .animate && isTimelinePoseActive && !anim.isRecording
    }

    public var body: some View {
        VStack(spacing: fillsWindow ? 0 : 8) {
            if showOverlayControls {
                stageToolbar
            }

            GeometryReader { geo in
                let pauseLiveTicker = puppet.showPSDImporter || puppet.showSheetImporter || puppet.showNewPuppetModal || (anim.sourceMode == .timeline && !anim.isRecording)
                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: pauseLiveTicker)) { timeline in
                    let nowRef = timeline.date.timeIntervalSinceReferenceDate
                    let resolved = activeFrameAndTime(now: nowRef)
                    let layout = computeActiveStageLayout(in: geo.size, frame: resolved.frame, time: resolved.time)

                    ZStack {
                        // Stationary Stage Background (fills window, never shifts during character drag)
                        puppet.stageBackground.color

                        // Live / Timeline Puppet Stage Canvas (rendered Back-to-Front strictly by puppet.layerStack)
                        Canvas { context, size in
                            context.concatenate(viewZoomTransform(in: size))

                            // Optional Onion Skinning (previous & next keyframes in Timeline mode — paused only so playback stays 60fps!)
                            if anim.onionSkinEnabled && isTimelinePoseActive && !anim.isRecording && !anim.isPlaying {
                                if let prevT = anim.activeClip.nearestKeyframeTime(from: playheadClock.time, forward: false) {
                                    let prevPose = anim.activeClip.evaluate(at: prevT)
                                    let prevLayout = computePoseStageLayout(in: size, pose: prevPose, time: prevT)
                                    context.drawLayer { layerCtx in
                                        layerCtx.opacity = 0.22
                                        for part in prevLayout.parts {
                                            part.drawAction(&layerCtx)
                                        }
                                    }
                                }
                                if let nextT = anim.activeClip.nearestKeyframeTime(from: playheadClock.time, forward: true) {
                                    let nextPose = anim.activeClip.evaluate(at: nextT)
                                    let nextLayout = computePoseStageLayout(in: size, pose: nextPose, time: nextT)
                                    context.drawLayer { layerCtx in
                                        layerCtx.opacity = 0.18
                                        for part in nextLayout.parts {
                                            part.drawAction(&layerCtx)
                                        }
                                    }
                                }
                            }

                            for part in layout.parts {
                                part.drawAction(&context)
                            }
                            if allowPartEditing && puppet.showPinsOnStage {
                                for pinItem in layout.stagePins {
                                    drawStagePin(context: &context, at: pinItem.point, color: pinItem.color)
                                }
                                drawTrackedHandSkeletons(context: &context, chains: layout.trackedHandChains)
                            }
                        }
                        .onChange(of: timeline.date) {
                            if anim.isRecording {
                                handleRecordingSampleTick(nowMediaTime: CACurrentMediaTime())
                            }
                            submitNDIFrameIfNeeded(frame: resolved.frame, time: resolved.time)
                        }
                        .onChange(of: playheadClock.time) {
                            if anim.sourceMode == .timeline {
                                submitNDIFrameIfNeeded(frame: resolved.frame, time: playheadClock.time)
                            }
                        }

                        // Background Pan & Tap-to-Select Hit Layer (sits below Free Transform & IK handles)
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 3, coordinateSpace: .named("stageSpace"))
                                    .updating($livePuppetDrag) { value, state, _ in
                                        state = value.translation
                                    }
                                    .onEnded { value in
                                        let dx = value.translation.width / zoomScale
                                        let dy = value.translation.height / zoomScale
                                        if abs(dx) > 0.5 || abs(dy) > 0.5 {
                                            puppet.recordUndoSnapshot()
                                            puppet.stagePuppetOffset.width += dx
                                            puppet.stagePuppetOffset.height += dy
                                            puppet.saveCurrentPresetState()
                                        }
                                    }
                            )
                            .onTapGesture(count: 2) {
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                                    zoomScale = 1.0
                                    if puppet.stagePuppetOffset != .zero {
                                        puppet.recordUndoSnapshot()
                                        puppet.stagePuppetOffset = .zero
                                        puppet.saveCurrentPresetState()
                                    }
                                }
                            }
                            .simultaneousGesture(
                                SpatialTapGesture(coordinateSpace: .named("stageSpace"))
                                    .onEnded { value in
                                        if allowPartEditing {
                                            selectBodyPart(at: value.location, in: geo.size, layout: layout)
                                        }
                                    }
                            )

                        // Interactive Photoshop-Style On-Stage Free Transform Box & Handles
                        if allowPartEditing,
                           puppet.showStageTransformBox,
                           !anim.isRecording,
                           let activePart = layout.parts.first(where: { $0.slot == puppet.selectedSlot }) {
                            freeTransformOverlay(for: activePart, in: geo.size, layout: layout, resolved: resolved)
                        }

                        // Interactive Main-Limb IK Target Handles in Animate Mode (L/R Hand IK + L/R Foot IK)
                        if isAnimateKeyingActive, let ik = layout.ikMetrics {
                            stageIKHandlesOverlay(metrics: ik, in: geo.size)
                        }

                        // Unmistakable Corner Mode Indicator (hidden only in Clean Feed)
                        if showOverlayControls {
                            stageCornerModeBadge
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .padding(10)
                                .allowsHitTesting(false)
                        }
                    }
                    .coordinateSpace(name: "stageSpace")
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: fillsWindow ? 0 : 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: fillsWindow ? 0 : 12, style: .continuous)
                    .stroke(
                        anim.isRecording
                            ? Color.red.opacity(0.92)
                            : (isAnimateKeyingActive ? Color.cyan.opacity(0.45) : Color.white.opacity(fillsWindow ? 0 : 0.1)),
                        lineWidth: anim.isRecording ? 2.5 : (isAnimateKeyingActive ? 1.5 : 1)
                    )
            )
            .frame(minHeight: fillsWindow ? nil : 420, idealHeight: fillsWindow ? nil : 540, maxHeight: fillsWindow ? .infinity : 820)
        }
        .frame(maxWidth: .infinity, maxHeight: fillsWindow ? .infinity : nil)
    }

    private func handleRecordingSampleTick(nowMediaTime now: Double) {
        guard anim.isRecording else { return }
        let extracted = PoseExtractor.extract(
            from: frame,
            calibration: calibrationBaseline,
            rig: puppet
        )
        anim.appendRecordedSample(
            mediaTime: now,
            pose: extracted.pose,
            trackedFace: extracted.trackedFace,
            trackedLeftArm: extracted.trackedLeftArm,
            trackedRightArm: extracted.trackedRightArm,
            trackedLegs: extracted.trackedLegs
        )
    }

    private func submitNDIFrameIfNeeded(frame activeFrame: TrackedFrame, time: TimeInterval) {
        guard let sender = ndiSender, sender.isEnabled else { return }
        let ndiSize = CGSize(width: CGFloat(sender.outputWidth), height: CGFloat(sender.outputHeight))
        let ndiLayout = computeActiveStageLayout(in: ndiSize, frame: activeFrame, time: time)
        let zoomXf = viewZoomTransform(in: ndiSize)
        sender.submitSwiftUIFrame {
            ZStack {
                switch sender.backgroundMode {
                case .transparentAlpha:
                    Color.clear
                case .matchStage:
                    puppet.stageBackground.color
                case .chromaGreen:
                    PuppetStageBackground.chromaGreen.color
                case .solidWhite:
                    Color.white
                }
                Canvas { ndiCtx, _ in
                    ndiCtx.concatenate(zoomXf)
                    for part in ndiLayout.parts {
                        part.drawAction(&ndiCtx)
                    }
                }
            }
        }
    }

    private var stageCornerModeBadge: some View {
        let curT = playheadClock.time
        let (title, color): (String, Color) = {
            if anim.isRecording {
                return (String(format: "REC  %05.2fs", curT), .red)
            }
            if anim.recordCountdown > 0 {
                return ("REC IN \(anim.recordCountdown)…", .orange)
            }
            switch anim.sourceMode {
            case .live:
                return ("LIVE TRACKING", .green)
            case .timeline:
                let tag = anim.isPlaying ? "PLAYING" : (anim.stageEditMode == .animate ? "ANIMATE" : "TIMELINE")
                return (String(format: "%@ · %05.2fs", tag, curT), .cyan)
            case .overdub:
                return (String(format: "OVERDUB · %05.2fs", curT), .orange)
            }
        }()

        return HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .frame(width: 146, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .background(Color.black.opacity(0.68))
        .clipShape(Capsule())
        .overlay(Capsule().stroke(color.opacity(0.65), lineWidth: 1))
    }

    @ViewBuilder
    private func stageIKHandlesOverlay(metrics: StageIKMetrics, in size: CGSize) -> some View {
        let zoomXf = viewZoomTransform(in: size)
        let items: [(kind: StageIKHandleKind, stagePt: CGPoint)] = {
            var arr: [(StageIKHandleKind, CGPoint)] = [
                (.leftHand, metrics.leftWrist),
                (.rightHand, metrics.rightWrist)
            ]
            if metrics.showLegs {
                arr.append((.leftFoot, metrics.leftAnkle))
                arr.append((.rightFoot, metrics.rightAnkle))
            }
            return arr
        }()

        ZStack {
            ForEach(items, id: \.kind.id) { item in
                let viewPt = item.stagePt.applying(zoomXf)
                let isDragging = (activeIKDragKind == item.kind)
                let isSelected = (anim.selectedSubTrackID == item.kind.subTrackID)
                ZStack {
                    Color.clear
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                    Circle()
                        .fill(item.kind.color.opacity(isDragging ? 0.95 : (isSelected ? 0.42 : 0.22)))
                        .frame(width: isDragging ? 18 : 15, height: isDragging ? 18 : 15)
                        .overlay(
                            Circle().stroke(isDragging ? Color.yellow : item.kind.color, lineWidth: isDragging ? 2.2 : 1.7)
                        )
                    Circle()
                        .fill(Color.white)
                        .frame(width: 4, height: 4)
                }
                .position(viewPt)
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .named("stageSpace"))
                        .onChanged { val in
                            handleIKHandleDragChanged(kind: item.kind, metrics: metrics, viewLocation: val.location, in: size)
                        }
                        .onEnded { _ in
                            activeIKDragKind = nil
                            ikDragHudText = ""
                        }
                )
                .help("Drag \(item.kind.label) to pose whole limb via 2-bone IK & Auto-Key at playhead")
            }

            if !ikDragHudText.isEmpty && activeIKDragKind != nil {
                Text(ikDragHudText)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.cyan.opacity(0.95))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .position(
                        x: min(size.width - 70, max(70, ikDragHudPos.x + 30)),
                        y: min(size.height - 20, max(20, ikDragHudPos.y - 24))
                    )
                    .allowsHitTesting(false)
            }
        }
    }

    private func handleIKHandleDragChanged(
        kind: StageIKHandleKind,
        metrics: StageIKMetrics,
        viewLocation: CGPoint,
        in size: CGSize
    ) {
        if activeIKDragKind != kind {
            activeIKDragKind = kind
            anim.selectedSubTrackID = kind.subTrackID
            anim.pushUndoSnapshot(anim.activeClip)
        }
        let invZoom = viewZoomTransform(in: size).inverted()
        let stagePt = viewLocation.applying(invZoom)
        let t = anim.playheadTime
        ikDragHudPos = viewLocation

        func solveForearmWristAngle(nx: Double, ny: Double, isLeft: Bool) -> Double {
            let elbow = solveTwoBoneIKElbow(
                shoulder: .zero,
                targetWrist: CGPoint(x: nx, y: ny),
                len1: 0.51,
                len2: 0.49,
                isLeftArm: isLeft,
                poseShoulder: nil,
                poseElbow: nil,
                elbowPoleBias: 1.0
            )
            return atan2(ny - Double(elbow.y), nx - Double(elbow.x)) + .pi * 0.5
        }

        switch kind {
        case .leftHand:
            let span = max(20.0, metrics.leftArmSpan)
            let nx = Double((stagePt.x - metrics.leftShoulder.x) / span)
            let ny = Double((stagePt.y - metrics.leftShoulder.y) / span)
            let wristRot = solveForearmWristAngle(nx: nx, ny: ny, isLeft: true)
            anim.mutateActiveClip(recordUndo: false) { clip in
                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.armLIkX, time: t, value: nx)
                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.armLIkY, time: t, value: ny)
                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.armLWristRot, time: t, value: wristRot)
            }
            ikDragHudText = String(format: "L Hand IK (%.2f, %.2f)", nx, ny)

        case .rightHand:
            let span = max(20.0, metrics.rightArmSpan)
            let nx = Double((stagePt.x - metrics.rightShoulder.x) / span)
            let ny = Double((stagePt.y - metrics.rightShoulder.y) / span)
            let wristRot = solveForearmWristAngle(nx: nx, ny: ny, isLeft: false)
            anim.mutateActiveClip(recordUndo: false) { clip in
                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.armRIkX, time: t, value: nx)
                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.armRIkY, time: t, value: ny)
                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.armRWristRot, time: t, value: wristRot)
            }
            ikDragHudText = String(format: "R Hand IK (%.2f, %.2f)", nx, ny)

        case .leftFoot:
            let span = max(20.0, metrics.leftLegSpan)
            let nx = Double((stagePt.x - metrics.leftGroundedAnkle.x) / span)
            let ny = Double(min(0.05, (stagePt.y - metrics.leftGroundedAnkle.y) / span))
            let footTilt = max(-0.35, min(0.35, nx * 0.25))
            anim.mutateActiveClip(recordUndo: false) { clip in
                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.legLIkX, time: t, value: nx)
                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.legLIkY, time: t, value: ny)
                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.legLFootTilt, time: t, value: footTilt)
            }
            ikDragHudText = String(format: "L Foot IK (%.2f, %.2f)", nx, ny)

        case .rightFoot:
            let span = max(20.0, metrics.rightLegSpan)
            let nx = Double((stagePt.x - metrics.rightGroundedAnkle.x) / span)
            let ny = Double(min(0.05, (stagePt.y - metrics.rightGroundedAnkle.y) / span))
            let footTilt = max(-0.35, min(0.35, nx * 0.25))
            anim.mutateActiveClip(recordUndo: false) { clip in
                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.legRIkX, time: t, value: nx)
                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.legRIkY, time: t, value: ny)
                clip.setScalarKeyframe(channelID: AnimationTrackRegistry.Ch.legRFootTilt, time: t, value: footTilt)
            }
            ikDragHudText = String(format: "R Foot IK (%.2f, %.2f)", nx, ny)
        }
    }

    private func activeFrameAndTime(now: TimeInterval) -> (frame: TrackedFrame, time: TimeInterval) {
        if let session = activeTransformSession {
            return (session.frozenFrame, session.frozenTime)
        }
        if isPoseFrozen, let ff = frozenPoseFrame {
            return (ff, frozenPoseTime)
        }
        return (frame, now)
    }

    private func viewZoomTransform(in size: CGSize) -> CGAffineTransform {
        guard zoomScale != 1.0 else { return .identity }
        var xf = CGAffineTransform.identity
        xf = xf.translatedBy(x: size.width * 0.5, y: size.height * 0.5)
        xf = xf.scaledBy(x: zoomScale, y: zoomScale)
        xf = xf.translatedBy(x: -size.width * 0.5, y: -size.height * 0.5)
        return xf
    }

    private func partOffsetUnit(in size: CGSize, scaleDelta: CGFloat) -> CGFloat {
        max(40.0, size.height * CGFloat(puppet.characterScale) * scaleDelta)
    }

    private func handleLocalPoint(_ handle: FreeTransformHandleKind, boxSize: CGSize) -> CGPoint {
        let w = boxSize.width
        let h = boxSize.height
        switch handle {
        case .topLeft: return CGPoint(x: 0, y: 0)
        case .top: return CGPoint(x: w * 0.5, y: 0)
        case .topRight: return CGPoint(x: w, y: 0)
        case .right: return CGPoint(x: w, y: h * 0.5)
        case .bottomRight: return CGPoint(x: w, y: h)
        case .bottom: return CGPoint(x: w * 0.5, y: h)
        case .bottomLeft: return CGPoint(x: 0, y: h)
        case .left: return CGPoint(x: 0, y: h * 0.5)
        case .rotate: return CGPoint(x: w * 0.5, y: -26)
        case .moveBodyPart: return CGPoint(x: w * 0.5, y: h * 0.5)
        }
    }

    @ViewBuilder
    private func freeTransformOverlay(
        for part: PlacedStagePart,
        in size: CGSize,
        layout: StageLayoutResult,
        resolved: (frame: TrackedFrame, time: TimeInterval)
    ) -> some View {
        let zoomXf = viewZoomTransform(in: size)
        let boxToView = part.boxToStage.concatenating(zoomXf)
        let w = part.boxSize.width
        let h = part.boxSize.height

        let tl = CGPoint(x: 0, y: 0).applying(boxToView)
        let tm = CGPoint(x: w * 0.5, y: 0).applying(boxToView)
        let tr = CGPoint(x: w, y: 0).applying(boxToView)
        let rm = CGPoint(x: w, y: h * 0.5).applying(boxToView)
        let br = CGPoint(x: w, y: h).applying(boxToView)
        let bm = CGPoint(x: w * 0.5, y: h).applying(boxToView)
        let bl = CGPoint(x: 0, y: h).applying(boxToView)
        let lm = CGPoint(x: 0, y: h * 0.5).applying(boxToView)
        let pivotView = part.pivotInBox.applying(boxToView)

        // Screen-space upward normal from Top midpoint for the Rotate stem & lollipop
        let edgeDx = tr.x - tl.x
        let edgeDy = tr.y - tl.y
        let edgeLen = max(1.0, hypot(edgeDx, edgeDy))
        // Screen normal perpendicular to Top edge (points toward -Y of box)
        let centerView = CGPoint(x: w * 0.5, y: h * 0.5).applying(boxToView)
        let candA = CGPoint(x: edgeDy / edgeLen, y: -edgeDx / edgeLen)
        let candB = CGPoint(x: -edgeDy / edgeLen, y: edgeDx / edgeLen)
        let dotA = candA.x * (tm.x - centerView.x) + candA.y * (tm.y - centerView.y)
        let upDir = (dotA >= 0) ? candA : candB
        let rotHandleView = CGPoint(x: tm.x + upDir.x * 26.0, y: tm.y + upDir.y * 26.0)

        let boxQuadPath = Path { p in
            p.move(to: tl)
            p.addLine(to: tr)
            p.addLine(to: br)
            p.addLine(to: bl)
            p.closeSubpath()
        }

        let stemPath = Path { p in
            p.move(to: tm)
            p.addLine(to: rotHandleView)
        }

        let resizeHandles: [(kind: FreeTransformHandleKind, pos: CGPoint)] = [
            (.topLeft, tl), (.top, tm), (.topRight, tr),
            (.right, rm), (.bottomRight, br), (.bottom, bm),
            (.bottomLeft, bl), (.left, lm)
        ]

        ZStack {
            // Interior move/select surface + Photoshop Context Menu
            boxQuadPath
                .fill(Color.cyan.opacity(0.025))
                .contentShape(boxQuadPath)
                .gesture(
                    DragGesture(minimumDistance: 3, coordinateSpace: .named("stageSpace"))
                        .onChanged { value in
                            handleTransformDragChanged(
                                handle: .moveBodyPart,
                                part: part,
                                boxToView: boxToView,
                                pivotView: pivotView,
                                in: size,
                                resolved: resolved,
                                value: value
                            )
                        }
                        .onEnded { _ in
                            endTransformDragSession()
                        }
                )
                .simultaneousGesture(
                    SpatialTapGesture(coordinateSpace: .named("stageSpace"))
                        .onEnded { tap in
                            selectBodyPart(at: tap.location, in: size, layout: layout)
                        }
                )
                .contextMenu {
                    transformContextMenu(for: part.slot)
                }

            // Crisp Transform Frame & Rotation Stem
            boxQuadPath
                .stroke(Color.cyan.opacity(0.95), style: StrokeStyle(lineWidth: 1.5))
                .allowsHitTesting(false)

            stemPath
                .stroke(Color.cyan.opacity(0.9), lineWidth: 1.5)
                .allowsHitTesting(false)

            // Pivot Crosshair Marker (joint center)
            ZStack {
                Circle()
                    .stroke(Color.black.opacity(0.75), lineWidth: 2.5)
                    .frame(width: 11, height: 11)
                Circle()
                    .stroke(Color.yellow, lineWidth: 1.4)
                    .frame(width: 11, height: 11)
                Path { p in
                    p.move(to: CGPoint(x: 1, y: 7))
                    p.addLine(to: CGPoint(x: 13, y: 7))
                    p.move(to: CGPoint(x: 7, y: 1))
                    p.addLine(to: CGPoint(x: 7, y: 13))
                }
                .stroke(Color.yellow, lineWidth: 1.2)
                .frame(width: 14, height: 14)
            }
            .position(pivotView)
            .allowsHitTesting(false)

            // Small Selected Part Chip anchored neatly at bottom-left of box (never blocking body)
            HStack(spacing: 4) {
                Text(part.slot.title)
                    .font(.system(size: 9.5, weight: .bold))
                if let idx = puppet.layerStack.firstIndex(of: part.slot) {
                    Text("#\(idx + 1)")
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.cyan)
                }
            }
            .foregroundStyle(Color.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.78))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.cyan.opacity(0.7), lineWidth: 1))
            .position(x: min(size.width - 55, max(55, (bl.x + br.x) * 0.5)), y: min(size.height - 14, max(30, max(bl.y, br.y) + 14)))
            .allowsHitTesting(false)

            // 8 Interactive Corner/Edge Scale Handles
            ForEach(resizeHandles, id: \.kind) { item in
                let isDraggingThis = (activeTransformSession?.handle == item.kind)
                ZStack {
                    Color.clear
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(isDraggingThis ? Color.yellow : Color.white)
                        .frame(width: 8, height: 8)
                        .overlay(
                            RoundedRectangle(cornerRadius: 1.5)
                                .stroke(Color.black.opacity(0.85), lineWidth: 1.2)
                        )
                }
                .position(item.pos)
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .named("stageSpace"))
                        .onChanged { value in
                            handleTransformDragChanged(
                                handle: item.kind,
                                part: part,
                                boxToView: boxToView,
                                pivotView: pivotView,
                                in: size,
                                resolved: resolved,
                                value: value
                            )
                        }
                        .onEnded { _ in
                            endTransformDragSession()
                        }
                )
            }

            // Interactive Rotation Lollipop Handle (continuous smooth rotation around pivot)
            let isRotating = (activeTransformSession?.handle == .rotate)
            ZStack {
                Color.clear
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
                Circle()
                    .fill(isRotating ? Color.yellow : Color.cyan)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().stroke(Color.black.opacity(0.85), lineWidth: 1.3))
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 7, weight: .black))
                    .foregroundStyle(.black)
            }
            .position(rotHandleView)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("stageSpace"))
                    .onChanged { value in
                        handleTransformDragChanged(
                            handle: .rotate,
                            part: part,
                            boxToView: boxToView,
                            pivotView: pivotView,
                            in: size,
                            resolved: resolved,
                            value: value
                        )
                    }
                    .onEnded { _ in
                        endTransformDragSession()
                    }
            )
            .help("Drag smoothly to rotate around pivot (Hold Shift to snap 15°)")

            // Subtle live HUD readout only while actively dragging a handle
            if !transformDragStatusText.isEmpty && activeTransformSession != nil {
                Text(transformDragStatusText)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.yellow.opacity(0.95))
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .shadow(color: .black.opacity(0.4), radius: 4)
                    .position(
                        x: min(size.width - 60, max(60, transformDragCursorView.x + 28)),
                        y: min(size.height - 20, max(20, transformDragCursorView.y - 24))
                    )
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func transformContextMenu(for slot: PuppetPartSlot) -> some View {
        Button {
            puppet.moveLayerForward(slot)
        } label: {
            Label("Bring Forward", systemImage: "arrow.up")
        }
        .disabled(!puppet.canMoveLayerForward(slot))

        Button {
            puppet.moveLayerBackward(slot)
        } label: {
            Label("Send Backward", systemImage: "arrow.down")
        }
        .disabled(!puppet.canMoveLayerBackward(slot))

        Button {
            puppet.moveLayerToFront(slot)
        } label: {
            Label("Bring to Front", systemImage: "square.3.layers.3d.top.filled")
        }
        .disabled(!puppet.canMoveLayerForward(slot))

        Button {
            puppet.moveLayerToBack(slot)
        } label: {
            Label("Send to Back", systemImage: "square.3.layers.3d.bottom.filled")
        }
        .disabled(!puppet.canMoveLayerBackward(slot))

        Divider()

        Button {
            puppet.togglePartFlipH(slot)
        } label: {
            Label(puppet.isPartFlippedH(slot) ? "Unflip Horizontal" : "Flip Horizontal", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
        }

        Button {
            puppet.togglePartFlipV(slot)
        } label: {
            Label(puppet.isPartFlippedV(slot) ? "Unflip Vertical" : "Flip Vertical", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down")
        }

        Divider()

        Button {
            puppet.recordUndoSnapshot()
            puppet.followChildrenOnMove.toggle()
        } label: {
            Label("Children Follow Move", systemImage: puppet.followChildrenOnMove ? "checkmark" : "link")
        }

        Button {
            puppet.recordUndoSnapshot()
            puppet.followChildrenOnRotate.toggle()
        } label: {
            Label("Children Follow Rotate", systemImage: puppet.followChildrenOnRotate ? "checkmark" : "arrow.triangle.2.circlepath")
        }

        Divider()

        Button {
            puppet.resetPartTransform(for: slot)
        } label: {
            Label("Reset Part Transform", systemImage: "arrow.counterclockwise")
        }

        Button {
            puppet.showStageTransformBox = false
        } label: {
            Label("Hide Selection Box", systemImage: "xmark")
        }
    }

    private func handleTransformDragChanged(
        handle: FreeTransformHandleKind,
        part: PlacedStagePart,
        boxToView: CGAffineTransform,
        pivotView: CGPoint,
        in size: CGSize,
        resolved: (frame: TrackedFrame, time: TimeInterval),
        value: DragGesture.Value
    ) {
        let animateKeyMode = isAnimateKeyingActive && (handle == .moveBodyPart || handle == .rotate)

        if activeTransformSession == nil || activeTransformSession?.startDragView != value.startLocation {
            let startRot: Double
            let startOff: CGSize
            if animateKeyMode {
                anim.pushUndoSnapshot(anim.activeClip)
                let curPose = anim.activeClip.evaluate(at: anim.playheadTime)
                let ov = curPose.override(for: part.slot)
                startRot = (part.slot == .tail) ? (curPose.tailSway * 180.0 / .pi) : ov.rotationDeg
                startOff = CGSize(width: ov.offsetX, height: ov.offsetY)
            } else {
                puppet.recordUndoSnapshot()
                startRot = puppet.partRotationDegrees(for: part.slot)
                startOff = puppet.partOffset(for: part.slot)
            }
            let startAng = atan2(value.startLocation.y - pivotView.y, value.startLocation.x - pivotView.x)
            activeTransformSession = FreeTransformDragSession(
                slot: part.slot,
                handle: handle,
                startWidth: Double(puppet.partWidth(for: part.slot)),
                startHeight: Double(puppet.partHeight(for: part.slot)),
                startRotationDeg: startRot,
                startOffset: startOff,
                startViewTransform: boxToView,
                startInvViewTransform: boxToView.inverted(),
                startBoxSize: part.boxSize,
                startPivotLocal: part.pivotInBox,
                startPivotView: pivotView,
                startDragView: value.startLocation,
                startDragAngle: startAng,
                frozenFrame: resolved.frame,
                frozenTime: resolved.time,
                isAnimateKeyMode: animateKeyMode
            )
        }

        guard let session = activeTransformSession else { return }
        transformDragCursorView = value.location
        let shiftHeld = NSEvent.modifierFlags.contains(.shift)

        switch session.handle {
        case .moveBodyPart:
            let dvX: CGFloat = value.location.x - session.startDragView.x
            let dvY: CGFloat = value.location.y - session.startDragView.y
            let dsX: CGFloat = dvX / max(0.25, zoomScale)
            let dsY: CGFloat = dvY / max(0.25, zoomScale)
            let scaleDelta = max(0.60, min(1.55, 1.0 + (CGFloat(session.frozenFrame.faceMetrics.headScale) - 1.0) * CGFloat(puppet.headScaleAmount)))
            let unit = partOffsetUnit(in: size, scaleDelta: scaleDelta)
            let nx: CGFloat = session.startOffset.width + dsX / unit
            let ny: CGFloat = session.startOffset.height + dsY / unit
            if session.isAnimateKeyMode, let fk = AnimationTrackRegistry.fkChannels(for: session.slot) {
                let t = anim.playheadTime
                anim.mutateActiveClip(recordUndo: false) { clip in
                    clip.setScalarKeyframe(channelID: fk.offX, time: t, value: Double(nx))
                    clip.setScalarKeyframe(channelID: fk.offY, time: t, value: Double(ny))
                }
                transformDragStatusText = String(format: "KEY Δ %.0f, %.0f px", dsX, dsY)
            } else {
                puppet.setPartOffset(CGSize(width: nx, height: ny), for: session.slot)
                transformDragStatusText = String(format: "Δ %.0f, %.0f px", dsX, dsY)
            }

        case .rotate:
            let curAngle = atan2(value.location.y - session.startPivotView.y, value.location.x - session.startPivotView.x)
            let diff = curAngle - session.startDragAngle
            let deltaRad = atan2(sin(diff), cos(diff))
            var newDeg = session.startRotationDeg + Double(deltaRad) * 180.0 / .pi
            while newDeg > 180.0 { newDeg -= 360.0 }
            while newDeg < -180.0 { newDeg += 360.0 }
            if shiftHeld {
                newDeg = (newDeg / 15.0).rounded() * 15.0
            }
            if session.isAnimateKeyMode, let fk = AnimationTrackRegistry.fkChannels(for: session.slot) {
                let t = anim.playheadTime
                let val = (session.slot == .tail) ? (newDeg * .pi / 180.0) : newDeg
                anim.mutateActiveClip(recordUndo: false) { clip in
                    clip.setScalarKeyframe(channelID: fk.rot, time: t, value: val)
                }
                transformDragStatusText = String(format: "KEY %+.1f°", newDeg)
            } else {
                puppet.setPartRotationDegrees(newDeg, for: session.slot)
                transformDragStatusText = String(format: "%+.1f°", newDeg)
            }

        case .left, .right, .top, .bottom, .topLeft, .topRight, .bottomRight, .bottomLeft:
            let localPt = value.location.applying(session.startInvViewTransform)
            let startLocal = handleLocalPoint(session.handle, boxSize: session.startBoxSize)

            let affectsX: Bool = (session.handle != .top && session.handle != .bottom)
            let affectsY: Bool = (session.handle != .left && session.handle != .right)
            let isCorner: Bool = affectsX && affectsY

            let ratioX: Double = {
                guard affectsX else { return 1.0 }
                let startSpan = startLocal.x - session.startPivotLocal.x
                let curSpan = localPt.x - session.startPivotLocal.x
                if abs(startSpan) >= max(8.0, session.startBoxSize.width * 0.14) {
                    return max(0.20, min(4.0, Double(curSpan / startSpan)))
                }
                let outSign: CGFloat = (startLocal.x >= session.startBoxSize.width * 0.5) ? 1.0 : -1.0
                let delta = (localPt.x - startLocal.x) * outSign / max(12.0, session.startBoxSize.width)
                return max(0.20, min(4.0, 1.0 + Double(delta)))
            }()

            let ratioY: Double = {
                guard affectsY else { return 1.0 }
                let startSpan = startLocal.y - session.startPivotLocal.y
                let curSpan = localPt.y - session.startPivotLocal.y
                if abs(startSpan) >= max(8.0, session.startBoxSize.height * 0.14) {
                    return max(0.20, min(4.0, Double(curSpan / startSpan)))
                }
                let outSign: CGFloat = (startLocal.y >= session.startBoxSize.height * 0.5) ? 1.0 : -1.0
                let delta = (localPt.y - startLocal.y) * outSign / max(12.0, session.startBoxSize.height)
                return max(0.20, min(4.0, 1.0 + Double(delta)))
            }()

            let finalRatioX = (isCorner && shiftHeld) ? (ratioX + ratioY) * 0.5 : ratioX
            let finalRatioY = (isCorner && shiftHeld) ? (ratioX + ratioY) * 0.5 : ratioY

            if affectsX {
                let clampedW = max(0.25, min(3.00, session.startWidth * finalRatioX))
                puppet.setPartWidth(clampedW, for: session.slot)
            }
            if affectsY {
                let clampedH = max(0.25, min(3.00, session.startHeight * finalRatioY))
                puppet.setPartHeight(clampedH, for: session.slot)
            }
            let curW = puppet.partWidth(for: session.slot)
            let curH = puppet.partHeight(for: session.slot)
            transformDragStatusText = String(format: "W %.0f%% × H %.0f%%", curW * 100, curH * 100)
        }
    }

    private func endTransformDragSession() {
        activeTransformSession = nil
        transformDragStatusText = ""
        puppet.saveCurrentPresetState()
    }

    private func isOpaquePixel(in img: NSImage, uv: CGPoint) -> Bool {
        guard uv.x >= -0.02, uv.x <= 1.02, uv.y >= -0.02, uv.y <= 1.02 else { return false }
        var rect = NSRect(origin: .zero, size: img.size)
        guard let cgImg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            return true
        }
        let w = cgImg.width
        let h = cgImg.height
        guard w > 0, h > 0 else { return true }
        let u = max(0.0, min(0.9999, uv.x))
        let v = max(0.0, min(0.9999, uv.y))
        let px = Int(u * CGFloat(w))
        let py = Int(v * CGFloat(h))
        let radiusPx = max(3, min(18, Int(max(w, h) / 180)))
        let cropX = max(0, min(w - 1, px - radiusPx))
        let cropY = max(0, min(h - 1, py - radiusPx))
        let cropW = min(radiusPx * 2 + 1, w - cropX)
        let cropH = min(radiusPx * 2 + 1, h - cropY)
        guard cropW > 0, cropH > 0,
              let cropped = cgImg.cropping(to: CGRect(x: cropX, y: cropY, width: cropW, height: cropH)) else {
            return false
        }
        let bufDim = 11
        var rgba = [UInt8](repeating: 0, count: bufDim * bufDim * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: bufDim,
            height: bufDim,
            bitsPerComponent: 8,
            bytesPerRow: bufDim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return true
        }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: bufDim, height: bufDim))
        for i in 0..<(bufDim * bufDim) {
            if rgba[i * 4 + 3] > 12 {
                return true
            }
        }
        return false
    }

    private func selectBodyPart(at location: CGPoint, in size: CGSize, layout: StageLayoutResult) {
        guard activeTransformSession == nil else { return }
        let zoomXf = viewZoomTransform(in: size)

        // Pass 1: Strict Front-to-Back Z-order test checking exact PNG alpha (clicking transparent gaps passes through!)
        for part in layout.parts.reversed() {
            let viewXf = part.localToStage.concatenating(zoomXf)
            let localPt = location.applying(viewXf.inverted())
            if part.localBounds.insetBy(dx: -4, dy: -4).contains(localPt) {
                let u = localPt.x / max(1.0, part.localBounds.width)
                let v = localPt.y / max(1.0, part.localBounds.height)
                if let img = part.image {
                    if isOpaquePixel(in: img, uv: CGPoint(x: u, y: v)) {
                        selectSlot(part.slot)
                        return
                    }
                } else if part.localBounds.contains(localPt) {
                    selectSlot(part.slot)
                    return
                }
            }
        }

        // Pass 2: Fallback bounding-box hit test if all overlapping sprites had transparent margin around the click
        for part in layout.parts.reversed() {
            let viewXf = part.localToStage.concatenating(zoomXf)
            let localPt = location.applying(viewXf.inverted())
            if part.localBounds.contains(localPt) {
                selectSlot(part.slot)
                return
            }
        }

        puppet.showStageTransformBox = false
    }

    private func selectSlot(_ slot: PuppetPartSlot) {
        puppet.selectedCategory = slot.category
        puppet.selectedSlot = slot
        puppet.showStageTransformBox = true
        if let sub = AnimationTrackRegistry.subTrack(for: slot) {
            anim.selectedSubTrackID = sub.id
            if anim.isTimelineDrawerOpen {
                anim.expandedGroups.insert(sub.group)
            }
        }
    }

    private var stageToolbar: some View {
        let poseSecs = max(5, poseCountdownSeconds?.wrappedValue ?? 10)
        return VStack(spacing: 6) {
            // Row 1: Character Switcher Menu, Calibrate action, Pose Countdown, Rig/Animate, IK, BG, Full Stage
            HStack(spacing: 8) {
                // Interactive Character Menu (File Ops = Emerald Green)
                Menu {
                    Button {
                        puppet.importRigFromFile()
                    } label: {
                        Label("Load Character (.puppet.json)…", systemImage: "folder")
                    }
                    Button {
                        puppet.showNewPuppetModal = true
                    } label: {
                        Label("New Puppet…", systemImage: "plus.circle")
                    }
                    Button {
                        puppet.exportCharacterPackage()
                    } label: {
                        Label("Save Character Package…", systemImage: "externaldrive.fill.badge.checkmark")
                    }
                    Divider()
                    Button {
                        puppet.loadPreset(.humanCharacter, recordUndo: true)
                    } label: {
                        Label("Reset to Default Human", systemImage: "person.fill")
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "person.crop.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color.green)
                        Text(puppet.characterName.isEmpty ? "Character" : puppet.characterName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.green.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.green.opacity(0.35), lineWidth: 1)
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Click to load, switch, save, or create a character")

                // Unambiguous Calibration Action Button (Rigging = Cyan/Teal)
                Button {
                    onCalibrate()
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(isCalibrated ? Color.green : Color.orange)
                            .frame(width: 6, height: 6)
                        Image(systemName: "scope")
                            .font(.system(size: 10.5))
                        Text(isCalibrated ? "Re-calibrate" : "Calibrate")
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.teal.opacity(isCalibrated ? 0.20 : 0.85))
                    .foregroundStyle(isCalibrated ? Color.teal : Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.teal.opacity(0.45), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help(isCalibrated ? "Baseline calibrated — click to re-calibrate neutral face & body now" : "Calibrate neutral face + body pose now")

                // Hands-Free Pose Countdown Button + Duration Selector (5s min, 10s default)
                if let onTimerCal = onCountdownCalibrate {
                    HStack(spacing: 0) {
                        Button {
                            onTimerCal()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "timer")
                                    .font(.system(size: 10.5))
                                Text(calibrationCountdown > 0 ? "\(calibrationCountdown)s…" : "\(poseSecs)s Pose")
                                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                    .frame(minWidth: 48, alignment: .center)
                            }
                            .padding(.leading, 8)
                            .padding(.trailing, 5)
                            .padding(.vertical, 5)
                        }
                        .buttonStyle(.plain)

                        if let binding = poseCountdownSeconds {
                            Menu {
                                ForEach([5, 10, 15], id: \.self) { secs in
                                    Button {
                                        binding.wrappedValue = secs
                                    } label: {
                                        Text(binding.wrappedValue == secs ? "✓ \(secs) seconds" : "\(secs) seconds")
                                    }
                                }
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 5)
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                    }
                    .background(calibrationCountdown > 0 ? Color.teal : Color.teal.opacity(0.14))
                    .foregroundStyle(calibrationCountdown > 0 ? Color.black : Color.teal)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.teal.opacity(0.35), lineWidth: 1)
                    )
                    .fixedSize()
                    .help("\(poseSecs)-second countdown to step back and adjust neutral A-Pose before calibrating (click chevron for 5s / 10s / 15s)")
                }

                Spacer()

                if allowPartEditing {
                    // Rig Setup (Teal) vs Animate (Indigo) mode switcher
                    HStack(spacing: 2) {
                        ForEach(StageEditMode.allCases) { m in
                            let active = (anim.stageEditMode == m)
                            let activeBg: Color = (m == .animate) ? Color.indigo : Color.teal
                            let activeFg: Color = (m == .animate) ? .white : .black
                            Button {
                                anim.stageEditMode = m
                                if m == .animate {
                                    if anim.sourceMode == .live {
                                        anim.sourceMode = .timeline
                                    }
                                } else {
                                    anim.isPlaying = false
                                    anim.sourceMode = .live
                                }
                            } label: {
                                Text(m.label)
                                    .font(.system(size: 10, weight: active ? .bold : .medium))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(active ? activeBg : Color.clear)
                                    .foregroundStyle(active ? activeFg : .secondary)
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(Color.black.opacity(0.65))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .help("Rig Setup edits character base proportions; Animate poses limbs and inserts timeline keyframes")

                    // Hierarchical Follow IK Switches (Move & Rotate chain propagation)
                    Menu {
                        Toggle("Children Follow Move", isOn: $puppet.followChildrenOnMove)
                        Toggle("Children Follow Rotate", isOn: $puppet.followChildrenOnRotate)
                    } label: {
                        let bothOn = puppet.followChildrenOnMove && puppet.followChildrenOnRotate
                        let anyOn = puppet.followChildrenOnMove || puppet.followChildrenOnRotate
                        let modeTag = bothOn ? "M+R" : (puppet.followChildrenOnMove ? "Move" : (puppet.followChildrenOnRotate ? "Rot" : "Solo"))
                        HStack(spacing: 4) {
                            Image(systemName: anyOn ? "link" : "link.badge.minus")
                                .font(.system(size: 10, weight: .semibold))
                            Text("IK \(modeTag)")
                                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(anyOn ? Color.teal.opacity(0.22) : Color.black.opacity(0.65))
                        .foregroundStyle(anyOn ? Color.teal : Color.secondary)
                        .clipShape(Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Follow IK Chain: choose whether child limbs follow parent Move and/or Rotate")
                }

                // Stage Background Menu (Dark, Solid White, Chroma Green, Chroma Blue)
                Menu {
                    ForEach(PuppetStageBackground.allCases) { bg in
                        Button {
                            puppet.stageBackground = bg
                            puppet.saveCurrentPresetState()
                        } label: {
                            HStack {
                                Text(bg.label)
                                if puppet.stageBackground == bg {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(puppet.stageBackground.color)
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.65))
                    .clipShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Stage Background: Dark, Solid White, Chroma Green, Chroma Blue")

                if let onToggleFullStage {
                    Button {
                        onToggleFullStage()
                    } label: {
                        Image(systemName: fillsWindow ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .bold))
                            .padding(6)
                            .background(Color.black.opacity(0.65))
                            .foregroundStyle(Color.teal)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(fillsWindow ? "Exit Full Stage Preview" : "Expand Full Stage Preview")
                }
            }
            .frame(height: 28)

            // Row 2: Idle Motion slider, Zoom buttons, Full Body & Pins toggles
            HStack(spacing: 8) {
                // Idle Motion / Sway amount slider (0% = completely still)
                HStack(spacing: 5) {
                    Image(systemName: "figure.walk.motion")
                        .font(.system(size: 11))
                        .foregroundStyle(puppet.idleMotionAmount > 0.05 ? Color.teal : Color.secondary)
                    Slider(
                        value: $puppet.idleMotionAmount,
                        in: 0.0...1.0
                    )
                    .frame(width: 76)
                    .controlSize(.mini)
                    Text(String(format: "%.0f%%", puppet.idleMotionAmount * 100))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .trailing)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.40))
                .clipShape(Capsule())
                .help("Idle Motion / Sway Amount (0% = completely still)")

                // Zoom & Reset controls
                HStack(spacing: 3) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            zoomScale = max(0.5, zoomScale - 0.2)
                        }
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Zoom Out")

                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                            zoomScale = 1.0
                            puppet.stagePuppetOffset = .zero
                            puppet.saveCurrentPresetState()
                        }
                    } label: {
                        Text(String(format: "%.0f%%", zoomScale * 100))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Reset Zoom & Character Position (or double-click stage)")

                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            zoomScale = min(3.0, zoomScale + 0.2)
                        }
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Zoom In")
                }

                Spacer()

                if allowPartEditing {
                    Toggle(isOn: Binding(
                        get: { isPoseFrozen },
                        set: { newVal in
                            if newVal {
                                frozenPoseFrame = frame
                                frozenPoseTime = Date().timeIntervalSinceReferenceDate
                            } else {
                                frozenPoseFrame = nil
                            }
                            isPoseFrozen = newVal
                        }
                    )) {
                        Label("Freeze", systemImage: isPoseFrozen ? "snowflake" : "pause.circle")
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .tint(isPoseFrozen ? .cyan : .secondary)
                    .fixedSize()
                    .help("Freeze live camera tracking pose while clicking or transforming parts")
                }

                Toggle(isOn: $puppet.showFullBodyLegs) {
                    Text("Full Body")
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .toggleStyle(.button)
                .controlSize(.mini)
                .tint(puppet.showFullBodyLegs ? .cyan : .secondary)
                .fixedSize()

                if puppet.showFullBodyLegs {
                    Toggle(isOn: $puppet.pinFeetToGround) {
                        Label("Pin Feet", systemImage: "anchor")
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .tint(puppet.pinFeetToGround ? .cyan : .secondary)
                    .fixedSize()
                    .help("Pin feet to ground for squats, hip sways & jumps (feet lift off automatically when jumping above leg reach)")
                }

                if allowPartEditing {
                    Toggle(isOn: $puppet.showPinsOnStage) {
                        Text("Pins")
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .fixedSize()
                }
            }
            .frame(height: 28)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4)
    }

    // MARK: - Unified Placed-Part Stage Layout Engine (Rendering + Selection + Free Transform)

    private func makeAnchoredTransform(
        pivotStage: CGPoint,
        rotationRad: CGFloat,
        flipX: CGFloat,
        flipY: CGFloat,
        pivotUV: CGPoint,
        width: CGFloat,
        height: CGFloat
    ) -> (localToStage: CGAffineTransform, boxSize: CGSize, boxToStage: CGAffineTransform, pivotInBox: CGPoint) {
        var localXf = CGAffineTransform.identity
        localXf = localXf.translatedBy(x: pivotStage.x, y: pivotStage.y)
        localXf = localXf.rotated(by: rotationRad)
        localXf = localXf.scaledBy(x: flipX, y: flipY)
        localXf = localXf.translatedBy(x: -pivotUV.x * width, y: -pivotUV.y * height)

        let effW: CGFloat = max(4.0, abs(flipX) * width)
        let effH: CGFloat = max(4.0, abs(flipY) * height)
        let effU: CGFloat = (flipX < 0.0) ? (1.0 - pivotUV.x) : pivotUV.x
        let effV: CGFloat = (flipY < 0.0) ? (1.0 - pivotUV.y) : pivotUV.y
        let pivotInBox = CGPoint(x: effU * effW, y: effV * effH)

        var boxXf = CGAffineTransform.identity
        boxXf = boxXf.translatedBy(x: pivotStage.x, y: pivotStage.y)
        boxXf = boxXf.rotated(by: rotationRad)
        boxXf = boxXf.translatedBy(x: -pivotInBox.x, y: -pivotInBox.y)

        return (localXf, CGSize(width: effW, height: effH), boxXf, pivotInBox)
    }

    /// Local-axis hand transform: rotates out the sprite's intrinsic finger angle BEFORE applying palm flip & curl squash,
    /// ensuring diagonal hand/paw graphics mirror cleanly across the finger axis instead of rotating 90 degrees.
    private func makeHandAnchoredTransform(
        pivotStage: CGPoint,
        worldRotationRad: CGFloat,
        intrinsicRotationRad: CGFloat,
        flipX: CGFloat,
        flipY: CGFloat,
        pivotUV: CGPoint,
        width: CGFloat,
        height: CGFloat
    ) -> (localToStage: CGAffineTransform, boxSize: CGSize, boxToStage: CGAffineTransform, pivotInBox: CGPoint) {
        var localXf = CGAffineTransform.identity
        localXf = localXf.translatedBy(x: pivotStage.x, y: pivotStage.y)
        localXf = localXf.rotated(by: worldRotationRad)
        localXf = localXf.scaledBy(x: flipX, y: flipY)
        localXf = localXf.rotated(by: -intrinsicRotationRad)
        localXf = localXf.translatedBy(x: -pivotUV.x * width, y: -pivotUV.y * height)

        let effW: CGFloat = max(4.0, abs(flipX) * width)
        let effH: CGFloat = max(4.0, abs(flipY) * height)
        let effU: CGFloat = (flipX < 0.0) ? (1.0 - pivotUV.x) : pivotUV.x
        let effV: CGFloat = (flipY < 0.0) ? (1.0 - pivotUV.y) : pivotUV.y
        let pivotInBox = CGPoint(x: effU * effW, y: effV * effH)

        let isOddReflection = (flipX * flipY) < 0.0
        let boxRotationRad = worldRotationRad + (isOddReflection ? intrinsicRotationRad : -intrinsicRotationRad)

        var boxXf = CGAffineTransform.identity
        boxXf = boxXf.translatedBy(x: pivotStage.x, y: pivotStage.y)
        boxXf = boxXf.rotated(by: boxRotationRad)
        boxXf = boxXf.translatedBy(x: -pivotInBox.x, y: -pivotInBox.y)

        return (localXf, CGSize(width: effW, height: effH), boxXf, pivotInBox)
    }

    private func counterpartLimbSlot(for slot: PuppetPartSlot) -> PuppetPartSlot? {
        switch slot {
        case .leftUpperArm: return .rightUpperArm
        case .rightUpperArm: return .leftUpperArm
        case .leftForearm: return .rightForearm
        case .rightForearm: return .leftForearm
        case .leftThigh: return .rightThigh
        case .rightThigh: return .leftThigh
        case .leftShin: return .rightShin
        case .rightShin: return .leftShin
        case .leftFoot: return .rightFoot
        case .rightFoot: return .leftFoot
        default: return nil
        }
    }

    private func buildLimbSegmentPart(
        slot: PuppetPartSlot,
        startPinId: String,
        endPinId: String,
        from startPt: CGPoint,
        to endPt: CGPoint,
        naturalLength: CGFloat,
        thicknessScale: CGFloat,
        flipAcrossBone: Bool = false,
        localRotationRad: CGFloat = 0.0
    ) -> PlacedStagePart? {
        guard puppet.partEnabled[slot] != false else { return nil }
        let hasDirect = (puppet.partImages[slot] != nil)
        let counterpart = counterpartLimbSlot(for: slot)
        let hasFallback = (counterpart != nil && puppet.partImages[counterpart!] != nil)
        guard hasDirect || hasFallback else { return nil }

        let activeSlot = hasDirect ? slot : counterpart!
        guard let img = puppet.partImages[activeSlot] else { return nil }
        let needsMirror = !hasDirect && hasFallback

        let pStart = puppet.pin(in: activeSlot, id: startPinId)
        let pEnd = puppet.pin(in: activeSlot, id: endPinId)

        let segDx: CGFloat = endPt.x - startPt.x
        let segDy: CGFloat = endPt.y - startPt.y
        let targetDist: CGFloat = max(4.0, hypot(segDx, segDy))
        let targetAngle: CGFloat = atan2(segDy, segDx)
        let visualAngle: CGFloat = targetAngle + localRotationRad

        let imgAspect: CGFloat = img.size.width / max(1.0, img.size.height)
        let rawPinDx: CGFloat = (pEnd.x - pStart.x) * imgAspect
        let rawPinDy: CGFloat = (pEnd.y - pStart.y)
        let normPinDist: CGFloat = max(0.1, hypot(rawPinDx, rawPinDy))

        let symmetricNormPinDist: CGFloat = {
            if let cp = counterpart, let cpImg = puppet.partImages[cp], cpImg.size == img.size {
                let cpStart = puppet.pin(in: cp, id: startPinId)
                let cpEnd = puppet.pin(in: cp, id: endPinId)
                let cpDx = (cpEnd.x - cpStart.x) * imgAspect
                let cpDy = (cpEnd.y - cpStart.y)
                let cpDist = max(0.1, hypot(cpDx, cpDy))
                return (normPinDist + cpDist) * 0.5
            }
            return normPinDist
        }()

        let refLen: CGFloat = max(4.0, naturalLength)
        let imgH: CGFloat = refLen / symmetricNormPinDist
        let imgW: CGFloat = imgH * imgAspect

        let actualPinDx: CGFloat = (pEnd.x - pStart.x) * imgW
        let actualPinDy: CGFloat = (pEnd.y - pStart.y) * imgH
        let pinAngle: CGFloat = atan2(actualPinDy, actualPinDx)

        let xf = resolvedMirrorTransform(slot: slot, fallbackSlot: counterpart ?? slot, needsMirror: needsMirror)
        let partWidthMult: CGFloat = xf.width
        let flipH: CGFloat = xf.flipH ? -1.0 : 1.0
        let flipV: CGFloat = xf.flipV ? -1.0 : 1.0

        let alongBoneScale: CGFloat = (targetDist / refLen) * flipV
        let defaultAcrossSign: CGFloat = (needsMirror || flipAcrossBone) ? -1.0 : 1.0
        let acrossSign: CGFloat = defaultAcrossSign * flipH
        let acrossBoneScale: CGFloat = acrossSign * thicknessScale * partWidthMult

        var localXf = CGAffineTransform.identity
        localXf = localXf.translatedBy(x: startPt.x, y: startPt.y)
        localXf = localXf.rotated(by: visualAngle)
        localXf = localXf.scaledBy(x: alongBoneScale, y: acrossBoneScale)
        localXf = localXf.rotated(by: -pinAngle)
        localXf = localXf.translatedBy(x: -pStart.x * imgW, y: -pStart.y * imgH)

        let boxW: CGFloat = max(22.0, imgW * thicknessScale * partWidthMult * 0.80)
        let boxH: CGFloat = max(24.0, targetDist)
        let pivotInBox = CGPoint(x: boxW * 0.5, y: 0.0)
        var boxXf = CGAffineTransform.identity
        boxXf = boxXf.translatedBy(x: startPt.x, y: startPt.y)
        boxXf = boxXf.rotated(by: visualAngle - (.pi * 0.5))
        boxXf = boxXf.translatedBy(x: -boxW * 0.5, y: 0.0)

        let drawRect = CGRect(x: 0, y: 0, width: imgW, height: imgH)
        return PlacedStagePart(
            slot: slot,
            image: img,
            localBounds: drawRect,
            localToStage: localXf,
            boxSize: CGSize(width: boxW, height: boxH),
            boxToStage: boxXf,
            pivotInBox: pivotInBox
        ) { context in
            var limbCtx = context
            limbCtx.concatenate(localXf)
            limbCtx.draw(Image(nsImage: img), in: drawRect)
        }
    }

    private func buildTailPart(
        waistStage: CGPoint,
        refTorsoH: CGFloat,
        torsoW: CGFloat,
        bodyTurn: CGFloat,
        torsoRoll: CGFloat,
        offsetUnit: CGFloat,
        time: TimeInterval,
        extraOffset: CGSize = .zero,
        extraSwayRad: CGFloat = 0.0,
        allowIdleMotion: Bool = true
    ) -> (part: PlacedStagePart, attachPoint: CGPoint)? {
        guard puppet.partEnabled[.tail] == true, let tailImg = puppet.partImages[.tail] else { return nil }
        let tailBaseUV = puppet.pin(in: .tail, id: "tailBase")
        let tailH: CGFloat = refTorsoH * 0.72 * puppet.partHeight(for: .tail)
        let tailAspect: CGFloat = tailImg.size.width / max(1.0, tailImg.size.height)
        let tailW: CGFloat = tailH * tailAspect * puppet.partWidth(for: .tail)

        let off = puppet.partOffset(for: .tail)
        let tailAttach = CGPoint(
            x: waistStage.x - bodyTurn * torsoW * 0.20 + (off.width + extraOffset.width) * offsetUnit,
            y: waistStage.y + (off.height + extraOffset.height) * offsetUnit
        )
        let idleWag: CGFloat = allowIdleMotion ? CGFloat(sin(time * 2.6)) * 0.07 * CGFloat(puppet.idleMotionAmount) : 0.0
        let manualRotRad: CGFloat = CGFloat(puppet.partRotationDegrees(for: .tail) * .pi / 180.0)
        let wagAngle: CGFloat = idleWag - bodyTurn * 0.18 + torsoRoll * 0.5 + manualRotRad + extraSwayRad
        let flipX: CGFloat = puppet.isPartFlippedH(.tail) ? -1.0 : 1.0
        let flipY: CGFloat = puppet.isPartFlippedV(.tail) ? -1.0 : 1.0

        let xfData = makeAnchoredTransform(
            pivotStage: tailAttach,
            rotationRad: wagAngle,
            flipX: flipX,
            flipY: flipY,
            pivotUV: tailBaseUV,
            width: tailW,
            height: tailH
        )
        let drawRect = CGRect(x: 0, y: 0, width: tailW, height: tailH)
        let part = PlacedStagePart(
            slot: .tail,
            image: tailImg,
            localBounds: drawRect,
            localToStage: xfData.localToStage,
            boxSize: xfData.boxSize,
            boxToStage: xfData.boxToStage,
            pivotInBox: xfData.pivotInBox
        ) { context in
            var tCtx = context
            tCtx.concatenate(xfData.localToStage)
            tCtx.draw(Image(nsImage: tailImg), in: drawRect)
        }
        return (part, tailAttach)
    }

    private func buildPelvisPart(
        waistStage: CGPoint,
        refTorsoH: CGFloat,
        torsoPerspectiveScaleX: CGFloat,
        torsoRoll: CGFloat,
        parentChainRotRad: CGFloat = 0.0,
        offsetUnit: CGFloat,
        extraOffset: CGSize = .zero,
        extraRotDeg: Double = 0.0
    ) -> PlacedStagePart? {
        guard puppet.showFullBodyLegs,
              puppet.partEnabled[.pelvis] == true,
              let pelvisImg = puppet.partImages[.pelvis] else { return nil }

        let pelvisRoll: CGFloat = torsoRoll * 0.5
        let manualRotRad: CGFloat = CGFloat((puppet.partRotationDegrees(for: .pelvis) + extraRotDeg) * .pi / 180.0)
        let flipX: CGFloat = puppet.isPartFlippedH(.pelvis) ? -1.0 : 1.0
        let flipY: CGFloat = puppet.isPartFlippedV(.pelvis) ? -1.0 : 1.0

        let pelvisH: CGFloat = refTorsoH * 0.44 * puppet.partHeight(for: .pelvis)
        let pelvisAspect: CGFloat = pelvisImg.size.width / max(1.0, pelvisImg.size.height)
        let pelvisW: CGFloat = pelvisH * pelvisAspect * torsoPerspectiveScaleX * puppet.partWidth(for: .pelvis)
        let waistJointUV = puppet.pin(in: .pelvis, id: "waistJoint")

        let off = puppet.partOffset(for: .pelvis)
        let pivotPt = CGPoint(x: waistStage.x + (off.width + extraOffset.width) * offsetUnit, y: waistStage.y + (off.height + extraOffset.height) * offsetUnit)
        let xfData = makeAnchoredTransform(
            pivotStage: pivotPt,
            rotationRad: pelvisRoll + parentChainRotRad + manualRotRad,
            flipX: flipX,
            flipY: flipY,
            pivotUV: waistJointUV,
            width: pelvisW,
            height: pelvisH
        )
        let drawRect = CGRect(x: 0, y: 0, width: pelvisW, height: pelvisH)
        return PlacedStagePart(
            slot: .pelvis,
            image: pelvisImg,
            localBounds: drawRect,
            localToStage: xfData.localToStage,
            boxSize: xfData.boxSize,
            boxToStage: xfData.boxToStage,
            pivotInBox: xfData.pivotInBox
        ) { context in
            var pCtx = context
            pCtx.concatenate(xfData.localToStage)
            pCtx.draw(Image(nsImage: pelvisImg), in: drawRect)
        }
    }

    private func buildTorsoPart(
        baseNeckStage: CGPoint,
        neckMountUV: CGPoint,
        torsoW: CGFloat,
        torsoH: CGFloat,
        torsoRoll: CGFloat,
        offsetUnit: CGFloat,
        extraOffset: CGSize = .zero,
        extraRotDeg: Double = 0.0
    ) -> PlacedStagePart? {
        guard puppet.partEnabled[.torso] == true, let torsoImg = puppet.partImages[.torso] else { return nil }
        let manualRotRad: CGFloat = CGFloat((puppet.partRotationDegrees(for: .torso) + extraRotDeg) * .pi / 180.0)
        let flipX: CGFloat = puppet.isPartFlippedH(.torso) ? -1.0 : 1.0
        let flipY: CGFloat = puppet.isPartFlippedV(.torso) ? -1.0 : 1.0

        let off = puppet.partOffset(for: .torso)
        let pivotPt = CGPoint(x: baseNeckStage.x + (off.width + extraOffset.width) * offsetUnit, y: baseNeckStage.y + (off.height + extraOffset.height) * offsetUnit)
        let xfData = makeAnchoredTransform(
            pivotStage: pivotPt,
            rotationRad: torsoRoll + manualRotRad,
            flipX: flipX,
            flipY: flipY,
            pivotUV: neckMountUV,
            width: torsoW,
            height: torsoH
        )
        let drawRect = CGRect(x: 0, y: 0, width: torsoW, height: torsoH)
        return PlacedStagePart(
            slot: .torso,
            image: torsoImg,
            localBounds: drawRect,
            localToStage: xfData.localToStage,
            boxSize: xfData.boxSize,
            boxToStage: xfData.boxToStage,
            pivotInBox: xfData.pivotInBox
        ) { context in
            var tCtx = context
            tCtx.concatenate(xfData.localToStage)
            tCtx.draw(Image(nsImage: torsoImg), in: drawRect)
        }
    }

    private func resolvedMirrorTransform(
        slot: PuppetPartSlot,
        fallbackSlot: PuppetPartSlot,
        needsMirror: Bool
    ) -> (width: CGFloat, height: CGFloat, rotDeg: Double, flipH: Bool, flipV: Bool) {
        guard needsMirror else {
            return (
                puppet.partWidth(for: slot),
                puppet.partHeight(for: slot),
                puppet.partRotationDegrees(for: slot),
                puppet.isPartFlippedH(slot),
                puppet.isPartFlippedV(slot)
            )
        }
        let ownWidth = puppet.partWidthScale[slot]
        let ownHeight = puppet.partHeightScale[slot]
        let ownRot = puppet.partRotationOffset[slot]
        let effWidth = ownWidth != nil ? CGFloat(ownWidth!) : puppet.partWidth(for: fallbackSlot)
        let effHeight = ownHeight != nil ? CGFloat(ownHeight!) : puppet.partHeight(for: fallbackSlot)
        let effRot = ownRot != nil ? ownRot! : -puppet.partRotationDegrees(for: fallbackSlot)
        let effFlipH = (puppet.partFlipH[slot] != nil) ? puppet.isPartFlippedH(slot) : !puppet.isPartFlippedH(fallbackSlot)
        let effFlipV = (puppet.partFlipV[slot] != nil) ? puppet.isPartFlippedV(slot) : puppet.isPartFlippedV(fallbackSlot)
        return (effWidth, effHeight, effRot, effFlipH, effFlipV)
    }

    private func buildFootPart(
        slot: PuppetPartSlot,
        anklePt: CGPoint,
        kneePt: CGPoint,
        isRightSide: Bool,
        refTorsoH: CGFloat,
        legThickMult: CGFloat,
        parentManualRotDeg: Double,
        offsetUnit: CGFloat,
        extraOffset: CGSize = .zero,
        extraRotDeg: Double = 0.0
    ) -> (part: PlacedStagePart, ankleDrawPt: CGPoint)? {
        let fallbackSlot: PuppetPartSlot = isRightSide ? .leftFoot : .rightFoot
        let hasDirect = (puppet.partEnabled[slot] != false && puppet.partImages[slot] != nil)
        let hasFallback = (puppet.partEnabled[fallbackSlot] != false && puppet.partImages[fallbackSlot] != nil)
        guard puppet.partEnabled[slot] != false, hasDirect || hasFallback else { return nil }
        let activeSlot = hasDirect ? slot : fallbackSlot
        guard let img = puppet.partImages[activeSlot] else { return nil }

        let ankleUV = puppet.pin(in: activeSlot, id: "ankleJoint")
        let imgW: CGFloat = max(1.0, img.size.width)
        let imgH: CGFloat = max(1.0, img.size.height)

        let needsMirror: Bool = !hasDirect && hasFallback
        let xf = resolvedMirrorTransform(slot: slot, fallbackSlot: fallbackSlot, needsMirror: needsMirror)

        let naturalFootH: CGFloat = refTorsoH * 0.38 * max(0.85, legThickMult)
        let baseScale: CGFloat = naturalFootH / imgH
        let baseFootW: CGFloat = imgW * baseScale * xf.width
        let baseFootH: CGFloat = imgH * baseScale * xf.height

        let shinDx: CGFloat = anklePt.x - kneePt.x
        let shinDy: CGFloat = max(1.0, anklePt.y - kneePt.y)
        let shinAngle: CGFloat = atan2(shinDx, shinDy)
        let ankleGroundTilt: CGFloat = shinAngle * 0.18
        let partRotRad: CGFloat = CGFloat((xf.rotDeg + parentManualRotDeg + extraRotDeg) * .pi / 180.0)
        let totalRotRad: CGFloat = ankleGroundTilt + partRotRad

        let defaultSignX: CGFloat = needsMirror ? -1.0 : 1.0
        let finalFlipX: CGFloat = defaultSignX * (xf.flipH ? -1.0 : 1.0)
        let finalFlipY: CGFloat = xf.flipV ? -1.0 : 1.0

        let off = puppet.partOffset(for: slot)
        let pivotPt = CGPoint(x: anklePt.x + (off.width + extraOffset.width) * offsetUnit, y: anklePt.y + (off.height + extraOffset.height) * offsetUnit)

        let xfData = makeAnchoredTransform(
            pivotStage: pivotPt,
            rotationRad: totalRotRad,
            flipX: finalFlipX,
            flipY: finalFlipY,
            pivotUV: ankleUV,
            width: baseFootW,
            height: baseFootH
        )
        let drawRect = CGRect(x: 0, y: 0, width: baseFootW, height: baseFootH)
        let part = PlacedStagePart(
            slot: slot,
            image: img,
            localBounds: drawRect,
            localToStage: xfData.localToStage,
            boxSize: xfData.boxSize,
            boxToStage: xfData.boxToStage,
            pivotInBox: xfData.pivotInBox
        ) { context in
            var fCtx = context
            fCtx.concatenate(xfData.localToStage)
            fCtx.draw(Image(nsImage: img), in: drawRect)
        }
        return (part, pivotPt)
    }

    private func buildHeadPart(
        baseNeckStage: CGPoint,
        headH: CGFloat,
        fm: FaceMetrics,
        headTurn: CGFloat,
        headNod: CGFloat,
        rollAngle: CGFloat,
        offsetUnit: CGFloat,
        time: TimeInterval,
        extraOffset: CGSize = .zero,
        extraRotDeg: Double = 0.0,
        allowAutoBlink: Bool = true
    ) -> PlacedStagePart? {
        guard puppet.partEnabled[.head] == true, let headImg = puppet.partImages[.head] else { return nil }

        let neckUV = puppet.pin(in: .head, id: "neckPivot")
        let lBrowUV = puppet.pin(in: .head, id: "leftBrow")
        let rBrowUV = puppet.pin(in: .head, id: "rightBrow")
        let lEyeUV = puppet.pin(in: .head, id: "leftEye")
        let rEyeUV = puppet.pin(in: .head, id: "rightEye")
        let noseUV = puppet.pin(in: .head, id: "noseCenter")
        let mouthUV = puppet.pin(in: .head, id: "mouthCenter")
        let jawUV = puppet.pin(in: .head, id: "jawChin")

        let headAspect: CGFloat = headImg.size.width / max(1.0, headImg.size.height)
        let headPerspectiveScaleX: CGFloat = max(0.85, 1.0 - abs(headTurn) * 0.065)
        let headPartWidth: CGFloat = puppet.partWidth(for: .head)
        let headPartRotRad: CGFloat = CGFloat((puppet.partRotationDegrees(for: .head) + extraRotDeg) * .pi / 180.0)
        let flipX: CGFloat = puppet.isPartFlippedH(.head) ? -1.0 : 1.0
        let flipY: CGFloat = puppet.isPartFlippedV(.head) ? -1.0 : 1.0
        let headW: CGFloat = headH * headAspect * headPerspectiveScaleX * headPartWidth
        let headTurnBaseShiftX: CGFloat = headTurn * (headW * 0.035)

        let off = puppet.partOffset(for: .head)
        let pivotPt = CGPoint(
            x: baseNeckStage.x + headTurnBaseShiftX + (off.width + extraOffset.width) * offsetUnit,
            y: baseNeckStage.y + (off.height + extraOffset.height) * offsetUnit
        )

        let xfData = makeAnchoredTransform(
            pivotStage: pivotPt,
            rotationRad: rollAngle + headPartRotRad,
            flipX: flipX,
            flipY: flipY,
            pivotUV: neckUV,
            width: headW,
            height: headH
        )
        let headBox = CGRect(x: 0, y: 0, width: headW, height: headH)

        let browY: CGFloat = (lBrowUV.y + rBrowUV.y) * 0.5
        let mouthY: CGFloat = mouthUV.y
        let jawY: CGFloat = max(mouthY + 0.05, jawUV.y)
        let effectiveJawWarp: CGFloat = (puppet.mouthAnimationMode == .visemeSpritesOnly || !puppet.jawWarpEnabled) ? 0.0 : CGFloat(puppet.jawWarpAmount)
        let jawOpenPx: CGFloat = CGFloat(fm.mouthOpen) * effectiveJawWarp * (headH * 0.13)
        let smileWidthFactor: CGFloat = 1.0 + (CGFloat(fm.mouthSmile) - CGFloat(fm.mouthPucker) * 0.6) * 0.07 * effectiveJawWarp
        let browLiftPx: CGFloat = (CGFloat(fm.browRaise) - CGFloat(fm.browFurrow) * 0.6) * CGFloat(puppet.browWarpAmount) * (headH * 0.055)
        let featureTurnShiftX: CGFloat = headTurn * (headW * 0.068)
        let featureNodShiftY: CGFloat = headNod * (headH * 0.042)

        func verticalDeformAt(v: CGFloat) -> (dy: CGFloat, wScale: CGFloat) {
            var dy: CGFloat = 0.0
            let browSigma: CGFloat = 0.09
            let browDist: CGFloat = (v - browY) / browSigma
            let browWeight: CGFloat = exp(-(browDist * browDist))
            dy -= browLiftPx * browWeight

            var wScale: CGFloat = 1.0
            if v > mouthY {
                let jawProgress: CGFloat = min(1.0, (v - mouthY) / max(0.05, jawY - mouthY))
                let smooth: CGFloat = jawProgress * jawProgress * (3.0 - 2.0 * jawProgress)
                dy += jawOpenPx * smooth
                let mouthDist: CGFloat = (v - mouthY) / 0.08
                let mouthBand: CGFloat = exp(-(mouthDist * mouthDist))
                wScale = 1.0 + (smileWidthFactor - 1.0) * mouthBand
            }
            return (dy, wScale)
        }

        func featurePosition(uv: CGPoint, depthMultiplier: CGFloat) -> CGPoint {
            let vd = verticalDeformAt(v: uv.y)
            return CGPoint(
                x: uv.x * headW + featureTurnShiftX * depthMultiplier,
                y: uv.y * headH + vd.dy + featureNodShiftY * depthMultiplier
            )
        }

        return PlacedStagePart(
            slot: .head,
            image: headImg,
            localBounds: headBox,
            localToStage: xfData.localToStage,
            boxSize: xfData.boxSize,
            boxToStage: xfData.boxToStage,
            pivotInBox: xfData.pivotInBox
        ) { context in
            var headCtx = context
            headCtx.concatenate(xfData.localToStage)

            let resolvedHead = headCtx.resolve(Image(nsImage: headImg))
            if abs(jawOpenPx) < 0.25 && abs(browLiftPx) < 0.25 {
                // Fast single-draw path when jaw/brow warp is inactive (dramatically speeds up 60fps playback!)
                headCtx.draw(resolvedHead, in: headBox)
            } else {
                let strips = 24
                for i in 0..<strips {
                    let v0: CGFloat = CGFloat(i) / CGFloat(strips)
                    let v1: CGFloat = CGFloat(i + 1) / CGFloat(strips)
                    let d0 = verticalDeformAt(v: v0)
                    let d1 = verticalDeformAt(v: v1)

                    let dstY0: CGFloat = v0 * headH + d0.dy
                    let dstY1: CGFloat = v1 * headH + d1.dy
                    let stripDstH: CGFloat = max(0.5, dstY1 - dstY0 + 0.6)

                    let avgWScale: CGFloat = (d0.wScale + d1.wScale) * 0.5
                    let scaledW: CGFloat = headW * avgWScale
                    let dstX: CGFloat = (headW - scaledW) * 0.5

                    var stripCtx = headCtx
                    stripCtx.clip(to: Path(CGRect(x: dstX, y: dstY0, width: scaledW, height: stripDstH)))

                    let totalScaleY: CGFloat = (dstY1 - dstY0) / max(0.5, (v1 - v0) * headH)
                    let imgTopY: CGFloat = dstY0 - (v0 * headH) * totalScaleY
                    let fullDrawRect = CGRect(x: dstX, y: imgTopY, width: scaledW, height: headH * totalScaleY)
                    stripCtx.draw(resolvedHead, in: fullDrawRect)
                }
            }

            // Independent Left & Right Eyes (Wink & Blink + 2.5D Parallax)
            let autoBlinkPulse: Float = {
                guard allowAutoBlink && puppet.autoBlinkEnabled else { return 0 }
                let cycle = fmod(time, 3.8)
                if cycle < 0.14 {
                    let phase = Float(cycle / 0.14) * .pi
                    return sin(phase)
                }
                return 0
            }()

            let blinkL = max(fm.eyeBlinkL, autoBlinkPulse)
            let blinkR = max(fm.eyeBlinkR, autoBlinkPulse)
            let threshold = Float(puppet.blinkThreshold)
            let eyeItems: [(uv: CGPoint, blink: Float, isRightEye: Bool)] = [
                (lEyeUV, blinkL, false),
                (rEyeUV, blinkR, true)
            ]

            for eyeItem in eyeItems {
                let eyePt = featurePosition(uv: eyeItem.uv, depthMultiplier: 1.0)
                let isClosed = eyeItem.blink >= threshold
                let sideSign: CGFloat = eyeItem.isRightEye ? 1.0 : -1.0
                let eyeTurnPerspective: CGFloat = max(0.76, min(1.12, 1.0 - sideSign * headTurn * 0.12))

                switch puppet.eyeAnimationMode {
                case .hybridSpriteAndTween, .spriteSwapOnly:
                    let eyeSlot: PuppetPartSlot = {
                        if eyeItem.isRightEye {
                            return isClosed ? .rightEyeClosed : .rightEyeOpen
                        } else {
                            return isClosed ? .eyesClosed : .eyesOpen
                        }
                    }()
                    let fallbackSlot: PuppetPartSlot = isClosed ? .eyesClosed : .eyesOpen

                    let chosenSprite: NSImage? = {
                        if let custom = puppet.partImages[eyeSlot] { return custom }
                        if let fallbackCustom = puppet.partImages[fallbackSlot] { return fallbackCustom }
                        return nil
                    }()

                    let openSlot: PuppetPartSlot = eyeItem.isRightEye ? .rightEyeOpen : .eyesOpen
                    let openFallbackSprite: NSImage? = puppet.partImages[openSlot]
                        ?? puppet.partImages[.eyesOpen]
                    let usingSquashedOpenFallback = (isClosed && chosenSprite == nil && puppet.partEnabled[openSlot] != false && openFallbackSprite != nil)
                    let activeSprite: NSImage? = chosenSprite ?? (usingSquashedOpenFallback ? openFallbackSprite : nil)

                    let mirrorLeftToRight: Bool = {
                        guard eyeItem.isRightEye else { return false }
                        if chosenSprite != nil {
                            return (puppet.partImages[eyeSlot] == nil && puppet.partImages[fallbackSlot] != nil)
                        } else if usingSquashedOpenFallback {
                            return (puppet.partImages[.rightEyeOpen] == nil && puppet.partImages[.eyesOpen] != nil)
                        }
                        return false
                    }()

                    let slotEnabled = (puppet.partEnabled[eyeSlot] != false) || (usingSquashedOpenFallback && puppet.partEnabled[openSlot] != false)
                    if slotEnabled, let eyeSprite = activeSprite {
                        let baseFactor: CGFloat = 0.195
                        let widthSlot: PuppetPartSlot = usingSquashedOpenFallback ? openSlot : eyeSlot
                        let mirrorSourceSlot: PuppetPartSlot = usingSquashedOpenFallback ? .eyesOpen : fallbackSlot
                        let eXf = resolvedMirrorTransform(slot: widthSlot, fallbackSlot: mirrorSourceSlot, needsMirror: mirrorLeftToRight)

                        let imgAspect: CGFloat = eyeSprite.size.height / max(1.0, eyeSprite.size.width)
                        let unwarpedW: CGFloat = headW * baseFactor * CGFloat(puppet.eyeSpriteScale) * eXf.width
                        let unwarpedH: CGFloat = headW * baseFactor * CGFloat(puppet.eyeSpriteScale) * imgAspect * eXf.height
                        let baseEyeW: CGFloat = unwarpedW * eyeTurnPerspective
                        let baseEyeH: CGFloat = unwarpedH
                        let squashY: CGFloat = {
                            if usingSquashedOpenFallback { return 0.14 }
                            guard puppet.eyeAnimationMode == .hybridSpriteAndTween else { return 1.0 }
                            if isClosed { return 1.0 }
                            let t = CGFloat(min(1.0, eyeItem.blink / max(0.1, threshold)))
                            return max(0.35, 1.0 - t * 0.55)
                        }()

                        var eyeCtx = headCtx
                        eyeCtx.translateBy(x: eyePt.x, y: eyePt.y)
                        eyeCtx.rotate(by: .degrees(eXf.rotDeg))
                        let finalFlipX: CGFloat = (mirrorLeftToRight ? -1.0 : 1.0) * (eXf.flipH ? -1.0 : 1.0)
                        let finalFlipY: CGFloat = eXf.flipV ? -1.0 : 1.0
                        eyeCtx.scaleBy(x: finalFlipX, y: finalFlipY)
                        let drawH = baseEyeH * squashY
                        eyeCtx.draw(Image(nsImage: eyeSprite), in: CGRect(x: -baseEyeW * 0.5, y: -drawH * 0.5, width: baseEyeW, height: drawH))
                        if usingSquashedOpenFallback {
                            var lidLine = Path()
                            lidLine.move(to: CGPoint(x: -baseEyeW * 0.42, y: 0))
                            lidLine.addQuadCurve(
                                to: CGPoint(x: baseEyeW * 0.42, y: 0),
                                control: CGPoint(x: 0, y: max(2.5, baseEyeH * 0.14))
                            )
                            eyeCtx.stroke(lidLine, with: .color(.black.opacity(0.88)), lineWidth: max(2.0, headW * 0.012))
                        }
                    }

                case .autoSquashSingleImage:
                    if eyeItem.blink > 0.15 {
                        let lidW: CGFloat = headW * 0.15 * CGFloat(puppet.eyeSpriteScale) * eyeTurnPerspective
                        let lidH: CGFloat = headH * 0.09 * CGFloat(min(1.0, eyeItem.blink)) * CGFloat(puppet.eyeSpriteScale)
                        let lidRect = CGRect(x: eyePt.x - lidW * 0.5, y: eyePt.y - lidH * 0.5, width: lidW, height: lidH)
                        headCtx.fill(Path(ellipseIn: lidRect), with: .color(Color(red: 0.88, green: 0.72, blue: 0.60)))
                        var lash = Path()
                        lash.move(to: CGPoint(x: lidRect.minX + 4, y: eyePt.y))
                        lash.addQuadCurve(to: CGPoint(x: lidRect.maxX - 4, y: eyePt.y), control: CGPoint(x: eyePt.x, y: eyePt.y + lidH * 0.35))
                        headCtx.stroke(lash, with: .color(.black.opacity(0.85)), lineWidth: 3.0)
                    }
                }
            }

            // Brows Layer
            let lBrowImg = puppet.partImages[.browsOverlay]
            let rBrowImg = puppet.partImages[.rightBrows] ?? lBrowImg
            if let img = lBrowImg, puppet.partEnabled[.browsOverlay] != false {
                let isWideBar = (img.size.width / max(1.0, img.size.height)) > 2.2
                if isWideBar && puppet.partImages[.rightBrows] == nil {
                    let browMidUV = CGPoint(x: (lBrowUV.x + rBrowUV.x) * 0.5, y: browY)
                    let browPt = featurePosition(uv: browMidUV, depthMultiplier: 1.05)
                    let bw: CGFloat = headW * 0.52 * puppet.partWidth(for: .browsOverlay)
                    let bh: CGFloat = headW * 0.52 * (img.size.height / max(1.0, img.size.width)) * puppet.partHeight(for: .browsOverlay)
                    var bCtx = headCtx
                    bCtx.translateBy(x: browPt.x, y: browPt.y)
                    bCtx.rotate(by: .degrees(puppet.partRotationDegrees(for: .browsOverlay)))
                    bCtx.draw(Image(nsImage: img), in: CGRect(x: -bw * 0.5, y: -bh * 0.5, width: bw, height: bh))
                } else {
                    let browPt = featurePosition(uv: lBrowUV, depthMultiplier: 1.05)
                    let bw: CGFloat = headW * 0.26 * puppet.partWidth(for: .browsOverlay)
                    let bh: CGFloat = headW * 0.26 * (img.size.height / max(1.0, img.size.width)) * puppet.partHeight(for: .browsOverlay)
                    var bCtx = headCtx
                    bCtx.translateBy(x: browPt.x, y: browPt.y)
                    bCtx.rotate(by: .degrees(puppet.partRotationDegrees(for: .browsOverlay)))
                    bCtx.scaleBy(
                        x: puppet.isPartFlippedH(.browsOverlay) ? -1.0 : 1.0,
                        y: puppet.isPartFlippedV(.browsOverlay) ? -1.0 : 1.0
                    )
                    bCtx.draw(Image(nsImage: img), in: CGRect(x: -bw * 0.5, y: -bh * 0.5, width: bw, height: bh))

                    if let rImg = rBrowImg, puppet.partEnabled[.rightBrows] != false {
                        let mirrorR = (puppet.partImages[.rightBrows] == nil)
                        let bXf = resolvedMirrorTransform(slot: .rightBrows, fallbackSlot: .browsOverlay, needsMirror: mirrorR)
                        let rBrowPt = featurePosition(uv: rBrowUV, depthMultiplier: 1.05)
                        let rbw: CGFloat = headW * 0.26 * bXf.width
                        let rbh: CGFloat = headW * 0.26 * (rImg.size.height / max(1.0, rImg.size.width)) * bXf.height
                        var rbCtx = headCtx
                        rbCtx.translateBy(x: rBrowPt.x, y: rBrowPt.y)
                        rbCtx.rotate(by: .degrees(bXf.rotDeg))
                        let rFlipX: CGFloat = (mirrorR ? -1.0 : 1.0) * (bXf.flipH ? -1.0 : 1.0)
                        let rFlipY: CGFloat = bXf.flipV ? -1.0 : 1.0
                        rbCtx.scaleBy(x: rFlipX, y: rFlipY)
                        rbCtx.draw(Image(nsImage: rImg), in: CGRect(x: -rbw * 0.5, y: -rbh * 0.5, width: rbw, height: rbh))
                    }
                }
            }

            // Mouth Viseme Layer (gracefully falls back to available character mouths; never pulls missing slots)
            if puppet.mouthAnimationMode != .singleImageJawWarp {
                func hasValidMouth(_ slot: PuppetPartSlot) -> Bool {
                    puppet.partEnabled[slot] == true && puppet.partImages[slot] != nil
                }
                let visemeCandidates: [PuppetPartSlot] = {
                    switch fm.viseme {
                    case .neutral: return [.mouthNeutral, .mouthSmile, .mouthAh, .mouthOh]
                    case .ah, .wideOpen: return [.mouthAh, .mouthOh, .mouthNeutral, .mouthSmile]
                    case .oh: return [.mouthOh, .mouthAh, .mouthNeutral, .mouthSmile]
                    case .smile: return [.mouthSmile, .mouthNeutral, .mouthAh, .mouthOh]
                    }
                }()
                if let activeMouthSlot = visemeCandidates.first(where: hasValidMouth),
                   let mouthImg = puppet.partImages[activeMouthSlot] {
                    let mOff = puppet.partOffset(for: activeMouthSlot)
                    let baseMouthPt = featurePosition(uv: mouthUV, depthMultiplier: 1.15)
                    let mouthPt = CGPoint(x: baseMouthPt.x + mOff.width * offsetUnit, y: baseMouthPt.y + mOff.height * offsetUnit)
                    let mAnchor = puppet.pin(in: activeMouthSlot, id: "mouthAnchor")
                    let baseScaleFactor: CGFloat = 0.29
                    let baseMW: CGFloat = headW * baseScaleFactor * CGFloat(puppet.mouthSpriteScale) * puppet.partWidth(for: activeMouthSlot)
                    let baseMH: CGFloat = (headW * baseScaleFactor * CGFloat(puppet.mouthSpriteScale)) * (mouthImg.size.height / max(1.0, mouthImg.size.width)) * puppet.partHeight(for: activeMouthSlot)
                    let tweenScaleX: CGFloat = (puppet.mouthAnimationMode == .hybridVisemesAndWarp) ? (1.0 + CGFloat(fm.mouthSmile) * 0.18 - CGFloat(fm.mouthPucker) * 0.16) : 1.0
                    let tweenScaleY: CGFloat = (puppet.mouthAnimationMode == .hybridVisemesAndWarp && fm.viseme != .neutral) ? (0.85 + CGFloat(fm.mouthOpen) * 0.45) : 1.0
                    let mw: CGFloat = baseMW * tweenScaleX
                    let mh: CGFloat = baseMH * tweenScaleY
                    var mCtx = headCtx
                    mCtx.translateBy(x: mouthPt.x, y: mouthPt.y)
                    mCtx.rotate(by: .degrees(puppet.partRotationDegrees(for: activeMouthSlot)))
                    mCtx.scaleBy(
                        x: puppet.isPartFlippedH(activeMouthSlot) ? -1.0 : 1.0,
                        y: puppet.isPartFlippedV(activeMouthSlot) ? -1.0 : 1.0
                    )
                    mCtx.draw(Image(nsImage: mouthImg), in: CGRect(x: -mw * mAnchor.x, y: -mh * (mAnchor.y - 0.05), width: mw, height: mh))
                }
            }

            // Nose Layer
            if puppet.partEnabled[.noseOverlay] == true, let noseImg = puppet.partImages[.noseOverlay] {
                let nOff = puppet.partOffset(for: .noseOverlay)
                let baseNosePt = featurePosition(uv: noseUV, depthMultiplier: 1.45)
                let nosePt = CGPoint(x: baseNosePt.x + nOff.width * offsetUnit, y: baseNosePt.y + nOff.height * offsetUnit)
                let nAnchor = puppet.pin(in: .noseOverlay, id: "noseAnchor")
                let baseNoseFactor: CGFloat = 0.145
                let refNW: CGFloat = headW * baseNoseFactor * CGFloat(puppet.noseSpriteScale)
                let nw: CGFloat = refNW * puppet.partWidth(for: .noseOverlay)
                let nh: CGFloat = refNW * (noseImg.size.height / max(1.0, noseImg.size.width)) * puppet.partHeight(for: .noseOverlay)
                var nCtx = headCtx
                nCtx.translateBy(x: nosePt.x, y: nosePt.y)
                nCtx.rotate(by: .degrees(puppet.partRotationDegrees(for: .noseOverlay)))
                nCtx.scaleBy(
                    x: puppet.isPartFlippedH(.noseOverlay) ? -1.0 : 1.0,
                    y: puppet.isPartFlippedV(.noseOverlay) ? -1.0 : 1.0
                )
                nCtx.draw(Image(nsImage: noseImg), in: CGRect(x: -nw * nAnchor.x, y: -nh * nAnchor.y, width: nw, height: nh))
            }

            if puppet.showPinsOnStage, let headPins = puppet.pinsBySlot[.head] {
                for pin in headPins {
                    let depth: CGFloat = (pin.id == "noseCenter") ? 1.45 : ((pin.id == "neckPivot") ? 0.0 : 1.0)
                    let pt = featurePosition(uv: pin.point, depthMultiplier: depth)
                    let pinRect = CGRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9)
                    headCtx.fill(Path(ellipseIn: pinRect), with: .color(.teal))
                    headCtx.stroke(Path(ellipseIn: pinRect), with: .color(.black), lineWidth: 1.5)
                }
            }
        }
    }

    private func buildLegJointTarget(
        hipStage: CGPoint,
        groundedAnkleStage: CGPoint,
        thighLen: CGFloat,
        shinLen: CGFloat,
        isRightSide: Bool,
        isMirrored: Bool,
        posePt: (_ idx: Int, _ requireFresh: Bool) -> CGPoint?
    ) -> (rawKnee: CGPoint, rawAnkle: CGPoint) {
        let sideSign: CGFloat = isRightSide ? 1.0 : -1.0

        // Solve 2-Bone Knee Bend IK to keep the ankle planted on the ground line!
        func solveGroundedKnee(to targetAnkle: CGPoint) -> (CGPoint, CGPoint) {
            let dx = targetAnkle.x - hipStage.x
            let dy = targetAnkle.y - hipStage.y
            let rawDist = max(1.0, hypot(dx, dy))
            let maxReach = (thighLen + shinLen) * 0.992
            let minReach = abs(thighLen - shinLen) + 4.0
            let d = max(minReach, min(maxReach, rawDist))
            let clampedAnkle = (rawDist > maxReach)
                ? CGPoint(x: hipStage.x + (dx / rawDist) * maxReach, y: hipStage.y + (dy / rawDist) * maxReach)
                : targetAnkle

            let baseAng = atan2(clampedAnkle.y - hipStage.y, clampedAnkle.x - hipStage.x)
            let cosA = max(-1.0, min(1.0, (thighLen * thighLen + d * d - shinLen * shinLen) / max(0.0001, 2.0 * thighLen * d)))
            let bend = CGFloat(acos(Double(cosA)))

            let pPlus = CGPoint(x: hipStage.x + cos(baseAng + bend) * thighLen, y: hipStage.y + sin(baseAng + bend) * thighLen)
            let pMinus = CGPoint(x: hipStage.x + cos(baseAng - bend) * thighLen, y: hipStage.y + sin(baseAng - bend) * thighLen)
            // Natural outward knee bend away from midline with smooth C1 Hermite transition
            let chX = pPlus.x - pMinus.x
            let chY = pPlus.y - pMinus.y
            let chLen = hypot(chX, chY)
            let kLen = hypot(CGFloat(1.0), CGFloat(0.15))
            let s = chLen > 0.0001 ? (chX * (sideSign / kLen) + chY * (0.15 / kLen)) / chLen : 1.0
            let u = max(0.0, min(1.0, (s + 0.35) / 0.70))
            let wPlus = u * u * (3.0 - 2.0 * u)
            let chosenKnee = CGPoint(x: pMinus.x + chX * wPlus, y: pMinus.y + chY * wPlus)

            let aDx = clampedAnkle.x - chosenKnee.x
            let aDy = clampedAnkle.y - chosenKnee.y
            let aDist = max(1.0, hypot(aDx, aDy))
            let clampedShin = min(aDist, shinLen)
            let exactAnkle = CGPoint(x: chosenKnee.x + (aDx / aDist) * clampedShin, y: chosenKnee.y + (aDy / aDist) * clampedShin)
            return (chosenKnee, exactAnkle)
        }

        // Match screen-left vs screen-right leg directly by screen X (immune to mirror/unmirrored confusion)
        let useLeftLandmarks: Bool = {
            if let h23 = posePt(23, false), let h24 = posePt(24, false), abs(h23.x - h24.x) > 4.0 {
                let leftOnScreenIs23 = (h23.x <= h24.x)
                return isRightSide ? !leftOnScreenIs23 : leftOnScreenIs23
            }
            return isMirrored ? !isRightSide : isRightSide
        }()
        let hipIdx = useLeftLandmarks ? 23 : 24
        let kneeIdx = useLeftLandmarks ? 25 : 26
        let ankleIdx = useLeftLandmarks ? 27 : 28

        if let pHip = posePt(hipIdx, false), let pKnee = posePt(kneeIdx, true), hypot(pKnee.x - pHip.x, pKnee.y - pHip.y) > 8.0 {
            let a1: CGFloat = atan2(pKnee.y - pHip.y, pKnee.x - pHip.x)
            let knee = CGPoint(x: hipStage.x + cos(a1) * thighLen, y: hipStage.y + sin(a1) * thighLen)
            if let pAnkle = posePt(ankleIdx, true), hypot(pAnkle.x - pKnee.x, pAnkle.y - pKnee.y) > 8.0 {
                let a2: CGFloat = atan2(pAnkle.y - pKnee.y, pAnkle.x - pKnee.x)
                let rawTrackedAnkle = CGPoint(x: knee.x + cos(a2) * shinLen, y: knee.y + sin(a2) * shinLen)
                // Lift freely above the floor; only clamp if tracked ankle pushes below the stage floor
                if rawTrackedAnkle.y <= groundedAnkleStage.y + 4.0 {
                    return (knee, rawTrackedAnkle)
                }
                return solveGroundedKnee(to: CGPoint(x: rawTrackedAnkle.x, y: groundedAnkleStage.y))
            } else if knee.y < hipStage.y + thighLen * 0.72 {
                // High knee lift even if ankle is off-camera: hang shin naturally below the raised knee
                let hangAnkle = CGPoint(x: knee.x + sideSign * shinLen * 0.08, y: min(groundedAnkleStage.y, knee.y + shinLen))
                return (knee, hangAnkle)
            }
        }

        return solveGroundedKnee(to: groundedAnkleStage)
    }

    private func computeActiveStageLayout(in size: CGSize, frame activeFrame: TrackedFrame, time: TimeInterval) -> StageLayoutResult {
        if anim.sourceMode == .live {
            return computeStageLayout(in: size, frame: activeFrame, time: time)
        }
        let curT = playheadClock.time
        let timelinePose = anim.activeClip.evaluate(at: curT)
        if anim.sourceMode == .overdub {
            let livePose = PoseExtractor.extract(from: activeFrame, calibration: calibrationBaseline, rig: puppet).pose
            let blended = PuppetPose.blend(live: livePose, timeline: timelinePose, armedGroups: anim.activeClip.armedGroupSet)
            return computePoseStageLayout(in: size, pose: blended, time: curT)
        }
        return computePoseStageLayout(in: size, pose: timelinePose, time: curT)
    }

    /// Renders a canonical, rig-relative `PuppetPose` (from Animation Timeline evaluation or Overdub blend)
    /// using the exact same 2-bone IK solvers, additive sub-part FK chain, and 24-strip face warp as Live mode.
    private func computePoseStageLayout(in size: CGSize, pose: PuppetPose, time: TimeInterval) -> StageLayoutResult {
        var fm = FaceMetrics()
        fm.present = pose.headPresent
        fm.headX = Float(pose.headX)
        fm.headY = Float(pose.headY)
        fm.headScale = Float(pose.rootScale)
        fm.roll = Float(pose.headRoll)
        fm.yaw = Float(pose.headYaw)
        fm.pitch = Float(pose.headPitch)
        fm.mouthOpen = Float(pose.mouthOpen)
        fm.mouthSmile = Float(pose.mouthSmile)
        fm.mouthPucker = Float(pose.mouthPucker)
        fm.browRaise = Float(pose.browRaise)
        fm.browFurrow = Float(pose.browFurrow)
        fm.eyeBlinkL = Float(pose.blinkL)
        fm.eyeBlinkR = Float(pose.blinkR)
        fm.viseme = pose.viseme

        let charScale: CGFloat = CGFloat(puppet.characterScale)
        let moveX: CGFloat = CGFloat(pose.rootX) * CGFloat(puppet.headMoveAmount) * (size.width * 0.16)
        let moveY: CGFloat = CGFloat(pose.rootY) * CGFloat(puppet.headMoveAmount) * (size.height * 0.14)
        let rawScaleDelta: CGFloat = 1.0 + (CGFloat(pose.rootScale) - 1.0) * CGFloat(puppet.headScaleAmount)
        let clampedScale: CGFloat = max(0.65, min(1.55, rawScaleDelta))
        let offsetUnit: CGFloat = partOffsetUnit(in: size, scaleDelta: clampedScale)

        let rollAngle: CGFloat = CGFloat(pose.headRoll) * CGFloat(puppet.headTiltAmount)
        let headTurn: CGFloat = CGFloat(pose.headYaw) * CGFloat(puppet.headTurnParallax)
        let headNod: CGFloat = CGFloat(pose.headPitch) * CGFloat(puppet.headTurnParallax)
        let bodyTurn: CGFloat = max(-2.2, min(2.2, CGFloat(pose.bodyTurn) * CGFloat(puppet.bodyTurnAmount)))
        let bodyPitch: CGFloat = max(-1.6, min(1.6, CGFloat(pose.headPitch) * CGFloat(puppet.bodyTurnAmount)))
        let torsoRoll: CGFloat = CGFloat(pose.torsoRoll)

        let baseCenterY: CGFloat = puppet.showFullBodyLegs ? 0.36 : 0.62
        let liveMoveX: CGFloat = livePuppetDrag.width / max(0.25, zoomScale)
        let liveMoveY: CGFloat = livePuppetDrag.height / max(0.25, zoomScale)
        let torsoHeightFactor: CGFloat = 0.90
        let legLenMult: CGFloat = CGFloat(puppet.legLengthScale)
        let legThickMult: CGFloat = CGFloat(puppet.legThicknessScale)
        let armLenMult: CGFloat = CGFloat(puppet.armLengthScale)
        let armThickMult: CGFloat = CGFloat(puppet.armThicknessScale)

        let neckMountUV = puppet.pin(in: .torso, id: "neckMount")
        let lShoulderUV = puppet.pin(in: .torso, id: "leftShoulder")
        let rShoulderUV = puppet.pin(in: .torso, id: "rightShoulder")
        let waistUV = puppet.pin(in: .torso, id: "waistPivot")

        let neutralRefHeadH: CGFloat = size.height * charScale * 0.92
        let neutralRefTorsoH: CGFloat = neutralRefHeadH * torsoHeightFactor
        let neutralTorsoH: CGFloat = neutralRefTorsoH * puppet.partHeight(for: .torso)
        let neutralNeckToHipY: CGFloat = {
            if puppet.partEnabled[.pelvis] == true {
                let waistDy = (waistUV.y - neckMountUV.y) * neutralTorsoH
                let pelvisH0 = neutralRefTorsoH * 0.44 * puppet.partHeight(for: .pelvis)
                let wJointUV = puppet.pin(in: .pelvis, id: "waistJoint")
                let lhUV = puppet.pin(in: .pelvis, id: "leftHip")
                let rhUV = puppet.pin(in: .pelvis, id: "rightHip")
                return waistDy + (((lhUV.y + rhUV.y) * 0.5) - wJointUV.y) * pelvisH0
            } else {
                let lhY = puppet.pinsBySlot[.torso]?.first(where: { $0.id == "leftHip" })?.point.y ?? 0.88
                let rhY = puppet.pinsBySlot[.torso]?.first(where: { $0.id == "rightHip" })?.point.y ?? 0.88
                return (((lhY + rhY) * 0.5) - neckMountUV.y) * neutralTorsoH
            }
        }()
        let avgThighHScale = (puppet.partHeight(for: .leftThigh) + puppet.partHeight(for: .rightThigh)) * 0.5
        let avgShinHScale = (puppet.partHeight(for: .leftShin) + puppet.partHeight(for: .rightShin)) * 0.5
        let neutralLegDrop: CGFloat = neutralRefTorsoH * 0.50 * legLenMult * (avgThighHScale * 0.975 + avgShinHScale * 0.965)
        let neutralNeckToAnkle: CGFloat = max(20.0, neutralNeckToHipY + neutralLegDrop)
        let groundAnkleY: CGFloat = size.height * baseCenterY + puppet.stagePuppetOffset.height + liveMoveY + neutralNeckToAnkle

        let resolvedMoveY: CGFloat = puppet.showFullBodyLegs
            ? max(-size.height * 0.72, min(neutralLegDrop * clampedScale * 0.58, moveY))
            : moveY
        let resolvedNeckStageY: CGFloat = {
            if puppet.showFullBodyLegs {
                let standingNeckY = groundAnkleY - neutralNeckToAnkle * clampedScale
                return standingNeckY + resolvedMoveY
            } else {
                return size.height * baseCenterY + puppet.stagePuppetOffset.height + liveMoveY + moveY
            }
        }()

        let baseStageOriginX: CGFloat = size.width * 0.50 + puppet.stagePuppetOffset.width + liveMoveX
        let baseNeckStage = CGPoint(x: baseStageOriginX + moveX, y: resolvedNeckStageY)

        let refHeadH: CGFloat = neutralRefHeadH * clampedScale
        let headH: CGFloat = refHeadH * puppet.partHeight(for: .head)
        let torsoImg = puppet.partImages[.torso]
        let torsoAspect: CGFloat = (torsoImg?.size.width ?? 512.0) / max(1.0, torsoImg?.size.height ?? 440.0)
        let refTorsoH: CGFloat = refHeadH * torsoHeightFactor
        let torsoPerspectiveScaleY: CGFloat = max(0.88, min(1.0, 1.0 - abs(bodyPitch) * 0.06))
        let torsoH: CGFloat = refTorsoH * torsoPerspectiveScaleY * puppet.partHeight(for: .torso)
        let torsoPerspectiveScaleX: CGFloat = max(0.66, min(1.0, 1.0 - abs(bodyTurn) * 0.16))
        let torsoW: CGFloat = torsoH * torsoAspect * torsoPerspectiveScaleX * puppet.partWidth(for: .torso)

        let followMove: Bool = puppet.followChildrenOnMove
        let followRotate: Bool = puppet.followChildrenOnRotate
        func rotateStageVec(_ v: CGPoint, by angle: CGFloat) -> CGPoint {
            let c: CGFloat = cos(angle)
            let s: CGFloat = sin(angle)
            return CGPoint(x: v.x * c - v.y * s, y: v.x * s + v.y * c)
        }

        let torsoOv = pose.override(for: .torso)
        let torsoRawOff = puppet.partOffset(for: .torso)
        let torsoTotalOff = CGSize(width: torsoRawOff.width + CGFloat(torsoOv.offsetX), height: torsoRawOff.height + CGFloat(torsoOv.offsetY))
        let torsoChainMove = followMove
            ? CGSize(width: torsoTotalOff.width * offsetUnit, height: torsoTotalOff.height * offsetUnit)
            : .zero
        let torsoManualRotRad: CGFloat = CGFloat((puppet.partRotationDegrees(for: .torso) + torsoOv.rotationDeg) * .pi / 180.0)
        let torsoChainRotRad: CGFloat = followRotate ? torsoManualRotRad : 0.0
        let chainNeckStage = CGPoint(x: baseNeckStage.x + torsoChainMove.width, y: baseNeckStage.y + torsoChainMove.height)
        let chainTorsoRoll: CGFloat = torsoRoll + torsoChainRotRad

        func torsoUVToStage(_ uv: CGPoint, depthFactor: CGFloat = 0.0) -> CGPoint {
            let dxCenter: CGFloat = uv.x - 0.5
            let turnSign: CGFloat = bodyTurn >= 0 ? 1.0 : -1.0
            let cylShiftX: CGFloat = bodyTurn * torsoW * 0.13 * depthFactor
            let farEdgeTuck: CGFloat = -turnSign * abs(dxCenter) * abs(bodyTurn) * torsoW * 0.10 * abs(depthFactor)
            let pitchTiltY: CGFloat = -dxCenter * bodyPitch * torsoH * 0.08 * depthFactor
            let localX: CGFloat = (uv.x - neckMountUV.x) * torsoW + cylShiftX + farEdgeTuck
            let localY: CGFloat = (uv.y - neckMountUV.y) * torsoH + pitchTiltY
            let cosA: CGFloat = cos(chainTorsoRoll)
            let sinA: CGFloat = sin(chainTorsoRoll)
            return CGPoint(
                x: chainNeckStage.x + localX * cosA - localY * sinA,
                y: chainNeckStage.y + localX * sinA + localY * cosA
            )
        }

        let leftShoulderStage = torsoUVToStage(lShoulderUV, depthFactor: 0.9)
        let rightShoulderStage = torsoUVToStage(rShoulderUV, depthFactor: 0.9)
        let waistStage = torsoUVToStage(waistUV, depthFactor: -0.55)

        var partsBySlot: [PuppetPartSlot: PlacedStagePart] = [:]
        var stagePins: [(point: CGPoint, color: Color)] = []

        if let torsoPart = buildTorsoPart(
            baseNeckStage: baseNeckStage,
            neckMountUV: neckMountUV,
            torsoW: torsoW,
            torsoH: torsoH,
            torsoRoll: torsoRoll,
            offsetUnit: offsetUnit,
            extraOffset: CGSize(width: torsoOv.offsetX, height: torsoOv.offsetY),
            extraRotDeg: torsoOv.rotationDeg
        ) {
            partsBySlot[.torso] = torsoPart
            stagePins.append((chainNeckStage, .yellow))
            stagePins.append((leftShoulderStage, .orange))
            stagePins.append((rightShoulderStage, .orange))
            stagePins.append((waistStage, .orange))
        }

        let headOv = pose.override(for: .head)
        if let headPart = buildHeadPart(
            baseNeckStage: chainNeckStage,
            headH: headH,
            fm: fm,
            headTurn: headTurn,
            headNod: headNod,
            rollAngle: rollAngle + torsoChainRotRad,
            offsetUnit: offsetUnit,
            time: time,
            extraOffset: CGSize(width: headOv.offsetX, height: headOv.offsetY),
            extraRotDeg: headOv.rotationDeg,
            allowAutoBlink: pose.applyAutoBlink
        ) {
            partsBySlot[.head] = headPart
        }

        let tailOv = pose.override(for: .tail)
        if let tailRes = buildTailPart(
            waistStage: waistStage,
            refTorsoH: refTorsoH,
            torsoW: torsoW,
            bodyTurn: bodyTurn,
            torsoRoll: chainTorsoRoll,
            offsetUnit: offsetUnit,
            time: time,
            extraOffset: CGSize(width: tailOv.offsetX, height: tailOv.offsetY),
            extraSwayRad: CGFloat(pose.tailSway),
            allowIdleMotion: pose.applyIdleMotion
        ) {
            partsBySlot[.tail] = tailRes.part
            stagePins.append((tailRes.attachPoint, .mint))
        }

        let pelvisOv = pose.override(for: .pelvis)
        if let pelvisPart = buildPelvisPart(
            waistStage: waistStage,
            refTorsoH: refTorsoH,
            torsoPerspectiveScaleX: torsoPerspectiveScaleX,
            torsoRoll: torsoRoll,
            parentChainRotRad: torsoChainRotRad,
            offsetUnit: offsetUnit,
            extraOffset: CGSize(width: pelvisOv.offsetX, height: pelvisOv.offsetY),
            extraRotDeg: pelvisOv.rotationDeg
        ) {
            partsBySlot[.pelvis] = pelvisPart
        }

        // Legs & Feet (2-Bone IK from LegPose + Additive FK Sub-Part Overrides)
        var outLeftGroundedAnkle = CGPoint(x: baseStageOriginX - 40, y: groundAnkleY)
        var outRightGroundedAnkle = CGPoint(x: baseStageOriginX + 40, y: groundAnkleY)
        var outLeftAnkle = outLeftGroundedAnkle
        var outRightAnkle = outRightGroundedAnkle
        var outLeftLegSpan: CGFloat = refTorsoH
        var outRightLegSpan: CGFloat = refTorsoH

        if puppet.showFullBodyLegs {
            let pelvisRoll: CGFloat = torsoRoll * 0.5
            let pelvisRawOff = puppet.partOffset(for: .pelvis)
            let pelvisTotalOff = CGSize(width: pelvisRawOff.width + CGFloat(pelvisOv.offsetX), height: pelvisRawOff.height + CGFloat(pelvisOv.offsetY))
            let pelvisChainMove: CGSize = (puppet.partEnabled[.pelvis] == true && followMove)
                ? CGSize(width: pelvisTotalOff.width * offsetUnit, height: pelvisTotalOff.height * offsetUnit)
                : .zero
            let pelvisManualRotRad: CGFloat = (puppet.partEnabled[.pelvis] == true)
                ? CGFloat((puppet.partRotationDegrees(for: .pelvis) + pelvisOv.rotationDeg) * .pi / 180.0)
                : 0.0
            let pelvisChainRotRad: CGFloat = followRotate ? pelvisManualRotRad : 0.0
            let parentLegRotRad: CGFloat = torsoChainRotRad + pelvisChainRotRad

            let refPelvisH: CGFloat = refTorsoH * 0.44 * puppet.partHeight(for: .pelvis)
            let pelvisImg = puppet.partImages[.pelvis]
            let pelvisAspect: CGFloat = (pelvisImg?.size.width ?? 360.0) / max(1.0, pelvisImg?.size.height ?? 180.0)
            let pelvisW: CGFloat = refPelvisH * pelvisAspect * torsoPerspectiveScaleX * puppet.partWidth(for: .pelvis)
            let waistJointUV = puppet.pin(in: .pelvis, id: "waistJoint")
            let lHipUV = puppet.pin(in: .pelvis, id: "leftHip")
            let rHipUV = puppet.pin(in: .pelvis, id: "rightHip")

            func pelvisUVToStage(_ uv: CGPoint) -> CGPoint {
                if puppet.partEnabled[.pelvis] != true {
                    let hipPinId = (uv.x < 0.5) ? "leftHip" : "rightHip"
                    if let torsoHipPin = puppet.pinsBySlot[.torso]?.first(where: { $0.id == hipPinId }) {
                        return torsoUVToStage(torsoHipPin.point, depthFactor: 0.4)
                    }
                    return torsoUVToStage(CGPoint(x: uv.x < 0.5 ? 0.34 : 0.66, y: 0.88), depthFactor: 0.4)
                }
                let lx: CGFloat = (uv.x - waistJointUV.x) * pelvisW
                let ly: CGFloat = (uv.y - waistJointUV.y) * refPelvisH
                let effRoll: CGFloat = pelvisRoll + parentLegRotRad
                let c: CGFloat = cos(effRoll)
                let s: CGFloat = sin(effRoll)
                return CGPoint(
                    x: waistStage.x + pelvisChainMove.width + lx * c - ly * s,
                    y: waistStage.y + pelvisChainMove.height + lx * s + ly * c
                )
            }

            let leftHipStage = pelvisUVToStage(lHipUV)
            let rightHipStage = pelvisUVToStage(rHipUV)
            let baseThighLen: CGFloat = refTorsoH * 0.50
            let baseShinLen: CGFloat = refTorsoH * 0.50

            let legSides: [(isRight: Bool, hipStage: CGPoint, legPose: LegPose, thighSlot: PuppetPartSlot, shinSlot: PuppetPartSlot, footSlot: PuppetPartSlot)] = [
                (true, rightHipStage, pose.rightLeg, .rightThigh, .rightShin, .rightFoot),
                (false, leftHipStage, pose.leftLeg, .leftThigh, .leftShin, .leftFoot)
            ]

            for side in legSides {
                let hasShin = (puppet.partEnabled[side.shinSlot] != false && (puppet.partImages[side.shinSlot] != nil || puppet.partImages[.leftShin] != nil))
                let thighLen = baseThighLen * legLenMult * puppet.partHeight(for: side.thighSlot)
                let shinLen = baseShinLen * legLenMult * puppet.partHeight(for: side.shinSlot)
                let legSpan = max(20.0, thighLen + shinLen)
                let sideSign: CGFloat = side.isRight ? 1.0 : -1.0

                let restHipOffsetX: CGFloat = {
                    if puppet.partEnabled[.pelvis] == true {
                        let hipUV = side.isRight ? rHipUV : lHipUV
                        return (waistUV.x - neckMountUV.x) * torsoW + (hipUV.x - waistJointUV.x) * pelvisW
                    } else {
                        let hipPinId = side.isRight ? "rightHip" : "leftHip"
                        let hx = puppet.pinsBySlot[.torso]?.first(where: { $0.id == hipPinId })?.point.x ?? (side.isRight ? 0.66 : 0.34)
                        return (hx - neckMountUV.x) * torsoW
                    }
                }()
                let totalHorizMoveX = torsoChainMove.width + pelvisChainMove.width + moveX
                let maxPlantedStrideX = (thighLen + shinLen) * 0.32
                let strideU = max(0.0, min(1.0, (abs(totalHorizMoveX) - maxPlantedStrideX * 0.7) / max(1.0, maxPlantedStrideX * 0.8)))
                let strideFollow = strideU * strideU * (3.0 - 2.0 * strideU)
                let groundedAnkleStage: CGPoint = puppet.pinFeetToGround
                    ? CGPoint(
                        x: baseStageOriginX + totalHorizMoveX * strideFollow + restHipOffsetX + sideSign * thighLen * 0.08,
                        y: groundAnkleY
                    )
                    : CGPoint(
                        x: baseStageOriginX + totalHorizMoveX + restHipOffsetX + sideSign * thighLen * 0.08,
                        y: groundAnkleY + torsoChainMove.height + pelvisChainMove.height + resolvedMoveY
                    )

                // Apply normalized LegPose IK delta relative to grounded ankle
                let rawTargetAnkleY = groundedAnkleStage.y + CGFloat(side.legPose.ikY) * legSpan
                let targetAnkle = CGPoint(
                    x: groundedAnkleStage.x + CGFloat(side.legPose.ikX) * legSpan,
                    y: puppet.pinFeetToGround ? min(groundedAnkleStage.y + 4.0, rawTargetAnkleY) : rawTargetAnkleY
                )

                // Solve 2-Bone Knee Bend IK respecting kneePole
                let dx = targetAnkle.x - side.hipStage.x
                let dy = targetAnkle.y - side.hipStage.y
                let rawDist = max(1.0, hypot(dx, dy))
                let maxReach = (thighLen + shinLen) * 0.992
                let minReach = abs(thighLen - shinLen) + 4.0
                let d = max(minReach, min(maxReach, rawDist))
                let clampedAnkle = (rawDist > maxReach)
                    ? CGPoint(x: side.hipStage.x + (dx / rawDist) * maxReach, y: side.hipStage.y + (dy / rawDist) * maxReach)
                    : targetAnkle
                let baseAng = atan2(clampedAnkle.y - side.hipStage.y, clampedAnkle.x - side.hipStage.x)
                let cosA = max(-1.0, min(1.0, (thighLen * thighLen + d * d - shinLen * shinLen) / max(0.0001, 2.0 * thighLen * d)))
                let bend = CGFloat(acos(Double(cosA)))
                let pPlus = CGPoint(x: side.hipStage.x + cos(baseAng + bend) * thighLen, y: side.hipStage.y + sin(baseAng + bend) * thighLen)
                let pMinus = CGPoint(x: side.hipStage.x + cos(baseAng - bend) * thighLen, y: side.hipStage.y + sin(baseAng - bend) * thighLen)
                let poleSign: CGFloat = side.legPose.kneePole >= 0 ? sideSign : -sideSign
                let chX = pPlus.x - pMinus.x
                let chY = pPlus.y - pMinus.y
                let chLen = hypot(chX, chY)
                let kLen = hypot(CGFloat(1.0), CGFloat(0.15))
                let s = chLen > 0.0001 ? (chX * (poleSign / kLen) + chY * (0.15 / kLen)) / chLen : 1.0
                let u = max(0.0, min(1.0, (s + 0.35) / 0.70))
                let wPlus = u * u * (3.0 - 2.0 * u)
                let rawKnee = CGPoint(x: pMinus.x + chX * wPlus, y: pMinus.y + chY * wPlus)
                let aDx = clampedAnkle.x - rawKnee.x
                let aDy = clampedAnkle.y - rawKnee.y
                let aDist = max(1.0, hypot(aDx, aDy))
                let clampedShin = min(aDist, shinLen)
                let rawAnkle = CGPoint(x: rawKnee.x + (aDx / aDist) * clampedShin, y: rawKnee.y + (aDy / aDist) * clampedShin)

                // Additive FK sub-part overrides
                let thighOv = pose.override(for: side.thighSlot)
                let shinOv = pose.override(for: side.shinSlot)
                let footOv = pose.override(for: side.footSlot)

                let rawThighVec = CGPoint(x: rawKnee.x - side.hipStage.x, y: rawKnee.y - side.hipStage.y)
                let rawShinVec = CGPoint(x: rawAnkle.x - rawKnee.x, y: rawAnkle.y - rawKnee.y)

                let thighRotRad = CGFloat((puppet.partRotationDegrees(for: side.thighSlot) + thighOv.rotationDeg) * .pi / 180.0)
                let thighChainRot = followRotate ? thighRotRad : 0.0
                let thighLocalRot = followRotate ? 0.0 : thighRotRad
                let thighRawOff = puppet.partOffset(for: side.thighSlot)
                let thighOffStage = CGSize(
                    width: (thighRawOff.width + CGFloat(thighOv.offsetX)) * offsetUnit,
                    height: (thighRawOff.height + CGFloat(thighOv.offsetY)) * offsetUnit
                )

                let thighVecRot = rotateStageVec(rawThighVec, by: parentLegRotRad + thighChainRot)
                let thighStart = CGPoint(x: side.hipStage.x + thighOffStage.width, y: side.hipStage.y + thighOffStage.height)
                let thighEnd = CGPoint(x: thighStart.x + thighVecRot.x, y: thighStart.y + thighVecRot.y)
                let kneeForChild = followMove ? thighEnd : CGPoint(x: side.hipStage.x + thighVecRot.x, y: side.hipStage.y + thighVecRot.y)

                let shinRotRad = CGFloat((puppet.partRotationDegrees(for: side.shinSlot) + shinOv.rotationDeg) * .pi / 180.0)
                let shinChainRot = followRotate ? shinRotRad : 0.0
                let shinLocalRot = followRotate ? 0.0 : shinRotRad
                let shinRawOff = puppet.partOffset(for: side.shinSlot)
                let shinOffStage = CGSize(
                    width: (shinRawOff.width + CGFloat(shinOv.offsetX)) * offsetUnit,
                    height: (shinRawOff.height + CGFloat(shinOv.offsetY)) * offsetUnit
                )

                let shinVecRot = rotateStageVec(rawShinVec, by: parentLegRotRad + thighChainRot + shinChainRot)
                let shinStart = CGPoint(x: kneeForChild.x + shinOffStage.width, y: kneeForChild.y + shinOffStage.height)
                let shinEnd = CGPoint(x: shinStart.x + shinVecRot.x, y: shinStart.y + shinVecRot.y)
                let ankleForChild = followMove ? shinEnd : CGPoint(x: kneeForChild.x + shinVecRot.x, y: kneeForChild.y + shinVecRot.y)

                if let thighPart = buildLimbSegmentPart(
                    slot: side.thighSlot, startPinId: "hipJoint", endPinId: "kneeJoint",
                    from: thighStart, to: thighEnd, naturalLength: baseThighLen,
                    thicknessScale: legThickMult, localRotationRad: thighLocalRot
                ) {
                    partsBySlot[side.thighSlot] = thighPart
                }
                if hasShin {
                    stagePins.append((shinStart, .cyan))
                    stagePins.append((shinEnd, .cyan))
                    if let shinPart = buildLimbSegmentPart(
                        slot: side.shinSlot, startPinId: "kneeJoint", endPinId: "ankleJoint",
                        from: shinStart, to: shinEnd, naturalLength: baseShinLen,
                        thicknessScale: legThickMult, localRotationRad: shinLocalRot
                    ) {
                        partsBySlot[side.shinSlot] = shinPart
                    }
                }

                let ankleForFoot = hasShin ? ankleForChild : kneeForChild
                let kneeForFoot = hasShin ? shinStart : thighStart
                let footParentRotDeg = followRotate
                    ? Double((parentLegRotRad + thighChainRot + (hasShin ? shinChainRot : 0.0)) * 180.0 / .pi)
                    : 0.0
                if let footRes = buildFootPart(
                    slot: side.footSlot,
                    anklePt: ankleForFoot,
                    kneePt: kneeForFoot,
                    isRightSide: side.isRight,
                    refTorsoH: refTorsoH,
                    legThickMult: legThickMult,
                    parentManualRotDeg: footParentRotDeg,
                    offsetUnit: offsetUnit,
                    extraOffset: CGSize(width: footOv.offsetX, height: footOv.offsetY),
                    extraRotDeg: side.legPose.footTiltDeg + footOv.rotationDeg
                ) {
                    partsBySlot[side.footSlot] = footRes.part
                    stagePins.append((footRes.ankleDrawPt, .mint))
                }

                if side.isRight {
                    outRightGroundedAnkle = groundedAnkleStage
                    outRightAnkle = ankleForFoot
                    outRightLegSpan = legSpan
                } else {
                    outLeftGroundedAnkle = groundedAnkleStage
                    outLeftAnkle = ankleForFoot
                    outLeftLegSpan = legSpan
                }
            }
        }

        // Arms & Hands (Main IK from ArmPose + Additive FK Sub-Part Overrides)
        let baseUpperArmLen: CGFloat = refTorsoH * 0.52
        let baseForearmLen: CGFloat = refTorsoH * 0.50
        let reachExag: CGFloat = CGFloat(puppet.armReachExaggeration)

        var outLeftWrist = leftShoulderStage
        var outRightWrist = rightShoulderStage
        var outLeftArmSpan: CGFloat = baseUpperArmLen + baseForearmLen
        var outRightArmSpan: CGFloat = baseUpperArmLen + baseForearmLen

        let armSides: [(isLeft: Bool, shoulderStage: CGPoint, armPose: ArmPose, upperSlot: PuppetPartSlot, foreSlot: PuppetPartSlot, handSlot: PuppetPartSlot, handBackSlot: PuppetPartSlot)] = [
            (true, leftShoulderStage, pose.leftArm, .leftUpperArm, .leftForearm, .leftHand, .leftHandBack),
            (false, rightShoulderStage, pose.rightArm, .rightUpperArm, .rightForearm, .rightHand, .rightHandBack)
        ]

        for side in armSides {
            let hasForearm = (puppet.partEnabled[side.foreSlot] != false && (puppet.partImages[side.foreSlot] != nil || puppet.partImages[.leftForearm] != nil))
            let upperArmLen = baseUpperArmLen * armLenMult * puppet.partHeight(for: side.upperSlot)
            let forearmLen = baseForearmLen * armLenMult * puppet.partHeight(for: side.foreSlot)
            let baseOnePieceLen = refTorsoH * 0.94
            let onePieceLen = baseOnePieceLen * armLenMult * puppet.partHeight(for: side.upperSlot)
            let restArmSpan = max(20.0, hasForearm ? (upperArmLen + forearmLen) : onePieceLen)
            let outSign: CGFloat = side.isLeft ? -1.0 : 1.0

            let idleSway: CGFloat = pose.applyIdleMotion
                ? CGFloat(sin(time * 2.1 + (side.isLeft ? 0.0 : 1.2))) * 0.04 * CGFloat(puppet.idleMotionAmount)
                : 0.0

            let desiredWrist = CGPoint(
                x: side.shoulderStage.x + (CGFloat(side.armPose.ikX) + outSign * idleSway) * restArmSpan,
                y: side.shoulderStage.y + CGFloat(side.armPose.ikY) * restArmSpan
            )

            // Soft-IK stretch & clavicle lead
            let rawDx = desiredWrist.x - side.shoulderStage.x
            let rawDy = desiredWrist.y - side.shoulderStage.y
            let distFromBase = max(1.0, hypot(rawDx, rawDy))
            let clavicleShift: CGFloat = {
                guard side.armPose.isActive, distFromBase > restArmSpan * 0.60 else { return 0.0 }
                let maxShift = restArmSpan * (0.04 + reachExag * 0.11)
                let t = CGFloat(tanh(Double((distFromBase - restArmSpan * 0.60) / max(1.0, restArmSpan * 0.65))))
                return maxShift * t
            }()
            let effShoulder = CGPoint(
                x: side.shoulderStage.x + (rawDx / distFromBase) * clavicleShift,
                y: side.shoulderStage.y + (rawDy / distFromBase) * clavicleShift
            )

            let effDx = desiredWrist.x - effShoulder.x
            let effDy = desiredWrist.y - effShoulder.y
            let distFromShoulder = max(1.0, hypot(effDx, effDy))
            let constraintLimit: CGFloat = 0.985 - CGFloat(puppet.humanAnatomyConstraints) * 0.045
            let softStart: CGFloat = restArmSpan * 0.80
            let maxSpan: CGFloat = restArmSpan * (1.0 + reachExag * 0.65)
            let softTargetDist: CGFloat = {
                if distFromShoulder <= softStart || maxSpan <= restArmSpan {
                    return min(distFromShoulder, restArmSpan * constraintLimit)
                }
                let room = max(1.0, maxSpan - softStart)
                return softStart + room * CGFloat(tanh(Double((distFromShoulder - softStart) / room)))
            }()
            let stretchFactor = max(1.0, softTargetDist / max(1.0, restArmSpan * constraintLimit))

            let rawElbow: CGPoint
            let rawWrist: CGPoint
            if hasForearm {
                let effUpper = upperArmLen * stretchFactor
                let effFore = forearmLen * stretchFactor
                rawElbow = solveTwoBoneIKElbow(
                    shoulder: effShoulder,
                    targetWrist: desiredWrist,
                    len1: effUpper,
                    len2: effFore,
                    isLeftArm: side.isLeft,
                    poseShoulder: nil,
                    poseElbow: nil,
                    elbowPoleBias: CGFloat(side.armPose.elbowPole)
                )
                let fDx = desiredWrist.x - rawElbow.x
                let fDy = desiredWrist.y - rawElbow.y
                let fDist = max(1.0, hypot(fDx, fDy))
                let clampedFore = min(fDist, effFore)
                rawWrist = CGPoint(x: rawElbow.x + (fDx / fDist) * clampedFore, y: rawElbow.y + (fDy / fDist) * clampedFore)
            } else {
                let effOneLen = onePieceLen * stretchFactor
                let clampedLen = max(onePieceLen * 0.78, min(effOneLen, distFromShoulder))
                rawElbow = effShoulder
                rawWrist = CGPoint(x: effShoulder.x + (effDx / distFromShoulder) * clampedLen, y: effShoulder.y + (effDy / distFromShoulder) * clampedLen)
            }

            let handDepthScale = CGFloat(side.armPose.depthScale)
            let palmSign = CGFloat(side.armPose.palmFlip)
            let rawHandAngle: CGFloat = side.armPose.isActive
                ? CGFloat(side.armPose.wristAngle)
                : (atan2(rawWrist.y - (hasForearm ? rawElbow.y : effShoulder.y), rawWrist.x - (hasForearm ? rawElbow.x : effShoulder.x)) + .pi * 0.5)

            // Additive sub-part FK overrides (Upper Arm -> Forearm -> Hand)
            let upperOv = pose.override(for: side.upperSlot)
            let foreOv = pose.override(for: side.foreSlot)
            let handOv = pose.override(for: side.handSlot)

            let upperRotRad = CGFloat((puppet.partRotationDegrees(for: side.upperSlot) + upperOv.rotationDeg) * .pi / 180.0)
            let foreRotRad = CGFloat((puppet.partRotationDegrees(for: side.foreSlot) + foreOv.rotationDeg) * .pi / 180.0)
            let upperChainRotRad = followRotate ? upperRotRad : 0.0
            let upperLocalRotRad = followRotate ? 0.0 : upperRotRad
            let foreChainRotRad = followRotate ? foreRotRad : 0.0
            let foreLocalRotRad = followRotate ? 0.0 : foreRotRad

            let upperRawOff = puppet.partOffset(for: side.upperSlot)
            let upperOffStage = CGSize(
                width: (upperRawOff.width + CGFloat(upperOv.offsetX)) * offsetUnit,
                height: (upperRawOff.height + CGFloat(upperOv.offsetY)) * offsetUnit
            )
            let foreRawOff = puppet.partOffset(for: side.foreSlot)
            let foreOffStage = CGSize(
                width: (foreRawOff.width + CGFloat(foreOv.offsetX)) * offsetUnit,
                height: (foreRawOff.height + CGFloat(foreOv.offsetY)) * offsetUnit
            )

            let upperStart: CGPoint
            let upperEnd: CGPoint
            let foreStart: CGPoint
            let foreEnd: CGPoint
            let wristStage: CGPoint

            if hasForearm {
                let rawUpperVec = CGPoint(x: rawElbow.x - effShoulder.x, y: rawElbow.y - effShoulder.y)
                let upperVecRot = rotateStageVec(rawUpperVec, by: torsoChainRotRad + upperChainRotRad)
                upperStart = CGPoint(x: effShoulder.x + upperOffStage.width, y: effShoulder.y + upperOffStage.height)
                upperEnd = CGPoint(x: upperStart.x + upperVecRot.x, y: upperStart.y + upperVecRot.y)
                let elbowChildAnchor = followMove ? upperEnd : CGPoint(x: effShoulder.x + upperVecRot.x, y: effShoulder.y + upperVecRot.y)
                let rawForeVec = CGPoint(x: rawWrist.x - rawElbow.x, y: rawWrist.y - rawElbow.y)
                let foreVecRot = rotateStageVec(rawForeVec, by: torsoChainRotRad + upperChainRotRad + foreChainRotRad)
                foreStart = CGPoint(x: elbowChildAnchor.x + foreOffStage.width, y: elbowChildAnchor.y + foreOffStage.height)
                foreEnd = CGPoint(x: foreStart.x + foreVecRot.x, y: foreStart.y + foreVecRot.y)
                wristStage = followMove ? foreEnd : CGPoint(x: elbowChildAnchor.x + foreVecRot.x, y: elbowChildAnchor.y + foreVecRot.y)
                stagePins.append((foreStart, .orange))
            } else {
                let rawArmVec = CGPoint(x: rawWrist.x - effShoulder.x, y: rawWrist.y - effShoulder.y)
                let armVecRot = rotateStageVec(rawArmVec, by: torsoChainRotRad + upperChainRotRad)
                upperStart = CGPoint(x: effShoulder.x + upperOffStage.width, y: effShoulder.y + upperOffStage.height)
                upperEnd = CGPoint(x: upperStart.x + armVecRot.x, y: upperStart.y + armVecRot.y)
                foreStart = effShoulder
                foreEnd = upperEnd
                wristStage = followMove ? upperEnd : CGPoint(x: effShoulder.x + armVecRot.x, y: effShoulder.y + armVecRot.y)
            }
            stagePins.append((wristStage, .orange))

            if side.isLeft {
                outLeftWrist = wristStage
                outLeftArmSpan = restArmSpan
            } else {
                outRightWrist = wristStage
                outRightArmSpan = restArmSpan
            }

            if hasForearm {
                if let upperPart = buildLimbSegmentPart(
                    slot: side.upperSlot, startPinId: "shoulderJoint", endPinId: "elbowJoint",
                    from: upperStart, to: upperEnd, naturalLength: baseUpperArmLen,
                    thicknessScale: armThickMult, localRotationRad: upperLocalRotRad
                ) {
                    partsBySlot[side.upperSlot] = upperPart
                }
                if let forePart = buildLimbSegmentPart(
                    slot: side.foreSlot, startPinId: "elbowJoint", endPinId: "wristJoint",
                    from: foreStart, to: foreEnd, naturalLength: baseForearmLen,
                    thicknessScale: armThickMult, localRotationRad: foreLocalRotRad
                ) {
                    partsBySlot[side.foreSlot] = forePart
                }
            } else {
                if let onePart = buildLimbSegmentPart(
                    slot: side.upperSlot, startPinId: "shoulderJoint", endPinId: "elbowJoint",
                    from: upperStart, to: upperEnd, naturalLength: baseOnePieceLen,
                    thicknessScale: armThickMult * (1.0 + (handDepthScale - 1.0) * 0.35),
                    flipAcrossBone: palmSign < 0.0, localRotationRad: upperLocalRotRad
                ) {
                    partsBySlot[side.upperSlot] = onePart
                }
            }

            // Hand + Back-of-Hand
            let hasPalmDirect = (puppet.partImages[side.handSlot] != nil)
            let palmFallbackSlot: PuppetPartSlot = side.isLeft ? .rightHand : .leftHand
            let hasPalmFallback = (puppet.partImages[palmFallbackSlot] != nil)
            let backSlot = side.handBackSlot
            let backFallbackSlot: PuppetPartSlot = side.isLeft ? .rightHandBack : .leftHandBack
            let hasBackDirect = (puppet.partEnabled[backSlot] != false && puppet.partImages[backSlot] != nil)
            let hasBackFallback = (puppet.partEnabled[backSlot] != false && puppet.partImages[backFallbackSlot] != nil)
            let hasAnyBackGraphic = hasBackDirect || hasBackFallback
            let isEditingBackSlot = allowPartEditing && (puppet.selectedSlot == backSlot)
            let useBackGraphic = hasAnyBackGraphic && (isEditingBackSlot || (puppet.dynamicPalmFlip && palmSign < -0.06))
            let hasAnyHand = (puppet.partEnabled[side.handSlot] != false) && (useBackGraphic || hasPalmDirect || hasPalmFallback)

            if hasAnyHand {
                let activeHandSlot: PuppetPartSlot = useBackGraphic
                    ? (hasBackDirect ? backSlot : backFallbackSlot)
                    : (hasPalmDirect ? side.handSlot : palmFallbackSlot)
                let transformOwnerSlot: PuppetPartSlot = useBackGraphic ? backSlot : side.handSlot
                let transformFallbackSlot: PuppetPartSlot = useBackGraphic ? backFallbackSlot : palmFallbackSlot
                let needsHandMirror: Bool = useBackGraphic ? (!hasBackDirect && hasBackFallback) : (!hasPalmDirect && hasPalmFallback)

                if let handImg = puppet.partImages[activeHandSlot] {
                    let wristUV = puppet.pin(in: activeHandSlot, id: "wristPivot")
                    let knuckleUV = puppet.pin(in: activeHandSlot, id: "middleKnuckle")
                    let handAspect = handImg.size.width / max(1.0, handImg.size.height)
                    let baseHandH = size.height * CGFloat(puppet.handScale) * clampedScale * handDepthScale
                    let baseHandW = baseHandH * handAspect
                    let pinDx = (knuckleUV.x - wristUV.x) * baseHandW
                    let pinDy = (knuckleUV.y - wristUV.y) * baseHandH
                    let intrinsicHandAngle: CGFloat = (hypot(pinDx, pinDy) > 1.0) ? atan2(pinDx, -pinDy) : 0.0

                    let handXf = resolvedMirrorTransform(slot: transformOwnerSlot, fallbackSlot: transformFallbackSlot, needsMirror: needsHandMirror)
                    let finalHandW = baseHandW * handXf.width
                    let finalHandH = baseHandH * handXf.height
                    let partRotRad = CGFloat((handXf.rotDeg + handOv.rotationDeg) * .pi / 180.0)
                    let parentArmRot = followRotate ? (torsoChainRotRad + upperChainRotRad + (hasForearm ? foreChainRotRad : 0.0)) : 0.0
                    let flipH: CGFloat = handXf.flipH ? -1.0 : 1.0
                    let flipV: CGFloat = handXf.flipV ? -1.0 : 1.0
                    let curlSquashY: CGFloat = 1.0 - CGFloat(side.armPose.fingerCurl) * 0.16

                    let hOff = puppet.partOffset(for: transformOwnerSlot)
                    let handPivotPt = CGPoint(
                        x: wristStage.x + (hOff.width + CGFloat(handOv.offsetX)) * offsetUnit,
                        y: wristStage.y + (hOff.height + CGFloat(handOv.offsetY)) * offsetUnit
                    )
                    let worldHandRot = rawHandAngle + parentArmRot + partRotRad
                    let defaultHandSignX: CGFloat = needsHandMirror ? -1.0 : 1.0
                    let resolvedPalmFlipX: CGFloat = {
                        guard puppet.dynamicPalmFlip else { return 1.0 }
                        let persp = max(0.72, min(1.0, abs(palmSign) * 1.25))
                        return useBackGraphic ? persp : ((palmSign >= -0.06 ? 1.0 : -1.0) * persp)
                    }()
                    let finalFlipX = defaultHandSignX * resolvedPalmFlipX * flipH

                    let xfData = makeHandAnchoredTransform(
                        pivotStage: handPivotPt,
                        worldRotationRad: worldHandRot,
                        intrinsicRotationRad: intrinsicHandAngle,
                        flipX: finalFlipX,
                        flipY: flipV * curlSquashY,
                        pivotUV: wristUV,
                        width: finalHandW,
                        height: finalHandH
                    )
                    let drawRect = CGRect(x: 0, y: 0, width: finalHandW, height: finalHandH)
                    let interactiveSlot: PuppetPartSlot = isEditingBackSlot ? backSlot : side.handSlot
                    partsBySlot[side.handSlot] = PlacedStagePart(
                        slot: interactiveSlot,
                        image: handImg,
                        localBounds: drawRect,
                        localToStage: xfData.localToStage,
                        boxSize: xfData.boxSize,
                        boxToStage: xfData.boxToStage,
                        pivotInBox: xfData.pivotInBox
                    ) { context in
                        var handCtx = context
                        handCtx.concatenate(xfData.localToStage)
                        handCtx.draw(Image(nsImage: handImg), in: drawRect)
                    }
                }
            }
        }

        var orderedParts: [PlacedStagePart] = []
        for slot in puppet.layerStack.reversed() {
            if let part = partsBySlot[slot] {
                orderedParts.append(part)
            }
        }
        let metrics = StageIKMetrics(
            leftShoulder: leftShoulderStage,
            rightShoulder: rightShoulderStage,
            leftWrist: outLeftWrist,
            rightWrist: outRightWrist,
            leftArmSpan: outLeftArmSpan,
            rightArmSpan: outRightArmSpan,
            leftGroundedAnkle: outLeftGroundedAnkle,
            rightGroundedAnkle: outRightGroundedAnkle,
            leftAnkle: outLeftAnkle,
            rightAnkle: outRightAnkle,
            leftLegSpan: outLeftLegSpan,
            rightLegSpan: outRightLegSpan,
            showLegs: puppet.showFullBodyLegs
        )
        return StageLayoutResult(parts: orderedParts, stagePins: stagePins, trackedHandChains: [], ikMetrics: metrics)
    }

    private func computeStageLayout(in size: CGSize, frame activeFrame: TrackedFrame, time: TimeInterval) -> StageLayoutResult {
        let fm = activeFrame.faceMetrics

        let charScale: CGFloat = CGFloat(puppet.characterScale)
        let moveX: CGFloat = CGFloat(fm.headX) * CGFloat(puppet.headMoveAmount) * (size.width * 0.16)
        let moveY: CGFloat = CGFloat(fm.headY) * CGFloat(puppet.headMoveAmount) * (size.height * 0.14)
        let rawScaleDelta: CGFloat = 1.0 + (CGFloat(fm.headScale) - 1.0) * CGFloat(puppet.headScaleAmount)
        let clampedScale: CGFloat = max(0.65, min(1.55, rawScaleDelta))
        let offsetUnit: CGFloat = partOffsetUnit(in: size, scaleDelta: clampedScale)

        let rollAngle: CGFloat = CGFloat(fm.roll) * CGFloat(puppet.headTiltAmount)
        let headTurn: CGFloat = CGFloat(fm.yaw) * CGFloat(puppet.headTurnParallax)
        let headNod: CGFloat = CGFloat(fm.pitch) * CGFloat(puppet.headTurnParallax)
        let bodyTurn: CGFloat = max(-2.2, min(2.2, CGFloat(fm.yaw) * CGFloat(puppet.bodyTurnAmount)))
        let bodyPitch: CGFloat = max(-1.6, min(1.6, CGFloat(fm.pitch) * CGFloat(puppet.bodyTurnAmount)))

        let pose = activeFrame.poseLandmarks
        let poseFresh = activeFrame.poseJointFresh
        let isMirrored = activeFrame.isMirrored
        let frameAspect = CGFloat(max(0.35, activeFrame.frameAspect))
        // Isotropic stage projection: keeps true anatomical angles & proportions regardless of stage aspect ratio!
        let isoUnit = size.height
        let isoXShift = (size.width - size.height * frameAspect) * 0.5
        func posePt(_ idx: Int, requireFresh: Bool = false) -> CGPoint? {
            guard idx < pose.count, let lm = pose[idx] else { return nil }
            if requireFresh && idx < poseFresh.count && !poseFresh[idx] { return nil }
            let sx = isMirrored ? (1.0 - CGFloat(lm.x)) : CGFloat(lm.x)
            return CGPoint(x: isoXShift + sx * frameAspect * isoUnit, y: CGFloat(lm.y) * isoUnit)
        }

        let torsoRoll: CGFloat = {
            let baseRoll: CGFloat = rollAngle * 0.22 + bodyTurn * 0.08
            if let ls = posePt(11), let rs = posePt(12) {
                let dx: CGFloat = rs.x - ls.x
                let dy: CGFloat = rs.y - ls.y
                if dx > size.width * 0.12 && abs(dy) < dx * 0.45 {
                    let poseTilt: CGFloat = max(-0.18, min(0.18, atan2(dy, dx)))
                    return baseRoll * 0.72 + poseTilt * 0.28
                }
            }
            return baseRoll
        }()

        let baseCenterY: CGFloat = puppet.showFullBodyLegs ? 0.36 : 0.62
        let liveMoveX: CGFloat = livePuppetDrag.width / max(0.25, zoomScale)
        let liveMoveY: CGFloat = livePuppetDrag.height / max(0.25, zoomScale)
        let torsoHeightFactor: CGFloat = 0.90
        let legLenMult: CGFloat = CGFloat(puppet.legLengthScale)
        let legThickMult: CGFloat = CGFloat(puppet.legThicknessScale)
        let armLenMult: CGFloat = CGFloat(puppet.armLengthScale)
        let armThickMult: CGFloat = CGFloat(puppet.armThicknessScale)

        let neckMountUV = puppet.pin(in: .torso, id: "neckMount")
        let lShoulderUV = puppet.pin(in: .torso, id: "leftShoulder")
        let rShoulderUV = puppet.pin(in: .torso, id: "rightShoulder")
        let waistUV = puppet.pin(in: .torso, id: "waistPivot")

        // Compute fixed Ground Ankle Y at neutral scale (1.0) so full-body characters stay anchored on the floor!
        let neutralRefHeadH: CGFloat = size.height * charScale * 0.92
        let neutralRefTorsoH: CGFloat = neutralRefHeadH * torsoHeightFactor
        let neutralTorsoH: CGFloat = neutralRefTorsoH * puppet.partHeight(for: .torso)
        let neutralNeckToHipY: CGFloat = {
            if puppet.partEnabled[.pelvis] == true {
                let waistDy = (waistUV.y - neckMountUV.y) * neutralTorsoH
                let pelvisH0 = neutralRefTorsoH * 0.44 * puppet.partHeight(for: .pelvis)
                let wJointUV = puppet.pin(in: .pelvis, id: "waistJoint")
                let lhUV = puppet.pin(in: .pelvis, id: "leftHip")
                let rhUV = puppet.pin(in: .pelvis, id: "rightHip")
                return waistDy + (((lhUV.y + rhUV.y) * 0.5) - wJointUV.y) * pelvisH0
            } else {
                let lhY = puppet.pinsBySlot[.torso]?.first(where: { $0.id == "leftHip" })?.point.y ?? 0.88
                let rhY = puppet.pinsBySlot[.torso]?.first(where: { $0.id == "rightHip" })?.point.y ?? 0.88
                return (((lhY + rhY) * 0.5) - neckMountUV.y) * neutralTorsoH
            }
        }()
        let avgThighHScale = (puppet.partHeight(for: .leftThigh) + puppet.partHeight(for: .rightThigh)) * 0.5
        let avgShinHScale = (puppet.partHeight(for: .leftShin) + puppet.partHeight(for: .rightShin)) * 0.5
        let neutralLegDrop: CGFloat = neutralRefTorsoH * 0.50 * legLenMult * (avgThighHScale * 0.975 + avgShinHScale * 0.965)
        let neutralNeckToAnkle: CGFloat = max(20.0, neutralNeckToHipY + neutralLegDrop)
        let groundAnkleY: CGFloat = size.height * baseCenterY + puppet.stagePuppetOffset.height + liveMoveY + neutralNeckToAnkle

        let resolvedMoveY: CGFloat = puppet.showFullBodyLegs
            ? max(-size.height * 0.72, min(neutralLegDrop * clampedScale * 0.58, moveY))
            : moveY
        let resolvedNeckStageY: CGFloat = {
            if puppet.showFullBodyLegs {
                let standingNeckY = groundAnkleY - neutralNeckToAnkle * clampedScale
                return standingNeckY + resolvedMoveY
            } else {
                return size.height * baseCenterY + puppet.stagePuppetOffset.height + liveMoveY + moveY
            }
        }()

        // Note: pure head yaw (bodyTurn) twists in place and never translates X
        let baseStageOriginX: CGFloat = size.width * 0.50 + puppet.stagePuppetOffset.width + liveMoveX
        let baseNeckStage = CGPoint(
            x: baseStageOriginX + moveX,
            y: resolvedNeckStageY
        )

        let refHeadH: CGFloat = neutralRefHeadH * clampedScale
        let headH: CGFloat = refHeadH * puppet.partHeight(for: .head)
        _ = headH

        let torsoImg = puppet.partImages[.torso]
        let torsoAspect: CGFloat = (torsoImg?.size.width ?? 512.0) / max(1.0, torsoImg?.size.height ?? 440.0)
        let refTorsoH: CGFloat = refHeadH * torsoHeightFactor
        let torsoPerspectiveScaleY: CGFloat = max(0.88, min(1.0, 1.0 - abs(bodyPitch) * 0.06))
        let torsoH: CGFloat = refTorsoH * torsoPerspectiveScaleY * puppet.partHeight(for: .torso)
        let torsoPerspectiveScaleX: CGFloat = max(0.66, min(1.0, 1.0 - abs(bodyTurn) * 0.16))
        let torsoW: CGFloat = torsoH * torsoAspect * torsoPerspectiveScaleX * puppet.partWidth(for: .torso)

        let followMove: Bool = puppet.followChildrenOnMove
        let followRotate: Bool = puppet.followChildrenOnRotate
        func rotateStageVec(_ v: CGPoint, by angle: CGFloat) -> CGPoint {
            let c: CGFloat = cos(angle)
            let s: CGFloat = sin(angle)
            return CGPoint(x: v.x * c - v.y * s, y: v.x * s + v.y * c)
        }

        let torsoRawOff = puppet.partOffset(for: .torso)
        let torsoChainMove = followMove
            ? CGSize(width: torsoRawOff.width * offsetUnit, height: torsoRawOff.height * offsetUnit)
            : .zero
        let torsoManualRotRad: CGFloat = CGFloat(puppet.partRotationDegrees(for: .torso) * .pi / 180.0)
        let torsoChainRotRad: CGFloat = followRotate ? torsoManualRotRad : 0.0
        let chainNeckStage = CGPoint(x: baseNeckStage.x + torsoChainMove.width, y: baseNeckStage.y + torsoChainMove.height)
        let chainTorsoRoll: CGFloat = torsoRoll + torsoChainRotRad

        func torsoUVToStage(_ uv: CGPoint, depthFactor: CGFloat = 0.0) -> CGPoint {
            let dxCenter: CGFloat = uv.x - 0.5
            let turnSign: CGFloat = bodyTurn >= 0 ? 1.0 : -1.0
            let cylShiftX: CGFloat = bodyTurn * torsoW * 0.13 * depthFactor
            let farEdgeTuck: CGFloat = -turnSign * abs(dxCenter) * abs(bodyTurn) * torsoW * 0.10 * abs(depthFactor)
            let pitchTiltY: CGFloat = -dxCenter * bodyPitch * torsoH * 0.08 * depthFactor
            let localX: CGFloat = (uv.x - neckMountUV.x) * torsoW + cylShiftX + farEdgeTuck
            let localY: CGFloat = (uv.y - neckMountUV.y) * torsoH + pitchTiltY
            let cosA: CGFloat = cos(chainTorsoRoll)
            let sinA: CGFloat = sin(chainTorsoRoll)
            return CGPoint(
                x: chainNeckStage.x + localX * cosA - localY * sinA,
                y: chainNeckStage.y + localX * sinA + localY * cosA
            )
        }

        let leftShoulderStage = torsoUVToStage(lShoulderUV, depthFactor: 0.9)
        let rightShoulderStage = torsoUVToStage(rShoulderUV, depthFactor: 0.9)
        let waistStage = torsoUVToStage(waistUV, depthFactor: -0.55)

        var partsBySlot: [PuppetPartSlot: PlacedStagePart] = [:]
        var stagePins: [(point: CGPoint, color: Color)] = []
        var handChains: [(wristStage: CGPoint, hand: TrackedHand, visualScale: CGFloat)] = []

        if let torsoPart = buildTorsoPart(
            baseNeckStage: baseNeckStage,
            neckMountUV: neckMountUV,
            torsoW: torsoW,
            torsoH: torsoH,
            torsoRoll: torsoRoll,
            offsetUnit: offsetUnit
        ) {
            partsBySlot[.torso] = torsoPart
            stagePins.append((chainNeckStage, .yellow))
            stagePins.append((leftShoulderStage, .orange))
            stagePins.append((rightShoulderStage, .orange))
            stagePins.append((waistStage, .orange))
        }

        if let headPart = buildHeadPart(
            baseNeckStage: chainNeckStage,
            headH: headH,
            fm: fm,
            headTurn: headTurn,
            headNod: headNod,
            rollAngle: rollAngle + torsoChainRotRad,
            offsetUnit: offsetUnit,
            time: time
        ) {
            partsBySlot[.head] = headPart
        }

        if let tailRes = buildTailPart(
            waistStage: waistStage,
            refTorsoH: refTorsoH,
            torsoW: torsoW,
            bodyTurn: bodyTurn,
            torsoRoll: chainTorsoRoll,
            offsetUnit: offsetUnit,
            time: time
        ) {
            partsBySlot[.tail] = tailRes.part
            stagePins.append((tailRes.attachPoint, .mint))
        }

        if let pelvisPart = buildPelvisPart(
            waistStage: waistStage,
            refTorsoH: refTorsoH,
            torsoPerspectiveScaleX: torsoPerspectiveScaleX,
            torsoRoll: torsoRoll,
            parentChainRotRad: torsoChainRotRad,
            offsetUnit: offsetUnit
        ) {
            partsBySlot[.pelvis] = pelvisPart
        }

        // Legs + Feet
        if puppet.showFullBodyLegs {
            let pelvisRoll: CGFloat = torsoRoll * 0.5
            let pelvisRawOff = puppet.partOffset(for: .pelvis)
            let pelvisChainMove: CGSize = (puppet.partEnabled[.pelvis] == true && followMove)
                ? CGSize(width: pelvisRawOff.width * offsetUnit, height: pelvisRawOff.height * offsetUnit)
                : .zero
            let pelvisManualRotRad: CGFloat = (puppet.partEnabled[.pelvis] == true)
                ? CGFloat(puppet.partRotationDegrees(for: .pelvis) * .pi / 180.0)
                : 0.0
            let pelvisChainRotRad: CGFloat = followRotate ? pelvisManualRotRad : 0.0
            let parentLegRotRad: CGFloat = torsoChainRotRad + pelvisChainRotRad

            let refPelvisH: CGFloat = refTorsoH * 0.44 * puppet.partHeight(for: .pelvis)
            let pelvisImg = puppet.partImages[.pelvis]
            let pelvisAspect: CGFloat = (pelvisImg?.size.width ?? 360.0) / max(1.0, pelvisImg?.size.height ?? 180.0)
            let pelvisW: CGFloat = refPelvisH * pelvisAspect * torsoPerspectiveScaleX * puppet.partWidth(for: .pelvis)
            let waistJointUV = puppet.pin(in: .pelvis, id: "waistJoint")
            let lHipUV = puppet.pin(in: .pelvis, id: "leftHip")
            let rHipUV = puppet.pin(in: .pelvis, id: "rightHip")

            func pelvisUVToStage(_ uv: CGPoint) -> CGPoint {
                if puppet.partEnabled[.pelvis] != true {
                    let hipPinId = (uv.x < 0.5) ? "leftHip" : "rightHip"
                    if let torsoHipPin = puppet.pinsBySlot[.torso]?.first(where: { $0.id == hipPinId }) {
                        return torsoUVToStage(torsoHipPin.point, depthFactor: 0.4)
                    }
                    let hipY: CGFloat = 0.88
                    let hipX: CGFloat = (uv.x < 0.5) ? 0.34 : 0.66
                    return torsoUVToStage(CGPoint(x: hipX, y: hipY), depthFactor: 0.4)
                }
                let lx: CGFloat = (uv.x - waistJointUV.x) * pelvisW
                let ly: CGFloat = (uv.y - waistJointUV.y) * refPelvisH
                let effRoll: CGFloat = pelvisRoll + parentLegRotRad
                let c: CGFloat = cos(effRoll)
                let s: CGFloat = sin(effRoll)
                return CGPoint(
                    x: waistStage.x + pelvisChainMove.width + lx * c - ly * s,
                    y: waistStage.y + pelvisChainMove.height + lx * s + ly * c
                )
            }

            let leftHipStage = pelvisUVToStage(lHipUV)
            let rightHipStage = pelvisUVToStage(rHipUV)
            stagePins.append((leftHipStage, .cyan))
            stagePins.append((rightHipStage, .cyan))

            let baseThighLen: CGFloat = refTorsoH * 0.50
            let baseShinLen: CGFloat = refTorsoH * 0.50

            let legSides: [(isRight: Bool, hipStage: CGPoint, thighSlot: PuppetPartSlot, shinSlot: PuppetPartSlot, footSlot: PuppetPartSlot)] = [
                (true, rightHipStage, .rightThigh, .rightShin, .rightFoot),
                (false, leftHipStage, .leftThigh, .leftShin, .leftFoot)
            ]

            for side in legSides {
                let hasShin: Bool = (puppet.partEnabled[side.shinSlot] != false && (puppet.partImages[side.shinSlot] != nil || puppet.partImages[.leftShin] != nil))
                let baseLen: CGFloat = baseThighLen
                let thighLen: CGFloat = baseLen * legLenMult * puppet.partHeight(for: side.thighSlot)
                let shinLen: CGFloat = baseShinLen * legLenMult * puppet.partHeight(for: side.shinSlot)
                let sideSign: CGFloat = side.isRight ? 1.0 : -1.0

                let restHipOffsetX: CGFloat = {
                    if puppet.partEnabled[.pelvis] == true {
                        let hipUV = side.isRight ? rHipUV : lHipUV
                        return (waistUV.x - neckMountUV.x) * torsoW + (hipUV.x - waistJointUV.x) * pelvisW
                    } else {
                        let hipPinId = side.isRight ? "rightHip" : "leftHip"
                        let fallbackX: CGFloat = side.isRight ? 0.66 : 0.34
                        let hx = puppet.pinsBySlot[.torso]?.first(where: { $0.id == hipPinId })?.point.x ?? fallbackX
                        return (hx - neckMountUV.x) * torsoW
                    }
                }()
                let totalHorizMoveX = torsoChainMove.width + pelvisChainMove.width + moveX
                let maxPlantedStrideX = (thighLen + shinLen) * 0.32
                let strideU = max(0.0, min(1.0, (abs(totalHorizMoveX) - maxPlantedStrideX * 0.7) / max(1.0, maxPlantedStrideX * 0.8)))
                let strideFollow = strideU * strideU * (3.0 - 2.0 * strideU)
                let groundedAnkleStage: CGPoint = puppet.pinFeetToGround
                    ? CGPoint(
                        x: baseStageOriginX + totalHorizMoveX * strideFollow + restHipOffsetX + sideSign * thighLen * 0.08,
                        y: groundAnkleY
                    )
                    : CGPoint(
                        x: baseStageOriginX + totalHorizMoveX + restHipOffsetX + sideSign * thighLen * 0.08,
                        y: groundAnkleY + torsoChainMove.height + pelvisChainMove.height + resolvedMoveY
                    )

                let legTarget = buildLegJointTarget(
                    hipStage: side.hipStage,
                    groundedAnkleStage: groundedAnkleStage,
                    thighLen: thighLen,
                    shinLen: shinLen,
                    isRightSide: side.isRight,
                    isMirrored: isMirrored,
                    posePt: posePt
                )

                let rawThighVec = CGPoint(x: legTarget.rawKnee.x - side.hipStage.x, y: legTarget.rawKnee.y - side.hipStage.y)
                let rawShinVec = CGPoint(x: legTarget.rawAnkle.x - legTarget.rawKnee.x, y: legTarget.rawAnkle.y - legTarget.rawKnee.y)

                let thighRotDeg: Double = puppet.partRotationDegrees(for: side.thighSlot)
                let thighRotRad: CGFloat = CGFloat(thighRotDeg * .pi / 180.0)
                let thighChainRotRad: CGFloat = followRotate ? thighRotRad : 0.0
                let thighLocalRotRad: CGFloat = followRotate ? 0.0 : thighRotRad
                let thighRawOff = puppet.partOffset(for: side.thighSlot)
                let thighOffStage = CGSize(width: thighRawOff.width * offsetUnit, height: thighRawOff.height * offsetUnit)

                let thighVecRot = rotateStageVec(rawThighVec, by: parentLegRotRad + thighChainRotRad)
                let thighStart = CGPoint(x: side.hipStage.x + thighOffStage.width, y: side.hipStage.y + thighOffStage.height)
                let thighEnd = CGPoint(x: thighStart.x + thighVecRot.x, y: thighStart.y + thighVecRot.y)
                let kneeForChild = followMove ? thighEnd : CGPoint(x: side.hipStage.x + thighVecRot.x, y: side.hipStage.y + thighVecRot.y)

                let shinRotDeg: Double = puppet.partRotationDegrees(for: side.shinSlot)
                let shinRotRad: CGFloat = CGFloat(shinRotDeg * .pi / 180.0)
                let shinChainRotRad: CGFloat = followRotate ? shinRotRad : 0.0
                let shinLocalRotRad: CGFloat = followRotate ? 0.0 : shinRotRad
                let shinRawOff = puppet.partOffset(for: side.shinSlot)
                let shinOffStage = CGSize(width: shinRawOff.width * offsetUnit, height: shinRawOff.height * offsetUnit)

                let shinVecRot = rotateStageVec(rawShinVec, by: parentLegRotRad + thighChainRotRad + shinChainRotRad)
                let shinStart = CGPoint(x: kneeForChild.x + shinOffStage.width, y: kneeForChild.y + shinOffStage.height)
                let shinEnd = CGPoint(x: shinStart.x + shinVecRot.x, y: shinStart.y + shinVecRot.y)
                let ankleForChild = followMove ? shinEnd : CGPoint(x: kneeForChild.x + shinVecRot.x, y: kneeForChild.y + shinVecRot.y)

                if let thighPart = buildLimbSegmentPart(
                    slot: side.thighSlot,
                    startPinId: "hipJoint",
                    endPinId: "kneeJoint",
                    from: thighStart,
                    to: thighEnd,
                    naturalLength: baseLen,
                    thicknessScale: legThickMult,
                    localRotationRad: thighLocalRotRad
                ) {
                    partsBySlot[side.thighSlot] = thighPart
                }

                if hasShin {
                    stagePins.append((shinStart, .cyan))
                    stagePins.append((shinEnd, .cyan))
                    if let shinPart = buildLimbSegmentPart(
                        slot: side.shinSlot,
                        startPinId: "kneeJoint",
                        endPinId: "ankleJoint",
                        from: shinStart,
                        to: shinEnd,
                        naturalLength: baseShinLen,
                        thicknessScale: legThickMult,
                        localRotationRad: shinLocalRotRad
                    ) {
                        partsBySlot[side.shinSlot] = shinPart
                    }
                }

                let ankleForFoot = hasShin ? ankleForChild : kneeForChild
                let kneeForFoot = hasShin ? shinStart : thighStart
                let footParentRotDeg: Double = followRotate
                    ? (Double((parentLegRotRad + thighChainRotRad + (hasShin ? shinChainRotRad : 0.0)) * 180.0 / .pi))
                    : 0.0
                if let footRes = buildFootPart(
                    slot: side.footSlot,
                    anklePt: ankleForFoot,
                    kneePt: kneeForFoot,
                    isRightSide: side.isRight,
                    refTorsoH: refTorsoH,
                    legThickMult: legThickMult,
                    parentManualRotDeg: footParentRotDeg,
                    offsetUnit: offsetUnit
                ) {
                    partsBySlot[side.footSlot] = footRes.part
                    stagePins.append((footRes.ankleDrawPt, .mint))
                }
            }
        }

        // Arms & Hands (Hand-Led Soft-IK with Clavicle Lead & Gravity Pole Vector)
        let baseUpperArmLen: CGFloat = refTorsoH * 0.52
        let baseForearmLen: CGFloat = refTorsoH * 0.50
        let headImgAspect: CGFloat = (puppet.partImages[.head]?.size.width ?? 512.0) / max(1.0, puppet.partImages[.head]?.size.height ?? 512.0)
        let approxHeadW: CGFloat = headH * headImgAspect * puppet.partWidth(for: .head)
        let reachExag: CGFloat = CGFloat(puppet.armReachExaggeration)
        let realHeadX: CGFloat = CGFloat(fm.present ? fm.rawAnchorX : 0.50)
        let realHeadY: CGFloat = CGFloat(fm.present ? fm.rawAnchorY : 0.48)
        let realHeadCameraH: CGFloat = max(0.14, min(0.45, CGFloat(fm.present ? fm.rawIOD : 0.085) * 2.8))
        let camShoulderSpan: CGFloat = {
            if let ls = posePt(11), let rs = posePt(12) {
                return max(40.0, hypot(rs.x - ls.x, rs.y - ls.y))
            }
            if let calSpan = calibrationBaseline.calibratedShoulderSpan, calSpan > 0.08 {
                return CGFloat(calSpan) * isoUnit
            }
            return max(40.0, isoUnit * frameAspect * 0.22)
        }()
        let calUpperLenStage: CGFloat? = calibrationBaseline.calibratedUpperArmLen.map { CGFloat($0) * isoUnit }
        let calForeLenStage: CGFloat? = calibrationBaseline.calibratedForearmLen.map { CGFloat($0) * isoUnit }
        let camTotalArmReachStage: CGFloat = {
            if let cu = calUpperLenStage, let cf = calForeLenStage, (cu + cf) > 30.0 {
                return cu + cf
            }
            return max(camShoulderSpan * 1.48, realHeadCameraH * isoUnit * 1.85)
        }()

        let armSides: [(isLeft: Bool, shoulderStage: CGPoint, upperSlot: PuppetPartSlot, foreSlot: PuppetPartSlot, handSlot: PuppetPartSlot, handBackSlot: PuppetPartSlot, poseShoulderIdx: Int, poseElbowIdx: Int, poseWristIdx: Int)] = [
            (true, leftShoulderStage, .leftUpperArm, .leftForearm, .leftHand, .leftHandBack, 11, 13, 15),
            (false, rightShoulderStage, .rightUpperArm, .rightForearm, .rightHand, .rightHandBack, 12, 14, 16)
        ]

        for side in armSides {
            let label = side.isLeft ? "L" : "R"
            let trackedHand = activeFrame.hands.first(where: { $0.label == label && $0.smoothedLandmarks.count >= 21 })
            let pShoulder = posePt(side.poseShoulderIdx)
            let pElbow = posePt(side.poseElbowIdx, requireFresh: true)
            let pPoseWrist = posePt(side.poseWristIdx, requireFresh: true)
            let hasForearm = (puppet.partEnabled[side.foreSlot] != false && (puppet.partImages[side.foreSlot] != nil || puppet.partImages[.leftForearm] != nil))

            let upperArmLen: CGFloat = baseUpperArmLen * armLenMult * puppet.partHeight(for: side.upperSlot)
            let forearmLen: CGFloat = baseForearmLen * armLenMult * puppet.partHeight(for: side.foreSlot)
            let baseOnePieceLen: CGFloat = refTorsoH * 0.94
            let onePieceLen: CGFloat = baseOnePieceLen * armLenMult * puppet.partHeight(for: side.upperSlot)

            let (effShoulder, rawElbow, rawWrist, rawHandAngle, handDepthScale, palmSign): (CGPoint, CGPoint, CGPoint, CGFloat, CGFloat, CGFloat) = {
                let sway: CGFloat = CGFloat(sin(time * 2.1 + (side.isLeft ? 0.0 : 1.2))) * 0.04 * CGFloat(puppet.idleMotionAmount)
                let outSign: CGFloat = side.isLeft ? -1.0 : 1.0
                let restElbow = CGPoint(
                    x: side.shoulderStage.x + outSign * upperArmLen * (0.24 + sway),
                    y: side.shoulderStage.y + upperArmLen * 0.94
                )
                let restWrist: CGPoint = {
                    if !hasForearm {
                        return CGPoint(
                            x: side.shoulderStage.x + outSign * onePieceLen * (0.16 + sway * 0.5),
                            y: side.shoulderStage.y + onePieceLen * 0.96
                        )
                    }
                    return CGPoint(
                        x: restElbow.x + outSign * forearmLen * 0.08,
                        y: restElbow.y + forearmLen * 0.90
                    )
                }()
                let restDx: CGFloat = restWrist.x - (hasForearm ? restElbow.x : side.shoulderStage.x)
                let restDy: CGFloat = restWrist.y - (hasForearm ? restElbow.y : side.shoulderStage.y)
                let restHandAngle: CGFloat = atan2(restDy, restDx) + .pi * 0.5

                if let hand = trackedHand {
                    let wristX: CGFloat = isMirrored ? (1.0 - CGFloat(hand.smoothedLandmarks[0].x)) : CGFloat(hand.smoothedLandmarks[0].x)
                    let wristY: CGFloat = CGFloat(hand.smoothedLandmarks[0].y)
                    let palmX: CGFloat = isMirrored ? (1.0 - CGFloat(hand.smoothedLandmarks[9].x)) : CGFloat(hand.smoothedLandmarks[9].x)
                    let palmY: CGFloat = CGFloat(hand.smoothedLandmarks[9].y)
                    let handScreenX: CGFloat = wristX * 0.72 + palmX * 0.28
                    let handScreenY: CGFloat = wristY * 0.78 + palmY * 0.22

                    let camShoulderStagePt: CGPoint = {
                        if let ps = pShoulder { return ps }
                        let estimatedCamX = (realHeadX + outSign * realHeadCameraH * 0.88)
                        let estimatedCamY = (realHeadY + realHeadCameraH * 1.05)
                        return CGPoint(x: isoXShift + estimatedCamX * frameAspect * isoUnit, y: estimatedCamY * isoUnit)
                    }()
                    let handStagePt = CGPoint(x: isoXShift + handScreenX * frameAspect * isoUnit, y: handScreenY * isoUnit)
                    // Normalize camera wrist vector by calibrated human arm span (so resting/down/up poses match 1:1!)
                    let dCamX = (handStagePt.x - camShoulderStagePt.x) / max(40.0, camTotalArmReachStage)
                    let dCamY = (handStagePt.y - camShoulderStagePt.y) / max(40.0, camTotalArmReachStage)

                    // 1. Hand-Led Reach Mapping (scales outward past wide mascot heads as armReachExaggeration increases)
                    let restArmSpan: CGFloat = upperArmLen + (hasForearm ? forearmLen : 0.0)
                    let baseReachUnit: CGFloat = restArmSpan * max(0.88, armLenMult)
                    let headClearUnit: CGFloat = max(baseReachUnit, restArmSpan + headH * 0.28)
                    let effectiveReachUnit: CGFloat = baseReachUnit
                        + (headClearUnit - baseReachUnit) * min(1.0, reachExag * 0.85)
                        + baseReachUnit * reachExag * 0.25

                    var desiredWrist = CGPoint(
                        x: side.shoulderStage.x + dCamX * effectiveReachUnit,
                        y: side.shoulderStage.y + dCamY * effectiveReachUnit
                    )

                    // Blend towards live fresh body-pose wrist direction if available (ensures 1:1 upper/lower arm match!)
                    if let pw = pPoseWrist, let ps = pShoulder {
                        let pDx = (pw.x - ps.x) / max(40.0, camTotalArmReachStage)
                        let pDy = (pw.y - ps.y) / max(40.0, camTotalArmReachStage)
                        let poseTarget = CGPoint(
                            x: side.shoulderStage.x + pDx * effectiveReachUnit,
                            y: side.shoulderStage.y + pDy * effectiveReachUnit
                        )
                        desiredWrist = CGPoint(
                            x: desiredWrist.x * 0.70 + poseTarget.x * 0.30,
                            y: desiredWrist.y * 0.70 + poseTarget.y * 0.30
                        )
                    }

                    // When user's real hand is clearly outside their face at head height, push mascot hand outside wide cheeks
                    let camOutsideFace = outSign * (handScreenX - realHeadX)
                    if reachExag > 0.05 && camOutsideFace > realHeadCameraH * 0.52 && desiredWrist.y < side.shoulderStage.y + headH * 0.15 {
                        let cheekEdgeX = chainNeckStage.x + outSign * (approxHeadW * 0.52)
                        let blend = min(1.0, reachExag * 1.2) * min(1.0, (camOutsideFace - realHeadCameraH * 0.52) / max(0.05, realHeadCameraH * 0.45))
                        if outSign * (desiredWrist.x - cheekEdgeX) < 0 {
                            desiredWrist.x = desiredWrist.x + (cheekEdgeX - desiredWrist.x) * blend
                        }
                    }

                    // Blend smoothly toward resting A-pose when tracking has been lost for >2s
                    let restBlend = CGFloat(hand.returnToRestBlend)
                    if restBlend > 0.001 {
                        desiredWrist = CGPoint(
                            x: desiredWrist.x + (restWrist.x - desiredWrist.x) * restBlend,
                            y: desiredWrist.y + (restWrist.y - desiredWrist.y) * restBlend
                        )
                    }

                    // 2. Clavicle / Shoulder Lead (subtle anatomical shift of shoulder toward reaching hand)
                    let rawDx = desiredWrist.x - side.shoulderStage.x
                    let rawDy = desiredWrist.y - side.shoulderStage.y
                    let distFromBase = max(1.0, hypot(rawDx, rawDy))
                    let clavicleShift: CGFloat = {
                        guard distFromBase > restArmSpan * 0.60 else { return 0.0 }
                        let maxShift = restArmSpan * (0.04 + reachExag * 0.11) * (1.0 - restBlend)
                        let t = CGFloat(tanh(Double((distFromBase - restArmSpan * 0.60) / max(1.0, restArmSpan * 0.65))))
                        return maxShift * t
                    }()
                    let activeShoulder = CGPoint(
                        x: side.shoulderStage.x + (rawDx / distFromBase) * clavicleShift,
                        y: side.shoulderStage.y + (rawDy / distFromBase) * clavicleShift
                    )

                    // 3. Analytic Soft-IK Stretch (allows smooth elastic reach while retaining natural elbow bend)
                    let effDx = desiredWrist.x - activeShoulder.x
                    let effDy = desiredWrist.y - activeShoulder.y
                    let distFromShoulder = max(1.0, hypot(effDx, effDy))
                    let constraintLimit: CGFloat = 0.985 - CGFloat(puppet.humanAnatomyConstraints) * 0.045
                    let softStart: CGFloat = restArmSpan * 0.80
                    let maxSpan: CGFloat = restArmSpan * (1.0 + reachExag * 0.65)
                    let softTargetDist: CGFloat = {
                        if distFromShoulder <= softStart || maxSpan <= restArmSpan {
                            return min(distFromShoulder, restArmSpan * constraintLimit)
                        }
                        let room = max(1.0, maxSpan - softStart)
                        let excess = distFromShoulder - softStart
                        return softStart + room * CGFloat(tanh(Double(excess / room)))
                    }()
                    let stretchFactor: CGFloat = max(1.0, softTargetDist / max(1.0, restArmSpan * constraintLimit))

                    let rawDepthScale: CGFloat = max(0.88, min(1.18, CGFloat(hand.scale)))
                    let depthScale: CGFloat = rawDepthScale + (1.0 - rawDepthScale) * restBlend
                    let angleDiff = atan2(sin(restHandAngle - CGFloat(hand.wristAngle)), cos(restHandAngle - CGFloat(hand.wristAngle)))
                    let blendedWristAngle = CGFloat(hand.wristAngle) + angleDiff * restBlend
                    let blendedPalmSign = CGFloat(hand.palmFacingSign) + (1.0 - CGFloat(hand.palmFacingSign)) * restBlend

                    if hasForearm {
                        let effUpper = upperArmLen * stretchFactor
                        let effFore = forearmLen * stretchFactor
                        let elbow = solveTwoBoneIKElbow(
                            shoulder: activeShoulder,
                            targetWrist: desiredWrist,
                            len1: effUpper,
                            len2: effFore,
                            isLeftArm: side.isLeft,
                            poseShoulder: pShoulder,
                            poseElbow: pElbow
                        )
                        let fDx: CGFloat = desiredWrist.x - elbow.x
                        let fDy: CGFloat = desiredWrist.y - elbow.y
                        let fDist: CGFloat = max(1.0, hypot(fDx, fDy))
                        let clampedFore: CGFloat = min(fDist, effFore)
                        let wrist = CGPoint(
                            x: elbow.x + (fDx / fDist) * clampedFore,
                            y: elbow.y + (fDy / fDist) * clampedFore
                        )
                        return (activeShoulder, elbow, wrist, blendedWristAngle, depthScale, blendedPalmSign)
                    } else {
                        let effOneLen = onePieceLen * stretchFactor
                        let clampedLen: CGFloat = max(onePieceLen * 0.78, min(effOneLen, distFromShoulder))
                        let wrist = CGPoint(
                            x: activeShoulder.x + (effDx / distFromShoulder) * clampedLen,
                            y: activeShoulder.y + (effDy / distFromShoulder) * clampedLen
                        )
                        return (activeShoulder, activeShoulder, wrist, blendedWristAngle, depthScale, blendedPalmSign)
                    }
                } else if let pS = pShoulder, let pE = pElbow, let pW = pPoseWrist,
                          hypot(pE.x - pS.x, pE.y - pS.y) > 12.0,
                          hypot(pW.x - pE.x, pW.y - pE.y) > 10.0 {
                    let uDx: CGFloat = pE.x - pS.x
                    let uDy: CGFloat = pE.y - pS.y
                    let upperAngle: CGFloat = atan2(uDy, uDx)
                    let uForeshorten: CGFloat = max(0.65, min(1.08, hypot(uDx, uDy) / (camShoulderSpan * 0.80)))
                    let fDx: CGFloat = pW.x - pE.x
                    let fDy: CGFloat = pW.y - pE.y
                    let foreAngle: CGFloat = atan2(fDy, fDx)
                    let fForeshorten: CGFloat = max(0.65, min(1.08, hypot(fDx, fDy) / (camShoulderSpan * 0.76)))
                    let resolvedHandAngle: CGFloat = foreAngle + .pi * 0.5
                    let poseStretch: CGFloat = 1.0 + reachExag * 0.22
                    if hasForearm {
                        let elbow = CGPoint(
                            x: side.shoulderStage.x + cos(upperAngle) * upperArmLen * uForeshorten * poseStretch,
                            y: side.shoulderStage.y + sin(upperAngle) * upperArmLen * uForeshorten * poseStretch
                        )
                        let wrist = CGPoint(
                            x: elbow.x + cos(foreAngle) * forearmLen * fForeshorten * poseStretch,
                            y: elbow.y + sin(foreAngle) * forearmLen * fForeshorten * poseStretch
                        )
                        return (side.shoulderStage, elbow, wrist, resolvedHandAngle, 1.0, 1.0)
                    } else {
                        let totalAngle: CGFloat = atan2(pW.y - pS.y, pW.x - pS.x)
                        let wrist = CGPoint(
                            x: side.shoulderStage.x + cos(totalAngle) * onePieceLen * poseStretch,
                            y: side.shoulderStage.y + sin(totalAngle) * onePieceLen * poseStretch
                        )
                        return (side.shoulderStage, side.shoulderStage, wrist, resolvedHandAngle, 1.0, 1.0)
                    }
                } else {
                    return (side.shoulderStage, restElbow, restWrist, restHandAngle, 1.0, 1.0)
                }
            }()

            let upperRotRad: CGFloat = CGFloat(puppet.partRotationDegrees(for: side.upperSlot) * .pi / 180.0)
            let foreRotRad: CGFloat = CGFloat(puppet.partRotationDegrees(for: side.foreSlot) * .pi / 180.0)
            let upperChainRotRad: CGFloat = followRotate ? upperRotRad : 0.0
            let upperLocalRotRad: CGFloat = followRotate ? 0.0 : upperRotRad
            let foreChainRotRad: CGFloat = followRotate ? foreRotRad : 0.0
            let foreLocalRotRad: CGFloat = followRotate ? 0.0 : foreRotRad

            let upperRawOff = puppet.partOffset(for: side.upperSlot)
            let upperOffStage = CGSize(width: upperRawOff.width * offsetUnit, height: upperRawOff.height * offsetUnit)
            let foreRawOff = puppet.partOffset(for: side.foreSlot)
            let foreOffStage = CGSize(width: foreRawOff.width * offsetUnit, height: foreRawOff.height * offsetUnit)

            let upperStart: CGPoint
            let upperEnd: CGPoint
            let foreStart: CGPoint
            let foreEnd: CGPoint
            let wristStage: CGPoint

            if hasForearm {
                let rawUpperVec = CGPoint(x: rawElbow.x - effShoulder.x, y: rawElbow.y - effShoulder.y)
                let upperVecRot = rotateStageVec(rawUpperVec, by: torsoChainRotRad + upperChainRotRad)
                upperStart = CGPoint(x: effShoulder.x + upperOffStage.width, y: effShoulder.y + upperOffStage.height)
                upperEnd = CGPoint(x: upperStart.x + upperVecRot.x, y: upperStart.y + upperVecRot.y)

                let elbowChildAnchor = followMove
                    ? upperEnd
                    : CGPoint(x: effShoulder.x + upperVecRot.x, y: effShoulder.y + upperVecRot.y)

                let rawForeVec = CGPoint(x: rawWrist.x - rawElbow.x, y: rawWrist.y - rawElbow.y)
                let foreVecRot = rotateStageVec(rawForeVec, by: torsoChainRotRad + upperChainRotRad + foreChainRotRad)
                foreStart = CGPoint(x: elbowChildAnchor.x + foreOffStage.width, y: elbowChildAnchor.y + foreOffStage.height)
                foreEnd = CGPoint(x: foreStart.x + foreVecRot.x, y: foreStart.y + foreVecRot.y)

                wristStage = followMove
                    ? foreEnd
                    : CGPoint(x: elbowChildAnchor.x + foreVecRot.x, y: elbowChildAnchor.y + foreVecRot.y)
                stagePins.append((foreStart, .orange))
            } else {
                let rawArmVec = CGPoint(x: rawWrist.x - effShoulder.x, y: rawWrist.y - effShoulder.y)
                let armVecRot = rotateStageVec(rawArmVec, by: torsoChainRotRad + upperChainRotRad)
                upperStart = CGPoint(x: effShoulder.x + upperOffStage.width, y: effShoulder.y + upperOffStage.height)
                upperEnd = CGPoint(x: upperStart.x + armVecRot.x, y: upperStart.y + armVecRot.y)
                foreStart = effShoulder
                foreEnd = upperEnd
                wristStage = followMove
                    ? upperEnd
                    : CGPoint(x: effShoulder.x + armVecRot.x, y: effShoulder.y + armVecRot.y)
            }
            stagePins.append((wristStage, .orange))

            if hasForearm {
                if let upperPart = buildLimbSegmentPart(
                    slot: side.upperSlot,
                    startPinId: "shoulderJoint",
                    endPinId: "elbowJoint",
                    from: upperStart,
                    to: upperEnd,
                    naturalLength: baseUpperArmLen,
                    thicknessScale: armThickMult,
                    localRotationRad: upperLocalRotRad
                ) {
                    partsBySlot[side.upperSlot] = upperPart
                }
                if let forePart = buildLimbSegmentPart(
                    slot: side.foreSlot,
                    startPinId: "elbowJoint",
                    endPinId: "wristJoint",
                    from: foreStart,
                    to: foreEnd,
                    naturalLength: baseForearmLen,
                    thicknessScale: armThickMult,
                    localRotationRad: foreLocalRotRad
                ) {
                    partsBySlot[side.foreSlot] = forePart
                }
            } else {
                if let onePart = buildLimbSegmentPart(
                    slot: side.upperSlot,
                    startPinId: "shoulderJoint",
                    endPinId: "elbowJoint",
                    from: upperStart,
                    to: upperEnd,
                    naturalLength: baseOnePieceLen,
                    thicknessScale: armThickMult * (1.0 + (handDepthScale - 1.0) * 0.35),
                    flipAcrossBone: palmSign < 0.0,
                    localRotationRad: upperLocalRotRad
                ) {
                    partsBySlot[side.upperSlot] = onePart
                }
            }

            let hasPalmDirect = (puppet.partImages[side.handSlot] != nil)
            let palmFallbackSlot: PuppetPartSlot = side.isLeft ? .rightHand : .leftHand
            let hasPalmFallback = (puppet.partImages[palmFallbackSlot] != nil)

            let backSlot = side.handBackSlot
            let backFallbackSlot: PuppetPartSlot = side.isLeft ? .rightHandBack : .leftHandBack
            let hasBackDirect = (puppet.partEnabled[backSlot] != false && puppet.partImages[backSlot] != nil)
            let hasBackFallback = (puppet.partEnabled[backSlot] != false && puppet.partImages[backFallbackSlot] != nil)
            let hasAnyBackGraphic = hasBackDirect || hasBackFallback

            let isEditingBackSlot = allowPartEditing && (puppet.selectedSlot == backSlot)
            let useBackGraphic = hasAnyBackGraphic && (isEditingBackSlot || (puppet.dynamicPalmFlip && palmSign < -0.06))

            let hasAnyHand = (puppet.partEnabled[side.handSlot] != false) && (useBackGraphic || hasPalmDirect || hasPalmFallback)

            if hasAnyHand {
                let activeHandSlot: PuppetPartSlot = useBackGraphic
                    ? (hasBackDirect ? backSlot : backFallbackSlot)
                    : (hasPalmDirect ? side.handSlot : palmFallbackSlot)
                let transformOwnerSlot: PuppetPartSlot = useBackGraphic ? backSlot : side.handSlot
                let transformFallbackSlot: PuppetPartSlot = useBackGraphic ? backFallbackSlot : palmFallbackSlot
                let needsHandMirror: Bool = useBackGraphic
                    ? (!hasBackDirect && hasBackFallback)
                    : (!hasPalmDirect && hasPalmFallback)

                if let handImg = puppet.partImages[activeHandSlot] {
                    let wristUV = puppet.pin(in: activeHandSlot, id: "wristPivot")
                    let knuckleUV = puppet.pin(in: activeHandSlot, id: "middleKnuckle")
                    let handAspect: CGFloat = handImg.size.width / max(1.0, handImg.size.height)
                    let baseHandH: CGFloat = size.height * CGFloat(puppet.handScale) * clampedScale * handDepthScale
                    let baseHandW: CGFloat = baseHandH * handAspect
                    let pinDx: CGFloat = (knuckleUV.x - wristUV.x) * baseHandW
                    let pinDy: CGFloat = (knuckleUV.y - wristUV.y) * baseHandH
                    let intrinsicHandAngle: CGFloat = (hypot(pinDx, pinDy) > 1.0) ? atan2(pinDx, -pinDy) : 0.0

                    let handXf = resolvedMirrorTransform(slot: transformOwnerSlot, fallbackSlot: transformFallbackSlot, needsMirror: needsHandMirror)
                    let finalHandW: CGFloat = baseHandW * handXf.width
                    let finalHandH: CGFloat = baseHandH * handXf.height
                    let partRotRad: CGFloat = CGFloat(handXf.rotDeg * .pi / 180.0)
                    let flipH: CGFloat = handXf.flipH ? -1.0 : 1.0
                    let flipV: CGFloat = handXf.flipV ? -1.0 : 1.0
                    let avgCurl: CGFloat = {
                        guard let hand = trackedHand, !hand.fingerCurls.isEmpty else { return 0.0 }
                        return CGFloat(hand.fingerCurls.reduce(0, +) / Float(hand.fingerCurls.count))
                    }()
                    let curlSquashY: CGFloat = 1.0 - (avgCurl * 0.16)

                    // Keep hand aligned with true wrist-to-finger axis; palm/back orientation swaps sprite or mirrors across finger axis!
                    let effectiveHandAngle: CGFloat = rawHandAngle

                    let hOff = puppet.partOffset(for: transformOwnerSlot)
                    let handPivotPt = CGPoint(x: wristStage.x + hOff.width * offsetUnit, y: wristStage.y + hOff.height * offsetUnit)
                    let worldHandRot: CGFloat = effectiveHandAngle + partRotRad
                    let defaultHandSignX: CGFloat = needsHandMirror ? -1.0 : 1.0

                    // When dedicated back-of-hand graphic is used, keep its natural orientation; otherwise mirror across finger axis!
                    let resolvedPalmFlipX: CGFloat = {
                        guard puppet.dynamicPalmFlip else { return 1.0 }
                        let persp = max(0.72, min(1.0, abs(palmSign) * 1.25))
                        if useBackGraphic {
                            return persp
                        }
                        let dir: CGFloat = (palmSign >= -0.06) ? 1.0 : -1.0
                        return dir * persp
                    }()
                    let finalFlipX: CGFloat = defaultHandSignX * resolvedPalmFlipX * flipH

                    let xfData = makeHandAnchoredTransform(
                        pivotStage: handPivotPt,
                        worldRotationRad: worldHandRot,
                        intrinsicRotationRad: intrinsicHandAngle,
                        flipX: finalFlipX,
                        flipY: flipV * curlSquashY,
                        pivotUV: wristUV,
                        width: finalHandW,
                        height: finalHandH
                    )
                    let drawRect = CGRect(x: 0, y: 0, width: finalHandW, height: finalHandH)
                    let interactiveSlot: PuppetPartSlot = isEditingBackSlot ? backSlot : side.handSlot
                    partsBySlot[side.handSlot] = PlacedStagePart(
                        slot: interactiveSlot,
                        image: handImg,
                        localBounds: drawRect,
                        localToStage: xfData.localToStage,
                        boxSize: xfData.boxSize,
                        boxToStage: xfData.boxToStage,
                        pivotInBox: xfData.pivotInBox
                    ) { context in
                        var handCtx = context
                        handCtx.concatenate(xfData.localToStage)
                        handCtx.draw(Image(nsImage: handImg), in: drawRect)
                    }

                    if let hand = trackedHand {
                        let visScale: CGFloat = size.height * CGFloat(puppet.handScale) * clampedScale * handDepthScale * 1.8
                        handChains.append((handPivotPt, hand, visScale))
                    }
                }
            }
        }

        // Strict Back-to-Front Layer Ordering from puppet.layerStack
        var orderedParts: [PlacedStagePart] = []
        for slot in puppet.layerStack.reversed() {
            if let part = partsBySlot[slot] {
                orderedParts.append(part)
            }
        }
        return StageLayoutResult(parts: orderedParts, stagePins: stagePins, trackedHandChains: handChains)
    }

    private func drawTrackedHandSkeletons(
        context: inout GraphicsContext,
        chains: [(wristStage: CGPoint, hand: TrackedHand, visualScale: CGFloat)]
    ) {
        let fingerChains: [[Int]] = [
            [0, 1, 2, 3, 4],
            [0, 5, 6, 7, 8],
            [0, 9, 10, 11, 12],
            [0, 13, 14, 15, 16],
            [0, 17, 18, 19, 20]
        ]
        for entry in chains {
            guard entry.hand.smoothedLandmarks.count >= 21 else { continue }
            let baseLm0 = entry.hand.smoothedLandmarks[0]
            for chain in fingerChains {
                for i in 0..<(chain.count - 1) {
                    let lmA = entry.hand.smoothedLandmarks[chain[i]]
                    let lmB = entry.hand.smoothedLandmarks[chain[i + 1]]
                    let ptA = CGPoint(
                        x: entry.wristStage.x + CGFloat(lmA.x - baseLm0.x) * entry.visualScale,
                        y: entry.wristStage.y + CGFloat(lmA.y - baseLm0.y) * entry.visualScale
                    )
                    let ptB = CGPoint(
                        x: entry.wristStage.x + CGFloat(lmB.x - baseLm0.x) * entry.visualScale,
                        y: entry.wristStage.y + CGFloat(lmB.y - baseLm0.y) * entry.visualScale
                    )
                    var linePath = Path()
                    linePath.move(to: ptA)
                    linePath.addLine(to: ptB)
                    context.stroke(linePath, with: .color(.orange.opacity(0.85)), lineWidth: 1.5)
                    drawStagePin(context: &context, at: ptB, color: .yellow)
                }
            }
        }
    }

    // MARK: - 2-Bone Inverse Kinematics & Limb Drawing Helpers

    private func solveTwoBoneIKElbow(
        shoulder: CGPoint,
        targetWrist: CGPoint,
        len1: CGFloat,
        len2: CGFloat,
        isLeftArm: Bool,
        poseShoulder: CGPoint? = nil,
        poseElbow: CGPoint? = nil,
        elbowPoleBias: CGFloat = 1.0
    ) -> CGPoint {
        let dx = targetWrist.x - shoulder.x
        let dy = targetWrist.y - shoulder.y
        let rawDist = max(0.0001, hypot(dx, dy))
        // Human Anatomy Constraints limit maximum arm extension so elbows retain natural bend without dog-legging
        let constraintLimit = 0.99 - CGFloat(puppet.humanAnatomyConstraints) * 0.04
        let maxReach = (len1 + len2) * constraintLimit
        let minReach = abs(len1 - len2) + min(4.0, (len1 + len2) * 0.04)
        let d = max(minReach, min(maxReach, rawDist))

        let baseAngle: CGFloat = atan2(dy, dx)
        let num: CGFloat = len1 * len1 + d * d - len2 * len2
        let den: CGFloat = max(0.000001, 2.0 * len1 * d)
        let cosA: CGFloat = num / den
        let clampedCos: CGFloat = max(-1.0, min(1.0, cosA))
        let bendAngle: CGFloat = CGFloat(acos(Double(clampedCos)))

        // Evaluate both circle-intersection elbow candidates (+bendAngle vs -bendAngle)
        let anglePlus = baseAngle + bendAngle
        let angleMinus = baseAngle - bendAngle
        let ptPlus = CGPoint(x: shoulder.x + cos(anglePlus) * len1, y: shoulder.y + sin(anglePlus) * len1)
        let ptMinus = CGPoint(x: shoulder.x + cos(angleMinus) * len1, y: shoulder.y + sin(angleMinus) * len1)

        // Human-physics outward-biased elbow pole: (outSign * 1.0, +0.42).
        // Keeps the resting/hip/chest zone (0°..135°) deep inside one continuous outward bend and
        // smoothly transitions across the chord via 3D humeral-roll foreshortening near ~157°.
        let outSign: CGFloat = isLeftArm ? -1.0 : 1.0
        let pLen = hypot(CGFloat(1.0), CGFloat(0.42))
        let clampedBias = max(-1.0, min(1.0, elbowPoleBias.isFinite ? elbowPoleBias : 1.0))
        let effectiveBias: CGFloat = abs(clampedBias) < 0.05 ? 1.0 : clampedBias
        var poleX: CGFloat = ((outSign * 1.0) / pLen) * effectiveBias
        var poleY: CGFloat = (0.42 / pLen) * effectiveBias

        // If Apple Vision body pose tracks the user's real shoulder and elbow, blend smoothly toward it
        if let pS = poseShoulder, let pE = poseElbow, hypot(pE.x - pS.x, pE.y - pS.y) > 14.0 {
            let trackDirX = pE.x - pS.x
            let trackDirY = pE.y - pS.y
            let anatomyWeight = CGFloat(puppet.humanAnatomyConstraints)
            let isImpossibleChickenWing = (trackDirY < -abs(trackDirX) * 0.35) || (outSign * trackDirX < -24.0 && trackDirY < 0)
            if !(isImpossibleChickenWing && anatomyWeight > 0.35) {
                let tLen = max(0.0001, hypot(trackDirX, trackDirY))
                let tx = trackDirX / tLen
                let ty = trackDirY / tLen
                let anatW = max(0.0, min(0.35, anatomyWeight * 0.35))
                let bx = tx * (1.0 - anatW) + poleX * anatW
                let by = ty * (1.0 - anatW) + poleY * anatW
                let bLen = hypot(bx, by)
                if bLen > 0.0001 {
                    poleX = bx / bLen
                    poleY = by / bLen
                }
            }
        }

        // Smooth C1 Hermite transition across the pole chord so the elbow NEVER snaps
        let chX = ptPlus.x - ptMinus.x
        let chY = ptPlus.y - ptMinus.y
        let chLen = hypot(chX, chY)
        if chLen < 0.00001 {
            return ptPlus
        }
        let s = (chX * poleX + chY * poleY) / chLen
        let transitionBand: CGFloat = 0.45
        let u = max(0.0, min(1.0, (s + transitionBand) / (2.0 * transitionBand)))
        let wPlus = u * u * (3.0 - 2.0 * u)
        return CGPoint(x: ptMinus.x + chX * wPlus, y: ptMinus.y + chY * wPlus)
    }

    private func drawStagePin(context: inout GraphicsContext, at pt: CGPoint, color: Color) {
        let r = CGRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9)
        context.fill(Path(ellipseIn: r), with: .color(color))
        context.stroke(Path(ellipseIn: r), with: .color(.black), lineWidth: 1.5)
    }
}

// MARK: - Full 2D Puppet Studio View (Instructions + Undo/Redo + Pin Rigging Editor + Live Stage)

public struct PuppetStudioView: View {
    @ObservedObject public var puppet: PuppetController
    @ObservedObject public var anim: PuppetAnimationController
    @ObservedObject public var tracker: HolisticTracker
    public var ndiSender: NDISenderService? = nil
    public var onOpenFullStage: (() -> Void)? = nil
    public var onOpenAnimationTab: (() -> Void)? = nil
    @State private var sidebarTab: Int = 0 // 0: Rigging & Sprites, 1: Proportions & Motion
    @State private var sidebarWidth: CGFloat = 390
    @State private var bottomStripHeight: CGFloat = 155
    @State private var cameraStripWidth: CGFloat = 250

    public init(
        puppet: PuppetController,
        tracker: HolisticTracker,
        ndiSender: NDISenderService? = nil,
        onOpenFullStage: (() -> Void)? = nil,
        onOpenAnimationTab: (() -> Void)? = nil
    ) {
        self.puppet = puppet
        self.anim = puppet.animationController
        self.tracker = tracker
        self.ndiSender = ndiSender
        self.onOpenFullStage = onOpenFullStage
        self.onOpenAnimationTab = onOpenAnimationTab
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            studioTopActionRow

            if puppet.showGuideBanner {
                guideBanner
            }

            GeometryReader { geo in
                let maxSidebarW = max(300, min(640, geo.size.width * 0.55))
                let clampedSidebarW = max(300, min(maxSidebarW, sidebarWidth))
                let maxBottomH = max(110, min(320, geo.size.height * 0.45))
                let clampedBottomH = max(110, min(maxBottomH, bottomStripHeight))

                HStack(alignment: .top, spacing: 0) {
                    // Main Hero: Resizable Puppet Stage + Bottom Camera & Telemetry Strip
                    VStack(alignment: .leading, spacing: 0) {
                        PuppetStageView(
                            puppet: puppet,
                            frame: tracker.latestFrame,
                            isCalibrated: tracker.calibrationBaseline.isCalibrated,
                            onCalibrate: { tracker.calibrateNeutralFace() },
                            onToggleFullStage: onOpenFullStage,
                            calibrationBaseline: tracker.calibrationBaseline,
                            calibrationCountdown: tracker.calibrationCountdown,
                            poseCountdownSeconds: $tracker.settings.poseCountdownSeconds,
                            onCountdownCalibrate: { tracker.startCountdownCalibration(seconds: tracker.settings.poseCountdownSeconds) },
                            ndiSender: ndiSender
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        // Horizontal Resizer between Stage & Bottom Camera/Telemetry Strip
                        ZStack {
                            Color.clear
                            Capsule()
                                .fill(Color.white.opacity(0.20))
                                .frame(width: 44, height: 3.5)
                        }
                        .frame(height: 10)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 1)
                                .onChanged { val in
                                    bottomStripHeight = max(110, min(maxBottomH, bottomStripHeight - val.translation.height))
                                }
                        )
                        .onHover { inside in
                            if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
                        }

                        // Resizable Bottom Strip: Camera + Telemetry (Viseme lives quietly here!)
                        HStack(spacing: 0) {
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
                            .frame(width: max(160, min(520, cameraStripWidth)))

                            // Vertical Resizer between Camera & Telemetry
                            ZStack {
                                Color.clear
                                Capsule()
                                    .fill(Color.white.opacity(0.20))
                                    .frame(width: 3.5, height: 36)
                            }
                            .frame(width: 10)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 1)
                                    .onChanged { val in
                                        cameraStripWidth = max(160, min(520, cameraStripWidth + val.translation.width))
                                    }
                            )
                            .onHover { inside in
                                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                            }

                            liveExpressionMonitorCard
                        }
                        .frame(height: clampedBottomH)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Vertical Resizer between Stage Column & Inspector Sidebar
                    ZStack {
                        Color.clear
                        Capsule()
                            .fill(Color.white.opacity(0.20))
                            .frame(width: 3.5, height: 48)
                    }
                    .frame(width: 12)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 1)
                            .onChanged { val in
                                sidebarWidth = max(300, min(maxSidebarW, sidebarWidth - val.translation.width))
                            }
                    )
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }

                    // Right Sidebar: Clean 2-Tab Inspector (Rigging & Sprites / Proportions & Motion)
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("", selection: $sidebarTab) {
                            Text("Rigging & Sprites").tag(0)
                            Text("Proportions & Motion").tag(1)
                        }
                        .pickerStyle(.segmented)

                        if sidebarTab == 0 {
                            ScrollView(.vertical, showsIndicators: true) {
                                VStack(spacing: 12) {
                                    categoryAndPartSelectorBar
                                    PuppetPinEditorCanvas(puppet: puppet, slot: puppet.selectedSlot)
                                    partInspectorCard
                                }
                            }
                        } else {
                            ScrollView(.vertical, showsIndicators: true) {
                                VStack(spacing: 12) {
                                    deformationSlidersCard
                                }
                            }
                        }
                    }
                    .frame(width: clampedSidebarW)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: - Studio Top Toolbar (Semantic Colors: Green=Files, Amber=Imports, Indigo=Animation, Teal=Rigging, Gray=Utils)

    private var studioTopActionRow: some View {
        HStack(spacing: 10) {
            // File Ops (Emerald Green): New Puppet
            Button {
                puppet.showNewPuppetModal = true
            } label: {
                Label("New Puppet…", systemImage: "plus.circle.fill")
                    .font(.system(size: 11.5, weight: .bold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .controlSize(.small)
            .keyboardShortcut("n", modifiers: .command)
            .help("Create a new character from PSD, sprite sheet, or blank rig (⌘N)")

            // Animation Tab Shortcut (Indigo/Violet; Red when recording)
            Button {
                if let onOpenAnimationTab {
                    onOpenAnimationTab()
                } else {
                    anim.isTimelineDrawerOpen.toggle()
                }
            } label: {
                Label("Animate", systemImage: "timeline.selection")
                    .font(.system(size: 11.5, weight: .bold))
            }
            .buttonStyle(.borderedProminent)
            .tint(anim.isRecording ? .red : Color.indigo)
            .controlSize(.small)
            .keyboardShortcut("t", modifiers: .command)
            .help("Open Animation Timeline tab (⌘T)")

            HStack(spacing: 6) {
                Image(systemName: "theatermasks.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Color.teal)
                TextField("Character Name", text: $puppet.characterName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 135)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            Divider()
                .frame(height: 18)
                .overlay(Color.white.opacity(0.12))

            // Utilities (Neutral Gray): Undo & Redo
            Button {
                puppet.undo()
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!puppet.canUndo)
            .help("Undo last edit (⌘Z)")

            Button {
                puppet.redo()
            } label: {
                Label("Redo", systemImage: "arrow.uturn.forward")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(!puppet.canRedo)
            .help("Redo last undone edit (⇧⌘Z)")

            // File Ops (Emerald Green): Save Character Package
            Button {
                puppet.exportCharacterPackage()
            } label: {
                Label("Save Character…", systemImage: "externaldrive.fill.badge.checkmark")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .controlSize(.small)
            .help("Save character package with all custom sprites & rig coordinates (⌘S)")

            // File Ops Menu (Load / Export / Save Status)
            Menu {
                Button {
                    puppet.importRigFromFile()
                } label: {
                    Label("Load Character / Rig (.puppet.json)… (⌘O)", systemImage: "folder")
                }
                .keyboardShortcut("o", modifiers: .command)

                Button {
                    puppet.exportCharacterPackage()
                } label: {
                    Label("Save Character Package… (⌘S)", systemImage: "externaldrive.fill.badge.checkmark")
                }

                Button {
                    puppet.exportRigOnly()
                } label: {
                    Label("Export Rig Only (Coordinates Only)… (⌥⌘S)", systemImage: "slider.horizontal.3")
                }

                Divider()

                Button(role: .destructive) {
                    puppet.resetPinsToDefault()
                } label: {
                    Label("Reset Pins to Defaults", systemImage: "arrow.counterclockwise")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.green)
                    Text("Files")
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
            .fixedSize()
            .help("\(puppet.lastSavedStatus) — Click to load, save, or export character packages")

            // Asset Imports (Amber / Orange): Import PSD & Paper Puppet Sheet
            Button {
                puppet.showPSDImporter = true
            } label: {
                Label("Import PSD…", systemImage: "photo.stack.fill")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
            .help("Import layered Photoshop / Procreate PSD character (⇧⌘I)")

            Button {
                puppet.showSheetImporter = true
            } label: {
                Label("Paper Puppet Sheet", systemImage: "scissors")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
            .help("Import a single cut-out sheet image where each body part is clickable, or copy instructions for a designer / AI generator")

            // Live Smoothing Slider
            HStack(spacing: 5) {
                Image(systemName: "waveform.path")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.teal)
                Text("Smoothing")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Slider(value: $tracker.settings.smoothing, in: 0.0...0.90)
                    .frame(width: 70)
                    .controlSize(.mini)
                Text(String(format: "%.0f%%", tracker.settings.smoothing * 100))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }

            Spacer()

            Button {
                puppet.showGuideBanner.toggle()
            } label: {
                Label(puppet.showGuideBanner ? "Hide Guide" : "Show Guide", systemImage: "questionmark.circle")
                    .font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - In-App Step-by-Step Guide Banner

    private var guideBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles.rectangle.stack.fill")
                        .foregroundStyle(Color.teal)
                    Text("How to Rig & Animate Your 2D Character")
                        .font(.system(size: 13, weight: .bold))
                }
                Spacer()
                Text("Tip: Double-click any pin in the Rigging Editor to reset it to its default position · Use ⌘Z / ⇧⌘Z to Undo/Redo")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.teal)
            }

            HStack(alignment: .top, spacing: 10) {
                GuideStepBox(
                    number: "1",
                    title: "Load Paper Sheet or Drop PNGs",
                    text: "Import a front-facing Paper Puppet Sheet to cut out parts automatically, or drag your own transparent PNGs into any part slot."
                )
                GuideStepBox(
                    number: "2",
                    title: "Place Control Pins",
                    text: "Drag pins onto joints & facial features. Double-click any pin to snap it back to its default position. Full Undo (⌘Z) & Redo (⇧⌘Z) are supported."
                )
                GuideStepBox(
                    number: "3",
                    title: "Nose, Eyes & 2.5D Turn",
                    text: "The Nose layer shifts furthest during 2.5D head turns, Eyes wink independently (Left/Right), and the Torso, Shoulders & Tail follow your 2.5D rotation."
                )
                GuideStepBox(
                    number: "4",
                    title: "Natural Hands & Depth",
                    text: "Hands match your real height relative to your head, grow larger when closer to the camera, and flip horizontally when you turn your palm vs. back-of-hand!"
                )
            }
        }
        .padding(14)
        .background(Color.teal.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.teal.opacity(0.3), lineWidth: 1)
        )
    }

    private var categoryAndPartSelectorBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(PuppetPartCategory.allCases) { cat in
                    let isCat = (puppet.selectedCategory == cat)
                    Button {
                        puppet.selectedCategory = cat
                        if let firstSlot = PuppetPartSlot.allCases.first(where: { $0.category == cat }) {
                            puppet.selectedSlot = firstSlot
                            puppet.showStageTransformBox = puppet.isStageLayerSlot(firstSlot)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: cat.icon)
                                .font(.system(size: 11))
                            Text(cat.rawValue)
                                .font(.system(size: 11.5, weight: isCat ? .bold : .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(isCat ? Color.teal : Color.white.opacity(0.06))
                        .foregroundStyle(isCat ? Color.black : Color.secondary)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(PuppetPartSlot.allCases.filter { $0.category == puppet.selectedCategory }) { slot in
                        let isSelected = (puppet.selectedSlot == slot)
                        let isEnabled = (puppet.partEnabled[slot] ?? false)
                        Button {
                            puppet.selectedSlot = slot
                            puppet.showStageTransformBox = puppet.isStageLayerSlot(slot)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: slot.systemIcon)
                                    .font(.system(size: 11))
                                Text(slot.title)
                                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                                Circle()
                                    .fill(isEnabled ? Color.teal : Color.gray.opacity(0.4))
                                    .frame(width: 6, height: 6)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(isSelected ? Color.teal.opacity(0.22) : Color.white.opacity(0.05))
                            .foregroundStyle(isSelected ? Color.teal : Color.primary)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(isSelected ? Color.teal.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var animationStyleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "wand.and.stars")
                    .foregroundStyle(Color.teal)
                Text("Eyes & Mouth Animation Mode")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("EYES (INDEPENDENT LEFT/RIGHT WINK & BLINK)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Picker("", selection: $puppet.eyeAnimationMode) {
                    ForEach(EyeAnimationMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
            }

            HStack {
                Toggle("Periodic Auto-Blink (Every ~3.8s)", isOn: $puppet.autoBlinkEnabled)
                    .font(.system(size: 11))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Spacer()
            }

            PuppetSliderRow(label: "WINK / BLINK THRESHOLD", value: $puppet.blinkThreshold, range: 0.20...0.80)

            Divider().overlay(Color.white.opacity(0.08))

            VStack(alignment: .leading, spacing: 4) {
                Text("MOUTH & SPEECH VISEMES (AH / OH / EE / M)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Picker("", selection: $puppet.mouthAnimationMode) {
                    ForEach(MouthAnimationMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
            }
        }
        .padding(13)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var liveExpressionMonitorCard: some View {
        let fm = tracker.latestFrame.faceMetrics
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("LIVE FACE, WINK & VISEME METERS")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(fm.viseme.rawValue)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(Color.orange)
            }

            ExpressionBarRow(label: "Mouth / Jaw Open", value: Double(fm.mouthOpen), color: .orange)
            ExpressionBarRow(label: "Smile / Width (Ee)", value: Double(fm.mouthSmile), color: .green)
            ExpressionBarRow(label: "Left Eye Wink", value: Double(fm.eyeBlinkL), color: .yellow)
            ExpressionBarRow(label: "Right Eye Wink", value: Double(fm.eyeBlinkR), color: .yellow)
            ExpressionBarRow(label: "Eyebrows Raise", value: Double(fm.browRaise), color: .cyan)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var partInspectorCard: some View {
        let slot = puppet.selectedSlot
        let pins = puppet.pinsBySlot[slot] ?? []
        let hasImage = puppet.partImages[slot] != nil

        return VStack(alignment: .leading, spacing: 10) {
            partHeaderSection(slot: slot)
            partDepthSection(slot: slot)
            partSpriteRow(slot: slot, hasImage: hasImage)
            partTransformSection(slot: slot)
            partPinsSection(slot: slot, pins: pins)
        }
        .padding(13)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func partHeaderSection(slot: PuppetPartSlot) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Image(systemName: slot.systemIcon)
                    .foregroundStyle(Color.teal)
                Text(slot.title)
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Toggle("", isOn: Binding(
                    get: { puppet.partEnabled[slot] ?? true },
                    set: { newVal in
                        puppet.recordUndoSnapshot()
                        puppet.partEnabled[slot] = newVal
                        puppet.saveCurrentPresetState()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            Text(slot.subtitle)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func partDepthSection(slot: PuppetPartSlot) -> some View {
        let visibleStack = puppet.layerStack.filter { s in
            (puppet.partEnabled[s] == true && puppet.partImages[s] != nil) || s == slot
        }

        if puppet.isStageLayerSlot(slot) {
            let visibleIdx = visibleStack.firstIndex(of: slot) ?? 0
            let canFwd = visibleIdx > 0
            let canBack = visibleIdx < max(0, visibleStack.count - 1)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("LAYER ORDER (FRONT → BACK)")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("#\(visibleIdx + 1) of \(visibleStack.count)")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.teal)
                }

                // Quick reorder buttons for the selected part
                HStack(spacing: 5) {
                    Button {
                        puppet.moveLayerToFront(slot)
                    } label: {
                        Label("Front", systemImage: "square.3.layers.3d.top.filled")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!canFwd)
                    .help("Bring to very front")

                    Button {
                        if visibleIdx > 0 {
                            let targetSlot = visibleStack[visibleIdx - 1]
                            let targetFullIdx = puppet.frontToBackIndex(for: targetSlot)
                            puppet.moveLayer(slot, toIndex: targetFullIdx)
                        }
                    } label: {
                        Label("Forward", systemImage: "arrow.up")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!canFwd)
                    .help("Move 1 layer forward (closer)")

                    Button {
                        if visibleIdx + 1 < visibleStack.count {
                            let targetSlot = visibleStack[visibleIdx + 1]
                            let targetFullIdx = puppet.frontToBackIndex(for: targetSlot)
                            puppet.moveLayer(slot, toIndex: targetFullIdx)
                        }
                    } label: {
                        Label("Back", systemImage: "arrow.down")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!canBack)
                    .help("Move 1 layer backward (behind)")

                    Button {
                        puppet.moveLayerToBack(slot)
                    } label: {
                        Label("Bottom", systemImage: "square.3.layers.3d.bottom.filled")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(!canBack)
                    .help("Send to very back")
                }

                // Compact Front -> Back layer stack list (e.g. Thigh > Shin > Foot)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(visibleStack.enumerated()), id: \.element) { idx, layerSlot in
                            let isCurrent = (layerSlot == slot)
                            HStack(spacing: 6) {
                                Text("\(idx + 1)")
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16, alignment: .trailing)

                                Image(systemName: layerSlot.systemIcon)
                                    .font(.system(size: 10))
                                    .foregroundStyle(isCurrent ? Color.teal : Color.secondary)

                                Text(layerSlot.title)
                                    .font(.system(size: 10.5, weight: isCurrent ? .bold : .regular))
                                    .foregroundStyle(isCurrent ? Color.white : Color.secondary)
                                    .lineLimit(1)

                                Spacer()

                                Button {
                                    if idx > 0 {
                                        let targetFullIdx = puppet.frontToBackIndex(for: visibleStack[idx - 1])
                                        puppet.moveLayer(layerSlot, toIndex: targetFullIdx)
                                    }
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.system(size: 9, weight: .bold))
                                        .frame(width: 18, height: 16)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(idx > 0 ? Color.primary.opacity(0.85) : Color.secondary.opacity(0.25))
                                .disabled(idx == 0)

                                Button {
                                    if idx + 1 < visibleStack.count {
                                        let targetFullIdx = puppet.frontToBackIndex(for: visibleStack[idx + 1])
                                        puppet.moveLayer(layerSlot, toIndex: targetFullIdx)
                                    }
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 9, weight: .bold))
                                        .frame(width: 18, height: 16)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(idx + 1 < visibleStack.count ? Color.primary.opacity(0.85) : Color.secondary.opacity(0.25))
                                .disabled(idx + 1 >= visibleStack.count)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(isCurrent ? Color.teal.opacity(0.22) : Color.white.opacity(0.02))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                puppet.selectedCategory = layerSlot.category
                                puppet.selectedSlot = layerSlot
                                puppet.showStageTransformBox = true
                            }
                        }
                    }
                }
                .frame(height: min(145, max(54, CGFloat(visibleStack.count) * 24 + 4)))
                .padding(4)
                .background(Color.black.opacity(0.25))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            Divider().overlay(Color.white.opacity(0.08))
        }
    }

    private func partSpriteRow(slot: PuppetPartSlot, hasImage: Bool) -> some View {
        HStack(spacing: 8) {
            if let img = puppet.partImages[slot] {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 36, height: 36)
                    .background(Color.black.opacity(0.4))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(puppet.partFileNames[slot] ?? "Default Graphic")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                Text(hasImage ? "Active Sprite Graphic" : "Using built-in demo graphic")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }
            Spacer()

            PuppetPartReplaceMenu(puppet: puppet, slot: slot)
                .menuStyle(.borderedButton)
                .controlSize(.mini)
                .tint(.teal)

            if hasImage {
                Button(role: .destructive) {
                    puppet.removePartImage(slot: slot)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .tint(.red)
                .help("Clear this sprite graphic")
            }
        }
        .padding(6)
        .background(Color.white.opacity(0.03))
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func partTransformSection(slot: PuppetPartSlot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("PART SCALE, ROTATION & OFFSET")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.secondary)

            HStack {
                Text("Width")
                    .font(.system(size: 10.5))
                    .frame(width: 48, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { puppet.partWidthScale[slot] ?? 1.0 },
                        set: { puppet.setPartWidth($0, for: slot) }
                    ),
                    in: 0.25...3.00,
                    onEditingChanged: { editing in
                        if editing { puppet.recordUndoSnapshot() }
                    }
                )
                .controlSize(.mini)
                ScrubbableFloatBadge(
                    value: Binding(
                        get: { puppet.partWidthScale[slot] ?? 1.0 },
                        set: { puppet.setPartWidth($0, for: slot) }
                    ),
                    range: 0.25...3.00,
                    stepPerPt: 0.006,
                    suffix: "x",
                    decimals: 2,
                    onBeginEdit: { puppet.recordUndoSnapshot() }
                )
                Button {
                    puppet.recordUndoSnapshot()
                    puppet.setPartWidth(1.0, for: slot)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 9))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Reset width to 1.0x")
            }

            HStack {
                Text("Height")
                    .font(.system(size: 10.5))
                    .frame(width: 48, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { puppet.partHeightScale[slot] ?? 1.0 },
                        set: { puppet.setPartHeight($0, for: slot) }
                    ),
                    in: 0.25...3.00,
                    onEditingChanged: { editing in
                        if editing { puppet.recordUndoSnapshot() }
                    }
                )
                .controlSize(.mini)
                ScrubbableFloatBadge(
                    value: Binding(
                        get: { puppet.partHeightScale[slot] ?? 1.0 },
                        set: { puppet.setPartHeight($0, for: slot) }
                    ),
                    range: 0.25...3.00,
                    stepPerPt: 0.006,
                    suffix: "x",
                    decimals: 2,
                    onBeginEdit: { puppet.recordUndoSnapshot() }
                )
                Button {
                    puppet.recordUndoSnapshot()
                    puppet.setPartHeight(1.0, for: slot)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 9))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Reset height to 1.0x")
            }

            HStack {
                Text("Rotate")
                    .font(.system(size: 10.5))
                    .frame(width: 48, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { puppet.partRotationOffset[slot] ?? 0.0 },
                        set: { puppet.setPartRotationDegrees($0, for: slot) }
                    ),
                    in: -180.0...180.0,
                    onEditingChanged: { editing in
                        if editing { puppet.recordUndoSnapshot() }
                    }
                )
                .controlSize(.mini)
                ScrubbableFloatBadge(
                    value: Binding(
                        get: { puppet.partRotationOffset[slot] ?? 0.0 },
                        set: { puppet.setPartRotationDegrees($0, for: slot) }
                    ),
                    range: -180.0...180.0,
                    stepPerPt: 0.35,
                    suffix: "°",
                    decimals: 1,
                    signed: true,
                    onBeginEdit: { puppet.recordUndoSnapshot() }
                )
                Button {
                    puppet.recordUndoSnapshot()
                    puppet.setPartRotationDegrees(0.0, for: slot)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 9))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Reset rotation to 0°")
            }

            HStack(spacing: 8) {
                Button {
                    puppet.togglePartFlipH(slot)
                } label: {
                    Label("Flip H", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                        .font(.system(size: 10, weight: puppet.isPartFlippedH(slot) ? .bold : .regular))
                }
                .buttonStyle(.bordered)
                .tint(puppet.isPartFlippedH(slot) ? .teal : .gray)
                .controlSize(.mini)

                Button {
                    puppet.togglePartFlipV(slot)
                } label: {
                    Label("Flip V", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down")
                        .font(.system(size: 10, weight: puppet.isPartFlippedV(slot) ? .bold : .regular))
                }
                .buttonStyle(.bordered)
                .tint(puppet.isPartFlippedV(slot) ? .teal : .gray)
                .controlSize(.mini)

                Spacer()

                Button("Reset Transform") {
                    puppet.resetPartTransform(for: slot)
                }
                .font(.system(size: 9.5))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            // Follow IK Switches: control whether attached child limbs follow Move / Rotate
            HStack(spacing: 6) {
                Text("Follow Chain")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Toggle(isOn: $puppet.followChildrenOnMove) {
                    Label("Move IK", systemImage: puppet.followChildrenOnMove ? "link" : "link.badge.minus")
                        .font(.system(size: 9.5, weight: puppet.followChildrenOnMove ? .semibold : .regular))
                }
                .toggleStyle(.button)
                .controlSize(.mini)
                .tint(puppet.followChildrenOnMove ? .teal : .gray)
                .help("When ON, moving Torso, Pelvis, Upper Arm, Forearm, Thigh, or Shin moves attached child limbs together")

                Toggle(isOn: $puppet.followChildrenOnRotate) {
                    Label("Rotate IK", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 9.5, weight: puppet.followChildrenOnRotate ? .semibold : .regular))
                }
                .toggleStyle(.button)
                .controlSize(.mini)
                .tint(puppet.followChildrenOnRotate ? .teal : .gray)
                .help("When ON, rotating a parent part swings attached child limbs; turn OFF to rotate only this part locally")
            }

            if slot == .head {
                Divider().overlay(Color.white.opacity(0.08))
                Toggle(isOn: $puppet.jawWarpEnabled) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Jaw Stretch Warp (Speech)")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Uncheck for rigid robot, skull, or mask heads")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
            }
        }
    }

    private func partPinsSection(slot: PuppetPartSlot, pins: [PuppetControlPin]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider().overlay(Color.white.opacity(0.08))

            DisclosureGroup {
                VStack(spacing: 4) {
                    ForEach(pins) { pin in
                        let isSelected = (puppet.selectedPinId == pin.id)
                        HStack(spacing: 6) {
                            Circle()
                                .fill(isSelected ? Color.yellow : Color.teal)
                                .frame(width: isSelected ? 8 : 6, height: isSelected ? 8 : 6)
                            Text(pin.name)
                                .font(.system(size: 10.5, weight: isSelected ? .bold : .medium))
                                .foregroundStyle(isSelected ? Color.yellow : Color.primary)
                            Spacer()
                            Text(String(format: "(%.2f, %.2f)", pin.x, pin.y))
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Button {
                                puppet.resetSinglePinToDefault(slot: slot, id: pin.id)
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                        .padding(.horizontal, 4)
                        .background(isSelected ? Color.yellow.opacity(0.12) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            puppet.selectedPinId = pin.id
                        }
                    }
                }
                .padding(.top, 4)
            } label: {
                HStack {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.teal)
                    Text("Pins (\(pins.count)) — Drag on Canvas")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Button {
                        puppet.resetPinsToDefault(for: slot)
                    } label: {
                        Text("Reset Pins")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
    }

    private func openPNGFilePicker(for slot: PuppetPartSlot) {
        let panel = NSOpenPanel()
        panel.title = "Import Graphic for \(slot.title)"
        panel.allowedContentTypes = [.png, .jpeg, .tiff, UTType(filenameExtension: "webp")].compactMap { $0 }
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            puppet.loadImage(from: url, for: slot)
        }
    }

    private var deformationSlidersCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(Color.teal)
                Text("Puppet Proportions & 2.5D Motion")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
            }

            PuppetSliderRow(label: "CHARACTER SCALE", value: $puppet.characterScale, range: 0.15...0.65, onBeginEdit: { puppet.recordUndoSnapshot() })
            PuppetSliderRow(label: "HAND SCALE (ZOOM)", value: $puppet.handScale, range: 0.04...0.45, onBeginEdit: { puppet.recordUndoSnapshot() })
            PuppetSliderRow(label: "HAND & ARM DEPTH PERSPECTIVE", value: $puppet.handDepthScaleAmount, range: 0.0...2.0, onBeginEdit: { puppet.recordUndoSnapshot() })
            PuppetSliderRow(label: "ARM LENGTH (EXTEND / SHORTEN)", value: $puppet.armLengthScale, range: 0.40...1.80, onBeginEdit: { puppet.recordUndoSnapshot() })
            PuppetSliderRow(label: "HAND-LED REACH / EXAGGERATION", value: $puppet.armReachExaggeration, range: 0.0...2.0, onBeginEdit: { puppet.recordUndoSnapshot() })
            PuppetSliderRow(label: "ARM WIDTH (SLIM / WIDE)", value: $puppet.armThicknessScale, range: 0.30...1.60, onBeginEdit: { puppet.recordUndoSnapshot() })
            PuppetSliderRow(label: "LEG LENGTH (EXTEND / SHORTEN)", value: $puppet.legLengthScale, range: 0.40...1.80, onBeginEdit: { puppet.recordUndoSnapshot() })
            PuppetSliderRow(label: "LEG WIDTH (SLIM / WIDE)", value: $puppet.legThicknessScale, range: 0.30...1.60, onBeginEdit: { puppet.recordUndoSnapshot() })
            PuppetSliderRow(label: "EYE SPRITE SCALE", value: $puppet.eyeSpriteScale, range: 0.30...2.20, onBeginEdit: { puppet.recordUndoSnapshot() })
            PuppetSliderRow(label: "NOSE SPRITE SCALE", value: $puppet.noseSpriteScale, range: 0.30...2.20, onBeginEdit: { puppet.recordUndoSnapshot() })
            PuppetSliderRow(label: "MOUTH SPRITE SCALE", value: $puppet.mouthSpriteScale, range: 0.30...2.20, onBeginEdit: { puppet.recordUndoSnapshot() })
            PuppetSliderRow(label: "PUPPET / TORSO FOLLOWS HEAD", value: $puppet.headMoveAmount, range: 0...2.5)
            PuppetSliderRow(label: "HEAD / CAMERA DEPTH SCALE", value: $puppet.headScaleAmount, range: 0...1.5)
            PuppetSliderRow(label: "HEAD TILT (ROLL)", value: $puppet.headTiltAmount, range: 0...2.0)
            PuppetSliderRow(label: "2.5D HEAD TURN PARALLAX", value: $puppet.headTurnParallax, range: 0...2.5)
            PuppetSliderRow(label: "2.5D BODY & PELVIS PARALLAX", value: $puppet.bodyTurnAmount, range: 0...2.5)
            PuppetSliderRow(label: "JAW OPEN STRETCH", value: $puppet.jawWarpAmount, range: 0...2.5)
            PuppetSliderRow(label: "EYEBROW / EAR LIFT", value: $puppet.browWarpAmount, range: 0...2.5)
            PuppetSliderRow(label: "HUMAN ANATOMY CONSTRAINTS", value: $puppet.humanAnatomyConstraints, range: 0.0...1.0)

            Toggle("Dynamic Palm Flip (Auto-Detect)", isOn: $puppet.dynamicPalmFlip)
                .font(.system(size: 11))
                .toggleStyle(.checkbox)
                .help("When checked, palm orientation flips dynamically from camera 3D palm normal. When unchecked, orientation stays strictly locked to your Flip H button.")

            VStack(alignment: .leading, spacing: 4) {
                Text("STAGE BACKGROUND")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Picker("", selection: $puppet.stageBackground) {
                    ForEach(PuppetStageBackground.allCases) { bg in
                        Text(bg.label).tag(bg)
                    }
                }
                .labelsHidden()
            }
        }
        .padding(13)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct ScrubbableFloatBadge: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let stepPerPt: Double
    let suffix: String
    let decimals: Int
    var signed: Bool = false
    var onBeginEdit: () -> Void = {}

    @State private var isEditingText: Bool = false
    @State private var draftText: String = ""
    @State private var dragStartValue: Double? = nil
    @FocusState private var fieldFocused: Bool

    var body: some View {
        Group {
            if isEditingText {
                TextField("", text: $draftText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10, design: .monospaced))
                    .multilineTextAlignment(.trailing)
                    .frame(width: 48)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.black.opacity(0.45))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.teal, lineWidth: 1))
                    .focused($fieldFocused)
                    .onSubmit { commitDraft() }
                    .onExitCommand { isEditingText = false }
                    .onChange(of: fieldFocused) { _, focused in
                        if !focused && isEditingText { commitDraft() }
                    }
            } else {
                Text(formattedText)
                    .font(.system(size: 10, design: .monospaced))
                    .frame(width: 48, alignment: .trailing)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        draftText = String(format: "%.\(decimals)f", value)
                        isEditingText = true
                        DispatchQueue.main.async { fieldFocused = true }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { drag in
                                if dragStartValue == nil {
                                    onBeginEdit()
                                    dragStartValue = value
                                }
                                let base = dragStartValue ?? value
                                let next = base + Double(drag.translation.width) * stepPerPt
                                value = min(range.upperBound, max(range.lowerBound, next))
                            }
                            .onEnded { _ in
                                dragStartValue = nil
                            }
                    )
                    .help("Drag left/right to scrub, or click to type exact value")
            }
        }
    }

    private var formattedText: String {
        if signed {
            return String(format: "%+.\(decimals)f%@", value, suffix)
        } else {
            return String(format: "%.\(decimals)f%@", value, suffix)
        }
    }

    private func commitDraft() {
        let cleaned = draftText
            .replacingOccurrences(of: suffix, with: "")
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Double(cleaned) {
            onBeginEdit()
            value = min(range.upperBound, max(range.lowerBound, parsed))
        }
        isEditingText = false
    }
}

// MARK: - Interactive Pin Placement Canvas (Drag & Drop PNG + Double-Click Pin Reset + Undo Support)

public struct PuppetPinEditorCanvas: View {
    @ObservedObject public var puppet: PuppetController
    public let slot: PuppetPartSlot
    @State private var activePinId: String? = nil
    @State private var selectedPinId: String? = nil
    @State private var didRecordDragUndo: Bool = false
    @State private var didRecordNudgeUndo: Bool = false
    @State private var dragStartPartWidth: Double? = nil
    @State private var didRecordRotHandleUndo: Bool = false
    @State private var isDropTargeted: Bool = false
    @State private var editorZoom: CGFloat = 1.0
    @State private var editorPan: CGSize = .zero
    @GestureState private var editorPanDrag: CGSize = .zero
    @State private var showPinTags: Bool = true
    @State private var keyMonitor: Any? = nil

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            canvasHeader

            GeometryReader { geo in
                editorCanvasContent(size: geo.size)
            }
            .frame(minHeight: 380)

            pinSelectionStatusBar
        }
        .padding(12)
        .background(Color.white.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .onChange(of: slot) {
            editorZoom = 1.0
            editorPan = .zero
            didRecordNudgeUndo = false
            let pins = puppet.pinsBySlot[slot] ?? []
            if let curId = selectedPinId ?? puppet.selectedPinId, pins.contains(where: { $0.id == curId }) {
                selectedPinId = curId
            } else {
                selectedPinId = pins.first?.id
            }
        }
        .onChange(of: selectedPinId) {
            didRecordNudgeUndo = false
        }
        .onChange(of: puppet.selectedPinId) {
            didRecordNudgeUndo = false
            if let pid = puppet.selectedPinId, (puppet.pinsBySlot[slot] ?? []).contains(where: { $0.id == pid }) {
                selectedPinId = pid
            }
        }
        .onAppear {
            if selectedPinId == nil {
                selectedPinId = puppet.selectedPinId ?? puppet.pinsBySlot[slot]?.first?.id
            }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard (NSApp.keyWindow?.sheets.isEmpty ?? true), NSApp.modalWindow == nil else {
                    return event
                }
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    return event
                }
                let code = event.keyCode
                let dx: CGFloat
                let dy: CGFloat
                switch code {
                case 123: dx = -1; dy = 0 // Left
                case 124: dx = 1; dy = 0  // Right
                case 125: dx = 0; dy = 1  // Down
                case 126: dx = 0; dy = -1 // Up
                default:
                    return event
                }
                guard let pins = puppet.pinsBySlot[slot], !pins.isEmpty else { return event }
                let targetId = selectedPinId ?? puppet.selectedPinId
                guard let pin = pins.first(where: { $0.id == targetId }) else { return event }

                let mods = event.modifierFlags
                let step: CGFloat = mods.contains(.shift) ? 0.012 : (mods.contains(.option) ? 0.0008 : 0.0025)
                if !didRecordNudgeUndo {
                    puppet.recordUndoSnapshot()
                    didRecordNudgeUndo = true
                }
                selectedPinId = pin.id
                puppet.selectedPinId = pin.id
                puppet.updatePin(slot: slot, id: pin.id, to: CGPoint(x: pin.x + dx * step, y: pin.y + dy * step))
                return nil
            }
        }
        .onDisappear {
            if let monitor = keyMonitor {
                NSEvent.removeMonitor(monitor)
                keyMonitor = nil
            }
        }
    }

    private var canvasHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Rigging Editor: \(slot.title)")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Click a pin to select (yellow), drag pins or nudge with Arrow keys, double-click to reset")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()

                PuppetPartReplaceMenu(puppet: puppet, slot: slot, title: "Replace…", font: .system(size: 11, weight: .semibold))
                    .menuStyle(.borderedButton)
                    .tint(.teal)
                    .controlSize(.small)
                    .fixedSize()

                if puppet.partImages[slot] != nil {
                    Button(role: .destructive) {
                        puppet.removePartImage(slot: slot)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                    .help("Clear this part sprite")
                }
            }

            HStack(spacing: 6) {
                HStack(spacing: 3) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.12)) {
                            editorZoom = max(1.0, editorZoom - 0.5)
                            if editorZoom <= 1.01 { editorPan = .zero }
                        }
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(editorZoom <= 1.01)
                    .help("Zoom Out Rigging View")

                    Button {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                            editorZoom = 1.0
                            editorPan = .zero
                        }
                    } label: {
                        Text(String(format: "%.0f%%", editorZoom * 100))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Reset Rigging Zoom & Pan to 100%")

                    Button {
                        withAnimation(.easeInOut(duration: 0.12)) {
                            editorZoom = min(4.5, editorZoom + 0.5)
                        }
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Zoom In Rigging View (up to 450% for eyes/nose/mouth)")
                }

                Toggle(isOn: $showPinTags) {
                    Label(showPinTags ? "Tags On" : "Tags Hidden", systemImage: showPinTags ? "tag.fill" : "tag.slash")
                        .font(.system(size: 10, weight: showPinTags ? .regular : .semibold))
                }
                .toggleStyle(.button)
                .tint(showPinTags ? .secondary : .yellow)
                .controlSize(.mini)
                .help("Temporarily hide/show floating pin name tags so dense pins (eyes, nose, mouth) stay clear")

                Spacer()

                if editorZoom > 1.05 {
                    Text("Drag canvas to pan")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func effectiveDrawRect(imageSize: CGSize, in size: CGSize) -> CGRect {
        let baseRect = computeAspectFitRect(imageSize: imageSize, in: size)
        let zoomedW = baseRect.width * editorZoom
        let zoomedH = baseRect.height * editorZoom
        let cx = size.width * 0.5 + editorPan.width + editorPanDrag.width
        let cy = size.height * 0.5 + editorPan.height + editorPanDrag.height
        return CGRect(x: cx - zoomedW * 0.5, y: cy - zoomedH * 0.5, width: zoomedW, height: zoomedH)
    }

    @ViewBuilder
    private func editorCanvasContent(size: CGSize) -> some View {
        let img = puppet.partImages[slot]
        let drawRect = effectiveDrawRect(imageSize: img?.size ?? CGSize(width: 1, height: 1), in: size)
        let pins = puppet.pinsBySlot[slot] ?? []

        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(red: 0.06, green: 0.07, blue: 0.09))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .updating($editorPanDrag) { val, state, _ in
                            if editorZoom > 1.01 {
                                state = val.translation
                            }
                        }
                        .onEnded { val in
                            if editorZoom > 1.01 {
                                let maxPanX = max(40.0, size.width * (editorZoom - 0.5) * 0.55)
                                let maxPanY = max(40.0, size.height * (editorZoom - 0.5) * 0.55)
                                editorPan = CGSize(
                                    width: max(-maxPanX, min(maxPanX, editorPan.width + val.translation.width)),
                                    height: max(-maxPanY, min(maxPanY, editorPan.height + val.translation.height))
                                )
                            }
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                        editorZoom = 1.0
                        editorPan = .zero
                    }
                }

            if let nsImg = img {
                Image(nsImage: nsImg)
                    .resizable()
                    .frame(width: drawRect.width, height: drawRect.height)
                    .position(x: drawRect.midX, y: drawRect.midY)
                    .allowsHitTesting(false)

                rigGuideOverlay(drawRect: drawRect, pins: pins)

                // Direct On-Canvas Width & Rotation handles (shown when unzoomed so they stay clean on canvas)
                if editorZoom <= 1.05 {
                    widthHandleView(drawRect: drawRect)
                    rotationHandleView(drawRect: drawRect)
                }

                ForEach(pins) { pin in
                    pinHandleView(pin: pin, drawRect: drawRect)
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("Drop a transparent PNG here for \(slot.title)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isDropTargeted ? Color.teal : Color.white.opacity(0.1), lineWidth: isDropTargeted ? 2.5 : 1)
        )
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let first = providers.first else { return false }
            _ = first.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    puppet.loadImage(from: url, for: slot)
                }
            }
            return true
        }
    }

    @ViewBuilder
    private var pinSelectionStatusBar: some View {
        let pins = puppet.pinsBySlot[slot] ?? []
        let targetId = selectedPinId ?? puppet.selectedPinId
        let activePin = pins.first(where: { $0.id == targetId }) ?? pins.first
        if !pins.isEmpty {
            HStack(spacing: 6) {
                Button {
                    cycleSelectedPin(delta: -1, in: pins)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Select previous pin")

                if let pin = activePin {
                    Text(String(format: "%@ (%.0f%%, %.0f%%)", pin.name, pin.x * 100, pin.y * 100))
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.yellow)
                        .lineLimit(1)
                }

                Button {
                    cycleSelectedPin(delta: 1, in: pins)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("Select next pin")

                Spacer()

                Text("Arrows nudge • ⇧ 5× • ⌥ fine")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)

                if let pin = activePin {
                    Button("Reset Pin") {
                        puppet.resetSinglePinToDefault(slot: slot, id: pin.id)
                    }
                    .font(.system(size: 9.5))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
    }

    private func cycleSelectedPin(delta: Int, in pins: [PuppetControlPin]) {
        guard !pins.isEmpty else { return }
        let curId = selectedPinId ?? puppet.selectedPinId
        let idx = pins.firstIndex(where: { $0.id == curId }) ?? 0
        let next = pins[(idx + delta + pins.count) % pins.count]
        selectedPinId = next.id
        puppet.selectedPinId = next.id
    }

    private func widthHandleView(drawRect: CGRect) -> some View {
        let hx = drawRect.maxX + 4
        let hy = drawRect.midY
        return HStack(spacing: 2) {
            Image(systemName: "arrow.left.and.right")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.black)
        }
        .padding(5)
        .background(Color.yellow)
        .clipShape(Circle())
        .shadow(color: .black.opacity(0.5), radius: 4)
        .position(x: hx, y: hy)
        .gesture(
            DragGesture()
                .onChanged { value in
                    if dragStartPartWidth == nil {
                        puppet.recordUndoSnapshot()
                        dragStartPartWidth = Double(puppet.partWidth(for: slot))
                    }
                    let baseW = max(10, drawRect.width)
                    let deltaScale = (value.translation.width / baseW) * 1.5
                    let base = dragStartPartWidth ?? Double(puppet.partWidth(for: slot))
                    puppet.setPartWidth(max(0.25, min(3.0, base + deltaScale)), for: slot)
                }
                .onEnded { _ in
                    dragStartPartWidth = nil
                }
        )
        .help("Drag horizontally to scale part width directly")
    }

    private func rotationHandleView(drawRect: CGRect) -> some View {
        let rx = drawRect.midX
        let ry = drawRect.minY - 16
        return HStack(spacing: 3) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.black)
            Text(String(format: "%+.0f°", puppet.partRotationDegrees(for: slot)))
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.black)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color.yellow)
        .clipShape(Capsule())
        .shadow(color: .black.opacity(0.5), radius: 4)
        .position(x: rx, y: ry)
        .onTapGesture(count: 2) {
            if abs(puppet.partRotationDegrees(for: slot)) > 0.01 {
                puppet.recordUndoSnapshot()
                puppet.setPartRotationDegrees(0.0, for: slot)
            }
        }
        .gesture(
            DragGesture()
                .onChanged { value in
                    if !didRecordRotHandleUndo {
                        puppet.recordUndoSnapshot()
                        didRecordRotHandleUndo = true
                    }
                    let angle = atan2(value.location.y - drawRect.midY, value.location.x - drawRect.midX) * 180.0 / .pi + 90.0
                    puppet.setPartRotationDegrees(angle, for: slot)
                }
                .onEnded { _ in
                    didRecordRotHandleUndo = false
                }
        )
        .help("Drag around center to rotate directly, double-click to reset to 0°")
    }

    private func rigGuideOverlay(drawRect: CGRect, pins: [PuppetControlPin]) -> some View {
        Canvas { ctx, _ in
            func pt(_ id: String) -> CGPoint? {
                guard let p = pins.first(where: { $0.id == id }) else { return nil }
                return CGPoint(
                    x: drawRect.minX + p.x * drawRect.width,
                    y: drawRect.minY + p.y * drawRect.height
                )
            }
            var guide = Path()
            if let lb = pt("leftBrow"), let rb = pt("rightBrow") {
                guide.move(to: lb); guide.addLine(to: rb)
            }
            if let le = pt("leftEye"), let re = pt("rightEye") {
                guide.move(to: le); guide.addLine(to: re)
            }
            if let nose = pt("noseCenter"), let mouth = pt("mouthCenter"), let jaw = pt("jawChin") {
                guide.move(to: nose); guide.addLine(to: mouth); guide.addLine(to: jaw)
            }
            if let nm = pt("neckMount"), let wp = pt("waistPivot") {
                guide.move(to: nm); guide.addLine(to: wp)
            }
            if let ls = pt("leftShoulder"), let rs = pt("rightShoulder") {
                guide.move(to: ls); guide.addLine(to: rs)
            }
            if let wj = pt("waistJoint"), let lh = pt("leftHip"), let rh = pt("rightHip") {
                guide.move(to: lh); guide.addLine(to: wj); guide.addLine(to: rh)
            }
            if pins.count == 2 {
                let p0 = CGPoint(x: drawRect.minX + pins[0].x * drawRect.width, y: drawRect.minY + pins[0].y * drawRect.height)
                let p1 = CGPoint(x: drawRect.minX + pins[1].x * drawRect.width, y: drawRect.minY + pins[1].y * drawRect.height)
                guide.move(to: p0); guide.addLine(to: p1)
            }
            ctx.stroke(
                guide,
                with: .color(Color.teal.opacity(0.55)),
                style: StrokeStyle(lineWidth: 1.5, dash: [4, 4])
            )
        }
        .allowsHitTesting(false)
    }

    private func pinHandleView(pin: PuppetControlPin, drawRect: CGRect) -> some View {
        let px = drawRect.minX + pin.x * drawRect.width
        let py = drawRect.minY + pin.y * drawRect.height
        let isSelected = (puppet.selectedPinId == pin.id || selectedPinId == pin.id || activePinId == pin.id)
        let activeColor: Color = isSelected ? .yellow : .teal

        return ZStack {
            if isSelected {
                Circle()
                    .stroke(Color.yellow.opacity(0.85), lineWidth: 3)
                    .frame(width: 22, height: 22)
            }
            Circle()
                .fill(activeColor)
                .frame(width: 14, height: 14)
            Circle()
                .stroke(Color.black, lineWidth: 2)
                .frame(width: 14, height: 14)
        }
        .frame(width: 24, height: 24)
        .contentShape(Circle())
        .overlay(alignment: .top) {
            if showPinTags {
                Text(pin.name)
                    .font(.system(size: 9, weight: .bold))
                    .fixedSize()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.82))
                    .foregroundStyle(activeColor)
                    .clipShape(Capsule())
                    .offset(y: -20)
                    .allowsHitTesting(false)
            }
        }
        .position(x: px, y: py)
        .zIndex(isSelected ? 10 : 1)
        .onTapGesture(count: 2) {
            puppet.resetSinglePinToDefault(slot: slot, id: pin.id)
        }
        .simultaneousGesture(
            TapGesture().onEnded {
                selectedPinId = pin.id
                puppet.selectedPinId = pin.id
            }
        )
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    if !didRecordDragUndo {
                        puppet.recordUndoSnapshot()
                        didRecordDragUndo = true
                    }
                    selectedPinId = pin.id
                    puppet.selectedPinId = pin.id
                    activePinId = pin.id
                    let nx = (value.location.x - drawRect.minX) / max(1, drawRect.width)
                    let ny = (value.location.y - drawRect.minY) / max(1, drawRect.height)
                    puppet.updatePin(slot: slot, id: pin.id, to: CGPoint(x: nx, y: ny))
                }
                .onEnded { _ in
                    activePinId = nil
                    didRecordDragUndo = false
                }
        )
    }

    private func computeAspectFitRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        let pad: CGFloat = 20
        let availW = max(1, containerSize.width - pad * 2)
        let availH = max(1, containerSize.height - pad * 2)
        let imgAspect = max(0.1, imageSize.width / max(1, imageSize.height))
        let boxAspect = availW / availH

        let w: CGFloat
        let h: CGFloat
        if boxAspect > imgAspect {
            h = availH
            w = h * imgAspect
        } else {
            w = availW
            h = w / imgAspect
        }
        return CGRect(
            x: (containerSize.width - w) * 0.5,
            y: (containerSize.height - h) * 0.5,
            width: w,
            height: h
        )
    }

    private func chooseImageFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .webP]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a transparent PNG image for \(slot.title)"
        if panel.runModal() == .OK, let url = panel.url {
            puppet.loadImage(from: url, for: slot)
        }
    }
}

// MARK: - Helper Subviews

private struct GuideStepBox: View {
    let number: String
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(number)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .frame(width: 18, height: 18)
                    .background(Color.teal)
                    .foregroundStyle(.black)
                    .clipShape(Circle())
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Color.black.opacity(0.28))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

public struct ExpressionBarRow: View {
    public let label: String
    public let value: Double
    public let color: Color

    public init(label: String, value: Double, color: Color) {
        self.label = label
        self.value = value
        self.color = color
    }

    public var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10.5))
                .frame(width: 115, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(color)
                        .frame(width: max(0, min(1, CGFloat(value))) * geo.size.width)
                }
            }
            .frame(height: 7)
            Text(String(format: "%3.0f%%", max(0, min(1, value)) * 100))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
        }
    }
}

private struct PuppetSliderRow: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var onBeginEdit: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "%.2f", value))
                    .font(.system(size: 10.5, design: .monospaced))
            }
            Slider(value: $value, in: range, onEditingChanged: { editing in
                if editing { onBeginEdit?() }
            })
            .tint(.teal)
            .controlSize(.small)
        }
    }
}

// MARK: - Paper Puppet Cut-Out Sheet Importer & Designer / AI Guide Modal

private enum SheetPreviewBackground: String, CaseIterable, Identifiable {
    case checkerboard = "Grid"
    case dark = "Dark"
    case green = "Green"
    case blue = "Blue"
    case white = "White"
    var id: String { rawValue }
}

private struct CheckerboardView: View {
    let squareSize: CGFloat = 12

    var body: some View {
        Canvas { ctx, size in
            let cols = Int(ceil(size.width / squareSize))
            let rows = Int(ceil(size.height / squareSize))
            let light = Color(white: 0.22)
            let dark = Color(white: 0.15)
            for r in 0..<rows {
                for c in 0..<cols {
                    let rect = CGRect(
                        x: CGFloat(c) * squareSize,
                        y: CGFloat(r) * squareSize,
                        width: squareSize,
                        height: squareSize
                    )
                    ctx.fill(Path(rect), with: .color((r + c) % 2 == 0 ? light : dark))
                }
            }
        }
    }
}

public struct PuppetSheetImporterModal: View {
    @ObservedObject public var puppet: PuppetController
    @Environment(\.dismiss) private var dismiss

    @State private var rawSheetImage: NSImage? = nil
    @State private var processedSheetImage: NSImage? = nil
    @State private var isUsingGeneratedExample: Bool = true
    @State private var islands: [PuppetSheetIsland] = []
    @State private var targetSlot: PuppetPartSlot = .leftUpperArm
    @State private var targetCategoryFilter: PuppetPartCategory? = nil
    @State private var removeSolidBg: Bool = true
    @State private var bgTolerance: Double = 0.14
    @State private var statusMessage: String = "Click any highlighted body part to assign it to the target slot."
    @State private var copiedPrompt: Bool = false
    @State private var mappedIslandSlots: [Int: String] = [:]

    // Zoom, Pan, Preview Background & Marquee Crop controls
    @State private var previewBg: SheetPreviewBackground = .checkerboard
    @State private var sheetZoom: CGFloat = 1.0
    @State private var sheetPan: CGSize = .zero
    @GestureState private var sheetDrag: CGSize = .zero
    @State private var showOutlines: Bool = true
    @State private var showBadges: Bool = false
    @State private var selectedIslandId: Int? = nil
    @State private var isCropToolActive: Bool = false
    @State private var cropBoxStart: CGPoint? = nil
    @State private var cropBoxCurrent: CGPoint? = nil
    @State private var isAIPromptExpanded: Bool = false
    @State private var localKeyMonitor: Any? = nil

    public init(puppet: PuppetController) {
        self.puppet = puppet
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            modalHeader

            HStack(alignment: .top, spacing: 16) {
                sheetInteractiveCanvas
                rightSidebarControls
            }
        }
        .padding(18)
        .frame(width: 1040, height: 720)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12))
        .onAppear {
            targetSlot = puppet.selectedSlot
            if let cached = puppet.cachedCustomSheetImage {
                isUsingGeneratedExample = false
                loadAndSlice(image: cached)
            } else {
                isUsingGeneratedExample = true
                let sample = PuppetSheetSlicer.makeExamplePuppetSheet(from: puppet)
                loadAndSlice(image: sample)
            }

            // Local AppKit event monitor: handles Tab, Left/Right arrow, +, -, 0, Delete without alert beep!
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                let code = event.keyCode
                let chars = event.charactersIgnoringModifiers ?? ""

                if code == 51 || code == 117 { // Delete / Backspace
                    if let selId = selectedIslandId {
                        islands.removeAll(where: { $0.id == selId })
                        selectedIslandId = nil
                        statusMessage = "Deleted part #\(selId)."
                        return nil
                    }
                }
                if code == 48 { // Tab
                    showOutlines.toggle()
                    return nil
                }
                if code == 123 { // Left arrow
                    stepTargetSlot(delta: -1)
                    return nil
                }
                if code == 124 { // Right arrow
                    stepTargetSlot(delta: 1)
                    return nil
                }
                if code == 24 || chars == "+" || chars == "=" {
                    withAnimation(.easeInOut(duration: 0.12)) {
                        sheetZoom = min(4.0, sheetZoom + 0.25)
                    }
                    return nil
                }
                if code == 27 || chars == "-" || chars == "_" {
                    withAnimation(.easeInOut(duration: 0.12)) {
                        sheetZoom = max(0.5, sheetZoom - 0.25)
                    }
                    return nil
                }
                if code == 29 || chars == "0" {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                        sheetZoom = 1.0
                        sheetPan = .zero
                    }
                    return nil
                }
                return event
            }
        }
        .onDisappear {
            if let m = localKeyMonitor {
                NSEvent.removeMonitor(m)
                localKeyMonitor = nil
            }
        }
    }

    private var modalHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Image(systemName: "scissors")
                        .foregroundStyle(Color.teal)
                        .font(.system(size: 16, weight: .bold))
                    Text("Paper Puppet Sheet")
                        .font(.system(size: 15, weight: .bold))
                }
                Text("Click a piece on the sheet to assign it to the target slot, or use 'Crop Box' to manually drag-select any piece.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()

            HStack(spacing: 6) {
                Text("Character:")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                TextField("Name", text: $puppet.characterName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                    .controlSize(.small)
            }

            Button("Done") {
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
            .controlSize(.small)
        }
    }

    private var sheetInteractiveCanvas: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Sheet Actions (Load, Export, Auto-Map, Crop Box, Delete)
            HStack(spacing: 8) {
                Button {
                    openSheetFilePanel()
                } label: {
                    Label("Load Sheet…", systemImage: "photo.badge.plus")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
                .controlSize(.small)

                if !isUsingGeneratedExample {
                    Button {
                        puppet.cachedCustomSheetImage = nil
                        isUsingGeneratedExample = true
                        let sample = PuppetSheetSlicer.makeExamplePuppetSheet(from: puppet)
                        loadAndSlice(image: sample)
                        statusMessage = "Showing current character parts sheet."
                    } label: {
                        Label("Current Character Sheet", systemImage: "person.crop.rectangle")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Switch back from external PNG sheet to the current character's parts")
                }

                Button {
                    exportAllPartsAsPNGs()
                } label: {
                    Label("Export PNGs…", systemImage: "folder.badge.plus")
                        .font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(islands.isEmpty)
                .help("Save all cut-out pieces as separate transparent PNG files into a folder")

                Button {
                    autoMapDetectedIslands()
                } label: {
                    Label("Auto-Map", systemImage: "wand.and.stars")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(islands.isEmpty)
                .help("Automatically maps detected cut-out pieces to Head, Torso, Arms and Legs")

                Toggle(isOn: $isCropToolActive) {
                    Label("Crop Box", systemImage: "crop")
                        .font(.system(size: 11, weight: isCropToolActive ? .bold : .regular))
                }
                .toggleStyle(.button)
                .tint(.yellow)
                .controlSize(.small)
                .help("Drag a marquee box anywhere on the sheet to crop a custom piece directly")

                if let selId = selectedIslandId {
                    Button(role: .destructive) {
                        islands.removeAll(where: { $0.id == selId })
                        selectedIslandId = nil
                        statusMessage = "Deleted part #\(selId)."
                    } label: {
                        Label("Delete #\(selId)", systemImage: "trash")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                    .help("Delete selected piece (or press Backspace)")
                }

                Spacer()
            }

            // Row 2: Preview BG, Zoom & BG Removal Slider (Never clips!)
            HStack(spacing: 8) {
                // Preview Background switcher (Grid, Dark, Green, Blue, White)
                Picker("", selection: $previewBg) {
                    ForEach(SheetPreviewBackground.allCases) { bg in
                        Text(bg.rawValue).tag(bg)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                .controlSize(.mini)
                .help("Preview Stage Background: Grid, Dark, Chroma Green, Chroma Blue, White")

                // Zoom controls
                HStack(spacing: 3) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.12)) {
                            sheetZoom = max(0.5, sheetZoom - 0.25)
                        }
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Zoom Out (⌘-)")

                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                            sheetZoom = 1.0
                            sheetPan = .zero
                        }
                    } label: {
                        Text(String(format: "%.0f%%", sheetZoom * 100))
                            .font(.system(size: 10, design: .monospaced))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Reset Zoom to 100% (⌘0 or double-click)")

                    Button {
                        withAnimation(.easeInOut(duration: 0.12)) {
                            sheetZoom = min(4.0, sheetZoom + 0.25)
                        }
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 10))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Zoom In (⌘+)")

                    Toggle(isOn: $showOutlines) {
                        Text("Lines [Tab]")
                            .font(.system(size: 10))
                    }
                    .toggleStyle(.button)
                    .controlSize(.mini)
                    .help("Toggle selection borders on/off (Tab key)")
                }

                Spacer()

                HStack(spacing: 4) {
                    Toggle("Remove BG", isOn: $removeSolidBg)
                        .font(.system(size: 10.5))
                        .toggleStyle(.checkbox)
                        .onChange(of: removeSolidBg) {
                            if let raw = rawSheetImage { loadAndSlice(image: raw) }
                        }

                    if removeSolidBg {
                        Slider(value: $bgTolerance, in: 0.02...0.50, step: 0.01)
                            .frame(width: 65)
                            .controlSize(.mini)
                            .onChange(of: bgTolerance) {
                                if let raw = rawSheetImage { loadAndSlice(image: raw) }
                            }
                        Text("\(Int(bgTolerance * 100))%")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }
            }

            GeometryReader { geo in
                ZStack {
                    // Stationary background (Grid, Dark, Green, Blue, White)
                    Group {
                        switch previewBg {
                        case .checkerboard:
                            CheckerboardView()
                        case .dark:
                            Color(red: 0.07, green: 0.08, blue: 0.10)
                        case .green:
                            Color(red: 0.0, green: 0.90, blue: 0.15)
                        case .blue:
                            Color(red: 0.05, green: 0.30, blue: 0.95)
                        case .white:
                            Color.white
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    // Pannable & Zoomable Image + Islands
                    ZStack {
                        if let sheet = processedSheetImage {
                            let drawRect = aspectFitRect(imageSize: sheet.size, in: geo.size)
                            Image(nsImage: sheet)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: drawRect.width, height: drawRect.height)
                                .position(x: drawRect.midX, y: drawRect.midY)

                            if showOutlines {
                                ForEach(islands) { island in
                                    islandOverlayButton(island: island, drawRect: drawRect)
                                }
                            }
                        }
                    }
                    .scaleEffect(sheetZoom)
                    .offset(x: sheetPan.width + sheetDrag.width, y: sheetPan.height + sheetDrag.height)

                    // Active Crop Marquee Box in screen coordinates (drawn on outer level without double zoom/offset!)
                    if isCropToolActive, let start = cropBoxStart, let current = cropBoxCurrent {
                        let rect = CGRect(
                            x: min(start.x, current.x),
                            y: min(start.y, current.y),
                            width: abs(current.x - start.x),
                            height: abs(current.y - start.y)
                        )
                        Rectangle()
                            .stroke(Color.yellow, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                            .background(Color.yellow.opacity(0.12))
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .updating($sheetDrag) { value, state, _ in
                            if !isCropToolActive {
                                state = value.translation
                            }
                        }
                        .onChanged { val in
                            if isCropToolActive {
                                if cropBoxStart == nil { cropBoxStart = val.startLocation }
                                cropBoxCurrent = val.location
                            }
                        }
                        .onEnded { val in
                            if isCropToolActive {
                                commitCustomCropBox(start: cropBoxStart ?? val.startLocation, end: val.location, in: geo.size)
                                cropBoxStart = nil
                                cropBoxCurrent = nil
                            } else {
                                sheetPan.width += val.translation.width
                                sheetPan.height += val.translation.height
                            }
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                        sheetZoom = 1.0
                        sheetPan = .zero
                    }
                }
            }
            .clipped()
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )

            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(Color.teal)
                Text(statusMessage)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.teal)
                Spacer()
                Text("\(islands.count) parts detected")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func commitCustomCropBox(start: CGPoint, end: CGPoint, in containerSize: CGSize) {
        guard let sheet = processedSheetImage else { return }
        let drawRect = aspectFitRect(imageSize: sheet.size, in: containerSize)

        let unzoomedStartX = (start.x - containerSize.width * 0.5 - sheetPan.width) / sheetZoom + containerSize.width * 0.5
        let unzoomedStartY = (start.y - containerSize.height * 0.5 - sheetPan.height) / sheetZoom + containerSize.height * 0.5

        let unzoomedEndX = (end.x - containerSize.width * 0.5 - sheetPan.width) / sheetZoom + containerSize.width * 0.5
        let unzoomedEndY = (end.y - containerSize.height * 0.5 - sheetPan.height) / sheetZoom + containerSize.height * 0.5

        let minX = min(unzoomedStartX, unzoomedEndX)
        let maxX = max(unzoomedStartX, unzoomedEndX)
        let minY = min(unzoomedStartY, unzoomedEndY)
        let maxY = max(unzoomedStartY, unzoomedEndY)

        let boxW = maxX - minX
        let boxH = maxY - minY
        guard boxW > 8 && boxH > 8 else { return }

        let normX = max(0.0, min(1.0, (minX - drawRect.minX) / max(1, drawRect.width)))
        let normY = max(0.0, min(1.0, (minY - drawRect.minY) / max(1, drawRect.height)))
        let normW = min(1.0 - normX, boxW / max(1, drawRect.width))
        let normH = min(1.0 - normY, boxH / max(1, drawRect.height))
        let normRect = CGRect(x: normX, y: normY, width: normW, height: normH)

        if let customIsland = PuppetSheetSlicer.cropCustomIsland(
            from: sheet,
            normalizedRect: normRect,
            id: islands.count + 1
        ) {
            islands.append(customIsland)
            selectedIslandId = customIsland.id
            mappedIslandSlots[customIsland.id] = targetSlot.rawValue
            puppet.assignCroppedSheetPart(
                slot: targetSlot,
                image: customIsland.croppedImage,
                name: "\(puppet.characterName)_\(targetSlot.rawValue)"
            )
            let prevTitle = targetSlot.title
            stepTargetSlot(delta: 1)
            statusMessage = "Custom crop assigned to \(prevTitle)! Next target: \(targetSlot.title)"
        }
    }

    private func islandOverlayButton(island: PuppetSheetIsland, drawRect: CGRect) -> some View {
        let box = CGRect(
            x: drawRect.minX + island.normalizedRect.minX * drawRect.width,
            y: drawRect.minY + island.normalizedRect.minY * drawRect.height,
            width: island.normalizedRect.width * drawRect.width,
            height: island.normalizedRect.height * drawRect.height
        )
        let isSelected = (selectedIslandId == island.id)
        return Button {
            selectedIslandId = island.id
            mappedIslandSlots[island.id] = targetSlot.rawValue
            let prevTitle = targetSlot.title
            let centerNorm = CGPoint(x: island.normalizedRect.midX, y: island.normalizedRect.midY)
            if isUsingGeneratedExample,
               let srcSlot = PuppetSheetSlicer.sourceSlotInExampleSheet(at: centerNorm, in: puppet),
               srcSlot != targetSlot {
                // Copy the exact uncropped source sprite (preserving PSD union-box padding & 1:1 scale)!
                puppet.copyPartGraphic(from: srcSlot, to: targetSlot)
                stepTargetSlot(delta: 1)
                statusMessage = "Copied exact \(srcSlot.title) graphic → \(prevTitle)! Next target: \(targetSlot.title)"
            } else {
                puppet.assignCroppedSheetPart(
                    slot: targetSlot,
                    image: island.croppedImage,
                    name: "\(puppet.characterName)_\(targetSlot.rawValue)"
                )
                stepTargetSlot(delta: 1)
                statusMessage = "Assigned Part #\(island.id) → \(prevTitle)! Next target: \(targetSlot.title)"
            }
        } label: {
            ZStack(alignment: .topLeading) {
                if showOutlines {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .stroke(isSelected ? Color.yellow : Color.teal.opacity(0.65), lineWidth: isSelected ? 2.0 : 0.8)
                        .background(isSelected ? Color.yellow.opacity(0.12) : Color.teal.opacity(0.03))
                }
                if showBadges && box.height > 40 && box.width > 40 {
                    Text("#\(island.id)")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 3)
                        .padding(.vertical, 1)
                        .background(isSelected ? Color.yellow : Color.teal)
                        .foregroundStyle(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 2))
                        .padding(2)
                }
            }
            .frame(width: max(8, box.width), height: max(8, box.height))
        }
        .buttonStyle(.plain)
        .position(x: box.midX, y: box.midY)
        .help("Click to assign Part #\(island.id) to \(targetSlot.title)")
    }

    private var rightSidebarControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("1. TARGET PUPPET SLOT")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)

                // Category filter chips
                HStack(spacing: 4) {
                    Button("All") {
                        targetCategoryFilter = nil
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(targetCategoryFilter == nil ? .teal : Color.white.opacity(0.12))
                    .controlSize(.mini)

                    ForEach(PuppetPartCategory.allCases) { cat in
                        Button(cat.shortLabel) {
                            targetCategoryFilter = cat
                            if targetSlot.category != cat {
                                if let firstInCat = PuppetPartSlot.allCases.first(where: { $0.category == cat }) {
                                    targetSlot = firstInCat
                                    puppet.selectedCategory = cat
                                    puppet.selectedSlot = firstInCat
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(targetCategoryFilter == cat ? .teal : Color.white.opacity(0.12))
                        .controlSize(.mini)
                    }
                }

                // Slot navigation & clean menu (just R Hand, L Hand, etc.)
                HStack(spacing: 6) {
                    Button {
                        stepTargetSlot(delta: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Previous slot (Left Arrow)")

                    Picker("", selection: $targetSlot) {
                        if let cat = targetCategoryFilter {
                            ForEach(PuppetPartSlot.allCases.filter { $0.category == cat }) { slot in
                                Text(slot.title).tag(slot)
                            }
                        } else {
                            ForEach(PuppetPartSlot.allCases) { slot in
                                Text(slot.title).tag(slot)
                            }
                        }
                    }
                    .labelsHidden()

                    Button {
                        stepTargetSlot(delta: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Next slot (Right Arrow)")
                }

                if let currentImg = puppet.partImages[targetSlot] {
                    HStack(spacing: 10) {
                        Image(nsImage: currentImg)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 44, height: 44)
                            .padding(4)
                            .background(Color.black.opacity(0.4))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Current \(targetSlot.title)")
                                .font(.system(size: 11, weight: .semibold))
                            Text(puppet.partFileNames[targetSlot] ?? "Assigned")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Button(role: .destructive) {
                                puppet.removePartImage(slot: targetSlot)
                                statusMessage = "Removed sprite from \(targetSlot.title)."
                            } label: {
                                Label("Remove Sprite", systemImage: "trash")
                                    .font(.system(size: 10))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.red)
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            // 2. Collapsible AI Sheet Generator Brief & Copy Prompt
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("2. AI SHEET GENERATOR")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(PuppetSheetSlicer.designerAndAIPrompt, forType: .string)
                        copiedPrompt = true
                    } label: {
                        Label(copiedPrompt ? "Copied!" : "Copy Prompt", systemImage: copiedPrompt ? "checkmark.circle.fill" : "doc.on.doc")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(copiedPrompt ? .green : .teal)
                    .controlSize(.mini)
                }

                DisclosureGroup(isExpanded: $isAIPromptExpanded) {
                    ScrollView {
                        Text(PuppetSheetSlicer.designerAndAIPrompt)
                            .font(.system(size: 10, design: .monospaced))
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 120)
                    .background(Color.black.opacity(0.4))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                } label: {
                    Text(isAIPromptExpanded ? "Hide Prompt Details" : "View Prompt Rules (3-Part Legs, No Text)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(Color.white.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .frame(width: 320)
    }

    private func exportAllPartsAsPNGs() {
        let panel = NSOpenPanel()
        panel.title = "Choose Destination Folder to Save Body Part PNGs"
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Save PNGs Here"
        if panel.runModal() == .OK, let dir = panel.url {
            do {
                let count = try PuppetSheetSlicer.exportIslands(
                    islands,
                    to: dir,
                    characterName: puppet.characterName,
                    mappedSlotNames: mappedIslandSlots
                )
                statusMessage = "Exported \(count) cut-out PNGs to '\(dir.lastPathComponent)'!"
            } catch {
                statusMessage = "Export error: \(error.localizedDescription)"
            }
        }
    }

    private func stepTargetSlot(delta: Int) {
        let seq = PuppetSheetSlicer.standardRiggingSlotSequence
        guard let idx = seq.firstIndex(of: targetSlot) else { return }
        let nextIdx = (idx + delta + seq.count) % seq.count
        let nextSlot = seq[nextIdx]
        targetSlot = nextSlot
        puppet.selectedCategory = nextSlot.category
        puppet.selectedSlot = nextSlot
        if let cat = targetCategoryFilter, nextSlot.category != cat {
            targetCategoryFilter = nil
        }
    }

    private func loadAndSlice(image: NSImage) {
        rawSheetImage = image
        let result = PuppetSheetSlicer.detectIslands(
            in: image,
            removeSolidBackground: removeSolidBg,
            tolerance: CGFloat(bgTolerance)
        )
        processedSheetImage = result.processedSheet
        islands = result.islands
    }

    private func autoMapDetectedIslands() {
        guard !islands.isEmpty else { return }
        puppet.recordUndoSnapshot()
        // Clear previous character's parts so missing slots (e.g. tail) are never inherited
        puppet.clearAllPartGraphics()
        mappedIslandSlots.removeAll()

        let sortedByY = islands.sorted { $0.normalizedRect.midY < $1.normalizedRect.midY }
        let sortedByArea = islands.sorted { ($0.normalizedRect.width * $0.normalizedRect.height) > ($1.normalizedRect.width * $1.normalizedRect.height) }

        // Head: center-ish, upper part of sheet
        if let headIsland = sortedByY.first(where: { $0.normalizedRect.midY < 0.42 && $0.normalizedRect.midX > 0.22 && $0.normalizedRect.midX < 0.78 }) {
            mappedIslandSlots[headIsland.id] = "head"
            puppet.assignCroppedSheetPart(slot: .head, image: headIsland.croppedImage, name: "\(puppet.characterName)_head")
        }

        // Torso: largest area in middle
        if let torsoIsland = sortedByArea.first(where: { $0.normalizedRect.midX > 0.28 && $0.normalizedRect.midX < 0.72 && $0.normalizedRect.midY > 0.20 && $0.normalizedRect.midY < 0.80 }) {
            mappedIslandSlots[torsoIsland.id] = "torso"
            puppet.assignCroppedSheetPart(slot: .torso, image: torsoIsland.croppedImage, name: "\(puppet.characterName)_torso")
        }

        // Pelvis: island below torso in central column
        let centralColumn = islands.filter { $0.normalizedRect.midX > 0.30 && $0.normalizedRect.midX < 0.70 }
        if let pelvisIsland = centralColumn.first(where: { $0.normalizedRect.midY > 0.55 }) {
            mappedIslandSlots[pelvisIsland.id] = "pelvis"
            puppet.assignCroppedSheetPart(slot: .pelvis, image: pelvisIsland.croppedImage, name: "\(puppet.characterName)_pelvis")
        }

        // Left arm pieces (x < 0.44, ordered top to bottom)
        let leftPieces = islands.filter { $0.normalizedRect.maxX < 0.44 }.sorted { $0.normalizedRect.midY < $1.normalizedRect.midY }
        if leftPieces.count >= 1 {
            mappedIslandSlots[leftPieces[0].id] = "leftUpperArm"
            puppet.assignCroppedSheetPart(slot: .leftUpperArm, image: leftPieces[0].croppedImage, name: "\(puppet.characterName)_leftUpperArm")
        }
        if leftPieces.count >= 2 {
            mappedIslandSlots[leftPieces[1].id] = "leftForearm"
            puppet.assignCroppedSheetPart(slot: .leftForearm, image: leftPieces[1].croppedImage, name: "\(puppet.characterName)_leftForearm")
        }
        if leftPieces.count >= 3 {
            mappedIslandSlots[leftPieces[2].id] = "leftHand"
            puppet.assignCroppedSheetPart(slot: .leftHand, image: leftPieces[2].croppedImage, name: "\(puppet.characterName)_leftHand")
        }

        // Right arm pieces (x > 0.56, ordered top to bottom)
        let rightPieces = islands.filter { $0.normalizedRect.minX > 0.56 }.sorted { $0.normalizedRect.midY < $1.normalizedRect.midY }
        if rightPieces.count >= 1 {
            mappedIslandSlots[rightPieces[0].id] = "rightUpperArm"
            puppet.assignCroppedSheetPart(slot: .rightUpperArm, image: rightPieces[0].croppedImage, name: "\(puppet.characterName)_rightUpperArm")
        }
        if rightPieces.count >= 2 {
            mappedIslandSlots[rightPieces[1].id] = "rightForearm"
            puppet.assignCroppedSheetPart(slot: .rightForearm, image: rightPieces[1].croppedImage, name: "\(puppet.characterName)_rightForearm")
        }
        if rightPieces.count >= 3 {
            mappedIslandSlots[rightPieces[2].id] = "rightHand"
            puppet.assignCroppedSheetPart(slot: .rightHand, image: rightPieces[2].croppedImage, name: "\(puppet.characterName)_rightHand")
        }

        statusMessage = "Auto-mapped \(islands.count) detected parts! Click any piece on the left to re-assign if needed."
    }

    private func openSheetFilePanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff]
        panel.allowsMultipleSelection = false
        panel.message = "Select a Paper Puppet Sheet image (PNG/JPG) with separated body parts"
        if panel.runModal() == .OK, let url = panel.url, let img = NSImage(contentsOf: url) {
            puppet.cachedCustomSheetImage = img
            isUsingGeneratedExample = false
            loadAndSlice(image: img)
            statusMessage = "Loaded '\(url.lastPathComponent)' — detected \(islands.count) separated body parts!"
        }
    }

    private func aspectFitRect(imageSize: NSSize, in containerSize: CGSize) -> CGRect {
        let pad: CGFloat = 14
        let availW = max(20, containerSize.width - pad * 2)
        let availH = max(20, containerSize.height - pad * 2)
        let imgAspect = max(0.05, imageSize.width / max(1, imageSize.height))
        let boxAspect = availW / availH
        let drawW: CGFloat
        let drawH: CGFloat
        if imgAspect > boxAspect {
            drawW = availW
            drawH = availW / imgAspect
        } else {
            drawH = availH
            drawW = availH * imgAspect
        }
        return CGRect(
            x: (containerSize.width - drawW) * 0.5,
            y: (containerSize.height - drawH) * 0.5,
            width: drawW,
            height: drawH
        )
    }
}

// MARK: - New Puppet Modal (⌘N)

public struct NewPuppetModal: View {
    @ObservedObject public var puppet: PuppetController
    @Environment(\.dismiss) private var dismiss

    public init(puppet: PuppetController) {
        self.puppet = puppet
    }

    public var body: some View {
        VStack(spacing: 18) {
            // Header
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(Color.cyan)
                        Text("Create New Character")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.white)
                    }
                    Text("Choose how you want to create or import your 2D puppet rig")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.bottom, 4)

            // 3 Option Cards
            VStack(spacing: 12) {
                // Option 1: Import Layered Photoshop (.PSD)
                Button {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        puppet.showPSDImporter = true
                    }
                } label: {
                    HStack(spacing: 16) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(LinearGradient(colors: [Color.blue.opacity(0.4), Color.cyan.opacity(0.3)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 52, height: 52)
                            Image(systemName: "photo.stack.fill")
                                .font(.system(size: 24))
                                .foregroundColor(.cyan)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text("Import Layered Photoshop (.PSD)")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.white)
                                Text("Recommended")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.cyan.opacity(0.2))
                                    .foregroundColor(.cyan)
                                    .clipShape(Capsule())
                            }
                            Text("Loads multi-layered artwork (Photoshop / Procreate PSD). Auto-maps Finnish & English layer names to limbs, facial expressions, and derives joint pins.")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                    .padding(14)
                    .background(Color.white.opacity(0.06))
                    .cornerRadius(12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.cyan.opacity(0.35), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                // Option 2: Import Paper Puppet Sprite Sheet
                Button {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        puppet.showSheetImporter = true
                    }
                } label: {
                    HStack(spacing: 16) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(LinearGradient(colors: [Color.teal.opacity(0.4), Color.green.opacity(0.3)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 52, height: 52)
                            Image(systemName: "scissors")
                                .font(.system(size: 24))
                                .foregroundColor(.teal)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Import Paper Puppet Sprite Sheet")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                            Text("Loads a single image containing separated cut-out body parts on one canvas. Automatically isolates parts with background removal and marquee cropping.")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                    .padding(14)
                    .background(Color.white.opacity(0.06))
                    .cornerRadius(12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                // Option 3: Start Blank Rig
                Button {
                    dismiss()
                    puppet.resetToBlankPuppet(named: "New Character")
                } label: {
                    HStack(spacing: 16) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(LinearGradient(colors: [Color.purple.opacity(0.4), Color.indigo.opacity(0.3)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 52, height: 52)
                            Image(systemName: "figure.arms.open")
                                .font(.system(size: 24))
                                .foregroundColor(.purple)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Start Blank Character Rig")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                            Text("Initializes a clean, symmetrical standard human skeleton ready for custom PNG part replacement and interactive rigging.")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                    .padding(14)
                    .background(Color.white.opacity(0.06))
                    .cornerRadius(12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            Spacer()
        }
        .padding(22)
        .frame(width: 580, height: 380)
        .background(Color(red: 0.10, green: 0.11, blue: 0.14))
    }
}

// MARK: - Photoshop Document (.PSD) Importer Modal

public struct PuppetPSDImporterModal: View {
    @ObservedObject public var puppet: PuppetController
    @Environment(\.dismiss) private var dismiss

    @State private var currentFileURL: URL? = nil
    @State private var canvasSize: CGSize = .zero
    @State private var layers: [PSDLayer] = []
    @State private var slotsByLayer: [UUID: Set<PuppetPartSlot>] = [:]
    @State private var enabledMap: [UUID: Bool] = [:]
    @State private var characterName: String = ""
    @State private var errorMessage: String? = nil
    @State private var isProcessing: Bool = false
    @State private var searchFilter: String = ""
    @State private var filterOnlyMapped: Bool = false
    @State private var detectedProjectPSDURL: URL? = nil
    @State private var isDropTargeted: Bool = false

    public init(puppet: PuppetController) {
        self.puppet = puppet
    }

    private func orderedSlots(_ set: Set<PuppetPartSlot>) -> [PuppetPartSlot] {
        PuppetPartSlot.allCases.filter { set.contains($0) }
    }

    private var mappedCount: Int {
        layers.filter { enabledMap[$0.id] == true && !(slotsByLayer[$0.id]?.isEmpty ?? true) }.count
    }

    private var mappedTargetSlotCount: Int {
        var total = Set<PuppetPartSlot>()
        for l in layers where enabledMap[l.id] == true {
            if let assigned = slotsByLayer[l.id] {
                total.formUnion(assigned)
            }
        }
        return total.count
    }

    private var filteredLayers: [PSDLayer] {
        layers.filter { layer in
            let hasMapped = !(slotsByLayer[layer.id]?.isEmpty ?? true)
            if filterOnlyMapped && (enabledMap[layer.id] != true || !hasMapped) {
                return false
            }
            if !searchFilter.isEmpty {
                let q = searchFilter.lowercased()
                let matchName = layer.name.lowercased().contains(q)
                let matchSlot = (slotsByLayer[layer.id] ?? []).contains { $0.title.lowercased().contains(q) }
                return matchName || matchSlot
            }
            return true
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            modalHeader

            if isProcessing {
                VStack(spacing: 16) {
                    Spacer()
                    ProgressView()
                        .scaleEffect(1.5)
                        .tint(.cyan)
                    Text("Decompressing PSD layers and analyzing geometry...")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if layers.isEmpty {
                dropOrPickPromptArea
            } else {
                HStack(alignment: .top, spacing: 16) {
                    layerInspectionList
                    rightSidebarPreview
                }
            }
        }
        .padding(18)
        .frame(width: 1040, height: 720)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12))
        .onAppear {
            checkForProjectPSD()
            restoreRememberedPSDIfAvailable()
        }
    }

    // MARK: - Modal Header

    private var modalHeader: some View {
        HStack(alignment: .center) {
            Image(systemName: "photo.stack.fill")
                .font(.system(size: 22))
                .foregroundStyle(Color.cyan)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Photoshop Character Importer (.PSD)")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                    if let url = currentFileURL {
                        Text(url.lastPathComponent)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.cyan.opacity(0.16))
                            .foregroundColor(.cyan)
                            .clipShape(Capsule())
                    }
                }
                Text("Extracts layers from Photoshop / Procreate PSD, supports multi-slot sharing (1 layer → multiple visemes/parts), and remembers your PSD")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
            }

            Spacer()

            if !layers.isEmpty {
                if let url = currentFileURL, FileManager.default.fileExists(atPath: url.path) {
                    Button {
                        loadPSD(from: url, restoreSavedMappings: true)
                    } label: {
                        Label("Reload PSD", systemImage: "arrow.clockwise")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Re-read pixel layers from disk while keeping your slot mappings")
                }

                Button {
                    openPSDFilePanel()
                } label: {
                    Label("Open Different PSD…", systemImage: "folder")
                        .font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button {
                syncCacheToPuppet(copyBackupToDisk: false)
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Initial Drop / Pick Prompt Area

    private var dropOrPickPromptArea: some View {
        VStack(spacing: 24) {
            Spacer()

            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(Color.cyan.opacity(0.12))
                        .frame(width: 84, height: 84)
                    Image(systemName: "doc.viewfinder.fill")
                        .font(.system(size: 38))
                        .foregroundColor(.cyan)
                }

                VStack(spacing: 6) {
                    Text("Select or Drop a Layered Photoshop Document")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                    Text("Supports RGB 8-bit PSD files created in Photoshop or Procreate.\nAll non-empty pixel layers are automatically trimmed, mapped, and remembered for this puppet.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }

                HStack(spacing: 12) {
                    Button {
                        openPSDFilePanel()
                    } label: {
                        Label("Choose PSD File…", systemImage: "folder.badge.plus")
                            .font(.system(size: 12.5, weight: .semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)

                    if let detectedURL = detectedProjectPSDURL {
                        Button {
                            loadPSD(from: detectedURL, restoreSavedMappings: false)
                        } label: {
                            Label("Load '\(detectedURL.lastPathComponent)'", systemImage: "bolt.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.indigo)
                        .help("Load PSD detected in project directory")
                    }
                }

                if let err = errorMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                        Text(err)
                            .font(.system(size: 11.5))
                            .foregroundColor(.red)
                    }
                    .padding(8)
                    .background(Color.red.opacity(0.12))
                    .cornerRadius(8)
                }
            }
            .padding(40)
            .frame(maxWidth: 680)
            .background(Color.white.opacity(0.04))
            .cornerRadius(16)
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(isDropTargeted ? Color.cyan : Color.white.opacity(0.12), lineWidth: isDropTargeted ? 2 : 1)
            )
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTargeted) { providers in
                guard let provider = providers.first else { return false }
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url = url, url.pathExtension.lowercased() == "psd" {
                        DispatchQueue.main.async {
                            loadPSD(from: url, restoreSavedMappings: false)
                        }
                    }
                }
                return true
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Layer Inspection List

    private var layerInspectionList: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Controls toolbar
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    TextField("Filter layers or slots…", text: $searchFilter)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.07))
                .cornerRadius(6)
                .frame(maxWidth: 220)

                Toggle(isOn: $filterOnlyMapped) {
                    Text("Mapped Only (\(mappedCount))")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .toggleStyle(.checkbox)

                Spacer()

                Button("Select All Mapped") {
                    for l in layers {
                        enabledMap[l.id] = !(slotsByLayer[l.id]?.isEmpty ?? true)
                    }
                    syncCacheToPuppet(copyBackupToDisk: false)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button("Deselect All") {
                    for l in layers {
                        enabledMap[l.id] = false
                    }
                    syncCacheToPuppet(copyBackupToDisk: false)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            // Column Header
            HStack(spacing: 12) {
                Text("Use")
                    .frame(width: 30, alignment: .center)
                Text("Preview")
                    .frame(width: 44, alignment: .center)
                Text("Layer Name")
                    .frame(width: 165, alignment: .leading)
                Text("Dimensions")
                    .frame(width: 86, alignment: .leading)
                Text("Target Puppet Slot(s) — Check Multiple to Share Layer")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 10, weight: .bold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.04))
            .cornerRadius(6)

            // Scrollable list
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 4) {
                    ForEach(filteredLayers) { layer in
                        layerRow(for: layer)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(12)
        .background(Color.white.opacity(0.03))
        .cornerRadius(10)
    }

    private func layerRow(for layer: PSDLayer) -> some View {
        let isEnabled = enabledMap[layer.id] ?? false
        let assignedList = orderedSlots(slotsByLayer[layer.id] ?? [])
        let isAutoMatched = (layer.suggestedSlot != nil && assignedList.count == 1 && assignedList.first == layer.suggestedSlot)

        return HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { self.enabledMap[layer.id] ?? false },
                set: { newVal in
                    self.enabledMap[layer.id] = newVal
                    self.syncCacheToPuppet(copyBackupToDisk: false)
                }
            ))
            .toggleStyle(.checkbox)
            .frame(width: 30, alignment: .center)

            // Thumbnail
            ZStack {
                CheckerboardView()
                Image(nsImage: layer.image)
                    .resizable()
                    .scaledToFit()
            }
            .frame(width: 44, height: 44)
            .cornerRadius(5)
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(Color.white.opacity(0.15), lineWidth: 0.5)
            )

            // Layer Name
            VStack(alignment: .leading, spacing: 2) {
                Text(layer.name)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(isEnabled ? .white : .secondary)
                    .lineLimit(1)
            }
            .frame(width: 165, alignment: .leading)

            // Dimensions
            Text("\(Int(layer.trimmedFrame.width)) × \(Int(layer.trimmedFrame.height))")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(.secondary)
                .frame(width: 86, alignment: .leading)

            // Multi-Slot Target Menu (allows 1 PSD layer to populate multiple slots, e.g. Mouth Ah + Mouth Oh!)
            Menu {
                if !assignedList.isEmpty {
                    ForEach(assignedList) { activeSlot in
                        Button {
                            toggleSlotAssignment(layer: layer, slot: activeSlot)
                        } label: {
                            Label("Unassign \(activeSlot.title)", systemImage: "checkmark.circle.fill")
                        }
                    }
                    Divider()
                }

                Button("— Clear All Assignments (Skip) —") {
                    slotsByLayer[layer.id] = []
                    enabledMap[layer.id] = false
                    syncCacheToPuppet(copyBackupToDisk: false)
                }

                Divider()

                Menu("Head & Facial Features") {
                    slotOptionButton(layer: layer, slot: .head)
                    slotOptionButton(layer: layer, slot: .eyesOpen)
                    slotOptionButton(layer: layer, slot: .eyesClosed)
                    slotOptionButton(layer: layer, slot: .rightEyeOpen)
                    slotOptionButton(layer: layer, slot: .rightEyeClosed)
                    slotOptionButton(layer: layer, slot: .browsOverlay)
                    slotOptionButton(layer: layer, slot: .rightBrows)
                    slotOptionButton(layer: layer, slot: .noseOverlay)
                    slotOptionButton(layer: layer, slot: .mouthNeutral)
                    slotOptionButton(layer: layer, slot: .mouthSmile)
                    slotOptionButton(layer: layer, slot: .mouthAh)
                    slotOptionButton(layer: layer, slot: .mouthOh)
                }

                Menu("Upper Body, Arms & Back-of-Hand") {
                    slotOptionButton(layer: layer, slot: .torso)
                    slotOptionButton(layer: layer, slot: .leftUpperArm)
                    slotOptionButton(layer: layer, slot: .leftForearm)
                    slotOptionButton(layer: layer, slot: .leftHand)
                    slotOptionButton(layer: layer, slot: .leftHandBack)
                    slotOptionButton(layer: layer, slot: .rightUpperArm)
                    slotOptionButton(layer: layer, slot: .rightForearm)
                    slotOptionButton(layer: layer, slot: .rightHand)
                    slotOptionButton(layer: layer, slot: .rightHandBack)
                }

                Menu("Pelvis, Tail & Legs") {
                    slotOptionButton(layer: layer, slot: .pelvis)
                    slotOptionButton(layer: layer, slot: .tail)
                    slotOptionButton(layer: layer, slot: .leftThigh)
                    slotOptionButton(layer: layer, slot: .leftShin)
                    slotOptionButton(layer: layer, slot: .leftFoot)
                    slotOptionButton(layer: layer, slot: .rightThigh)
                    slotOptionButton(layer: layer, slot: .rightShin)
                    slotOptionButton(layer: layer, slot: .rightFoot)
                }
            } label: {
                HStack(spacing: 6) {
                    if !assignedList.isEmpty {
                        Text(assignedList.map(\.title).joined(separator: " + "))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.cyan)
                            .lineLimit(1)
                        if assignedList.count > 1 {
                            Text("×\(assignedList.count)")
                                .font(.system(size: 8.5, weight: .bold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.teal.opacity(0.25))
                                .foregroundColor(.teal)
                                .cornerRadius(3)
                        } else if isAutoMatched {
                            Text("Matched")
                                .font(.system(size: 8.5, weight: .bold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.cyan.opacity(0.2))
                                .foregroundColor(.cyan)
                                .cornerRadius(3)
                        }
                    } else {
                        Text("— Select Slot(s) —")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.white.opacity(!assignedList.isEmpty ? 0.08 : 0.04))
                .cornerRadius(6)
            }
            .menuStyle(.borderlessButton)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isEnabled ? Color.white.opacity(0.04) : Color.clear)
        .cornerRadius(6)
    }

    private func toggleSlotAssignment(layer: PSDLayer, slot: PuppetPartSlot) {
        var current = slotsByLayer[layer.id] ?? []
        if current.contains(slot) {
            current.remove(slot)
            slotsByLayer[layer.id] = current
            if current.isEmpty {
                enabledMap[layer.id] = false
            }
        } else {
            current.insert(slot)
            slotsByLayer[layer.id] = current
            enabledMap[layer.id] = true
        }
        syncCacheToPuppet(copyBackupToDisk: false)
    }

    private func slotOptionButton(layer: PSDLayer, slot: PuppetPartSlot) -> some View {
        let isAssigned = slotsByLayer[layer.id]?.contains(slot) == true
        return Button {
            toggleSlotAssignment(layer: layer, slot: slot)
        } label: {
            HStack {
                Text(slot.title)
                if isAssigned {
                    Spacer()
                    Image(systemName: "checkmark")
                }
            }
        }
    }

    // MARK: - Right Sidebar Summary & Assembly

    private var rightSidebarPreview: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Document details card
            VStack(alignment: .leading, spacing: 8) {
                Text("CHARACTER IDENTITY")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)

                TextField("Character Name", text: $characterName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13, weight: .semibold))
                    .padding(8)
                    .background(Color.white.opacity(0.07))
                    .cornerRadius(6)

                Divider()
                    .overlay(Color.white.opacity(0.08))

                HStack {
                    Text("Canvas Size")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("\(Int(canvasSize.width)) × \(Int(canvasSize.height)) px")
                        .foregroundColor(.white)
                }
                .font(.system(size: 11))

                HStack {
                    Text("Extracted Layers")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("\(layers.count)")
                        .foregroundColor(.white)
                }
                .font(.system(size: 11))

                HStack {
                    Text("Active Layers → Slots")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("\(mappedCount) layers → \(mappedTargetSlotCount) slots")
                        .fontWeight(.semibold)
                        .foregroundColor(mappedTargetSlotCount > 0 ? .cyan : .secondary)
                }
                .font(.system(size: 11))
            }
            .padding(12)
            .background(Color.white.opacity(0.04))
            .cornerRadius(8)

            // Anatomical Pin Derivation Info
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                        .font(.system(size: 12))
                        .foregroundColor(.cyan)
                    Text("Multi-Slot & Back-of-Hand Ready")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                }

                Text("You can check multiple target slots on a single PSD layer (e.g. assigning one open mouth layer to both Mouth Ah and Mouth Oh). Back-of-hand layers (Kämmenselkä) automatically swap in when Dynamic Palm Flip is active.")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .lineSpacing(2)
            }
            .padding(12)
            .background(Color.cyan.opacity(0.06))
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.cyan.opacity(0.2), lineWidth: 1)
            )

            Spacer()

            // Action Buttons
            VStack(spacing: 8) {
                Button {
                    assembleCharacter()
                } label: {
                    HStack {
                        Spacer()
                        Image(systemName: "checkmark.circle.fill")
                        Text("Assemble & Rig Character (\(mappedTargetSlotCount) Slots)")
                            .font(.system(size: 12.5, weight: .bold))
                        Spacer()
                    }
                    .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .disabled(mappedTargetSlotCount == 0)

                Button("Close") {
                    syncCacheToPuppet(copyBackupToDisk: false)
                    dismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .frame(width: 290)
    }

    // MARK: - Actions & Helpers

    private func syncCacheToPuppet(copyBackupToDisk: Bool) {
        guard !layers.isEmpty else { return }
        puppet.rememberPSDState(
            url: currentFileURL,
            canvasSize: canvasSize,
            layers: layers,
            slotsByLayer: slotsByLayer,
            enabledByLayer: enabledMap,
            copyBackupToDisk: copyBackupToDisk
        )
    }

    private func restoreRememberedPSDIfAvailable() {
        if !puppet.cachedPSDLayers.isEmpty {
            currentFileURL = puppet.cachedPSDURL
            canvasSize = puppet.cachedPSDCanvasSize
            layers = puppet.cachedPSDLayers
            slotsByLayer = puppet.cachedPSDSlotsByLayer
            enabledMap = puppet.cachedPSDEnabledByLayer
            characterName = puppet.characterName
            return
        }
        if let rememberedURL = puppet.resolvedRememberedPSDURL() {
            loadPSD(from: rememberedURL, restoreSavedMappings: true)
        }
    }

    private func checkForProjectPSD() {
        let fileManager = FileManager.default
        let currentDir = fileManager.currentDirectoryPath

        let candidatePaths = [
            "\(currentDir)/Maskotti_Revontulikettu.psd",
            "\(currentDir)/Maskotti_testi_Aurora_Alert.psd",
            URL(fileURLWithPath: currentDir).deletingLastPathComponent().appendingPathComponent("Maskotti_Revontulikettu.psd").path
        ]

        for p in candidatePaths {
            if fileManager.fileExists(atPath: p) {
                detectedProjectPSDURL = URL(fileURLWithPath: p)
                break
            }
        }
    }

    private func openPSDFilePanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [
            UTType(filenameExtension: "psd") ?? .data
        ]
        panel.allowsMultipleSelection = false
        panel.message = "Select a layered Photoshop Document (.PSD) for character rigging"
        if panel.runModal() == .OK, let url = panel.url {
            loadPSD(from: url, restoreSavedMappings: false)
        }
    }

    private func loadPSD(from url: URL, restoreSavedMappings: Bool) {
        isProcessing = true
        errorMessage = nil
        let savedSlotsByKey = puppet.savedPSDSlotsByLayerKey
        let savedEnabledByKey = puppet.savedPSDEnabledByLayerKey
        let existingCharName = puppet.characterName

        DispatchQueue.global(qos: .userInitiated).async {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let parsed = try PSDParser.parse(fileURL: url)
                var initialSlotsByLayer: [UUID: Set<PuppetPartSlot>] = [:]
                var initialEnabledMap: [UUID: Bool] = [:]

                for l in parsed.layers {
                    let key = PuppetController.psdLayerKey(l)
                    if restoreSavedMappings, let savedRaw = savedSlotsByKey[key] {
                        let restoredSet = Set(savedRaw.compactMap { PuppetPartSlot(rawValue: $0) })
                        initialSlotsByLayer[l.id] = restoredSet
                        initialEnabledMap[l.id] = savedEnabledByKey[key] ?? !restoredSet.isEmpty
                    } else if restoreSavedMappings, let savedEnabled = savedEnabledByKey[key] {
                        if let s = l.suggestedSlot {
                            initialSlotsByLayer[l.id] = [s]
                        }
                        initialEnabledMap[l.id] = savedEnabled
                    } else if let s = l.suggestedSlot {
                        initialSlotsByLayer[l.id] = [s]
                        initialEnabledMap[l.id] = l.isSelected
                    } else {
                        initialEnabledMap[l.id] = false
                    }
                }

                let cleanedName: String = {
                    if restoreSavedMappings && !existingCharName.isEmpty && existingCharName != "Character" {
                        return existingCharName
                    }
                    let raw = url.deletingPathExtension().lastPathComponent
                    if raw == "last_imported" && !existingCharName.isEmpty {
                        return existingCharName
                    }
                    return raw
                        .replacingOccurrences(of: "_", with: " ")
                        .replacingOccurrences(of: "-", with: " ")
                }()

                DispatchQueue.main.async {
                    self.currentFileURL = url
                    self.canvasSize = parsed.canvasSize
                    self.layers = parsed.layers
                    self.slotsByLayer = initialSlotsByLayer
                    self.enabledMap = initialEnabledMap
                    self.characterName = cleanedName
                    self.isProcessing = false
                    self.puppet.rememberPSDState(
                        url: url,
                        canvasSize: parsed.canvasSize,
                        layers: parsed.layers,
                        slotsByLayer: initialSlotsByLayer,
                        enabledByLayer: initialEnabledMap,
                        copyBackupToDisk: !restoreSavedMappings
                    )
                }
            } catch {
                DispatchQueue.main.async {
                    self.errorMessage = error.localizedDescription
                    self.isProcessing = false
                }
            }
        }
    }

    private func assembleCharacter() {
        let activeLayers = layers.filter { enabledMap[$0.id] == true }
        PSDParser.assemblePuppet(
            into: puppet,
            characterName: characterName.isEmpty ? "Imported Character" : characterName,
            layers: activeLayers,
            slotsByLayer: slotsByLayer
        )
        puppet.rememberPSDState(
            url: currentFileURL,
            canvasSize: canvasSize,
            layers: layers,
            slotsByLayer: slotsByLayer,
            enabledByLayer: enabledMap,
            copyBackupToDisk: true
        )
        puppet.saveCurrentPresetState(immediate: true)
        dismiss()
    }
}

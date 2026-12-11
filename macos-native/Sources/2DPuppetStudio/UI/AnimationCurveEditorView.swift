import SwiftUI
import AppKit

/// Interactive Cubic Bezier & Monotonic Hermite Graph Editor for fine-tuning easing curves
/// (Ease In / Ease Out / Ease In-Out / Linear / Hold / Custom Bezier handles).
public struct AnimationCurveEditorView: View {
    @ObservedObject public var anim: PuppetAnimationController
    public var timeStart: Double
    public var pixelsPerSecond: CGFloat
    public var scrollOffsetX: CGFloat

    @State private var hiddenChannels: Set<String> = []
    @State private var activeKeyDrag: KeyDragState? = nil
    @State private var activeHandleDrag: HandleDragState? = nil
    @State private var marqueeState: MarqueeState? = nil
    @State private var dragReadout: String = ""

    private struct MarqueeState {
        let startLocation: CGPoint
        var currentLocation: CGPoint
        let baseSelection: Set<String>
        let additive: Bool
        var didDrag: Bool
    }

    private struct KeyDragState {
        let channelID: String
        let keyID: String
        let startTime: Double
        let startValue: Double
        let startLocation: CGPoint
        let baseClip: AnimationClip
        let selectedKeyIDs: Set<String>
        let snapshotPushed: Bool
    }

    private struct HandleDragState {
        let channelID: String
        let keyID: String
        let isOutHandle: Bool // true = P1 (outgoing), false = P2 (incoming of segment)
        let k0Time: Double
        let k0Value: Double
        let k1Time: Double
        let k1Value: Double
        let startHandles: CubicBezierHandles
    }

    public init(
        anim: PuppetAnimationController,
        timeStart: Double = 0.0,
        pixelsPerSecond: CGFloat,
        scrollOffsetX: CGFloat
    ) {
        self.anim = anim
        self.timeStart = timeStart
        self.pixelsPerSecond = pixelsPerSecond
        self.scrollOffsetX = scrollOffsetX
    }

    private var activeSubTrack: AnimationSubTrack? {
        if let id = anim.selectedSubTrackID {
            return AnimationTrackRegistry.subTracks.first(where: { $0.id == id })
        }
        return AnimationTrackRegistry.subTracks.first(where: { $0.id == "leftArm.ik" })
    }

    private var scalarChannelSpecs: [AnimationChannelSpec] {
        guard let sub = activeSubTrack else { return [] }
        return sub.channelIDs.compactMap { id in
            guard let spec = AnimationTrackRegistry.channelByID[id], !spec.isDiscrete else { return nil }
            return spec
        }
    }

    private var visibleSpecs: [AnimationChannelSpec] {
        let specs = scalarChannelSpecs
        let filtered = specs.filter { !hiddenChannels.contains($0.id) }
        return filtered.isEmpty ? specs : filtered
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Channel legend & curve header bar
            HStack(spacing: 8) {
                if let sub = activeSubTrack {
                    Text("Curves: \(sub.title)")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(scalarChannelSpecs) { spec in
                            let visible = !hiddenChannels.contains(spec.id)
                            let keyCount = anim.activeClip.scalarTracks[spec.id]?.count ?? 0
                            Button {
                                if hiddenChannels.contains(spec.id) {
                                    hiddenChannels.remove(spec.id)
                                } else {
                                    hiddenChannels.insert(spec.id)
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(Color(hexString: spec.colorHex))
                                        .frame(width: 7, height: 7)
                                    Text(spec.label)
                                        .font(.system(size: 10, weight: .medium))
                                    if keyCount > 0 {
                                        Text("\(keyCount)")
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(visible ? Color.white.opacity(0.10) : Color.white.opacity(0.03))
                                .foregroundStyle(visible ? .white : .secondary)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Spacer()
                if !dragReadout.isEmpty {
                    Text(dragReadout)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.55))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                Text("Drag points to adjust · Drag Bezier handles to sculpt easing")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.32))

            Divider().overlay(Color.white.opacity(0.08))

            // Interactive Curve Canvas
            GeometryReader { geo in
                let bounds = computeValueBounds(for: visibleSpecs)
                let padTop: CGFloat = 14
                let padBottom: CGFloat = 14
                let plotH = max(40, geo.size.height - padTop - padBottom)
                let timeToX: (Double) -> CGFloat = { t in
                    CGFloat(t - timeStart) * pixelsPerSecond - scrollOffsetX
                }
                let xToTime: (CGFloat) -> Double = { x in
                    max(0.0, Double((x + scrollOffsetX) / max(10, pixelsPerSecond)) + timeStart)
                }
                let valToY: (Double) -> CGFloat = { v in
                    let norm = (v - bounds.minVal) / max(1e-4, bounds.maxVal - bounds.minVal)
                    return padTop + plotH * (1.0 - CGFloat(norm))
                }
                let yToVal: (CGFloat) -> Double = { y in
                    let norm = 1.0 - Double((y - padTop) / max(1.0, plotH))
                    return bounds.minVal + norm * (bounds.maxVal - bounds.minVal)
                }

                ZStack {
                    Canvas { ctx, size in
                        // Background grid (5 horizontal value ticks)
                        let gridLines = 4
                        for g in 0...gridLines {
                            let frac = CGFloat(g) / CGFloat(gridLines)
                            let y = padTop + plotH * frac
                            var p = Path()
                            p.move(to: CGPoint(x: 0, y: y))
                            p.addLine(to: CGPoint(x: size.width, y: y))
                            ctx.stroke(p, with: .color(.white.opacity(0.06)), lineWidth: 1)

                            let val = bounds.maxVal - Double(frac) * (bounds.maxVal - bounds.minVal)
                            ctx.draw(
                                Text(String(format: "%.2f", val))
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.38)),
                                at: CGPoint(x: 24, y: y - 6)
                            )
                        }

                        // Zero axis highlight if within range
                        if bounds.minVal < 0.0 && bounds.maxVal > 0.0 {
                            let y0 = valToY(0.0)
                            var p0 = Path()
                            p0.move(to: CGPoint(x: 0, y: y0))
                            p0.addLine(to: CGPoint(x: size.width, y: y0))
                            ctx.stroke(p0, with: .color(.white.opacity(0.16)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        }

                        // Vertical second ticks
                        let maxSec = Int(ceil(anim.activeClip.duration)) + 2
                        for s in 0...maxSec {
                            let x = timeToX(Double(s))
                            if x < -10 || x > size.width + 10 { continue }
                            var vp = Path()
                            vp.move(to: CGPoint(x: x, y: 0))
                            vp.addLine(to: CGPoint(x: x, y: size.height))
                            ctx.stroke(vp, with: .color(.white.opacity(0.06)), lineWidth: 1)
                        }

                        // Plot each visible channel curve
                        for spec in visibleSpecs {
                            guard let keys = anim.activeClip.scalarTracks[spec.id], !keys.isEmpty else { continue }
                            let strokeColor = Color(hexString: spec.colorHex)

                            // Dense sampled curve path
                            let tMin = max(0.0, xToTime(0) - 0.1)
                            let tMax = min(anim.activeClip.duration + 1.0, xToTime(size.width) + 0.1)
                            let steps = max(40, Int(size.width / 3.0))
                            var curvePath = Path()
                            for step in 0...steps {
                                let t = tMin + (tMax - tMin) * (Double(step) / Double(steps))
                                let v = AnimationCurveEvaluator.evaluateScalar(
                                    keyframes: keys,
                                    at: t,
                                    defaultValue: spec.defaultValue,
                                    isAngle: spec.isAngle
                                )
                                let pt = CGPoint(x: timeToX(t), y: valToY(v))
                                if step == 0 { curvePath.move(to: pt) } else { curvePath.addLine(to: pt) }
                            }
                            ctx.stroke(curvePath, with: .color(strokeColor.opacity(0.90)), lineWidth: 2.0)

                            // Bezier tangent handles for selected keyframes that have a next segment
                            for i in 0..<(keys.count - 1) {
                                let k0 = keys[i]
                                let k1 = keys[i + 1]
                                let isSegSelected = anim.selectedKeyframeIDs.contains(k0.id) || anim.selectedKeyframeIDs.contains(k1.id)
                                guard isSegSelected, k0.easing != .hold else { continue }

                                let h = resolvedHandles(for: k0)
                                let dt = max(1e-5, k1.time - k0.time)
                                let dv = spec.isAngle
                                    ? AnimationCurveEvaluator.shortestAngleDelta(from: k0.value, to: k1.value)
                                    : (k1.value - k0.value)

                                let p0 = CGPoint(x: timeToX(k0.time), y: valToY(k0.value))
                                let p3 = CGPoint(x: timeToX(k1.time), y: valToY(k0.value + dv))
                                let (p1, p2) = handlePointsInView(
                                    k0Time: k0.time, k0Val: k0.value, dt: dt, dv: dv,
                                    handles: h, timeToX: timeToX, valToY: valToY
                                )

                                var stem1 = Path()
                                stem1.move(to: p0)
                                stem1.addLine(to: p1)
                                ctx.stroke(stem1, with: .color(.yellow.opacity(0.75)), style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))

                                var stem2 = Path()
                                stem2.move(to: p3)
                                stem2.addLine(to: p2)
                                ctx.stroke(stem2, with: .color(.yellow.opacity(0.75)), style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))

                                for hp in [p1, p2] {
                                    let r = CGRect(x: hp.x - 4.5, y: hp.y - 4.5, width: 9, height: 9)
                                    ctx.fill(Path(ellipseIn: r), with: .color(.yellow))
                                    ctx.stroke(Path(ellipseIn: r), with: .color(.black), lineWidth: 1.2)
                                }
                            }

                            // Draw Keyframe Points
                            for k in keys {
                                let pt = CGPoint(x: timeToX(k.time), y: valToY(k.value))
                                if pt.x < -12 || pt.x > size.width + 12 { continue }
                                let sel = anim.selectedKeyframeIDs.contains(k.id)
                                let r: CGFloat = sel ? 5.5 : 4.2
                                let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                                if k.easing == .hold {
                                    ctx.fill(Path(rect), with: .color(sel ? .yellow : strokeColor))
                                    ctx.stroke(Path(rect), with: .color(.black), lineWidth: 1.2)
                                } else {
                                    ctx.fill(Path(ellipseIn: rect), with: .color(sel ? .yellow : strokeColor))
                                    ctx.stroke(Path(ellipseIn: rect), with: .color(.black), lineWidth: 1.3)
                                }
                            }
                        }

                        // Playhead vertical cursor (isolated into separate PlayheadLineOverlay below for 60fps playback)
                    }
                    .id(anim.clipRevision)
                    .background(Color(red: 0.06, green: 0.07, blue: 0.10))
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                handleCurvePointerDrag(
                                    value: value,
                                    timeToX: timeToX,
                                    xToTime: xToTime,
                                    valToY: valToY,
                                    yToVal: yToVal
                                )
                            }
                            .onEnded { value in
                                if let mq = marqueeState, !mq.didDrag {
                                    // Quick click on empty space -> scrub playhead & clear selection
                                    anim.isPlaying = false
                                    anim.playheadTime = max(0.0, min(anim.activeClip.duration, xToTime(value.startLocation.x)))
                                    if !mq.additive {
                                        anim.selectedKeyframeIDs.removeAll()
                                    }
                                }
                                activeKeyDrag = nil
                                activeHandleDrag = nil
                                marqueeState = nil
                                dragReadout = ""
                            }
                    )
                    .overlay(alignment: .topLeading) {
                        if let mq = marqueeState, mq.didDrag {
                            let rx = min(mq.startLocation.x, mq.currentLocation.x)
                            let ry = min(mq.startLocation.y, mq.currentLocation.y)
                            let rw = abs(mq.currentLocation.x - mq.startLocation.x)
                            let rh = abs(mq.currentLocation.y - mq.startLocation.y)
                            Rectangle()
                                .fill(Color.purple.opacity(0.20))
                                .overlay(
                                    Rectangle().stroke(Color.purple.opacity(0.9), style: StrokeStyle(lineWidth: 1.25, dash: [4, 3]))
                                )
                                .frame(width: rw, height: rh)
                                .offset(x: rx, y: ry)
                                .allowsHitTesting(false)
                        }
                    }

                    TimelinePlayheadLineView(
                        clock: anim.playheadClock,
                        isRecording: anim.isRecording,
                        timeStart: timeStart,
                        pixelsPerSecond: pixelsPerSecond,
                        scrollOffsetX: scrollOffsetX
                    )
                    .allowsHitTesting(false)
                }
            }
        }
    }

    private func computeValueBounds(for specs: [AnimationChannelSpec]) -> (minVal: Double, maxVal: Double) {
        var lo = Double.infinity
        var hi = -Double.infinity
        for s in specs {
            if let keys = anim.activeClip.scalarTracks[s.id] {
                for k in keys {
                    lo = min(lo, k.value)
                    hi = max(hi, k.value)
                }
            }
        }
        if !lo.isFinite || !hi.isFinite {
            return (-1.0, 1.0)
        }
        let span = max(0.25, hi - lo)
        return (lo - span * 0.22, hi + span * 0.22)
    }

    private func resolvedHandles(for k: ScalarKeyframe) -> CubicBezierHandles {
        if k.easing == .bezier, let h = k.handles { return h }
        return k.easing.defaultNormalizedHandles
    }

    private func handlePointsInView(
        k0Time: Double,
        k0Val: Double,
        dt: Double,
        dv: Double,
        handles h: CubicBezierHandles,
        timeToX: (Double) -> CGFloat,
        valToY: (Double) -> CGFloat
    ) -> (CGPoint, CGPoint) {
        let t1 = k0Time + dt * h.x1
        let t2 = k0Time + dt * h.x2
        let v1: Double
        let v2: Double
        if h.absoluteValueTangents == true {
            v1 = k0Val + h.y1
            v2 = k0Val + dv + h.y2
        } else {
            v1 = k0Val + dv * h.y1
            v2 = k0Val + dv * h.y2
        }
        return (CGPoint(x: timeToX(t1), y: valToY(v1)), CGPoint(x: timeToX(t2), y: valToY(v2)))
    }

    private func handleCurvePointerDrag(
        value: DragGesture.Value,
        timeToX: (Double) -> CGFloat,
        xToTime: (CGFloat) -> Double,
        valToY: (Double) -> CGFloat,
        yToVal: (CGFloat) -> Double
    ) {
        let loc = value.location
        let optHeld = NSEvent.modifierFlags.contains(.option)

        // Continue an active Bezier tangent handle drag
        if let hDrag = activeHandleDrag {
            let dt = max(1e-5, hDrag.k1Time - hDrag.k0Time)
            let dv = hDrag.k1Value - hDrag.k0Value
            let curT = xToTime(loc.x)
            let curV = yToVal(loc.y)
            let normX = max(0.02, min(0.98, (curT - hDrag.k0Time) / dt))
            var nextH = hDrag.startHandles

            if nextH.absoluteValueTangents == true || abs(dv) < 0.04 {
                nextH.absoluteValueTangents = true
                if hDrag.isOutHandle {
                    nextH.x1 = normX
                    nextH.y1 = curV - hDrag.k0Value
                } else {
                    nextH.x2 = normX
                    nextH.y2 = curV - hDrag.k1Value
                }
            } else {
                let normY = max(-0.6, min(1.6, (curV - hDrag.k0Value) / dv))
                if hDrag.isOutHandle {
                    nextH.x1 = normX
                    nextH.y1 = normY
                } else {
                    nextH.x2 = normX
                    nextH.y2 = normY
                }
            }

            let tMode: TangentMode = optHeld ? .broken : .aligned
            anim.mutateActiveClip(recordUndo: false) { clip in
                clip.updateHandles(channelID: hDrag.channelID, keyframeID: hDrag.keyID, handles: nextH, tangentMode: tMode)
            }
            dragReadout = String(format: "Bezier (%.2f, %.2f) – (%.2f, %.2f)", nextH.x1, nextH.y1, nextH.x2, nextH.y2)
            return
        }

        // Continue an active marquee box-selection
        if var mq = marqueeState {
            mq.currentLocation = loc
            if !mq.didDrag && hypot(loc.x - mq.startLocation.x, loc.y - mq.startLocation.y) >= 4.0 {
                mq.didDrag = true
            }
            marqueeState = mq
            if mq.didDrag {
                let minX = min(mq.startLocation.x, loc.x)
                let maxX = max(mq.startLocation.x, loc.x)
                let minY = min(mq.startLocation.y, loc.y)
                let maxY = max(mq.startLocation.y, loc.y)
                var hitSet = mq.additive ? mq.baseSelection : Set<String>()
                for spec in visibleSpecs {
                    guard let keys = anim.activeClip.scalarTracks[spec.id] else { continue }
                    for k in keys {
                        let kx = timeToX(k.time)
                        let ky = valToY(k.value)
                        if kx >= minX && kx <= maxX && ky >= minY && ky <= maxY {
                            hitSet.insert(k.id)
                        }
                    }
                }
                anim.selectedKeyframeIDs = hitSet
                dragReadout = hitSet.isEmpty ? "" : "Selected \(hitSet.count) key\(hitSet.count == 1 ? "" : "s")"
            }
            return
        }

        // Continue an active keyframe dot drag (supports single & multi-key drag!)
        if let kDrag = activeKeyDrag {
            let targetT = kDrag.baseClip.quantizeTime(xToTime(loc.x), snap: !optHeld)
            let targetV = yToVal(loc.y)
            var dt = targetT - kDrag.startTime
            var dv = targetV - kDrag.startValue
            if NSEvent.modifierFlags.contains(.shift) {
                if abs(loc.x - kDrag.startLocation.x) >= abs(loc.y - kDrag.startLocation.y) {
                    dv = 0
                } else {
                    dt = 0
                }
            }
            let selIDs = kDrag.selectedKeyIDs
            var movedCount = 0
            anim.mutateActiveClip(recordUndo: false) { clip in
                clip = kDrag.baseClip
                for (ch, origKeys) in clip.scalarTracks {
                    var updated = origKeys
                    var touched = false
                    for i in updated.indices where selIDs.contains(updated[i].id) {
                        touched = true
                        movedCount += 1
                        updated[i].time = clip.quantizeTime(max(0.0, updated[i].time + dt), snap: !optHeld)
                        updated[i].value += dv
                    }
                    if touched {
                        updated.sort { $0.time < $1.time }
                        clip.scalarTracks[ch] = updated
                    }
                }
            }
            if movedCount > 1 {
                dragReadout = String(format: "%d keys  Δt=%+.2fs  Δv=%+.2f", movedCount, dt, dv)
            } else {
                dragReadout = String(format: "t=%.2fs  v=%.3f", max(0.0, kDrag.startTime + dt), kDrag.startValue + dv)
            }
            return
        }

        // Hit test 1: Bezier tangent handles on selected segments
        for spec in visibleSpecs {
            guard let keys = anim.activeClip.scalarTracks[spec.id], keys.count >= 2 else { continue }
            for i in 0..<(keys.count - 1) {
                let k0 = keys[i]
                let k1 = keys[i + 1]
                guard anim.selectedKeyframeIDs.contains(k0.id) || anim.selectedKeyframeIDs.contains(k1.id),
                      k0.easing != .hold else { continue }
                let h = resolvedHandles(for: k0)
                let dt = max(1e-5, k1.time - k0.time)
                let dv = spec.isAngle
                    ? AnimationCurveEvaluator.shortestAngleDelta(from: k0.value, to: k1.value)
                    : (k1.value - k0.value)
                let (p1, p2) = handlePointsInView(
                    k0Time: k0.time, k0Val: k0.value, dt: dt, dv: dv,
                    handles: h, timeToX: timeToX, valToY: valToY
                )
                if hypot(value.startLocation.x - p1.x, value.startLocation.y - p1.y) <= 11 {
                    anim.pushUndoSnapshot(anim.activeClip)
                    activeHandleDrag = HandleDragState(
                        channelID: spec.id, keyID: k0.id, isOutHandle: true,
                        k0Time: k0.time, k0Value: k0.value, k1Time: k1.time, k1Value: k0.value + dv,
                        startHandles: h
                    )
                    return
                }
                if hypot(value.startLocation.x - p2.x, value.startLocation.y - p2.y) <= 11 {
                    anim.pushUndoSnapshot(anim.activeClip)
                    activeHandleDrag = HandleDragState(
                        channelID: spec.id, keyID: k0.id, isOutHandle: false,
                        k0Time: k0.time, k0Value: k0.value, k1Time: k1.time, k1Value: k0.value + dv,
                        startHandles: h
                    )
                    return
                }
            }
        }

        // Hit test 2: Keyframe dots
        let shiftOrCmdHeld = NSEvent.modifierFlags.contains(.shift) || NSEvent.modifierFlags.contains(.command)
        for spec in visibleSpecs {
            guard let keys = anim.activeClip.scalarTracks[spec.id] else { continue }
            for k in keys {
                let pt = CGPoint(x: timeToX(k.time), y: valToY(k.value))
                if hypot(value.startLocation.x - pt.x, value.startLocation.y - pt.y) <= 11 {
                    if shiftOrCmdHeld {
                        if anim.selectedKeyframeIDs.contains(k.id) {
                            anim.selectedKeyframeIDs.remove(k.id)
                        } else {
                            anim.selectedKeyframeIDs.insert(k.id)
                        }
                    } else if !anim.selectedKeyframeIDs.contains(k.id) {
                        anim.selectedKeyframeIDs = [k.id]
                    }
                    let dragSel = anim.selectedKeyframeIDs.contains(k.id) ? anim.selectedKeyframeIDs : Set([k.id])
                    let snapshot = anim.activeClip
                    anim.pushUndoSnapshot(snapshot)
                    activeKeyDrag = KeyDragState(
                        channelID: spec.id,
                        keyID: k.id,
                        startTime: k.time,
                        startValue: k.value,
                        startLocation: value.startLocation,
                        baseClip: snapshot,
                        selectedKeyIDs: dragSel,
                        snapshotPushed: true
                    )
                    return
                }
            }
        }

        // Empty space: drag = Marquee box-select keyframes, click (no drag) = scrub playhead!
        marqueeState = MarqueeState(
            startLocation: value.startLocation,
            currentLocation: loc,
            baseSelection: anim.selectedKeyframeIDs,
            additive: shiftOrCmdHeld,
            didDrag: false
        )
    }
}

// MARK: - Hex Color Helper for Timeline & Curves

public extension Color {
    init(hexString: String) {
        let cleaned = hexString.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

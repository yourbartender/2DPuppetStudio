import Foundation

public struct SimplificationResult: Sendable {
    public let clip: AnimationClip
    public let stats: SimplificationStats
}

/// 4-Stage Motion Capture Keyframe Reduction & Glitch-Rejection Pipeline:
/// 1. Angle unwrapping + Pop-out-and-back tracking glitch scrubbing (1..5 frame jumps + Hampel outlier filter)
/// 2. Static/untracked channel pruning (0 keyframes emitted for resting limbs) + discrete state hysteresis debounce
/// 3. Hold-plateau collapse + blink-peak locking + recursive error-bounded cubic curve fitting (1D & joint 2D XY)
/// 4. Backward redundancy pruning + optional ±1-frame sibling timestamp clustering
public enum KeyframeSimplifier {

    /// High-level channels captured during live mocap recording (sub-part FK fine-tune channels stay empty!)
    private static let recordedScalarChannelIDs: [String] = {
        let ch = AnimationTrackRegistry.Ch.self
        return [
            // Body & Root
            ch.rootX, ch.rootY, ch.rootScale, ch.torsoRoll, ch.bodyTurn,
            // Head & Face
            ch.headX, ch.headY, ch.headRoll, ch.headYaw, ch.headPitch,
            ch.blinkL, ch.blinkR, ch.browRaise, ch.browFurrow,
            ch.mouthOpen, ch.mouthSmile, ch.mouthPucker,
            // Left Arm (Main IK + Wrist + Curl)
            ch.armLIkX, ch.armLIkY, ch.armLElbowPole, ch.armLWristRot, ch.armLDepthScale, ch.armLFingerCurl,
            // Right Arm (Main IK + Wrist + Curl)
            ch.armRIkX, ch.armRIkY, ch.armRElbowPole, ch.armRWristRot, ch.armRDepthScale, ch.armRFingerCurl,
            // Left Leg (Main IK)
            ch.legLIkX, ch.legLIkY, ch.legLKneePole, ch.legLFootTilt,
            // Right Leg (Main IK)
            ch.legRIkX, ch.legRIkY, ch.legRKneePole, ch.legRFootTilt,
        ]
    }()

    private static let recordedDiscreteChannelIDs: [String] = {
        let ch = AnimationTrackRegistry.Ch.self
        return [
            ch.viseme,
            ch.armLPalmFlip, ch.armLGesture,
            ch.armRPalmFlip, ch.armRGesture,
        ]
    }()

    /// Simplifies a recorded sequence of `RecordedPoseSample`s and writes the resulting tracks
    /// for all `armedGroups` into `baseClip` (preserving unarmed groups for Overdub!).
    public static func simplifyTake(
        samples: [RecordedPoseSample],
        into baseClip: AnimationClip,
        armedGroups: Set<AnimationGroupID>,
        options: SimplificationOptions = SimplificationOptions()
    ) -> SimplificationResult {
        var outClip = baseClip
        var stats = SimplificationStats(rawFrameCount: samples.count)

        guard !samples.isEmpty else {
            return SimplificationResult(clip: outClip, stats: stats)
        }

        let sortedSamples = samples.sorted { $0.time < $1.time }
        let times = sortedSamples.map(\.time)
        let takeStart = times.first ?? 0.0
        let takeEnd = times.last ?? 0.0
        let tolMult = max(0.0, options.toleranceMultiplier)
        let snapFPS = options.snapFPS

        // Helper to replace keys inside [takeStart, takeEnd] (preserving earlier/later keys during punch-in overdub)
        func mergeScalarTrack(_ chID: String, newKeys: [ScalarKeyframe]) {
            var existing = outClip.scalarTracks[chID] ?? []
            existing.removeAll { $0.time >= takeStart - 0.005 && $0.time <= takeEnd + 0.005 }
            existing.append(contentsOf: newKeys)
            existing.sort { $0.time < $1.time }
            if existing.isEmpty {
                outClip.scalarTracks.removeValue(forKey: chID)
            } else {
                outClip.scalarTracks[chID] = existing
            }
        }

        func mergeDiscreteTrack(_ chID: String, newKeys: [DiscreteKeyframe]) {
            var existing = outClip.discreteTracks[chID] ?? []
            existing.removeAll { $0.time >= takeStart - 0.005 && $0.time <= takeEnd + 0.005 }
            existing.append(contentsOf: newKeys)
            existing.sort { $0.time < $1.time }
            if existing.isEmpty {
                outClip.discreteTracks.removeValue(forKey: chID)
            } else {
                outClip.discreteTracks[chID] = existing
            }
        }

        var handledCoupled: Set<String> = []
        var primaryAnchorsByGroup: [AnimationGroupID: [Double]] = [:]

        // 1. Scalar Channels (Coupled 2D pairs first, then standalone 1D)
        for chID in recordedScalarChannelIDs {
            guard !handledCoupled.contains(chID),
                  let spec = AnimationTrackRegistry.channelByID[chID],
                  armedGroups.contains(spec.group) else { continue }

            // Check if this channel has a coupled 2D partner (e.g. armL.ikX <-> armL.ikY)
            if let partnerID = spec.coupledPartnerID,
               let partnerSpec = AnimationTrackRegistry.channelByID[partnerID],
               recordedScalarChannelIDs.contains(partnerID) {
                handledCoupled.insert(chID)
                handledCoupled.insert(partnerID)
                stats.rawChannelSamples += sortedSamples.count * 2

                var xs = sortedSamples.map { $0.pose.scalarValue(for: chID) }
                var ys = sortedSamples.map { $0.pose.scalarValue(for: partnerID) }

                if options.enableGlitchFilter && sortedSamples.count >= 4 {
                    let jumpTol = max(0.05, spec.glitchJumpThreshold / max(0.25, options.glitchFilterStrength))
                    let scrubbed = scrubGlitches2D(times: times, xs: &xs, ys: &ys, jumpThreshold: jumpTol)
                    stats.scrubbedGlitchFrames += scrubbed
                }

                let effEps = spec.simplifyEpsilon * max(0.0, tolMult)
                // Keep static-channel pruning strictly at the base resting deadzone so raising the
                // simplification slider reduces keyframe density (down to start/end) without wiping moving limbs!
                let pruneEps = spec.simplifyEpsilon * 0.85

                // Prune if stationary at default across entire take
                var maxDev = 0.0
                for i in 0..<sortedSamples.count {
                    let d = hypot(xs[i] - spec.defaultValue, ys[i] - partnerSpec.defaultValue)
                    if d > maxDev { maxDev = d }
                }
                if maxDev <= pruneEps {
                    mergeScalarTrack(chID, newKeys: [])
                    mergeScalarTrack(partnerID, newKeys: [])
                    stats.prunedChannels += 2
                    continue
                }

                let (keysX, keysY) = simplifyCoupled2D(
                    times: times,
                    xs: xs,
                    ys: ys,
                    epsilon: effEps,
                    snapFPS: snapFPS
                )
                mergeScalarTrack(chID, newKeys: keysX)
                mergeScalarTrack(partnerID, newKeys: keysY)
                stats.activeChannels += 2
                stats.outputKeyframeCount += keysX.count + keysY.count
                if primaryAnchorsByGroup[spec.group] == nil {
                    primaryAnchorsByGroup[spec.group] = keysX.map(\.time)
                }
                continue
            }

            // Standalone 1D scalar channel
            stats.rawChannelSamples += sortedSamples.count
            var values = sortedSamples.map { $0.pose.scalarValue(for: chID) }
            if spec.isAngle {
                values = unwrapAngles(values)
            }

            if options.enableGlitchFilter && sortedSamples.count >= 4 {
                let jumpTol = max(0.05, spec.glitchJumpThreshold / max(0.25, options.glitchFilterStrength))
                if !spec.isBlinkPeakProtected {
                    let scrubbed = scrubGlitches1D(times: times, values: &values, jumpThreshold: jumpTol)
                    stats.scrubbedGlitchFrames += scrubbed
                }
            }

            let effEps = spec.simplifyEpsilon * max(0.0, tolMult)
            let pruneEps = spec.simplifyEpsilon * 0.85
            var maxDev = 0.0
            for v in values {
                let d = spec.isAngle
                    ? abs(AnimationCurveEvaluator.shortestAngleDelta(from: spec.defaultValue, to: v))
                    : abs(v - spec.defaultValue)
                if d > maxDev { maxDev = d }
            }
            if maxDev <= pruneEps {
                mergeScalarTrack(chID, newKeys: [])
                stats.prunedChannels += 1
                continue
            }

            var keys = simplify1D(
                times: times,
                values: values,
                epsilon: effEps,
                isAngle: spec.isAngle,
                protectBlinkPeaks: spec.isBlinkPeakProtected && options.preserveBlinkPeaks,
                snapFPS: snapFPS
            )

            // Optional Stage 4: Sibling timestamp clustering within ±1 frame of primary IK timestamps
            if options.clusterSiblingKeys,
               let anchors = primaryAnchorsByGroup[spec.group],
               !anchors.isEmpty,
               !spec.isBlinkPeakProtected,
               tolMult > 0.001 {
                let clusterTol = 1.05 / max(15.0, snapFPS ?? outClip.fps)
                keys = clusterTimestamps(keys: keys, toward: anchors, tolerance: clusterTol, times: times, values: values, maxAllowedErr: effEps * 1.35)
            }

            mergeScalarTrack(chID, newKeys: keys)
            stats.activeChannels += 1
            stats.outputKeyframeCount += keys.count
        }

        // 2. Discrete Channels (Viseme, Palm Flip, Future Gestures) with Hysteresis Debounce
        for chID in recordedDiscreteChannelIDs {
            guard let spec = AnimationTrackRegistry.channelByID[chID],
                  armedGroups.contains(spec.group) else { continue }
            stats.rawChannelSamples += sortedSamples.count
            let rawVals = sortedSamples.map { $0.pose.discreteValue(for: chID) }
            let keys = simplifyDiscrete(
                times: times,
                values: rawVals,
                defaultValue: spec.defaultDiscreteValue,
                minHoldSeconds: tolMult <= 0.001 ? 0.0 : 0.055,
                snapFPS: snapFPS
            )
            if keys.isEmpty {
                mergeDiscreteTrack(chID, newKeys: [])
                stats.prunedChannels += 1
            } else {
                mergeDiscreteTrack(chID, newKeys: keys)
                stats.activeChannels += 1
                stats.outputKeyframeCount += keys.count
            }
        }

        outClip.duration = max(outClip.duration, takeEnd + 0.5)
        return SimplificationResult(clip: outClip, stats: stats)
    }

    // MARK: - On-Demand Clip De-Glitcher (Remove Spikes from Existing Keyframes)

    /// Scans an existing `AnimationClip` for sudden pop-out-and-back glitch keyframes and removes them.
    /// Returns the number of faulty keyframes removed.
    @discardableResult
    public static func deglitchClip(_ clip: inout AnimationClip, strength: Double = 1.0) -> Int {
        var removedCount = 0
        let s = max(0.25, strength)

        for chID in Array(clip.scalarTracks.keys) {
            guard let spec = AnimationTrackRegistry.channelByID[chID],
                  !spec.isBlinkPeakProtected,
                  var keys = clip.scalarTracks[chID],
                  keys.count >= 3 else { continue }

            let threshold = max(0.04, (spec.glitchJumpThreshold * 0.75) / s)
            var badIndices: Set<Int> = []
            var i = 1
            while i < keys.count - 1 {
                // Check glitch islands of length 1..3 keyframes spanning <= 0.25s
                var found = false
                for islandLen in 1...min(3, keys.count - 1 - i) {
                    let left = keys[i - 1]
                    let rightIdx = i + islandLen
                    let right = keys[rightIdx]
                    let dt = right.time - left.time
                    if dt > 0.28 { break }

                    var maxExcursion = 0.0
                    for j in i..<rightIdx {
                        let frac = dt > 1e-5 ? (keys[j].time - left.time) / dt : 0.5
                        let baseline = left.value + (right.value - left.value) * frac
                        let exc = abs(keys[j].value - baseline)
                        if exc > maxExcursion { maxExcursion = exc }
                    }
                    let endpointDiff = abs(right.value - left.value)
                    if maxExcursion > threshold && maxExcursion > endpointDiff * 2.2 {
                        for j in i..<rightIdx { badIndices.insert(j) }
                        i = rightIdx
                        found = true
                        break
                    }
                }
                if !found { i += 1 }
            }

            if !badIndices.isEmpty {
                keys = keys.enumerated().compactMap { badIndices.contains($0.offset) ? nil : $0.element }
                clip.scalarTracks[chID] = keys
                removedCount += badIndices.count
            }
        }
        return removedCount
    }

    // MARK: - Stage 1.5: Pre-Simplification Tracking Glitch Scrubbers

    /// Removes sudden 1..5 frame pop-out-and-back spikes and isolated Hampel outliers on a 1D signal.
    @discardableResult
    public static func scrubGlitches1D(
        times: [Double],
        values: inout [Double],
        jumpThreshold: Double
    ) -> Int {
        let n = values.count
        guard n >= 4 else { return 0 }
        var scrubbed = 0

        // Pass A: Pop-out-and-back island detector (catches 1..5 frame false-positive webcam jumps!)
        var i = 1
        while i < n - 1 {
            let maxW = min(5, n - 1 - i)
            var bridged = false
            for w in 1...maxW {
                let leftIdx = i - 1
                let rightIdx = i + w
                let dt = times[rightIdx] - times[leftIdx]
                if dt > 0.25 { break }

                let vL = values[leftIdx]
                let vR = values[rightIdx]
                let baseSpan = abs(vR - vL)
                var maxExc = 0.0
                for j in i..<rightIdx {
                    let frac = dt > 1e-5 ? (times[j] - times[leftIdx]) / dt : 0.5
                    let base = vL + (vR - vL) * frac
                    let exc = abs(values[j] - base)
                    if exc > maxExc { maxExc = exc }
                }

                if maxExc > jumpThreshold && maxExc > max(jumpThreshold * 0.65, baseSpan * 2.5) {
                    for j in i..<rightIdx {
                        let frac = dt > 1e-5 ? (times[j] - times[leftIdx]) / dt : 0.5
                        values[j] = vL + (vR - vL) * frac
                        scrubbed += 1
                    }
                    i = rightIdx
                    bridged = true
                    break
                }
            }
            if !bridged { i += 1 }
        }

        // Pass B: 5-point Hampel / median outlier scrubber for residual single-frame spikes
        if n >= 5 {
            let original = values
            for idx in 2..<(n - 2) {
                var win = [original[idx - 2], original[idx - 1], original[idx], original[idx + 1], original[idx + 2]]
                win.sort()
                let median = win[2]
                let mad = win.map { abs($0 - median) }.sorted()[2]
                let scale = max(jumpThreshold * 0.45, mad * 4.5)
                if abs(original[idx] - median) > scale {
                    values[idx] = 0.5 * (original[idx - 1] + original[idx + 1])
                    scrubbed += 1
                }
            }
        }
        return scrubbed
    }

    /// Removes sudden 1..5 frame pop-out-and-back 2D coordinate jumps (e.g. hand jumping to a room object).
    @discardableResult
    public static func scrubGlitches2D(
        times: [Double],
        xs: inout [Double],
        ys: inout [Double],
        jumpThreshold: Double
    ) -> Int {
        let n = xs.count
        guard n >= 4, ys.count == n else { return 0 }
        var scrubbed = 0

        var i = 1
        while i < n - 1 {
            let maxW = min(5, n - 1 - i)
            var bridged = false
            for w in 1...maxW {
                let leftIdx = i - 1
                let rightIdx = i + w
                let dt = times[rightIdx] - times[leftIdx]
                if dt > 0.25 { break }

                let xL = xs[leftIdx], yL = ys[leftIdx]
                let xR = xs[rightIdx], yR = ys[rightIdx]
                let baseDist = hypot(xR - xL, yR - yL)

                var maxExc = 0.0
                for j in i..<rightIdx {
                    let frac = dt > 1e-5 ? (times[j] - times[leftIdx]) / dt : 0.5
                    let bx = xL + (xR - xL) * frac
                    let by = yL + (yR - yL) * frac
                    let exc = hypot(xs[j] - bx, ys[j] - by)
                    if exc > maxExc { maxExc = exc }
                }

                if maxExc > jumpThreshold && maxExc > max(jumpThreshold * 0.65, baseDist * 2.5) {
                    for j in i..<rightIdx {
                        let frac = dt > 1e-5 ? (times[j] - times[leftIdx]) / dt : 0.5
                        xs[j] = xL + (xR - xL) * frac
                        ys[j] = yL + (yR - yL) * frac
                        scrubbed += 1
                    }
                    i = rightIdx
                    bridged = true
                    break
                }
            }
            if !bridged { i += 1 }
        }
        return scrubbed
    }

    // MARK: - Stage 3: 1D Error-Bounded Cubic Curve Fitting

    public static func simplify1D(
        times: [Double],
        values: [Double],
        epsilon: Double,
        isAngle: Bool = false,
        protectBlinkPeaks: Bool = false,
        snapFPS: Double? = 30.0
    ) -> [ScalarKeyframe] {
        let n = times.count
        guard n > 0 else { return [] }
        if n == 1 {
            return [ScalarKeyframe(time: snapTime(times[0], fps: snapFPS), value: values[0], easing: .easeInOut)]
        }

        // Raw 30fps mode
        if epsilon <= 1e-5 {
            return (0..<n).map { i in
                ScalarKeyframe(time: snapTime(times[i], fps: snapFPS), value: values[i], easing: .linear)
            }
        }

        // 1. Mandatory hard-locked anchors (endpoints + blink apexes) & initial hint splits (hold boundaries + blink shoulders)
        var locked: Set<Int> = [0, n - 1]
        var initialSplits: Set<Int> = [0, n - 1]
        for idx in detectHoldBoundaries1D(times: times, values: values, tolerance: epsilon * 0.55) {
            initialSplits.insert(idx)
        }
        if protectBlinkPeaks {
            let blinkInfo = detectBlinkPeaks(values: values, minPeak: 0.35)
            for idx in blinkInfo.peaks {
                locked.insert(idx)
                initialSplits.insert(idx)
            }
            for idx in blinkInfo.shoulders {
                initialSplits.insert(idx)
            }
        }

        // 2. Recursive error-bounded cubic split on each span
        let sortedSplits = initialSplits.sorted()
        var chosen: Set<Int> = initialSplits
        for k in 0..<(sortedSplits.count - 1) {
            recursiveFit1D(
                start: sortedSplits[k],
                end: sortedSplits[k + 1],
                times: times,
                values: values,
                epsilon: epsilon,
                chosen: &chosen
            )
        }

        // 3. Backward redundancy pruning (remove any non-locked key whose removal keeps full-curve error <= epsilon)
        var indices = chosen.sorted()
        pruneRedundantIndices1D(
            indices: &indices,
            locked: locked,
            times: times,
            values: values,
            epsilon: epsilon
        )

        return buildScalarKeyframes(indices: indices, times: times, values: values, snapFPS: snapFPS)
    }

    private static func recursiveFit1D(
        start: Int,
        end: Int,
        times: [Double],
        values: [Double],
        epsilon: Double,
        chosen: inout Set<Int>
    ) {
        guard end - start > 1 else { return }

        // Estimate boundary slopes from local finite differences, clamped for monotonicity
        let t0 = times[start], t1 = times[end]
        let dt = max(1e-5, t1 - t0)
        let v0 = values[start], v1 = values[end]
        let chordSlope = (v1 - v0) / dt

        let s0 = clampedSegmentSlope(values: values, times: times, at: start, chordSlope: chordSlope)
        let s1 = clampedSegmentSlope(values: values, times: times, at: end, chordSlope: chordSlope)

        var worstIdx = -1
        var worstErr = 0.0
        for i in (start + 1)..<end {
            let u = (times[i] - t0) / dt
            let pred = evalHermite1D(v0: v0, v1: v1, m0: s0 * dt, m1: s1 * dt, t: u)
            let err = abs(values[i] - pred)
            if err > worstErr {
                worstErr = err
                worstIdx = i
            }
        }

        if worstErr <= epsilon || worstIdx <= start || worstIdx >= end {
            return
        }

        // Prefer snapping split point to a nearby local extremum within ±2 samples for cleaner animation poses
        let splitIdx = snapToLocalExtremum(around: worstIdx, minIdx: start + 1, maxIdx: end - 1, values: values)
        chosen.insert(splitIdx)
        recursiveFit1D(start: start, end: splitIdx, times: times, values: values, epsilon: epsilon, chosen: &chosen)
        recursiveFit1D(start: splitIdx, end: end, times: times, values: values, epsilon: epsilon, chosen: &chosen)
    }

    private static func pruneRedundantIndices1D(
        indices: inout [Int],
        locked: Set<Int>,
        times: [Double],
        values: [Double],
        epsilon: Double
    ) {
        var didRemove = true
        while didRemove && indices.count > 2 {
            didRemove = false
            var pos = 1
            while pos < indices.count - 1 {
                let idx = indices[pos]
                if locked.contains(idx) {
                    pos += 1
                    continue
                }
                let prev = indices[pos - 1]
                let next = indices[pos + 1]
                let dt = max(1e-5, times[next] - times[prev])
                let chord = (values[next] - values[prev]) / dt
                let m0 = clampedSegmentSlope(values: values, times: times, at: prev, chordSlope: chord) * dt
                let m1 = clampedSegmentSlope(values: values, times: times, at: next, chordSlope: chord) * dt

                var maxErr = 0.0
                for j in (prev + 1)..<next {
                    let u = (times[j] - times[prev]) / dt
                    let pred = evalHermite1D(v0: values[prev], v1: values[next], m0: m0, m1: m1, t: u)
                    let e = abs(values[j] - pred)
                    if e > maxErr { maxErr = e }
                    if maxErr > epsilon { break }
                }
                if maxErr <= epsilon {
                    indices.remove(at: pos)
                    didRemove = true
                } else {
                    pos += 1
                }
            }
        }
    }

    // MARK: - Stage 3B: Joint 2D Coupled (X, Y) Cubic Fitting

    /// Simplifies a coupled 2D trajectory (e.g. L Hand IK X & Y) jointly so both channels always share
    /// identical keyframe timestamps and clean unified diamonds on the timeline.
    public static func simplifyCoupled2D(
        times: [Double],
        xs: [Double],
        ys: [Double],
        epsilon: Double,
        snapFPS: Double? = 30.0
    ) -> ([ScalarKeyframe], [ScalarKeyframe]) {
        let n = times.count
        guard n > 0, xs.count == n, ys.count == n else { return ([], []) }
        if n == 1 {
            let t = snapTime(times[0], fps: snapFPS)
            return (
                [ScalarKeyframe(time: t, value: xs[0], easing: .easeInOut)],
                [ScalarKeyframe(time: t, value: ys[0], easing: .easeInOut)]
            )
        }
        if epsilon <= 1e-5 {
            let kx = (0..<n).map { ScalarKeyframe(time: snapTime(times[$0], fps: snapFPS), value: xs[$0], easing: .linear) }
            let ky = (0..<n).map { ScalarKeyframe(time: snapTime(times[$0], fps: snapFPS), value: ys[$0], easing: .linear) }
            return (kx, ky)
        }

        let locked: Set<Int> = [0, n - 1]
        var initialSplits: Set<Int> = [0, n - 1]
        for idx in detectHoldBoundaries2D(times: times, xs: xs, ys: ys, tolerance: epsilon * 0.55) {
            initialSplits.insert(idx)
        }

        let sortedSplits = initialSplits.sorted()
        var chosen: Set<Int> = initialSplits
        for k in 0..<(sortedSplits.count - 1) {
            recursiveFit2D(
                start: sortedSplits[k],
                end: sortedSplits[k + 1],
                times: times,
                xs: xs,
                ys: ys,
                epsilon: epsilon,
                chosen: &chosen
            )
        }

        var indices = chosen.sorted()
        pruneRedundantIndices2D(indices: &indices, locked: locked, times: times, xs: xs, ys: ys, epsilon: epsilon)

        let keysX = buildScalarKeyframes(indices: indices, times: times, values: xs, snapFPS: snapFPS)
        let keysY = buildScalarKeyframes(indices: indices, times: times, values: ys, snapFPS: snapFPS)
        return (keysX, keysY)
    }

    private static func recursiveFit2D(
        start: Int,
        end: Int,
        times: [Double],
        xs: [Double],
        ys: [Double],
        epsilon: Double,
        chosen: inout Set<Int>
    ) {
        guard end - start > 1 else { return }
        let t0 = times[start], t1 = times[end]
        let dt = max(1e-5, t1 - t0)
        let chordX = (xs[end] - xs[start]) / dt
        let chordY = (ys[end] - ys[start]) / dt
        let mx0 = clampedSegmentSlope(values: xs, times: times, at: start, chordSlope: chordX) * dt
        let mx1 = clampedSegmentSlope(values: xs, times: times, at: end, chordSlope: chordX) * dt
        let my0 = clampedSegmentSlope(values: ys, times: times, at: start, chordSlope: chordY) * dt
        let my1 = clampedSegmentSlope(values: ys, times: times, at: end, chordSlope: chordY) * dt

        var worstIdx = -1
        var worstErr = 0.0
        for i in (start + 1)..<end {
            let u = (times[i] - t0) / dt
            let px = evalHermite1D(v0: xs[start], v1: xs[end], m0: mx0, m1: mx1, t: u)
            let py = evalHermite1D(v0: ys[start], v1: ys[end], m0: my0, m1: my1, t: u)
            let err = hypot(xs[i] - px, ys[i] - py)
            if err > worstErr {
                worstErr = err
                worstIdx = i
            }
        }

        if worstErr <= epsilon || worstIdx <= start || worstIdx >= end {
            return
        }
        chosen.insert(worstIdx)
        recursiveFit2D(start: start, end: worstIdx, times: times, xs: xs, ys: ys, epsilon: epsilon, chosen: &chosen)
        recursiveFit2D(start: worstIdx, end: end, times: times, xs: xs, ys: ys, epsilon: epsilon, chosen: &chosen)
    }

    private static func pruneRedundantIndices2D(
        indices: inout [Int],
        locked: Set<Int>,
        times: [Double],
        xs: [Double],
        ys: [Double],
        epsilon: Double
    ) {
        var didRemove = true
        while didRemove && indices.count > 2 {
            didRemove = false
            var pos = 1
            while pos < indices.count - 1 {
                let idx = indices[pos]
                if locked.contains(idx) {
                    pos += 1
                    continue
                }
                let prev = indices[pos - 1]
                let next = indices[pos + 1]
                let dt = max(1e-5, times[next] - times[prev])
                let chordX = (xs[next] - xs[prev]) / dt
                let chordY = (ys[next] - ys[prev]) / dt
                let mx0 = clampedSegmentSlope(values: xs, times: times, at: prev, chordSlope: chordX) * dt
                let mx1 = clampedSegmentSlope(values: xs, times: times, at: next, chordSlope: chordX) * dt
                let my0 = clampedSegmentSlope(values: ys, times: times, at: prev, chordSlope: chordY) * dt
                let my1 = clampedSegmentSlope(values: ys, times: times, at: next, chordSlope: chordY) * dt

                var maxErr = 0.0
                for j in (prev + 1)..<next {
                    let u = (times[j] - times[prev]) / dt
                    let px = evalHermite1D(v0: xs[prev], v1: xs[next], m0: mx0, m1: mx1, t: u)
                    let py = evalHermite1D(v0: ys[prev], v1: ys[next], m0: my0, m1: my1, t: u)
                    let e = hypot(xs[j] - px, ys[j] - py)
                    if e > maxErr { maxErr = e }
                    if maxErr > epsilon { break }
                }
                if maxErr <= epsilon {
                    indices.remove(at: pos)
                    didRemove = true
                } else {
                    pos += 1
                }
            }
        }
    }

    // MARK: - Discrete State Hysteresis Debounce & Run-Length Encoding

    public static func simplifyDiscrete(
        times: [Double],
        values: [String],
        defaultValue: String,
        minHoldSeconds: Double = 0.055,
        snapFPS: Double? = 30.0
    ) -> [DiscreteKeyframe] {
        let n = times.count
        guard n > 0, values.count == n else { return [] }

        // If every sample matches default, emit 0 keyframes
        if values.allSatisfy({ $0 == defaultValue }) {
            return []
        }

        // Run-length encode raw runs
        struct Run { let startIdx: Int; let endIdx: Int; let value: String }
        var runs: [Run] = []
        var runStart = 0
        for i in 1..<n {
            if values[i] != values[runStart] {
                runs.append(Run(startIdx: runStart, endIdx: i - 1, value: values[runStart]))
                runStart = i
            }
        }
        runs.append(Run(startIdx: runStart, endIdx: n - 1, value: values[runStart]))

        // Filter out micro-flicker runs shorter than minHoldSeconds
        var filtered: [Run] = []
        for r in runs {
            let runEndT = (r.endIdx + 1 < n) ? times[r.endIdx + 1] : times[r.endIdx]
            let dur = runEndT - times[r.startIdx]
            if minHoldSeconds > 0 && dur < minHoldSeconds && !filtered.isEmpty {
                continue
            }
            if let last = filtered.last, last.value == r.value {
                filtered[filtered.count - 1] = Run(startIdx: last.startIdx, endIdx: r.endIdx, value: last.value)
            } else {
                filtered.append(r)
            }
        }

        guard !filtered.isEmpty else { return [] }
        if filtered.count == 1 && filtered[0].value == defaultValue {
            return []
        }

        var out: [DiscreteKeyframe] = []
        for r in filtered {
            let t = snapTime(times[r.startIdx], fps: snapFPS)
            if let last = out.last {
                if last.value == r.value { continue }
                if abs(last.time - t) < 1e-4 {
                    out[out.count - 1] = DiscreteKeyframe(time: t, value: r.value)
                    continue
                }
            }
            out.append(DiscreteKeyframe(time: t, value: r.value))
        }
        return out
    }

    // MARK: - Helpers (Hold Plateaus, Blink Peaks, Hermite Math, Sibling Clustering)

    private static func detectHoldBoundaries1D(
        times: [Double],
        values: [Double],
        tolerance: Double,
        minHoldDuration: Double = 0.18
    ) -> [Int] {
        let n = values.count
        guard n >= 4 else { return [] }
        var boundaries: [Int] = []
        var i = 0
        while i < n {
            var minV = values[i]
            var maxV = values[i]
            var j = i + 1
            while j < n {
                let nMin = min(minV, values[j])
                let nMax = max(maxV, values[j])
                if (nMax - nMin) <= tolerance * 2.0 {
                    minV = nMin
                    maxV = nMax
                    j += 1
                } else {
                    break
                }
            }
            let endIdx = j - 1
            if endIdx > i && (times[endIdx] - times[i]) >= minHoldDuration {
                boundaries.append(i)
                boundaries.append(endIdx)
            }
            i = max(i + 1, j)
        }
        return boundaries
    }

    private static func detectHoldBoundaries2D(
        times: [Double],
        xs: [Double],
        ys: [Double],
        tolerance: Double,
        minHoldDuration: Double = 0.18
    ) -> [Int] {
        let n = xs.count
        guard n >= 4 else { return [] }
        var boundaries: [Int] = []
        var i = 0
        while i < n {
            let ax = xs[i], ay = ys[i]
            var j = i + 1
            while j < n && hypot(xs[j] - ax, ys[j] - ay) <= tolerance * 1.4 {
                j += 1
            }
            let endIdx = j - 1
            if endIdx > i && (times[endIdx] - times[i]) >= minHoldDuration {
                boundaries.append(i)
                boundaries.append(endIdx)
            }
            i = max(i + 1, j)
        }
        return boundaries
    }

    /// Detects crisp blink peaks (> minPeak) plus their pre-blink and post-blink open-eye shoulder frames.
    private static func detectBlinkPeaks(values: [Double], minPeak: Double) -> (peaks: [Int], shoulders: [Int]) {
        let n = values.count
        guard n >= 3 else { return ([], []) }
        var peaks: [Int] = []
        var shoulders: [Int] = []
        for i in 1..<(n - 1) {
            if values[i] >= minPeak && values[i] >= values[i - 1] && values[i] >= values[i + 1] {
                peaks.append(i)
                // Walk left to find start of blink
                var l = i - 1
                while l > 0 && values[l] > 0.05 && values[l] <= values[l + 1] { l -= 1 }
                shoulders.append(l)
                // Walk right to find end of blink
                var r = i + 1
                while r < n - 1 && values[r] > 0.05 && values[r] <= values[r - 1] { r += 1 }
                shoulders.append(r)
            }
        }
        return (peaks, shoulders)
    }

    private static func snapToLocalExtremum(around idx: Int, minIdx: Int, maxIdx: Int, values: [Double]) -> Int {
        let lo = max(minIdx, idx - 2)
        let hi = min(maxIdx, idx + 2)
        for j in lo...hi where j > 0 && j < values.count - 1 {
            let dPrev = values[j] - values[j - 1]
            let dNext = values[j + 1] - values[j]
            if dPrev * dNext <= 0.0 && (abs(dPrev) > 1e-4 || abs(dNext) > 1e-4) {
                return j
            }
        }
        return idx
    }

    private static func clampedSegmentSlope(values: [Double], times: [Double], at i: Int, chordSlope: Double) -> Double {
        let n = values.count
        if i <= 0 || i >= n - 1 { return 0.0 }
        let dt0 = max(1e-5, times[i] - times[i - 1])
        let dt1 = max(1e-5, times[i + 1] - times[i])
        let s0 = (values[i] - values[i - 1]) / dt0
        let s1 = (values[i + 1] - values[i]) / dt1
        if s0 * s1 <= 0.0 { return 0.0 }
        let m = 2.0 * s0 * s1 / (s0 + s1)
        // Fritsch-Carlson overshoot clamp: |m| <= 3 * |chordSlope| and same sign
        if m * chordSlope <= 0.0 { return 0.0 }
        let cap = 3.0 * abs(chordSlope)
        return max(-cap, min(cap, m))
    }

    @inline(__always)
    private static func evalHermite1D(v0: Double, v1: Double, m0: Double, m1: Double, t: Double) -> Double {
        let t2 = t * t
        let t3 = t2 * t
        let h00 = 2.0 * t3 - 3.0 * t2 + 1.0
        let h10 = t3 - 2.0 * t2 + t
        let h01 = -2.0 * t3 + 3.0 * t2
        let h11 = t3 - t2
        return h00 * v0 + h10 * m0 + h01 * v1 + h11 * m1
    }

    private static func unwrapAngles(_ angles: [Double]) -> [Double] {
        guard !angles.isEmpty else { return [] }
        var out = [angles[0]]
        out.reserveCapacity(angles.count)
        for i in 1..<angles.count {
            let delta = AnimationCurveEvaluator.shortestAngleDelta(from: out[i - 1], to: angles[i])
            out.append(out[i - 1] + delta)
        }
        return out
    }

    private static func snapTime(_ t: Double, fps: Double?) -> Double {
        let clamped = max(0.0, t)
        guard let fps, fps > 0 else { return (clamped * 1000.0).rounded() / 1000.0 }
        return (clamped * fps).rounded() / fps
    }

    private static func buildScalarKeyframes(
        indices: [Int],
        times: [Double],
        values: [Double],
        snapFPS: Double?
    ) -> [ScalarKeyframe] {
        var out: [ScalarKeyframe] = []
        out.reserveCapacity(indices.count)
        for idx in indices {
            let t = snapTime(times[idx], fps: snapFPS)
            let kf = ScalarKeyframe(time: t, value: values[idx], easing: .easeInOut, tangentMode: .auto)
            if let last = out.last, abs(last.time - t) < 1e-4 {
                out[out.count - 1] = kf
            } else {
                out.append(kf)
            }
        }
        return out
    }

    /// Gently aligns sibling channel keyframes that fall within ±1 frame of primary limb IK keyframes
    /// so collapsed timeline rows stay visually crisp.
    private static func clusterTimestamps(
        keys: [ScalarKeyframe],
        toward anchors: [Double],
        tolerance: Double,
        times: [Double],
        values: [Double],
        maxAllowedErr: Double
    ) -> [ScalarKeyframe] {
        guard keys.count >= 2 else { return keys }
        var result = keys
        for i in 1..<(result.count - 1) {
            let curT = result[i].time
            guard let nearest = anchors.min(by: { abs($0 - curT) < abs($1 - curT) }),
                  abs(nearest - curT) <= tolerance,
                  nearest > result[i - 1].time + 1e-3,
                  nearest < result[i + 1].time - 1e-3 else { continue }
            // Sample raw value at `nearest`
            if let nearestRawIdx = times.enumerated().min(by: { abs($0.element - nearest) < abs($1.element - nearest) })?.offset {
                let candidateVal = values[nearestRawIdx]
                if abs(candidateVal - result[i].value) <= maxAllowedErr {
                    result[i].time = nearest
                    result[i].value = candidateVal
                }
            }
        }
        return result
    }

    /// Simplifies the keyframes currently present in `clip` in place — NEVER resurrecting deleted keys
    /// and NEVER discarding manual sparse keyframes!
    public static func simplifyExistingClip(
        _ clip: AnimationClip,
        options: SimplificationOptions,
        onlyKeyIDs: Set<String>? = nil
    ) -> SimplificationResult {
        var next = clip
        let rawTotal = clip.totalKeyframeCount
        var stats = SimplificationStats(rawFrameCount: rawTotal)
        let tolMult = max(0.0, options.toleranceMultiplier)
        guard tolMult > 0.01 else {
            stats.outputKeyframeCount = rawTotal
            return SimplificationResult(clip: next, stats: stats)
        }

        let filterSelected = (onlyKeyIDs != nil && !(onlyKeyIDs?.isEmpty ?? true))
        var processed: Set<String> = []

        for ch in Array(next.scalarTracks.keys) {
            if processed.contains(ch) { continue }
            guard let spec = AnimationTrackRegistry.channelByID[ch],
                  let keys = next.scalarTracks[ch],
                  keys.count >= 3 else {
                processed.insert(ch)
                continue
            }

            // Coupled 2D (ikX, ikY) simplification when timestamps match
            if let partnerID = spec.coupledPartnerID,
               !processed.contains(partnerID),
               let partnerKeys = next.scalarTracks[partnerID],
               partnerKeys.count == keys.count,
               zip(keys, partnerKeys).allSatisfy({ abs($0.time - $1.time) < 1e-3 }) {
                processed.insert(ch)
                processed.insert(partnerID)

                let times = keys.map(\.time)
                let xs = keys.map(\.value)
                let ys = partnerKeys.map(\.value)
                let eps = spec.simplifyEpsilon * tolMult
                var keep: Set<Int> = [0, keys.count - 1]
                rdp2D(a: 0, b: keys.count - 1, times: times, xs: xs, ys: ys, eps: eps, keep: &keep)
                for i in 0..<keys.count {
                    if keys[i].easing == .hold || partnerKeys[i].easing == .hold {
                        keep.insert(i)
                    }
                    if filterSelected, let sel = onlyKeyIDs,
                       !sel.contains(keys[i].id) && !sel.contains(partnerKeys[i].id) {
                        keep.insert(i)
                    }
                }
                let sortedIdx = keep.sorted()
                next.scalarTracks[ch] = sortedIdx.map { keys[$0] }
                next.scalarTracks[partnerID] = sortedIdx.map { partnerKeys[$0] }
                continue
            }

            processed.insert(ch)
            let times = keys.map(\.time)
            let rawVals = keys.map(\.value)
            let vals = spec.isAngle ? unwrapAngles(rawVals) : rawVals
            let eps = spec.simplifyEpsilon * tolMult
            var keep: Set<Int> = [0, keys.count - 1]
            rdp1D(a: 0, b: keys.count - 1, times: times, vals: vals, eps: eps, keep: &keep)
            for i in 0..<keys.count {
                if keys[i].easing == .hold { keep.insert(i) }
                if spec.isBlinkPeakProtected, i > 0, i < vals.count - 1,
                   vals[i] > 0.45, vals[i] >= vals[i - 1], vals[i] >= vals[i + 1] {
                    keep.insert(i)
                }
                if filterSelected, let sel = onlyKeyIDs, !sel.contains(keys[i].id) {
                    keep.insert(i)
                }
            }
            let sortedIdx = keep.sorted()
            next.scalarTracks[ch] = sortedIdx.map { keys[$0] }
        }

        stats.outputKeyframeCount = next.totalKeyframeCount
        return SimplificationResult(clip: next, stats: stats)
    }

    private static func rdp1D(a: Int, b: Int, times: [Double], vals: [Double], eps: Double, keep: inout Set<Int>) {
        guard b > a + 1 else { return }
        let tA = times[a], tB = times[b]
        let vA = vals[a], vB = vals[b]
        let span = max(1e-6, tB - tA)
        var maxErr = -1.0
        var split = -1
        for i in (a + 1)..<b {
            let f = (times[i] - tA) / span
            let err = abs(vals[i] - (vA + (vB - vA) * f))
            if err > maxErr {
                maxErr = err
                split = i
            }
        }
        if split >= 0 && maxErr > eps {
            keep.insert(split)
            rdp1D(a: a, b: split, times: times, vals: vals, eps: eps, keep: &keep)
            rdp1D(a: split, b: b, times: times, vals: vals, eps: eps, keep: &keep)
        }
    }

    private static func rdp2D(a: Int, b: Int, times: [Double], xs: [Double], ys: [Double], eps: Double, keep: inout Set<Int>) {
        guard b > a + 1 else { return }
        let span = max(1e-6, times[b] - times[a])
        var maxErr = -1.0
        var split = -1
        for i in (a + 1)..<b {
            let f = (times[i] - times[a]) / span
            let ex = xs[i] - (xs[a] + (xs[b] - xs[a]) * f)
            let ey = ys[i] - (ys[a] + (ys[b] - ys[a]) * f)
            let err = hypot(ex, ey)
            if err > maxErr {
                maxErr = err
                split = i
            }
        }
        if split >= 0 && maxErr > eps {
            keep.insert(split)
            rdp2D(a: a, b: split, times: times, xs: xs, ys: ys, eps: eps, keep: &keep)
            rdp2D(a: split, b: b, times: times, xs: xs, ys: ys, eps: eps, keep: &keep)
        }
    }
}

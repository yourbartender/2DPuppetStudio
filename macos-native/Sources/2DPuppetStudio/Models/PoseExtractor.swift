import Foundation
import CoreGraphics

/// Result of extracting a resolution-independent `PuppetPose` from one live `TrackedFrame`.
public struct ExtractedPoseResult: Sendable {
    public let pose: PuppetPose
    public let trackedFace: Bool
    public let trackedLeftArm: Bool
    public let trackedRightArm: Bool
    public let trackedLegs: Bool
}

/// Converts raw camera / Vision `TrackedFrame` landmarks into a clean, normalized, rig-relative `PuppetPose`
/// (with zero procedural idle sway or auto-blink baked in) so live rendering and timeline recording share identical math.
public enum PoseExtractor {
    public static func extract(
        from frame: TrackedFrame,
        calibration: FaceCalibrationBaseline,
        rig: PuppetController
    ) -> ExtractedPoseResult {
        extract(
            from: frame,
            calibration: calibration,
            headTiltAmount: rig.headTiltAmount,
            headTurnParallax: rig.headTurnParallax,
            bodyTurnAmount: rig.bodyTurnAmount,
            humanAnatomyConstraints: rig.humanAnatomyConstraints
        )
    }

    public static func extract(
        from frame: TrackedFrame,
        calibration: FaceCalibrationBaseline,
        headTiltAmount: Double = 1.0,
        headTurnParallax: Double = 1.0,
        bodyTurnAmount: Double = 0.85,
        humanAnatomyConstraints: Double = 0.85
    ) -> ExtractedPoseResult {
        var pose = PuppetPose.neutral
        let fm = frame.faceMetrics
        let isMirrored = frame.isMirrored
        let frameAspect = Double(max(0.35, frame.frameAspect))

        // Isotropic normalized projection (height = 1.0, width = frameAspect) — completely stage-size independent!
        let poseLms = frame.poseLandmarks
        let poseFresh = frame.poseJointFresh
        func isoPosePt(_ idx: Int, requireFresh: Bool = false) -> CGPoint? {
            guard idx < poseLms.count, let lm = poseLms[idx] else { return nil }
            if requireFresh && idx < poseFresh.count && !poseFresh[idx] { return nil }
            let sx = isMirrored ? (1.0 - Double(lm.x)) : Double(lm.x)
            return CGPoint(x: sx * frameAspect, y: Double(lm.y))
        }

        // Screen-X sorted left/right shoulders so mirrored webcam & unmirrored video match screen sides consistently
        var leftShIdx = 11
        var rightShIdx = 12
        if let p11 = isoPosePt(11), let p12 = isoPosePt(12), p11.x > p12.x {
            leftShIdx = 12
            rightShIdx = 11
        }
        let lsPt = isoPosePt(leftShIdx)
        let rsPt = isoPosePt(rightShIdx)

        // 1. Face & Head
        let trackedFace = fm.present
        pose.headPresent = trackedFace
        if trackedFace {
            pose.headX = Double(fm.headX)
            pose.headY = Double(fm.headY)
            pose.rootX = Double(fm.headX)
            pose.rootY = Double(fm.headY)
            pose.rootScale = Double(fm.headScale)
            pose.headRoll = Double(fm.roll)
            pose.headYaw = Double(fm.yaw)
            pose.headPitch = Double(fm.pitch)
            pose.bodyTurn = Double(fm.yaw)
            pose.blinkL = max(0.0, min(1.0, Double(fm.eyeBlinkL)))
            pose.blinkR = max(0.0, min(1.0, Double(fm.eyeBlinkR)))
            pose.browRaise = max(0.0, min(1.0, Double(fm.browRaise)))
            pose.browFurrow = max(0.0, min(1.0, Double(fm.browFurrow)))
            pose.mouthOpen = max(0.0, min(1.0, Double(fm.mouthOpen)))
            pose.mouthSmile = max(0.0, min(1.0, Double(fm.mouthSmile)))
            pose.mouthPucker = max(0.0, min(1.0, Double(fm.mouthPucker)))
            pose.viseme = fm.viseme
        }

        // 2. Torso Roll (matching PuppetStageView lines 1973-1984)
        let rollAngle = pose.headRoll * headTiltAmount
        let headTurn = pose.headYaw * headTurnParallax
        let bodyTurnEff = headTurn * bodyTurnAmount
        var torsoRoll = rollAngle * 0.22 + bodyTurnEff * 0.08
        if let ls = lsPt, let rs = rsPt {
            let dx = Double(rs.x - ls.x)
            let dy = Double(rs.y - ls.y)
            if dx > frameAspect * 0.12 && abs(dy) < dx * 0.45 {
                let poseTilt = max(-0.18, min(0.18, atan2(dy, dx)))
                torsoRoll = torsoRoll * 0.72 + poseTilt * 0.28
            }
        }
        pose.torsoRoll = torsoRoll
        // Tail sway stays 0 during mocap unless manually keyed (procedural idle wag is applied live if enabled)
        pose.tailSway = 0.0

        // 3. Arms & Hands (normalized shoulder-relative IK targets)
        let realHeadX = Double(fm.present ? fm.rawAnchorX : calibration.centerX)
        let realHeadY = Double(fm.present ? fm.rawAnchorY : calibration.centerY)
        let realHeadCameraH = max(0.14, min(0.45, Double(fm.present ? fm.rawIOD : calibration.faceWidth) * 2.8))

        let camShoulderSpan: Double = {
            if let ls = lsPt, let rs = rsPt {
                return max(0.08, hypot(Double(rs.x - ls.x), Double(rs.y - ls.y)))
            }
            if let calSpan = calibration.calibratedShoulderSpan, calSpan > 0.08 {
                return Double(calSpan)
            }
            return max(0.08, frameAspect * 0.22)
        }()

        let camTotalArmReach: Double = {
            if let cu = calibration.calibratedUpperArmLen, let cf = calibration.calibratedForearmLen,
               Double(cu + cf) > 0.08 {
                return Double(cu + cf)
            }
            return max(camShoulderSpan * 1.48, realHeadCameraH * 1.85)
        }()

        func extractArm(isLeft: Bool, poseShIdx: Int, poseElIdx: Int, poseWrIdx: Int) -> (ArmPose, Bool) {
            let label = isLeft ? "L" : "R"
            let outSign = isLeft ? -1.0 : 1.0
            let rest = ArmPose.rest(isLeft: isLeft)
            let restHandAngle = atan2(0.90, outSign * 0.08) + .pi * 0.5

            let trackedHand = frame.hands.first(where: { $0.label == label && $0.smoothedLandmarks.count >= 21 })
            let pShoulder = isoPosePt(poseShIdx)
            let pElbow = isoPosePt(poseElIdx, requireFresh: true)
            let pPoseWrist = isoPosePt(poseWrIdx, requireFresh: true)

            if let hand = trackedHand {
                let wristX = isMirrored ? (1.0 - Double(hand.smoothedLandmarks[0].x)) : Double(hand.smoothedLandmarks[0].x)
                let wristY = Double(hand.smoothedLandmarks[0].y)
                let palmX = isMirrored ? (1.0 - Double(hand.smoothedLandmarks[9].x)) : Double(hand.smoothedLandmarks[9].x)
                let palmY = Double(hand.smoothedLandmarks[9].y)
                let handScreenX = wristX * 0.72 + palmX * 0.28
                let handScreenY = wristY * 0.78 + palmY * 0.22

                let camShoulderPt: CGPoint = {
                    if let ps = pShoulder { return ps }
                    let estX = realHeadX + outSign * realHeadCameraH * 0.88
                    let estY = realHeadY + realHeadCameraH * 1.05
                    return CGPoint(x: estX * frameAspect, y: estY)
                }()
                let handIsoPt = CGPoint(x: handScreenX * frameAspect, y: handScreenY)

                var dCamX = (Double(handIsoPt.x) - Double(camShoulderPt.x)) / max(0.08, camTotalArmReach)
                var dCamY = (Double(handIsoPt.y) - Double(camShoulderPt.y)) / max(0.08, camTotalArmReach)

                // Blend 70/30 with live body-pose wrist when fresh
                if let pw = pPoseWrist, let ps = pShoulder {
                    let pDx = (Double(pw.x) - Double(ps.x)) / max(0.08, camTotalArmReach)
                    let pDy = (Double(pw.y) - Double(ps.y)) / max(0.08, camTotalArmReach)
                    dCamX = dCamX * 0.70 + pDx * 0.30
                    dCamY = dCamY * 0.70 + pDy * 0.30
                }

                let restBlend = Double(max(0.0, min(1.0, hand.returnToRestBlend)))
                let ikX = dCamX + (rest.ikX - dCamX) * restBlend
                let ikY = dCamY + (rest.ikY - dCamY) * restBlend

                let rawDepth = max(0.88, min(1.18, Double(hand.scale)))
                let depthScale = rawDepth + (1.0 - rawDepth) * restBlend
                let angleDiff = AnimationCurveEvaluator.shortestAngleDelta(from: Double(hand.wristAngle), to: restHandAngle)
                let wristAngle = Double(hand.wristAngle) + angleDiff * restBlend
                let palmFlip = Double(hand.palmFacingSign) + (1.0 - Double(hand.palmFacingSign)) * restBlend
                let avgCurl: Double = hand.fingerCurls.isEmpty
                    ? 0.0
                    : Double(hand.fingerCurls.reduce(0, +)) / Double(hand.fingerCurls.count)

                // Determine elbow pole bias (+1 anatomical outward/down, -1 strongly inverted)
                var elbowPole = 1.0
                if let ps = pShoulder, let pe = pElbow,
                   hypot(Double(pe.x - ps.x), Double(pe.y - ps.y)) > 0.025 {
                    let tdx = Double(pe.x - ps.x)
                    let tdy = Double(pe.y - ps.y)
                    let tLen = max(0.0001, hypot(tdx, tdy))
                    let isImpossibleChickenWing = (tdy < -abs(tdx) * 0.35) || (outSign * tdx < -0.05 && tdy < 0)
                    if !(isImpossibleChickenWing && humanAnatomyConstraints > 0.35) {
                        let poleDot = (tdx * (outSign * 1.0) + tdy * 0.42) / (tLen * 1.0846)
                        elbowPole = poleDot < -0.55 ? -1.0 : 1.0
                    }
                }

                let isActivelyTracked = !hand.isGhost || restBlend < 0.92
                return (
                    ArmPose(
                        isActive: isActivelyTracked,
                        ikX: ikX,
                        ikY: ikY,
                        elbowPole: elbowPole,
                        wristAngle: wristAngle,
                        depthScale: depthScale,
                        palmFlip: palmFlip,
                        fingerCurl: max(0.0, min(1.0, avgCurl)),
                        gesture: hand.gesture
                    ),
                    isActivelyTracked
                )
            } else if let pS = pShoulder, let pE = pElbow, let pW = pPoseWrist,
                      hypot(Double(pE.x - pS.x), Double(pE.y - pS.y)) > 0.02,
                      hypot(Double(pW.x - pE.x), Double(pW.y - pE.y)) > 0.018 {
                let uDx = Double(pE.x - pS.x)
                let uDy = Double(pE.y - pS.y)
                let uAng = atan2(uDy, uDx)
                let uFore = max(0.65, min(1.08, hypot(uDx, uDy) / (camShoulderSpan * 0.80)))
                let fDx = Double(pW.x - pE.x)
                let fDy = Double(pW.y - pE.y)
                let fAng = atan2(fDy, fDx)
                let fFore = max(0.65, min(1.08, hypot(fDx, fDy) / (camShoulderSpan * 0.76)))

                // Upper arm ~0.51 of span, forearm ~0.49 of span
                let ikX = cos(uAng) * 0.51 * uFore + cos(fAng) * 0.49 * fFore
                let ikY = sin(uAng) * 0.51 * uFore + sin(fAng) * 0.49 * fFore
                let wristAngle = fAng + .pi * 0.5
                let uLen = max(0.0001, hypot(uDx, uDy))
                let poleDot = (uDx * (outSign * 1.0) + uDy * 0.42) / (uLen * 1.0846)
                let elbowPole = poleDot < -0.55 ? -1.0 : 1.0

                return (
                    ArmPose(
                        isActive: true,
                        ikX: ikX,
                        ikY: ikY,
                        elbowPole: elbowPole,
                        wristAngle: wristAngle,
                        depthScale: 1.0,
                        palmFlip: 1.0,
                        fingerCurl: 0.0,
                        gesture: "None"
                    ),
                    true
                )
            }

            return (rest, false)
        }

        let (leftArm, trackedL) = extractArm(isLeft: true, poseShIdx: leftShIdx, poseElIdx: leftShIdx + 2, poseWrIdx: leftShIdx + 4)
        let (rightArm, trackedR) = extractArm(isLeft: false, poseShIdx: rightShIdx, poseElIdx: rightShIdx + 2, poseWrIdx: rightShIdx + 4)
        pose.leftArm = leftArm
        pose.rightArm = rightArm

        // 4. Legs (normalized hip-to-ankle offset relative to grounded standing stance)
        func extractLeg(isRight: Bool) -> (LegPose, Bool) {
            let sideSign = isRight ? 1.0 : -1.0
            let useLeftLm: Bool = {
                if let h23 = isoPosePt(23), let h24 = isoPosePt(24), abs(Double(h23.x - h24.x)) > 0.01 {
                    let leftOnScreenIs23 = h23.x <= h24.x
                    return isRight ? !leftOnScreenIs23 : leftOnScreenIs23
                }
                return isMirrored ? !isRight : isRight
            }()
            let hipIdx = useLeftLm ? 23 : 24
            let kneeIdx = useLeftLm ? 25 : 26
            let ankleIdx = useLeftLm ? 27 : 28

            guard let pHip = isoPosePt(hipIdx), let pKnee = isoPosePt(kneeIdx, requireFresh: true),
                  hypot(Double(pKnee.x - pHip.x), Double(pKnee.y - pHip.y)) > 0.02 else {
                return (.rest, false)
            }

            let a1 = atan2(Double(pKnee.y - pHip.y), Double(pKnee.x - pHip.x))
            // Equal thigh (0.5) + shin (0.5) normalized leg span
            let kneeNormX = cos(a1) * 0.5
            let kneeNormY = sin(a1) * 0.5

            // Default grounded ankle sits at (sideSign * 0.04, 0.97) relative to hip
            let restAnkleX = sideSign * 0.04
            let restAnkleY = 0.97

            var ankleNormX = restAnkleX
            var ankleNormY = restAnkleY
            if let pAnkle = isoPosePt(ankleIdx, requireFresh: true),
               hypot(Double(pAnkle.x - pKnee.x), Double(pAnkle.y - pKnee.y)) > 0.02 {
                let a2 = atan2(Double(pAnkle.y - pKnee.y), Double(pAnkle.x - pKnee.x))
                ankleNormX = kneeNormX + cos(a2) * 0.5
                ankleNormY = min(restAnkleY, kneeNormY + sin(a2) * 0.5)
            } else if kneeNormY < 0.36 {
                ankleNormX = kneeNormX + sideSign * 0.04
                ankleNormY = min(restAnkleY, kneeNormY + 0.5)
            }

            let deltaX = ankleNormX - restAnkleX
            let deltaY = ankleNormY - restAnkleY // Negative = foot lifted above ground
            let movedEnough = hypot(deltaX, deltaY) > 0.025
            return (
                LegPose(
                    isActive: movedEnough,
                    ikX: movedEnough ? deltaX : 0.0,
                    ikY: movedEnough ? deltaY : 0.0,
                    kneePole: 1.0,
                    footTiltDeg: 0.0
                ),
                movedEnough
            )
        }

        let (leftLeg, trackedLL) = extractLeg(isRight: false)
        let (rightLeg, trackedRL) = extractLeg(isRight: true)
        pose.leftLeg = leftLeg
        pose.rightLeg = rightLeg

        return ExtractedPoseResult(
            pose: pose,
            trackedFace: trackedFace,
            trackedLeftArm: trackedL,
            trackedRightArm: trackedR,
            trackedLegs: trackedLL || trackedRL
        )
    }
}

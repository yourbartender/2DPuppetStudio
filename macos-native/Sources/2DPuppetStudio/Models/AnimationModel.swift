import Foundation
import CoreGraphics
import AppKit
import QuartzCore
import UniformTypeIdentifiers

// MARK: - Timeline Modes & Stage Editing State

/// Determines what drives the puppet's rendered pose at any moment.
public enum TimelineSourceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case live = "live"
    case timeline = "timeline"
    case overdub = "overdub"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .live: return "Live"
        case .timeline: return "Timeline"
        case .overdub: return "Overdub"
        }
    }

    public var badgeTitle: String {
        switch self {
        case .live: return "LIVE TRACKING"
        case .timeline: return "TIMELINE EDIT"
        case .overdub: return "OVERDUB LIVE"
        }
    }
}

/// Distinguishes editing the character's permanent rest rig vs. inserting animation keyframes at playhead `t`.
public enum StageEditMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case rigSetup = "rigSetup"
    case animate = "animate"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .rigSetup: return "Rig Setup"
        case .animate: return "Animate"
        }
    }
}

// MARK: - Easing & Animation Curves

public enum EasingPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case linear = "linear"
    case easeInOut = "easeInOut"
    case easeIn = "easeIn"
    case easeOut = "easeOut"
    case hold = "hold"
    case bezier = "bezier"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .linear: return "Linear"
        case .easeInOut: return "Ease In-Out"
        case .easeIn: return "Ease In"
        case .easeOut: return "Ease Out"
        case .hold: return "Hold (Step)"
        case .bezier: return "Custom Bezier"
        }
    }

    public var shortLabel: String {
        switch self {
        case .linear: return "Lin"
        case .easeInOut: return "Ease"
        case .easeIn: return "In"
        case .easeOut: return "Out"
        case .hold: return "Hold"
        case .bezier: return "Curve"
        }
    }

    /// Standard normalized timing curve control points (x1, y1, x2, y2) in [0, 1].
    public var defaultNormalizedHandles: CubicBezierHandles {
        switch self {
        case .linear:
            return CubicBezierHandles(x1: 0.33, y1: 0.33, x2: 0.67, y2: 0.67, absoluteValueTangents: false)
        case .easeInOut:
            return CubicBezierHandles(x1: 0.42, y1: 0.0, x2: 0.58, y2: 1.0, absoluteValueTangents: false)
        case .easeIn:
            return CubicBezierHandles(x1: 0.42, y1: 0.0, x2: 1.0, y2: 1.0, absoluteValueTangents: false)
        case .easeOut:
            return CubicBezierHandles(x1: 0.0, y1: 0.0, x2: 0.58, y2: 1.0, absoluteValueTangents: false)
        case .hold:
            return CubicBezierHandles(x1: 0.0, y1: 0.0, x2: 1.0, y2: 0.0, absoluteValueTangents: false)
        case .bezier:
            return CubicBezierHandles(x1: 0.33, y1: 0.0, x2: 0.67, y2: 1.0, absoluteValueTangents: false)
        }
    }
}

public enum TangentMode: String, CaseIterable, Codable, Sendable {
    case auto = "auto"
    case aligned = "aligned"
    case broken = "broken"
}

/// Cubic Bezier handles on a keyframe segment [k0 -> k1].
/// - When `absoluteValueTangents == false` (default): (x1, y1, x2, y2) are CSS-style normalized progress
///   control points where x in [0, 1] is normalized segment time and y is normalized interpolation progress.
/// - When `absoluteValueTangents == true`: x1/x2 are normalized segment time in (0, 1) while y1/y2 are
///   absolute value deltas relative to k0.value and k1.value respectively (allowing free sculpting & overshoot).
public struct CubicBezierHandles: Codable, Equatable, Sendable {
    public var x1: Double
    public var y1: Double
    public var x2: Double
    public var y2: Double
    public var absoluteValueTangents: Bool?

    public init(
        x1: Double = 0.42,
        y1: Double = 0.0,
        x2: Double = 0.58,
        y2: Double = 1.0,
        absoluteValueTangents: Bool? = false
    ) {
        self.x1 = max(0.0, min(1.0, x1))
        self.y1 = y1
        self.x2 = max(0.0, min(1.0, x2))
        self.y2 = y2
        self.absoluteValueTangents = absoluteValueTangents
    }
}

public struct ScalarKeyframe: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var time: Double
    public var value: Double
    public var easing: EasingPreset
    public var handles: CubicBezierHandles?
    public var tangentMode: TangentMode?

    public init(
        id: String = UUID().uuidString,
        time: Double,
        value: Double,
        easing: EasingPreset = .easeInOut,
        handles: CubicBezierHandles? = nil,
        tangentMode: TangentMode? = .auto
    ) {
        self.id = id
        self.time = max(0.0, time)
        self.value = value
        self.easing = easing
        self.handles = handles
        self.tangentMode = tangentMode
    }
}

public struct DiscreteKeyframe: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var time: Double
    public var value: String

    public init(id: String = UUID().uuidString, time: Double, value: String) {
        self.id = id
        self.time = max(0.0, time)
        self.value = value
    }
}

// MARK: - Collapsible 3-Tier Track Tree Hierarchy

public enum AnimationGroupID: String, CaseIterable, Identifiable, Codable, Sendable {
    case bodyRoot = "bodyRoot"
    case headFace = "headFace"
    case leftArm = "leftArm"
    case rightArm = "rightArm"
    case leftLeg = "leftLeg"
    case rightLeg = "rightLeg"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .bodyRoot: return "Body & Root"
        case .headFace: return "Head & Face"
        case .leftArm: return "Left Arm"
        case .rightArm: return "Right Arm"
        case .leftLeg: return "Left Leg"
        case .rightLeg: return "Right Leg"
        }
    }

    public var icon: String {
        switch self {
        case .bodyRoot: return "person.bust"
        case .headFace: return "face.smiling"
        case .leftArm: return "hand.raised.fill"
        case .rightArm: return "hand.raised"
        case .leftLeg: return "figure.walk"
        case .rightLeg: return "figure.walk"
        }
    }

    public var accentHex: String {
        switch self {
        case .bodyRoot: return "#f59e0b"
        case .headFace: return "#38bdf8"
        case .leftArm: return "#34d399"
        case .rightArm: return "#a78bfa"
        case .leftLeg: return "#fb923c"
        case .rightLeg: return "#f472b6"
        }
    }
}

public struct AnimationSubTrack: Identifiable, Equatable, Sendable {
    public let id: String
    public let group: AnimationGroupID
    public let title: String
    public let isPrimaryControl: Bool
    public let associatedSlot: PuppetPartSlot?
    public let channelIDs: [String]

    public init(
        id: String,
        group: AnimationGroupID,
        title: String,
        isPrimaryControl: Bool = false,
        associatedSlot: PuppetPartSlot? = nil,
        channelIDs: [String]
    ) {
        self.id = id
        self.group = group
        self.title = title
        self.isPrimaryControl = isPrimaryControl
        self.associatedSlot = associatedSlot
        self.channelIDs = channelIDs
    }
}

public struct AnimationChannelSpec: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let group: AnimationGroupID
    public let subTrackID: String
    public let isDiscrete: Bool
    public let isAngle: Bool
    public let isBlinkPeakProtected: Bool
    public let defaultValue: Double
    public let defaultDiscreteValue: String
    /// Perceptual tolerance in channel units used by KeyframeSimplifier (Balanced preset = 1.0x)
    public let simplifyEpsilon: Double
    /// Maximum plausible frame-to-frame jump (per 1/30s) before spike/glitch detector flags an outlier
    public let glitchJumpThreshold: Double
    /// Optional partner channel ID for joint 2D curve simplification (e.g. armL.ikX <-> armL.ikY)
    public let coupledPartnerID: String?
    public let colorHex: String

    public init(
        id: String,
        label: String,
        group: AnimationGroupID,
        subTrackID: String,
        isDiscrete: Bool = false,
        isAngle: Bool = false,
        isBlinkPeakProtected: Bool = false,
        defaultValue: Double = 0.0,
        defaultDiscreteValue: String = "",
        simplifyEpsilon: Double = 0.02,
        glitchJumpThreshold: Double = 0.45,
        coupledPartnerID: String? = nil,
        colorHex: String = "#38bdf8"
    ) {
        self.id = id
        self.label = label
        self.group = group
        self.subTrackID = subTrackID
        self.isDiscrete = isDiscrete
        self.isAngle = isAngle
        self.isBlinkPeakProtected = isBlinkPeakProtected
        self.defaultValue = defaultValue
        self.defaultDiscreteValue = defaultDiscreteValue
        self.simplifyEpsilon = simplifyEpsilon
        self.glitchJumpThreshold = glitchJumpThreshold
        self.coupledPartnerID = coupledPartnerID
        self.colorHex = colorHex
    }
}

/// Canonical channel IDs and 3-tier collapsible limb registry.
/// Sparse track dictionaries also support future channels (e.g. finger curls / sprite gestures) cleanly.
public enum AnimationTrackRegistry {
    // Channel ID constants
    public enum Ch {
        // Body & Root
        public static let rootX = "root.x"
        public static let rootY = "root.y"
        public static let rootScale = "root.scale"
        public static let torsoRoll = "torso.roll"
        public static let bodyTurn = "torso.bodyTurn"
        public static let torsoOffX = "torso.offsetX"
        public static let torsoOffY = "torso.offsetY"
        public static let torsoFkRot = "torso.fkRot"
        public static let pelvisOffX = "pelvis.offsetX"
        public static let pelvisOffY = "pelvis.offsetY"
        public static let pelvisFkRot = "pelvis.fkRot"
        public static let tailSway = "tail.swayRot"
        public static let tailOffX = "tail.offsetX"
        public static let tailOffY = "tail.offsetY"

        // Head & Face
        public static let headX = "head.x"
        public static let headY = "head.y"
        public static let headRoll = "head.roll"
        public static let headYaw = "head.yaw"
        public static let headPitch = "head.pitch"
        public static let headOffX = "head.offsetX"
        public static let headOffY = "head.offsetY"
        public static let headFkRot = "head.fkRot"
        public static let blinkL = "face.blinkL"
        public static let blinkR = "face.blinkR"
        public static let browRaise = "face.browRaise"
        public static let browFurrow = "face.browFurrow"
        public static let mouthOpen = "face.mouthOpen"
        public static let mouthSmile = "face.mouthSmile"
        public static let mouthPucker = "face.mouthPucker"
        public static let viseme = "face.viseme"

        // Left Arm (Main Hand IK + Sub-Parts)
        public static let armLIkX = "armL.ikX"
        public static let armLIkY = "armL.ikY"
        public static let armLElbowPole = "armL.elbowPole"
        public static let armLWristRot = "armL.wristRot"
        public static let armLDepthScale = "armL.depthScale"
        public static let armLPalmFlip = "armL.palmFlip"
        public static let armLFingerCurl = "armL.fingerCurl"
        public static let armLGesture = "armL.gesture" // Future-proof hand gesture sprite channel
        public static let lUpperArmFkRot = "leftUpperArm.fkRot"
        public static let lUpperArmOffX = "leftUpperArm.offsetX"
        public static let lUpperArmOffY = "leftUpperArm.offsetY"
        public static let lForearmFkRot = "leftForearm.fkRot"
        public static let lForearmOffX = "leftForearm.offsetX"
        public static let lForearmOffY = "leftForearm.offsetY"
        public static let lHandFkRot = "leftHand.fkRot"
        public static let lHandOffX = "leftHand.offsetX"
        public static let lHandOffY = "leftHand.offsetY"

        // Right Arm (Main Hand IK + Sub-Parts)
        public static let armRIkX = "armR.ikX"
        public static let armRIkY = "armR.ikY"
        public static let armRElbowPole = "armR.elbowPole"
        public static let armRWristRot = "armR.wristRot"
        public static let armRDepthScale = "armR.depthScale"
        public static let armRPalmFlip = "armR.palmFlip"
        public static let armRFingerCurl = "armR.fingerCurl"
        public static let armRGesture = "armR.gesture" // Future-proof hand gesture sprite channel
        public static let rUpperArmFkRot = "rightUpperArm.fkRot"
        public static let rUpperArmOffX = "rightUpperArm.offsetX"
        public static let rUpperArmOffY = "rightUpperArm.offsetY"
        public static let rForearmFkRot = "rightForearm.fkRot"
        public static let rForearmOffX = "rightForearm.offsetX"
        public static let rForearmOffY = "rightForearm.offsetY"
        public static let rHandFkRot = "rightHand.fkRot"
        public static let rHandOffX = "rightHand.offsetX"
        public static let rHandOffY = "rightHand.offsetY"

        // Left Leg (Main Foot IK + Sub-Parts)
        public static let legLIkX = "legL.ikX"
        public static let legLIkY = "legL.ikY"
        public static let legLKneePole = "legL.kneePole"
        public static let legLFootTilt = "legL.footTilt"
        public static let lThighFkRot = "leftThigh.fkRot"
        public static let lThighOffX = "leftThigh.offsetX"
        public static let lThighOffY = "leftThigh.offsetY"
        public static let lShinFkRot = "leftShin.fkRot"
        public static let lShinOffX = "leftShin.offsetX"
        public static let lShinOffY = "leftShin.offsetY"
        public static let lFootFkRot = "leftFoot.fkRot"
        public static let lFootOffX = "leftFoot.offsetX"
        public static let lFootOffY = "leftFoot.offsetY"

        // Right Leg (Main Foot IK + Sub-Parts)
        public static let legRIkX = "legR.ikX"
        public static let legRIkY = "legR.ikY"
        public static let legRKneePole = "legR.kneePole"
        public static let legRFootTilt = "legR.footTilt"
        public static let rThighFkRot = "rightThigh.fkRot"
        public static let rThighOffX = "rightThigh.offsetX"
        public static let rThighOffY = "rightThigh.offsetY"
        public static let rShinFkRot = "rightShin.fkRot"
        public static let rShinOffX = "rightShin.offsetX"
        public static let rShinOffY = "rightShin.offsetY"
        public static let rFootFkRot = "rightFoot.fkRot"
        public static let rFootOffX = "rightFoot.offsetX"
        public static let rFootOffY = "rightFoot.offsetY"
    }

    public static let subTracks: [AnimationSubTrack] = [
        // 1. Body & Root
        AnimationSubTrack(
            id: "bodyRoot.main", group: .bodyRoot, title: "Root & Torso Lean",
            isPrimaryControl: true, associatedSlot: .torso,
            channelIDs: [Ch.rootX, Ch.rootY, Ch.rootScale, Ch.torsoRoll, Ch.bodyTurn]
        ),
        AnimationSubTrack(
            id: "bodyRoot.torso", group: .bodyRoot, title: "Torso (Fine-Tune)",
            associatedSlot: .torso,
            channelIDs: [Ch.torsoFkRot, Ch.torsoOffX, Ch.torsoOffY]
        ),
        AnimationSubTrack(
            id: "bodyRoot.pelvis", group: .bodyRoot, title: "Pelvis (Fine-Tune)",
            associatedSlot: .pelvis,
            channelIDs: [Ch.pelvisFkRot, Ch.pelvisOffX, Ch.pelvisOffY]
        ),
        AnimationSubTrack(
            id: "bodyRoot.tail", group: .bodyRoot, title: "Tail",
            associatedSlot: .tail,
            channelIDs: [Ch.tailSway, Ch.tailOffX, Ch.tailOffY]
        ),

        // 2. Head & Face
        AnimationSubTrack(
            id: "headFace.head", group: .headFace, title: "Head Motion",
            isPrimaryControl: true, associatedSlot: .head,
            channelIDs: [Ch.headX, Ch.headY, Ch.headRoll, Ch.headYaw, Ch.headPitch, Ch.headFkRot, Ch.headOffX, Ch.headOffY]
        ),
        AnimationSubTrack(
            id: "headFace.eyes", group: .headFace, title: "Eyes (Blinks / Winks)",
            associatedSlot: .eyesOpen,
            channelIDs: [Ch.blinkL, Ch.blinkR]
        ),
        AnimationSubTrack(
            id: "headFace.brows", group: .headFace, title: "Eyebrows",
            associatedSlot: .browsOverlay,
            channelIDs: [Ch.browRaise, Ch.browFurrow]
        ),
        AnimationSubTrack(
            id: "headFace.mouth", group: .headFace, title: "Mouth & Speech",
            associatedSlot: .mouthNeutral,
            channelIDs: [Ch.viseme, Ch.mouthOpen, Ch.mouthSmile, Ch.mouthPucker]
        ),

        // 3. Left Arm
        AnimationSubTrack(
            id: "leftArm.ik", group: .leftArm, title: "L Hand IK (Main)",
            isPrimaryControl: true, associatedSlot: .leftHand,
            channelIDs: [Ch.armLIkX, Ch.armLIkY, Ch.armLElbowPole, Ch.armLWristRot, Ch.armLPalmFlip, Ch.armLDepthScale, Ch.armLGesture]
        ),
        AnimationSubTrack(
            id: "leftArm.upper", group: .leftArm, title: "L Upper Arm",
            associatedSlot: .leftUpperArm,
            channelIDs: [Ch.lUpperArmFkRot, Ch.lUpperArmOffX, Ch.lUpperArmOffY]
        ),
        AnimationSubTrack(
            id: "leftArm.forearm", group: .leftArm, title: "L Forearm",
            associatedSlot: .leftForearm,
            channelIDs: [Ch.lForearmFkRot, Ch.lForearmOffX, Ch.lForearmOffY]
        ),
        AnimationSubTrack(
            id: "leftArm.hand", group: .leftArm, title: "L Hand",
            associatedSlot: .leftHand,
            channelIDs: [Ch.lHandFkRot, Ch.lHandOffX, Ch.lHandOffY, Ch.armLFingerCurl]
        ),

        // 4. Right Arm
        AnimationSubTrack(
            id: "rightArm.ik", group: .rightArm, title: "R Hand IK (Main)",
            isPrimaryControl: true, associatedSlot: .rightHand,
            channelIDs: [Ch.armRIkX, Ch.armRIkY, Ch.armRElbowPole, Ch.armRWristRot, Ch.armRPalmFlip, Ch.armRDepthScale, Ch.armRGesture]
        ),
        AnimationSubTrack(
            id: "rightArm.upper", group: .rightArm, title: "R Upper Arm",
            associatedSlot: .rightUpperArm,
            channelIDs: [Ch.rUpperArmFkRot, Ch.rUpperArmOffX, Ch.rUpperArmOffY]
        ),
        AnimationSubTrack(
            id: "rightArm.forearm", group: .rightArm, title: "R Forearm",
            associatedSlot: .rightForearm,
            channelIDs: [Ch.rForearmFkRot, Ch.rForearmOffX, Ch.rForearmOffY]
        ),
        AnimationSubTrack(
            id: "rightArm.hand", group: .rightArm, title: "R Hand",
            associatedSlot: .rightHand,
            channelIDs: [Ch.rHandFkRot, Ch.rHandOffX, Ch.rHandOffY, Ch.armRFingerCurl]
        ),

        // 5. Left Leg
        AnimationSubTrack(
            id: "leftLeg.ik", group: .leftLeg, title: "L Foot IK (Main)",
            isPrimaryControl: true, associatedSlot: .leftFoot,
            channelIDs: [Ch.legLIkX, Ch.legLIkY, Ch.legLKneePole, Ch.legLFootTilt]
        ),
        AnimationSubTrack(
            id: "leftLeg.thigh", group: .leftLeg, title: "L Thigh",
            associatedSlot: .leftThigh,
            channelIDs: [Ch.lThighFkRot, Ch.lThighOffX, Ch.lThighOffY]
        ),
        AnimationSubTrack(
            id: "leftLeg.shin", group: .leftLeg, title: "L Shin",
            associatedSlot: .leftShin,
            channelIDs: [Ch.lShinFkRot, Ch.lShinOffX, Ch.lShinOffY]
        ),
        AnimationSubTrack(
            id: "leftLeg.foot", group: .leftLeg, title: "L Foot",
            associatedSlot: .leftFoot,
            channelIDs: [Ch.lFootFkRot, Ch.lFootOffX, Ch.lFootOffY]
        ),

        // 6. Right Leg
        AnimationSubTrack(
            id: "rightLeg.ik", group: .rightLeg, title: "R Foot IK (Main)",
            isPrimaryControl: true, associatedSlot: .rightFoot,
            channelIDs: [Ch.legRIkX, Ch.legRIkY, Ch.legRKneePole, Ch.legRFootTilt]
        ),
        AnimationSubTrack(
            id: "rightLeg.thigh", group: .rightLeg, title: "R Thigh",
            associatedSlot: .rightThigh,
            channelIDs: [Ch.rThighFkRot, Ch.rThighOffX, Ch.rThighOffY]
        ),
        AnimationSubTrack(
            id: "rightLeg.shin", group: .rightLeg, title: "R Shin",
            associatedSlot: .rightShin,
            channelIDs: [Ch.rShinFkRot, Ch.rShinOffX, Ch.rShinOffY]
        ),
        AnimationSubTrack(
            id: "rightLeg.foot", group: .rightLeg, title: "R Foot",
            associatedSlot: .rightFoot,
            channelIDs: [Ch.rFootFkRot, Ch.rFootOffX, Ch.rFootOffY]
        ),
    ]

    public static let channels: [AnimationChannelSpec] = [
        // Body & Root
        AnimationChannelSpec(id: Ch.rootX, label: "Root X", group: .bodyRoot, subTrackID: "bodyRoot.main", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, coupledPartnerID: Ch.rootY, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.rootY, label: "Root Y", group: .bodyRoot, subTrackID: "bodyRoot.main", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, coupledPartnerID: Ch.rootX, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.rootScale, label: "Root Scale", group: .bodyRoot, subTrackID: "bodyRoot.main", defaultValue: 1.0, simplifyEpsilon: 0.02, glitchJumpThreshold: 0.35, colorHex: "#fbbf24"),
        AnimationChannelSpec(id: Ch.torsoRoll, label: "Torso Lean", group: .bodyRoot, subTrackID: "bodyRoot.main", isAngle: true, simplifyEpsilon: 0.035, glitchJumpThreshold: 0.40, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.bodyTurn, label: "Body Turn", group: .bodyRoot, subTrackID: "bodyRoot.main", simplifyEpsilon: 0.04, glitchJumpThreshold: 0.50, colorHex: "#a78bfa"),
        AnimationChannelSpec(id: Ch.torsoFkRot, label: "Torso Rot°", group: .bodyRoot, subTrackID: "bodyRoot.torso", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.torsoOffX, label: "Torso Off X", group: .bodyRoot, subTrackID: "bodyRoot.torso", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.torsoOffY, label: "Torso Off Y", group: .bodyRoot, subTrackID: "bodyRoot.torso", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.pelvisFkRot, label: "Pelvis Rot°", group: .bodyRoot, subTrackID: "bodyRoot.pelvis", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.pelvisOffX, label: "Pelvis Off X", group: .bodyRoot, subTrackID: "bodyRoot.pelvis", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.pelvisOffY, label: "Pelvis Off Y", group: .bodyRoot, subTrackID: "bodyRoot.pelvis", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.tailSway, label: "Tail Sway", group: .bodyRoot, subTrackID: "bodyRoot.tail", isAngle: true, simplifyEpsilon: 0.04, glitchJumpThreshold: 0.55, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.tailOffX, label: "Tail Off X", group: .bodyRoot, subTrackID: "bodyRoot.tail", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.tailOffY, label: "Tail Off Y", group: .bodyRoot, subTrackID: "bodyRoot.tail", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),

        // Head & Face
        AnimationChannelSpec(id: Ch.headX, label: "Head X", group: .headFace, subTrackID: "headFace.head", simplifyEpsilon: 0.018, glitchJumpThreshold: 0.35, coupledPartnerID: Ch.headY, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.headY, label: "Head Y", group: .headFace, subTrackID: "headFace.head", simplifyEpsilon: 0.018, glitchJumpThreshold: 0.35, coupledPartnerID: Ch.headX, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.headRoll, label: "Head Tilt", group: .headFace, subTrackID: "headFace.head", isAngle: true, simplifyEpsilon: 0.04, glitchJumpThreshold: 0.45, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.headYaw, label: "Head Yaw", group: .headFace, subTrackID: "headFace.head", simplifyEpsilon: 0.05, glitchJumpThreshold: 0.55, colorHex: "#a78bfa"),
        AnimationChannelSpec(id: Ch.headPitch, label: "Head Pitch", group: .headFace, subTrackID: "headFace.head", simplifyEpsilon: 0.05, glitchJumpThreshold: 0.55, colorHex: "#fbbf24"),
        AnimationChannelSpec(id: Ch.headFkRot, label: "Head Fine Rot°", group: .headFace, subTrackID: "headFace.head", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.headOffX, label: "Head Off X", group: .headFace, subTrackID: "headFace.head", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.headOffY, label: "Head Off Y", group: .headFace, subTrackID: "headFace.head", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.blinkL, label: "L Blink", group: .headFace, subTrackID: "headFace.eyes", isBlinkPeakProtected: true, simplifyEpsilon: 0.08, glitchJumpThreshold: 1.5, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.blinkR, label: "R Blink", group: .headFace, subTrackID: "headFace.eyes", isBlinkPeakProtected: true, simplifyEpsilon: 0.08, glitchJumpThreshold: 1.5, colorHex: "#818cf8"),
        AnimationChannelSpec(id: Ch.browRaise, label: "Brow Raise", group: .headFace, subTrackID: "headFace.brows", simplifyEpsilon: 0.06, glitchJumpThreshold: 0.70, colorHex: "#fbbf24"),
        AnimationChannelSpec(id: Ch.browFurrow, label: "Brow Furrow", group: .headFace, subTrackID: "headFace.brows", simplifyEpsilon: 0.06, glitchJumpThreshold: 0.70, colorHex: "#fb923c"),
        AnimationChannelSpec(id: Ch.viseme, label: "Viseme", group: .headFace, subTrackID: "headFace.mouth", isDiscrete: true, defaultDiscreteValue: MouthViseme.neutral.rawValue, colorHex: "#f59e0b"),
        AnimationChannelSpec(id: Ch.mouthOpen, label: "Mouth Open", group: .headFace, subTrackID: "headFace.mouth", simplifyEpsilon: 0.06, glitchJumpThreshold: 0.85, colorHex: "#f472b6"),
        AnimationChannelSpec(id: Ch.mouthSmile, label: "Smile", group: .headFace, subTrackID: "headFace.mouth", simplifyEpsilon: 0.06, glitchJumpThreshold: 0.85, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.mouthPucker, label: "Pucker", group: .headFace, subTrackID: "headFace.mouth", simplifyEpsilon: 0.06, glitchJumpThreshold: 0.85, colorHex: "#a78bfa"),

        // Left Arm (IK rest defaults: hanging naturally slightly outward & down: x=-0.16, y=0.92)
        AnimationChannelSpec(id: Ch.armLIkX, label: "L Hand IK X", group: .leftArm, subTrackID: "leftArm.ik", defaultValue: -0.16, simplifyEpsilon: 0.02, glitchJumpThreshold: 0.42, coupledPartnerID: Ch.armLIkY, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.armLIkY, label: "L Hand IK Y", group: .leftArm, subTrackID: "leftArm.ik", defaultValue: 0.92, simplifyEpsilon: 0.02, glitchJumpThreshold: 0.42, coupledPartnerID: Ch.armLIkX, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.armLElbowPole, label: "L Elbow Bend", group: .leftArm, subTrackID: "leftArm.ik", defaultValue: 1.0, simplifyEpsilon: 0.15, glitchJumpThreshold: 2.5, colorHex: "#fbbf24"),
        AnimationChannelSpec(id: Ch.armLWristRot, label: "L Wrist Angle", group: .leftArm, subTrackID: "leftArm.ik", isAngle: true, defaultValue: Double.pi, simplifyEpsilon: 0.055, glitchJumpThreshold: 1.15, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.armLDepthScale, label: "L Hand Depth", group: .leftArm, subTrackID: "leftArm.ik", defaultValue: 1.0, simplifyEpsilon: 0.04, glitchJumpThreshold: 0.40, colorHex: "#94a3b8"),
        AnimationChannelSpec(id: Ch.armLPalmFlip, label: "L Palm Side", group: .leftArm, subTrackID: "leftArm.ik", isDiscrete: true, defaultDiscreteValue: "palm", colorHex: "#2dd4bf"),
        AnimationChannelSpec(id: Ch.armLGesture, label: "L Gesture", group: .leftArm, subTrackID: "leftArm.ik", isDiscrete: true, defaultDiscreteValue: "None", colorHex: "#c084fc"),
        AnimationChannelSpec(id: Ch.lUpperArmFkRot, label: "L Upper Rot°", group: .leftArm, subTrackID: "leftArm.upper", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.lUpperArmOffX, label: "L Upper Off X", group: .leftArm, subTrackID: "leftArm.upper", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.lUpperArmOffY, label: "L Upper Off Y", group: .leftArm, subTrackID: "leftArm.upper", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.lForearmFkRot, label: "L Forearm Rot°", group: .leftArm, subTrackID: "leftArm.forearm", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.lForearmOffX, label: "L Forearm Off X", group: .leftArm, subTrackID: "leftArm.forearm", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.lForearmOffY, label: "L Forearm Off Y", group: .leftArm, subTrackID: "leftArm.forearm", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.lHandFkRot, label: "L Hand Rot°", group: .leftArm, subTrackID: "leftArm.hand", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.lHandOffX, label: "L Hand Off X", group: .leftArm, subTrackID: "leftArm.hand", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.lHandOffY, label: "L Hand Off Y", group: .leftArm, subTrackID: "leftArm.hand", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.armLFingerCurl, label: "L Finger Curl", group: .leftArm, subTrackID: "leftArm.hand", simplifyEpsilon: 0.08, glitchJumpThreshold: 0.85, colorHex: "#fbbf24"),

        // Right Arm
        AnimationChannelSpec(id: Ch.armRIkX, label: "R Hand IK X", group: .rightArm, subTrackID: "rightArm.ik", defaultValue: 0.16, simplifyEpsilon: 0.02, glitchJumpThreshold: 0.42, coupledPartnerID: Ch.armRIkY, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.armRIkY, label: "R Hand IK Y", group: .rightArm, subTrackID: "rightArm.ik", defaultValue: 0.92, simplifyEpsilon: 0.02, glitchJumpThreshold: 0.42, coupledPartnerID: Ch.armRIkX, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.armRElbowPole, label: "R Elbow Bend", group: .rightArm, subTrackID: "rightArm.ik", defaultValue: 1.0, simplifyEpsilon: 0.15, glitchJumpThreshold: 2.5, colorHex: "#fbbf24"),
        AnimationChannelSpec(id: Ch.armRWristRot, label: "R Wrist Angle", group: .rightArm, subTrackID: "rightArm.ik", isAngle: true, defaultValue: Double.pi, simplifyEpsilon: 0.055, glitchJumpThreshold: 1.15, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.armRDepthScale, label: "R Hand Depth", group: .rightArm, subTrackID: "rightArm.ik", defaultValue: 1.0, simplifyEpsilon: 0.04, glitchJumpThreshold: 0.40, colorHex: "#94a3b8"),
        AnimationChannelSpec(id: Ch.armRPalmFlip, label: "R Palm Side", group: .rightArm, subTrackID: "rightArm.ik", isDiscrete: true, defaultDiscreteValue: "palm", colorHex: "#2dd4bf"),
        AnimationChannelSpec(id: Ch.armRGesture, label: "R Gesture", group: .rightArm, subTrackID: "rightArm.ik", isDiscrete: true, defaultDiscreteValue: "None", colorHex: "#c084fc"),
        AnimationChannelSpec(id: Ch.rUpperArmFkRot, label: "R Upper Rot°", group: .rightArm, subTrackID: "rightArm.upper", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.rUpperArmOffX, label: "R Upper Off X", group: .rightArm, subTrackID: "rightArm.upper", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.rUpperArmOffY, label: "R Upper Off Y", group: .rightArm, subTrackID: "rightArm.upper", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.rForearmFkRot, label: "R Forearm Rot°", group: .rightArm, subTrackID: "rightArm.forearm", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.rForearmOffX, label: "R Forearm Off X", group: .rightArm, subTrackID: "rightArm.forearm", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.rForearmOffY, label: "R Forearm Off Y", group: .rightArm, subTrackID: "rightArm.forearm", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.rHandFkRot, label: "R Hand Rot°", group: .rightArm, subTrackID: "rightArm.hand", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.rHandOffX, label: "R Hand Off X", group: .rightArm, subTrackID: "rightArm.hand", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.rHandOffY, label: "R Hand Off Y", group: .rightArm, subTrackID: "rightArm.hand", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.armRFingerCurl, label: "R Finger Curl", group: .rightArm, subTrackID: "rightArm.hand", simplifyEpsilon: 0.08, glitchJumpThreshold: 0.85, colorHex: "#fbbf24"),

        // Left Leg (IK rest defaults: grounded at x=0, y=0 delta from grounded ankle)
        AnimationChannelSpec(id: Ch.legLIkX, label: "L Foot IK X", group: .leftLeg, subTrackID: "leftLeg.ik", defaultValue: 0.0, simplifyEpsilon: 0.02, glitchJumpThreshold: 0.42, coupledPartnerID: Ch.legLIkY, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.legLIkY, label: "L Foot IK Y", group: .leftLeg, subTrackID: "leftLeg.ik", defaultValue: 0.0, simplifyEpsilon: 0.02, glitchJumpThreshold: 0.42, coupledPartnerID: Ch.legLIkX, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.legLKneePole, label: "L Knee Bend", group: .leftLeg, subTrackID: "leftLeg.ik", defaultValue: 1.0, simplifyEpsilon: 0.15, glitchJumpThreshold: 2.5, colorHex: "#fbbf24"),
        AnimationChannelSpec(id: Ch.legLFootTilt, label: "L Foot Tilt°", group: .leftLeg, subTrackID: "leftLeg.ik", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.lThighFkRot, label: "L Thigh Rot°", group: .leftLeg, subTrackID: "leftLeg.thigh", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.lThighOffX, label: "L Thigh Off X", group: .leftLeg, subTrackID: "leftLeg.thigh", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.lThighOffY, label: "L Thigh Off Y", group: .leftLeg, subTrackID: "leftLeg.thigh", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.lShinFkRot, label: "L Shin Rot°", group: .leftLeg, subTrackID: "leftLeg.shin", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.lShinOffX, label: "L Shin Off X", group: .leftLeg, subTrackID: "leftLeg.shin", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.lShinOffY, label: "L Shin Off Y", group: .leftLeg, subTrackID: "leftLeg.shin", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.lFootFkRot, label: "L Foot Rot°", group: .leftLeg, subTrackID: "leftLeg.foot", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.lFootOffX, label: "L Foot Off X", group: .leftLeg, subTrackID: "leftLeg.foot", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.lFootOffY, label: "L Foot Off Y", group: .leftLeg, subTrackID: "leftLeg.foot", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),

        // Right Leg
        AnimationChannelSpec(id: Ch.legRIkX, label: "R Foot IK X", group: .rightLeg, subTrackID: "rightLeg.ik", defaultValue: 0.0, simplifyEpsilon: 0.02, glitchJumpThreshold: 0.42, coupledPartnerID: Ch.legRIkY, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.legRIkY, label: "R Foot IK Y", group: .rightLeg, subTrackID: "rightLeg.ik", defaultValue: 0.0, simplifyEpsilon: 0.02, glitchJumpThreshold: 0.42, coupledPartnerID: Ch.legRIkX, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.legRKneePole, label: "R Knee Bend", group: .rightLeg, subTrackID: "rightLeg.ik", defaultValue: 1.0, simplifyEpsilon: 0.15, glitchJumpThreshold: 2.5, colorHex: "#fbbf24"),
        AnimationChannelSpec(id: Ch.legRFootTilt, label: "R Foot Tilt°", group: .rightLeg, subTrackID: "rightLeg.ik", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.rThighFkRot, label: "R Thigh Rot°", group: .rightLeg, subTrackID: "rightLeg.thigh", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.rThighOffX, label: "R Thigh Off X", group: .rightLeg, subTrackID: "rightLeg.thigh", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.rThighOffY, label: "R Thigh Off Y", group: .rightLeg, subTrackID: "rightLeg.thigh", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.rShinFkRot, label: "R Shin Rot°", group: .rightLeg, subTrackID: "rightLeg.shin", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.rShinOffX, label: "R Shin Off X", group: .rightLeg, subTrackID: "rightLeg.shin", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.rShinOffY, label: "R Shin Off Y", group: .rightLeg, subTrackID: "rightLeg.shin", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
        AnimationChannelSpec(id: Ch.rFootFkRot, label: "R Foot Rot°", group: .rightLeg, subTrackID: "rightLeg.foot", simplifyEpsilon: 2.0, glitchJumpThreshold: 35.0, colorHex: "#38bdf8"),
        AnimationChannelSpec(id: Ch.rFootOffX, label: "R Foot Off X", group: .rightLeg, subTrackID: "rightLeg.foot", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#f87171"),
        AnimationChannelSpec(id: Ch.rFootOffY, label: "R Foot Off Y", group: .rightLeg, subTrackID: "rightLeg.foot", simplifyEpsilon: 0.015, glitchJumpThreshold: 0.35, colorHex: "#34d399"),
    ]

    public static let channelByID: [String: AnimationChannelSpec] = Dictionary(
        uniqueKeysWithValues: channels.map { ($0.id, $0) }
    )

    public static let subTracksByGroup: [AnimationGroupID: [AnimationSubTrack]] = Dictionary(
        grouping: subTracks, by: { $0.group }
    )

    public static func channels(in group: AnimationGroupID) -> [AnimationChannelSpec] {
        channels.filter { $0.group == group }
    }

    public static func channelIDs(in group: AnimationGroupID) -> [String] {
        channels.filter { $0.group == group }.map(\.id)
    }

    public static func subTrack(for slot: PuppetPartSlot) -> AnimationSubTrack? {
        subTracks.first { $0.associatedSlot == slot }
    }

    /// Maps a PuppetPartSlot to its additive FK fine-tune channel triple (rotDeg, offsetX, offsetY).
    public static func fkChannels(for slot: PuppetPartSlot) -> (rot: String, offX: String, offY: String)? {
        switch slot {
        case .torso: return (Ch.torsoFkRot, Ch.torsoOffX, Ch.torsoOffY)
        case .pelvis: return (Ch.pelvisFkRot, Ch.pelvisOffX, Ch.pelvisOffY)
        case .tail: return (Ch.tailSway, Ch.tailOffX, Ch.tailOffY)
        case .head: return (Ch.headFkRot, Ch.headOffX, Ch.headOffY)
        case .leftUpperArm: return (Ch.lUpperArmFkRot, Ch.lUpperArmOffX, Ch.lUpperArmOffY)
        case .leftForearm: return (Ch.lForearmFkRot, Ch.lForearmOffX, Ch.lForearmOffY)
        case .leftHand, .leftHandBack: return (Ch.lHandFkRot, Ch.lHandOffX, Ch.lHandOffY)
        case .rightUpperArm: return (Ch.rUpperArmFkRot, Ch.rUpperArmOffX, Ch.rUpperArmOffY)
        case .rightForearm: return (Ch.rForearmFkRot, Ch.rForearmOffX, Ch.rForearmOffY)
        case .rightHand, .rightHandBack: return (Ch.rHandFkRot, Ch.rHandOffX, Ch.rHandOffY)
        case .leftThigh: return (Ch.lThighFkRot, Ch.lThighOffX, Ch.lThighOffY)
        case .leftShin: return (Ch.lShinFkRot, Ch.lShinOffX, Ch.lShinOffY)
        case .leftFoot: return (Ch.lFootFkRot, Ch.lFootOffX, Ch.lFootOffY)
        case .rightThigh: return (Ch.rThighFkRot, Ch.rThighOffX, Ch.rThighOffY)
        case .rightShin: return (Ch.rShinFkRot, Ch.rShinOffX, Ch.rShinOffY)
        case .rightFoot: return (Ch.rFootFkRot, Ch.rFootOffX, Ch.rFootOffY)
        default: return nil
        }
    }
}

// MARK: - Canonical Normalized PuppetPose

public struct PartPoseOverride: Equatable, Sendable {
    public var offsetX: Double = 0.0
    public var offsetY: Double = 0.0
    public var rotationDeg: Double = 0.0

    public init(offsetX: Double = 0.0, offsetY: Double = 0.0, rotationDeg: Double = 0.0) {
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.rotationDeg = rotationDeg
    }

    public var isZero: Bool {
        abs(offsetX) < 1e-6 && abs(offsetY) < 1e-6 && abs(rotationDeg) < 1e-6
    }
}

public struct ArmPose: Equatable, Sendable {
    /// True when driven by live tracking or active timeline keyframes (vs resting A-pose).
    public var isActive: Bool = false
    /// Shoulder-relative wrist target normalized by rest arm span (upperArmLen + forearmLen).
    public var ikX: Double
    public var ikY: Double
    /// +1.0 = natural anatomical outward/gravity elbow bend; -1.0 = flipped inward.
    public var elbowPole: Double = 1.0
    /// Wrist world orientation in radians (matching TrackedHand.wristAngle: 0 = pointing UP, pi = pointing DOWN).
    public var wristAngle: Double = Double.pi
    /// Apparent depth scale around 1.0 (0.88..1.18).
    public var depthScale: Double = 1.0
    /// +1.0 = palm facing camera, -1.0 = back of hand facing camera.
    public var palmFlip: Double = 1.0
    /// Average finger curl 0..1.
    public var fingerCurl: Double = 0.0
    /// Optional gesture name (future-proof for swappable hand gesture sprites).
    public var gesture: String = "None"

    public init(
        isActive: Bool = false,
        ikX: Double,
        ikY: Double,
        elbowPole: Double = 1.0,
        wristAngle: Double = Double.pi,
        depthScale: Double = 1.0,
        palmFlip: Double = 1.0,
        fingerCurl: Double = 0.0,
        gesture: String = "None"
    ) {
        self.isActive = isActive
        self.ikX = ikX
        self.ikY = ikY
        self.elbowPole = elbowPole
        self.wristAngle = wristAngle
        self.depthScale = depthScale
        self.palmFlip = palmFlip
        self.fingerCurl = fingerCurl
        self.gesture = gesture
    }

    public static func rest(isLeft: Bool) -> ArmPose {
        ArmPose(
            isActive: false,
            ikX: isLeft ? -0.16 : 0.16,
            ikY: 0.92,
            elbowPole: 1.0,
            wristAngle: Double.pi,
            depthScale: 1.0,
            palmFlip: 1.0,
            fingerCurl: 0.0,
            gesture: "None"
        )
    }
}

public struct LegPose: Equatable, Sendable {
    /// True when lifted or manually keyed away from default grounded stance.
    public var isActive: Bool = false
    /// Ankle offset relative to the character's default grounded ankle, normalized by total leg span (thighLen + shinLen).
    /// (0, 0) = standing naturally on floor; negative ikY = foot lifted upward!
    public var ikX: Double = 0.0
    public var ikY: Double = 0.0
    /// +1.0 = natural outward knee bend; -1.0 = inward.
    public var kneePole: Double = 1.0
    /// Extra foot tilt in degrees.
    public var footTiltDeg: Double = 0.0

    public init(
        isActive: Bool = false,
        ikX: Double = 0.0,
        ikY: Double = 0.0,
        kneePole: Double = 1.0,
        footTiltDeg: Double = 0.0
    ) {
        self.isActive = isActive
        self.ikX = ikX
        self.ikY = ikY
        self.kneePole = kneePole
        self.footTiltDeg = footTiltDeg
    }

    public static let rest = LegPose()
}

/// Complete, resolution-independent, rig-relative animation pose consumed by `PuppetStageView`.
public struct PuppetPose: Equatable, Sendable {
    // Body & Root
    public var rootX: Double = 0.0
    public var rootY: Double = 0.0
    public var rootScale: Double = 1.0
    public var torsoRoll: Double = 0.0
    public var bodyTurn: Double = 0.0
    public var tailSway: Double = 0.0

    // Head & Face
    public var headPresent: Bool = false
    public var headX: Double = 0.0
    public var headY: Double = 0.0
    public var headRoll: Double = 0.0
    public var headYaw: Double = 0.0
    public var headPitch: Double = 0.0
    public var blinkL: Double = 0.0
    public var blinkR: Double = 0.0
    public var browRaise: Double = 0.0
    public var browFurrow: Double = 0.0
    public var mouthOpen: Double = 0.0
    public var mouthSmile: Double = 0.0
    public var mouthPucker: Double = 0.0
    public var viseme: MouthViseme = .neutral

    // Main Limbs
    public var leftArm: ArmPose = .rest(isLeft: true)
    public var rightArm: ArmPose = .rest(isLeft: false)
    public var leftLeg: LegPose = .rest
    public var rightLeg: LegPose = .rest

    // Additive Sub-Part FK / Control-Point Overrides (empty during normal mocap)
    public var partOverrides: [PuppetPartSlot: PartPoseOverride] = [:]

    // Playback procedural options (controllable per clip!)
    public var applyIdleMotion: Bool = true
    public var applyAutoBlink: Bool = true

    public init() {}

    public static let neutral = PuppetPose()

    public func override(for slot: PuppetPartSlot) -> PartPoseOverride {
        partOverrides[slot] ?? PartPoseOverride()
    }

    /// Reads the scalar value of any canonical channel ID from this pose.
    public func scalarValue(for channelID: String) -> Double {
        let ch = AnimationTrackRegistry.Ch.self
        switch channelID {
        case ch.rootX: return rootX
        case ch.rootY: return rootY
        case ch.rootScale: return rootScale
        case ch.torsoRoll: return torsoRoll
        case ch.bodyTurn: return bodyTurn
        case ch.tailSway: return tailSway
        case ch.headX: return headX
        case ch.headY: return headY
        case ch.headRoll: return headRoll
        case ch.headYaw: return headYaw
        case ch.headPitch: return headPitch
        case ch.blinkL: return blinkL
        case ch.blinkR: return blinkR
        case ch.browRaise: return browRaise
        case ch.browFurrow: return browFurrow
        case ch.mouthOpen: return mouthOpen
        case ch.mouthSmile: return mouthSmile
        case ch.mouthPucker: return mouthPucker
        case ch.armLIkX: return leftArm.ikX
        case ch.armLIkY: return leftArm.ikY
        case ch.armLElbowPole: return leftArm.elbowPole
        case ch.armLWristRot: return leftArm.wristAngle
        case ch.armLDepthScale: return leftArm.depthScale
        case ch.armLFingerCurl: return leftArm.fingerCurl
        case ch.armRIkX: return rightArm.ikX
        case ch.armRIkY: return rightArm.ikY
        case ch.armRElbowPole: return rightArm.elbowPole
        case ch.armRWristRot: return rightArm.wristAngle
        case ch.armRDepthScale: return rightArm.depthScale
        case ch.armRFingerCurl: return rightArm.fingerCurl
        case ch.legLIkX: return leftLeg.ikX
        case ch.legLIkY: return leftLeg.ikY
        case ch.legLKneePole: return leftLeg.kneePole
        case ch.legLFootTilt: return leftLeg.footTiltDeg
        case ch.legRIkX: return rightLeg.ikX
        case ch.legRIkY: return rightLeg.ikY
        case ch.legRKneePole: return rightLeg.kneePole
        case ch.legRFootTilt: return rightLeg.footTiltDeg
        default:
            // Check per-slot additive FK override channels
            for slot in PuppetPartSlot.allCases {
                if let fk = AnimationTrackRegistry.fkChannels(for: slot) {
                    if channelID == fk.rot { return override(for: slot).rotationDeg }
                    if channelID == fk.offX { return override(for: slot).offsetX }
                    if channelID == fk.offY { return override(for: slot).offsetY }
                }
            }
            return AnimationTrackRegistry.channelByID[channelID]?.defaultValue ?? 0.0
        }
    }

    public func discreteValue(for channelID: String) -> String {
        let ch = AnimationTrackRegistry.Ch.self
        switch channelID {
        case ch.viseme: return viseme.rawValue
        case ch.armLPalmFlip: return leftArm.palmFlip < -0.06 ? "back" : "palm"
        case ch.armRPalmFlip: return rightArm.palmFlip < -0.06 ? "back" : "palm"
        case ch.armLGesture: return leftArm.gesture
        case ch.armRGesture: return rightArm.gesture
        default: return AnimationTrackRegistry.channelByID[channelID]?.defaultDiscreteValue ?? ""
        }
    }

    /// Combines a live tracked pose with a timeline playback pose for Overdub recording.
    /// Armed groups take values from `live`; unarmed groups keep values from `timeline`.
    public static func blend(
        live: PuppetPose,
        timeline: PuppetPose,
        armedGroups: Set<AnimationGroupID>
    ) -> PuppetPose {
        var result = timeline
        if armedGroups.contains(.bodyRoot) {
            result.rootX = live.rootX
            result.rootY = live.rootY
            result.rootScale = live.rootScale
            result.torsoRoll = live.torsoRoll
            result.bodyTurn = live.bodyTurn
            result.tailSway = live.tailSway
        }
        if armedGroups.contains(.headFace) {
            result.headPresent = live.headPresent
            result.headX = live.headX
            result.headY = live.headY
            result.headRoll = live.headRoll
            result.headYaw = live.headYaw
            result.headPitch = live.headPitch
            result.blinkL = live.blinkL
            result.blinkR = live.blinkR
            result.browRaise = live.browRaise
            result.browFurrow = live.browFurrow
            result.mouthOpen = live.mouthOpen
            result.mouthSmile = live.mouthSmile
            result.mouthPucker = live.mouthPucker
            result.viseme = live.viseme
        }
        if armedGroups.contains(.leftArm) {
            result.leftArm = live.leftArm
        }
        if armedGroups.contains(.rightArm) {
            result.rightArm = live.rightArm
        }
        if armedGroups.contains(.leftLeg) {
            result.leftLeg = live.leftLeg
        }
        if armedGroups.contains(.rightLeg) {
            result.rightLeg = live.rightLeg
        }
        return result
    }
}

// MARK: - Cubic Bezier & Monotonic Hermite Curve Evaluator

public enum AnimationCurveEvaluator {
    /// Evaluates a 1D cubic Bezier timing curve y(x) for normalized x in [0, 1] using Newton-Raphson + bisection fallback.
    public static func solveNormalizedBezier(x: Double, x1: Double, y1: Double, x2: Double, y2: Double) -> Double {
        let clampedX = max(0.0, min(1.0, x))
        if clampedX <= 0.0 { return 0.0 }
        if clampedX >= 1.0 { return 1.0 }
        if abs(x1 - y1) < 1e-6 && abs(x2 - y2) < 1e-6 { return clampedX }

        let cx = 3.0 * x1
        let bx = 3.0 * (x2 - x1) - cx
        let ax = 1.0 - cx - bx

        let cy = 3.0 * y1
        let by = 3.0 * (y2 - y1) - cy
        let ay = 1.0 - cy - by

        @inline(__always) func sampleX(_ u: Double) -> Double {
            ((ax * u + bx) * u + cx) * u
        }
        @inline(__always) func sampleDX(_ u: Double) -> Double {
            (3.0 * ax * u + 2.0 * bx) * u + cx
        }
        @inline(__always) func sampleY(_ u: Double) -> Double {
            ((ay * u + by) * u + cy) * u
        }

        // Newton-Raphson iterations
        var u = clampedX
        for _ in 0..<5 {
            let err = sampleX(u) - clampedX
            if abs(err) < 1e-6 {
                return sampleY(u)
            }
            let slope = sampleDX(u)
            if abs(slope) < 1e-6 { break }
            let nextU = u - err / slope
            if nextU < 0.0 || nextU > 1.0 { break }
            u = nextU
        }

        // Guaranteed monotonic bisection fallback
        var lo = 0.0
        var hi = 1.0
        u = clampedX
        for _ in 0..<18 {
            let xEst = sampleX(u)
            if abs(xEst - clampedX) < 1e-6 { break }
            if clampedX > xEst {
                lo = u
            } else {
                hi = u
            }
            u = 0.5 * (lo + hi)
        }
        return sampleY(u)
    }

    /// Shortest signed angular delta (in radians) from `a` to `b`.
    @inline(__always)
    public static func shortestAngleDelta(from a: Double, to b: Double) -> Double {
        let diff = (b - a).truncatingRemainder(dividingBy: 2.0 * .pi)
        if diff > .pi { return diff - 2.0 * .pi }
        if diff < -.pi { return diff + 2.0 * .pi }
        return diff
    }

    /// Computes Fritsch-Carlson monotonic cubic Hermite tangents (dValue/dTime) at index `i`
    /// so auto-smoothed curves never overshoot or wobble between flat poses.
    public static func monotonicSlope(
        keyframes: [ScalarKeyframe],
        index i: Int,
        isAngle: Bool
    ) -> Double {
        let n = keyframes.count
        guard n >= 2, i >= 0, i < n else { return 0.0 }
        if i == 0 || i == n - 1 { return 0.0 }

        let kPrev = keyframes[i - 1]
        let kCur = keyframes[i]
        let kNext = keyframes[i + 1]
        let dt0 = max(1e-5, kCur.time - kPrev.time)
        let dt1 = max(1e-5, kNext.time - kCur.time)
        let dv0 = isAngle ? shortestAngleDelta(from: kPrev.value, to: kCur.value) : (kCur.value - kPrev.value)
        let dv1 = isAngle ? shortestAngleDelta(from: kCur.value, to: kNext.value) : (kNext.value - kCur.value)
        let s0 = dv0 / dt0
        let s1 = dv1 / dt1

        // At local extrema (sign change or flat neighbor), clamp tangent strictly to 0 to eliminate overshoot!
        if s0 * s1 <= 0.0 {
            return 0.0
        }
        // Weighted harmonic mean (Fritsch-Carlson / Steffen monotonic slope)
        let w1 = 2.0 * dt1 + dt0
        let w2 = dt1 + 2.0 * dt0
        return (w1 + w2) / (w1 / s0 + w2 / s1)
    }

    /// Evaluates a sorted array of `ScalarKeyframe`s at `time`.
    public static func evaluateScalar(
        keyframes: [ScalarKeyframe],
        at time: Double,
        defaultValue: Double,
        isAngle: Bool = false
    ) -> Double {
        guard !keyframes.isEmpty else { return defaultValue }
        if keyframes.count == 1 || time <= keyframes[0].time {
            return keyframes[0].value
        }
        if time >= keyframes[keyframes.count - 1].time {
            return keyframes[keyframes.count - 1].value
        }

        // Binary search for bracketing segment [idx, idx + 1]
        var lo = 0
        var hi = keyframes.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) >> 1
            if keyframes[mid].time <= time {
                lo = mid
            } else {
                hi = mid
            }
        }

        let k0 = keyframes[lo]
        let k1 = keyframes[lo + 1]
        let segDuration = k1.time - k0.time
        if segDuration <= 1e-6 { return k1.value }

        let uNorm = max(0.0, min(1.0, (time - k0.time) / segDuration))
        let dv = isAngle ? shortestAngleDelta(from: k0.value, to: k1.value) : (k1.value - k0.value)

        switch k0.easing {
        case .hold:
            return k0.value

        case .linear:
            return k0.value + dv * uNorm

        case .easeIn, .easeOut:
            let h = k0.easing.defaultNormalizedHandles
            let p = solveNormalizedBezier(x: uNorm, x1: h.x1, y1: h.y1, x2: h.x2, y2: h.y2)
            return k0.value + dv * p

        case .easeInOut:
            // If neighboring keyframes form a continuous motion arc and tangentMode is auto,
            // use monotonic cubic Hermite so multi-keyframe trajectories flow smoothly without stopping at each key!
            if (k0.tangentMode ?? .auto) == .auto && keyframes.count >= 3 {
                let m0 = monotonicSlope(keyframes: keyframes, index: lo, isAngle: isAngle)
                let m1 = monotonicSlope(keyframes: keyframes, index: lo + 1, isAngle: isAngle)
                let t = uNorm
                let t2 = t * t
                let t3 = t2 * t
                let h00 = 2.0 * t3 - 3.0 * t2 + 1.0
                let h10 = t3 - 2.0 * t2 + t
                let h01 = -2.0 * t3 + 3.0 * t2
                let h11 = t3 - t2
                // Evaluate in relative space so angular shortest-arc works cleanly
                let vRel = h00 * 0.0 + h10 * (m0 * segDuration) + h01 * dv + h11 * (m1 * segDuration)
                return k0.value + vRel
            }
            let h = k0.easing.defaultNormalizedHandles
            let p = solveNormalizedBezier(x: uNorm, x1: h.x1, y1: h.y1, x2: h.x2, y2: h.y2)
            return k0.value + dv * p

        case .bezier:
            let h = k0.handles ?? EasingPreset.easeInOut.defaultNormalizedHandles
            if h.absoluteValueTangents == true {
                // Solve parameter s in [0, 1] for horizontal Bezier x(s) = uNorm
                let s = solveParameterForX(targetX: uNorm, x1: h.x1, x2: h.x2)
                let omt = 1.0 - s
                let p0 = 0.0
                let p1 = h.y1
                let p2 = dv + h.y2
                let p3 = dv
                let vRel = (omt * omt * omt) * p0
                    + 3.0 * (omt * omt) * s * p1
                    + 3.0 * omt * (s * s) * p2
                    + (s * s * s) * p3
                return k0.value + vRel
            } else {
                let p = solveNormalizedBezier(x: uNorm, x1: h.x1, y1: h.y1, x2: h.x2, y2: h.y2)
                return k0.value + dv * p
            }
        }
    }

    private static func solveParameterForX(targetX: Double, x1: Double, x2: Double) -> Double {
        let clampedX = max(0.0, min(1.0, targetX))
        let cx = 3.0 * x1
        let bx = 3.0 * (x2 - x1) - cx
        let ax = 1.0 - cx - bx
        @inline(__always) func sampleX(_ u: Double) -> Double { ((ax * u + bx) * u + cx) * u }
        @inline(__always) func sampleDX(_ u: Double) -> Double { (3.0 * ax * u + 2.0 * bx) * u + cx }

        var u = clampedX
        for _ in 0..<5 {
            let err = sampleX(u) - clampedX
            if abs(err) < 1e-6 { return u }
            let d = sampleDX(u)
            if abs(d) < 1e-6 { break }
            let next = u - err / d
            if next < 0.0 || next > 1.0 { break }
            u = next
        }
        var lo = 0.0
        var hi = 1.0
        u = clampedX
        for _ in 0..<18 {
            let est = sampleX(u)
            if abs(est - clampedX) < 1e-6 { break }
            if clampedX > est { lo = u } else { hi = u }
            u = 0.5 * (lo + hi)
        }
        return u
    }

    /// Evaluates a sorted stepped discrete track at `time`.
    public static func evaluateDiscrete(
        keyframes: [DiscreteKeyframe],
        at time: Double,
        defaultValue: String
    ) -> String {
        guard !keyframes.isEmpty else { return defaultValue }
        if time < keyframes[0].time { return keyframes[0].value }
        var lo = 0
        var hi = keyframes.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) >> 1
            if keyframes[mid].time <= time {
                lo = mid
            } else {
                hi = mid - 1
            }
        }
        return keyframes[lo].value
    }
}

// MARK: - AnimationClip (Codable, Backward-Compatible with .puppet.json)

public struct AnimationClip: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var fps: Double
    public var duration: Double
    public var loop: Bool
    public var loopIn: Double?
    public var loopOut: Double?

    /// Sparse dictionary: only channels with >= 1 keyframe exist.
    public var scalarTracks: [String: [ScalarKeyframe]]
    public var discreteTracks: [String: [DiscreteKeyframe]]

    /// Optional per-clip playback procedural overlays (user-configurable!)
    public var applyIdleMotionDuringPlayback: Bool?
    public var applyAutoBlinkDuringPlayback: Bool?

    /// Per-group playback/recording toggles persisted per clip
    public var mutedGroups: [String]?
    public var soloGroups: [String]?
    public var armedGroups: [String]?

    public init(
        id: String = UUID().uuidString,
        name: String = "Take 1",
        fps: Double = 30.0,
        duration: Double = 6.0,
        loop: Bool = true,
        loopIn: Double? = nil,
        loopOut: Double? = nil,
        scalarTracks: [String: [ScalarKeyframe]] = [:],
        discreteTracks: [String: [DiscreteKeyframe]] = [:],
        applyIdleMotionDuringPlayback: Bool? = false,
        applyAutoBlinkDuringPlayback: Bool? = false,
        mutedGroups: [String]? = nil,
        soloGroups: [String]? = nil,
        armedGroups: [String]? = nil
    ) {
        self.id = id
        self.name = name
        self.fps = max(12.0, min(120.0, fps))
        self.duration = max(0.5, duration)
        self.loop = loop
        self.loopIn = loopIn
        self.loopOut = loopOut
        self.scalarTracks = scalarTracks
        self.discreteTracks = discreteTracks
        self.applyIdleMotionDuringPlayback = applyIdleMotionDuringPlayback
        self.applyAutoBlinkDuringPlayback = applyAutoBlinkDuringPlayback
        self.mutedGroups = mutedGroups
        self.soloGroups = soloGroups
        self.armedGroups = armedGroups
    }

    public var frameStep: Double { 1.0 / max(1.0, fps) }

    public var mutedGroupSet: Set<AnimationGroupID> {
        Set((mutedGroups ?? []).compactMap { AnimationGroupID(rawValue: $0) })
    }

    public var soloGroupSet: Set<AnimationGroupID> {
        Set((soloGroups ?? []).compactMap { AnimationGroupID(rawValue: $0) })
    }

    public var armedGroupSet: Set<AnimationGroupID> {
        guard let armed = armedGroups else { return Set(AnimationGroupID.allCases) }
        return Set(armed.compactMap { AnimationGroupID(rawValue: $0) })
    }

    public func isGroupAudible(_ group: AnimationGroupID) -> Bool {
        let solos = soloGroupSet
        if !solos.isEmpty {
            return solos.contains(group)
        }
        return !mutedGroupSet.contains(group)
    }

    public var totalKeyframeCount: Int {
        scalarTracks.values.reduce(0) { $0 + $1.count }
            + discreteTracks.values.reduce(0) { $0 + $1.count }
    }

    public func quantizeTime(_ t: Double, snap: Bool) -> Double {
        let clamped = max(0.0, t)
        guard snap else { return (clamped * 1000.0).rounded() / 1000.0 }
        let frame = (clamped * fps).rounded()
        return frame / fps
    }

    // MARK: - Pose Evaluation

    /// Evaluates every audible track at `time` and returns a complete normalized `PuppetPose`.
    public func evaluate(at time: Double) -> PuppetPose {
        let ch = AnimationTrackRegistry.Ch.self
        var pose = PuppetPose.neutral
        pose.applyIdleMotion = applyIdleMotionDuringPlayback ?? false
        pose.applyAutoBlink = applyAutoBlinkDuringPlayback ?? false

        func evalScalar(_ channelID: String) -> (value: Double, hasTrack: Bool) {
            guard let spec = AnimationTrackRegistry.channelByID[channelID] else { return (0.0, false) }
            guard isGroupAudible(spec.group), let keys = scalarTracks[channelID], !keys.isEmpty else {
                return (spec.defaultValue, false)
            }
            let val = AnimationCurveEvaluator.evaluateScalar(
                keyframes: keys,
                at: time,
                defaultValue: spec.defaultValue,
                isAngle: spec.isAngle
            )
            return (val, true)
        }

        func evalDiscrete(_ channelID: String) -> (value: String, hasTrack: Bool) {
            guard let spec = AnimationTrackRegistry.channelByID[channelID] else { return ("", false) }
            guard isGroupAudible(spec.group), let keys = discreteTracks[channelID], !keys.isEmpty else {
                return (spec.defaultDiscreteValue, false)
            }
            let val = AnimationCurveEvaluator.evaluateDiscrete(
                keyframes: keys,
                at: time,
                defaultValue: spec.defaultDiscreteValue
            )
            return (val, true)
        }

        // Body & Root
        pose.rootX = evalScalar(ch.rootX).value
        pose.rootY = evalScalar(ch.rootY).value
        pose.rootScale = evalScalar(ch.rootScale).value
        pose.torsoRoll = evalScalar(ch.torsoRoll).value
        pose.bodyTurn = evalScalar(ch.bodyTurn).value
        pose.tailSway = evalScalar(ch.tailSway).value

        // Head & Face
        let hx = evalScalar(ch.headX)
        let hy = evalScalar(ch.headY)
        let hr = evalScalar(ch.headRoll)
        let hyaw = evalScalar(ch.headYaw)
        let hp = evalScalar(ch.headPitch)
        let bL = evalScalar(ch.blinkL)
        let bR = evalScalar(ch.blinkR)
        let bRaise = evalScalar(ch.browRaise)
        let bFurrow = evalScalar(ch.browFurrow)
        let mOpen = evalScalar(ch.mouthOpen)
        let mSmile = evalScalar(ch.mouthSmile)
        let mPuck = evalScalar(ch.mouthPucker)
        let vis = evalDiscrete(ch.viseme)

        pose.headPresent = hx.hasTrack || hy.hasTrack || hr.hasTrack || hyaw.hasTrack || hp.hasTrack
            || bL.hasTrack || bR.hasTrack || bRaise.hasTrack || bFurrow.hasTrack
            || mOpen.hasTrack || mSmile.hasTrack || mPuck.hasTrack || vis.hasTrack
        pose.headX = hx.value
        pose.headY = hy.value
        pose.headRoll = hr.value
        pose.headYaw = hyaw.value
        pose.headPitch = hp.value
        pose.blinkL = max(0.0, min(1.0, bL.value))
        pose.blinkR = max(0.0, min(1.0, bR.value))
        pose.browRaise = max(0.0, min(1.0, bRaise.value))
        pose.browFurrow = max(0.0, min(1.0, bFurrow.value))
        pose.mouthOpen = max(0.0, min(1.0, mOpen.value))
        pose.mouthSmile = max(0.0, min(1.0, mSmile.value))
        pose.mouthPucker = max(0.0, min(1.0, mPuck.value))
        pose.viseme = MouthViseme(rawValue: vis.value) ?? .neutral

        // Left Arm
        let laX = evalScalar(ch.armLIkX)
        let laY = evalScalar(ch.armLIkY)
        let laPole = evalScalar(ch.armLElbowPole)
        let laW = evalScalar(ch.armLWristRot)
        let laD = evalScalar(ch.armLDepthScale)
        let laP = evalDiscrete(ch.armLPalmFlip)
        let laCurl = evalScalar(ch.armLFingerCurl)
        let laGest = evalDiscrete(ch.armLGesture)
        pose.leftArm = ArmPose(
            isActive: laX.hasTrack || laY.hasTrack || laW.hasTrack || laP.hasTrack,
            ikX: laX.value,
            ikY: laY.value,
            elbowPole: laPole.value,
            wristAngle: laW.value,
            depthScale: max(0.75, min(1.30, laD.value)),
            palmFlip: laP.value == "back" ? -1.0 : 1.0,
            fingerCurl: max(0.0, min(1.0, laCurl.value)),
            gesture: laGest.value
        )

        // Right Arm
        let raX = evalScalar(ch.armRIkX)
        let raY = evalScalar(ch.armRIkY)
        let raPole = evalScalar(ch.armRElbowPole)
        let raW = evalScalar(ch.armRWristRot)
        let raD = evalScalar(ch.armRDepthScale)
        let raP = evalDiscrete(ch.armRPalmFlip)
        let raCurl = evalScalar(ch.armRFingerCurl)
        let raGest = evalDiscrete(ch.armRGesture)
        pose.rightArm = ArmPose(
            isActive: raX.hasTrack || raY.hasTrack || raW.hasTrack || raP.hasTrack,
            ikX: raX.value,
            ikY: raY.value,
            elbowPole: raPole.value,
            wristAngle: raW.value,
            depthScale: max(0.75, min(1.30, raD.value)),
            palmFlip: raP.value == "back" ? -1.0 : 1.0,
            fingerCurl: max(0.0, min(1.0, raCurl.value)),
            gesture: raGest.value
        )

        // Left Leg
        let llX = evalScalar(ch.legLIkX)
        let llY = evalScalar(ch.legLIkY)
        let llPole = evalScalar(ch.legLKneePole)
        let llTilt = evalScalar(ch.legLFootTilt)
        pose.leftLeg = LegPose(
            isActive: llX.hasTrack || llY.hasTrack || llTilt.hasTrack,
            ikX: llX.value,
            ikY: llY.value,
            kneePole: llPole.value,
            footTiltDeg: llTilt.value
        )

        // Right Leg
        let rlX = evalScalar(ch.legRIkX)
        let rlY = evalScalar(ch.legRIkY)
        let rlPole = evalScalar(ch.legRKneePole)
        let rlTilt = evalScalar(ch.legRFootTilt)
        pose.rightLeg = LegPose(
            isActive: rlX.hasTrack || rlY.hasTrack || rlTilt.hasTrack,
            ikX: rlX.value,
            ikY: rlY.value,
            kneePole: rlPole.value,
            footTiltDeg: rlTilt.value
        )

        // Additive Sub-Part FK Overrides
        var overrides: [PuppetPartSlot: PartPoseOverride] = [:]
        for slot in PuppetPartSlot.allCases {
            guard let fk = AnimationTrackRegistry.fkChannels(for: slot) else { continue }
            let r = evalScalar(fk.rot)
            let ox = evalScalar(fk.offX)
            let oy = evalScalar(fk.offY)
            // Note: tail uses tailSway (radians) as main rot, so skip duplicating tailSway as degrees
            let rotDeg = (slot == .tail) ? 0.0 : r.value
            let ov = PartPoseOverride(offsetX: ox.value, offsetY: oy.value, rotationDeg: rotDeg)
            if !ov.isZero {
                overrides[slot] = ov
            }
        }
        pose.partOverrides = overrides

        return pose
    }

    // MARK: - Keyframe CRUD & Manipulation Helpers

    @discardableResult
    public mutating func setScalarKeyframe(
        channelID: String,
        time: Double,
        value: Double,
        easing: EasingPreset = .easeInOut,
        snapToFrame: Bool = true
    ) -> String {
        let t = quantizeTime(time, snap: snapToFrame)
        var keys = scalarTracks[channelID] ?? []
        let matchTol = frameStep * 0.45
        if let idx = keys.firstIndex(where: { abs($0.time - t) <= matchTol }) {
            keys[idx].value = value
            keys[idx].time = t
            scalarTracks[channelID] = keys
            duration = max(duration, t + 0.5)
            return keys[idx].id
        } else {
            let kf = ScalarKeyframe(time: t, value: value, easing: easing)
            keys.append(kf)
            keys.sort { $0.time < $1.time }
            scalarTracks[channelID] = keys
            duration = max(duration, t + 0.5)
            return kf.id
        }
    }

    @discardableResult
    public mutating func setDiscreteKeyframe(
        channelID: String,
        time: Double,
        value: String,
        snapToFrame: Bool = true
    ) -> String {
        let t = quantizeTime(time, snap: snapToFrame)
        var keys = discreteTracks[channelID] ?? []
        let matchTol = frameStep * 0.45
        if let idx = keys.firstIndex(where: { abs($0.time - t) <= matchTol }) {
            keys[idx].value = value
            keys[idx].time = t
            discreteTracks[channelID] = keys
            duration = max(duration, t + 0.5)
            return keys[idx].id
        } else {
            let kf = DiscreteKeyframe(time: t, value: value)
            keys.append(kf)
            keys.sort { $0.time < $1.time }
            discreteTracks[channelID] = keys
            duration = max(duration, t + 0.5)
            return kf.id
        }
    }

    public mutating func deleteKeyframes(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for ch in Array(scalarTracks.keys) {
            scalarTracks[ch]?.removeAll { ids.contains($0.id) }
            if scalarTracks[ch]?.isEmpty == true {
                scalarTracks.removeValue(forKey: ch)
            }
        }
        for ch in Array(discreteTracks.keys) {
            discreteTracks[ch]?.removeAll { ids.contains($0.id) }
            if discreteTracks[ch]?.isEmpty == true {
                discreteTracks.removeValue(forKey: ch)
            }
        }
    }

    public mutating func moveKeyframes(ids: Set<String>, deltaTime: Double, snapToFrame: Bool = true) {
        guard !ids.isEmpty, abs(deltaTime) > 1e-6 else { return }
        var maxT = duration
        for ch in Array(scalarTracks.keys) {
            guard var keys = scalarTracks[ch] else { continue }
            var changed = false
            for i in keys.indices where ids.contains(keys[i].id) {
                keys[i].time = quantizeTime(keys[i].time + deltaTime, snap: snapToFrame)
                maxT = max(maxT, keys[i].time + 0.5)
                changed = true
            }
            if changed {
                keys.sort { $0.time < $1.time }
                scalarTracks[ch] = deduplicateSameTime(keys)
            }
        }
        for ch in Array(discreteTracks.keys) {
            guard var keys = discreteTracks[ch] else { continue }
            var changed = false
            for i in keys.indices where ids.contains(keys[i].id) {
                keys[i].time = quantizeTime(keys[i].time + deltaTime, snap: snapToFrame)
                maxT = max(maxT, keys[i].time + 0.5)
                changed = true
            }
            if changed {
                keys.sort { $0.time < $1.time }
                discreteTracks[ch] = deduplicateSameTimeDiscrete(keys)
            }
        }
        duration = maxT
    }

    @discardableResult
    public mutating func duplicateKeyframes(
        ids: Set<String>,
        deltaTime: Double,
        snapToFrame: Bool = true
    ) -> Set<String> {
        guard !ids.isEmpty else { return [] }
        var newIDs: Set<String> = []
        var maxT = duration

        for ch in Array(scalarTracks.keys) {
            guard var keys = scalarTracks[ch] else { continue }
            var additions: [ScalarKeyframe] = []
            for k in keys where ids.contains(k.id) {
                let copy = ScalarKeyframe(
                    id: UUID().uuidString,
                    time: quantizeTime(k.time + deltaTime, snap: snapToFrame),
                    value: k.value,
                    easing: k.easing,
                    handles: k.handles,
                    tangentMode: k.tangentMode
                )
                additions.append(copy)
                newIDs.insert(copy.id)
                maxT = max(maxT, copy.time + 0.5)
            }
            if !additions.isEmpty {
                keys.append(contentsOf: additions)
                keys.sort { $0.time < $1.time }
                scalarTracks[ch] = deduplicateSameTime(keys)
            }
        }
        for ch in Array(discreteTracks.keys) {
            guard var keys = discreteTracks[ch] else { continue }
            var additions: [DiscreteKeyframe] = []
            for k in keys where ids.contains(k.id) {
                let copy = DiscreteKeyframe(
                    id: UUID().uuidString,
                    time: quantizeTime(k.time + deltaTime, snap: snapToFrame),
                    value: k.value
                )
                additions.append(copy)
                newIDs.insert(copy.id)
                maxT = max(maxT, copy.time + 0.5)
            }
            if !additions.isEmpty {
                keys.append(contentsOf: additions)
                keys.sort { $0.time < $1.time }
                discreteTracks[ch] = deduplicateSameTimeDiscrete(keys)
            }
        }
        duration = maxT
        return newIDs
    }

    /// Proportionally time-stretches or compresses selected keyframes around `anchorTime`.
    public mutating func stretchKeyframes(
        ids: Set<String>,
        anchorTime: Double,
        scaleFactor: Double,
        snapToFrame: Bool = true
    ) {
        let s = max(0.1, min(10.0, scaleFactor))
        guard !ids.isEmpty else { return }
        var maxT = duration

        for ch in Array(scalarTracks.keys) {
            guard var keys = scalarTracks[ch] else { continue }
            var changed = false
            for i in keys.indices where ids.contains(keys[i].id) {
                let newT = anchorTime + (keys[i].time - anchorTime) * s
                keys[i].time = quantizeTime(newT, snap: snapToFrame)
                maxT = max(maxT, keys[i].time + 0.5)
                changed = true
            }
            if changed {
                keys.sort { $0.time < $1.time }
                scalarTracks[ch] = deduplicateSameTime(keys)
            }
        }
        for ch in Array(discreteTracks.keys) {
            guard var keys = discreteTracks[ch] else { continue }
            var changed = false
            for i in keys.indices where ids.contains(keys[i].id) {
                let newT = anchorTime + (keys[i].time - anchorTime) * s
                keys[i].time = quantizeTime(newT, snap: snapToFrame)
                maxT = max(maxT, keys[i].time + 0.5)
                changed = true
            }
            if changed {
                keys.sort { $0.time < $1.time }
                discreteTracks[ch] = deduplicateSameTimeDiscrete(keys)
            }
        }
        duration = maxT
    }

    public mutating func setEasing(ids: Set<String>, easing: EasingPreset) {
        guard !ids.isEmpty else { return }
        for ch in Array(scalarTracks.keys) {
            guard var keys = scalarTracks[ch] else { continue }
            var changed = false
            for i in keys.indices where ids.contains(keys[i].id) {
                keys[i].easing = easing
                if easing == .bezier && keys[i].handles == nil {
                    keys[i].handles = EasingPreset.easeInOut.defaultNormalizedHandles
                } else if easing != .bezier {
                    keys[i].handles = nil
                }
                changed = true
            }
            if changed { scalarTracks[ch] = keys }
        }
    }

    public mutating func updateHandles(
        channelID: String,
        keyframeID: String,
        handles: CubicBezierHandles,
        tangentMode: TangentMode = .aligned
    ) {
        guard var keys = scalarTracks[channelID],
              let idx = keys.firstIndex(where: { $0.id == keyframeID }) else { return }
        keys[idx].easing = .bezier
        keys[idx].handles = handles
        keys[idx].tangentMode = tangentMode
        scalarTracks[channelID] = keys
    }

    /// Replaces selected scalar keyframes' values with the linear interpolation of their immediate unselected neighbors
    /// (quick 1-click removal/smoothing of faulty tracking glitch keyframes!).
    public mutating func smoothSelectedKeyframes(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for ch in Array(scalarTracks.keys) {
            guard var keys = scalarTracks[ch], keys.count >= 3 else { continue }
            var changed = false
            for i in 1..<(keys.count - 1) where ids.contains(keys[i].id) {
                // Find nearest unselected left and right neighbors
                var l = i - 1
                while l > 0 && ids.contains(keys[l].id) { l -= 1 }
                var r = i + 1
                while r < keys.count - 1 && ids.contains(keys[r].id) { r += 1 }
                guard !ids.contains(keys[l].id), !ids.contains(keys[r].id) else { continue }
                let span = max(1e-5, keys[r].time - keys[l].time)
                let frac = (keys[i].time - keys[l].time) / span
                let isAngle = AnimationTrackRegistry.channelByID[ch]?.isAngle ?? false
                if isAngle {
                    let dv = AnimationCurveEvaluator.shortestAngleDelta(from: keys[l].value, to: keys[r].value)
                    keys[i].value = keys[l].value + dv * frac
                } else {
                    keys[i].value = keys[l].value + (keys[r].value - keys[l].value) * frac
                }
                keys[i].easing = .easeInOut
                keys[i].handles = nil
                changed = true
            }
            if changed { scalarTracks[ch] = keys }
        }
    }

    // MARK: - Summary Diamonds for Collapsible Parent Rows

    /// Returns deduplicated sorted timestamps of all keyframes across every channel in `channelIDs`.
    public func summaryTimestamps(forChannels channelIDs: [String], clusterTolerance: Double? = nil) -> [Double] {
        let tol = clusterTolerance ?? (frameStep * 0.45)
        var allTimes: [Double] = []
        for ch in channelIDs {
            if let sk = scalarTracks[ch] {
                allTimes.append(contentsOf: sk.map(\.time))
            }
            if let dk = discreteTracks[ch] {
                allTimes.append(contentsOf: dk.map(\.time))
            }
        }
        guard !allTimes.isEmpty else { return [] }
        allTimes.sort()
        var merged: [Double] = [allTimes[0]]
        for t in allTimes.dropFirst() {
            if t - merged[merged.count - 1] > tol {
                merged.append(t)
            }
        }
        return merged
    }

    public func summaryTimestamps(forGroup group: AnimationGroupID) -> [Double] {
        summaryTimestamps(forChannels: AnimationTrackRegistry.channelIDs(in: group))
    }

    /// Collects every keyframe ID across `channelIDs` located within `tolerance` of `time`
    /// so clicking/dragging a collapsed limb's summary diamond selects all child keyframes together.
    public func keyframeIDs(inChannels channelIDs: [String], atTime time: Double, tolerance: Double? = nil) -> Set<String> {
        let tol = tolerance ?? (frameStep * 0.48)
        var ids: Set<String> = []
        for ch in channelIDs {
            if let sk = scalarTracks[ch] {
                for k in sk where abs(k.time - time) <= tol {
                    ids.insert(k.id)
                }
            }
            if let dk = discreteTracks[ch] {
                for k in dk where abs(k.time - time) <= tol {
                    ids.insert(k.id)
                }
            }
        }
        return ids
    }

    public func keyframeIDs(inGroup group: AnimationGroupID, atTime time: Double) -> Set<String> {
        keyframeIDs(inChannels: AnimationTrackRegistry.channelIDs(in: group), atTime: time)
    }

    /// Finds the next/previous keyframe timestamp relative to `time` across all audible tracks (for J/L navigation).
    public func nearestKeyframeTime(from time: Double, forward: Bool) -> Double? {
        var times: [Double] = []
        for (ch, keys) in scalarTracks {
            if let g = AnimationTrackRegistry.channelByID[ch]?.group, !isGroupAudible(g) { continue }
            times.append(contentsOf: keys.map(\.time))
        }
        for (ch, keys) in discreteTracks {
            if let g = AnimationTrackRegistry.channelByID[ch]?.group, !isGroupAudible(g) { continue }
            times.append(contentsOf: keys.map(\.time))
        }
        let eps = 0.002
        if forward {
            return times.filter { $0 > time + eps }.min()
        } else {
            return times.filter { $0 < time - eps }.max()
        }
    }

    private func deduplicateSameTime(_ sorted: [ScalarKeyframe]) -> [ScalarKeyframe] {
        var out: [ScalarKeyframe] = []
        for k in sorted {
            if let last = out.last, abs(last.time - k.time) < 1e-4 {
                out[out.count - 1] = k
            } else {
                out.append(k)
            }
        }
        return out
    }

    private func deduplicateSameTimeDiscrete(_ sorted: [DiscreteKeyframe]) -> [DiscreteKeyframe] {
        var out: [DiscreteKeyframe] = []
        for k in sorted {
            if let last = out.last, abs(last.time - k.time) < 1e-4 {
                out[out.count - 1] = k
            } else {
                out.append(k)
            }
        }
        return out
    }
}

// MARK: - Raw Take Sample & Simplification Statistics

public struct RecordedPoseSample: Sendable {
    public let time: Double
    public let pose: PuppetPose
    public let trackedFace: Bool
    public let trackedLeftArm: Bool
    public let trackedRightArm: Bool
    public let trackedLegs: Bool

    public init(
        time: Double,
        pose: PuppetPose,
        trackedFace: Bool,
        trackedLeftArm: Bool,
        trackedRightArm: Bool,
        trackedLegs: Bool
    ) {
        self.time = time
        self.pose = pose
        self.trackedFace = trackedFace
        self.trackedLeftArm = trackedLeftArm
        self.trackedRightArm = trackedRightArm
        self.trackedLegs = trackedLegs
    }
}

public enum SimplificationPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case minimal = "minimal"
    case balanced = "balanced"
    case detailed = "detailed"
    case raw = "raw"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .minimal: return "Minimal"
        case .balanced: return "Balanced"
        case .detailed: return "Detailed"
        case .raw: return "Raw 30fps"
        }
    }

    public var toleranceMultiplier: Double {
        switch self {
        case .minimal: return 2.2
        case .balanced: return 1.0
        case .detailed: return 0.45
        case .raw: return 0.0
        }
    }
}

public struct SimplificationOptions: Equatable, Sendable {
    public var preset: SimplificationPreset = .balanced
    /// Continuous multiplier (0.0 = raw 30fps, 1.0 = balanced, 2.2 = minimal cartoon)
    public var toleranceMultiplier: Double = 1.0
    /// Removes sudden 1..5 frame tracking pop-out-and-back glitches before curve fitting
    public var enableGlitchFilter: Bool = true
    /// Sensitivity for glitch spike detection (1.0 = default, higher = more aggressive)
    public var glitchFilterStrength: Double = 1.0
    /// Nudges sibling keyframes within ±1 frame inside the same limb onto aligned frames
    public var clusterSiblingKeys: Bool = true
    /// Keeps recorded blinking peaks even under high simplification
    public var preserveBlinkPeaks: Bool = true
    /// Optional target clip FPS for frame snapping (nil = keep exact sample timestamps)
    public var snapFPS: Double? = 30.0

    public init(
        preset: SimplificationPreset = .balanced,
        toleranceMultiplier: Double? = nil,
        enableGlitchFilter: Bool = true,
        glitchFilterStrength: Double = 1.0,
        clusterSiblingKeys: Bool = true,
        preserveBlinkPeaks: Bool = true,
        snapFPS: Double? = 30.0
    ) {
        self.preset = preset
        self.toleranceMultiplier = toleranceMultiplier ?? preset.toleranceMultiplier
        self.enableGlitchFilter = enableGlitchFilter
        self.glitchFilterStrength = glitchFilterStrength
        self.clusterSiblingKeys = clusterSiblingKeys
        self.preserveBlinkPeaks = preserveBlinkPeaks
        self.snapFPS = snapFPS
    }
}

public struct SimplificationStats: Equatable, Sendable {
    public var rawFrameCount: Int = 0
    public var rawChannelSamples: Int = 0
    public var outputKeyframeCount: Int = 0
    public var scrubbedGlitchFrames: Int = 0
    public var prunedChannels: Int = 0
    public var activeChannels: Int = 0

    public var reductionPercent: Double {
        guard rawChannelSamples > 0 else { return 0.0 }
        return max(0.0, min(100.0, (1.0 - Double(outputKeyframeCount) / Double(rawChannelSamples)) * 100.0))
    }

    public init(
        rawFrameCount: Int = 0,
        rawChannelSamples: Int = 0,
        outputKeyframeCount: Int = 0,
        scrubbedGlitchFrames: Int = 0,
        prunedChannels: Int = 0,
        activeChannels: Int = 0
    ) {
        self.rawFrameCount = rawFrameCount
        self.rawChannelSamples = rawChannelSamples
        self.outputKeyframeCount = outputKeyframeCount
        self.scrubbedGlitchFrames = scrubbedGlitchFrames
        self.prunedChannels = prunedChannels
        self.activeChannels = activeChannels
    }
}

// MARK: - Standalone .puppetanim.json Export Wrapper

public struct StandaloneAnimationPackage: Codable, Sendable {
    public var formatVersion: Int = 1
    public var sourceCharacterName: String?
    public var clip: AnimationClip

    public init(sourceCharacterName: String? = nil, clip: AnimationClip) {
        self.sourceCharacterName = sourceCharacterName
        self.clip = clip
    }
}

// MARK: - High-Frequency Playhead Clock (Isolates 60fps Playback from Heavy UI Tree)

public final class TimelinePlayheadClock: ObservableObject {
    @Published public var time: Double = 0.0
    public init() {}
}

// MARK: - PuppetAnimationController (Observable Timeline State & Transport)

public final class PuppetAnimationController: ObservableObject {
    @Published public var clips: [AnimationClip] = [AnimationClip(name: "Take 1")]
    @Published public var activeClipID: String
    @Published public var clipRevision: Int = 0
    @Published public var sourceMode: TimelineSourceMode = .live
    @Published public var stageEditMode: StageEditMode = .rigSetup
    @Published public var isTimelineDrawerOpen: Bool = false

    /// High-frequency playhead clock observed ONLY by stage canvas, timecode pill, and playhead needle overlay!
    public let playheadClock = TimelinePlayheadClock()

    public var playheadTime: Double {
        get { playheadClock.time }
        set {
            let clamped = max(0.0, newValue)
            if abs(playheadClock.time - clamped) > 1e-6 {
                playheadClock.time = clamped
            }
        }
    }

    // Transport & Recording
    @Published public var isPlaying: Bool = false {
        didSet {
            if isPlaying != oldValue {
                if isPlaying && !isRecording {
                    startPlaybackTimer()
                } else if !isPlaying {
                    stopPlaybackTimer()
                }
            }
        }
    }
    @Published public var isRecording: Bool = false {
        didSet {
            if isRecording {
                stopPlaybackTimer()
            }
        }
    }
    @Published public var recordCountdown: Int = 0
    @Published public var playbackSpeed: Double = 1.0
    @Published public var autoKeyEnabled: Bool = true
    @Published public var onionSkinEnabled: Bool = false
    @Published public var showCurveEditor: Bool = false

    // Selection & Collapsible Tree UI State
    @Published public var expandedGroups: Set<AnimationGroupID> = []
    @Published public var selectedSubTrackID: String? = "leftArm.ik"
    @Published public var selectedKeyframeIDs: Set<String> = []

    // Post-Record Non-Destructive Simplification State
    @Published public var simplificationOptions: SimplificationOptions = SimplificationOptions()
    @Published public private(set) var lastSimplificationStats: SimplificationStats? = nil
    @Published public var showSimplificationBanner: Bool = false

    // Undo / Redo for timeline clip mutations
    private var undoStack: [AnimationClip] = []
    private var redoStack: [AnimationClip] = []
    @Published public private(set) var canUndoTimeline: Bool = false
    @Published public private(set) var canRedoTimeline: Bool = false

    // Dedicated smooth 60fps RunLoop playback timer (independent of SwiftUI TimelineView & camera FPS!)
    private var playbackTimer: Timer? = nil
    private var lastPlaybackTickMediaTime: Double = 0.0

    // In-memory raw recording buffer for live re-simplification right after a take (cleared on ANY manual edit!)
    private var lastRawTakeSamples: [RecordedPoseSample] = []
    private var lastRawTakeArmedGroups: Set<AnimationGroupID> = Set(AnimationGroupID.allCases)
    private var lastRawTakeBaseClip: AnimationClip? = nil
    private var simplifySessionBaseClip: AnimationClip? = nil
    private var simplifySessionPushedUndo: Bool = false
    private var recordingStartMediaTime: Double = 0.0
    private var lastCapturedSampleTime: Double = -1.0
    private var activeRecordingBuffer: [RecordedPoseSample] = []
    private var recordingBaseClip: AnimationClip? = nil
    private var recordingArmedGroups: Set<AnimationGroupID> = Set(AnimationGroupID.allCases)

    /// Optional callback invoked when clips change so `PuppetController` can autosave them inside `.puppet.json`.
    public var onClipsDidChange: (() -> Void)? = nil

    public init() {
        let initial = AnimationClip(name: "Take 1")
        self.clips = [initial]
        self.activeClipID = initial.id
    }

    deinit {
        playbackTimer?.invalidate()
    }

    private func startPlaybackTimer() {
        stopPlaybackTimer()
        lastPlaybackTickMediaTime = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self, self.isPlaying, !self.isRecording else { return }
            let now = CACurrentMediaTime()
            let dt = min(0.05, max(0.0, now - self.lastPlaybackTickMediaTime))
            self.lastPlaybackTickMediaTime = now
            guard dt > 0 else { return }

            let clip = self.activeClip
            let startBound = clip.loopIn ?? 0.0
            let endBound = max(startBound + 0.1, clip.loopOut ?? clip.duration)
            var nextT = self.playheadClock.time + dt * self.playbackSpeed
            if nextT >= endBound {
                if clip.loop {
                    let span = max(0.05, endBound - startBound)
                    nextT = startBound + (nextT - endBound).truncatingRemainder(dividingBy: span)
                } else {
                    nextT = endBound
                    self.isPlaying = false
                }
            }
            self.playheadClock.time = nextT
        }
        RunLoop.main.add(timer, forMode: .common)
        playbackTimer = timer
    }

    private func stopPlaybackTimer() {
        playbackTimer?.invalidate()
        playbackTimer = nil
    }

    // MARK: - Keyboard Navigation & Editing Helpers

    public func stepFrame(delta: Int) {
        isPlaying = false
        if sourceMode == .live { sourceMode = .timeline }
        let step = activeClip.frameStep
        let curFrame = (playheadTime / step).rounded()
        let nextT = max(0.0, min(activeClip.duration, (curFrame + Double(delta)) * step))
        playheadTime = nextT
    }

    public func jumpToAdjacentKeyframe(forward: Bool) {
        isPlaying = false
        if sourceMode == .live { sourceMode = .timeline }
        if let target = activeClip.nearestKeyframeTime(from: playheadTime, forward: forward) {
            playheadTime = target
        }
    }

    public func jumpToStart() {
        isPlaying = false
        if sourceMode == .live { sourceMode = .timeline }
        playheadTime = activeClip.loopIn ?? 0.0
    }

    public func jumpToEnd() {
        isPlaying = false
        if sourceMode == .live { sourceMode = .timeline }
        playheadTime = activeClip.loopOut ?? activeClip.duration
    }

    public func deleteSelectedKeyframes() {
        guard !selectedKeyframeIDs.isEmpty else { return }
        let ids = selectedKeyframeIDs
        mutateActiveClip(recordUndo: true) { $0.deleteKeyframes(ids: ids) }
        selectedKeyframeIDs.removeAll()
    }

    public var activeClipIndex: Int {
        clips.firstIndex(where: { $0.id == activeClipID }) ?? 0
    }

    public var activeClip: AnimationClip {
        get {
            if let idx = clips.firstIndex(where: { $0.id == activeClipID }) {
                return clips[idx]
            }
            return clips.first ?? AnimationClip(name: "Take 1")
        }
        set {
            if let idx = clips.firstIndex(where: { $0.id == activeClipID }) {
                clips[idx] = newValue
            } else if !clips.isEmpty {
                clips[0] = newValue
                activeClipID = newValue.id
            } else {
                clips = [newValue]
                activeClipID = newValue.id
            }
            clipRevision &+= 1
            onClipsDidChange?()
        }
    }

    public var hasLastRawTake: Bool { !lastRawTakeSamples.isEmpty }

    public func invalidateRawTakeCache() {
        lastRawTakeSamples.removeAll()
        lastRawTakeBaseClip = nil
        simplifySessionBaseClip = nil
        simplifySessionPushedUndo = false
    }

    public func beginSimplifySession() {
        simplifySessionBaseClip = activeClip
        simplifySessionPushedUndo = false
    }

    public func endSimplifySession() {
        simplifySessionBaseClip = nil
        simplifySessionPushedUndo = false
    }

    public func mutateActiveClip(recordUndo: Bool = true, _ mutate: (inout AnimationClip) -> Void) {
        if recordUndo {
            pushUndoSnapshot(activeClip)
            invalidateRawTakeCache()
        }
        var copy = activeClip
        mutate(&copy)
        activeClip = copy
    }

    public func pushUndoSnapshot(_ clip: AnimationClip) {
        undoStack.append(clip)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
        canUndoTimeline = !undoStack.isEmpty
        canRedoTimeline = false
    }

    public func undoTimeline() {
        guard let prev = undoStack.popLast() else { return }
        invalidateRawTakeCache()
        redoStack.append(activeClip)
        activeClip = prev
        canUndoTimeline = !undoStack.isEmpty
        canRedoTimeline = !redoStack.isEmpty
    }

    public func redoTimeline() {
        guard let next = redoStack.popLast() else { return }
        invalidateRawTakeCache()
        undoStack.append(activeClip)
        activeClip = next
        canUndoTimeline = !undoStack.isEmpty
        canRedoTimeline = !redoStack.isEmpty
    }

    // MARK: - Clip Lifecycle

    public func syncFromPersisted(clips savedClips: [AnimationClip]?, activeID: String?) {
        if let saved = savedClips, !saved.isEmpty {
            self.clips = saved
            if let id = activeID, saved.contains(where: { $0.id == id }) {
                self.activeClipID = id
            } else {
                self.activeClipID = saved[0].id
            }
        } else {
            let fresh = AnimationClip(name: "Take 1")
            self.clips = [fresh]
            self.activeClipID = fresh.id
        }
        undoStack.removeAll()
        redoStack.removeAll()
        canUndoTimeline = false
        canRedoTimeline = false
        selectedKeyframeIDs.removeAll()
        lastRawTakeSamples.removeAll()
        showSimplificationBanner = false
    }

    public func createNewClip(name: String? = nil) {
        let clipName = name ?? "Take \(clips.count + 1)"
        let clip = AnimationClip(name: clipName)
        clips.append(clip)
        activeClipID = clip.id
        playheadTime = 0.0
        selectedKeyframeIDs.removeAll()
        lastRawTakeSamples.removeAll()
        showSimplificationBanner = false
        onClipsDidChange?()
    }

    public func duplicateActiveClip() {
        var copy = activeClip
        copy.id = UUID().uuidString
        copy.name = "\(activeClip.name) Copy"
        clips.append(copy)
        activeClipID = copy.id
        onClipsDidChange?()
    }

    public func deleteActiveClip() {
        guard clips.count > 1 else {
            mutateActiveClip(recordUndo: true) { clip in
                clip.scalarTracks.removeAll()
                clip.discreteTracks.removeAll()
            }
            selectedKeyframeIDs.removeAll()
            return
        }
        let idx = activeClipIndex
        clips.remove(at: idx)
        activeClipID = clips[max(0, idx - 1)].id
        playheadTime = 0.0
        selectedKeyframeIDs.removeAll()
        onClipsDidChange?()
    }

    // MARK: - Recording Lifecycle

    public func beginRecording(atMediaTime now: Double, overdub: Bool = false) {
        let clip = activeClip
        recordingBaseClip = clip
        recordingArmedGroups = clip.armedGroupSet
        activeRecordingBuffer.removeAll(keepingCapacity: true)
        let clipEnd = clip.loopOut ?? clip.duration
        let clipStart = clip.loopIn ?? 0.0
        let startT: Double
        if overdub {
            startT = (playheadTime >= clipEnd - 0.08) ? clipStart : playheadTime
        } else {
            startT = 0.0
        }
        recordingStartMediaTime = now - startT
        playheadTime = startT
        lastCapturedSampleTime = -1.0
        sourceMode = overdub ? .overdub : .live
        isRecording = true
        isPlaying = true
        showSimplificationBanner = false
    }

    /// Feeds one live pose sample during active recording (throttled to clip FPS, default 30Hz).
    public func appendRecordedSample(
        mediaTime now: Double,
        pose: PuppetPose,
        trackedFace: Bool,
        trackedLeftArm: Bool,
        trackedRightArm: Bool,
        trackedLegs: Bool
    ) {
        guard isRecording else { return }
        let t = max(0.0, now - recordingStartMediaTime)
        let minStep = (1.0 / max(15.0, activeClip.fps)) * 0.80
        if lastCapturedSampleTime >= 0.0 && (t - lastCapturedSampleTime) < minStep {
            return
        }
        lastCapturedSampleTime = t
        playheadTime = t
        activeRecordingBuffer.append(
            RecordedPoseSample(
                time: t,
                pose: pose,
                trackedFace: trackedFace,
                trackedLeftArm: trackedLeftArm,
                trackedRightArm: trackedRightArm,
                trackedLegs: trackedLegs
            )
        )
    }

    /// Stops recording, runs the 4-stage Glitch Filter + Bezier Simplifier, commits to active clip,
    /// and switches cleanly into `.timeline` editing mode so the user can review & polish immediately!
    @discardableResult
    public func stopRecordingAndSimplify() -> SimplificationStats? {
        guard isRecording else { return nil }
        isRecording = false
        isPlaying = false

        let raw = activeRecordingBuffer
        let base = recordingBaseClip ?? activeClip
        let armed = recordingArmedGroups
        activeRecordingBuffer.removeAll()

        guard !raw.isEmpty else { return nil }

        lastRawTakeSamples = raw
        lastRawTakeArmedGroups = armed
        lastRawTakeBaseClip = base

        pushUndoSnapshot(base)
        let res = KeyframeSimplifier.simplifyTake(
            samples: raw,
            into: base,
            armedGroups: armed,
            options: simplificationOptions
        )
        activeClip = res.clip
        lastSimplificationStats = res.stats
        showSimplificationBanner = true
        sourceMode = .timeline
        stageEditMode = .animate
        playheadTime = raw.first?.time ?? 0.0
        return res.stats
    }

    /// Safely simplifies keyframes using updated slider/preset options:
    /// - If literally zero manual edits have happened since Stop Recording, re-simplifies the fresh take.
    /// - After ANY manual edit (or on loaded/hand-keyed clips), simplifies strictly the CURRENT timeline clip
    ///   in place — never resurrecting deleted keyframes or wiping manual edits!
    @discardableResult
    public func reapplySimplificationToLastTake(
        options: SimplificationOptions,
        onlySelected: Bool = false
    ) -> SimplificationStats? {
        simplificationOptions = options
        if simplifySessionBaseClip == nil {
            simplifySessionBaseClip = activeClip
        }
        if !simplifySessionPushedUndo, let snap = simplifySessionBaseClip {
            pushUndoSnapshot(snap)
            simplifySessionPushedUndo = true
        }
        if !onlySelected, !lastRawTakeSamples.isEmpty, let base = lastRawTakeBaseClip {
            let res = KeyframeSimplifier.simplifyTake(
                samples: lastRawTakeSamples,
                into: base,
                armedGroups: lastRawTakeArmedGroups,
                options: options
            )
            activeClip = res.clip
            lastSimplificationStats = res.stats
            return res.stats
        }
        let sessionBase = simplifySessionBaseClip ?? activeClip
        let keyFilter = (onlySelected && !selectedKeyframeIDs.isEmpty) ? selectedKeyframeIDs : nil
        let res = KeyframeSimplifier.simplifyExistingClip(
            sessionBase,
            options: options,
            onlyKeyIDs: keyFilter
        )
        activeClip = res.clip
        lastSimplificationStats = res.stats
        return res.stats
    }

    /// Runs the spike/glitch remover + curve simplifier directly on the active clip's existing keyframes.
    @discardableResult
    public func deglitchActiveClip(strength: Double = 1.0) -> Int {
        var scrubbed = 0
        mutateActiveClip(recordUndo: true) { clip in
            scrubbed = KeyframeSimplifier.deglitchClip(&clip, strength: strength)
        }
        return scrubbed
    }

    // MARK: - Standalone .puppetanim.json Export / Import

    public func exportActiveClipToFile(characterName: String? = nil) {
        let panel = NSSavePanel()
        panel.title = "Export Animation Clip (.puppetanim.json)"
        let safeName = activeClip.name.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = "\(safeName).puppetanim.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            let pkg = StandaloneAnimationPackage(sourceCharacterName: characterName, clip: activeClip)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(pkg) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    public func importClipFromFile() {
        let panel = NSOpenPanel()
        panel.title = "Import Animation Clip (.puppetanim.json)"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url,
           let data = try? Data(contentsOf: url) {
            if let pkg = try? JSONDecoder().decode(StandaloneAnimationPackage.self, from: data) {
                var imported = pkg.clip
                imported.id = UUID().uuidString
                clips.append(imported)
                activeClipID = imported.id
                playheadTime = 0.0
                sourceMode = .timeline
                onClipsDidChange?()
            } else if var clip = try? JSONDecoder().decode(AnimationClip.self, from: data) {
                clip.id = UUID().uuidString
                clips.append(clip)
                activeClipID = clip.id
                playheadTime = 0.0
                sourceMode = .timeline
                onClipsDidChange?()
            }
        }
    }
}

import { useCallback, useEffect, useRef, useState } from "react";
import type { PuppetPartSlot, PuppetRigState } from "@/lib/puppetModel";
import type {
  CalibrationBaseline,
  SpeechViseme,
  TrackedFrame,
} from "@/lib/trackingTypes";

// ── Core Types (100% .puppet.json & .puppetanim.json compatible with macOS Native) ──

export type TimelineSourceMode = "live" | "timeline" | "overdub";
export type StageEditMode = "rigSetup" | "animate";

export type EasingPreset =
  | "linear"
  | "easeInOut"
  | "easeIn"
  | "easeOut"
  | "hold"
  | "bezier";

export type TangentMode = "auto" | "aligned" | "broken";

export interface CubicBezierHandles {
  x1: number;
  y1: number;
  x2: number;
  y2: number;
  absoluteValueTangents?: boolean;
}

export interface ScalarKeyframe {
  id: string;
  time: number;
  value: number;
  easing: EasingPreset;
  handles?: CubicBezierHandles;
  tangentMode?: TangentMode;
}

export interface DiscreteKeyframe {
  id: string;
  time: number;
  value: string;
}

export type AnimationGroupID =
  | "bodyRoot"
  | "headFace"
  | "leftArm"
  | "rightArm"
  | "leftLeg"
  | "rightLeg";

export interface AnimationGroupMeta {
  id: AnimationGroupID;
  title: string;
  accentHex: string;
}

export interface AnimationSubTrack {
  id: string;
  group: AnimationGroupID;
  title: string;
  isPrimaryControl: boolean;
  associatedSlot?: PuppetPartSlot;
  channelIDs: string[];
}

export interface AnimationChannelSpec {
  id: string;
  label: string;
  group: AnimationGroupID;
  subTrackID: string;
  isDiscrete: boolean;
  isAngle: boolean;
  isBlinkPeakProtected: boolean;
  defaultValue: number;
  defaultDiscreteValue: string;
  simplifyEpsilon: number;
  glitchJumpThreshold: number;
  coupledPartnerID?: string;
  colorHex: string;
}

export interface AnimationClip {
  id: string;
  name: string;
  fps: number;
  duration: number;
  loop: boolean;
  loopIn?: number;
  loopOut?: number;
  scalarTracks: Record<string, ScalarKeyframe[]>;
  discreteTracks: Record<string, DiscreteKeyframe[]>;
  applyIdleMotionDuringPlayback?: boolean;
  applyAutoBlinkDuringPlayback?: boolean;
  mutedGroups?: string[];
  soloGroups?: string[];
  armedGroups?: string[];
}

export interface AnimationClipPackage {
  formatVersion: number;
  clip: AnimationClip;
}

export interface ArmPose {
  isActive: boolean;
  ikX: number;
  ikY: number;
  elbowPole: number;
  wristAngle: number;
  depthScale: number;
  palmFlip: number;
  fingerCurl: number;
  gesture?: string;
}

export interface LegPose {
  isActive: boolean;
  ikX: number;
  ikY: number;
  kneePole: number;
  footTilt: number;
}

export interface PuppetPose {
  rootX: number;
  rootY: number;
  rootScale: number;
  torsoRoll: number;
  bodyTurn: number;
  tailSway: number;

  headPresent: boolean;
  headX: number;
  headY: number;
  headRoll: number;
  headYaw: number;
  headPitch: number;

  blinkL: number;
  blinkR: number;
  browRaise: number;
  browFurrow: number;
  mouthOpen: number;
  mouthSmile: number;
  mouthPucker: number;
  viseme: SpeechViseme;

  leftArm: ArmPose;
  rightArm: ArmPose;
  leftLeg: LegPose;
  rightLeg: LegPose;

  partFkRotDeg: Partial<Record<PuppetPartSlot, number>>;
  partOffsetX: Partial<Record<PuppetPartSlot, number>>;
  partOffsetY: Partial<Record<PuppetPartSlot, number>>;

  applyIdleMotion: boolean;
  applyAutoBlink: boolean;
}

export interface ExtractedPoseResult {
  pose: PuppetPose;
  trackedFace: boolean;
  trackedLeftArm: boolean;
  trackedRightArm: boolean;
  trackedLegs: boolean;
}

export interface RawTakeSample {
  time: number;
  pose: PuppetPose;
  trackedFace: boolean;
  trackedLeftArm: boolean;
  trackedRightArm: boolean;
  trackedLegs: boolean;
  /** True when user explicitly dragged the character on stage to record root.x / root.y */
  trackedStageDragRoot?: boolean;
}

export type SimplifyPreset = "extremes" | "minimal" | "balanced" | "detailed" | "raw";

// ── Channel Constants & 3-Tier Collapsible Limb Registry ──

export const CH = {
  rootX: "root.x",
  rootY: "root.y",
  rootScale: "root.scale",
  torsoRoll: "torso.roll",
  bodyTurn: "torso.bodyTurn",
  torsoOffX: "torso.offsetX",
  torsoOffY: "torso.offsetY",
  torsoFkRot: "torso.fkRot",
  pelvisOffX: "pelvis.offsetX",
  pelvisOffY: "pelvis.offsetY",
  pelvisFkRot: "pelvis.fkRot",
  tailSway: "tail.swayRot",
  tailOffX: "tail.offsetX",
  tailOffY: "tail.offsetY",

  headX: "head.x",
  headY: "head.y",
  headRoll: "head.roll",
  headYaw: "head.yaw",
  headPitch: "head.pitch",
  headOffX: "head.offsetX",
  headOffY: "head.offsetY",
  headFkRot: "head.fkRot",
  blinkL: "face.blinkL",
  blinkR: "face.blinkR",
  browRaise: "face.browRaise",
  browFurrow: "face.browFurrow",
  mouthOpen: "face.mouthOpen",
  mouthSmile: "face.mouthSmile",
  mouthPucker: "face.mouthPucker",
  viseme: "face.viseme",

  armLIkX: "armL.ikX",
  armLIkY: "armL.ikY",
  armLElbowPole: "armL.elbowPole",
  armLWristRot: "armL.wristRot",
  armLDepthScale: "armL.depthScale",
  armLPalmFlip: "armL.palmFlip",
  armLFingerCurl: "armL.fingerCurl",
  armLGesture: "armL.gesture",
  lUpperArmFkRot: "leftUpperArm.fkRot",
  lUpperArmOffX: "leftUpperArm.offsetX",
  lUpperArmOffY: "leftUpperArm.offsetY",
  lForearmFkRot: "leftForearm.fkRot",
  lForearmOffX: "leftForearm.offsetX",
  lForearmOffY: "leftForearm.offsetY",
  lHandFkRot: "leftHand.fkRot",
  lHandOffX: "leftHand.offsetX",
  lHandOffY: "leftHand.offsetY",

  armRIkX: "armR.ikX",
  armRIkY: "armR.ikY",
  armRElbowPole: "armR.elbowPole",
  armRWristRot: "armR.wristRot",
  armRDepthScale: "armR.depthScale",
  armRPalmFlip: "armR.palmFlip",
  armRFingerCurl: "armR.fingerCurl",
  armRGesture: "armR.gesture",
  rUpperArmFkRot: "rightUpperArm.fkRot",
  rUpperArmOffX: "rightUpperArm.offsetX",
  rUpperArmOffY: "rightUpperArm.offsetY",
  rForearmFkRot: "rightForearm.fkRot",
  rForearmOffX: "rightForearm.offsetX",
  rForearmOffY: "rightForearm.offsetY",
  rHandFkRot: "rightHand.fkRot",
  rHandOffX: "rightHand.offsetX",
  rHandOffY: "rightHand.offsetY",

  legLIkX: "legL.ikX",
  legLIkY: "legL.ikY",
  legLKneePole: "legL.kneePole",
  legLFootTilt: "legL.footTilt",
  lThighFkRot: "leftThigh.fkRot",
  lThighOffX: "leftThigh.offsetX",
  lThighOffY: "leftThigh.offsetY",
  lShinFkRot: "leftShin.fkRot",
  lShinOffX: "leftShin.offsetX",
  lShinOffY: "leftShin.offsetY",
  lFootFkRot: "leftFoot.fkRot",
  lFootOffX: "leftFoot.offsetX",
  lFootOffY: "leftFoot.offsetY",

  legRIkX: "legR.ikX",
  legRIkY: "legR.ikY",
  legRKneePole: "legR.kneePole",
  legRFootTilt: "legR.footTilt",
  rThighFkRot: "rightThigh.fkRot",
  rThighOffX: "rightThigh.offsetX",
  rThighOffY: "rightThigh.offsetY",
  rShinFkRot: "rightShin.fkRot",
  rShinOffX: "rightShin.offsetX",
  rShinOffY: "rightShin.offsetY",
  rFootFkRot: "rightFoot.fkRot",
  rFootOffX: "rightFoot.offsetX",
  rFootOffY: "rightFoot.offsetY",
} as const;

export const ANIMATION_GROUPS: AnimationGroupMeta[] = [
  { id: "bodyRoot", title: "Body & Root", accentHex: "#f59e0b" },
  { id: "headFace", title: "Head & Face", accentHex: "#38bdf8" },
  { id: "leftArm", title: "Left Arm", accentHex: "#34d399" },
  { id: "rightArm", title: "Right Arm", accentHex: "#a78bfa" },
  { id: "leftLeg", title: "Left Leg", accentHex: "#fb923c" },
  { id: "rightLeg", title: "Right Leg", accentHex: "#f472b6" },
];

export const ALL_GROUP_IDS: AnimationGroupID[] = ANIMATION_GROUPS.map((g) => g.id);

export const ANIMATION_SUBTRACKS: AnimationSubTrack[] = [
  // Body & Root
  {
    id: "bodyRoot.main",
    group: "bodyRoot",
    title: "Root & Torso Lean",
    isPrimaryControl: true,
    associatedSlot: "torso",
    channelIDs: [CH.rootX, CH.rootY, CH.rootScale, CH.torsoRoll, CH.bodyTurn],
  },
  {
    id: "bodyRoot.torso",
    group: "bodyRoot",
    title: "Torso (Fine-Tune)",
    isPrimaryControl: false,
    associatedSlot: "torso",
    channelIDs: [CH.torsoFkRot, CH.torsoOffX, CH.torsoOffY],
  },
  {
    id: "bodyRoot.pelvis",
    group: "bodyRoot",
    title: "Pelvis (Fine-Tune)",
    isPrimaryControl: false,
    associatedSlot: "pelvis",
    channelIDs: [CH.pelvisFkRot, CH.pelvisOffX, CH.pelvisOffY],
  },
  {
    id: "bodyRoot.tail",
    group: "bodyRoot",
    title: "Tail",
    isPrimaryControl: false,
    associatedSlot: "tail",
    channelIDs: [CH.tailSway, CH.tailOffX, CH.tailOffY],
  },

  // Head & Face
  {
    id: "headFace.head",
    group: "headFace",
    title: "Head Motion",
    isPrimaryControl: true,
    associatedSlot: "head",
    channelIDs: [
      CH.headX,
      CH.headY,
      CH.headRoll,
      CH.headYaw,
      CH.headPitch,
      CH.headFkRot,
      CH.headOffX,
      CH.headOffY,
    ],
  },
  {
    id: "headFace.eyes",
    group: "headFace",
    title: "Eyes (Blinks / Winks)",
    isPrimaryControl: false,
    associatedSlot: "eyesOpen",
    channelIDs: [CH.blinkL, CH.blinkR],
  },
  {
    id: "headFace.brows",
    group: "headFace",
    title: "Eyebrows",
    isPrimaryControl: false,
    associatedSlot: "browsOverlay",
    channelIDs: [CH.browRaise, CH.browFurrow],
  },
  {
    id: "headFace.mouth",
    group: "headFace",
    title: "Mouth & Speech",
    isPrimaryControl: false,
    associatedSlot: "mouthNeutral",
    channelIDs: [CH.viseme, CH.mouthOpen, CH.mouthSmile, CH.mouthPucker],
  },

  // Left Arm
  {
    id: "leftArm.ik",
    group: "leftArm",
    title: "L Hand IK (Main)",
    isPrimaryControl: true,
    associatedSlot: "leftHand",
    channelIDs: [
      CH.armLIkX,
      CH.armLIkY,
      CH.armLElbowPole,
      CH.armLWristRot,
      CH.armLPalmFlip,
      CH.armLDepthScale,
      CH.armLGesture,
    ],
  },
  {
    id: "leftArm.upper",
    group: "leftArm",
    title: "L Upper Arm",
    isPrimaryControl: false,
    associatedSlot: "leftUpperArm",
    channelIDs: [CH.lUpperArmFkRot, CH.lUpperArmOffX, CH.lUpperArmOffY],
  },
  {
    id: "leftArm.forearm",
    group: "leftArm",
    title: "L Forearm",
    isPrimaryControl: false,
    associatedSlot: "leftForearm",
    channelIDs: [CH.lForearmFkRot, CH.lForearmOffX, CH.lForearmOffY],
  },
  {
    id: "leftArm.hand",
    group: "leftArm",
    title: "L Hand",
    isPrimaryControl: false,
    associatedSlot: "leftHand",
    channelIDs: [CH.lHandFkRot, CH.lHandOffX, CH.lHandOffY, CH.armLFingerCurl],
  },

  // Right Arm
  {
    id: "rightArm.ik",
    group: "rightArm",
    title: "R Hand IK (Main)",
    isPrimaryControl: true,
    associatedSlot: "rightHand",
    channelIDs: [
      CH.armRIkX,
      CH.armRIkY,
      CH.armRElbowPole,
      CH.armRWristRot,
      CH.armRPalmFlip,
      CH.armRDepthScale,
      CH.armRGesture,
    ],
  },
  {
    id: "rightArm.upper",
    group: "rightArm",
    title: "R Upper Arm",
    isPrimaryControl: false,
    associatedSlot: "rightUpperArm",
    channelIDs: [CH.rUpperArmFkRot, CH.rUpperArmOffX, CH.rUpperArmOffY],
  },
  {
    id: "rightArm.forearm",
    group: "rightArm",
    title: "R Forearm",
    isPrimaryControl: false,
    associatedSlot: "rightForearm",
    channelIDs: [CH.rForearmFkRot, CH.rForearmOffX, CH.rForearmOffY],
  },
  {
    id: "rightArm.hand",
    group: "rightArm",
    title: "R Hand",
    isPrimaryControl: false,
    associatedSlot: "rightHand",
    channelIDs: [CH.rHandFkRot, CH.rHandOffX, CH.rHandOffY, CH.armRFingerCurl],
  },

  // Left Leg
  {
    id: "leftLeg.ik",
    group: "leftLeg",
    title: "L Foot IK (Main)",
    isPrimaryControl: true,
    associatedSlot: "leftFoot",
    channelIDs: [CH.legLIkX, CH.legLIkY, CH.legLKneePole, CH.legLFootTilt],
  },
  {
    id: "leftLeg.thigh",
    group: "leftLeg",
    title: "L Thigh",
    isPrimaryControl: false,
    associatedSlot: "leftThigh",
    channelIDs: [CH.lThighFkRot, CH.lThighOffX, CH.lThighOffY],
  },
  {
    id: "leftLeg.shin",
    group: "leftLeg",
    title: "L Shin",
    isPrimaryControl: false,
    associatedSlot: "leftShin",
    channelIDs: [CH.lShinFkRot, CH.lShinOffX, CH.lShinOffY],
  },
  {
    id: "leftLeg.foot",
    group: "leftLeg",
    title: "L Foot",
    isPrimaryControl: false,
    associatedSlot: "leftFoot",
    channelIDs: [CH.lFootFkRot, CH.lFootOffX, CH.lFootOffY],
  },

  // Right Leg
  {
    id: "rightLeg.ik",
    group: "rightLeg",
    title: "R Foot IK (Main)",
    isPrimaryControl: true,
    associatedSlot: "rightFoot",
    channelIDs: [CH.legRIkX, CH.legRIkY, CH.legRKneePole, CH.legRFootTilt],
  },
  {
    id: "rightLeg.thigh",
    group: "rightLeg",
    title: "R Thigh",
    isPrimaryControl: false,
    associatedSlot: "rightThigh",
    channelIDs: [CH.rThighFkRot, CH.rThighOffX, CH.rThighOffY],
  },
  {
    id: "rightLeg.shin",
    group: "rightLeg",
    title: "R Shin",
    isPrimaryControl: false,
    associatedSlot: "rightShin",
    channelIDs: [CH.rShinFkRot, CH.rShinOffX, CH.rShinOffY],
  },
  {
    id: "rightLeg.foot",
    group: "rightLeg",
    title: "R Foot",
    isPrimaryControl: false,
    associatedSlot: "rightFoot",
    channelIDs: [CH.rFootFkRot, CH.rFootOffX, CH.rFootOffY],
  },
];

function chSpec(
  id: string,
  label: string,
  group: AnimationGroupID,
  subTrackID: string,
  opts: Partial<AnimationChannelSpec> = {},
): AnimationChannelSpec {
  return {
    id,
    label,
    group,
    subTrackID,
    isDiscrete: false,
    isAngle: false,
    isBlinkPeakProtected: false,
    defaultValue: 0,
    defaultDiscreteValue: "",
    simplifyEpsilon: 0.025,
    glitchJumpThreshold: 0.45,
    colorHex: "#a78bfa",
    ...opts,
  };
}

const restLeftWrist = Math.atan2(0.9, -0.08) + Math.PI * 0.5;
const restRightWrist = Math.atan2(0.9, 0.08) + Math.PI * 0.5;

export const ANIMATION_CHANNELS: AnimationChannelSpec[] = [
  // Body & Root
  chSpec(CH.rootX, "Root X", "bodyRoot", "bodyRoot.main", { simplifyEpsilon: 0.022, glitchJumpThreshold: 4.0, colorHex: "#f59e0b" }),
  chSpec(CH.rootY, "Root Y", "bodyRoot", "bodyRoot.main", { simplifyEpsilon: 0.022, glitchJumpThreshold: 4.0, colorHex: "#fbbf24" }),
  chSpec(CH.rootScale, "Root Scale", "bodyRoot", "bodyRoot.main", { defaultValue: 1, simplifyEpsilon: 0.025, colorHex: "#fcd34d" }),
  chSpec(CH.torsoRoll, "Torso Roll", "bodyRoot", "bodyRoot.main", { isAngle: true, simplifyEpsilon: 0.025, colorHex: "#f97316" }),
  chSpec(CH.bodyTurn, "Body Turn", "bodyRoot", "bodyRoot.main", { simplifyEpsilon: 0.03, colorHex: "#fb923c" }),
  chSpec(CH.torsoFkRot, "Torso Rot°", "bodyRoot", "bodyRoot.torso", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#f59e0b" }),
  chSpec(CH.torsoOffX, "Torso X", "bodyRoot", "bodyRoot.torso", { simplifyEpsilon: 0.02, colorHex: "#fbbf24" }),
  chSpec(CH.torsoOffY, "Torso Y", "bodyRoot", "bodyRoot.torso", { simplifyEpsilon: 0.02, colorHex: "#fcd34d" }),
  chSpec(CH.pelvisFkRot, "Pelvis Rot°", "bodyRoot", "bodyRoot.pelvis", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#f59e0b" }),
  chSpec(CH.pelvisOffX, "Pelvis X", "bodyRoot", "bodyRoot.pelvis", { simplifyEpsilon: 0.02, colorHex: "#fbbf24" }),
  chSpec(CH.pelvisOffY, "Pelvis Y", "bodyRoot", "bodyRoot.pelvis", { simplifyEpsilon: 0.02, colorHex: "#fcd34d" }),
  chSpec(CH.tailSway, "Tail Sway", "bodyRoot", "bodyRoot.tail", { isAngle: true, simplifyEpsilon: 0.03, colorHex: "#f59e0b" }),
  chSpec(CH.tailOffX, "Tail X", "bodyRoot", "bodyRoot.tail", { simplifyEpsilon: 0.02, colorHex: "#fbbf24" }),
  chSpec(CH.tailOffY, "Tail Y", "bodyRoot", "bodyRoot.tail", { simplifyEpsilon: 0.02, colorHex: "#fcd34d" }),

  // Head & Face
  chSpec(CH.headX, "Head X", "headFace", "headFace.head", { simplifyEpsilon: 0.022, colorHex: "#38bdf8" }),
  chSpec(CH.headY, "Head Y", "headFace", "headFace.head", { simplifyEpsilon: 0.022, colorHex: "#7dd3fc" }),
  chSpec(CH.headRoll, "Head Roll", "headFace", "headFace.head", { isAngle: true, simplifyEpsilon: 0.028, colorHex: "#0ea5e9" }),
  chSpec(CH.headYaw, "Head Yaw", "headFace", "headFace.head", { simplifyEpsilon: 0.032, colorHex: "#22d3ee" }),
  chSpec(CH.headPitch, "Head Pitch", "headFace", "headFace.head", { simplifyEpsilon: 0.032, colorHex: "#06b6d4" }),
  chSpec(CH.headFkRot, "Head Rot°", "headFace", "headFace.head", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#38bdf8" }),
  chSpec(CH.headOffX, "Head Off X", "headFace", "headFace.head", { simplifyEpsilon: 0.02, colorHex: "#7dd3fc" }),
  chSpec(CH.headOffY, "Head Off Y", "headFace", "headFace.head", { simplifyEpsilon: 0.02, colorHex: "#bae6fd" }),
  chSpec(CH.blinkL, "L Blink", "headFace", "headFace.eyes", { isBlinkPeakProtected: true, simplifyEpsilon: 0.05, glitchJumpThreshold: 1.2, colorHex: "#22d3ee" }),
  chSpec(CH.blinkR, "R Blink", "headFace", "headFace.eyes", { isBlinkPeakProtected: true, simplifyEpsilon: 0.05, glitchJumpThreshold: 1.2, colorHex: "#67e8f9" }),
  chSpec(CH.browRaise, "Brow Raise", "headFace", "headFace.brows", { simplifyEpsilon: 0.04, colorHex: "#38bdf8" }),
  chSpec(CH.browFurrow, "Brow Furrow", "headFace", "headFace.brows", { simplifyEpsilon: 0.04, colorHex: "#0ea5e9" }),
  chSpec(CH.mouthOpen, "Mouth Open", "headFace", "headFace.mouth", { simplifyEpsilon: 0.04, colorHex: "#f59e0b" }),
  chSpec(CH.mouthSmile, "Mouth Smile", "headFace", "headFace.mouth", { simplifyEpsilon: 0.04, colorHex: "#34d399" }),
  chSpec(CH.mouthPucker, "Mouth Pucker", "headFace", "headFace.mouth", { simplifyEpsilon: 0.04, colorHex: "#f472b6" }),
  chSpec(CH.viseme, "Viseme", "headFace", "headFace.mouth", { isDiscrete: true, defaultDiscreteValue: "Neutral (M/B/P)", colorHex: "#fbbf24" }),

  // Left Arm
  chSpec(CH.armLIkX, "L Hand IK X", "leftArm", "leftArm.ik", { defaultValue: -0.08, simplifyEpsilon: 0.028, glitchJumpThreshold: 0.55, coupledPartnerID: CH.armLIkY, colorHex: "#34d399" }),
  chSpec(CH.armLIkY, "L Hand IK Y", "leftArm", "leftArm.ik", { defaultValue: 0.9, simplifyEpsilon: 0.028, glitchJumpThreshold: 0.55, coupledPartnerID: CH.armLIkX, colorHex: "#6ee7b7" }),
  chSpec(CH.armLElbowPole, "L Elbow Pole", "leftArm", "leftArm.ik", { defaultValue: 1, simplifyEpsilon: 0.25, colorHex: "#10b981" }),
  chSpec(CH.armLWristRot, "L Wrist Rot", "leftArm", "leftArm.ik", { isAngle: true, defaultValue: restLeftWrist, simplifyEpsilon: 0.075, glitchJumpThreshold: 1.4, colorHex: "#2dd4bf" }),
  chSpec(CH.armLDepthScale, "L Depth Scale", "leftArm", "leftArm.ik", { defaultValue: 1, simplifyEpsilon: 0.035, colorHex: "#a7f3d0" }),
  chSpec(CH.armLPalmFlip, "L Palm/Back", "leftArm", "leftArm.ik", { isDiscrete: true, defaultDiscreteValue: "palm", colorHex: "#34d399" }),
  chSpec(CH.armLFingerCurl, "L Finger Curl", "leftArm", "leftArm.hand", { simplifyEpsilon: 0.06, colorHex: "#10b981" }),
  chSpec(CH.armLGesture, "L Gesture", "leftArm", "leftArm.ik", { isDiscrete: true, defaultDiscreteValue: "", colorHex: "#6ee7b7" }),
  chSpec(CH.lUpperArmFkRot, "L Upper Rot°", "leftArm", "leftArm.upper", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#34d399" }),
  chSpec(CH.lUpperArmOffX, "L Upper X", "leftArm", "leftArm.upper", { simplifyEpsilon: 0.02, colorHex: "#6ee7b7" }),
  chSpec(CH.lUpperArmOffY, "L Upper Y", "leftArm", "leftArm.upper", { simplifyEpsilon: 0.02, colorHex: "#a7f3d0" }),
  chSpec(CH.lForearmFkRot, "L Forearm Rot°", "leftArm", "leftArm.forearm", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#34d399" }),
  chSpec(CH.lForearmOffX, "L Forearm X", "leftArm", "leftArm.forearm", { simplifyEpsilon: 0.02, colorHex: "#6ee7b7" }),
  chSpec(CH.lForearmOffY, "L Forearm Y", "leftArm", "leftArm.forearm", { simplifyEpsilon: 0.02, colorHex: "#a7f3d0" }),
  chSpec(CH.lHandFkRot, "L Hand Rot°", "leftArm", "leftArm.hand", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#34d399" }),
  chSpec(CH.lHandOffX, "L Hand X", "leftArm", "leftArm.hand", { simplifyEpsilon: 0.02, colorHex: "#6ee7b7" }),
  chSpec(CH.lHandOffY, "L Hand Y", "leftArm", "leftArm.hand", { simplifyEpsilon: 0.02, colorHex: "#a7f3d0" }),

  // Right Arm
  chSpec(CH.armRIkX, "R Hand IK X", "rightArm", "rightArm.ik", { defaultValue: 0.08, simplifyEpsilon: 0.028, glitchJumpThreshold: 0.55, coupledPartnerID: CH.armRIkY, colorHex: "#a78bfa" }),
  chSpec(CH.armRIkY, "R Hand IK Y", "rightArm", "rightArm.ik", { defaultValue: 0.9, simplifyEpsilon: 0.028, glitchJumpThreshold: 0.55, coupledPartnerID: CH.armRIkX, colorHex: "#c4b5fd" }),
  chSpec(CH.armRElbowPole, "R Elbow Pole", "rightArm", "rightArm.ik", { defaultValue: 1, simplifyEpsilon: 0.25, colorHex: "#8b5cf6" }),
  chSpec(CH.armRWristRot, "R Wrist Rot", "rightArm", "rightArm.ik", { isAngle: true, defaultValue: restRightWrist, simplifyEpsilon: 0.075, glitchJumpThreshold: 1.4, colorHex: "#c084fc" }),
  chSpec(CH.armRDepthScale, "R Depth Scale", "rightArm", "rightArm.ik", { defaultValue: 1, simplifyEpsilon: 0.035, colorHex: "#ddd6fe" }),
  chSpec(CH.armRPalmFlip, "R Palm/Back", "rightArm", "rightArm.ik", { isDiscrete: true, defaultDiscreteValue: "palm", colorHex: "#a78bfa" }),
  chSpec(CH.armRFingerCurl, "R Finger Curl", "rightArm", "rightArm.hand", { simplifyEpsilon: 0.06, colorHex: "#8b5cf6" }),
  chSpec(CH.armRGesture, "R Gesture", "rightArm", "rightArm.ik", { isDiscrete: true, defaultDiscreteValue: "", colorHex: "#c4b5fd" }),
  chSpec(CH.rUpperArmFkRot, "R Upper Rot°", "rightArm", "rightArm.upper", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#a78bfa" }),
  chSpec(CH.rUpperArmOffX, "R Upper X", "rightArm", "rightArm.upper", { simplifyEpsilon: 0.02, colorHex: "#c4b5fd" }),
  chSpec(CH.rUpperArmOffY, "R Upper Y", "rightArm", "rightArm.upper", { simplifyEpsilon: 0.02, colorHex: "#ddd6fe" }),
  chSpec(CH.rForearmFkRot, "R Forearm Rot°", "rightArm", "rightArm.forearm", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#a78bfa" }),
  chSpec(CH.rForearmOffX, "R Forearm X", "rightArm", "rightArm.forearm", { simplifyEpsilon: 0.02, colorHex: "#c4b5fd" }),
  chSpec(CH.rForearmOffY, "R Forearm Y", "rightArm", "rightArm.forearm", { simplifyEpsilon: 0.02, colorHex: "#ddd6fe" }),
  chSpec(CH.rHandFkRot, "R Hand Rot°", "rightArm", "rightArm.hand", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#a78bfa" }),
  chSpec(CH.rHandOffX, "R Hand X", "rightArm", "rightArm.hand", { simplifyEpsilon: 0.02, colorHex: "#c4b5fd" }),
  chSpec(CH.rHandOffY, "R Hand Y", "rightArm", "rightArm.hand", { simplifyEpsilon: 0.02, colorHex: "#ddd6fe" }),

  // Left Leg
  chSpec(CH.legLIkX, "L Foot IK X", "leftLeg", "leftLeg.ik", { defaultValue: 0, simplifyEpsilon: 0.025, glitchJumpThreshold: 0.5, coupledPartnerID: CH.legLIkY, colorHex: "#fb923c" }),
  chSpec(CH.legLIkY, "L Foot IK Y", "leftLeg", "leftLeg.ik", { defaultValue: 0, simplifyEpsilon: 0.025, glitchJumpThreshold: 0.5, coupledPartnerID: CH.legLIkX, colorHex: "#fdba74" }),
  chSpec(CH.legLKneePole, "L Knee Pole", "leftLeg", "leftLeg.ik", { defaultValue: 1, simplifyEpsilon: 0.25, colorHex: "#f97316" }),
  chSpec(CH.legLFootTilt, "L Foot Tilt", "leftLeg", "leftLeg.ik", { isAngle: true, simplifyEpsilon: 0.04, colorHex: "#fed7aa" }),
  chSpec(CH.lThighFkRot, "L Thigh Rot°", "leftLeg", "leftLeg.thigh", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#fb923c" }),
  chSpec(CH.lThighOffX, "L Thigh X", "leftLeg", "leftLeg.thigh", { simplifyEpsilon: 0.02, colorHex: "#fdba74" }),
  chSpec(CH.lThighOffY, "L Thigh Y", "leftLeg", "leftLeg.thigh", { simplifyEpsilon: 0.02, colorHex: "#fed7aa" }),
  chSpec(CH.lShinFkRot, "L Shin Rot°", "leftLeg", "leftLeg.shin", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#fb923c" }),
  chSpec(CH.lShinOffX, "L Shin X", "leftLeg", "leftLeg.shin", { simplifyEpsilon: 0.02, colorHex: "#fdba74" }),
  chSpec(CH.lShinOffY, "L Shin Y", "leftLeg", "leftLeg.shin", { simplifyEpsilon: 0.02, colorHex: "#fed7aa" }),
  chSpec(CH.lFootFkRot, "L Foot Rot°", "leftLeg", "leftLeg.foot", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#fb923c" }),
  chSpec(CH.lFootOffX, "L Foot X", "leftLeg", "leftLeg.foot", { simplifyEpsilon: 0.02, colorHex: "#fdba74" }),
  chSpec(CH.lFootOffY, "L Foot Y", "leftLeg", "leftLeg.foot", { simplifyEpsilon: 0.02, colorHex: "#fed7aa" }),

  // Right Leg
  chSpec(CH.legRIkX, "R Foot IK X", "rightLeg", "rightLeg.ik", { defaultValue: 0, simplifyEpsilon: 0.025, glitchJumpThreshold: 0.5, coupledPartnerID: CH.legRIkY, colorHex: "#f472b6" }),
  chSpec(CH.legRIkY, "R Foot IK Y", "rightLeg", "rightLeg.ik", { defaultValue: 0, simplifyEpsilon: 0.025, glitchJumpThreshold: 0.5, coupledPartnerID: CH.legRIkX, colorHex: "#f9a8d4" }),
  chSpec(CH.legRKneePole, "R Knee Pole", "rightLeg", "rightLeg.ik", { defaultValue: 1, simplifyEpsilon: 0.25, colorHex: "#ec4899" }),
  chSpec(CH.legRFootTilt, "R Foot Tilt", "rightLeg", "rightLeg.ik", { isAngle: true, simplifyEpsilon: 0.04, colorHex: "#fbcfe8" }),
  chSpec(CH.rThighFkRot, "R Thigh Rot°", "rightLeg", "rightLeg.thigh", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#f472b6" }),
  chSpec(CH.rThighOffX, "R Thigh X", "rightLeg", "rightLeg.thigh", { simplifyEpsilon: 0.02, colorHex: "#f9a8d4" }),
  chSpec(CH.rThighOffY, "R Thigh Y", "rightLeg", "rightLeg.thigh", { simplifyEpsilon: 0.02, colorHex: "#fbcfe8" }),
  chSpec(CH.rShinFkRot, "R Shin Rot°", "rightLeg", "rightLeg.shin", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#f472b6" }),
  chSpec(CH.rShinOffX, "R Shin X", "rightLeg", "rightLeg.shin", { simplifyEpsilon: 0.02, colorHex: "#f9a8d4" }),
  chSpec(CH.rShinOffY, "R Shin Y", "rightLeg", "rightLeg.shin", { simplifyEpsilon: 0.02, colorHex: "#fbcfe8" }),
  chSpec(CH.rFootFkRot, "R Foot Rot°", "rightLeg", "rightLeg.foot", { simplifyEpsilon: 1.5, glitchJumpThreshold: 35, colorHex: "#f472b6" }),
  chSpec(CH.rFootOffX, "R Foot X", "rightLeg", "rightLeg.foot", { simplifyEpsilon: 0.02, colorHex: "#f9a8d4" }),
  chSpec(CH.rFootOffY, "R Foot Y", "rightLeg", "rightLeg.foot", { simplifyEpsilon: 0.02, colorHex: "#fbcfe8" }),
];

export const CHANNEL_BY_ID: Record<string, AnimationChannelSpec> = Object.fromEntries(
  ANIMATION_CHANNELS.map((c) => [c.id, c]),
);

export const SUBTRACKS_BY_GROUP: Record<AnimationGroupID, AnimationSubTrack[]> = {
  bodyRoot: ANIMATION_SUBTRACKS.filter((s) => s.group === "bodyRoot"),
  headFace: ANIMATION_SUBTRACKS.filter((s) => s.group === "headFace"),
  leftArm: ANIMATION_SUBTRACKS.filter((s) => s.group === "leftArm"),
  rightArm: ANIMATION_SUBTRACKS.filter((s) => s.group === "rightArm"),
  leftLeg: ANIMATION_SUBTRACKS.filter((s) => s.group === "leftLeg"),
  rightLeg: ANIMATION_SUBTRACKS.filter((s) => s.group === "rightLeg"),
};

export function channelIDsForGroup(group: AnimationGroupID): string[] {
  return SUBTRACKS_BY_GROUP[group].flatMap((s) => s.channelIDs);
}

// Map between macOS Native viseme strings and Electron SpeechViseme strings
const NATIVE_TO_ELECTRON_VISEME: Record<string, SpeechViseme> = {
  "Neutral (M/B/P)": "neutral",
  "Ah (Open)": "ah",
  "Oh / Ooo (Round)": "oh",
  "Smile / Ee (Wide)": "smile",
  "Wide Open (Shout)": "wide",
  neutral: "neutral",
  ah: "ah",
  oh: "oh",
  smile: "smile",
  wide: "wide",
};

const ELECTRON_TO_NATIVE_VISEME: Record<SpeechViseme, string> = {
  neutral: "Neutral (M/B/P)",
  ah: "Ah (Open)",
  oh: "Oh / Ooo (Round)",
  smile: "Smile / Ee (Wide)",
  wide: "Wide Open (Shout)",
};

export function parseVisemeString(v: string): SpeechViseme {
  return NATIVE_TO_ELECTRON_VISEME[v] ?? "neutral";
}

export function serializeViseme(v: SpeechViseme): string {
  return ELECTRON_TO_NATIVE_VISEME[v] ?? "Neutral (M/B/P)";
}

export function createNeutralArmPose(isLeft: boolean): ArmPose {
  return {
    isActive: false,
    ikX: isLeft ? -0.08 : 0.08,
    ikY: 0.9,
    elbowPole: 1,
    wristAngle: isLeft ? restLeftWrist : restRightWrist,
    depthScale: 1,
    palmFlip: 1,
    fingerCurl: 0,
  };
}

export function createNeutralLegPose(): LegPose {
  return {
    isActive: false,
    ikX: 0,
    ikY: 0,
    kneePole: 1,
    footTilt: 0,
  };
}

export function createNeutralPose(): PuppetPose {
  return {
    rootX: 0,
    rootY: 0,
    rootScale: 1,
    torsoRoll: 0,
    bodyTurn: 0,
    tailSway: 0,

    headPresent: false,
    headX: 0,
    headY: 0,
    headRoll: 0,
    headYaw: 0,
    headPitch: 0,

    blinkL: 0,
    blinkR: 0,
    browRaise: 0,
    browFurrow: 0,
    mouthOpen: 0,
    mouthSmile: 0,
    mouthPucker: 0,
    viseme: "neutral",

    leftArm: createNeutralArmPose(true),
    rightArm: createNeutralArmPose(false),
    leftLeg: createNeutralLegPose(),
    rightLeg: createNeutralLegPose(),

    partFkRotDeg: {},
    partOffsetX: {},
    partOffsetY: {},

    applyIdleMotion: false,
    applyAutoBlink: false,
  };
}

export function createDefaultClip(name = "Take 1"): AnimationClip {
  return {
    id: crypto.randomUUID(),
    name,
    fps: 30,
    duration: 6.0,
    loop: true,
    scalarTracks: {},
    discreteTracks: {},
    applyIdleMotionDuringPlayback: false,
    applyAutoBlinkDuringPlayback: false,
  };
}

// ── Math & Curve Evaluator (Cubic Bézier + Fritsch-Carlson Monotonic Hermite) ──

export function shortestAngleDelta(from: number, to: number): number {
  let d = (to - from) % (Math.PI * 2);
  if (d > Math.PI) d -= Math.PI * 2;
  if (d < -Math.PI) d += Math.PI * 2;
  return d;
}

export function defaultHandlesForEasing(easing: EasingPreset): CubicBezierHandles {
  switch (easing) {
    case "linear":
      return { x1: 0.33, y1: 0.33, x2: 0.67, y2: 0.67, absoluteValueTangents: false };
    case "easeInOut":
      return { x1: 0.42, y1: 0.0, x2: 0.58, y2: 1.0, absoluteValueTangents: false };
    case "easeIn":
      return { x1: 0.42, y1: 0.0, x2: 1.0, y2: 1.0, absoluteValueTangents: false };
    case "easeOut":
      return { x1: 0.0, y1: 0.0, x2: 0.58, y2: 1.0, absoluteValueTangents: false };
    case "hold":
      return { x1: 0.0, y1: 0.0, x2: 1.0, y2: 0.0, absoluteValueTangents: false };
    case "bezier":
      return { x1: 0.33, y1: 0.0, x2: 0.67, y2: 1.0, absoluteValueTangents: false };
  }
}

function solveCubicBezierTForX(x: number, x1: number, x2: number): number {
  const cx = Math.max(0, Math.min(1, x));
  const sampleX = (u: number) => {
    const inv = 1 - u;
    return 3 * inv * inv * u * x1 + 3 * inv * u * u * x2 + u * u * u;
  };
  const derivX = (u: number) => {
    const inv = 1 - u;
    return 3 * inv * inv * x1 + 6 * inv * u * (x2 - x1) + 3 * u * u * (1 - x2);
  };

  let u = cx;
  for (let i = 0; i < 6; i++) {
    const err = sampleX(u) - cx;
    if (Math.abs(err) < 1e-6) return u;
    const d = derivX(u);
    if (Math.abs(d) < 1e-6) break;
    const next = u - err / d;
    if (next < 0 || next > 1) break;
    u = next;
  }
  let lo = 0;
  let hi = 1;
  u = cx;
  for (let i = 0; i < 18; i++) {
    const est = sampleX(u);
    if (Math.abs(est - cx) < 1e-6) break;
    if (cx > est) lo = u;
    else hi = u;
    u = 0.5 * (lo + hi);
  }
  return u;
}

function evalNormalizedBezier(x: number, h: CubicBezierHandles): number {
  const u = solveCubicBezierTForX(x, h.x1, h.x2);
  const inv = 1 - u;
  return 3 * inv * inv * u * h.y1 + 3 * inv * u * u * h.y2 + u * u * u;
}

export function evaluateScalarTrack(
  keys: ScalarKeyframe[] | undefined,
  time: number,
  defaultValue: number,
  isAngle: boolean,
): number {
  if (!keys || keys.length === 0) return defaultValue;
  if (keys.length === 1 || time <= keys[0].time) return keys[0].value;
  const last = keys[keys.length - 1];
  if (time >= last.time) return last.value;

  // Binary search segment [lo, lo+1]
  let lo = 0;
  let hi = keys.length - 1;
  while (lo + 1 < hi) {
    const mid = (lo + hi) >> 1;
    if (keys[mid].time <= time) lo = mid;
    else hi = mid;
  }

  const k0 = keys[lo];
  const k1 = keys[lo + 1];
  const dt = k1.time - k0.time;
  if (dt <= 1e-6) return k0.value;
  const s = (time - k0.time) / dt;

  if (k0.easing === "hold") return k0.value;

  const dv = isAngle ? shortestAngleDelta(k0.value, k1.value) : k1.value - k0.value;
  if (k0.easing === "linear") return k0.value + dv * s;

  // Custom absolute value tangents (sculpted cubic Bezier)
  if (k0.handles?.absoluteValueTangents) {
    const h = k0.handles;
    const u = solveCubicBezierTForX(s, h.x1, h.x2);
    const inv = 1 - u;
    const p0 = k0.value;
    const p3 = k0.value + dv;
    const p1 = p0 + h.y1;
    const p2 = p3 + h.y2;
    return inv * inv * inv * p0 + 3 * inv * inv * u * p1 + 3 * inv * u * u * p2 + u * u * u * p3;
  }

  // Smooth monotonic Fritsch-Carlson Hermite for interior easeInOut without explicit custom handles
  if (k0.easing === "easeInOut" && !k0.handles && keys.length >= 3) {
    const slope = (i: number): number => {
      const a = keys[i];
      const b = keys[i + 1];
      const segDt = Math.max(1e-5, b.time - a.time);
      const segDv = isAngle ? shortestAngleDelta(a.value, b.value) : b.value - a.value;
      return segDv / segDt;
    };
    const mSeg = dv / dt;
    let m0 = 0;
    if (lo > 0) {
      const mPrev = slope(lo - 1);
      if (mPrev * mSeg > 0) {
        m0 = (2 * mPrev * mSeg) / (mPrev + mSeg);
      }
    }
    let m1 = 0;
    if (lo + 2 < keys.length) {
      const mNext = slope(lo + 1);
      if (mSeg * mNext > 0) {
        m1 = (2 * mSeg * mNext) / (mSeg + mNext);
      }
    }
    const s2 = s * s;
    const s3 = s2 * s;
    const h00 = 2 * s3 - 3 * s2 + 1;
    const h10 = s3 - 2 * s2 + s;
    const h01 = -2 * s3 + 3 * s2;
    const h11 = s3 - s2;
    return h00 * k0.value + h10 * dt * m0 + h01 * (k0.value + dv) + h11 * dt * m1;
  }

  const handles = k0.handles ?? defaultHandlesForEasing(k0.easing);
  const eased = evalNormalizedBezier(s, handles);
  return k0.value + dv * eased;
}

export function evaluateDiscreteTrack(
  keys: DiscreteKeyframe[] | undefined,
  time: number,
  defaultValue: string,
): string {
  if (!keys || keys.length === 0) return defaultValue;
  if (time < keys[0].time) return keys[0].value;
  let lo = 0;
  let hi = keys.length - 1;
  while (lo < hi) {
    const mid = (lo + hi + 1) >> 1;
    if (keys[mid].time <= time) lo = mid;
    else hi = mid - 1;
  }
  return keys[lo].value;
}

// ── Clip Helpers ──

export function isGroupAudible(clip: AnimationClip, group: AnimationGroupID): boolean {
  if (clip.soloGroups && clip.soloGroups.length > 0) {
    return clip.soloGroups.includes(group);
  }
  if (clip.mutedGroups && clip.mutedGroups.includes(group)) {
    return false;
  }
  return true;
}

export function getArmedGroupSet(clip: AnimationClip): Set<AnimationGroupID> {
  if (!clip.armedGroups) return new Set(ALL_GROUP_IDS);
  return new Set(clip.armedGroups as AnimationGroupID[]);
}

export function getTotalKeyframeCount(clip: AnimationClip): number {
  let n = 0;
  for (const arr of Object.values(clip.scalarTracks)) n += arr.length;
  for (const arr of Object.values(clip.discreteTracks)) n += arr.length;
  return n;
}

export function quantizeTime(clip: AnimationClip, t: number, snap = true): number {
  const c = Math.max(0, t);
  if (!snap) return Math.round(c * 1000) / 1000;
  const fps = Math.max(1, clip.fps || 30);
  return Math.round(c * fps) / fps;
}

export function readPoseScalar(pose: PuppetPose, chID: string): number {
  switch (chID) {
    case CH.rootX: return pose.rootX;
    case CH.rootY: return pose.rootY;
    case CH.rootScale: return pose.rootScale;
    case CH.torsoRoll: return pose.torsoRoll;
    case CH.bodyTurn: return pose.bodyTurn;
    case CH.tailSway: return pose.tailSway;
    case CH.headX: return pose.headX;
    case CH.headY: return pose.headY;
    case CH.headRoll: return pose.headRoll;
    case CH.headYaw: return pose.headYaw;
    case CH.headPitch: return pose.headPitch;
    case CH.blinkL: return pose.blinkL;
    case CH.blinkR: return pose.blinkR;
    case CH.browRaise: return pose.browRaise;
    case CH.browFurrow: return pose.browFurrow;
    case CH.mouthOpen: return pose.mouthOpen;
    case CH.mouthSmile: return pose.mouthSmile;
    case CH.mouthPucker: return pose.mouthPucker;
    case CH.armLIkX: return pose.leftArm.ikX;
    case CH.armLIkY: return pose.leftArm.ikY;
    case CH.armLElbowPole: return pose.leftArm.elbowPole;
    case CH.armLWristRot: return pose.leftArm.wristAngle;
    case CH.armLDepthScale: return pose.leftArm.depthScale;
    case CH.armLFingerCurl: return pose.leftArm.fingerCurl;
    case CH.armRIkX: return pose.rightArm.ikX;
    case CH.armRIkY: return pose.rightArm.ikY;
    case CH.armRElbowPole: return pose.rightArm.elbowPole;
    case CH.armRWristRot: return pose.rightArm.wristAngle;
    case CH.armRDepthScale: return pose.rightArm.depthScale;
    case CH.armRFingerCurl: return pose.rightArm.fingerCurl;
    case CH.legLIkX: return pose.leftLeg.ikX;
    case CH.legLIkY: return pose.leftLeg.ikY;
    case CH.legLKneePole: return pose.leftLeg.kneePole;
    case CH.legLFootTilt: return pose.leftLeg.footTilt;
    case CH.legRIkX: return pose.rightLeg.ikX;
    case CH.legRIkY: return pose.rightLeg.ikY;
    case CH.legRKneePole: return pose.rightLeg.kneePole;
    case CH.legRFootTilt: return pose.rightLeg.footTilt;
    default: {
      // FK overrides: "<slot>.fkRot" | "<slot>.offsetX" | "<slot>.offsetY"
      const dot = chID.indexOf(".");
      if (dot > 0) {
        const slot = chID.slice(0, dot) as PuppetPartSlot;
        const prop = chID.slice(dot + 1);
        if (prop === "fkRot") return pose.partFkRotDeg[slot] ?? 0;
        if (prop === "offsetX") return pose.partOffsetX[slot] ?? 0;
        if (prop === "offsetY") return pose.partOffsetY[slot] ?? 0;
      }
      return CHANNEL_BY_ID[chID]?.defaultValue ?? 0;
    }
  }
}

export function readPoseDiscrete(pose: PuppetPose, chID: string): string {
  switch (chID) {
    case CH.viseme:
      return serializeViseme(pose.viseme);
    case CH.armLPalmFlip:
      return pose.leftArm.palmFlip < -0.06 ? "back" : "palm";
    case CH.armRPalmFlip:
      return pose.rightArm.palmFlip < -0.06 ? "back" : "palm";
    case CH.armLGesture:
      return pose.leftArm.gesture ?? "";
    case CH.armRGesture:
      return pose.rightArm.gesture ?? "";
    default:
      return CHANNEL_BY_ID[chID]?.defaultDiscreteValue ?? "";
  }
}

export function evaluateClipAt(clip: AnimationClip, time: number): PuppetPose {
  const pose = createNeutralPose();
  pose.applyIdleMotion = Boolean(clip.applyIdleMotionDuringPlayback);
  pose.applyAutoBlink = Boolean(clip.applyAutoBlinkDuringPlayback);

  const evalS = (id: string): { v: number; has: boolean } => {
    const spec = CHANNEL_BY_ID[id];
    if (!spec || !isGroupAudible(clip, spec.group)) {
      return { v: spec?.defaultValue ?? 0, has: false };
    }
    const keys = clip.scalarTracks[id];
    if (!keys || keys.length === 0) {
      return { v: spec.defaultValue, has: false };
    }
    return {
      v: evaluateScalarTrack(keys, time, spec.defaultValue, spec.isAngle),
      has: true,
    };
  };

  const evalD = (id: string): { v: string; has: boolean } => {
    const spec = CHANNEL_BY_ID[id];
    if (!spec || !isGroupAudible(clip, spec.group)) {
      return { v: spec?.defaultDiscreteValue ?? "", has: false };
    }
    const keys = clip.discreteTracks[id];
    if (!keys || keys.length === 0) {
      return { v: spec.defaultDiscreteValue, has: false };
    }
    return { v: evaluateDiscreteTrack(keys, time, spec.defaultDiscreteValue), has: true };
  };

  pose.rootX = evalS(CH.rootX).v;
  pose.rootY = evalS(CH.rootY).v;
  pose.rootScale = evalS(CH.rootScale).v;
  pose.torsoRoll = evalS(CH.torsoRoll).v;
  pose.bodyTurn = evalS(CH.bodyTurn).v;
  pose.tailSway = evalS(CH.tailSway).v;

  const hx = evalS(CH.headX);
  const hy = evalS(CH.headY);
  const hr = evalS(CH.headRoll);
  const hyw = evalS(CH.headYaw);
  const hp = evalS(CH.headPitch);
  pose.headX = hx.v;
  pose.headY = hy.v;
  pose.headRoll = hr.v;
  pose.headYaw = hyw.v;
  pose.headPitch = hp.v;
  pose.blinkL = evalS(CH.blinkL).v;
  pose.blinkR = evalS(CH.blinkR).v;
  pose.browRaise = evalS(CH.browRaise).v;
  pose.browFurrow = evalS(CH.browFurrow).v;
  pose.mouthOpen = evalS(CH.mouthOpen).v;
  pose.mouthSmile = evalS(CH.mouthSmile).v;
  pose.mouthPucker = evalS(CH.mouthPucker).v;
  const vis = evalD(CH.viseme);
  pose.viseme = parseVisemeString(vis.v);
  pose.headPresent =
    hx.has || hy.has || hr.has || hyw.has || hp.has || vis.has || pose.mouthOpen > 0.01;

  // Arms
  const lX = evalS(CH.armLIkX);
  const lY = evalS(CH.armLIkY);
  const lWr = evalS(CH.armLWristRot);
  const lPalm = evalD(CH.armLPalmFlip);
  pose.leftArm = {
    isActive: lX.has || lY.has || lWr.has,
    ikX: lX.v,
    ikY: lY.v,
    elbowPole: evalS(CH.armLElbowPole).v,
    wristAngle: lWr.v,
    depthScale: evalS(CH.armLDepthScale).v,
    palmFlip: lPalm.v === "back" ? -1 : 1,
    fingerCurl: evalS(CH.armLFingerCurl).v,
    gesture: evalD(CH.armLGesture).v || undefined,
  };

  const rX = evalS(CH.armRIkX);
  const rY = evalS(CH.armRIkY);
  const rWr = evalS(CH.armRWristRot);
  const rPalm = evalD(CH.armRPalmFlip);
  pose.rightArm = {
    isActive: rX.has || rY.has || rWr.has,
    ikX: rX.v,
    ikY: rY.v,
    elbowPole: evalS(CH.armRElbowPole).v,
    wristAngle: rWr.v,
    depthScale: evalS(CH.armRDepthScale).v,
    palmFlip: rPalm.v === "back" ? -1 : 1,
    fingerCurl: evalS(CH.armRFingerCurl).v,
    gesture: evalD(CH.armRGesture).v || undefined,
  };

  // Legs
  const llX = evalS(CH.legLIkX);
  const llY = evalS(CH.legLIkY);
  pose.leftLeg = {
    isActive: llX.has || llY.has,
    ikX: llX.v,
    ikY: llY.v,
    kneePole: evalS(CH.legLKneePole).v,
    footTilt: evalS(CH.legLFootTilt).v,
  };

  const rlX = evalS(CH.legRIkX);
  const rlY = evalS(CH.legRIkY);
  pose.rightLeg = {
    isActive: rlX.has || rlY.has,
    ikX: rlX.v,
    ikY: rlY.v,
    kneePole: evalS(CH.legRKneePole).v,
    footTilt: evalS(CH.legRFootTilt).v,
  };

  // Additive FK overrides
  const fkSlots: PuppetPartSlot[] = [
    "torso",
    "pelvis",
    "tail",
    "head",
    "leftUpperArm",
    "leftForearm",
    "leftHand",
    "rightUpperArm",
    "rightForearm",
    "rightHand",
    "leftThigh",
    "leftShin",
    "leftFoot",
    "rightThigh",
    "rightShin",
    "rightFoot",
  ];
  for (const slot of fkSlots) {
    const rot = evalS(`${slot}.fkRot`);
    if (rot.has) pose.partFkRotDeg[slot] = rot.v;
    const ox = evalS(`${slot}.offsetX`);
    if (ox.has) pose.partOffsetX[slot] = ox.v;
    const oy = evalS(`${slot}.offsetY`);
    if (oy.has) pose.partOffsetY[slot] = oy.v;
  }

  return pose;
}

export function blendPoses(
  live: PuppetPose,
  timeline: PuppetPose,
  armedGroups: Set<AnimationGroupID>,
): PuppetPose {
  const out: PuppetPose = {
    ...timeline,
    partFkRotDeg: { ...timeline.partFkRotDeg },
    partOffsetX: { ...timeline.partOffsetX },
    partOffsetY: { ...timeline.partOffsetY },
  };
  if (armedGroups.has("bodyRoot")) {
    out.rootX = live.rootX;
    out.rootY = live.rootY;
    out.rootScale = live.rootScale;
    out.torsoRoll = live.torsoRoll;
    out.bodyTurn = live.bodyTurn;
  }
  if (armedGroups.has("headFace")) {
    out.headPresent = live.headPresent;
    out.headX = live.headX;
    out.headY = live.headY;
    out.headRoll = live.headRoll;
    out.headYaw = live.headYaw;
    out.headPitch = live.headPitch;
    out.blinkL = live.blinkL;
    out.blinkR = live.blinkR;
    out.browRaise = live.browRaise;
    out.browFurrow = live.browFurrow;
    out.mouthOpen = live.mouthOpen;
    out.mouthSmile = live.mouthSmile;
    out.mouthPucker = live.mouthPucker;
    out.viseme = live.viseme;
  }
  if (armedGroups.has("leftArm")) out.leftArm = { ...live.leftArm };
  if (armedGroups.has("rightArm")) out.rightArm = { ...live.rightArm };
  if (armedGroups.has("leftLeg")) out.leftLeg = { ...live.leftLeg };
  if (armedGroups.has("rightLeg")) out.rightLeg = { ...live.rightLeg };
  return out;
}

// ── Pose Extraction from Live TrackedFrame (Port of PoseExtractor.swift) ──

export function extractPoseFromFrame(
  frame: TrackedFrame,
  cal: CalibrationBaseline,
  rig: PuppetRigState,
): ExtractedPoseResult {
  const pose = createNeutralPose();
  const fm = frame.face;
  const frameAspect = Math.max(0.35, frame.frameAspect || 16 / 9);
  const poseLms = frame.poseLandmarks;

  // CRITICAL INVARIANT: In Electron's TrackedFrame, poseLandmarks & hand.landmarks
  // ALREADY have camera mirror applied in useHolisticTracker.ts (x=0 is screen-left, x=1 is screen-right).
  // NEVER re-mirror x here, otherwise Left & Right arms/hands/legs flip during recording!
  const isoPosePt = (idx: number): { x: number; y: number } | null => {
    const lm = poseLms?.[idx];
    if (!lm) return null;
    if (lm.visibility !== undefined && lm.visibility < 0.22) return null;
    return { x: lm.x * frameAspect, y: lm.y };
  };

  let leftShIdx = 11;
  let rightShIdx = 12;
  const p11 = isoPosePt(11);
  const p12 = isoPosePt(12);
  if (p11 && p12 && p11.x > p12.x) {
    leftShIdx = 12;
    rightShIdx = 11;
  }
  const lsPt = isoPosePt(leftShIdx);
  const rsPt = isoPosePt(rightShIdx);

  // 1. Face & Head
  const trackedFace = Boolean(fm.present);
  pose.headPresent = trackedFace;
  if (trackedFace) {
    pose.headX = fm.headX;
    pose.headY = fm.headY;
    pose.rootX = fm.headX * rig.headMoveAmount;
    pose.rootY = fm.headY * rig.headMoveAmount;
    pose.rootScale = fm.headScale || 1;
    pose.headRoll = fm.roll;
    pose.headYaw = fm.yaw;
    pose.headPitch = fm.pitch;
    pose.bodyTurn = fm.yaw;
    pose.blinkL = Math.max(0, Math.min(1, fm.eyeBlinkL));
    pose.blinkR = Math.max(0, Math.min(1, fm.eyeBlinkR));
    pose.browRaise = Math.max(0, Math.min(1, fm.browRaise));
    pose.browFurrow = Math.max(0, Math.min(1, fm.browFurrow));
    pose.mouthOpen = Math.max(0, Math.min(1, fm.mouthOpen));
    pose.mouthSmile = Math.max(0, Math.min(1, fm.mouthSmile));
    pose.mouthPucker = Math.max(0, Math.min(1, fm.mouthPucker));
    pose.viseme = fm.viseme;
  }

  // 2. Torso roll
  const rollAngle = pose.headRoll * rig.headTiltAmount;
  const headTurn = pose.headYaw * rig.headTurnParallax;
  const bodyTurnEff = headTurn * rig.bodyTurnAmount;
  let torsoRoll = rollAngle * 0.22 + bodyTurnEff * 0.08;
  if (lsPt && rsPt) {
    const dx = rsPt.x - lsPt.x;
    const dy = rsPt.y - lsPt.y;
    if (dx > frameAspect * 0.12 && Math.abs(dy) < dx * 0.45) {
      const poseTilt = Math.max(-0.18, Math.min(0.18, Math.atan2(dy, dx)));
      torsoRoll = torsoRoll * 0.72 + poseTilt * 0.28;
    }
  }
  pose.torsoRoll = torsoRoll;

  // 3. Arms
  const realHeadX = fm.present ? fm.rawAnchorX : cal.anchorX || 0.5;
  const realHeadY = fm.present ? fm.rawAnchorY : cal.anchorY || 0.3;
  const realHeadCameraH = Math.max(0.14, Math.min(0.45, (fm.present ? fm.rawIOD : 0.085) * 2.8));
  const camShoulderSpan =
    lsPt && rsPt
      ? Math.max(0.08, Math.hypot(rsPt.x - lsPt.x, rsPt.y - lsPt.y))
      : cal.shoulderSpan > 0.08
        ? cal.shoulderSpan
        : Math.max(0.08, frameAspect * 0.22);

  const camTotalArmReach =
    cal.calibratedUpperArmLen &&
    cal.calibratedForearmLen &&
    cal.calibratedUpperArmLen + cal.calibratedForearmLen > 0.08
      ? cal.calibratedUpperArmLen + cal.calibratedForearmLen
      : Math.max(camShoulderSpan * 1.48, realHeadCameraH * 1.85);

  const extractArm = (
    isLeft: boolean,
    shIdx: number,
    elIdx: number,
    wrIdx: number,
  ): [ArmPose, boolean] => {
    const outSign = isLeft ? -1 : 1;
    const rest = createNeutralArmPose(isLeft);
    const label = isLeft ? "L" : "R";
    const hand = frame.hands.find((h) => h.label === label && h.landmarks.length >= 21);
    const pS = isoPosePt(shIdx);
    const pE = isoPosePt(elIdx);
    const pW = isoPosePt(wrIdx);

    if (hand) {
      // hand.landmarks ALREADY has camera mirror applied in useHolisticTracker.ts!
      const wLm = hand.landmarks[0];
      const pLm = hand.landmarks[9];
      const wx = wLm.x;
      const px = pLm.x;
      const hx = (wx * 0.72 + px * 0.28) * frameAspect;
      const hy = wLm.y * 0.78 + pLm.y * 0.22;
      const camShoulder = pS ?? {
        x: (realHeadX + outSign * realHeadCameraH * 0.88) * frameAspect,
        y: realHeadY + realHeadCameraH * 1.05,
      };
      let dCamX = (hx - camShoulder.x) / Math.max(0.08, camTotalArmReach);
      let dCamY = (hy - camShoulder.y) / Math.max(0.08, camTotalArmReach);
      if (pW && pS) {
        const pDx = (pW.x - pS.x) / Math.max(0.08, camTotalArmReach);
        const pDy = (pW.y - pS.y) / Math.max(0.08, camTotalArmReach);
        dCamX = dCamX * 0.7 + pDx * 0.3;
        dCamY = dCamY * 0.7 + pDy * 0.3;
      }
      const rb = Math.max(0, Math.min(1, hand.returnToRestBlend || 0));
      const ikX = dCamX + (rest.ikX - dCamX) * rb;
      const ikY = dCamY + (rest.ikY - dCamY) * rb;
      const rawDepth = Math.max(0.72, Math.min(1.55, hand.scale || 1));
      const depthScale = rawDepth + (1 - rawDepth) * rb;
      const angleDiff = shortestAngleDelta(hand.wristAngle, rest.wristAngle);
      const wristAngle = hand.wristAngle + angleDiff * rb;
      const palmFlip = hand.palmFacingSign + (1 - hand.palmFacingSign) * rb;
      const avgCurl =
        hand.fingerCurls.length > 0
          ? hand.fingerCurls.reduce((s, c) => s + c, 0) / hand.fingerCurls.length
          : 0;
      let elbowPole = 1;
      if (pS && pE && Math.hypot(pE.x - pS.x, pE.y - pS.y) > 0.025) {
        const tdx = pE.x - pS.x;
        const tdy = pE.y - pS.y;
        const tLen = Math.max(1e-4, Math.hypot(tdx, tdy));
        // Outward-biased human elbow pole (outSign * 1.0, +0.42) — stay +1 unless strongly inverted
        const poleDot = (tdx * (outSign * 1.0) + tdy * 0.42) / (tLen * 1.0846);
        elbowPole = poleDot < -0.55 ? -1 : 1;
      }
      const active = !hand.isGhost || rb < 0.92;
      return [
        {
          isActive: active,
          ikX,
          ikY,
          elbowPole,
          wristAngle,
          depthScale,
          palmFlip,
          fingerCurl: Math.max(0, Math.min(1, avgCurl)),
          gesture: hand.gesture ?? undefined,
        },
        active,
      ];
    }

    if (
      pS &&
      pE &&
      pW &&
      Math.hypot(pE.x - pS.x, pE.y - pS.y) > 0.02 &&
      Math.hypot(pW.x - pE.x, pW.y - pE.y) > 0.018
    ) {
      const uDx = pE.x - pS.x;
      const uDy = pE.y - pS.y;
      const uAng = Math.atan2(uDy, uDx);
      const uFore = Math.max(0.65, Math.min(1.08, Math.hypot(uDx, uDy) / (camShoulderSpan * 0.8)));
      const fDx = pW.x - pE.x;
      const fDy = pW.y - pE.y;
      const fAng = Math.atan2(fDy, fDx);
      const fFore = Math.max(0.65, Math.min(1.08, Math.hypot(fDx, fDy) / (camShoulderSpan * 0.76)));
      const ikX = Math.cos(uAng) * 0.51 * uFore + Math.cos(fAng) * 0.49 * fFore;
      const ikY = Math.sin(uAng) * 0.51 * uFore + Math.sin(fAng) * 0.49 * fFore;
      const uLen = Math.max(1e-4, Math.hypot(uDx, uDy));
      const poleDot = (uDx * (outSign * 1.0) + uDy * 0.42) / (uLen * 1.0846);
      return [
        {
          isActive: true,
          ikX,
          ikY,
          elbowPole: poleDot < -0.55 ? -1 : 1,
          wristAngle: fAng + Math.PI * 0.5,
          depthScale: 1,
          palmFlip: 1,
          fingerCurl: 0,
        },
        true,
      ];
    }

    return [rest, false];
  };

  const leftElIdx = leftShIdx === 11 ? 13 : 14;
  const leftWrIdx = leftShIdx === 11 ? 15 : 16;
  const rightElIdx = rightShIdx === 12 ? 14 : 13;
  const rightWrIdx = rightShIdx === 12 ? 16 : 15;

  const [leftArm, trackedLeftArm] = extractArm(true, leftShIdx, leftElIdx, leftWrIdx);
  const [rightArm, trackedRightArm] = extractArm(false, rightShIdx, rightElIdx, rightWrIdx);
  pose.leftArm = leftArm;
  pose.rightArm = rightArm;

  // 4. Legs (normalized offset from grounded neutral ankle)
  let trackedLegs = false;
  const h23 = isoPosePt(23);
  const h24 = isoPosePt(24);
  if (h23 && h24 && Math.abs(h23.x - h24.x) > 0.02) {
    const leftHipIs23 = h23.x <= h24.x;
    const extractLeg = (isLeft: boolean): LegPose => {
      const hipIdx = isLeft === leftHipIs23 ? 23 : 24;
      const kneeIdx = isLeft === leftHipIs23 ? 25 : 26;
      const ankleIdx = isLeft === leftHipIs23 ? 27 : 28;
      const pHip = isoPosePt(hipIdx);
      const pKnee = isoPosePt(kneeIdx);
      const pAnkle = isoPosePt(ankleIdx);
      if (pHip && pKnee && pAnkle) {
        const legSpan = Math.max(0.12, camShoulderSpan * 2.2);
        const dx = (pAnkle.x - pHip.x) / legSpan;
        const dy = (pAnkle.y - pHip.y) / legSpan - 0.92;
        trackedLegs = true;
        return {
          isActive: true,
          ikX: Math.max(-0.9, Math.min(0.9, dx)),
          ikY: Math.max(-0.85, Math.min(0.15, dy)),
          kneePole: 1,
          footTilt: 0,
        };
      }
      return createNeutralLegPose();
    };
    pose.leftLeg = extractLeg(true);
    pose.rightLeg = extractLeg(false);
  }

  return {
    pose,
    trackedFace,
    trackedLeftArm,
    trackedRightArm,
    trackedLegs,
  };
}

// ── Clip Mutations (Pure / Immutable-friendly) ──

export function cloneClip(clip: AnimationClip): AnimationClip {
  const scalarTracks: Record<string, ScalarKeyframe[]> = {};
  for (const [k, arr] of Object.entries(clip.scalarTracks)) {
    scalarTracks[k] = arr.map((kf) => ({
      ...kf,
      handles: kf.handles ? { ...kf.handles } : undefined,
    }));
  }
  const discreteTracks: Record<string, DiscreteKeyframe[]> = {};
  for (const [k, arr] of Object.entries(clip.discreteTracks)) {
    discreteTracks[k] = arr.map((kf) => ({ ...kf }));
  }
  return {
    ...clip,
    scalarTracks,
    discreteTracks,
    mutedGroups: clip.mutedGroups ? [...clip.mutedGroups] : undefined,
    soloGroups: clip.soloGroups ? [...clip.soloGroups] : undefined,
    armedGroups: clip.armedGroups ? [...clip.armedGroups] : undefined,
  };
}

function dedupeScalar(keys: ScalarKeyframe[], tol = 0.002): ScalarKeyframe[] {
  if (keys.length <= 1) return keys;
  keys.sort((a, b) => a.time - b.time);
  const out: ScalarKeyframe[] = [keys[0]];
  for (let i = 1; i < keys.length; i++) {
    if (Math.abs(keys[i].time - out[out.length - 1].time) <= tol) {
      out[out.length - 1] = keys[i];
    } else {
      out.push(keys[i]);
    }
  }
  return out;
}

function dedupeDiscrete(keys: DiscreteKeyframe[], tol = 0.002): DiscreteKeyframe[] {
  if (keys.length <= 1) return keys;
  keys.sort((a, b) => a.time - b.time);
  const out: DiscreteKeyframe[] = [keys[0]];
  for (let i = 1; i < keys.length; i++) {
    if (Math.abs(keys[i].time - out[out.length - 1].time) <= tol) {
      out[out.length - 1] = keys[i];
    } else {
      out.push(keys[i]);
    }
  }
  return out;
}

export function setScalarKeyframe(
  clip: AnimationClip,
  channelID: string,
  time: number,
  value: number,
  easing: EasingPreset = "easeInOut",
  snap = true,
): string {
  const t = quantizeTime(clip, time, snap);
  const keys = clip.scalarTracks[channelID] ? [...clip.scalarTracks[channelID]] : [];
  const tol = (1 / Math.max(1, clip.fps)) * 0.45;
  const idx = keys.findIndex((k) => Math.abs(k.time - t) <= tol);
  let id: string;
  if (idx >= 0) {
    id = keys[idx].id;
    keys[idx] = { ...keys[idx], time: t, value };
  } else {
    id = crypto.randomUUID();
    keys.push({ id, time: t, value, easing });
  }
  clip.scalarTracks[channelID] = dedupeScalar(keys);
  if (t > clip.duration) clip.duration = Math.ceil((t + 0.5) * 2) / 2;
  return id;
}

export function setDiscreteKeyframe(
  clip: AnimationClip,
  channelID: string,
  time: number,
  value: string,
  snap = true,
): string {
  const t = quantizeTime(clip, time, snap);
  const keys = clip.discreteTracks[channelID] ? [...clip.discreteTracks[channelID]] : [];
  const tol = (1 / Math.max(1, clip.fps)) * 0.45;
  const idx = keys.findIndex((k) => Math.abs(k.time - t) <= tol);
  let id: string;
  if (idx >= 0) {
    id = keys[idx].id;
    keys[idx] = { ...keys[idx], time: t, value };
  } else {
    id = crypto.randomUUID();
    keys.push({ id, time: t, value });
  }
  clip.discreteTracks[channelID] = dedupeDiscrete(keys);
  if (t > clip.duration) clip.duration = Math.ceil((t + 0.5) * 2) / 2;
  return id;
}

export function deleteKeyframesByIds(clip: AnimationClip, ids: Set<string>): void {
  if (ids.size === 0) return;
  for (const ch of Object.keys(clip.scalarTracks)) {
    const filtered = clip.scalarTracks[ch].filter((k) => !ids.has(k.id));
    if (filtered.length === 0) delete clip.scalarTracks[ch];
    else clip.scalarTracks[ch] = filtered;
  }
  for (const ch of Object.keys(clip.discreteTracks)) {
    const filtered = clip.discreteTracks[ch].filter((k) => !ids.has(k.id));
    if (filtered.length === 0) delete clip.discreteTracks[ch];
    else clip.discreteTracks[ch] = filtered;
  }
}

export function moveKeyframesByIds(
  clip: AnimationClip,
  ids: Set<string>,
  deltaTime: number,
  snap = true,
): void {
  if (ids.size === 0 || Math.abs(deltaTime) < 1e-6) return;
  let maxT = clip.duration;
  for (const ch of Object.keys(clip.scalarTracks)) {
    let changed = false;
    const keys = clip.scalarTracks[ch].map((k) => {
      if (!ids.has(k.id)) return k;
      changed = true;
      const nt = quantizeTime(clip, k.time + deltaTime, snap);
      if (nt > maxT) maxT = nt;
      return { ...k, time: nt };
    });
    if (changed) clip.scalarTracks[ch] = dedupeScalar(keys);
  }
  for (const ch of Object.keys(clip.discreteTracks)) {
    let changed = false;
    const keys = clip.discreteTracks[ch].map((k) => {
      if (!ids.has(k.id)) return k;
      changed = true;
      const nt = quantizeTime(clip, k.time + deltaTime, snap);
      if (nt > maxT) maxT = nt;
      return { ...k, time: nt };
    });
    if (changed) clip.discreteTracks[ch] = dedupeDiscrete(keys);
  }
  clip.duration = maxT;
}

export function duplicateKeyframesByIds(
  clip: AnimationClip,
  ids: Set<string>,
  deltaTime: number,
  snap = true,
): Set<string> {
  const newIDs = new Set<string>();
  if (ids.size === 0) return newIDs;
  let maxT = clip.duration;
  for (const ch of Object.keys(clip.scalarTracks)) {
    const additions: ScalarKeyframe[] = [];
    for (const k of clip.scalarTracks[ch]) {
      if (!ids.has(k.id)) continue;
      const nt = quantizeTime(clip, k.time + deltaTime, snap);
      if (nt > maxT) maxT = nt;
      const id = crypto.randomUUID();
      newIDs.add(id);
      additions.push({
        ...k,
        id,
        time: nt,
        handles: k.handles ? { ...k.handles } : undefined,
      });
    }
    if (additions.length > 0) {
      clip.scalarTracks[ch] = dedupeScalar([...clip.scalarTracks[ch], ...additions]);
    }
  }
  for (const ch of Object.keys(clip.discreteTracks)) {
    const additions: DiscreteKeyframe[] = [];
    for (const k of clip.discreteTracks[ch]) {
      if (!ids.has(k.id)) continue;
      const nt = quantizeTime(clip, k.time + deltaTime, snap);
      if (nt > maxT) maxT = nt;
      const id = crypto.randomUUID();
      newIDs.add(id);
      additions.push({ ...k, id, time: nt });
    }
    if (additions.length > 0) {
      clip.discreteTracks[ch] = dedupeDiscrete([...clip.discreteTracks[ch], ...additions]);
    }
  }
  clip.duration = maxT;
  return newIDs;
}

export function stretchKeyframesByIds(
  clip: AnimationClip,
  ids: Set<string>,
  anchorTime: number,
  scaleFactor: number,
  snap = true,
): void {
  if (ids.size === 0) return;
  let maxT = clip.duration;
  for (const ch of Object.keys(clip.scalarTracks)) {
    let changed = false;
    const keys = clip.scalarTracks[ch].map((k) => {
      if (!ids.has(k.id)) return k;
      changed = true;
      const nt = quantizeTime(clip, anchorTime + (k.time - anchorTime) * scaleFactor, snap);
      if (nt > maxT) maxT = nt;
      return { ...k, time: nt };
    });
    if (changed) clip.scalarTracks[ch] = dedupeScalar(keys);
  }
  for (const ch of Object.keys(clip.discreteTracks)) {
    let changed = false;
    const keys = clip.discreteTracks[ch].map((k) => {
      if (!ids.has(k.id)) return k;
      changed = true;
      const nt = quantizeTime(clip, anchorTime + (k.time - anchorTime) * scaleFactor, snap);
      if (nt > maxT) maxT = nt;
      return { ...k, time: nt };
    });
    if (changed) clip.discreteTracks[ch] = dedupeDiscrete(keys);
  }
  clip.duration = maxT;
}

/**
 * Evaluates EVERY animated channel at `loopIn` (default 0) and stamps identical keyframes
 * at `loopOut` (default `clip.duration`) so start and end poses match 100% seamlessly!
 */
export function makeSeamlessLoop(clip: AnimationClip): number {
  const tStart = clip.loopIn ?? 0;
  const tEnd = clip.loopOut ?? clip.duration;
  if (tEnd <= tStart + 0.05) return 0;
  let stamped = 0;

  for (const [ch, keys] of Object.entries(clip.scalarTracks)) {
    if (!keys || keys.length === 0) continue;
    const spec = CHANNEL_BY_ID[ch];
    const startVal = evaluateScalarTrack(
      keys,
      tStart,
      spec?.defaultValue ?? 0,
      spec?.isAngle ?? false,
    );
    // Ensure clean start key at tStart AND exact matching end key at tEnd
    setScalarKeyframe(clip, ch, tStart, startVal, "easeInOut", true);
    setScalarKeyframe(clip, ch, tEnd, startVal, "easeInOut", true);
    // Clear any stale custom handles on the start & end keys so boundary tangents stay smooth
    const updated = clip.scalarTracks[ch];
    if (updated && updated.length >= 2) {
      const first = updated.find((k) => Math.abs(k.time - tStart) < 0.02);
      const last = updated.find((k) => Math.abs(k.time - tEnd) < 0.02);
      if (first) {
        first.handles = undefined;
        first.easing = "easeInOut";
      }
      if (last) {
        last.handles = undefined;
        last.easing = "easeInOut";
      }
    }
    stamped += 1;
  }

  for (const [ch, keys] of Object.entries(clip.discreteTracks)) {
    if (!keys || keys.length === 0) continue;
    const spec = CHANNEL_BY_ID[ch];
    const startVal = evaluateDiscreteTrack(keys, tStart, spec?.defaultDiscreteValue ?? "");
    setDiscreteKeyframe(clip, ch, tStart, startVal, true);
    setDiscreteKeyframe(clip, ch, tEnd, startVal, true);
    stamped += 1;
  }

  return stamped;
}

/**
 * Trims empty leading/trailing timeline space so the clip wraps cleanly around remaining keyframes.
 */
export function trimClipToKeyframes(
  clip: AnimationClip,
  shiftStartToZero = true,
): { trimmed: boolean; newDuration: number } {
  let minT = Infinity;
  let maxT = -Infinity;
  for (const keys of Object.values(clip.scalarTracks)) {
    for (const k of keys) {
      if (k.time < minT) minT = k.time;
      if (k.time > maxT) maxT = k.time;
    }
  }
  for (const keys of Object.values(clip.discreteTracks)) {
    for (const k of keys) {
      if (k.time < minT) minT = k.time;
      if (k.time > maxT) maxT = k.time;
    }
  }
  if (!Number.isFinite(minT) || !Number.isFinite(maxT)) {
    return { trimmed: false, newDuration: clip.duration };
  }

  const shift = shiftStartToZero && minT > 0.02 ? minT : 0;
  if (shift > 0) {
    for (const ch of Object.keys(clip.scalarTracks)) {
      clip.scalarTracks[ch] = dedupeScalar(
        clip.scalarTracks[ch].map((k) => ({
          ...k,
          time: quantizeTime(clip, Math.max(0, k.time - shift), true),
        })),
      );
    }
    for (const ch of Object.keys(clip.discreteTracks)) {
      clip.discreteTracks[ch] = dedupeDiscrete(
        clip.discreteTracks[ch].map((k) => ({
          ...k,
          time: quantizeTime(clip, Math.max(0, k.time - shift), true),
        })),
      );
    }
  }

  const newDur = Math.max(0.5, Math.round(Math.max(0.5, maxT - shift) * 100) / 100);
  clip.duration = newDur;
  clip.loopIn = undefined;
  clip.loopOut = undefined;
  return { trimmed: true, newDuration: newDur };
}

export function allClipKeyframeIDs(clip: AnimationClip): Set<string> {
  const out = new Set<string>();
  for (const keys of Object.values(clip.scalarTracks)) {
    for (const k of keys) out.add(k.id);
  }
  for (const keys of Object.values(clip.discreteTracks)) {
    for (const k of keys) out.add(k.id);
  }
  return out;
}

export function allClipTimestamps(
  clip: AnimationClip,
  excludeKeyIDs?: Set<string>,
): number[] {
  const times: number[] = [];
  for (const keys of Object.values(clip.scalarTracks)) {
    for (const k of keys) {
      if (excludeKeyIDs?.has(k.id)) continue;
      times.push(k.time);
    }
  }
  for (const keys of Object.values(clip.discreteTracks)) {
    for (const k of keys) {
      if (excludeKeyIDs?.has(k.id)) continue;
      times.push(k.time);
    }
  }
  if (times.length === 0) return [];
  times.sort((a, b) => a - b);
  const deduped: number[] = [times[0]];
  for (let i = 1; i < times.length; i++) {
    if (times[i] - deduped[deduped.length - 1] > 0.008) {
      deduped.push(times[i]);
    }
  }
  return deduped;
}

export function nearestKeyframeTimeInChannels(
  clip: AnimationClip,
  channelIDs: string[],
  currentTime: number,
  forward: boolean,
): number | null {
  const times = summaryTimestamps(clip, channelIDs);
  const eps = 0.002;
  if (forward) {
    for (const t of times) {
      if (t > currentTime + eps) return t;
    }
    return null;
  }
  for (let i = times.length - 1; i >= 0; i--) {
    if (times[i] < currentTime - eps) return times[i];
  }
  return null;
}

export interface ChannelLaneGroup {
  id: string;
  label: string;
  channelIDs: string[];
  colorHex: string;
}

/**
 * Splits a sub-track into clear, separable Dope Sheet channel lanes
 * (e.g., Position X/Y separated cleanly from Rotation, 2.5D Turn/Nod, and Expressions!).
 */
export function channelLaneGroupsForSubTrack(sub: AnimationSubTrack): ChannelLaneGroup[] {
  const out: ChannelLaneGroup[] = [];
  const used = new Set<string>();
  const addPair = (id: string, label: string, a: string, b: string) => {
    if (sub.channelIDs.includes(a) && sub.channelIDs.includes(b) && !used.has(a) && !used.has(b)) {
      used.add(a);
      used.add(b);
      out.push({
        id: `${sub.id}:${id}`,
        label,
        channelIDs: [a, b],
        colorHex: CHANNEL_BY_ID[a]?.colorHex ?? "#a78bfa",
      });
    }
  };

  // Group X/Y position pairs while keeping Rotation, Roll, Yaw, Pitch, Scale, etc. completely separate!
  addPair("rootXY", "Position X / Y", CH.rootX, CH.rootY);
  addPair("headXY", "Head Move X / Y", CH.headX, CH.headY);
  addPair("armLXY", "L Hand Position X / Y", CH.armLIkX, CH.armLIkY);
  addPair("armRXY", "R Hand Position X / Y", CH.armRIkX, CH.armRIkY);
  addPair("legLXY", "L Foot Position X / Y", CH.legLIkX, CH.legLIkY);
  addPair("legRXY", "R Foot Position X / Y", CH.legRIkX, CH.legRIkY);

  // Pair any `<slot>.offsetX` + `<slot>.offsetY` cleanly while leaving `<slot>.fkRot` separate!
  for (const ch of sub.channelIDs) {
    if (used.has(ch)) continue;
    if (ch.endsWith(".offsetX")) {
      const yCh = ch.replace(".offsetX", ".offsetY");
      if (sub.channelIDs.includes(yCh) && !used.has(yCh)) {
        addPair(`off_${ch}`, "Move Offset X / Y", ch, yCh);
        continue;
      }
    }
  }

  for (const ch of sub.channelIDs) {
    if (used.has(ch)) continue;
    const spec = CHANNEL_BY_ID[ch];
    if (!spec) continue;
    used.add(ch);
    out.push({
      id: `${sub.id}:${ch}`,
      label: spec.label,
      channelIDs: [ch],
      colorHex: spec.colorHex,
    });
  }
  return out;
}

export function setEasingByIds(
  clip: AnimationClip,
  ids: Set<string>,
  easing: EasingPreset,
): void {
  if (ids.size === 0) return;
  for (const ch of Object.keys(clip.scalarTracks)) {
    clip.scalarTracks[ch] = clip.scalarTracks[ch].map((k) =>
      ids.has(k.id) ? { ...k, easing, handles: undefined } : k,
    );
  }
}

export function smoothKeyframesByIds(clip: AnimationClip, ids: Set<string>): void {
  if (ids.size === 0) return;
  for (const ch of Object.keys(clip.scalarTracks)) {
    const keys = clip.scalarTracks[ch];
    if (keys.length < 3) continue;
    const next = keys.map((k, i) => {
      if (!ids.has(k.id) || i === 0 || i === keys.length - 1) return k;
      const prev = keys[i - 1];
      const nxt = keys[i + 1];
      const frac = (k.time - prev.time) / Math.max(1e-5, nxt.time - prev.time);
      const interp = prev.value + (nxt.value - prev.value) * frac;
      return { ...k, value: k.value * 0.25 + interp * 0.75 };
    });
    clip.scalarTracks[ch] = next;
  }
}

export function summaryTimestamps(
  clip: AnimationClip,
  channelIDs: string[],
  clusterTolerance?: number,
): number[] {
  const tol = clusterTolerance ?? (1 / Math.max(1, clip.fps)) * 0.45;
  const times: number[] = [];
  for (const ch of channelIDs) {
    const sk = clip.scalarTracks[ch];
    if (sk) for (const k of sk) times.push(k.time);
    const dk = clip.discreteTracks[ch];
    if (dk) for (const k of dk) times.push(k.time);
  }
  if (times.length === 0) return [];
  times.sort((a, b) => a - b);
  const merged = [times[0]];
  for (let i = 1; i < times.length; i++) {
    if (times[i] - merged[merged.length - 1] > tol) {
      merged.push(times[i]);
    }
  }
  return merged;
}

export function keyframeIDsAtTime(
  clip: AnimationClip,
  channelIDs: string[],
  time: number,
  tolerance?: number,
): Set<string> {
  const tol = tolerance ?? (1 / Math.max(1, clip.fps)) * 0.48;
  const ids = new Set<string>();
  for (const ch of channelIDs) {
    const sk = clip.scalarTracks[ch];
    if (sk) {
      for (const k of sk) if (Math.abs(k.time - time) <= tol) ids.add(k.id);
    }
    const dk = clip.discreteTracks[ch];
    if (dk) {
      for (const k of dk) if (Math.abs(k.time - time) <= tol) ids.add(k.id);
    }
  }
  return ids;
}

export function nearestKeyframeTime(
  clip: AnimationClip,
  fromTime: number,
  forward: boolean,
): number | null {
  const times: number[] = [];
  for (const [ch, keys] of Object.entries(clip.scalarTracks)) {
    const spec = CHANNEL_BY_ID[ch];
    if (spec && !isGroupAudible(clip, spec.group)) continue;
    for (const k of keys) times.push(k.time);
  }
  for (const [ch, keys] of Object.entries(clip.discreteTracks)) {
    const spec = CHANNEL_BY_ID[ch];
    if (spec && !isGroupAudible(clip, spec.group)) continue;
    for (const k of keys) times.push(k.time);
  }
  const eps = 0.002;
  if (forward) {
    let best: number | null = null;
    for (const t of times) {
      if (t > fromTime + eps && (best === null || t < best)) best = t;
    }
    return best;
  } else {
    let best: number | null = null;
    for (const t of times) {
      if (t < fromTime - eps && (best === null || t > best)) best = t;
    }
    return best;
  }
}

// ── Keyframe Simplifier & Glitch Scrubber (Port of KeyframeSimplifier.swift) ──

function unwrapAngles(vals: number[]): number[] {
  if (vals.length <= 1) return vals;
  const out = [vals[0]];
  for (let i = 1; i < vals.length; i++) {
    out.push(out[i - 1] + shortestAngleDelta(out[i - 1], vals[i]));
  }
  return out;
}

function scrubGlitches(
  times: number[],
  vals: number[],
  jumpThresh: number,
  protectBlinks: boolean,
): number[] {
  if (vals.length < 5) return vals;
  const out = [...vals];
  // 5-point Hampel median filter for isolated 1-2 frame spikes (exempting blink peaks!)
  for (let i = 2; i < vals.length - 2; i++) {
    if (protectBlinks && vals[i] > 0.45) continue;
    const win = [vals[i - 2], vals[i - 1], vals[i], vals[i + 1], vals[i + 2]].sort((a, b) => a - b);
    const med = win[2];
    const mad = Math.max(
      1e-4,
      [vals[i - 2], vals[i - 1], vals[i], vals[i + 1], vals[i + 2]]
        .map((v) => Math.abs(v - med))
        .sort((a, b) => a - b)[2],
    );
    if (Math.abs(vals[i] - med) > Math.max(jumpThresh * 0.65, mad * 4.2)) {
      const dt = Math.max(1e-5, times[i + 1] - times[i - 1]);
      const frac = (times[i] - times[i - 1]) / dt;
      out[i] = vals[i - 1] + (vals[i + 1] - vals[i - 1]) * frac;
    }
  }
  return out;
}

/** Smooth cubic ease-in-out (classic animation slow-in / slow-out between extremes) */
function easeInOutScalar(vA: number, vB: number, frac: number): number {
  const f = Math.max(0, Math.min(1, frac));
  const s = f * f * (3 - 2 * f);
  return vA + (vB - vA) * s;
}

/**
 * Hysteresis Peak-Valley Detector (Animator's Extremes Finder):
 * Finds true motion extremes (peaks & valleys where motion reverses by at least `minProm`),
 * ignoring micro-jitter from webcam tracking while locking onto every apex of a gesture/wave/jump.
 */
function findProminentExtrema1D(vals: number[], minProm: number): number[] {
  const n = vals.length;
  if (n <= 2) return Array.from({ length: n }, (_, i) => i);
  const out: number[] = [0];
  let mode = 0; // 1 = seeking max, -1 = seeking min
  let extIdx = 0;
  let extVal = vals[0];
  const prom = Math.max(1e-5, minProm);
  for (let i = 1; i < n - 1; i++) {
    const v = vals[i];
    if (mode === 0) {
      if (v >= extVal + prom) {
        mode = 1;
        extIdx = i;
        extVal = v;
      } else if (v <= extVal - prom) {
        mode = -1;
        extIdx = i;
        extVal = v;
      }
    } else if (mode === 1) {
      if (v >= extVal) {
        extIdx = i;
        extVal = v;
      } else if (v <= extVal - prom) {
        out.push(extIdx);
        mode = -1;
        extIdx = i;
        extVal = v;
      }
    } else {
      if (v <= extVal) {
        extIdx = i;
        extVal = v;
      } else if (v >= extVal + prom) {
        out.push(extIdx);
        mode = 1;
        extIdx = i;
        extVal = v;
      }
    }
  }
  if (mode !== 0 && extIdx > out[out.length - 1] && extIdx < n - 1) {
    out.push(extIdx);
  }
  out.push(n - 1);
  return out;
}

/**
 * Animator's Extremes-First Cubic Simplifier (1D):
 * 1. Seeds true motion extremes (peaks & valleys via hysteresis prominence) first!
 * 2. Measures error against smooth cubic ease-in-out (the exact curve the timeline plays back!),
 *    so smooth swings between two extremes need ZERO redundant inbetween keyframes!
 * 3. Runs backward redundancy pruning so every remaining keyframe is genuinely load-bearing.
 */
function rdpIndices1D(times: number[], vals: number[], epsilon: number): number[] {
  const n = times.length;
  if (n <= 2) return Array.from({ length: n }, (_, i) => i);
  const keep = new Set<number>(findProminentExtrema1D(vals, epsilon * 1.1));

  // Phase 2: Recursive cubic ease-in-out error splitting only where breakdowns are genuinely needed
  const recurse = (a: number, b: number) => {
    if (b <= a + 1) return;
    const tA = times[a];
    const tB = times[b];
    const vA = vals[a];
    const vB = vals[b];
    const span = Math.max(1e-6, tB - tA);
    let maxErr = -1;
    let split = -1;
    for (let i = a + 1; i < b; i++) {
      const frac = (times[i] - tA) / span;
      const interp = easeInOutScalar(vA, vB, frac);
      const err = Math.abs(vals[i] - interp);
      if (err > maxErr) {
        maxErr = err;
        split = i;
      }
    }
    if (split >= 0 && maxErr > epsilon) {
      keep.add(split);
      recurse(a, split);
      recurse(split, b);
    }
  };

  const initialSorted = [...keep].sort((a, b) => a - b);
  for (let k = 0; k < initialSorted.length - 1; k++) {
    recurse(initialSorted[k], initialSorted[k + 1]);
  }

  // Phase 3: Backward redundancy pruning (remove any intermediate key whose removal keeps cubic error <= epsilon)
  const indices = [...keep].sort((a, b) => a - b);
  let changed = true;
  while (changed && indices.length > 2) {
    changed = false;
    let bestDropIdx = -1;
    let bestDropErr = epsilon;
    for (let k = 1; k < indices.length - 1; k++) {
      const a = indices[k - 1];
      const b = indices[k + 1];
      const span = Math.max(1e-6, times[b] - times[a]);
      let maxErr = 0;
      for (let i = a + 1; i < b; i++) {
        const frac = (times[i] - times[a]) / span;
        const err = Math.abs(vals[i] - easeInOutScalar(vals[a], vals[b], frac));
        if (err > maxErr) maxErr = err;
      }
      if (maxErr <= bestDropErr) {
        bestDropErr = maxErr;
        bestDropIdx = k;
      }
    }
    if (bestDropIdx >= 0) {
      indices.splice(bestDropIdx, 1);
      changed = true;
    }
  }

  return indices;
}

/**
 * Animator's Extremes-First Cubic Simplifier (Coupled 2D XY for Hand & Foot IK):
 * Seeds prominent X/Y trajectory extremes first, keeps X & Y timestamps 100% locked together,
 * and lets cubic ease-in-out generate smooth inbetweens with zero redundant keys!
 */
function rdpIndices2D(
  times: number[],
  xs: number[],
  ys: number[],
  epsilon: number,
): number[] {
  const n = times.length;
  if (n <= 2) return Array.from({ length: n }, (_, i) => i);
  const keep = new Set<number>([
    ...findProminentExtrema1D(xs, epsilon * 1.15),
    ...findProminentExtrema1D(ys, epsilon * 1.15),
  ]);

  const recurse = (a: number, b: number) => {
    if (b <= a + 1) return;
    const span = Math.max(1e-6, times[b] - times[a]);
    let maxErr = -1;
    let split = -1;
    for (let i = a + 1; i < b; i++) {
      const f = (times[i] - times[a]) / span;
      const ex = xs[i] - easeInOutScalar(xs[a], xs[b], f);
      const ey = ys[i] - easeInOutScalar(ys[a], ys[b], f);
      const err = Math.hypot(ex, ey);
      if (err > maxErr) {
        maxErr = err;
        split = i;
      }
    }
    if (split >= 0 && maxErr > epsilon) {
      keep.add(split);
      recurse(a, split);
      recurse(split, b);
    }
  };

  const initSorted = [...keep].sort((a, b) => a - b);
  for (let k = 0; k < initSorted.length - 1; k++) {
    recurse(initSorted[k], initSorted[k + 1]);
  }

  // Backward redundancy pruning against smooth 2D cubic ease-in-out playback
  const indices = [...keep].sort((a, b) => a - b);
  let changed = true;
  while (changed && indices.length > 2) {
    changed = false;
    let bestDropIdx = -1;
    let bestDropErr = epsilon;
    for (let k = 1; k < indices.length - 1; k++) {
      const a = indices[k - 1];
      const b = indices[k + 1];
      const span = Math.max(1e-6, times[b] - times[a]);
      let maxErr = 0;
      for (let i = a + 1; i < b; i++) {
        const f = (times[i] - times[a]) / span;
        const ex = xs[i] - easeInOutScalar(xs[a], xs[b], f);
        const ey = ys[i] - easeInOutScalar(ys[a], ys[b], f);
        const err = Math.hypot(ex, ey);
        if (err > maxErr) maxErr = err;
      }
      if (maxErr <= bestDropErr) {
        bestDropErr = maxErr;
        bestDropIdx = k;
      }
    }
    if (bestDropIdx >= 0) {
      indices.splice(bestDropIdx, 1);
      changed = true;
    }
  }

  return indices;
}

export function simplifyStrengthForPreset(preset: SimplifyPreset): number {
  switch (preset) {
    case "extremes":
      return 4.5;
    case "minimal":
      return 2.8;
    case "balanced":
      return 1.6;
    case "detailed":
      return 0.7;
    case "raw":
      return 0.0;
  }
}

export function simplifyRecordedTake(
  samples: RawTakeSample[],
  baseClip: AnimationClip,
  strength: number,
  armedGroups: Set<AnimationGroupID>,
  overdub: boolean,
): AnimationClip {
  const clip = cloneClip(baseClip);
  if (samples.length === 0) return clip;

  const times = samples.map((s) => s.time);
  const maxSampleT = times[times.length - 1];
  // In overdub, preserve existing clip duration cleanly unless recording genuinely extends beyond it.
  if (overdub && maxSampleT <= clip.duration + 0.05) {
    // Keep exact existing clip.duration
  } else {
    clip.duration = Math.max(clip.duration, Math.ceil((maxSampleT + 0.25) * 4) / 4);
  }

  const tStart = times[0];
  const tEnd = maxSampleT;

  const processed = new Set<string>();
  const recordableIds = new Set<string>([
    CH.rootX, CH.rootY, CH.rootScale, CH.torsoRoll, CH.bodyTurn,
    CH.headX, CH.headY, CH.headRoll, CH.headYaw, CH.headPitch,
    CH.blinkL, CH.blinkR, CH.browRaise, CH.browFurrow,
    CH.mouthOpen, CH.mouthSmile, CH.mouthPucker, CH.viseme,
    CH.armLIkX, CH.armLIkY, CH.armLElbowPole, CH.armLWristRot, CH.armLDepthScale, CH.armLPalmFlip, CH.armLFingerCurl,
    CH.armRIkX, CH.armRIkY, CH.armRElbowPole, CH.armRWristRot, CH.armRDepthScale, CH.armRPalmFlip, CH.armRFingerCurl,
    CH.legLIkX, CH.legLIkY, CH.legLKneePole, CH.legLFootTilt,
    CH.legRIkX, CH.legRIkY, CH.legRKneePole, CH.legRFootTilt,
  ]);

  const hasStageDragRoot = samples.some((s) => Boolean(s.trackedStageDragRoot));
  const groupWasTracked = (g: AnimationGroupID): boolean => {
    switch (g) {
      case "bodyRoot":
      case "headFace":
        return samples.some((s) => s.trackedFace);
      case "leftArm":
        return samples.some((s) => s.trackedLeftArm);
      case "rightArm":
        return samples.some((s) => s.trackedRightArm);
      case "leftLeg":
      case "rightLeg":
        return samples.some((s) => s.trackedLegs);
    }
  };

  // Determine exactly which channels were actively recorded in this take:
  // - Stage-dragging the character ALWAYS records root.x / root.y (even with camera off or bodyRoot unarmed).
  // - All other channels require their group to be armed AND actually tracked by camera/body pose.
  const isChannelRecorded = (spec: AnimationChannelSpec): boolean => {
    if (!recordableIds.has(spec.id)) return false;
    if ((spec.id === CH.rootX || spec.id === CH.rootY) && hasStageDragRoot) {
      return true;
    }
    return armedGroups.has(spec.group) && groupWasTracked(spec.group);
  };

  // Clear existing tracks ONLY for channels actually being recorded!
  // Never wipe untracked limbs (e.g., arms/legs/head when overdubbing body drag with camera off)
  // and never wipe non-recordable manual FK tracks (torsoFkRot, tailSway, etc.) during overdub!
  for (const spec of ANIMATION_CHANNELS) {
    if (!overdub) {
      if (!armedGroups.has(spec.group)) continue;
      delete clip.scalarTracks[spec.id];
      delete clip.discreteTracks[spec.id];
    } else {
      if (!isChannelRecorded(spec)) continue;
      if (clip.scalarTracks[spec.id]) {
        clip.scalarTracks[spec.id] = clip.scalarTracks[spec.id].filter(
          (k) => k.time < tStart - 0.01 || k.time > tEnd + 0.01,
        );
      }
      if (clip.discreteTracks[spec.id]) {
        clip.discreteTracks[spec.id] = clip.discreteTracks[spec.id].filter(
          (k) => k.time < tStart - 0.01 || k.time > tEnd + 0.01,
        );
      }
    }
  }

  for (const spec of ANIMATION_CHANNELS) {
    if (processed.has(spec.id)) continue;
    if (!isChannelRecorded(spec)) continue;

    if (spec.isDiscrete) {
      processed.add(spec.id);
      const rawVals = samples.map((s) => readPoseDiscrete(s.pose, spec.id));
      const outKeys: DiscreteKeyframe[] = [];
      let lastVal: string | null = null;
      let pendingVal: string | null = null;
      let pendingSince = 0;
      const debounceSec = 0.055;
      for (let i = 0; i < samples.length; i++) {
        const v = rawVals[i];
        const t = times[i];
        if (lastVal === null) {
          if (v !== spec.defaultDiscreteValue) {
            outKeys.push({ id: crypto.randomUUID(), time: quantizeTime(clip, t, true), value: v });
          }
          lastVal = v;
          continue;
        }
        if (v !== lastVal) {
          if (pendingVal !== v) {
            pendingVal = v;
            pendingSince = t;
          } else if (t - pendingSince >= debounceSec || strength <= 0.01) {
            outKeys.push({
              id: crypto.randomUUID(),
              time: quantizeTime(clip, pendingSince, true),
              value: v,
            });
            lastVal = v;
            pendingVal = null;
          }
        } else {
          pendingVal = null;
        }
      }
      if (outKeys.length > 0) {
        clip.discreteTracks[spec.id] = dedupeDiscrete([
          ...(clip.discreteTracks[spec.id] ?? []),
          ...outKeys,
        ]);
      }
      continue;
    }

    // Coupled 2D (ikX, ikY) simplification so X & Y share exact timestamps!
    if (spec.coupledPartnerID && !processed.has(spec.coupledPartnerID)) {
      const partner = CHANNEL_BY_ID[spec.coupledPartnerID];
      if (partner) {
        processed.add(spec.id);
        processed.add(partner.id);
        const xs = scrubGlitches(
          times,
          samples.map((s) => readPoseScalar(s.pose, spec.id)),
          spec.glitchJumpThreshold,
          false,
        );
        const ys = scrubGlitches(
          times,
          samples.map((s) => readPoseScalar(s.pose, partner.id)),
          partner.glitchJumpThreshold,
          false,
        );
        const deadzone = spec.simplifyEpsilon * 0.85;
        const active = xs.some((x, i) => Math.hypot(x - spec.defaultValue, ys[i] - partner.defaultValue) > deadzone);
        if (!active) continue;

        const keep =
          strength <= 0.01
            ? Array.from({ length: times.length }, (_, i) => i)
            : rdpIndices2D(times, xs, ys, spec.simplifyEpsilon * strength);

        const keysX: ScalarKeyframe[] = keep.map((i) => ({
          id: crypto.randomUUID(),
          time: quantizeTime(clip, times[i], true),
          value: xs[i],
          easing: "easeInOut",
        }));
        const keysY: ScalarKeyframe[] = keep.map((i) => ({
          id: crypto.randomUUID(),
          time: quantizeTime(clip, times[i], true),
          value: ys[i],
          easing: "easeInOut",
        }));
        clip.scalarTracks[spec.id] = dedupeScalar([...(clip.scalarTracks[spec.id] ?? []), ...keysX]);
        clip.scalarTracks[partner.id] = dedupeScalar([...(clip.scalarTracks[partner.id] ?? []), ...keysY]);
        continue;
      }
    }

    processed.add(spec.id);
    let vals = samples.map((s) => readPoseScalar(s.pose, spec.id));
    if (spec.isAngle) vals = unwrapAngles(vals);
    const isStageDraggedRoot =
      hasStageDragRoot && (spec.id === CH.rootX || spec.id === CH.rootY);
    if (!isStageDraggedRoot) {
      vals = scrubGlitches(times, vals, spec.glitchJumpThreshold, spec.isBlinkPeakProtected);
    }

    const deadzone = spec.simplifyEpsilon * 0.85;
    const minV = Math.min(...vals);
    const maxV = Math.max(...vals);
    const hadPriorKeysInRange =
      overdub &&
      Boolean(
        baseClip.scalarTracks[spec.id]?.some((k) => k.time >= tStart - 0.01 && k.time <= tEnd + 0.01),
      );
    if (
      !hadPriorKeysInRange &&
      Math.abs(minV - spec.defaultValue) <= deadzone &&
      Math.abs(maxV - spec.defaultValue) <= deadzone
    ) {
      continue;
    }

    let keep =
      strength <= 0.01
        ? Array.from({ length: times.length }, (_, i) => i)
        : rdpIndices1D(times, vals, spec.simplifyEpsilon * strength);

    // Protect blink peaks!
    if (spec.isBlinkPeakProtected && keep.length < times.length) {
      const keepSet = new Set(keep);
      for (let i = 1; i < vals.length - 1; i++) {
        if (vals[i] > 0.45 && vals[i] >= vals[i - 1] && vals[i] >= vals[i + 1]) {
          keepSet.add(i);
        }
      }
      keep = [...keepSet].sort((a, b) => a - b);
    }

    const outKeys: ScalarKeyframe[] = keep.map((i) => ({
      id: crypto.randomUUID(),
      time: quantizeTime(clip, times[i], true),
      value: vals[i],
      easing: "easeInOut",
    }));
    clip.scalarTracks[spec.id] = dedupeScalar([...(clip.scalarTracks[spec.id] ?? []), ...outKeys]);
  }

  return clip;
}

export function simplifyExistingClip(
  clip: AnimationClip,
  strength: number,
  onlyKeyIDs?: Set<string> | null,
): AnimationClip {
  const next = cloneClip(clip);
  if (strength <= 0.01) return next;

  const filterSelected = Boolean(onlyKeyIDs && onlyKeyIDs.size > 0);
  const processed = new Set<string>();

  for (const ch of Object.keys(next.scalarTracks)) {
    if (processed.has(ch)) continue;
    const spec = CHANNEL_BY_ID[ch];
    const keys = next.scalarTracks[ch];
    if (!spec || !keys || keys.length < 3) {
      processed.add(ch);
      continue;
    }

    // Joint 2D simplification when coupled partner (e.g. ikX + ikY) shares identical timestamps
    const partnerID = spec.coupledPartnerID;
    const partnerSpec = partnerID ? CHANNEL_BY_ID[partnerID] : undefined;
    const partnerKeys = partnerID ? next.scalarTracks[partnerID] : undefined;
    const canCouple =
      Boolean(partnerID && partnerSpec && partnerKeys && !processed.has(partnerID)) &&
      partnerKeys!.length === keys.length &&
      keys.every((k, i) => Math.abs(k.time - partnerKeys![i].time) < 1e-3);

    if (canCouple && partnerID && partnerSpec && partnerKeys) {
      processed.add(ch);
      processed.add(partnerID);
      const times = keys.map((k) => k.time);
      const xs = keys.map((k) => k.value);
      const ys = partnerKeys.map((k) => k.value);
      const keepIdx = new Set(rdpIndices2D(times, xs, ys, spec.simplifyEpsilon * strength));
      // Always keep endpoints, hold keyframes, and unselected keyframes (when simplifying selection only)
      keepIdx.add(0);
      keepIdx.add(keys.length - 1);
      for (let i = 0; i < keys.length; i++) {
        if (keys[i].easing === "hold" || partnerKeys[i].easing === "hold") {
          keepIdx.add(i);
        }
        if (filterSelected && !onlyKeyIDs!.has(keys[i].id) && !onlyKeyIDs!.has(partnerKeys[i].id)) {
          keepIdx.add(i);
        }
      }
      const sorted = [...keepIdx].sort((a, b) => a - b);
      next.scalarTracks[ch] = sorted.map((i) => keys[i]);
      next.scalarTracks[partnerID] = sorted.map((i) => partnerKeys[i]);
      continue;
    }

    processed.add(ch);
    const times = keys.map((k) => k.time);
    const rawVals = keys.map((k) => k.value);
    const vals = spec.isAngle ? unwrapAngles(rawVals) : rawVals;
    const keepIdx = new Set(rdpIndices1D(times, vals, spec.simplifyEpsilon * strength));
    keepIdx.add(0);
    keepIdx.add(keys.length - 1);
    for (let i = 0; i < keys.length; i++) {
      if (keys[i].easing === "hold") keepIdx.add(i);
      if (
        spec.isBlinkPeakProtected &&
        i > 0 &&
        i < vals.length - 1 &&
        vals[i] > 0.45 &&
        vals[i] >= vals[i - 1] &&
        vals[i] >= vals[i + 1]
      ) {
        keepIdx.add(i);
      }
      if (filterSelected && !onlyKeyIDs!.has(keys[i].id)) {
        keepIdx.add(i);
      }
    }
    const sorted = [...keepIdx].sort((a, b) => a - b);
    next.scalarTracks[ch] = sorted.map((i) => keys[i]);
  }

  return next;
}

export function subTrackForStageSlot(slot: PuppetPartSlot): AnimationSubTrack | undefined {
  const normalized: PuppetPartSlot =
    slot === "leftHandBack" ? "leftHand" : slot === "rightHandBack" ? "rightHand" : slot;
  // Prefer the dedicated per-part fine-tune subtrack when clicking a specific body part on stage
  const exactFine = ANIMATION_SUBTRACKS.find(
    (s) => !s.isPrimaryControl && s.associatedSlot === normalized,
  );
  if (exactFine) return exactFine;
  return ANIMATION_SUBTRACKS.find((s) => s.associatedSlot === normalized);
}

export function deglitchClip(clip: AnimationClip, strength = 1.0): { clip: AnimationClip; removed: number } {
  const next = cloneClip(clip);
  let removed = 0;
  for (const [ch, keys] of Object.entries(next.scalarTracks)) {
    const spec = CHANNEL_BY_ID[ch];
    if (!spec || spec.isBlinkPeakProtected || keys.length < 3) continue;
    const thresh = spec.glitchJumpThreshold / Math.max(0.4, strength);
    const kept: ScalarKeyframe[] = [keys[0]];
    for (let i = 1; i < keys.length - 1; i++) {
      const prev = kept[kept.length - 1];
      const cur = keys[i];
      const nxt = keys[i + 1];
      const dtTotal = nxt.time - prev.time;
      const frac = (cur.time - prev.time) / Math.max(1e-5, dtTotal);
      const expected = prev.value + (nxt.value - prev.value) * frac;
      const dev = Math.abs(cur.value - expected);
      if (dtTotal < 0.25 && dev > thresh) {
        removed += 1;
        continue;
      }
      kept.push(cur);
    }
    kept.push(keys[keys.length - 1]);
    next.scalarTracks[ch] = kept;
  }
  return { clip: next, removed };
}

// ── React Hook: useAnimationController ──

export interface AnimationController {
  clips: AnimationClip[];
  activeClip: AnimationClip;
  activeClipID: string;
  sourceMode: TimelineSourceMode;
  setSourceMode: (m: TimelineSourceMode) => void;
  stageEditMode: StageEditMode;
  setStageEditMode: (m: StageEditMode) => void;
  isPlaying: boolean;
  setIsPlaying: (v: boolean) => void;
  isRecording: boolean;
  recordCountdown: number;
  autoKeyEnabled: boolean;
  setAutoKeyEnabled: (v: boolean) => void;
  onionSkinEnabled: boolean;
  setOnionSkinEnabled: (v: boolean) => void;
  showCurveEditor: boolean;
  setShowCurveEditor: (v: boolean) => void;
  expandedGroups: Set<AnimationGroupID>;
  toggleGroupExpanded: (g: AnimationGroupID) => void;
  expandGroup: (g: AnimationGroupID) => void;
  toggleAllGroupsExpanded: () => void;
  selectedSubTrackID: string;
  setSelectedSubTrackID: (id: string) => void;
  selectedKeyframeIDs: Set<string>;
  setSelectedKeyframeIDs: React.Dispatch<React.SetStateAction<Set<string>>>;
  simplifyPreset: SimplifyPreset;
  simplifyStrength: number;
  hasRawTake: boolean;
  simplifyBaselineKeyCount: number | null;
  canUndo: boolean;
  canRedo: boolean;

  /** High-frequency 60Hz ref (observed by Canvas & playhead without re-rendering Dope Sheet!) */
  playheadTimeRef: React.MutableRefObject<number>;
  /** Subscribe to 60Hz playhead updates */
  subscribePlayhead: (fn: (t: number) => void) => () => void;
  setPlayheadTime: (t: number) => void;

  mutateActiveClip: (mutate: (draft: AnimationClip) => void, recordUndo?: boolean) => void;
  pushUndoSnapshot: (snapshot: AnimationClip) => void;
  replaceActiveClipLive: (next: AnimationClip) => void;
  undo: () => void;
  redo: () => void;

  selectClip: (id: string) => void;
  addNewClip: () => void;
  duplicateActiveClip: () => void;
  deleteActiveClip: () => void;
  syncFromRigClips: (clips?: AnimationClip[], activeID?: string) => void;

  jumpToStart: () => void;
  jumpToEnd: () => void;
  stepFrame: (delta: number) => void;
  jumpToAdjacentKeyframe: (forward: boolean) => void;
  jumpToAdjacentKeyframeInSelectedTrack: (forward: boolean) => void;
  selectAllKeyframes: () => number;
  copySelectedKeyframes: () => number;
  pasteKeyframesAtPlayhead: () => number;
  makeActiveClipSeamlessLoop: () => number;
  trimActiveClipToKeyframes: (shiftStartToZero?: boolean) => { trimmed: boolean; newDuration: number };
  deleteSelectedKeyframes: () => number;

  beginRecording: (overdub: boolean) => void;
  appendRecordedSample: (sample: Omit<RawTakeSample, "time">) => void;
  stopRecordingAndSimplify: () => number;
  startCountdownRecord: (seconds: number, overdub: boolean) => void;
  beginSimplifySession: () => void;
  endSimplifySession: () => void;
  applySimplify: (strength: number, preset?: SimplifyPreset, onlySelected?: boolean) => void;
  resimplifyFromRawTake: (strength: number, preset?: SimplifyPreset) => void;
  deglitchActiveClip: (strength?: number) => number;

  exportActiveClipJson: () => void;
  importClipFromFile: (file: File) => Promise<void>;
}

export function useAnimationController(
  initialClips?: AnimationClip[],
  initialActiveId?: string,
  onClipsChanged?: (clips: AnimationClip[], activeID: string) => void,
): AnimationController {
  const [clips, setClips] = useState<AnimationClip[]>(() =>
    initialClips && initialClips.length > 0 ? initialClips : [createDefaultClip("Take 1")],
  );
  const [activeClipID, setActiveClipID] = useState<string>(
    () => initialActiveId || clips[0].id,
  );
  const [sourceMode, setSourceMode] = useState<TimelineSourceMode>("live");
  const [stageEditMode, setStageEditMode] = useState<StageEditMode>("rigSetup");
  const [isPlaying, setIsPlaying] = useState(false);
  const [isRecording, setIsRecording] = useState(false);
  const [recordCountdown, setRecordCountdown] = useState(0);
  const [autoKeyEnabled, setAutoKeyEnabled] = useState(true);
  const [onionSkinEnabled, setOnionSkinEnabled] = useState(false);
  const [showCurveEditor, setShowCurveEditor] = useState(false);
  const [expandedGroups, setExpandedGroups] = useState<Set<AnimationGroupID>>(
    () => new Set(["headFace", "leftArm", "rightArm"]),
  );
  const [selectedSubTrackID, setSelectedSubTrackID] = useState("leftArm.ik");
  const [selectedKeyframeIDs, setSelectedKeyframeIDs] = useState<Set<string>>(() => new Set());
  const [simplifyPreset, setSimplifyPreset] = useState<SimplifyPreset>("balanced");
  const [simplifyStrength, setSimplifyStrength] = useState<number>(1.6);
  const [hasRawTake, setHasRawTake] = useState(false);
  const [simplifyBaselineKeyCount, setSimplifyBaselineKeyCount] = useState<number | null>(null);
  const [undoVer, setUndoVer] = useState(0);

  const playheadTimeRef = useRef<number>(0);
  const listenersRef = useRef<Set<(t: number) => void>>(new Set());
  const undoStackRef = useRef<AnimationClip[]>([]);
  const redoStackRef = useRef<AnimationClip[]>([]);
  const rawTakeSamplesRef = useRef<RawTakeSample[]>([]);
  const rawTakeBaseClipRef = useRef<AnimationClip | null>(null);
  const rawTakeOverdubRef = useRef<boolean>(false);
  const simplifySessionBaseRef = useRef<AnimationClip | null>(null);
  const simplifySessionPushedUndoRef = useRef<boolean>(false);
  const clipboardRef = useRef<{
    baseTime: number;
    scalar: { ch: string; key: ScalarKeyframe }[];
    discrete: { ch: string; key: DiscreteKeyframe }[];
  } | null>(null);
  const recStartPerfRef = useRef<number>(0);
  const recStartTimeRef = useRef<number>(0);
  const recOverdubEndLimitRef = useRef<number | null>(null);
  const stopRecordingRef = useRef<(() => number) | null>(null);
  const countdownIntervalRef = useRef<number | null>(null);

  const clipsRef = useRef(clips);
  clipsRef.current = clips;
  const activeIdRef = useRef(activeClipID);
  activeIdRef.current = activeClipID;
  const onClipsChangedRef = useRef(onClipsChanged);
  onClipsChangedRef.current = onClipsChanged;

  const activeClip =
    clips.find((c) => c.id === activeClipID) ?? clips[0] ?? createDefaultClip("Take 1");
  const activeClipRef = useRef(activeClip);
  activeClipRef.current = activeClip;

  const emitPlayhead = useCallback((t: number) => {
    playheadTimeRef.current = Math.max(0, t);
    for (const fn of listenersRef.current) fn(playheadTimeRef.current);
  }, []);

  const subscribePlayhead = useCallback((fn: (t: number) => void) => {
    listenersRef.current.add(fn);
    return () => {
      listenersRef.current.delete(fn);
    };
  }, []);

  // 60Hz Playback loop (updates ONLY playheadTimeRef & subscribers — zero React tree re-renders!)
  useEffect(() => {
    if (!isPlaying || isRecording) return;
    let rafId = 0;
    let lastTs = performance.now();
    const tick = (now: number) => {
      const dt = Math.min(0.1, (now - lastTs) / 1000);
      lastTs = now;
      const clip = activeClipRef.current;
      const loopStart = clip.loopIn ?? 0;
      const loopEnd = clip.loopOut ?? clip.duration;
      let nextT = playheadTimeRef.current + dt;
      if (nextT >= loopEnd) {
        if (clip.loop) {
          nextT = loopStart + ((nextT - loopStart) % Math.max(0.05, loopEnd - loopStart));
        } else {
          nextT = loopEnd;
          emitPlayhead(nextT);
          setIsPlaying(false);
          return;
        }
      }
      emitPlayhead(nextT);
      rafId = requestAnimationFrame(tick);
    };
    rafId = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(rafId);
  }, [isPlaying, isRecording, emitPlayhead]);

  useEffect(() => {
    return () => {
      if (countdownIntervalRef.current !== null) {
        window.clearInterval(countdownIntervalRef.current);
      }
    };
  }, []);

  const commitClips = useCallback((nextClips: AnimationClip[], nextActiveId?: string) => {
    const resolvedId = nextActiveId ?? activeIdRef.current;
    setClips(nextClips);
    if (nextActiveId) setActiveClipID(nextActiveId);
    onClipsChangedRef.current?.(nextClips, resolvedId);
  }, []);

  const pushUndoSnapshot = useCallback((snapshot: AnimationClip) => {
    undoStackRef.current.push(cloneClip(snapshot));
    if (undoStackRef.current.length > 60) undoStackRef.current.shift();
    redoStackRef.current = [];
    setUndoVer((v) => v + 1);
  }, []);

  const invalidateRawTake = useCallback(() => {
    if (rawTakeSamplesRef.current.length > 0 || rawTakeBaseClipRef.current !== null) {
      rawTakeSamplesRef.current = [];
      rawTakeBaseClipRef.current = null;
      setHasRawTake(false);
    }
    simplifySessionBaseRef.current = null;
    simplifySessionPushedUndoRef.current = false;
    setSimplifyBaselineKeyCount(null);
  }, []);

  const replaceActiveClipInternal = useCallback(
    (next: AnimationClip) => {
      const nextClips = clipsRef.current.map((c) => (c.id === activeIdRef.current ? next : c));
      commitClips(nextClips);
    },
    [commitClips],
  );

  const replaceActiveClipLive = useCallback(
    (next: AnimationClip) => {
      // Any direct clip edit (drag, stretch, curve edit) invalidates any old raw-take buffer
      // so Simplify NEVER reverts manual edits back to an old recording!
      invalidateRawTake();
      replaceActiveClipInternal(next);
    },
    [invalidateRawTake, replaceActiveClipInternal],
  );

  const mutateActiveClip = useCallback(
    (mutate: (draft: AnimationClip) => void, recordUndo = true) => {
      const cur = activeClipRef.current;
      if (recordUndo) {
        pushUndoSnapshot(cur);
        invalidateRawTake();
      }
      const draft = cloneClip(cur);
      mutate(draft);
      replaceActiveClipInternal(draft);
    },
    [pushUndoSnapshot, invalidateRawTake, replaceActiveClipInternal],
  );

  const undo = useCallback(() => {
    const prev = undoStackRef.current.pop();
    if (!prev) return;
    invalidateRawTake();
    redoStackRef.current.push(cloneClip(activeClipRef.current));
    replaceActiveClipInternal(prev);
    setUndoVer((v) => v + 1);
  }, [invalidateRawTake, replaceActiveClipInternal]);

  const redo = useCallback(() => {
    const next = redoStackRef.current.pop();
    if (!next) return;
    invalidateRawTake();
    undoStackRef.current.push(cloneClip(activeClipRef.current));
    replaceActiveClipInternal(next);
    setUndoVer((v) => v + 1);
  }, [invalidateRawTake, replaceActiveClipInternal]);

  const selectClip = useCallback(
    (id: string) => {
      setIsPlaying(false);
      invalidateRawTake();
      setActiveClipID(id);
      setSelectedKeyframeIDs(new Set());
      emitPlayhead(0);
      onClipsChangedRef.current?.(clipsRef.current, id);
    },
    [emitPlayhead, invalidateRawTake],
  );

  const addNewClip = useCallback(() => {
    invalidateRawTake();
    const next = createDefaultClip(`Take ${clipsRef.current.length + 1}`);
    const nextClips = [...clipsRef.current, next];
    setSelectedKeyframeIDs(new Set());
    emitPlayhead(0);
    commitClips(nextClips, next.id);
  }, [commitClips, emitPlayhead, invalidateRawTake]);

  const duplicateActiveClip = useCallback(() => {
    invalidateRawTake();
    const dup = cloneClip(activeClipRef.current);
    dup.id = crypto.randomUUID();
    dup.name = `${dup.name} Copy`;
    const nextClips = [...clipsRef.current, dup];
    commitClips(nextClips, dup.id);
  }, [commitClips, invalidateRawTake]);

  const deleteActiveClip = useCallback(() => {
    if (clipsRef.current.length <= 1) {
      mutateActiveClip((d) => {
        d.scalarTracks = {};
        d.discreteTracks = {};
      }, true);
      setSelectedKeyframeIDs(new Set());
      return;
    }
    const nextClips = clipsRef.current.filter((c) => c.id !== activeIdRef.current);
    setSelectedKeyframeIDs(new Set());
    commitClips(nextClips, nextClips[0].id);
  }, [commitClips, mutateActiveClip]);

  const syncFromRigClips = useCallback(
    (incoming?: AnimationClip[], incomingActiveId?: string) => {
      const next =
        incoming && incoming.length > 0 ? incoming.map(cloneClip) : [createDefaultClip("Take 1")];
      const nextId =
        incomingActiveId && next.some((c) => c.id === incomingActiveId)
          ? incomingActiveId
          : next[0].id;
      undoStackRef.current = [];
      redoStackRef.current = [];
      invalidateRawTake();
      setClips(next);
      setActiveClipID(nextId);
      setSelectedKeyframeIDs(new Set());
      emitPlayhead(0);
      setUndoVer((v) => v + 1);
    },
    [emitPlayhead],
  );

  const jumpToStart = useCallback(() => {
    setIsPlaying(false);
    if (sourceMode === "live") setSourceMode("timeline");
    emitPlayhead(activeClipRef.current.loopIn ?? 0);
  }, [sourceMode, emitPlayhead]);

  const jumpToEnd = useCallback(() => {
    setIsPlaying(false);
    if (sourceMode === "live") setSourceMode("timeline");
    emitPlayhead(activeClipRef.current.loopOut ?? activeClipRef.current.duration);
  }, [sourceMode, emitPlayhead]);

  const stepFrame = useCallback(
    (delta: number) => {
      setIsPlaying(false);
      if (sourceMode === "live") setSourceMode("timeline");
      const clip = activeClipRef.current;
      const step = 1 / Math.max(1, clip.fps);
      const next = Math.max(0, Math.min(clip.duration, playheadTimeRef.current + delta * step));
      emitPlayhead(quantizeTime(clip, next, true));
    },
    [sourceMode, emitPlayhead],
  );

  const jumpToAdjacentKeyframe = useCallback(
    (forward: boolean) => {
      setIsPlaying(false);
      if (sourceMode === "live") setSourceMode("timeline");
      const t = nearestKeyframeTime(activeClipRef.current, playheadTimeRef.current, forward);
      if (t !== null) emitPlayhead(t);
    },
    [sourceMode, emitPlayhead],
  );

  const jumpToAdjacentKeyframeInSelectedTrack = useCallback(
    (forward: boolean) => {
      setIsPlaying(false);
      if (sourceMode === "live") setSourceMode("timeline");
      const sub =
        ANIMATION_SUBTRACKS.find((s) => s.id === selectedSubTrackID) ?? ANIMATION_SUBTRACKS[0];
      if (!sub) return;
      const t = nearestKeyframeTimeInChannels(
        activeClipRef.current,
        sub.channelIDs,
        playheadTimeRef.current,
        forward,
      );
      if (t !== null) emitPlayhead(t);
    },
    [sourceMode, selectedSubTrackID, emitPlayhead],
  );

  const selectAllKeyframes = useCallback(() => {
    const all = allClipKeyframeIDs(activeClipRef.current);
    setSelectedKeyframeIDs(all);
    return all.size;
  }, []);

  const copySelectedKeyframes = useCallback(() => {
    const clip = activeClipRef.current;
    const ids = selectedKeyframeIDs;
    if (ids.size === 0) return 0;
    const scalar: { ch: string; key: ScalarKeyframe }[] = [];
    const discrete: { ch: string; key: DiscreteKeyframe }[] = [];
    let minT = Infinity;
    for (const [ch, keys] of Object.entries(clip.scalarTracks)) {
      for (const k of keys) {
        if (ids.has(k.id)) {
          minT = Math.min(minT, k.time);
          scalar.push({
            ch,
            key: { ...k, handles: k.handles ? { ...k.handles } : undefined },
          });
        }
      }
    }
    for (const [ch, keys] of Object.entries(clip.discreteTracks)) {
      for (const k of keys) {
        if (ids.has(k.id)) {
          minT = Math.min(minT, k.time);
          discrete.push({ ch, key: { ...k } });
        }
      }
    }
    const total = scalar.length + discrete.length;
    if (total === 0) return 0;
    clipboardRef.current = { baseTime: Number.isFinite(minT) ? minT : 0, scalar, discrete };
    return total;
  }, [selectedKeyframeIDs]);

  const pasteKeyframesAtPlayhead = useCallback(() => {
    const cb = clipboardRef.current;
    if (!cb) return 0;
    const targetBase = playheadTimeRef.current;
    const pastedIDs = new Set<string>();
    mutateActiveClip((clip) => {
      let maxT = clip.duration;
      for (const item of cb.scalar) {
        const nt = quantizeTime(clip, targetBase + (item.key.time - cb.baseTime), true);
        if (nt > maxT) maxT = nt;
        const id = crypto.randomUUID();
        pastedIDs.add(id);
        const cloned: ScalarKeyframe = {
          ...item.key,
          id,
          time: nt,
          handles: item.key.handles ? { ...item.key.handles } : undefined,
        };
        clip.scalarTracks[item.ch] = dedupeScalar([...(clip.scalarTracks[item.ch] ?? []), cloned]);
      }
      for (const item of cb.discrete) {
        const nt = quantizeTime(clip, targetBase + (item.key.time - cb.baseTime), true);
        if (nt > maxT) maxT = nt;
        const id = crypto.randomUUID();
        pastedIDs.add(id);
        const cloned: DiscreteKeyframe = { ...item.key, id, time: nt };
        clip.discreteTracks[item.ch] = dedupeDiscrete([
          ...(clip.discreteTracks[item.ch] ?? []),
          cloned,
        ]);
      }
      clip.duration = maxT;
    }, true);
    if (pastedIDs.size > 0) setSelectedKeyframeIDs(pastedIDs);
    return pastedIDs.size;
  }, [mutateActiveClip]);

  const makeActiveClipSeamlessLoop = useCallback(() => {
    let stamped = 0;
    mutateActiveClip((clip) => {
      stamped = makeSeamlessLoop(clip);
    }, true);
    return stamped;
  }, [mutateActiveClip]);

  const trimActiveClipToKeyframes = useCallback(
    (shiftStartToZero = true) => {
      let res = { trimmed: false, newDuration: activeClipRef.current.duration };
      mutateActiveClip((clip) => {
        res = trimClipToKeyframes(clip, shiftStartToZero);
      }, true);
      if (res.trimmed && playheadTimeRef.current > res.newDuration) {
        emitPlayhead(res.newDuration);
      }
      return res;
    },
    [mutateActiveClip, emitPlayhead],
  );

  const deleteSelectedKeyframes = useCallback(() => {
    const ids = selectedKeyframeIDs;
    if (ids.size === 0) return 0;
    const count = ids.size;
    mutateActiveClip((d) => deleteKeyframesByIds(d, ids), true);
    setSelectedKeyframeIDs(new Set());
    return count;
  }, [selectedKeyframeIDs, mutateActiveClip]);

  const beginRecording = useCallback(
    (overdub: boolean) => {
      setIsPlaying(false);
      rawTakeSamplesRef.current = [];
      const base = cloneClip(activeClipRef.current);
      rawTakeBaseClipRef.current = base;
      rawTakeOverdubRef.current = overdub;
      recStartPerfRef.current = performance.now();
      const clipEnd = base.loopOut ?? base.duration;
      const clipStart = base.loopIn ?? 0;
      // If playhead is already at/past the end of the clip when starting Overdub, wrap cleanly back to start
      // so we overdub OVER the existing animation rather than appending a new tail after it!
      let startT = overdub ? playheadTimeRef.current : 0;
      if (overdub && startT >= clipEnd - 0.08) {
        startT = clipStart;
      }
      recStartTimeRef.current = startT;
      emitPlayhead(startT);
      // When overdubbing an existing populated clip from inside its range, stop cleanly at clipEnd
      // so the clip length stays locked and doesn't accidentally append past the end.
      const hasExistingKeys = getTotalKeyframeCount(base) > 0;
      recOverdubEndLimitRef.current =
        overdub && hasExistingKeys && startT < clipEnd - 0.1 ? clipEnd : null;
      setSourceMode(overdub ? "overdub" : "live");
      setIsRecording(true);
    },
    [emitPlayhead],
  );

  const appendRecordedSample = useCallback(
    (sample: Omit<RawTakeSample, "time">) => {
      const elapsed = (performance.now() - recStartPerfRef.current) / 1000;
      const rawT = recStartTimeRef.current + Math.max(0, elapsed);
      const endLimit = recOverdubEndLimitRef.current;
      const hitEnd = endLimit !== null && rawT >= endLimit;
      const t = hitEnd && endLimit !== null ? endLimit : rawT;
      const list = rawTakeSamplesRef.current;
      if (!hitEnd && list.length > 0 && t - list[list.length - 1].time < 1 / 35) return;
      list.push({ time: t, ...sample });
      emitPlayhead(t);
      if (hitEnd) {
        recOverdubEndLimitRef.current = null;
        stopRecordingRef.current?.();
      }
    },
    [emitPlayhead],
  );

  const stopRecordingAndSimplify = useCallback(() => {
    recOverdubEndLimitRef.current = null;
    setIsRecording(false);
    const samples = rawTakeSamplesRef.current;
    const base = rawTakeBaseClipRef.current ?? activeClipRef.current;
    if (samples.length === 0) return 0;
    pushUndoSnapshot(base);
    const armed = getArmedGroupSet(base);
    const simplified = simplifyRecordedTake(
      samples,
      base,
      simplifyStrength,
      armed,
      rawTakeOverdubRef.current,
    );
    replaceActiveClipInternal(simplified);
    simplifySessionBaseRef.current = null;
    simplifySessionPushedUndoRef.current = false;
    setSimplifyBaselineKeyCount(null);
    setHasRawTake(true);
    setSourceMode("timeline");
    setStageEditMode("animate");
    emitPlayhead(0);
    return getTotalKeyframeCount(simplified);
  }, [simplifyStrength, pushUndoSnapshot, replaceActiveClipInternal, emitPlayhead]);
  stopRecordingRef.current = stopRecordingAndSimplify;

  const startCountdownRecord = useCallback(
    (seconds: number, overdub: boolean) => {
      if (countdownIntervalRef.current !== null) {
        window.clearInterval(countdownIntervalRef.current);
      }
      let rem = Math.max(5, Math.round(seconds));
      setRecordCountdown(rem);
      countdownIntervalRef.current = window.setInterval(() => {
        rem -= 1;
        if (rem <= 0) {
          if (countdownIntervalRef.current !== null) {
            window.clearInterval(countdownIntervalRef.current);
            countdownIntervalRef.current = null;
          }
          setRecordCountdown(0);
          beginRecording(overdub);
        } else {
          setRecordCountdown(rem);
        }
      }, 1000);
    },
    [beginRecording],
  );

  const beginSimplifySession = useCallback(() => {
    const snap = cloneClip(activeClipRef.current);
    simplifySessionBaseRef.current = snap;
    simplifySessionPushedUndoRef.current = false;
    setSimplifyBaselineKeyCount(getTotalKeyframeCount(snap));
  }, []);

  const endSimplifySession = useCallback(() => {
    simplifySessionBaseRef.current = null;
    simplifySessionPushedUndoRef.current = false;
    setSimplifyBaselineKeyCount(null);
  }, []);

  const applySimplify = useCallback(
    (strength: number, preset?: SimplifyPreset, onlySelected = false) => {
      setSimplifyStrength(strength);
      if (preset) setSimplifyPreset(preset);

      if (!simplifySessionBaseRef.current) {
        const snap = cloneClip(activeClipRef.current);
        simplifySessionBaseRef.current = snap;
        setSimplifyBaselineKeyCount(getTotalKeyframeCount(snap));
      }
      if (!simplifySessionPushedUndoRef.current) {
        pushUndoSnapshot(simplifySessionBaseRef.current);
        simplifySessionPushedUndoRef.current = true;
      }

      // Only use the raw take buffer if literally NO manual edits have happened since Stop Recording
      // AND the user is simplifying the whole clip (not just selected keyframes).
      const samples = rawTakeSamplesRef.current;
      const rawBase = rawTakeBaseClipRef.current;
      if (!onlySelected && samples.length > 0 && rawBase) {
        const armed = getArmedGroupSet(rawBase);
        const next = simplifyRecordedTake(
          samples,
          rawBase,
          strength,
          armed,
          rawTakeOverdubRef.current,
        );
        replaceActiveClipInternal(next);
        return;
      }

      // Always simplify strictly from the CURRENT timeline clip snapshot (never resurrecting old takes!)
      const sessionBase = simplifySessionBaseRef.current;
      const keyFilter =
        onlySelected && selectedKeyframeIDs.size > 0 ? selectedKeyframeIDs : null;
      const next = simplifyExistingClip(sessionBase, strength, keyFilter);
      replaceActiveClipInternal(next);
    },
    [pushUndoSnapshot, replaceActiveClipInternal, selectedKeyframeIDs],
  );

  const resimplifyFromRawTake = useCallback(
    (strength: number, preset?: SimplifyPreset) => {
      applySimplify(strength, preset, false);
    },
    [applySimplify],
  );

  const deglitchActiveClip = useCallback(
    (strength = 1.0) => {
      const cur = activeClipRef.current;
      const res = deglitchClip(cur, strength);
      if (res.removed > 0) {
        pushUndoSnapshot(cur);
        invalidateRawTake();
        replaceActiveClipInternal(res.clip);
      }
      return res.removed;
    },
    [pushUndoSnapshot, invalidateRawTake, replaceActiveClipInternal],
  );

  const exportActiveClipJson = useCallback(() => {
    const clip = activeClipRef.current;
    const pkg: AnimationClipPackage = { formatVersion: 1, clip };
    const blob = new Blob([JSON.stringify(pkg, null, 2)], { type: "application/json" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    const safe = (clip.name || "animation").replace(/[^a-zA-Z0-9_\- ]/g, "").trim() || "animation";
    a.href = url;
    a.download = `${safe}.puppetanim.json`;
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    URL.revokeObjectURL(url);
  }, []);

  const importClipFromFile = useCallback(
    async (file: File) => {
      const text = await file.text();
      const parsed = JSON.parse(text) as AnimationClipPackage | AnimationClip;
      const incoming = "clip" in parsed && parsed.clip ? parsed.clip : (parsed as AnimationClip);
      if (!incoming || !incoming.scalarTracks) {
        throw new Error("Invalid .puppetanim.json clip format");
      }
      const imported: AnimationClip = {
        ...cloneClip(incoming),
        id: crypto.randomUUID(),
        name: incoming.name || file.name.replace(/\.puppetanim\.json$/i, ""),
      };
      const nextClips = [...clipsRef.current, imported];
      invalidateRawTake();
      setSourceMode("timeline");
      setStageEditMode("animate");
      emitPlayhead(0);
      commitClips(nextClips, imported.id);
    },
    [commitClips, emitPlayhead],
  );

  const toggleGroupExpanded = useCallback((g: AnimationGroupID) => {
    setExpandedGroups((prev) => {
      const next = new Set(prev);
      if (next.has(g)) next.delete(g);
      else next.add(g);
      return next;
    });
  }, []);

  const expandGroup = useCallback((g: AnimationGroupID) => {
    setExpandedGroups((prev) => {
      if (prev.has(g)) return prev;
      const next = new Set(prev);
      next.add(g);
      return next;
    });
  }, []);

  const toggleAllGroupsExpanded = useCallback(() => {
    setExpandedGroups((prev) =>
      prev.size === ALL_GROUP_IDS.length ? new Set() : new Set(ALL_GROUP_IDS),
    );
  }, []);

  void undoVer;

  return {
    clips,
    activeClip,
    activeClipID,
    sourceMode,
    setSourceMode,
    stageEditMode,
    setStageEditMode,
    isPlaying,
    setIsPlaying,
    isRecording,
    recordCountdown,
    autoKeyEnabled,
    setAutoKeyEnabled,
    onionSkinEnabled,
    setOnionSkinEnabled,
    showCurveEditor,
    setShowCurveEditor,
    expandedGroups,
    toggleGroupExpanded,
    expandGroup,
    toggleAllGroupsExpanded,
    selectedSubTrackID,
    setSelectedSubTrackID,
    selectedKeyframeIDs,
    setSelectedKeyframeIDs,
    simplifyPreset,
    simplifyStrength,
    hasRawTake,
    simplifyBaselineKeyCount,
    canUndo: undoStackRef.current.length > 0,
    canRedo: redoStackRef.current.length > 0,
    playheadTimeRef,
    subscribePlayhead,
    setPlayheadTime: emitPlayhead,
    mutateActiveClip,
    pushUndoSnapshot,
    replaceActiveClipLive,
    undo,
    redo,
    selectClip,
    addNewClip,
    duplicateActiveClip,
    deleteActiveClip,
    syncFromRigClips,
    jumpToStart,
    jumpToEnd,
    stepFrame,
    jumpToAdjacentKeyframe,
    jumpToAdjacentKeyframeInSelectedTrack,
    selectAllKeyframes,
    copySelectedKeyframes,
    pasteKeyframesAtPlayhead,
    makeActiveClipSeamlessLoop,
    trimActiveClipToKeyframes,
    deleteSelectedKeyframes,
    beginRecording,
    appendRecordedSample,
    stopRecordingAndSimplify,
    startCountdownRecord,
    beginSimplifySession,
    endSimplifySession,
    applySimplify,
    resimplifyFromRawTake,
    deglitchActiveClip,
    exportActiveClipJson,
    importClipFromFile,
  };
}

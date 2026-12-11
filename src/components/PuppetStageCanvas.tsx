import React, { useEffect, useRef, useState } from "react";
import {
  Maximize2,
  Minimize2,
  Crosshair,
  Timer,
  Snowflake,
  ZoomIn,
  ZoomOut,
  Pin,
  PersonStanding,
  Activity,
  Link2,
  RotateCw,
  ChevronDown,
  FolderOpen,
  FilePlus2,
  Save,
  UserRound,
  Anchor,
  Move,
} from "lucide-react";
import {
  getPin,
  SLOT_META_BY_ID,
  STAGE_BACKGROUNDS,
  type PuppetPartSlot,
  type PuppetRigState,
  type PuppetStageBackground,
  type PuppetStore,
} from "@/lib/puppetModel";
import {
  type CalibrationBaseline,
  type TrackedFrame,
  type TrackedHand,
} from "@/lib/trackingTypes";
import type { Landmark } from "@/lib/gestures";
import {
  CH,
  blendPoses,
  evaluateClipAt,
  extractPoseFromFrame,
  getArmedGroupSet,
  nearestKeyframeTime,
  setScalarKeyframe,
  subTrackForStageSlot,
  type AnimationController,
  type AnimationGroupID,
  type PuppetPose,
} from "@/lib/animationModel";
import { sendNdiRgbaFrame, type NdiBackgroundMode } from "@/lib/oscBridge";

interface Point {
  x: number;
  y: number;
}

/** 2D Affine Matrix [a, b, c, d, tx, ty] matching Canvas ctx.transform(a,b,c,d,tx,ty) & CGAffineTransform */
type Mat2D = [number, number, number, number, number, number];

function matIdentity(): Mat2D {
  return [1, 0, 0, 1, 0, 0];
}

/** Standard matrix product M = A * B (applies B to point first, then A — matches ctx.translate/rotate/scale chaining) */
function matMul(A: Mat2D, B: Mat2D): Mat2D {
  return [
    A[0] * B[0] + A[2] * B[1],
    A[1] * B[0] + A[3] * B[1],
    A[0] * B[2] + A[2] * B[3],
    A[1] * B[2] + A[3] * B[3],
    A[0] * B[4] + A[2] * B[5] + A[4],
    A[1] * B[4] + A[3] * B[5] + A[5],
  ];
}

/** Matches Swift's `m1.concatenating(m2)` -> applies m1 first, then m2 (`m2 * m1`) */
function matConcat(first: Mat2D, second: Mat2D): Mat2D {
  return matMul(second, first);
}

function matTranslate(m: Mat2D, tx: number, ty: number): Mat2D {
  return matMul(m, [1, 0, 0, 1, tx, ty]);
}

function matRotate(m: Mat2D, rad: number): Mat2D {
  const c = Math.cos(rad);
  const s = Math.sin(rad);
  return matMul(m, [c, s, -s, c, 0, 0]);
}

function matScale(m: Mat2D, sx: number, sy: number): Mat2D {
  return matMul(m, [sx, 0, 0, sy, 0, 0]);
}

function matApply(m: Mat2D, p: Point): Point {
  return {
    x: m[0] * p.x + m[2] * p.y + m[4],
    y: m[1] * p.x + m[3] * p.y + m[5],
  };
}

function matInvert(m: Mat2D): Mat2D {
  const det = m[0] * m[3] - m[1] * m[2];
  if (Math.abs(det) < 1e-8) return matIdentity();
  const invDet = 1 / det;
  const a = m[3] * invDet;
  const b = -m[1] * invDet;
  const c = -m[2] * invDet;
  const d = m[0] * invDet;
  const tx = -(a * m[4] + c * m[5]);
  const ty = -(b * m[4] + d * m[5]);
  return [a, b, c, d, tx, ty];
}

function applyMatToCtx(ctx: CanvasRenderingContext2D, m: Mat2D) {
  ctx.transform(m[0], m[1], m[2], m[3], m[4], m[5]);
}

function clamp(v: number, lo: number, hi: number): number {
  return Math.max(lo, Math.min(hi, v));
}

function lerp(a: number, b: number, t: number): number {
  return a + (b - a) * t;
}

function lerpAngle(a: number, b: number, t: number): number {
  let diff = ((b - a + Math.PI) % (Math.PI * 2)) - Math.PI;
  if (diff < -Math.PI) diff += Math.PI * 2;
  return a + diff * t;
}

function rotateVec(v: Point, angle: number): Point {
  const c = Math.cos(angle);
  const s = Math.sin(angle);
  return { x: v.x * c - v.y * s, y: v.x * s + v.y * c };
}

type HandleKind =
  | "topLeft"
  | "top"
  | "topRight"
  | "right"
  | "bottomRight"
  | "bottom"
  | "bottomLeft"
  | "left"
  | "rotate"
  | "moveBodyPart";

interface PlacedStagePart {
  slot: PuppetPartSlot;
  /** Pin-owning slot (differs from `slot` only for mirrored fallback limbs or back-of-hand swaps) */
  pinSlot?: PuppetPartSlot;
  image: HTMLImageElement | undefined;
  localW: number;
  localH: number;
  localToStage: Mat2D;
  boxW: number;
  boxH: number;
  boxToStage: Mat2D;
  pivotInBox: Point;
  draw: (ctx: CanvasRenderingContext2D) => void;
}

interface StageLayoutResult {
  parts: PlacedStagePart[]; // Ordered Back-to-Front (index 0 = backmost, last = frontmost)
  stagePins: { point: Point; color: string }[];
  trackedHandChains: { wristStage: Point; hand: TrackedHand; visualScale: number }[];
  groundAnkleY: number;
}

interface StageEditablePin {
  key: string;
  partSlot: PuppetPartSlot;
  pinSlot: PuppetPartSlot;
  pinId: string;
  name: string;
  trackedSourceLabel: string;
  x: number;
  y: number;
  viewPt: Point;
  isSelectedPart: boolean;
  isSelectedPin: boolean;
  localW: number;
  localH: number;
  viewXf: Mat2D;
}

interface TimelinePoseOverrides {
  rootOffset?: Point;
  torsoRollRad?: number;
  bodyTurn?: number;
  tailSwayRad?: number;
  suppressTailIdle?: boolean;
}

interface TransformDragSession {
  slot: PuppetPartSlot;
  handle: HandleKind;
  isAnimateKeyframe: boolean;
  didPushAnimUndo: boolean;
  startWidth: number;
  startHeight: number;
  startRotationDeg: number;
  startOffsetX: number;
  startOffsetY: number;
  startInvViewTransform: Mat2D;
  startBoxW: number;
  startBoxH: number;
  startPivotLocal: Point;
  startPivotView: Point;
  startDragView: Point;
  startDragAngle: number;
  stageH: number;
  scaleDelta: number;
}

interface PuppetStageCanvasProps {
  store: PuppetStore;
  frameRef: React.MutableRefObject<TrackedFrame>;
  calibration: CalibrationBaseline;
  countdownSeconds: number | null;
  poseCountdownDuration: number;
  onChangePoseCountdownDuration: (seconds: number) => void;
  onCalibrateNow: () => void;
  onStartCountdown: () => void;
  onOpenLoadRig: () => void;
  onOpenNewRig: () => void;
  anim?: AnimationController;
  isFullStage: boolean;
  onToggleFullStage: () => void;
  cleanFeed?: boolean;
  compact?: boolean;
  allowPartEditing?: boolean;
  ndiEnabled?: boolean;
  ndiBgMode?: NdiBackgroundMode;
}

type StageIKHandleKind = "torsoRoot" | "leftHand" | "rightHand" | "leftFoot" | "rightFoot";

interface StageIKHandlePos {
  kind: StageIKHandleKind;
  label: string;
  color: string;
  viewPt: Point;
  originStage: Point;
  spanStage: number;
}

function buildEffectiveFrameAndRigFromPose(
  pose: PuppetPose,
  rig: PuppetRigState,
  cal: CalibrationBaseline,
): { frame: TrackedFrame; rig: PuppetRigState } {
  const frameAspect = 16 / 9;
  const cx = 0.5;
  const shHalf = 0.11;
  const shY = 0.42;
  const camShoulderSpanNorm = 2 * shHalf * frameAspect;
  const realHeadCameraH = 0.085 * 2.8;
  // Exact inverse of computeStageLayout's camTotalArmReachStage / isoUnit so recorded & played reach match 1:1
  const armSpanNorm =
    cal.calibratedUpperArmLen &&
    cal.calibratedForearmLen &&
    cal.calibratedUpperArmLen + cal.calibratedForearmLen > 0.08
      ? cal.calibratedUpperArmLen + cal.calibratedForearmLen
      : Math.max(camShoulderSpanNorm * 1.48, realHeadCameraH * 1.85);
  const hipHalf = 0.08;
  const hipY = 0.62;
  const legSpanNorm = Math.max(0.24, camShoulderSpanNorm * 2.2);

  const poseLandmarks: Landmark[] = Array.from({ length: 33 }, () => ({
    x: 0.5,
    y: 0.5,
    z: 0,
    visibility: 0,
  }));
  const poseJointFresh: boolean[] = Array.from({ length: 33 }, () => false);

  // Shoulders (already mirrored screen space since computeStageLayout reads x directly!)
  const lShX = cx - shHalf;
  const rShX = cx + shHalf;
  const torsoTiltDy = Math.sin(pose.torsoRoll) * shHalf * frameAspect;
  poseLandmarks[11] = { x: lShX, y: shY - torsoTiltDy, z: 0, visibility: 1 };
  poseLandmarks[12] = { x: rShX, y: shY + torsoTiltDy, z: 0, visibility: 1 };
  poseJointFresh[11] = true;
  poseJointFresh[12] = true;

  const hands: TrackedHand[] = [];
  const addArm = (isLeft: boolean, arm: PuppetPose["leftArm"]) => {
    if (!arm.isActive) return;
    const sh = isLeft ? poseLandmarks[11] : poseLandmarks[12];
    const wx = sh.x + (arm.ikX * armSpanNorm) / frameAspect;
    const wy = sh.y + arm.ikY * armSpanNorm;
    const wrIdx = isLeft ? 15 : 16;
    const elIdx = isLeft ? 13 : 14;
    poseLandmarks[wrIdx] = { x: wx, y: wy, z: 0, visibility: 1 };
    poseJointFresh[wrIdx] = true;
    // Do NOT inject a synthetic midpoint poseElbow landmark (it creates a hard flip singularity near the hip).
    // Let solveTwoBoneIKElbow use the continuous human-physics pole + elbowPoleBias directly.
    poseJointFresh[elIdx] = false;

    const lms: Landmark[] = Array.from({ length: 21 }, () => ({ x: wx, y: wy, z: 0 }));
    hands.push({
      label: isLeft ? "L" : "R",
      landmarks: lms,
      wristAngle: arm.wristAngle,
      scale: arm.depthScale,
      palmFacingSign: arm.palmFlip,
      fingerCurls: [arm.fingerCurl, arm.fingerCurl, arm.fingerCurl, arm.fingerCurl, arm.fingerCurl],
      gesture: arm.gesture ?? "",
      gestureScore: 1,
      pinch: 0,
      isGhost: false,
      returnToRestBlend: 0,
      elbowPoleBias: arm.elbowPole,
    });
  };
  addArm(true, pose.leftArm);
  addArm(false, pose.rightArm);

  // Legs
  poseLandmarks[23] = { x: cx - hipHalf, y: hipY, z: 0, visibility: 1 };
  poseLandmarks[24] = { x: cx + hipHalf, y: hipY, z: 0, visibility: 1 };
  poseJointFresh[23] = true;
  poseJointFresh[24] = true;

  const addLeg = (isLeft: boolean, leg: PuppetPose["leftLeg"]) => {
    if (!leg.isActive) return;
    const hip = isLeft ? poseLandmarks[23] : poseLandmarks[24];
    const targetDxIso = leg.ikX * legSpanNorm;
    const targetDyIso = (0.92 + leg.ikY) * legSpanNorm;
    const thighN = legSpanNorm * 0.5;
    const shinN = legSpanNorm * 0.5;
    const rawD = Math.max(0.02 * legSpanNorm, Math.hypot(targetDxIso, targetDyIso));
    const clampedD = clamp(rawD, 0.06 * legSpanNorm, (thighN + shinN) * 0.992);
    const baseAng = Math.atan2(targetDyIso, targetDxIso);
    const cosA = clamp((thighN * thighN + clampedD * clampedD - shinN * shinN) / Math.max(1e-4, 2 * thighN * clampedD), -1, 1);
    const bend = Math.acos(cosA);
    const outSign = isLeft ? -1 : 1;
    const kPlus = { x: Math.cos(baseAng + bend) * thighN, y: Math.sin(baseAng + bend) * thighN };
    const kMinus = { x: Math.cos(baseAng - bend) * thighN, y: Math.sin(baseAng - bend) * thighN };
    const midX = Math.cos(baseAng) * clampedD * 0.5;
    const midY = Math.sin(baseAng) * clampedD * 0.5;
    const dotPlus = (kPlus.x - midX) * outSign * (leg.kneePole || 1) + (kPlus.y - midY) * 0.15;
    const dotMinus = (kMinus.x - midX) * outSign * (leg.kneePole || 1) + (kMinus.y - midY) * 0.15;
    const chosenK = dotPlus >= dotMinus ? kPlus : kMinus;

    const ax = hip.x + (Math.cos(baseAng) * clampedD) / frameAspect;
    const ay = hip.y + Math.sin(baseAng) * clampedD;
    const knIdx = isLeft ? 25 : 26;
    const anIdx = isLeft ? 27 : 28;
    poseLandmarks[knIdx] = {
      x: hip.x + chosenK.x / frameAspect,
      y: hip.y + chosenK.y,
      z: 0,
      visibility: 1,
    };
    poseLandmarks[anIdx] = { x: ax, y: ay, z: 0, visibility: 1 };
    poseJointFresh[knIdx] = true;
    poseJointFresh[anIdx] = true;
  };
  addLeg(true, pose.leftLeg);
  addLeg(false, pose.rightLeg);

  const syntheticFrame: TrackedFrame = {
    timestamp: performance.now(),
    isMirrored: false, // Already in screen space!
    frameAspect,
    hands,
    poseLandmarks,
    poseJointFresh,
    posePresent: true,
    poseReturnBlend: 0,
    hasAnyTracking: true,
    face: {
      present: true,
      rawAnchorX: cx,
      rawAnchorY: 0.28,
      rawIOD: 0.085,
      rawVerticalSkull: 0.14,
      headX: pose.headX,
      headY: pose.headY,
      headScale: pose.rootScale,
      roll: pose.headRoll,
      yaw: pose.headYaw,
      pitch: pose.headPitch,
      mouthOpen: pose.mouthOpen,
      mouthSmile: pose.mouthSmile,
      mouthPucker: pose.mouthPucker,
      browRaise: pose.browRaise,
      browFurrow: pose.browFurrow,
      eyeBlinkL: pose.blinkL,
      eyeBlinkR: pose.blinkR,
      viseme: pose.viseme,
    },
  };

  // Merge additive FK overrides + clip idle/auto-blink toggles
  const nextRot = { ...rig.partRotationOffset };
  const nextOffX = { ...rig.partOffsetX };
  const nextOffY = { ...rig.partOffsetY };
  const addMirrorHand = (slot: PuppetPartSlot): PuppetPartSlot[] =>
    slot === "leftHand"
      ? ["leftHand", "leftHandBack"]
      : slot === "rightHand"
        ? ["rightHand", "rightHandBack"]
        : [slot];
  for (const [rawSlot, deg] of Object.entries(pose.partFkRotDeg)) {
    if (deg !== undefined && deg !== 0) {
      for (const s of addMirrorHand(rawSlot as PuppetPartSlot)) {
        nextRot[s] = (nextRot[s] ?? 0) + deg;
      }
    }
  }
  for (const [rawSlot, ox] of Object.entries(pose.partOffsetX)) {
    if (ox !== undefined && ox !== 0) {
      for (const s of addMirrorHand(rawSlot as PuppetPartSlot)) {
        nextOffX[s] = (nextOffX[s] ?? 0) + ox;
      }
    }
  }
  for (const [rawSlot, oy] of Object.entries(pose.partOffsetY)) {
    if (oy !== undefined && oy !== 0) {
      for (const s of addMirrorHand(rawSlot as PuppetPartSlot)) {
        nextOffY[s] = (nextOffY[s] ?? 0) + oy;
      }
    }
  }

  const effectiveRig: PuppetRigState = {
    ...rig,
    partRotationOffset: nextRot,
    partOffsetX: nextOffX,
    partOffsetY: nextOffY,
    idleMotionAmount: pose.applyIdleMotion ? rig.idleMotionAmount : 0,
    autoBlinkEnabled: pose.applyAutoBlink ? rig.autoBlinkEnabled : false,
  };

  return { frame: syntheticFrame, rig: effectiveRig };
}

// Tiny alpha-sampling cache for pixel-accurate click-through hit testing
const alphaSamplerCanvas =
  typeof document !== "undefined" ? document.createElement("canvas") : null;
if (alphaSamplerCanvas) {
  alphaSamplerCanvas.width = 9;
  alphaSamplerCanvas.height = 9;
}

function isOpaquePixel(img: HTMLImageElement, u: number, v: number): boolean {
  if (u < -0.02 || u > 1.02 || v < -0.02 || v > 1.02) return false;
  if (!alphaSamplerCanvas) return true;
  const nw = img.naturalWidth;
  const nh = img.naturalHeight;
  if (nw <= 0 || nh <= 0) return true;
  const cu = clamp(u, 0, 0.9999);
  const cv = clamp(v, 0, 0.9999);
  const px = Math.floor(cu * nw);
  const py = Math.floor(cv * nh);
  const rad = Math.max(3, Math.min(16, Math.floor(Math.max(nw, nh) / 160)));
  const sx = Math.max(0, Math.min(nw - 1, px - rad));
  const sy = Math.max(0, Math.min(nh - 1, py - rad));
  const sw = Math.min(rad * 2 + 1, nw - sx);
  const sh = Math.min(rad * 2 + 1, nh - sy);
  const ctx = alphaSamplerCanvas.getContext("2d", { willReadFrequently: true });
  if (!ctx) return true;
  ctx.clearRect(0, 0, 9, 9);
  ctx.drawImage(img, sx, sy, sw, sh, 0, 0, 9, 9);
  const data = ctx.getImageData(0, 0, 9, 9).data;
  for (let i = 3; i < data.length; i += 4) {
    if (data[i] > 12) return true;
  }
  return false;
}

function handleLocalPoint(handle: HandleKind, boxW: number, boxH: number): Point {
  switch (handle) {
    case "topLeft":
      return { x: 0, y: 0 };
    case "top":
      return { x: boxW * 0.5, y: 0 };
    case "topRight":
      return { x: boxW, y: 0 };
    case "right":
      return { x: boxW, y: boxH * 0.5 };
    case "bottomRight":
      return { x: boxW, y: boxH };
    case "bottom":
      return { x: boxW * 0.5, y: boxH };
    case "bottomLeft":
      return { x: 0, y: boxH };
    case "left":
      return { x: 0, y: boxH * 0.5 };
    case "rotate":
      return { x: boxW * 0.5, y: -26 };
    case "moveBodyPart":
      return { x: boxW * 0.5, y: boxH * 0.5 };
  }
}

function viewZoomTransform(w: number, h: number, zoom: number): Mat2D {
  if (Math.abs(zoom - 1) < 1e-4) return matIdentity();
  let xf = matIdentity();
  xf = matTranslate(xf, w * 0.5, h * 0.5);
  xf = matScale(xf, zoom, zoom);
  xf = matTranslate(xf, -w * 0.5, -h * 0.5);
  return xf;
}

export function PuppetStageCanvas({
  store,
  frameRef,
  calibration,
  countdownSeconds,
  poseCountdownDuration,
  onChangePoseCountdownDuration,
  onCalibrateNow,
  onStartCountdown,
  onOpenLoadRig,
  onOpenNewRig,
  anim,
  isFullStage,
  onToggleFullStage,
  cleanFeed = false,
  compact = false,
  allowPartEditing,
  ndiEnabled = false,
  ndiBgMode = "alpha",
}: PuppetStageCanvasProps) {
  const canEditParts = allowPartEditing ?? (!isFullStage && !compact);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const containerRef = useRef<HTMLDivElement | null>(null);
  const ndiCanvasRef = useRef<HTMLCanvasElement | null>(null);
  const lastNdiSendRef = useRef<number>(0);

  const [zoom, setZoom] = useState(1.0);
  const [frozen, setFrozen] = useState(false);
  const [showPins, setShowPins] = useState(false);
  const [ikMenuOpen, setIkMenuOpen] = useState(false);
  const [charMenuOpen, setCharMenuOpen] = useState(false);
  const [poseMenuOpen, setPoseMenuOpen] = useState(false);
  const [stageSize, setStageSize] = useState<{ w: number; h: number }>({ w: 800, h: 600 });
  const [ikHandles, setIkHandles] = useState<StageIKHandlePos[]>([]);
  const [activeIkDrag, setActiveIkDrag] = useState<StageIKHandleKind | null>(null);
  const [groundLineViewY, setGroundLineViewY] = useState<number | null>(null);
  const [stageEditablePins, setStageEditablePins] = useState<StageEditablePin[]>([]);
  const [activeStagePinKey, setActiveStagePinKey] = useState<string | null>(null);
  const ikDragRef = useRef<{
    kind: StageIKHandleKind;
    originStage: Point;
    spanStage: number;
    startStagePt: Point;
    startRootX: number;
    startRootY: number;
    didPushUndo: boolean;
  } | null>(null);
  const pinDragSessionRef = useRef<{
    key: string;
    pinSlot: PuppetPartSlot;
    pinId: string;
    name: string;
    startInvViewXf: Mat2D;
    localW: number;
    localH: number;
  } | null>(null);

  // Interactive transform & context menu state
  const [activeOverlayBox, setActiveOverlayBox] = useState<{
    slot: PuppetPartSlot;
    boxW: number;
    boxH: number;
    boxToView: Mat2D;
    pivotView: Point;
    pivotInBox: Point;
    scaleDelta: number;
  } | null>(null);
  const [dragHud, setDragHud] = useState<{ text: string; x: number; y: number } | null>(null);
  const [activeDragHandle, setActiveDragHandle] = useState<HandleKind | null>(null);
  const [contextMenu, setContextMenu] = useState<{
    x: number;
    y: number;
    slot: PuppetPartSlot;
  } | null>(null);

  const transformSessionRef = useRef<TransformDragSession | null>(null);
  const panDragRef = useRef<{
    startX: number;
    startY: number;
    origOffX: number;
    origOffY: number;
    mode: "stagePan" | "recordRoot" | "animateRoot";
    startRootX: number;
    startRootY: number;
    didPushUndo: boolean;
    moved: boolean;
  } | null>(null);
  const liveRecordRootOffsetRef = useRef<Point>({ x: 0, y: 0 });
  const stageDragActiveDuringRecRef = useRef<boolean>(false);
  const latestLayoutRef = useRef<StageLayoutResult | null>(null);

  const storeRef = useRef(store);
  storeRef.current = store;
  const animRef = useRef(anim);
  animRef.current = anim;
  const calRef = useRef(calibration);
  calRef.current = calibration;
  const zoomRef = useRef(zoom);
  zoomRef.current = zoom;
  const frozenRef = useRef(frozen);
  frozenRef.current = frozen;
  const showPinsRef = useRef(showPins);
  showPinsRef.current = showPins;
  const ndiEnabledRef = useRef(ndiEnabled);
  ndiEnabledRef.current = ndiEnabled;
  const ndiBgModeRef = useRef(ndiBgMode);
  ndiBgModeRef.current = ndiBgMode;

  const animStateRef = useRef<AnimSmoothState>({
    lastFrame: null,
    frozenTimeSec: 0,
    smoothHeadX: 0,
    smoothHeadY: 0,
    smoothRoll: 0,
    smoothYaw: 0,
    smoothPitch: 0,
    smoothMouth: 0,
    smoothSmile: 0,
    smoothPucker: 0,
    smoothBrow: 0,
    smoothFurrow: 0,
    smoothBlinkL: 0,
    smoothBlinkR: 0,
    smoothArmL: null,
    smoothArmR: null,
  });

  // Non-passive Trackpad Pinch (ctrlKey) & Scroll Wheel Zoom on Stage Canvas
  useEffect(() => {
    const el = containerRef.current;
    if (!el || cleanFeed) return;
    const onWheel = (e: WheelEvent) => {
      if (Math.abs(e.deltaY) < 0.5) return;
      e.preventDefault();
      // Mac trackpad pinch sends ctrlKey=true with smaller deltaY increments
      const sensitivity = e.ctrlKey ? 0.01 : 0.0025;
      const factor = Math.exp(-e.deltaY * sensitivity);
      setZoom((z) => clamp(Number((z * factor).toFixed(3)), 0.4, 5.0));
    };
    el.addEventListener("wheel", onWheel, { passive: false });
    return () => el.removeEventListener("wheel", onWheel);
  }, [cleanFeed]);

  // Render loop at 60 FPS
  useEffect(() => {
    let raf = 0;
    let lastOverlaySync = 0;

    const render = (nowMs: number) => {
      const canvas = canvasRef.current;
      const container = containerRef.current;
      if (canvas && container) {
        const dpr = Math.min(window.devicePixelRatio || 1, 2);
        const rect = container.getBoundingClientRect();
        const cssW = Math.max(200, Math.floor(rect.width));
        const cssH = Math.max(200, Math.floor(rect.height));
        const targetW = Math.floor(cssW * dpr);
        const targetH = Math.floor(cssH * dpr);
        if (canvas.width !== targetW || canvas.height !== targetH) {
          canvas.width = targetW;
          canvas.height = targetH;
          setStageSize({ w: cssW, h: cssH });
        }

        const st = storeRef.current;
        const aCtrl = animRef.current;

        // Sample live camera + live on-screen puppet drag into Animation Timeline when recording!
        const liveExtracted =
          aCtrl?.isRecording || aCtrl?.sourceMode === "overdub"
            ? extractPoseFromFrame(frameRef.current, calRef.current, st.rig)
            : null;

        if (aCtrl?.isRecording && liveExtracted) {
          const tRec = aCtrl.playheadTimeRef.current;
          const baseTlPose =
            aCtrl.sourceMode === "overdub" ? evaluateClipAt(aCtrl.activeClip, tRec) : null;
          const samplePose: PuppetPose = {
            ...liveExtracted.pose,
          };
          let trackedStageDragRoot = false;
          if (stageDragActiveDuringRecRef.current) {
            // Stage drag directly drives rootX / rootY (replaces rather than adding on top of old/camera root!)
            samplePose.rootX = liveRecordRootOffsetRef.current.x;
            samplePose.rootY = liveRecordRootOffsetRef.current.y;
            trackedStageDragRoot = true;
          } else if (baseTlPose && !liveExtracted.trackedFace) {
            // Before the user touches the puppet during camera-off overdub, preserve current timeline root
            samplePose.rootX = baseTlPose.rootX;
            samplePose.rootY = baseTlPose.rootY;
          }
          aCtrl.appendRecordedSample({
            pose: samplePose,
            trackedFace: liveExtracted.trackedFace,
            trackedLeftArm: liveExtracted.trackedLeftArm,
            trackedRightArm: liveExtracted.trackedRightArm,
            trackedLegs: liveExtracted.trackedLegs,
            trackedStageDragRoot,
          });
        } else if (
          stageDragActiveDuringRecRef.current ||
          liveRecordRootOffsetRef.current.x !== 0 ||
          liveRecordRootOffsetRef.current.y !== 0
        ) {
          stageDragActiveDuringRecRef.current = false;
          liveRecordRootOffsetRef.current = { x: 0, y: 0 };
        }

        const isTimelinePose =
          Boolean(aCtrl) &&
          (aCtrl!.sourceMode === "timeline" || aCtrl!.sourceMode === "overdub");

        let activeFrame: TrackedFrame;
        let effectiveRig: PuppetRigState = st.rig;
        let activeTimeSec: number;
        let snapToPose = false;
        let timelineOverrides: TimelinePoseOverrides | null = null;

        const buildOverridesForPose = (
          clip: AnimationController["activeClip"],
          pose: PuppetPose,
          forceRootOffset = false,
        ): TimelinePoseOverrides => {
          const ov: TimelinePoseOverrides = {};
          const has = (ch: string) => (clip.scalarTracks[ch]?.length ?? 0) > 0;
          if (forceRootOffset || has(CH.rootX) || has(CH.rootY)) {
            ov.rootOffset = { x: pose.rootX, y: pose.rootY };
          }
          if (has(CH.torsoRoll)) {
            ov.torsoRollRad = pose.torsoRoll;
          }
          if (has(CH.bodyTurn)) {
            ov.bodyTurn = pose.bodyTurn;
          }
          if (has(CH.tailSway)) {
            ov.tailSwayRad = pose.tailSway;
            ov.suppressTailIdle = true;
          }
          if (has(CH.tailOffX) || has(CH.tailOffY)) {
            ov.suppressTailIdle = true;
          }
          return ov;
        };

        if (isTimelinePose && aCtrl) {
          const t = aCtrl.playheadTimeRef.current;
          const tlPose = evaluateClipAt(aCtrl.activeClip, t);
          let resolvedPose: PuppetPose;
          if (aCtrl.sourceMode === "overdub" && liveExtracted) {
            // Only blend armed groups that are ACTUALLY tracked by camera right now —
            // so camera-off overdub keeps playing the entire existing animation underneath!
            const armed = getArmedGroupSet(aCtrl.activeClip);
            const liveActiveGroups = new Set<AnimationGroupID>();
            if (armed.has("bodyRoot") && liveExtracted.trackedFace) liveActiveGroups.add("bodyRoot");
            if (armed.has("headFace") && liveExtracted.trackedFace) liveActiveGroups.add("headFace");
            if (armed.has("leftArm") && liveExtracted.trackedLeftArm) liveActiveGroups.add("leftArm");
            if (armed.has("rightArm") && liveExtracted.trackedRightArm) liveActiveGroups.add("rightArm");
            if (armed.has("leftLeg") && liveExtracted.trackedLegs) liveActiveGroups.add("leftLeg");
            if (armed.has("rightLeg") && liveExtracted.trackedLegs) liveActiveGroups.add("rightLeg");
            resolvedPose =
              liveActiveGroups.size > 0
                ? blendPoses(liveExtracted.pose, tlPose, liveActiveGroups)
                : { ...tlPose };
          } else {
            resolvedPose = tlPose;
          }
          const isOverdubStageDragging =
            aCtrl.isRecording && stageDragActiveDuringRecRef.current;
          if (isOverdubStageDragging) {
            resolvedPose = {
              ...resolvedPose,
              rootX: liveRecordRootOffsetRef.current.x,
              rootY: liveRecordRootOffsetRef.current.y,
            };
          }
          const built = buildEffectiveFrameAndRigFromPose(resolvedPose, st.rig, calRef.current);
          activeFrame = built.frame;
          effectiveRig = built.rig;
          activeTimeSec = t;
          snapToPose = true;
          timelineOverrides = buildOverridesForPose(
            aCtrl.activeClip,
            resolvedPose,
            isOverdubStageDragging,
          );
          // Snap smoothing state directly to timeline pose for crisp zero-lag scrubbing
          const s = animStateRef.current;
          s.smoothHeadX = resolvedPose.headX;
          s.smoothHeadY = resolvedPose.headY;
          s.smoothRoll = resolvedPose.headRoll;
          s.smoothYaw = resolvedPose.headYaw;
          s.smoothPitch = resolvedPose.headPitch;
          s.smoothMouth = resolvedPose.mouthOpen;
          s.smoothSmile = resolvedPose.mouthSmile;
          s.smoothPucker = resolvedPose.mouthPucker;
          s.smoothBrow = resolvedPose.browRaise;
          s.smoothFurrow = resolvedPose.browFurrow;
          s.smoothBlinkL = resolvedPose.blinkL;
          s.smoothBlinkR = resolvedPose.blinkR;
          s.smoothArmL = null;
          s.smoothArmR = null;
        } else {
          const isFrozenNow =
            frozenRef.current ||
            Boolean(transformSessionRef.current) ||
            Boolean(pinDragSessionRef.current);
          if (!isFrozenNow) {
            animStateRef.current.lastFrame = frameRef.current;
            animStateRef.current.frozenTimeSec = nowMs / 1000;
          }
          activeFrame =
            isFrozenNow && animStateRef.current.lastFrame
              ? animStateRef.current.lastFrame
              : frameRef.current;
          activeTimeSec = isFrozenNow ? animStateRef.current.frozenTimeSec : nowMs / 1000;
          if (aCtrl?.isRecording && stageDragActiveDuringRecRef.current) {
            const dragR = liveRecordRootOffsetRef.current;
            timelineOverrides = {
              rootOffset: {
                x: dragR.x,
                y: dragR.y,
              },
            };
          }
        }

        const isFrozenNow =
          !isTimelinePose &&
          (frozenRef.current ||
            Boolean(transformSessionRef.current) ||
            Boolean(pinDragSessionRef.current));
        const layout = computeStageLayout(
          cssW,
          cssH,
          effectiveRig,
          st.images,
          activeFrame,
          calRef.current,
          activeTimeSec,
          animStateRef.current,
          !isFrozenNow && !snapToPose,
          st.selectedSlot,
          canEditParts,
          timelineOverrides,
        );
        latestLayoutRef.current = layout.result;

        const ctx = canvas.getContext("2d");
        if (ctx) {
          ctx.save();
          ctx.scale(dpr, dpr);
          drawLayoutToCanvas(
            ctx,
            cssW,
            cssH,
            effectiveRig,
            layout.result,
            zoomRef.current,
            showPinsRef.current && canEditParts,
            null,
          );

          // Optional Onion Skinning (prev & next keyframes when paused in Timeline mode)
          if (
            aCtrl &&
            aCtrl.onionSkinEnabled &&
            isTimelinePose &&
            !aCtrl.isPlaying &&
            !aCtrl.isRecording
          ) {
            const curT = aCtrl.playheadTimeRef.current;
            const prevT = nearestKeyframeTime(aCtrl.activeClip, curT, false);
            const nextT = nearestKeyframeTime(aCtrl.activeClip, curT, true);
            const drawGhost = (t: number, alpha: number) => {
              const gPose = evaluateClipAt(aCtrl.activeClip, t);
              const gBuilt = buildEffectiveFrameAndRigFromPose(gPose, st.rig, calRef.current);
              const gSmooth: AnimSmoothState = {
                lastFrame: null,
                frozenTimeSec: t,
                smoothHeadX: gPose.headX,
                smoothHeadY: gPose.headY,
                smoothRoll: gPose.headRoll,
                smoothYaw: gPose.headYaw,
                smoothPitch: gPose.headPitch,
                smoothMouth: gPose.mouthOpen,
                smoothSmile: gPose.mouthSmile,
                smoothPucker: gPose.mouthPucker,
                smoothBrow: gPose.browRaise,
                smoothFurrow: gPose.browFurrow,
                smoothBlinkL: gPose.blinkL,
                smoothBlinkR: gPose.blinkR,
                smoothArmL: null,
                smoothArmR: null,
              };
              const gLayout = computeStageLayout(
                cssW,
                cssH,
                gBuilt.rig,
                st.images,
                gBuilt.frame,
                calRef.current,
                t,
                gSmooth,
                false,
                st.selectedSlot,
                false,
                buildOverridesForPose(aCtrl.activeClip, gPose),
              );
              ctx.save();
              ctx.globalAlpha = alpha;
              applyMatToCtx(ctx, viewZoomTransform(cssW, cssH, zoomRef.current));
              for (const part of gLayout.result.parts) part.draw(ctx);
              ctx.restore();
            };
            if (prevT !== null) drawGhost(prevT, 0.22);
            if (nextT !== null) drawGhost(nextT, 0.16);
          }

          ctx.restore();
        }

        // Sync selected part's Free Transform overlay + Animate-Mode IK handles + Interactive Stage Pins (~30Hz)
        const shouldSync =
          Boolean(transformSessionRef.current) ||
          Boolean(ikDragRef.current) ||
          Boolean(pinDragSessionRef.current) ||
          nowMs - lastOverlaySync >= 32;
        if (shouldSync) {
          lastOverlaySync = nowMs;
          const zXf = viewZoomTransform(cssW, cssH, zoomRef.current);

          if (canEditParts && st.showStageTransformBox && !aCtrl?.isRecording) {
            const found = layout.result.parts.find((p) => p.slot === st.selectedSlot);
            if (found) {
              const boxToView = matConcat(found.boxToStage, zXf);
              const pivotView = matApply(boxToView, found.pivotInBox);
              setActiveOverlayBox({
                slot: found.slot,
                boxW: found.boxW,
                boxH: found.boxH,
                boxToView,
                pivotView,
                pivotInBox: found.pivotInBox,
                scaleDelta: layout.scaleDelta,
              });
            } else {
              setActiveOverlayBox(null);
            }
          } else {
            setActiveOverlayBox((prev) => (prev !== null ? null : prev));
          }

          // Interactive Stage Pins (when Pins button is active!)
          if (canEditParts && showPinsRef.current && !aCtrl?.isRecording) {
            const editable: StageEditablePin[] = [];
            for (const part of layout.result.parts) {
              const targetSlot = part.pinSlot ?? part.slot;
              const pins = st.rig.pinsBySlot[targetSlot];
              if (!pins || pins.length === 0) continue;
              const viewXf = matConcat(part.localToStage, zXf);
              const isSelectedPart =
                part.slot === st.selectedSlot || targetSlot === st.selectedSlot;
              for (const pin of pins) {
                const viewPt = matApply(viewXf, {
                  x: pin.x * part.localW,
                  y: pin.y * part.localH,
                });
                editable.push({
                  key: `${part.slot}:${targetSlot}:${pin.id}`,
                  partSlot: part.slot,
                  pinSlot: targetSlot,
                  pinId: pin.id,
                  name: pin.name,
                  trackedSourceLabel: pin.trackedSourceLabel,
                  x: pin.x,
                  y: pin.y,
                  viewPt,
                  isSelectedPart,
                  isSelectedPin: isSelectedPart && st.selectedPinId === pin.id,
                  localW: part.localW,
                  localH: part.localH,
                  viewXf,
                });
              }
            }
            // Sort so selected part's pins render on top
            editable.sort((a, b) => Number(a.isSelectedPart) - Number(b.isSelectedPart));
            setStageEditablePins(editable);
          } else {
            setStageEditablePins((prev) => (prev.length > 0 ? [] : prev));
          }

          // Compute Stage IK handles:
          // - During Recording / Countdown: keep ONLY the amber Torso / Body Move 4-way handle visible
          //   as a clear puppeteering grip ("move character from here")!
          // - In Animate mode (idle/scrubbing): show full Torso/Jump + L/R Hand + L/R Foot IK handles.
          const isRecOrCountdown = Boolean(aCtrl && (aCtrl.isRecording || aCtrl.recordCountdown > 0));
          if (
            aCtrl &&
            (isRecOrCountdown ||
              (canEditParts && aCtrl.stageEditMode === "animate" && isTimelinePose))
          ) {
            const refHeadH = cssH * effectiveRig.characterScale * 0.92 * layout.scaleDelta;
            const refTorsoH = refHeadH * 0.9;
            const armSpan = refTorsoH * 1.02 * effectiveRig.armLengthScale;
            const legSpan = refTorsoH * 1.0 * effectiveRig.legLengthScale;
            const findPivot = (slot: PuppetPartSlot): Point | null => {
              const p = layout.result.parts.find((x) => x.slot === slot);
              if (!p) return null;
              return matApply(p.boxToStage, p.pivotInBox);
            };
            const torsoPart = layout.result.parts.find((x) => x.slot === "torso");
            const torsoCenterStage: Point = torsoPart
              ? matApply(torsoPart.boxToStage, {
                  x: torsoPart.boxW * 0.5,
                  y: torsoPart.boxH * 0.58,
                })
              : { x: cssW * 0.5, y: cssH * 0.48 };
            const nextHandles: StageIKHandlePos[] = [
              {
                kind: "torsoRoot",
                label: isRecOrCountdown
                  ? "Drag Body Move (Recording)"
                  : effectiveRig.pinFeetToGround
                    ? "Torso / Jump IK (Feet Pinned)"
                    : "Torso / Body Root IK",
                color: aCtrl.isRecording ? "#f97316" : "#fbbf24",
                viewPt: matApply(zXf, torsoCenterStage),
                originStage: torsoCenterStage,
                spanStage: Math.max(40, cssH * 0.14),
              },
            ];
            if (!isRecOrCountdown) {
              const lSh = findPivot("leftUpperArm") ?? { x: cssW * 0.43, y: cssH * 0.42 };
              const rSh = findPivot("rightUpperArm") ?? { x: cssW * 0.57, y: cssH * 0.42 };
              const lWr = findPivot("leftHand") ?? { x: lSh.x - armSpan * 0.1, y: lSh.y + armSpan * 0.9 };
              const rWr = findPivot("rightHand") ?? { x: rSh.x + armSpan * 0.1, y: rSh.y + armSpan * 0.9 };
              nextHandles.push(
                {
                  kind: "leftHand",
                  label: "L Hand IK",
                  color: "#34d399",
                  viewPt: matApply(zXf, lWr),
                  originStage: lSh,
                  spanStage: Math.max(40, armSpan),
                },
                {
                  kind: "rightHand",
                  label: "R Hand IK",
                  color: "#a78bfa",
                  viewPt: matApply(zXf, rWr),
                  originStage: rSh,
                  spanStage: Math.max(40, armSpan),
                },
              );
              if (effectiveRig.showFullBodyLegs) {
                const lHip = findPivot("leftThigh") ?? { x: cssW * 0.46, y: cssH * 0.60 };
                const rHip = findPivot("rightThigh") ?? { x: cssW * 0.54, y: cssH * 0.60 };
                const lAnk = findPivot("leftFoot") ?? { x: lHip.x, y: lHip.y + legSpan * 0.92 };
                const rAnk = findPivot("rightFoot") ?? { x: rHip.x, y: rHip.y + legSpan * 0.92 };
                nextHandles.push(
                  {
                    kind: "leftFoot",
                    label: "L Foot IK",
                    color: "#fb923c",
                    viewPt: matApply(zXf, lAnk),
                    originStage: { x: lHip.x, y: lHip.y + legSpan * 0.92 },
                    spanStage: Math.max(40, legSpan),
                  },
                  {
                    kind: "rightFoot",
                    label: "R Foot IK",
                    color: "#f472b6",
                    viewPt: matApply(zXf, rAnk),
                    originStage: { x: rHip.x, y: rHip.y + legSpan * 0.92 },
                    spanStage: Math.max(40, legSpan),
                  },
                );
              }
            }
            setIkHandles(nextHandles);
            setGroundLineViewY(
              effectiveRig.showFullBodyLegs && effectiveRig.pinFeetToGround
                ? matApply(zXf, { x: cssW * 0.5, y: layout.result.groundAnkleY }).y
                : null,
            );
          } else {
            setIkHandles((prev) => (prev.length > 0 ? [] : prev));
            setGroundLineViewY(null);
          }
        }

        // Character-Only NDI Video Output (1280x720 @ 30 FPS — streams live OR timeline!)
        if (ndiEnabledRef.current && nowMs - lastNdiSendRef.current >= 33) {
          lastNdiSendRef.current = nowMs;
          if (!ndiCanvasRef.current) {
            const c = document.createElement("canvas");
            c.width = 1280;
            c.height = 720;
            ndiCanvasRef.current = c;
          }
          const ndiCtx = ndiCanvasRef.current.getContext("2d", {
            willReadFrequently: true,
          });
          if (ndiCtx) {
            const ndiLayout = computeStageLayout(
              1280,
              720,
              effectiveRig,
              st.images,
              activeFrame,
              calRef.current,
              activeTimeSec,
              animStateRef.current,
              false,
              st.selectedSlot,
              false,
              timelineOverrides,
            );
            drawLayoutToCanvas(
              ndiCtx,
              1280,
              720,
              effectiveRig,
              ndiLayout.result,
              zoomRef.current,
              false,
              ndiBgModeRef.current,
            );
            const imgData = ndiCtx.getImageData(0, 0, 1280, 720);
            sendNdiRgbaFrame(1280, 720, new Uint8Array(imgData.data.buffer));
          }
        }
      }
      raf = requestAnimationFrame(render);
    };

    raf = requestAnimationFrame(render);
    return () => cancelAnimationFrame(raf);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [frameRef, isFullStage, canEditParts]);

  const localPointer = (clientX: number, clientY: number): Point => {
    const rect = containerRef.current?.getBoundingClientRect();
    if (!rect) return { x: 0, y: 0 };
    return { x: clientX - rect.left, y: clientY - rect.top };
  };

  const syncTimelineTrackForSlot = (slot: PuppetPartSlot) => {
    const aCtrl = animRef.current;
    if (!aCtrl || aCtrl.stageEditMode !== "animate") return;
    const sub = subTrackForStageSlot(slot);
    if (sub) {
      aCtrl.setSelectedSubTrackID(sub.id);
      aCtrl.expandGroup(sub.group);
    }
  };

  const selectBodyPartAt = (viewPt: Point): boolean => {
    const layout = latestLayoutRef.current;
    const rect = containerRef.current?.getBoundingClientRect();
    if (!layout || !rect) return false;
    const zXf = viewZoomTransform(rect.width, rect.height, zoom);

    // Pass 1: Strict Front-to-Back PNG alpha hit test (transparent pixels pass through!)
    for (let i = layout.parts.length - 1; i >= 0; i--) {
      const part = layout.parts[i];
      const viewXf = matConcat(part.localToStage, zXf);
      const localPt = matApply(matInvert(viewXf), viewPt);
      if (
        localPt.x >= -4 &&
        localPt.x <= part.localW + 4 &&
        localPt.y >= -4 &&
        localPt.y <= part.localH + 4
      ) {
        const u = localPt.x / Math.max(1, part.localW);
        const v = localPt.y / Math.max(1, part.localH);
        if (part.image) {
          if (isOpaquePixel(part.image, u, v)) {
            const meta = SLOT_META_BY_ID[part.slot];
            if (meta) store.setSelectedCategory(meta.category);
            store.setSelectedSlot(part.slot);
            store.setShowStageTransformBox(true);
            syncTimelineTrackForSlot(part.slot);
            return true;
          }
        }
      }
    }

    // Pass 2: Bounding-box fallback
    for (let i = layout.parts.length - 1; i >= 0; i--) {
      const part = layout.parts[i];
      const viewXf = matConcat(part.localToStage, zXf);
      const localPt = matApply(matInvert(viewXf), viewPt);
      if (
        localPt.x >= 0 &&
        localPt.x <= part.localW &&
        localPt.y >= 0 &&
        localPt.y <= part.localH
      ) {
        const meta = SLOT_META_BY_ID[part.slot];
        if (meta) store.setSelectedCategory(meta.category);
        store.setSelectedSlot(part.slot);
        store.setShowStageTransformBox(true);
        syncTimelineTrackForSlot(part.slot);
        return true;
      }
    }

    store.setShowStageTransformBox(false);
    return false;
  };

  // Stage background pointer handlers (pan, click-to-select, OR direct left-to-right puppet movement recording!)
  const handleStagePointerDown = (e: React.PointerEvent<HTMLCanvasElement>) => {
    setContextMenu(null);
    setIkMenuOpen(false);
    if (e.button !== 0) return;
    (e.target as HTMLElement).setPointerCapture(e.pointerId);
    const aCtrl = animRef.current;
    const isRec = Boolean(aCtrl?.isRecording);
    const isAnimShiftRoot = Boolean(aCtrl && aCtrl.stageEditMode === "animate" && e.shiftKey);
    const curPose =
      aCtrl && (isAnimShiftRoot || (isRec && aCtrl.sourceMode === "overdub"))
        ? evaluateClipAt(aCtrl.activeClip, aCtrl.playheadTimeRef.current)
        : null;
    let initRootX = curPose?.rootX ?? 0;
    let initRootY = curPose?.rootY ?? 0;
    if (isRec) {
      if (stageDragActiveDuringRecRef.current) {
        initRootX = liveRecordRootOffsetRef.current.x;
        initRootY = liveRecordRootOffsetRef.current.y;
      } else {
        liveRecordRootOffsetRef.current = { x: initRootX, y: initRootY };
        stageDragActiveDuringRecRef.current = true;
      }
    }
    panDragRef.current = {
      startX: e.clientX,
      startY: e.clientY,
      origOffX: store.rig.stageOffsetX,
      origOffY: store.rig.stageOffsetY,
      mode: isRec ? "recordRoot" : isAnimShiftRoot ? "animateRoot" : "stagePan",
      startRootX: initRootX,
      startRootY: initRootY,
      didPushUndo: false,
      moved: false,
    };
  };

  const handleStagePointerMove = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const pan = panDragRef.current;
    if (!pan) return;
    // If recording just started mid-drag (e.g. countdown finished while user was already holding the character),
    // seamlessly switch from stagePan to recordRoot!
    const aCtrlNow = animRef.current;
    if (pan.mode === "stagePan" && aCtrlNow?.isRecording) {
      const curPose =
        aCtrlNow.sourceMode === "overdub"
          ? evaluateClipAt(aCtrlNow.activeClip, aCtrlNow.playheadTimeRef.current)
          : null;
      const sx = stageDragActiveDuringRecRef.current
        ? liveRecordRootOffsetRef.current.x
        : (curPose?.rootX ?? 0);
      const sy = stageDragActiveDuringRecRef.current
        ? liveRecordRootOffsetRef.current.y
        : (curPose?.rootY ?? 0);
      pan.mode = "recordRoot";
      pan.startX = e.clientX;
      pan.startY = e.clientY;
      pan.startRootX = sx;
      pan.startRootY = sy;
      liveRecordRootOffsetRef.current = { x: sx, y: sy };
      stageDragActiveDuringRecRef.current = true;
    }
    const dx = e.clientX - pan.startX;
    const dy = e.clientY - pan.startY;
    if (!pan.moved && Math.hypot(dx, dy) > 4) {
      pan.moved = true;
    }
    if (pan.moved) {
      const dsX = dx / Math.max(0.25, zoom);
      const dsY = dy / Math.max(0.25, zoom);
      const unitX = Math.max(24, stageSize.w * 0.16);
      const unitY = Math.max(24, stageSize.h * 0.14);
      if (pan.mode === "recordRoot") {
        // Live stage drag while recording -> records left-to-right / up-and-down movement directly into root.x/root.y!
        const rx = clamp(pan.startRootX + dsX / unitX, -12, 12);
        const ry = clamp(pan.startRootY + dsY / unitY, -12, 12);
        liveRecordRootOffsetRef.current = { x: rx, y: ry };
        stageDragActiveDuringRecRef.current = true;
        const pt = localPointer(e.clientX, e.clientY);
        setDragHud({
          text: `Rec Move ${Math.round(rx * unitX)}, ${Math.round(ry * unitY)} px`,
          x: pt.x,
          y: pt.y,
        });
      } else if (pan.mode === "animateRoot" && animRef.current) {
        const aCtrl = animRef.current;
        const t = aCtrl.playheadTimeRef.current;
        const rx = clamp(pan.startRootX + dsX / unitX, -12, 12);
        const ry = clamp(pan.startRootY + dsY / unitY, -12, 12);
        const recordUndo = !pan.didPushUndo;
        pan.didPushUndo = true;
        if (aCtrl.sourceMode === "live") aCtrl.setSourceMode("timeline");
        aCtrl.mutateActiveClip((clip) => {
          setScalarKeyframe(clip, CH.rootX, t, rx, "easeInOut", true);
          setScalarKeyframe(clip, CH.rootY, t, ry, "easeInOut", true);
        }, recordUndo);
        const pt = localPointer(e.clientX, e.clientY);
        setDragHud({
          text: `Key Body Move ${Math.round(rx * unitX)}, ${Math.round(ry * unitY)} px`,
          x: pt.x,
          y: pt.y,
        });
      } else {
        const nx = pan.origOffX + dsX;
        const ny = pan.origOffY + dsY;
        store.updateRig((p) => ({ ...p, stageOffsetX: nx, stageOffsetY: ny }), false);
      }
    }
  };

  const handleStagePointerUp = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const pan = panDragRef.current;
    panDragRef.current = null;
    setDragHud(null);
    if (pan && !pan.moved && canEditParts) {
      selectBodyPartAt(localPointer(e.clientX, e.clientY));
    }
  };

  const handleDoubleClick = () => {
    setZoom(1.0);
    store.updateRig((prev) => ({ ...prev, stageOffsetX: 0, stageOffsetY: 0 }), true);
  };

  const normalizeAnimSlot = (slot: PuppetPartSlot): PuppetPartSlot =>
    slot === "leftHandBack" ? "leftHand" : slot === "rightHandBack" ? "rightHand" : slot;

  // Free Transform Handle Pointer Handlers (Rig Setup edits base rig; Animate mode keyframes ANY body part!)
  const startTransformHandleDrag = (
    e: React.PointerEvent,
    handle: HandleKind,
  ) => {
    e.stopPropagation();
    setContextMenu(null);
    if (e.button !== 0 || !activeOverlayBox) return;
    (e.currentTarget as HTMLElement).setPointerCapture(e.pointerId);

    const ptView = localPointer(e.clientX, e.clientY);
    const slot = activeOverlayBox.slot;
    const animSlot = normalizeAnimSlot(slot);
    const rig = store.rig;
    const aCtrl = animRef.current;
    const isAnimateKeyframe =
      Boolean(aCtrl && aCtrl.stageEditMode === "animate") &&
      (handle === "rotate" || handle === "moveBodyPart");

    let startRot = rig.partRotationOffset[slot] ?? 0.0;
    let startOffX = rig.partOffsetX[slot] ?? 0.0;
    let startOffY = rig.partOffsetY[slot] ?? 0.0;

    if (isAnimateKeyframe && aCtrl) {
      aCtrl.setIsPlaying(false);
      if (aCtrl.sourceMode === "live") aCtrl.setSourceMode("timeline");
      const curPose = evaluateClipAt(aCtrl.activeClip, aCtrl.playheadTimeRef.current);
      startRot =
        animSlot === "tail"
          ? (curPose.tailSway * 180) / Math.PI
          : (curPose.partFkRotDeg[animSlot] ?? 0.0);
      startOffX = curPose.partOffsetX[animSlot] ?? 0.0;
      startOffY = curPose.partOffsetY[animSlot] ?? 0.0;
      syncTimelineTrackForSlot(animSlot);
    } else {
      // Record rig undo snapshot at drag start
      store.updateRig((p) => ({ ...p }), true);
    }

    transformSessionRef.current = {
      slot,
      handle,
      isAnimateKeyframe,
      didPushAnimUndo: false,
      startWidth: rig.partWidthScale[slot] ?? 1.0,
      startHeight: rig.partHeightScale[slot] ?? 1.0,
      startRotationDeg: startRot,
      startOffsetX: startOffX,
      startOffsetY: startOffY,
      startInvViewTransform: matInvert(activeOverlayBox.boxToView),
      startBoxW: activeOverlayBox.boxW,
      startBoxH: activeOverlayBox.boxH,
      startPivotLocal: activeOverlayBox.pivotInBox,
      startPivotView: activeOverlayBox.pivotView,
      startDragView: ptView,
      startDragAngle: Math.atan2(
        ptView.y - activeOverlayBox.pivotView.y,
        ptView.x - activeOverlayBox.pivotView.x,
      ),
      stageH: stageSize.h,
      scaleDelta: activeOverlayBox.scaleDelta,
    };
    setActiveDragHandle(handle);
  };

  const moveTransformHandleDrag = (e: React.PointerEvent) => {
    const session = transformSessionRef.current;
    if (!session) return;
    e.stopPropagation();
    const ptView = localPointer(e.clientX, e.clientY);
    const shiftHeld = e.shiftKey;
    const animSlot = normalizeAnimSlot(session.slot);
    const partTitle = SLOT_META_BY_ID[animSlot]?.title ?? animSlot;

    if (session.handle === "moveBodyPart") {
      const dsX = (ptView.x - session.startDragView.x) / Math.max(0.25, zoom);
      const dsY = (ptView.y - session.startDragView.y) / Math.max(0.25, zoom);
      // If user barely clicked (<3px), don't move yet so simple click-through works
      if (Math.hypot(dsX, dsY) < 2) return;
      const unit = Math.max(
        40,
        session.stageH * store.rig.characterScale * session.scaleDelta,
      );
      const nx = session.startOffsetX + dsX / unit;
      const ny = session.startOffsetY + dsY / unit;
      if (session.isAnimateKeyframe && animRef.current) {
        const aCtrl = animRef.current;
        const t = aCtrl.playheadTimeRef.current;
        const recordUndo = !session.didPushAnimUndo;
        session.didPushAnimUndo = true;
        aCtrl.mutateActiveClip((clip) => {
          setScalarKeyframe(clip, `${animSlot}.offsetX`, t, nx, "easeInOut", true);
          setScalarKeyframe(clip, `${animSlot}.offsetY`, t, ny, "easeInOut", true);
        }, recordUndo);
        setDragHud({
          text: `Key ${partTitle} Δ ${Math.round(dsX)}, ${Math.round(dsY)} px`,
          x: ptView.x,
          y: ptView.y,
        });
      } else {
        store.updateRig(
          (p) => ({
            ...p,
            partOffsetX: { ...p.partOffsetX, [session.slot]: nx },
            partOffsetY: { ...p.partOffsetY, [session.slot]: ny },
          }),
          false,
        );
        setDragHud({
          text: `Δ ${Math.round(dsX)}, ${Math.round(dsY)} px`,
          x: ptView.x,
          y: ptView.y,
        });
      }
    } else if (session.handle === "rotate") {
      const curAng = Math.atan2(
        ptView.y - session.startPivotView.y,
        ptView.x - session.startPivotView.x,
      );
      const diff = curAng - session.startDragAngle;
      const deltaRad = Math.atan2(Math.sin(diff), Math.cos(diff));
      let newDeg = session.startRotationDeg + (deltaRad * 180) / Math.PI;
      while (newDeg > 180) newDeg -= 360;
      while (newDeg < -180) newDeg += 360;
      if (shiftHeld) newDeg = Math.round(newDeg / 15) * 15;
      if (session.isAnimateKeyframe && animRef.current) {
        const aCtrl = animRef.current;
        const t = aCtrl.playheadTimeRef.current;
        const recordUndo = !session.didPushAnimUndo;
        session.didPushAnimUndo = true;
        aCtrl.mutateActiveClip((clip) => {
          if (animSlot === "tail") {
            setScalarKeyframe(clip, CH.tailSway, t, (newDeg * Math.PI) / 180, "easeInOut", true);
          } else {
            setScalarKeyframe(clip, `${animSlot}.fkRot`, t, newDeg, "easeInOut", true);
          }
        }, recordUndo);
        setDragHud({
          text: `Key ${partTitle} ${newDeg >= 0 ? "+" : ""}${newDeg.toFixed(1)}°`,
          x: ptView.x,
          y: ptView.y,
        });
      } else {
        store.updateRig(
          (p) => ({
            ...p,
            partRotationOffset: { ...p.partRotationOffset, [session.slot]: newDeg },
          }),
          false,
        );
        setDragHud({
          text: `${newDeg >= 0 ? "+" : ""}${newDeg.toFixed(1)}°`,
          x: ptView.x,
          y: ptView.y,
        });
      }
    } else {
      const localPt = matApply(session.startInvViewTransform, ptView);
      const startLocal = handleLocalPoint(
        session.handle,
        session.startBoxW,
        session.startBoxH,
      );
      const affectsX = session.handle !== "top" && session.handle !== "bottom";
      const affectsY = session.handle !== "left" && session.handle !== "right";
      const isCorner = affectsX && affectsY;

      let ratioX = 1;
      if (affectsX) {
        const startSpan = startLocal.x - session.startPivotLocal.x;
        const curSpan = localPt.x - session.startPivotLocal.x;
        if (Math.abs(startSpan) >= Math.max(8, session.startBoxW * 0.14)) {
          ratioX = clamp(curSpan / startSpan, 0.2, 4.0);
        } else {
          const outSign = startLocal.x >= session.startBoxW * 0.5 ? 1 : -1;
          const delta =
            ((localPt.x - startLocal.x) * outSign) / Math.max(12, session.startBoxW);
          ratioX = clamp(1 + delta, 0.2, 4.0);
        }
      }

      let ratioY = 1;
      if (affectsY) {
        const startSpan = startLocal.y - session.startPivotLocal.y;
        const curSpan = localPt.y - session.startPivotLocal.y;
        if (Math.abs(startSpan) >= Math.max(8, session.startBoxH * 0.14)) {
          ratioY = clamp(curSpan / startSpan, 0.2, 4.0);
        } else {
          const outSign = startLocal.y >= session.startBoxH * 0.5 ? 1 : -1;
          const delta =
            ((localPt.y - startLocal.y) * outSign) / Math.max(12, session.startBoxH);
          ratioY = clamp(1 + delta, 0.2, 4.0);
        }
      }

      const finalRX = isCorner && shiftHeld ? (ratioX + ratioY) * 0.5 : ratioX;
      const finalRY = isCorner && shiftHeld ? (ratioX + ratioY) * 0.5 : ratioY;
      const nw = affectsX ? clamp(session.startWidth * finalRX, 0.25, 3.5) : session.startWidth;
      const nh = affectsY ? clamp(session.startHeight * finalRY, 0.25, 3.5) : session.startHeight;

      store.updateRig(
        (p) => ({
          ...p,
          partWidthScale: affectsX
            ? { ...p.partWidthScale, [session.slot]: nw }
            : p.partWidthScale,
          partHeightScale: affectsY
            ? { ...p.partHeightScale, [session.slot]: nh }
            : p.partHeightScale,
        }),
        false,
      );
      setDragHud({
        text: `W ${Math.round(nw * 100)}% × H ${Math.round(nh * 100)}%`,
        x: ptView.x,
        y: ptView.y,
      });
    }
  };

  const endTransformHandleDrag = (e: React.PointerEvent) => {
    const session = transformSessionRef.current;
    transformSessionRef.current = null;
    setActiveDragHandle(null);
    setDragHud(null);
    if (session && session.handle === "moveBodyPart") {
      const ptView = localPointer(e.clientX, e.clientY);
      if (
        Math.hypot(
          ptView.x - session.startDragView.x,
          ptView.y - session.startDragView.y,
        ) < 3
      ) {
        // Pure click inside current box: allow selecting overlapping parts underneath/on top
        selectBodyPartAt(ptView);
      }
    }
  };

  const bgInfo =
    STAGE_BACKGROUNDS.find((b) => b.id === store.rig.stageBackground) ??
    STAGE_BACKGROUNDS[0];

  const bothIk = store.rig.followChildrenOnMove && store.rig.followChildrenOnRotate;
  const anyIk = store.rig.followChildrenOnMove || store.rig.followChildrenOnRotate;
  const ikLabel = bothIk
    ? "IK M+R"
    : store.rig.followChildrenOnMove
      ? "IK Move"
      : store.rig.followChildrenOnRotate
        ? "IK Rot"
        : "IK Solo";

  return (
    <div className="flex h-full w-full flex-col overflow-hidden rounded-xl border border-border/60 bg-card/40">
      {/* Stage Toolbar */}
      {!cleanFeed && (
        <div className="flex flex-wrap items-center justify-between gap-2 border-b border-border/50 bg-[#12161e] px-3 py-2 text-xs">
          <div className="flex flex-wrap items-center gap-1.5">
            {/* Clickable Character Menu (File Ops = Emerald Green) */}
            <div className="relative">
              <button
                type="button"
                onClick={() => {
                  setCharMenuOpen((v) => !v);
                  setPoseMenuOpen(false);
                  setIkMenuOpen(false);
                }}
                className="inline-flex items-center gap-1.5 rounded-md border border-emerald-500/35 bg-emerald-500/15 px-2.5 py-1 font-semibold text-emerald-200 transition hover:bg-emerald-500/25"
                title="Click to load, switch, save, or create a character"
              >
                <PersonStanding className="h-3.5 w-3.5 text-emerald-400" />
                <span className="max-w-[150px] truncate">{store.rig.characterName}</span>
                <ChevronDown className="h-3 w-3 opacity-70" />
              </button>
              {charMenuOpen && (
                <div className="absolute left-0 top-full z-50 mt-1 w-52 rounded-xl border border-white/15 bg-[#161b26] p-1.5 text-xs shadow-2xl">
                  <button
                    type="button"
                    onClick={() => {
                      setCharMenuOpen(false);
                      onOpenLoadRig();
                    }}
                    className="flex w-full items-center gap-2 rounded-md px-2.5 py-1.5 text-left text-emerald-200 hover:bg-emerald-500/20"
                  >
                    <FolderOpen className="h-3.5 w-3.5 text-emerald-400" />
                    Load Character (.puppet.json)…
                  </button>
                  <button
                    type="button"
                    onClick={() => {
                      setCharMenuOpen(false);
                      onOpenNewRig();
                    }}
                    className="flex w-full items-center gap-2 rounded-md px-2.5 py-1.5 text-left text-emerald-200 hover:bg-emerald-500/20"
                  >
                    <FilePlus2 className="h-3.5 w-3.5 text-emerald-400" />
                    New Puppet…
                  </button>
                  <button
                    type="button"
                    onClick={() => {
                      setCharMenuOpen(false);
                      store.exportCharacterPackage(true);
                    }}
                    className="flex w-full items-center gap-2 rounded-md px-2.5 py-1.5 text-left text-emerald-200 hover:bg-emerald-500/20"
                  >
                    <Save className="h-3.5 w-3.5 text-emerald-400" />
                    Save Character Package…
                  </button>
                  <div className="my-1 h-px bg-white/10" />
                  <button
                    type="button"
                    onClick={() => {
                      setCharMenuOpen(false);
                      store.resetToDemoHuman();
                    }}
                    className="flex w-full items-center gap-2 rounded-md px-2.5 py-1.5 text-left text-slate-300 hover:bg-white/10"
                  >
                    <UserRound className="h-3.5 w-3.5 text-slate-400" />
                    Reset to Default Human
                  </button>
                </div>
              )}
            </div>

            {/* Unambiguous Calibrate Action Button (Rigging = Cyan/Teal) */}
            <button
              type="button"
              onClick={onCalibrateNow}
              className={`inline-flex items-center gap-1.5 rounded-md border px-2.5 py-1 font-semibold transition ${
                calibration.calibrated
                  ? "border-cyan-500/40 bg-cyan-500/15 text-cyan-200 hover:bg-cyan-500/25"
                  : "border-cyan-400 bg-cyan-500 text-black hover:bg-cyan-400"
              }`}
              title={
                calibration.calibrated
                  ? "Baseline calibrated — click to re-calibrate neutral face & body now"
                  : "Calibrate neutral face & body baseline now"
              }
            >
              <span
                className={`h-1.5 w-1.5 rounded-full ${
                  calibration.calibrated ? "bg-emerald-400" : "bg-amber-300"
                }`}
              />
              <Crosshair className="h-3 w-3" />
              {calibration.calibrated ? "Re-calibrate" : "Calibrate"}
            </button>

            {/* Hands-Free Pose Countdown Button + 5s / 10s / 15s Selector (Rigging = Cyan/Teal) */}
            <div className="relative inline-flex items-center rounded-md border border-cyan-500/35 bg-cyan-500/12">
              <button
                type="button"
                onClick={onStartCountdown}
                className={`inline-flex items-center gap-1 rounded-l-md px-2 py-1 font-mono text-[11px] font-semibold transition ${
                  countdownSeconds !== null
                    ? "bg-cyan-500 text-black"
                    : "text-cyan-200 hover:bg-cyan-500/20"
                }`}
                title={`${poseCountdownDuration}-second countdown to step back and adjust neutral A-Pose`}
              >
                <Timer className="h-3 w-3" />
                {countdownSeconds !== null ? `${countdownSeconds}s…` : `${poseCountdownDuration}s Pose`}
              </button>
              <button
                type="button"
                onClick={() => {
                  setPoseMenuOpen((v) => !v);
                  setCharMenuOpen(false);
                  setIkMenuOpen(false);
                }}
                className="border-l border-cyan-500/30 px-1.5 py-1 text-cyan-300 hover:bg-cyan-500/20"
                title="Choose pose countdown duration (5s / 10s / 15s)"
              >
                <ChevronDown className="h-3 w-3" />
              </button>
              {poseMenuOpen && (
                <div className="absolute left-0 top-full z-50 mt-1 w-32 rounded-lg border border-white/15 bg-[#161b26] p-1 text-xs shadow-2xl">
                  {[5, 10, 15].map((sec) => (
                    <button
                      key={sec}
                      type="button"
                      onClick={() => {
                        onChangePoseCountdownDuration(sec);
                        setPoseMenuOpen(false);
                      }}
                      className={`block w-full rounded px-2.5 py-1 text-left transition ${
                        poseCountdownDuration === sec
                          ? "bg-cyan-500/25 font-semibold text-cyan-200"
                          : "text-slate-300 hover:bg-white/10"
                      }`}
                    >
                      {poseCountdownDuration === sec ? `✓ ${sec} seconds` : `${sec} seconds`}
                    </button>
                  ))}
                </div>
              )}
            </div>
          </div>

          <div className="flex flex-wrap items-center gap-1.5">
            {/* Rig Setup (Teal — resumes live tracking!) vs Animate (Violet — IK keying) */}
            {canEditParts && anim && (
              <div className="inline-flex items-center rounded-md bg-black/45 p-0.5 text-[10.5px]">
                <button
                  type="button"
                  onClick={() => {
                    anim.setStageEditMode("rigSetup");
                    anim.setIsPlaying(false);
                    anim.setSourceMode("live");
                  }}
                  className={`rounded px-2 py-0.5 font-semibold transition ${
                    anim.stageEditMode === "rigSetup"
                      ? "bg-cyan-500 text-black"
                      : "text-slate-400 hover:text-white"
                  }`}
                  title="Edit character rig proportions and return to Live tracking"
                >
                  Rig Setup
                </button>
                <button
                  type="button"
                  onClick={() => {
                    anim.setStageEditMode("animate");
                    if (anim.sourceMode === "live") anim.setSourceMode("timeline");
                  }}
                  className={`rounded px-2 py-0.5 font-semibold transition ${
                    anim.stageEditMode === "animate"
                      ? "bg-violet-500 text-white"
                      : "text-slate-400 hover:text-white"
                  }`}
                  title="Pose limbs via IK target handles and insert keyframes on the timeline"
                >
                  Animate
                </button>
              </div>
            )}

            {/* Hierarchical FK/IK Follow Chain Switch (Rigging = Cyan/Teal) */}
            {canEditParts && (
              <div className="relative">
                <button
                  type="button"
                  onClick={() => {
                    setIkMenuOpen((v) => !v);
                    setCharMenuOpen(false);
                    setPoseMenuOpen(false);
                  }}
                  className={`inline-flex items-center gap-1 rounded-md px-2.5 py-1 font-mono text-[11px] font-semibold transition ${
                    anyIk
                      ? "bg-cyan-500/20 text-cyan-200 hover:bg-cyan-500/30"
                      : "bg-white/8 text-muted-foreground hover:bg-white/15"
                  }`}
                  title="Hierarchical Bone Chain: choose whether child limbs follow parent Move & Rotate"
                >
                  <Link2 className="h-3 w-3" />
                  {ikLabel}
                </button>
                {ikMenuOpen && (
                  <div className="absolute right-0 top-full z-40 mt-1 w-48 rounded-xl border border-white/15 bg-[#161b26] p-2 text-xs shadow-2xl">
                    <label className="flex cursor-pointer items-center justify-between rounded px-2 py-1.5 hover:bg-white/8">
                      <span>Children Follow Move</span>
                      <input
                        type="checkbox"
                        checked={store.rig.followChildrenOnMove}
                        onChange={(e) =>
                          store.updateRig(
                            (p) => ({ ...p, followChildrenOnMove: e.target.checked }),
                            true,
                          )
                        }
                        className="accent-cyan-400"
                      />
                    </label>
                    <label className="flex cursor-pointer items-center justify-between rounded px-2 py-1.5 hover:bg-white/8">
                      <span>Children Follow Rotate</span>
                      <input
                        type="checkbox"
                        checked={store.rig.followChildrenOnRotate}
                        onChange={(e) =>
                          store.updateRig(
                            (p) => ({ ...p, followChildrenOnRotate: e.target.checked }),
                            true,
                          )
                        }
                        className="accent-cyan-400"
                      />
                    </label>
                  </div>
                )}
              </div>
            )}

            {!compact && (
              <>
                <label
                  className="inline-flex items-center gap-1.5 rounded-full bg-white/8 px-2.5 py-1 text-[11px] text-muted-foreground"
                  title="Idle Motion / Sway Amount"
                >
                  <Activity className="h-3 w-3 text-cyan-400" />
                  <input
                    type="range"
                    min={0}
                    max={1}
                    step={0.05}
                    value={store.rig.idleMotionAmount}
                    onChange={(e) =>
                      store.updateRig((p) => ({
                        ...p,
                        idleMotionAmount: parseFloat(e.target.value),
                      }))
                    }
                    className="h-1 w-14 accent-cyan-400"
                  />
                  <span className="w-7 text-right font-mono">
                    {Math.round(store.rig.idleMotionAmount * 100)}%
                  </span>
                </label>

                <select
                  value={store.rig.stageBackground}
                  onChange={(e) =>
                    store.updateRig((p) => ({
                      ...p,
                      stageBackground: e.target.value as PuppetStageBackground,
                    }))
                  }
                  className="rounded-md border border-white/10 bg-black/40 px-2 py-1 text-[11px] text-foreground outline-none"
                >
                  {STAGE_BACKGROUNDS.map((bg) => (
                    <option key={bg.id} value={bg.id} className="bg-[#161a24] text-white">
                      {bg.label}
                    </option>
                  ))}
                </select>
              </>
            )}

            <div className="inline-flex items-center rounded-md border border-white/10 bg-black/30">
              <button
                type="button"
                onClick={() => setZoom((z) => clamp(Number((z - 0.15).toFixed(2)), 0.4, 5.0))}
                className="px-1.5 py-1 text-muted-foreground hover:text-foreground"
                title="Zoom Out"
              >
                <ZoomOut className="h-3 w-3" />
              </button>
              <button
                type="button"
                onClick={handleDoubleClick}
                className="min-w-[40px] px-1 text-center font-mono text-[11px] text-foreground"
                title="Reset Zoom & Position"
              >
                {Math.round(zoom * 100)}%
              </button>
              <button
                type="button"
                onClick={() => setZoom((z) => clamp(Number((z + 0.15).toFixed(2)), 0.4, 5.0))}
                className="px-1.5 py-1 text-muted-foreground hover:text-foreground"
                title="Zoom In (or scroll mouse wheel on stage)"
              >
                <ZoomIn className="h-3 w-3" />
              </button>
            </div>

            <button
              type="button"
              onClick={() => setFrozen((f) => !f)}
              className={`inline-flex items-center gap-1 rounded-md px-2 py-1 font-medium transition ${
                frozen
                  ? "bg-sky-500 text-white"
                  : "bg-white/8 text-muted-foreground hover:bg-white/15 hover:text-foreground"
              }`}
              title="Freeze puppet pose while editing parts"
            >
              <Snowflake className="h-3 w-3" />
              {!compact && "Freeze"}
            </button>

            <button
              type="button"
              onClick={() =>
                store.updateRig(
                  (p) => ({ ...p, showFullBodyLegs: !p.showFullBodyLegs }),
                  true,
                )
              }
              className={`inline-flex items-center gap-1 rounded-md px-2 py-1 font-medium transition ${
                store.rig.showFullBodyLegs
                  ? "bg-cyan-500/25 text-cyan-200 ring-1 ring-cyan-400/40 hover:bg-cyan-500/35"
                  : "bg-white/8 text-muted-foreground hover:bg-white/15"
              }`}
              title="Toggle full-body legs"
            >
              Full Body
            </button>

            {store.rig.showFullBodyLegs && (
              <button
                type="button"
                onClick={() =>
                  store.updateRig(
                    (p) => ({ ...p, pinFeetToGround: !p.pinFeetToGround }),
                    true,
                  )
                }
                className={`inline-flex items-center gap-1 rounded-md px-2 py-1 font-semibold transition ${
                  store.rig.pinFeetToGround
                    ? "bg-cyan-500 text-black hover:bg-cyan-400"
                    : "bg-white/8 text-muted-foreground hover:bg-white/15 hover:text-foreground"
                }`}
                title="Pin Feet to Ground: feet stay planted when moving torso for squats, hip sways & jumps (feet lift off automatically when jumping above leg reach)"
              >
                <Anchor className="h-3 w-3" />
                {!compact && "Pin Feet"}
              </button>
            )}

            {canEditParts && (
              <button
                type="button"
                onClick={() => setShowPins((s) => !s)}
                className={`inline-flex items-center gap-1 rounded-md px-2 py-1 font-semibold transition ${
                  showPins
                    ? "bg-cyan-500 text-black hover:bg-cyan-400"
                    : "bg-white/8 text-muted-foreground hover:bg-white/15 hover:text-foreground"
                }`}
                title="Show & edit rig joint pins directly on the main stage (drag pins to move, double-click to reset)"
              >
                <Pin className="h-3 w-3" />
                {!compact && (showPins ? "Edit Pins" : "Pins")}
              </button>
            )}

            <button
              type="button"
              onClick={onToggleFullStage}
              className="inline-flex items-center rounded-md bg-white/8 p-1.5 text-muted-foreground transition hover:bg-white/15 hover:text-foreground"
              title={isFullStage ? "Exit Full Stage" : "Full Stage Preview"}
            >
              {isFullStage ? (
                <Minimize2 className="h-3.5 w-3.5" />
              ) : (
                <Maximize2 className="h-3.5 w-3.5" />
              )}
            </button>
          </div>
        </div>
      )}

      {/* Main 60 FPS Canvas Stage + Interactive Free Transform Overlay */}
      <div
        ref={containerRef}
        className="relative flex-1 overflow-hidden select-none"
        style={{ backgroundColor: bgInfo.cssColor }}
        onClick={() => {
          if (contextMenu) setContextMenu(null);
        }}
      >
        <canvas
          ref={canvasRef}
          onPointerDown={handleStagePointerDown}
          onPointerMove={handleStagePointerMove}
          onPointerUp={handleStagePointerUp}
          onDoubleClick={handleDoubleClick}
          onContextMenu={(e) => {
            if (!canEditParts) return;
            e.preventDefault();
            const pt = localPointer(e.clientX, e.clientY);
            if (selectBodyPartAt(pt)) {
              setTimeout(() => {
                setContextMenu({ x: pt.x, y: pt.y, slot: storeRef.current.selectedSlot });
              }, 0);
            }
          }}
          className={`h-full w-full ${canEditParts ? "cursor-crosshair" : "cursor-grab"}`}
        />

        {/* On-Stage Free Transform Box (Cyan = Rig Setup Move/Resize/Rotate | Violet = Animate Keyframe Pose Move/Rotate) */}
        {canEditParts && store.showStageTransformBox && activeOverlayBox && !anim?.isRecording && (
          <FreeTransformOverlaySVG
            box={activeOverlayBox}
            stageW={stageSize.w}
            stageH={stageSize.h}
            layerIndex={store.rig.layerStack.indexOf(activeOverlayBox.slot)}
            isAnimateMode={Boolean(anim && anim.stageEditMode === "animate")}
            activeHandle={activeDragHandle}
            dragHud={dragHud}
            onStartHandle={startTransformHandleDrag}
            onMoveHandle={moveTransformHandleDrag}
            onEndHandle={endTransformHandleDrag}
            onContextMenu={(e) => {
              e.preventDefault();
              e.stopPropagation();
              const pt = localPointer(e.clientX, e.clientY);
              setContextMenu({ x: pt.x, y: pt.y, slot: activeOverlayBox.slot });
            }}
          />
        )}

        {/* Right-Click Context Menu on Selected Stage Part */}
        {contextMenu && (
          <div
            style={{
              left: Math.min(stageSize.w - 190, Math.max(8, contextMenu.x)),
              top: Math.min(stageSize.h - 240, Math.max(8, contextMenu.y)),
            }}
            className="absolute z-40 w-48 rounded-xl border border-white/15 bg-[#151923]/95 p-1.5 text-xs text-foreground shadow-2xl backdrop-blur"
            onClick={(e) => e.stopPropagation()}
          >
            {anim && anim.stageEditMode === "animate" && (
              <>
                <button
                  type="button"
                  onClick={() => {
                    const animSlot = normalizeAnimSlot(contextMenu.slot);
                    const t = anim.playheadTimeRef.current;
                    anim.mutateActiveClip((clip) => {
                      if (animSlot === "tail") {
                        setScalarKeyframe(clip, CH.tailSway, t, 0, "easeInOut", true);
                      } else {
                        setScalarKeyframe(clip, `${animSlot}.fkRot`, t, 0, "easeInOut", true);
                      }
                      setScalarKeyframe(clip, `${animSlot}.offsetX`, t, 0, "easeInOut", true);
                      setScalarKeyframe(clip, `${animSlot}.offsetY`, t, 0, "easeInOut", true);
                    }, true);
                    setContextMenu(null);
                  }}
                  className="block w-full rounded px-2.5 py-1 text-left text-[11px] font-semibold text-violet-300 hover:bg-violet-500/25 hover:text-violet-100"
                >
                  Reset Animated Pose (Key 0)
                </button>
                <div className="my-1 border-t border-white/10" />
              </>
            )}
            <ContextBtn
              label="Bring Forward"
              onClick={() => {
                store.moveLayerForward(contextMenu.slot);
                setContextMenu(null);
              }}
            />
            <ContextBtn
              label="Send Backward"
              onClick={() => {
                store.moveLayerBackward(contextMenu.slot);
                setContextMenu(null);
              }}
            />
            <ContextBtn
              label="Bring to Front"
              onClick={() => {
                store.moveLayerToFront(contextMenu.slot);
                setContextMenu(null);
              }}
            />
            <ContextBtn
              label="Send to Back"
              onClick={() => {
                store.moveLayerToBack(contextMenu.slot);
                setContextMenu(null);
              }}
            />
            <div className="my-1 border-t border-white/10" />
            <ContextBtn
              label={
                store.rig.partFlipH[contextMenu.slot]
                  ? "Unflip Horizontal"
                  : "Flip Horizontal"
              }
              onClick={() => {
                store.updateRig(
                  (p) => ({
                    ...p,
                    partFlipH: {
                      ...p.partFlipH,
                      [contextMenu.slot]: !p.partFlipH[contextMenu.slot],
                    },
                  }),
                  true,
                );
                setContextMenu(null);
              }}
            />
            <ContextBtn
              label={
                store.rig.partFlipV[contextMenu.slot] ? "Unflip Vertical" : "Flip Vertical"
              }
              onClick={() => {
                store.updateRig(
                  (p) => ({
                    ...p,
                    partFlipV: {
                      ...p.partFlipV,
                      [contextMenu.slot]: !p.partFlipV[contextMenu.slot],
                    },
                  }),
                  true,
                );
                setContextMenu(null);
              }}
            />
            <div className="my-1 border-t border-white/10" />
            <ContextBtn
              label={`${store.rig.followChildrenOnMove ? "✓ " : ""}Children Follow Move`}
              onClick={() => {
                store.updateRig(
                  (p) => ({ ...p, followChildrenOnMove: !p.followChildrenOnMove }),
                  true,
                );
                setContextMenu(null);
              }}
            />
            <ContextBtn
              label={`${store.rig.followChildrenOnRotate ? "✓ " : ""}Children Follow Rotate`}
              onClick={() => {
                store.updateRig(
                  (p) => ({ ...p, followChildrenOnRotate: !p.followChildrenOnRotate }),
                  true,
                );
                setContextMenu(null);
              }}
            />
            <div className="my-1 border-t border-white/10" />
            <ContextBtn
              label="Reset Part Transform"
              onClick={() => {
                store.resetPartTransform(contextMenu.slot);
                setContextMenu(null);
              }}
            />
            <ContextBtn
              label="Hide Selection Box"
              onClick={() => {
                store.setShowStageTransformBox(false);
                setContextMenu(null);
              }}
            />
          </div>
        )}

        {/* Interactive On-Stage IK Target Rings in Animate Mode (Torso/Jump + L/R Hand + L/R Foot IK) */}
        {!cleanFeed && anim && ikHandles.length > 0 && (
          <div className="pointer-events-none absolute inset-0 z-20">
            {/* Subtle Floor Reference Guide when Pin Feet is active in Animate Mode */}
            {groundLineViewY !== null && (
              <div
                style={{ top: groundLineViewY }}
                className={`pointer-events-none absolute left-4 right-4 border-t border-dashed transition-opacity ${
                  activeIkDrag === "torsoRoot" ||
                  activeIkDrag === "leftFoot" ||
                  activeIkDrag === "rightFoot"
                    ? "border-cyan-400/75 opacity-100"
                    : "border-cyan-400/30 opacity-65"
                }`}
              >
                <span className="absolute right-1 -top-4 rounded bg-black/65 px-1.5 py-0.5 font-mono text-[9px] text-cyan-300">
                  Floor (Feet Pinned)
                </span>
              </div>
            )}

            {ikHandles.map((h) => {
              const isDragging = activeIkDrag === h.kind;
              const isTorso = h.kind === "torsoRoot";
              return (
                <div
                  key={h.kind}
                  style={{
                    left: h.viewPt.x,
                    top: h.viewPt.y,
                    borderColor: isDragging ? "#fde047" : h.color,
                    backgroundColor: isDragging ? h.color : `${h.color}33`,
                  }}
                  title={
                    isTorso
                      ? `Drag ${h.label} down to squat, sideways to sway, or UP to jump! Double-click to reset to standing.`
                      : `Drag ${h.label} to pose whole limb & auto-keyframe at playhead`
                  }
                  onDoubleClick={(e) => {
                    if (!isTorso || !anim) return;
                    e.stopPropagation();
                    const t = anim.playheadTimeRef.current;
                    anim.mutateActiveClip((clip) => {
                      setScalarKeyframe(clip, CH.rootX, t, 0, "easeInOut", true);
                      setScalarKeyframe(clip, CH.rootY, t, 0, "easeInOut", true);
                    }, true);
                  }}
                  onPointerDown={(e) => {
                    e.stopPropagation();
                    e.currentTarget.setPointerCapture(e.pointerId);
                    setActiveIkDrag(h.kind);
                    const pt = localPointer(e.clientX, e.clientY);
                    const invZ = matInvert(viewZoomTransform(stageSize.w, stageSize.h, zoom));
                    const stagePt = matApply(invZ, pt);
                    const curPose = evaluateClipAt(
                      anim.activeClip,
                      anim.playheadTimeRef.current,
                    );
                    let initRootX = curPose.rootX;
                    let initRootY = curPose.rootY;
                    if (h.kind === "torsoRoot" && anim.isRecording) {
                      if (stageDragActiveDuringRecRef.current) {
                        initRootX = liveRecordRootOffsetRef.current.x;
                        initRootY = liveRecordRootOffsetRef.current.y;
                      } else {
                        if (anim.sourceMode !== "overdub") {
                          initRootX = 0;
                          initRootY = 0;
                        }
                        liveRecordRootOffsetRef.current = { x: initRootX, y: initRootY };
                        stageDragActiveDuringRecRef.current = true;
                      }
                    }
                    ikDragRef.current = {
                      kind: h.kind,
                      originStage: h.originStage,
                      spanStage: h.spanStage,
                      startStagePt: stagePt,
                      startRootX: initRootX,
                      startRootY: initRootY,
                      didPushUndo: false,
                    };
                  }}
                  onPointerMove={(e) => {
                    const drag = ikDragRef.current;
                    if (!drag || drag.kind !== h.kind || !anim) return;
                    e.stopPropagation();
                    const pt = localPointer(e.clientX, e.clientY);
                    const invZ = matInvert(viewZoomTransform(stageSize.w, stageSize.h, zoom));
                    const stagePt = matApply(invZ, pt);
                    const t = anim.playheadTimeRef.current;

                    if (drag.kind === "torsoRoot") {
                      const dxStage = stagePt.x - drag.startStagePt.x;
                      const dyStage = stagePt.y - drag.startStagePt.y;
                      const unitX = Math.max(24, stageSize.w * 0.16);
                      const unitY = Math.max(24, stageSize.h * 0.14);
                      const nextRootX = clamp(drag.startRootX + dxStage / unitX, -12.0, 12.0);
                      const nextRootY = clamp(drag.startRootY + dyStage / unitY, -12.0, 12.0);
                      if (anim.isRecording) {
                        // Live recording puppeteering via the amber Body Move handle!
                        liveRecordRootOffsetRef.current = { x: nextRootX, y: nextRootY };
                        stageDragActiveDuringRecRef.current = true;
                        setDragHud({
                          text: `Rec Move ${Math.round(nextRootX * unitX)}, ${Math.round(nextRootY * unitY)} px`,
                          x: pt.x,
                          y: pt.y,
                        });
                        return;
                      }
                      const recordUndo = !drag.didPushUndo;
                      drag.didPushUndo = true;
                      anim.mutateActiveClip((clip) => {
                        setScalarKeyframe(clip, CH.rootX, t, nextRootX, "easeInOut", true);
                        setScalarKeyframe(clip, CH.rootY, t, nextRootY, "easeInOut", true);
                      }, recordUndo);
                      const liftPx = Math.round(-nextRootY * unitY);
                      const label =
                        liftPx > 6
                          ? `Jump +${liftPx}px`
                          : liftPx < -6
                            ? `Squat ${liftPx}px`
                            : `Body ${Math.round(nextRootX * unitX)}px`;
                      setDragHud({ text: label, x: pt.x, y: pt.y });
                      return;
                    }
                    const recordUndo = !drag.didPushUndo;
                    drag.didPushUndo = true;

                    const ikX = clamp(
                      (stagePt.x - drag.originStage.x) / drag.spanStage,
                      -1.35,
                      1.35,
                    );
                    const ikY = clamp(
                      (stagePt.y - drag.originStage.y) / drag.spanStage,
                      -1.35,
                      1.35,
                    );
                    // Compute natural smooth 2-bone elbow -> wrist forearm direction matching stage IK 1:1 (zero snap!)
                    const isLeft = drag.kind === "leftHand" || drag.kind === "leftFoot";
                    const chosenElbow = solveTwoBoneIKElbow(
                      { x: 0, y: 0 },
                      { x: ikX, y: ikY },
                      0.51,
                      0.49,
                      isLeft,
                      store.rig.humanAnatomyConstraints,
                      null,
                      null,
                      1,
                    );
                    const foreAngle = Math.atan2(ikY - chosenElbow.y, ikX - chosenElbow.x) + Math.PI * 0.5;

                    anim.mutateActiveClip((clip) => {
                      if (drag.kind === "leftHand") {
                        setScalarKeyframe(clip, CH.armLIkX, t, ikX, "easeInOut", true);
                        setScalarKeyframe(clip, CH.armLIkY, t, ikY, "easeInOut", true);
                        setScalarKeyframe(clip, CH.armLWristRot, t, foreAngle, "easeInOut", true);
                      } else if (drag.kind === "rightHand") {
                        setScalarKeyframe(clip, CH.armRIkX, t, ikX, "easeInOut", true);
                        setScalarKeyframe(clip, CH.armRIkY, t, ikY, "easeInOut", true);
                        setScalarKeyframe(clip, CH.armRWristRot, t, foreAngle, "easeInOut", true);
                      } else if (drag.kind === "leftFoot") {
                        setScalarKeyframe(clip, CH.legLIkX, t, ikX, "easeInOut", true);
                        setScalarKeyframe(clip, CH.legLIkY, t, ikY, "easeInOut", true);
                        setScalarKeyframe(clip, CH.legLFootTilt, t, clamp(ikX * 0.25, -0.35, 0.35), "easeInOut", true);
                      } else if (drag.kind === "rightFoot") {
                        setScalarKeyframe(clip, CH.legRIkX, t, ikX, "easeInOut", true);
                        setScalarKeyframe(clip, CH.legRIkY, t, ikY, "easeInOut", true);
                        setScalarKeyframe(clip, CH.legRFootTilt, t, clamp(ikX * 0.25, -0.35, 0.35), "easeInOut", true);
                      }
                    }, recordUndo);
                  }}
                  onPointerUp={(e) => {
                    e.stopPropagation();
                    if (e.currentTarget.hasPointerCapture(e.pointerId)) {
                      e.currentTarget.releasePointerCapture(e.pointerId);
                    }
                    ikDragRef.current = null;
                    setActiveIkDrag(null);
                    setDragHud(null);
                  }}
                  className={`pointer-events-auto absolute flex -translate-x-1/2 -translate-y-1/2 cursor-grab items-center justify-center border-2 shadow-lg transition-transform hover:scale-125 active:cursor-grabbing ${
                    isTorso ? "h-7 w-7 rounded-lg" : "h-5 w-5 rounded-full"
                  }`}
                >
                  {isTorso ? (
                    <Move className="h-3.5 w-3.5 text-white drop-shadow" />
                  ) : (
                    <span className="h-1.5 w-1.5 rounded-full bg-white" />
                  )}
                </div>
              );
            })}
          </div>
        )}

        {/* Interactive On-Stage Rig Pin Editor (active when Pins button is ON!) */}
        {!cleanFeed && canEditParts && showPins && stageEditablePins.length > 0 && (
          <div className="pointer-events-none absolute inset-0 z-30">
            {stageEditablePins.map((pinItem) => {
              const isDraggingThis = activeStagePinKey === pinItem.key;
              const slotTitle = SLOT_META_BY_ID[pinItem.pinSlot]?.title ?? pinItem.pinSlot;
              return (
                <div
                  key={pinItem.key}
                  style={{
                    left: pinItem.viewPt.x,
                    top: pinItem.viewPt.y,
                  }}
                  title={`${slotTitle} · ${pinItem.name} (${Math.round(pinItem.x * 100)}%, ${Math.round(pinItem.y * 100)}%) — Drag to move · Double-click to reset`}
                  onPointerDown={(e) => {
                    if (e.button !== 0) return;
                    e.stopPropagation();
                    setContextMenu(null);
                    e.currentTarget.setPointerCapture(e.pointerId);
                    const meta = SLOT_META_BY_ID[pinItem.pinSlot];
                    if (meta) store.setSelectedCategory(meta.category);
                    store.setSelectedSlot(pinItem.pinSlot);
                    store.setSelectedPinId(pinItem.pinId);
                    // Record undo snapshot once at drag start
                    store.updateRig((p) => ({ ...p }), true);
                    pinDragSessionRef.current = {
                      key: pinItem.key,
                      pinSlot: pinItem.pinSlot,
                      pinId: pinItem.pinId,
                      name: pinItem.name,
                      startInvViewXf: matInvert(pinItem.viewXf),
                      localW: pinItem.localW,
                      localH: pinItem.localH,
                    };
                    setActiveStagePinKey(pinItem.key);
                  }}
                  onPointerMove={(e) => {
                    const drag = pinDragSessionRef.current;
                    if (!drag || drag.key !== pinItem.key) return;
                    e.stopPropagation();
                    const pt = localPointer(e.clientX, e.clientY);
                    const localPt = matApply(drag.startInvViewXf, pt);
                    const u = clamp(localPt.x / Math.max(1, drag.localW), 0.01, 0.99);
                    const v = clamp(localPt.y / Math.max(1, drag.localH), 0.01, 0.99);
                    store.updatePin(drag.pinSlot, drag.pinId, u, v);
                    const title = SLOT_META_BY_ID[drag.pinSlot]?.title ?? drag.pinSlot;
                    setDragHud({
                      text: `${title} · ${drag.name} (${(u * 100).toFixed(1)}%, ${(v * 100).toFixed(1)}%)`,
                      x: pt.x,
                      y: pt.y,
                    });
                  }}
                  onPointerUp={(e) => {
                    if (pinDragSessionRef.current?.key !== pinItem.key) return;
                    e.stopPropagation();
                    if (e.currentTarget.hasPointerCapture(e.pointerId)) {
                      e.currentTarget.releasePointerCapture(e.pointerId);
                    }
                    pinDragSessionRef.current = null;
                    setActiveStagePinKey(null);
                    setDragHud(null);
                  }}
                  onDoubleClick={(e) => {
                    e.stopPropagation();
                    store.resetSinglePin(pinItem.pinSlot, pinItem.pinId);
                  }}
                  className={`pointer-events-auto absolute -translate-x-1/2 -translate-y-1/2 cursor-move rounded-full border-2 shadow-md transition-transform ${
                    isDraggingThis || pinItem.isSelectedPin
                      ? "z-30 h-4 w-4 scale-125 border-white bg-amber-400 ring-2 ring-black/60"
                      : pinItem.isSelectedPart
                        ? "z-20 h-3.5 w-3.5 border-black bg-cyan-400 hover:scale-125"
                        : "z-10 h-2.5 w-2.5 border-black/80 bg-cyan-300/70 opacity-65 hover:scale-150 hover:opacity-100"
                  }`}
                >
                  {pinItem.isSelectedPart && (
                    <span
                      className={`pointer-events-none absolute left-1/2 top-full mt-1 -translate-x-1/2 whitespace-nowrap rounded px-1.5 py-0.5 text-[9.5px] font-medium shadow ${
                        isDraggingThis || pinItem.isSelectedPin
                          ? "bg-amber-400 text-black font-semibold"
                          : "bg-black/80 text-cyan-100 border border-cyan-400/35"
                      }`}
                    >
                      {pinItem.name}
                    </span>
                  )}
                </div>
              );
            })}

            {/* Unobtrusive Stage Pin Mode Guide */}
            <div className="pointer-events-none absolute bottom-2.5 left-2.5 rounded-lg border border-cyan-400/35 bg-black/75 px-2.5 py-1 text-[10px] text-cyan-200 backdrop-blur">
              <span className="font-semibold text-cyan-300">Pin Edit Mode</span> · Drag pins directly on stage · Double-click pin to reset · Scroll to zoom
            </div>
          </div>
        )}

        {/* Floating Drag HUD (when dragging IK or Stage Pins without Transform Box) */}
        {dragHud && !activeDragHandle && (
          <div
            style={{
              left: clamp(dragHud.x + 14, 12, Math.max(12, stageSize.w - 220)),
              top: clamp(dragHud.y - 30, 8, Math.max(8, stageSize.h - 32)),
            }}
            className="pointer-events-none absolute z-50 rounded-md border border-cyan-400/40 bg-black/85 px-2 py-1 font-mono text-[10.5px] font-semibold text-white shadow-xl"
          >
            {dragHud.text}
          </div>
        )}

        {/* Live Recording Stage Drag Banner */}
        {anim?.isRecording && !cleanFeed && (
          <div className="pointer-events-none absolute bottom-3 left-1/2 z-40 flex -translate-x-1/2 items-center gap-2 rounded-full border border-red-500/60 bg-black/80 px-3.5 py-1.5 text-[11px] font-semibold text-red-200 shadow-lg backdrop-blur">
            <span className="h-2 w-2 animate-pulse rounded-full bg-red-500" />
            <span>
              {anim.sourceMode === "overdub" ? "Overdub Recording" : "Recording"} — Drag anywhere on
              stage to move character
            </span>
          </div>
        )}

        {/* Countdown Overlay */}
        {countdownSeconds !== null && (
          <div className="pointer-events-none absolute inset-0 flex items-center justify-center bg-black/25 backdrop-blur-[1px]">
            <div className="flex flex-col items-center rounded-2xl border border-cyan-400/40 bg-black/75 px-8 py-5 text-center shadow-2xl">
              <span className="text-5xl font-bold text-cyan-400">{countdownSeconds}</span>
              <span className="mt-1 text-xs font-medium text-white/85">
                Hold neutral A-Pose facing camera…
              </span>
            </div>
          </div>
        )}
      </div>
    </div>
  );
}

function ContextBtn({ label, onClick }: { label: string; onClick: () => void }) {
  return (
    <button
      type="button"
      onClick={onClick}
      className="block w-full rounded px-2.5 py-1 text-left text-[11px] hover:bg-cyan-500/20 hover:text-cyan-200"
    >
      {label}
    </button>
  );
}

// ── Interactive SVG Free Transform Overlay ─────────────────────────────────

function FreeTransformOverlaySVG({
  box,
  stageW,
  stageH,
  layerIndex,
  isAnimateMode = false,
  activeHandle,
  dragHud,
  onStartHandle,
  onMoveHandle,
  onEndHandle,
  onContextMenu,
}: {
  box: {
    slot: PuppetPartSlot;
    boxW: number;
    boxH: number;
    boxToView: Mat2D;
    pivotView: Point;
  };
  stageW: number;
  stageH: number;
  layerIndex: number;
  isAnimateMode?: boolean;
  activeHandle: HandleKind | null;
  dragHud: { text: string; x: number; y: number } | null;
  onStartHandle: (e: React.PointerEvent, handle: HandleKind) => void;
  onMoveHandle: (e: React.PointerEvent) => void;
  onEndHandle: (e: React.PointerEvent) => void;
  onContextMenu: (e: React.MouseEvent) => void;
}) {
  const { boxW: w, boxH: h, boxToView, pivotView } = box;
  const tl = matApply(boxToView, { x: 0, y: 0 });
  const tm = matApply(boxToView, { x: w * 0.5, y: 0 });
  const tr = matApply(boxToView, { x: w, y: 0 });
  const rm = matApply(boxToView, { x: w, y: h * 0.5 });
  const br = matApply(boxToView, { x: w, y: h });
  const bm = matApply(boxToView, { x: w * 0.5, y: h });
  const bl = matApply(boxToView, { x: 0, y: h });
  const lm = matApply(boxToView, { x: 0, y: h * 0.5 });
  const center = matApply(boxToView, { x: w * 0.5, y: h * 0.5 });

  const edgeDx = tr.x - tl.x;
  const edgeDy = tr.y - tl.y;
  const edgeLen = Math.max(1, Math.hypot(edgeDx, edgeDy));
  const candA = { x: edgeDy / edgeLen, y: -edgeDx / edgeLen };
  const candB = { x: -edgeDy / edgeLen, y: edgeDx / edgeLen };
  const dotA = candA.x * (tm.x - center.x) + candA.y * (tm.y - center.y);
  const upDir = dotA >= 0 ? candA : candB;
  const rotHandle = { x: tm.x + upDir.x * 26, y: tm.y + upDir.y * 26 };

  const handles: { kind: HandleKind; pos: Point }[] = [
    { kind: "topLeft", pos: tl },
    { kind: "top", pos: tm },
    { kind: "topRight", pos: tr },
    { kind: "right", pos: rm },
    { kind: "bottomRight", pos: br },
    { kind: "bottom", pos: bm },
    { kind: "bottomLeft", pos: bl },
    { kind: "left", pos: lm },
  ];

  const chipX = clamp((bl.x + br.x) * 0.5, 60, stageW - 60);
  const chipY = clamp(Math.max(bl.y, br.y) + 16, 28, stageH - 16);
  const title = SLOT_META_BY_ID[box.slot]?.title ?? box.slot;
  const strokeColor = isAnimateMode
    ? "rgba(167, 139, 250, 0.92)"
    : "rgba(34, 211, 238, 0.92)";
  const fillColor = isAnimateMode
    ? "rgba(139, 92, 246, 0.05)"
    : "rgba(34, 211, 238, 0.03)";

  return (
    <div className="pointer-events-none absolute inset-0 z-10">
      <svg className="h-full w-full overflow-visible">
        {/* Draggable interior quad */}
        <polygon
          points={`${tl.x},${tl.y} ${tr.x},${tr.y} ${br.x},${br.y} ${bl.x},${bl.y}`}
          fill={fillColor}
          stroke={strokeColor}
          strokeWidth={1.5}
          strokeDasharray={isAnimateMode ? "5 3" : undefined}
          className="pointer-events-auto cursor-move"
          onPointerDown={(e) => onStartHandle(e, "moveBodyPart")}
          onPointerMove={onMoveHandle}
          onPointerUp={onEndHandle}
          onContextMenu={onContextMenu}
        />

        {/* Rotation stem */}
        <line
          x1={tm.x}
          y1={tm.y}
          x2={rotHandle.x}
          y2={rotHandle.y}
          stroke={strokeColor}
          strokeWidth={1.5}
        />

        {/* Pivot crosshair */}
        <g transform={`translate(${pivotView.x}, ${pivotView.y})`}>
          <circle r={5.5} fill="none" stroke="rgba(0,0,0,0.75)" strokeWidth={2.5} />
          <circle r={5.5} fill="none" stroke="#facc15" strokeWidth={1.4} />
          <line x1={-7} y1={0} x2={7} y2={0} stroke="#facc15" strokeWidth={1.2} />
          <line x1={0} y1={-7} x2={0} y2={7} stroke="#facc15" strokeWidth={1.2} />
        </g>

        {/* 8 Resize Handles (shown only in Rig Setup mode so Animate mode never accidentally stretches base proportions) */}
        {!isAnimateMode &&
          handles.map((hItem) => {
            const active = activeHandle === hItem.kind;
            return (
              <g
                key={hItem.kind}
                transform={`translate(${hItem.pos.x}, ${hItem.pos.y})`}
                className="pointer-events-auto cursor-nwse-resize"
                onPointerDown={(e) => onStartHandle(e, hItem.kind)}
                onPointerMove={onMoveHandle}
                onPointerUp={onEndHandle}
              >
                <rect x={-10} y={-10} width={20} height={20} fill="transparent" />
                <rect
                  x={-4}
                  y={-4}
                  width={8}
                  height={8}
                  rx={1.5}
                  fill={active ? "#facc15" : "#ffffff"}
                  stroke="#000000"
                  strokeWidth={1.2}
                />
              </g>
            );
          })}
      </svg>

      {/* Rotation Lollipop Handle */}
      <div
        style={{ left: rotHandle.x, top: rotHandle.y }}
        className="pointer-events-auto absolute -translate-x-1/2 -translate-y-1/2 cursor-grab p-1.5"
        title={
          isAnimateMode
            ? `Drag to rotate & keyframe ${title} around its joint pivot (Hold Shift to snap 15°)`
            : "Drag to rotate around joint pivot (Hold Shift to snap 15°)"
        }
        onPointerDown={(e) => onStartHandle(e, "rotate")}
        onPointerMove={onMoveHandle}
        onPointerUp={onEndHandle}
      >
        <div
          className={`flex h-4 w-4 items-center justify-center rounded-full border border-black shadow ${
            activeHandle === "rotate"
              ? "bg-yellow-400"
              : isAnimateMode
                ? "bg-violet-400"
                : "bg-cyan-400"
          }`}
        >
          <RotateCw className="h-2.5 w-2.5 text-black" />
        </div>
      </div>

      {/* Selected Part Label Chip */}
      <div
        style={{ left: chipX, top: chipY }}
        className={`absolute -translate-x-1/2 -translate-y-1/2 whitespace-nowrap rounded-full border bg-black/80 px-2 py-0.5 text-[10px] font-semibold text-white shadow ${
          isAnimateMode ? "border-violet-400/80" : "border-cyan-400/70"
        }`}
      >
        {title}{" "}
        {isAnimateMode ? (
          <span className="font-mono text-[9px] text-violet-300">· Keyframe Pose</span>
        ) : (
          layerIndex >= 0 && (
            <span className="font-mono text-[9px] text-cyan-300">#{layerIndex + 1}</span>
          )
        )}
      </div>

      {/* Live Drag Readout HUD */}
      {dragHud && (
        <div
          style={{
            left: clamp(dragHud.x + 28, 60, stageW - 60),
            top: clamp(dragHud.y - 24, 20, stageH - 20),
          }}
          className="absolute -translate-x-1/2 -translate-y-1/2 rounded bg-yellow-400 px-2 py-0.5 font-mono text-[10px] font-bold text-black shadow-lg"
        >
          {dragHud.text}
        </div>
      )}
    </div>
  );
}

// ── Exact 1:1 Port of PuppetStudioView.swift Unified Stage Layout Engine ───

interface ArmSmoothEntry {
  /** Shoulder-relative offsets so moving the torso/body NEVER lags the arms behind! */
  clavicleShift: Point;
  elbowRel: Point;
  wristRel: Point;
  angle: number;
}

interface AnimSmoothState {
  lastFrame: TrackedFrame | null;
  frozenTimeSec: number;
  smoothHeadX: number;
  smoothHeadY: number;
  smoothRoll: number;
  smoothYaw: number;
  smoothPitch: number;
  smoothMouth: number;
  smoothSmile: number;
  smoothPucker: number;
  smoothBrow: number;
  smoothFurrow: number;
  smoothBlinkL: number;
  smoothBlinkR: number;
  smoothArmL: ArmSmoothEntry | null;
  smoothArmR: ArmSmoothEntry | null;
}

function makeAnchoredTransform(
  pivotStage: Point,
  rotationRad: number,
  flipX: number,
  flipY: number,
  pivotUV: Point,
  width: number,
  height: number,
) {
  let localXf = matIdentity();
  localXf = matTranslate(localXf, pivotStage.x, pivotStage.y);
  localXf = matRotate(localXf, rotationRad);
  localXf = matScale(localXf, flipX, flipY);
  localXf = matTranslate(localXf, -pivotUV.x * width, -pivotUV.y * height);

  const effW = Math.max(4, Math.abs(flipX) * width);
  const effH = Math.max(4, Math.abs(flipY) * height);
  const effU = flipX < 0 ? 1 - pivotUV.x : pivotUV.x;
  const effV = flipY < 0 ? 1 - pivotUV.y : pivotUV.y;
  const pivotInBox: Point = { x: effU * effW, y: effV * effH };

  let boxXf = matIdentity();
  boxXf = matTranslate(boxXf, pivotStage.x, pivotStage.y);
  boxXf = matRotate(boxXf, rotationRad);
  boxXf = matTranslate(boxXf, -pivotInBox.x, -pivotInBox.y);

  return { localToStage: localXf, boxW: effW, boxH: effH, boxToStage: boxXf, pivotInBox };
}

function makeHandAnchoredTransform(
  pivotStage: Point,
  worldRotationRad: number,
  intrinsicRotationRad: number,
  flipX: number,
  flipY: number,
  pivotUV: Point,
  width: number,
  height: number,
) {
  let localXf = matIdentity();
  localXf = matTranslate(localXf, pivotStage.x, pivotStage.y);
  localXf = matRotate(localXf, worldRotationRad);
  localXf = matScale(localXf, flipX, flipY);
  localXf = matRotate(localXf, -intrinsicRotationRad);
  localXf = matTranslate(localXf, -pivotUV.x * width, -pivotUV.y * height);

  const effW = Math.max(4, Math.abs(flipX) * width);
  const effH = Math.max(4, Math.abs(flipY) * height);
  const effU = flipX < 0 ? 1 - pivotUV.x : pivotUV.x;
  const effV = flipY < 0 ? 1 - pivotUV.y : pivotUV.y;
  const pivotInBox: Point = { x: effU * effW, y: effV * effH };

  const isOddReflection = flipX * flipY < 0;
  const boxRotationRad =
    worldRotationRad + (isOddReflection ? intrinsicRotationRad : -intrinsicRotationRad);

  let boxXf = matIdentity();
  boxXf = matTranslate(boxXf, pivotStage.x, pivotStage.y);
  boxXf = matRotate(boxXf, boxRotationRad);
  boxXf = matTranslate(boxXf, -pivotInBox.x, -pivotInBox.y);

  return { localToStage: localXf, boxW: effW, boxH: effH, boxToStage: boxXf, pivotInBox };
}

function counterpartLimbSlot(slot: PuppetPartSlot): PuppetPartSlot | null {
  switch (slot) {
    case "leftUpperArm":
      return "rightUpperArm";
    case "rightUpperArm":
      return "leftUpperArm";
    case "leftForearm":
      return "rightForearm";
    case "rightForearm":
      return "leftForearm";
    case "leftThigh":
      return "rightThigh";
    case "rightThigh":
      return "leftThigh";
    case "leftShin":
      return "rightShin";
    case "rightShin":
      return "leftShin";
    case "leftFoot":
      return "rightFoot";
    case "rightFoot":
      return "leftFoot";
    default:
      return null;
  }
}

function resolvedMirrorTransform(
  rig: PuppetRigState,
  slot: PuppetPartSlot,
  fallbackSlot: PuppetPartSlot,
  needsMirror: boolean,
) {
  if (!needsMirror) {
    return {
      width: rig.partWidthScale[slot] ?? 1,
      height: rig.partHeightScale[slot] ?? 1,
      rotDeg: rig.partRotationOffset[slot] ?? 0,
      flipH: Boolean(rig.partFlipH[slot]),
      flipV: Boolean(rig.partFlipV[slot]),
    };
  }
  const ownW = rig.partWidthScale[slot];
  const ownH = rig.partHeightScale[slot];
  const ownR = rig.partRotationOffset[slot];
  return {
    width: ownW !== undefined ? ownW : (rig.partWidthScale[fallbackSlot] ?? 1),
    height: ownH !== undefined ? ownH : (rig.partHeightScale[fallbackSlot] ?? 1),
    rotDeg: ownR !== undefined ? ownR : -(rig.partRotationOffset[fallbackSlot] ?? 0),
    flipH:
      rig.partFlipH[slot] !== undefined
        ? Boolean(rig.partFlipH[slot])
        : !rig.partFlipH[fallbackSlot],
    flipV:
      rig.partFlipV[slot] !== undefined
        ? Boolean(rig.partFlipV[slot])
        : Boolean(rig.partFlipV[fallbackSlot]),
  };
}

function solveTwoBoneIKElbow(
  shoulder: Point,
  targetWrist: Point,
  len1: number,
  len2: number,
  isLeftArm: boolean,
  anatomyConstraints: number,
  poseShoulder: Point | null,
  poseElbow: Point | null,
  elbowPoleBias = 1,
): Point {
  const dx = targetWrist.x - shoulder.x;
  const dy = targetWrist.y - shoulder.y;
  const rawDist = Math.max(1e-4, Math.hypot(dx, dy));
  const constraintLimit = 0.99 - anatomyConstraints * 0.04;
  const maxReach = (len1 + len2) * constraintLimit;
  const minReach = Math.abs(len1 - len2) + Math.min(4, (len1 + len2) * 0.04);
  const d = clamp(rawDist, minReach, maxReach);

  const baseAngle = Math.atan2(dy, dx);
  const cosA = clamp(
    (len1 * len1 + d * d - len2 * len2) / Math.max(1e-6, 2 * len1 * d),
    -1,
    1,
  );
  const bendAngle = Math.acos(cosA);

  const ptPlus: Point = {
    x: shoulder.x + Math.cos(baseAngle + bendAngle) * len1,
    y: shoulder.y + Math.sin(baseAngle + bendAngle) * len1,
  };
  const ptMinus: Point = {
    x: shoulder.x + Math.cos(baseAngle - bendAngle) * len1,
    y: shoulder.y + Math.sin(baseAngle - bendAngle) * len1,
  };

  // Human-physics outward-biased elbow pole: (outSign * 1.0, +0.42).
  // Places the natural resting/hip/chest/belly zone (0°..135°) deep inside one continuous outward bend,
  // and places the smooth 3D humeral-roll transition at ~157° (lifting the arm toward horizontal).
  const outSign = isLeftArm ? -1 : 1;
  const pLen = Math.hypot(1.0, 0.42);
  const bias = clamp(Number.isFinite(elbowPoleBias) ? elbowPoleBias : 1, -1, 1);
  let poleX = ((outSign * 1.0) / pLen) * (Math.abs(bias) < 0.05 ? 1 : bias);
  let poleY = (0.42 / pLen) * (Math.abs(bias) < 0.05 ? 1 : bias);

  if (
    poseShoulder &&
    poseElbow &&
    Math.hypot(poseElbow.x - poseShoulder.x, poseElbow.y - poseShoulder.y) > 14
  ) {
    const trackDirX = poseElbow.x - poseShoulder.x;
    const trackDirY = poseElbow.y - poseShoulder.y;
    const isChickenWing =
      trackDirY < -Math.abs(trackDirX) * 0.35 ||
      (outSign * trackDirX < -24 && trackDirY < 0);
    if (!(isChickenWing && anatomyConstraints > 0.35)) {
      const tLen = Math.max(1e-4, Math.hypot(trackDirX, trackDirY));
      const tx = trackDirX / tLen;
      const ty = trackDirY / tLen;
      const anatW = clamp(anatomyConstraints * 0.35, 0, 0.35);
      const bx = tx * (1 - anatW) + poleX * anatW;
      const by = ty * (1 - anatW) + poleY * anatW;
      const bLen = Math.hypot(bx, by);
      if (bLen > 1e-4) {
        poleX = bx / bLen;
        poleY = by / bLen;
      }
    }
  }

  // Smooth C1 Hermite transition across the pole chord (simulates 3D humeral rotation + 2D foreshortening)
  // so the elbow NEVER teleports/snaps between ptPlus and ptMinus.
  const chX = ptPlus.x - ptMinus.x;
  const chY = ptPlus.y - ptMinus.y;
  const chLen = Math.hypot(chX, chY);
  if (chLen < 1e-5) {
    return ptPlus;
  }
  const s = (chX * poleX + chY * poleY) / chLen;
  const transitionBand = 0.45;
  const u = clamp((s + transitionBand) / (2 * transitionBand), 0, 1);
  const wPlus = u * u * (3 - 2 * u);
  return {
    x: ptMinus.x + chX * wPlus,
    y: ptMinus.y + chY * wPlus,
  };
}

function buildLimbSegmentPart(
  rig: PuppetRigState,
  images: Partial<Record<PuppetPartSlot, HTMLImageElement>>,
  slot: PuppetPartSlot,
  startPinId: string,
  endPinId: string,
  startPt: Point,
  endPt: Point,
  naturalLength: number,
  thicknessScale: number,
  flipAcrossBone = false,
  localRotationRad = 0,
): PlacedStagePart | null {
  if (rig.partEnabled[slot] === false) return null;
  const hasDirect = Boolean(images[slot]);
  const cp = counterpartLimbSlot(slot);
  const hasFallback = Boolean(cp && images[cp]);
  if (!hasDirect && !hasFallback) return null;

  const activeSlot = hasDirect ? slot : cp!;
  const img = images[activeSlot];
  if (!img) return null;
  const needsMirror = !hasDirect && hasFallback;

  const pStart = getPin(rig, activeSlot, startPinId);
  const pEnd = getPin(rig, activeSlot, endPinId);

  const segDx = endPt.x - startPt.x;
  const segDy = endPt.y - startPt.y;
  const targetDist = Math.max(4, Math.hypot(segDx, segDy));
  const targetAngle = Math.atan2(segDy, segDx);
  const visualAngle = targetAngle + localRotationRad;

  const nw = Math.max(1, img.naturalWidth);
  const nh = Math.max(1, img.naturalHeight);
  const imgAspect = nw / nh;
  const rawPinDx = (pEnd.x - pStart.x) * imgAspect;
  const rawPinDy = pEnd.y - pStart.y;
  const normPinDist = Math.max(0.1, Math.hypot(rawPinDx, rawPinDy));

  let symmetricNormPinDist = normPinDist;
  if (cp && images[cp]) {
    const cpImg = images[cp]!;
    if (cpImg.naturalWidth === nw && cpImg.naturalHeight === nh) {
      const cpStart = getPin(rig, cp, startPinId);
      const cpEnd = getPin(rig, cp, endPinId);
      const cpDist = Math.max(
        0.1,
        Math.hypot((cpEnd.x - cpStart.x) * imgAspect, cpEnd.y - cpStart.y),
      );
      symmetricNormPinDist = (normPinDist + cpDist) * 0.5;
    }
  }

  const refLen = Math.max(4, naturalLength);
  const imgH = refLen / symmetricNormPinDist;
  const imgW = imgH * imgAspect;

  const actualPinDx = (pEnd.x - pStart.x) * imgW;
  const actualPinDy = (pEnd.y - pStart.y) * imgH;
  const pinAngle = Math.atan2(actualPinDy, actualPinDx);

  const xf = resolvedMirrorTransform(rig, slot, cp ?? slot, needsMirror);
  const flipH = xf.flipH ? -1 : 1;
  const flipV = xf.flipV ? -1 : 1;

  const alongBoneScale = (targetDist / refLen) * flipV;
  const defaultAcrossSign = needsMirror || flipAcrossBone ? -1 : 1;
  const acrossBoneScale = defaultAcrossSign * flipH * thicknessScale * xf.width;

  let localXf = matIdentity();
  localXf = matTranslate(localXf, startPt.x, startPt.y);
  localXf = matRotate(localXf, visualAngle);
  // Keep vertical-flipped limbs anchored between startPt and endPt instead of flipping backward out of joint
  if (flipV < 0) {
    localXf = matTranslate(localXf, targetDist, 0);
  }
  localXf = matScale(localXf, alongBoneScale, acrossBoneScale);
  localXf = matRotate(localXf, -pinAngle);
  localXf = matTranslate(localXf, -pStart.x * imgW, -pStart.y * imgH);

  const boxW = Math.max(22, imgW * thicknessScale * xf.width * 0.8);
  const boxH = Math.max(24, targetDist);
  const pivotInBox: Point = { x: boxW * 0.5, y: 0 };
  let boxXf = matIdentity();
  boxXf = matTranslate(boxXf, startPt.x, startPt.y);
  boxXf = matRotate(boxXf, visualAngle - Math.PI * 0.5);
  boxXf = matTranslate(boxXf, -boxW * 0.5, 0);

  return {
    slot,
    pinSlot: activeSlot,
    image: img,
    localW: imgW,
    localH: imgH,
    localToStage: localXf,
    boxW,
    boxH,
    boxToStage: boxXf,
    pivotInBox,
    draw: (ctx) => {
      ctx.save();
      applyMatToCtx(ctx, localXf);
      ctx.drawImage(img, 0, 0, imgW, imgH);
      ctx.restore();
    },
  };
}

function computeStageLayout(
  stageW: number,
  stageH: number,
  rig: PuppetRigState,
  images: Partial<Record<PuppetPartSlot, HTMLImageElement>>,
  activeFrame: TrackedFrame,
  cal: CalibrationBaseline,
  timeSec: number,
  anim: AnimSmoothState,
  updateSmoothing: boolean,
  selectedSlot: PuppetPartSlot,
  allowPartEditing: boolean,
  timelineOverrides: TimelinePoseOverrides | null = null,
): { result: StageLayoutResult; scaleDelta: number } {
  const fRaw = activeFrame.face;
  if (updateSmoothing) {
    const k = 0.28;
    anim.smoothHeadX = lerp(anim.smoothHeadX, fRaw.present ? fRaw.headX : 0, k);
    anim.smoothHeadY = lerp(anim.smoothHeadY, fRaw.present ? fRaw.headY : 0, k);
    anim.smoothRoll = lerp(anim.smoothRoll, fRaw.present ? fRaw.roll : 0, k);
    anim.smoothYaw = lerp(anim.smoothYaw, fRaw.present ? fRaw.yaw : 0, k);
    anim.smoothPitch = lerp(anim.smoothPitch, fRaw.present ? fRaw.pitch : 0, k);
    anim.smoothMouth = lerp(anim.smoothMouth, fRaw.present ? fRaw.mouthOpen : 0, 0.38);
    anim.smoothSmile = lerp(anim.smoothSmile, fRaw.present ? fRaw.mouthSmile : 0, 0.32);
    anim.smoothPucker = lerp(anim.smoothPucker, fRaw.present ? fRaw.mouthPucker : 0, 0.32);
    anim.smoothBrow = lerp(anim.smoothBrow, fRaw.present ? fRaw.browRaise : 0, 0.32);
    anim.smoothFurrow = lerp(anim.smoothFurrow, fRaw.present ? fRaw.browFurrow : 0, 0.32);
    anim.smoothBlinkL = lerp(anim.smoothBlinkL, fRaw.present ? fRaw.eyeBlinkL : 0, 0.48);
    anim.smoothBlinkR = lerp(anim.smoothBlinkR, fRaw.present ? fRaw.eyeBlinkR : 0, 0.48);
  }

  const charScale = rig.characterScale;
  const moveX = timelineOverrides?.rootOffset
    ? timelineOverrides.rootOffset.x * (stageW * 0.16)
    : anim.smoothHeadX * rig.headMoveAmount * (stageW * 0.16);
  const moveY = timelineOverrides?.rootOffset
    ? timelineOverrides.rootOffset.y * (stageH * 0.14)
    : anim.smoothHeadY * rig.headMoveAmount * (stageH * 0.14);
  // Head/Camera Depth Scale now works in BOTH Full-Body and Upper-Body modes!
  const rawScaleDelta =
    1.0 + ((fRaw.present ? fRaw.headScale : 1.0) - 1.0) * rig.headScaleAmount;
  const clampedScale = clamp(rawScaleDelta, 0.65, 1.55);
  const offsetUnit = Math.max(40, stageH * charScale * clampedScale);

  const rollAngle = anim.smoothRoll * rig.headTiltAmount;
  const headTurn = anim.smoothYaw * rig.headTurnParallax;
  const headNod = anim.smoothPitch * rig.headTurnParallax;
  // Independent 2.5D Body & Pelvis Parallax driven by rig.bodyTurnAmount (decoupled from headTurnParallax!)
  const bodyTurn = clamp(
    (timelineOverrides?.bodyTurn !== undefined ? timelineOverrides.bodyTurn : anim.smoothYaw) *
      rig.bodyTurnAmount,
    -2.2,
    2.2,
  );
  const bodyPitch = clamp(anim.smoothPitch * rig.bodyTurnAmount, -1.6, 1.6);

  const pose = activeFrame.poseLandmarks;
  const poseFresh = activeFrame.poseJointFresh;
  const frameAspect = Math.max(0.35, activeFrame.frameAspect || 16 / 9);
  const isoUnit = stageH;
  const isoXShift = (stageW - stageH * frameAspect) * 0.5;

  // Note: activeFrame.poseLandmarks ALREADY has mirror applied in useHolisticTracker.ts!
  const posePt = (idx: number, requireFresh = false): Point | null => {
    if (!pose || idx >= pose.length || !pose[idx]) return null;
    if (requireFresh && idx < poseFresh.length && !poseFresh[idx]) return null;
    const lm = pose[idx];
    return {
      x: isoXShift + lm.x * frameAspect * isoUnit,
      y: lm.y * isoUnit,
    };
  };

  // Screen-X sorted left/right pose indices so mirrored webcam & unmirrored reference video both match screen sides!
  let leftShIdx = 11;
  let rightShIdx = 12;
  if (pose && pose.length >= 17) {
    if (pose[11].x > pose[12].x) {
      leftShIdx = 12;
      rightShIdx = 11;
    }
  }

  let torsoRoll = rollAngle * 0.22 + bodyTurn * 0.1;
  const lsPt = posePt(leftShIdx);
  const rsPt = posePt(rightShIdx);
  if (timelineOverrides?.torsoRollRad !== undefined) {
    // Honor keyed torso.roll directly at 1:1 (do not crush by 0.28x!)
    torsoRoll = timelineOverrides.torsoRollRad;
  } else if (lsPt && rsPt) {
    const dx = rsPt.x - lsPt.x;
    const dy = rsPt.y - lsPt.y;
    if (dx > stageW * 0.12 && Math.abs(dy) < dx * 0.45) {
      const poseTilt = clamp(Math.atan2(dy, dx), -0.18, 0.18);
      torsoRoll = torsoRoll * 0.72 + poseTilt * 0.28;
    }
  }

  const baseCenterY = rig.showFullBodyLegs ? 0.36 : 0.62;
  const torsoHeightFactor = 0.9;
  const legLenMult = rig.legLengthScale;
  const legThickMult = rig.legThicknessScale;
  const armLenMult = rig.armLengthScale;
  const armThickMult = rig.armThicknessScale;

  const neckMountUV = getPin(rig, "torso", "neckMount");
  const lShoulderUV = getPin(rig, "torso", "leftShoulder");
  const rShoulderUV = getPin(rig, "torso", "rightShoulder");
  const waistUV = getPin(rig, "torso", "waistPivot");

  const neutralRefHeadH = stageH * charScale * 0.92;
  const neutralRefTorsoH = neutralRefHeadH * torsoHeightFactor;
  const neutralTorsoH = neutralRefTorsoH * (rig.partHeightScale.torso ?? 1);

  let neutralNeckToHipY = 0;
  if (rig.partEnabled.pelvis && images.pelvis) {
    const waistDy = (waistUV.y - neckMountUV.y) * neutralTorsoH;
    const pelvisH0 = neutralRefTorsoH * 0.44 * (rig.partHeightScale.pelvis ?? 1);
    const wJointUV = getPin(rig, "pelvis", "waistJoint");
    const lhUV = getPin(rig, "pelvis", "leftHip");
    const rhUV = getPin(rig, "pelvis", "rightHip");
    neutralNeckToHipY = waistDy + ((lhUV.y + rhUV.y) * 0.5 - wJointUV.y) * pelvisH0;
  } else {
    const lhY = rig.pinsBySlot.torso?.find((p) => p.id === "leftHip")?.y ?? 0.88;
    const rhY = rig.pinsBySlot.torso?.find((p) => p.id === "rightHip")?.y ?? 0.88;
    neutralNeckToHipY = ((lhY + rhY) * 0.5 - neckMountUV.y) * neutralTorsoH;
  }

  const avgThighHScale =
    ((rig.partHeightScale.leftThigh ?? 1) + (rig.partHeightScale.rightThigh ?? 1)) * 0.5;
  const avgShinHScale =
    ((rig.partHeightScale.leftShin ?? 1) + (rig.partHeightScale.rightShin ?? 1)) * 0.5;
  const neutralLegDrop =
    neutralRefTorsoH * 0.5 * legLenMult * (avgThighHScale * 0.975 + avgShinHScale * 0.965);
  const neutralNeckToAnkle = Math.max(20, neutralNeckToHipY + neutralLegDrop);
  const groundAnkleY = stageH * baseCenterY + rig.stageOffsetY + neutralNeckToAnkle;

  let resolvedMoveY = moveY;
  let resolvedNeckStageY: number;
  if (rig.showFullBodyLegs) {
    const standingNeckY = groundAnkleY - neutralNeckToAnkle * clampedScale;
    const maxCrouchY = neutralLegDrop * clampedScale * 0.58;
    const maxJumpUpY = -stageH * 0.72;
    resolvedMoveY = clamp(moveY, maxJumpUpY, maxCrouchY);
    resolvedNeckStageY = standingNeckY + resolvedMoveY;
  } else {
    resolvedNeckStageY = stageH * baseCenterY + rig.stageOffsetY + moveY;
  }

  const baseStageOriginX = stageW * 0.5 + rig.stageOffsetX;
  const baseNeckStage: Point = {
    x: baseStageOriginX + moveX,
    y: resolvedNeckStageY,
  };

  const refHeadH = neutralRefHeadH * clampedScale;
  const headH = refHeadH * (rig.partHeightScale.head ?? 1);

  const torsoImg = images.torso;
  const torsoAspect =
    (torsoImg?.naturalWidth ?? 512) / Math.max(1, torsoImg?.naturalHeight ?? 440);
  const refTorsoH = refHeadH * torsoHeightFactor;
  const torsoPerspectiveScaleY = clamp(1 - Math.abs(bodyPitch) * 0.06, 0.88, 1.0);
  const torsoH = refTorsoH * torsoPerspectiveScaleY * (rig.partHeightScale.torso ?? 1);
  const torsoPerspectiveScaleX = clamp(1 - Math.abs(bodyTurn) * 0.16, 0.66, 1.0);
  const torsoW = torsoH * torsoAspect * torsoPerspectiveScaleX * (rig.partWidthScale.torso ?? 1);

  const followMove = rig.followChildrenOnMove;
  const followRotate = rig.followChildrenOnRotate;

  const torsoOffX = rig.partOffsetX.torso ?? 0;
  const torsoOffY = rig.partOffsetY.torso ?? 0;
  const torsoChainMove: Point = followMove
    ? { x: torsoOffX * offsetUnit, y: torsoOffY * offsetUnit }
    : { x: 0, y: 0 };
  const torsoManualRotRad = ((rig.partRotationOffset.torso ?? 0) * Math.PI) / 180;
  const torsoChainRotRad = followRotate ? torsoManualRotRad : 0;
  const chainNeckStage: Point = {
    x: baseNeckStage.x + torsoChainMove.x,
    y: baseNeckStage.y + torsoChainMove.y,
  };
  const chainTorsoRoll = torsoRoll + torsoChainRotRad;

  const torsoUVToStage = (uv: Point, depthFactor = 0): Point => {
    const dxCenter = uv.x - 0.5;
    // Cylindrical 2.5D turn: chest/shoulders wrap around turning torso, far edge tucks subtly behind
    const cylShiftX = bodyTurn * torsoW * 0.13 * depthFactor;
    const farEdgeTuck =
      -Math.sign(bodyTurn) * Math.abs(dxCenter) * Math.abs(bodyTurn) * torsoW * 0.1 * Math.abs(depthFactor);
    const pitchTiltY = -dxCenter * bodyPitch * torsoH * 0.08 * depthFactor;
    const lx = (uv.x - neckMountUV.x) * torsoW + cylShiftX + farEdgeTuck;
    const ly = (uv.y - neckMountUV.y) * torsoH + pitchTiltY;
    const c = Math.cos(chainTorsoRoll);
    const s = Math.sin(chainTorsoRoll);
    return {
      x: chainNeckStage.x + lx * c - ly * s,
      y: chainNeckStage.y + lx * s + ly * c,
    };
  };

  const leftShoulderStage = torsoUVToStage(lShoulderUV, 0.9);
  const rightShoulderStage = torsoUVToStage(rShoulderUV, 0.9);
  const waistStage = torsoUVToStage(waistUV, -0.55);

  const partsBySlot: Partial<Record<PuppetPartSlot, PlacedStagePart>> = {};
  const stagePins: { point: Point; color: string }[] = [];
  const handChains: { wristStage: Point; hand: TrackedHand; visualScale: number }[] = [];

  // ── 1. TORSO ──
  if (rig.partEnabled.torso && torsoImg) {
    const pivotPt: Point = {
      x: baseNeckStage.x + torsoOffX * offsetUnit,
      y: baseNeckStage.y + torsoOffY * offsetUnit,
    };
    const xfData = makeAnchoredTransform(
      pivotPt,
      torsoRoll + torsoManualRotRad,
      rig.partFlipH.torso ? -1 : 1,
      rig.partFlipV.torso ? -1 : 1,
      neckMountUV,
      torsoW,
      torsoH,
    );
    partsBySlot.torso = {
      slot: "torso",
      image: torsoImg,
      localW: torsoW,
      localH: torsoH,
      localToStage: xfData.localToStage,
      boxW: xfData.boxW,
      boxH: xfData.boxH,
      boxToStage: xfData.boxToStage,
      pivotInBox: xfData.pivotInBox,
      draw: (ctx) => {
        ctx.save();
        applyMatToCtx(ctx, xfData.localToStage);
        ctx.drawImage(torsoImg, 0, 0, torsoW, torsoH);
        ctx.restore();
      },
    };
    stagePins.push(
      { point: chainNeckStage, color: "#facc15" },
      { point: leftShoulderStage, color: "#fb923c" },
      { point: rightShoulderStage, color: "#fb923c" },
      { point: waistStage, color: "#fb923c" },
    );
  }

  // ── 2. HEAD & FACIAL FEATURES ──
  const headImg = images.head;
  if (rig.partEnabled.head && headImg) {
    const neckUV = getPin(rig, "head", "neckPivot");
    const lBrowUV = getPin(rig, "head", "leftBrow");
    const rBrowUV = getPin(rig, "head", "rightBrow");
    const lEyeUV = getPin(rig, "head", "leftEye");
    const rEyeUV = getPin(rig, "head", "rightEye");
    const noseUV = getPin(rig, "head", "noseCenter");
    const mouthUV = getPin(rig, "head", "mouthCenter");
    const jawUV = getPin(rig, "head", "jawChin");

    const headAspect = headImg.naturalWidth / Math.max(1, headImg.naturalHeight);
    const headPerspScaleX = Math.max(0.85, 1 - Math.abs(headTurn) * 0.065);
    const headPartW = rig.partWidthScale.head ?? 1;
    const headPartRotRad = ((rig.partRotationOffset.head ?? 0) * Math.PI) / 180;
    const headW = headH * headAspect * headPerspScaleX * headPartW;
    const headTurnBaseShiftX = headTurn * (headW * 0.035);

    const hOffX = rig.partOffsetX.head ?? 0;
    const hOffY = rig.partOffsetY.head ?? 0;
    const headPivotPt: Point = {
      x: chainNeckStage.x + headTurnBaseShiftX + hOffX * offsetUnit,
      y: chainNeckStage.y + hOffY * offsetUnit,
    };

    const xfData = makeAnchoredTransform(
      headPivotPt,
      rollAngle + torsoChainRotRad + headPartRotRad,
      rig.partFlipH.head ? -1 : 1,
      rig.partFlipV.head ? -1 : 1,
      neckUV,
      headW,
      headH,
    );

    const browY = (lBrowUV.y + rBrowUV.y) * 0.5;
    const mouthY = mouthUV.y;
    const jawY = Math.max(mouthY + 0.05, jawUV.y);
    const effJawWarp =
      rig.mouthAnimationMode === "sprites" || !rig.jawWarpEnabled ? 0 : rig.jawWarpAmount;
    const jawOpenPx = anim.smoothMouth * effJawWarp * (headH * 0.13);
    const smileWidthFactor =
      1 + (anim.smoothSmile - anim.smoothPucker * 0.6) * 0.07 * effJawWarp;
    const browLiftPx =
      (anim.smoothBrow - anim.smoothFurrow * 0.6) * rig.browWarpAmount * (headH * 0.055);
    const featureTurnShiftX = headTurn * (headW * 0.068);
    const featureNodShiftY = headNod * (headH * 0.042);

    const verticalDeformAt = (v: number) => {
      let dy = 0;
      const browDist = (v - browY) / 0.09;
      dy -= browLiftPx * Math.exp(-(browDist * browDist));
      let wScale = 1;
      if (v > mouthY) {
        const jp = Math.min(1, (v - mouthY) / Math.max(0.05, jawY - mouthY));
        const smooth = jp * jp * (3 - 2 * jp);
        dy += jawOpenPx * smooth;
        const mDist = (v - mouthY) / 0.08;
        wScale = 1 + (smileWidthFactor - 1) * Math.exp(-(mDist * mDist));
      }
      return { dy, wScale };
    };

    const featurePosition = (uv: Point, depthMul: number): Point => {
      const vd = verticalDeformAt(uv.y);
      return {
        x: uv.x * headW + featureTurnShiftX * depthMul,
        y: uv.y * headH + vd.dy + featureNodShiftY * depthMul,
      };
    };

    partsBySlot.head = {
      slot: "head",
      image: headImg,
      localW: headW,
      localH: headH,
      localToStage: xfData.localToStage,
      boxW: xfData.boxW,
      boxH: xfData.boxH,
      boxToStage: xfData.boxToStage,
      pivotInBox: xfData.pivotInBox,
      draw: (ctx) => {
        ctx.save();
        applyMatToCtx(ctx, xfData.localToStage);

        // Head base (24-strip deformation when jaw/brow warp active)
        const nw = headImg.naturalWidth;
        const nh = headImg.naturalHeight;
        if (Math.abs(jawOpenPx) < 0.25 && Math.abs(browLiftPx) < 0.25) {
          ctx.drawImage(headImg, 0, 0, headW, headH);
        } else {
          const strips = 24;
          for (let i = 0; i < strips; i++) {
            const v0 = i / strips;
            const v1 = (i + 1) / strips;
            const d0 = verticalDeformAt(v0);
            const d1 = verticalDeformAt(v1);
            const dstY0 = v0 * headH + d0.dy;
            const dstY1 = v1 * headH + d1.dy;
            const dstH = Math.max(0.5, dstY1 - dstY0 + 0.65);
            const avgW = (d0.wScale + d1.wScale) * 0.5;
            const scaledW = headW * avgW;
            const dstX = (headW - scaledW) * 0.5;
            ctx.drawImage(
              headImg,
              0,
              v0 * nh,
              nw,
              Math.max(1, (v1 - v0) * nh),
              dstX,
              dstY0,
              scaledW,
              dstH,
            );
          }
        }

        // Auto-blink pulse
        let autoBlinkPulse = 0;
        if (rig.autoBlinkEnabled) {
          const cycle = timeSec % 3.8;
          if (cycle < 0.14) autoBlinkPulse = Math.sin((cycle / 0.14) * Math.PI);
        }
        const blinkL = Math.max(anim.smoothBlinkL, autoBlinkPulse);
        const blinkR = Math.max(anim.smoothBlinkR, autoBlinkPulse);
        const threshold = rig.blinkThreshold;

        // Eyes (exact 0.195 baseFactor matching PuppetStudioView.swift!)
        const eyeItems = [
          { uv: lEyeUV, blink: blinkL, isRight: false },
          { uv: rEyeUV, blink: blinkR, isRight: true },
        ];
        for (const eyeItem of eyeItems) {
          const eyePt = featurePosition(eyeItem.uv, 1.0);
          const isClosed = eyeItem.blink >= threshold;
          const sideSign = eyeItem.isRight ? 1 : -1;
          const eyeTurnPersp = clamp(1 - sideSign * headTurn * 0.12, 0.76, 1.12);

          if (rig.eyeAnimationMode === "squash") {
            if (eyeItem.blink > 0.15) {
              const lidW = headW * 0.15 * rig.eyeSpriteScale * eyeTurnPersp;
              const lidH = headH * 0.09 * Math.min(1, eyeItem.blink) * rig.eyeSpriteScale;
              ctx.save();
              ctx.fillStyle = "#e0b899";
              ctx.beginPath();
              ctx.ellipse(eyePt.x, eyePt.y, lidW * 0.5, lidH * 0.5, 0, 0, Math.PI * 2);
              ctx.fill();
              ctx.restore();
            }
          } else {
            const eyeSlot: PuppetPartSlot = eyeItem.isRight
              ? isClosed
                ? "rightEyeClosed"
                : "rightEyeOpen"
              : isClosed
                ? "eyesClosed"
                : "eyesOpen";
            const fallbackSlot: PuppetPartSlot = isClosed ? "eyesClosed" : "eyesOpen";
            const chosen = images[eyeSlot] ?? images[fallbackSlot];
            const openSlot: PuppetPartSlot = eyeItem.isRight ? "rightEyeOpen" : "eyesOpen";
            const openFallback = images[openSlot] ?? images.eyesOpen;
            const usingSquashedOpen =
              isClosed && !chosen && rig.partEnabled[openSlot] !== false && Boolean(openFallback);
            const activeSprite = chosen ?? (usingSquashedOpen ? openFallback : undefined);
            const mirrorLToR =
              eyeItem.isRight &&
              (chosen
                ? !images[eyeSlot] && Boolean(images[fallbackSlot])
                : usingSquashedOpen && !images.rightEyeOpen && Boolean(images.eyesOpen));

            const slotEnabled =
              rig.partEnabled[eyeSlot] !== false ||
              (usingSquashedOpen && rig.partEnabled[openSlot] !== false);
            if (slotEnabled && activeSprite) {
              const widthSlot = usingSquashedOpen ? openSlot : eyeSlot;
              const mirrorSrc = usingSquashedOpen ? "eyesOpen" : fallbackSlot;
              const eXf = resolvedMirrorTransform(rig, widthSlot, mirrorSrc, mirrorLToR);
              const imgAspect =
                activeSprite.naturalHeight / Math.max(1, activeSprite.naturalWidth);
              const baseEyeW =
                headW * 0.195 * rig.eyeSpriteScale * eXf.width * eyeTurnPersp;
              const baseEyeH =
                headW * 0.195 * rig.eyeSpriteScale * imgAspect * eXf.height;
              let squashY = 1;
              if (usingSquashedOpen) squashY = 0.14;
              else if (rig.eyeAnimationMode === "hybrid" && !isClosed) {
                const t = Math.min(1, eyeItem.blink / Math.max(0.1, threshold));
                squashY = Math.max(0.35, 1 - t * 0.55);
              }

              ctx.save();
              ctx.translate(eyePt.x, eyePt.y);
              ctx.rotate((eXf.rotDeg * Math.PI) / 180);
              ctx.scale(
                (mirrorLToR ? -1 : 1) * (eXf.flipH ? -1 : 1),
                eXf.flipV ? -1 : 1,
              );
              const drawH = baseEyeH * squashY;
              ctx.drawImage(activeSprite, -baseEyeW * 0.5, -drawH * 0.5, baseEyeW, drawH);
              ctx.restore();
            }
          }
        }

        // Brows (exact 0.26 / 0.52 factor matching PuppetStudioView.swift)
        const lBrowImg = images.browsOverlay;
        const rBrowImg = images.rightBrows ?? lBrowImg;
        if (lBrowImg && rig.partEnabled.browsOverlay !== false) {
          const isWideBar =
            lBrowImg.naturalWidth / Math.max(1, lBrowImg.naturalHeight) > 2.2;
          if (isWideBar && !images.rightBrows) {
            const bPt = featurePosition(
              { x: (lBrowUV.x + rBrowUV.x) * 0.5, y: browY },
              1.05,
            );
            const bw = headW * 0.52 * (rig.partWidthScale.browsOverlay ?? 1);
            const bh =
              headW *
              0.52 *
              (lBrowImg.naturalHeight / Math.max(1, lBrowImg.naturalWidth)) *
              (rig.partHeightScale.browsOverlay ?? 1);
            ctx.save();
            ctx.translate(bPt.x, bPt.y);
            ctx.rotate(((rig.partRotationOffset.browsOverlay ?? 0) * Math.PI) / 180);
            ctx.drawImage(lBrowImg, -bw * 0.5, -bh * 0.5, bw, bh);
            ctx.restore();
          } else {
            const bPt = featurePosition(lBrowUV, 1.05);
            const bw = headW * 0.26 * (rig.partWidthScale.browsOverlay ?? 1);
            const bh =
              headW *
              0.26 *
              (lBrowImg.naturalHeight / Math.max(1, lBrowImg.naturalWidth)) *
              (rig.partHeightScale.browsOverlay ?? 1);
            ctx.save();
            ctx.translate(bPt.x, bPt.y);
            ctx.rotate(((rig.partRotationOffset.browsOverlay ?? 0) * Math.PI) / 180);
            ctx.scale(
              rig.partFlipH.browsOverlay ? -1 : 1,
              rig.partFlipV.browsOverlay ? -1 : 1,
            );
            ctx.drawImage(lBrowImg, -bw * 0.5, -bh * 0.5, bw, bh);
            ctx.restore();

            if (rBrowImg && rig.partEnabled.rightBrows !== false) {
              const mirrorR = !images.rightBrows;
              const bXf = resolvedMirrorTransform(
                rig,
                "rightBrows",
                "browsOverlay",
                mirrorR,
              );
              const rbPt = featurePosition(rBrowUV, 1.05);
              const rbw = headW * 0.26 * bXf.width;
              const rbh =
                headW *
                0.26 *
                (rBrowImg.naturalHeight / Math.max(1, rBrowImg.naturalWidth)) *
                bXf.height;
              ctx.save();
              ctx.translate(rbPt.x, rbPt.y);
              ctx.rotate((bXf.rotDeg * Math.PI) / 180);
              ctx.scale(
                (mirrorR ? -1 : 1) * (bXf.flipH ? -1 : 1),
                bXf.flipV ? -1 : 1,
              );
              ctx.drawImage(rBrowImg, -rbw * 0.5, -rbh * 0.5, rbw, rbh);
              ctx.restore();
            }
          }
        }

        // Mouth Visemes (exact 0.29 factor matching PuppetStudioView.swift)
        if (rig.mouthAnimationMode !== "warp") {
          const hasValidMouth = (s: PuppetPartSlot) =>
            rig.partEnabled[s] === true && Boolean(images[s]);
          let candidates: PuppetPartSlot[] = [
            "mouthNeutral",
            "mouthSmile",
            "mouthAh",
            "mouthOh",
          ];
          if (fRaw.viseme === "ah" || fRaw.viseme === "wide") {
            candidates = ["mouthAh", "mouthOh", "mouthNeutral", "mouthSmile"];
          } else if (fRaw.viseme === "oh") {
            candidates = ["mouthOh", "mouthAh", "mouthNeutral", "mouthSmile"];
          } else if (fRaw.viseme === "smile") {
            candidates = ["mouthSmile", "mouthNeutral", "mouthAh", "mouthOh"];
          }
          const activeMouth = candidates.find(hasValidMouth);
          if (activeMouth && images[activeMouth]) {
            const mImg = images[activeMouth]!;
            const mOffX = rig.partOffsetX[activeMouth] ?? 0;
            const mOffY = rig.partOffsetY[activeMouth] ?? 0;
            const baseMPt = featurePosition(mouthUV, 1.15);
            const mPt = {
              x: baseMPt.x + mOffX * offsetUnit,
              y: baseMPt.y + mOffY * offsetUnit,
            };
            const mAnchor = getPin(rig, activeMouth, "mouthAnchor");
            const baseMW =
              headW * 0.29 * rig.mouthSpriteScale * (rig.partWidthScale[activeMouth] ?? 1);
            const baseMH =
              headW *
              0.29 *
              rig.mouthSpriteScale *
              (mImg.naturalHeight / Math.max(1, mImg.naturalWidth)) *
              (rig.partHeightScale[activeMouth] ?? 1);
            const tweenSX =
              rig.mouthAnimationMode === "hybrid"
                ? 1 + anim.smoothSmile * 0.18 - anim.smoothPucker * 0.16
                : 1;
            const tweenSY =
              rig.mouthAnimationMode === "hybrid" && fRaw.viseme !== "neutral"
                ? 0.85 + anim.smoothMouth * 0.45
                : 1;
            const mw = baseMW * tweenSX;
            const mh = baseMH * tweenSY;
            ctx.save();
            ctx.translate(mPt.x, mPt.y);
            ctx.rotate(((rig.partRotationOffset[activeMouth] ?? 0) * Math.PI) / 180);
            ctx.scale(
              rig.partFlipH[activeMouth] ? -1 : 1,
              rig.partFlipV[activeMouth] ? -1 : 1,
            );
            ctx.drawImage(mImg, -mw * mAnchor.x, -mh * (mAnchor.y - 0.05), mw, mh);
            ctx.restore();
          }
        }

        // Nose Overlay (exact 0.145 factor matching PuppetStudioView.swift)
        if (rig.partEnabled.noseOverlay && images.noseOverlay) {
          const nImg = images.noseOverlay;
          const nOffX = rig.partOffsetX.noseOverlay ?? 0;
          const nOffY = rig.partOffsetY.noseOverlay ?? 0;
          const baseNPt = featurePosition(noseUV, 1.45);
          const nPt = {
            x: baseNPt.x + nOffX * offsetUnit,
            y: baseNPt.y + nOffY * offsetUnit,
          };
          const nAnchor = getPin(rig, "noseOverlay", "noseAnchor");
          const refNW = headW * 0.145 * rig.noseSpriteScale;
          const nwPx = refNW * (rig.partWidthScale.noseOverlay ?? 1);
          const nhPx =
            refNW *
            (nImg.naturalHeight / Math.max(1, nImg.naturalWidth)) *
            (rig.partHeightScale.noseOverlay ?? 1);
          ctx.save();
          ctx.translate(nPt.x, nPt.y);
          ctx.rotate(((rig.partRotationOffset.noseOverlay ?? 0) * Math.PI) / 180);
          ctx.scale(
            rig.partFlipH.noseOverlay ? -1 : 1,
            rig.partFlipV.noseOverlay ? -1 : 1,
          );
          ctx.drawImage(nImg, -nwPx * nAnchor.x, -nhPx * nAnchor.y, nwPx, nhPx);
          ctx.restore();
        }

        ctx.restore();
      },
    };
  }

  // ── 3. TAIL ──
  if (rig.partEnabled.tail && images.tail) {
    const tailImg = images.tail;
    const tailBaseUV = getPin(rig, "tail", "tailBase");
    const tailH = refTorsoH * 0.72 * (rig.partHeightScale.tail ?? 1);
    const tailAspect = tailImg.naturalWidth / Math.max(1, tailImg.naturalHeight);
    const tailW = tailH * tailAspect * (rig.partWidthScale.tail ?? 1);
    const tOffX = rig.partOffsetX.tail ?? 0;
    const tOffY = rig.partOffsetY.tail ?? 0;
    const tailAttach: Point = {
      x: waistStage.x - bodyTurn * torsoW * 0.2 + tOffX * offsetUnit,
      y: waistStage.y + tOffY * offsetUnit,
    };
    const idleWag = timelineOverrides?.suppressTailIdle
      ? 0
      : Math.sin(timeSec * 2.6) * 0.07 * rig.idleMotionAmount;
    const keyedTailSway = timelineOverrides?.tailSwayRad ?? 0;
    const wagAngle =
      idleWag -
      bodyTurn * 0.24 +
      chainTorsoRoll * 0.5 +
      keyedTailSway +
      ((rig.partRotationOffset.tail ?? 0) * Math.PI) / 180;
    const xfData = makeAnchoredTransform(
      tailAttach,
      wagAngle,
      rig.partFlipH.tail ? -1 : 1,
      rig.partFlipV.tail ? -1 : 1,
      tailBaseUV,
      tailW,
      tailH,
    );
    partsBySlot.tail = {
      slot: "tail",
      image: tailImg,
      localW: tailW,
      localH: tailH,
      localToStage: xfData.localToStage,
      boxW: xfData.boxW,
      boxH: xfData.boxH,
      boxToStage: xfData.boxToStage,
      pivotInBox: xfData.pivotInBox,
      draw: (ctx) => {
        ctx.save();
        applyMatToCtx(ctx, xfData.localToStage);
        ctx.drawImage(tailImg, 0, 0, tailW, tailH);
        ctx.restore();
      },
    };
    stagePins.push({ point: tailAttach, color: "#34d399" });
  }

  // ── 4. PELVIS & 3-PART LEGS (with Full FK/IK Chain) ──
  if (rig.showFullBodyLegs) {
    const pelvisImg = images.pelvis;
    const hasPelvis = rig.partEnabled.pelvis && Boolean(pelvisImg);
    const pelvisRoll = torsoRoll * 0.5 - bodyTurn * 0.04;
    const pOffX = rig.partOffsetX.pelvis ?? 0;
    const pOffY = rig.partOffsetY.pelvis ?? 0;
    const pelvisChainMove: Point =
      hasPelvis && followMove
        ? { x: pOffX * offsetUnit, y: pOffY * offsetUnit }
        : { x: 0, y: 0 };
    const pelvisManualRotRad = hasPelvis
      ? ((rig.partRotationOffset.pelvis ?? 0) * Math.PI) / 180
      : 0;
    const pelvisChainRotRad = followRotate ? pelvisManualRotRad : 0;
    const parentLegRotRad = torsoChainRotRad + pelvisChainRotRad;

    const pelvisPerspectiveScaleX = clamp(1 - Math.abs(bodyTurn) * 0.14, 0.7, 1.0);
    const refPelvisH = refTorsoH * 0.44 * (rig.partHeightScale.pelvis ?? 1);
    const pelvisAspect =
      (pelvisImg?.naturalWidth ?? 360) / Math.max(1, pelvisImg?.naturalHeight ?? 180);
    const pelvisW =
      refPelvisH * pelvisAspect * pelvisPerspectiveScaleX * (rig.partWidthScale.pelvis ?? 1);
    const waistJointUV = getPin(rig, "pelvis", "waistJoint");
    const lHipUV = getPin(rig, "pelvis", "leftHip");
    const rHipUV = getPin(rig, "pelvis", "rightHip");
    const pelvisParallaxX = -bodyTurn * torsoW * 0.05;

    if (hasPelvis && pelvisImg) {
      const pPivot: Point = {
        x: waistStage.x + pelvisParallaxX + pOffX * offsetUnit,
        y: waistStage.y + pOffY * offsetUnit,
      };
      const xfData = makeAnchoredTransform(
        pPivot,
        pelvisRoll + torsoChainRotRad + pelvisManualRotRad,
        rig.partFlipH.pelvis ? -1 : 1,
        rig.partFlipV.pelvis ? -1 : 1,
        waistJointUV,
        pelvisW,
        refPelvisH,
      );
      partsBySlot.pelvis = {
        slot: "pelvis",
        image: pelvisImg,
        localW: pelvisW,
        localH: refPelvisH,
        localToStage: xfData.localToStage,
        boxW: xfData.boxW,
        boxH: xfData.boxH,
        boxToStage: xfData.boxToStage,
        pivotInBox: xfData.pivotInBox,
        draw: (ctx) => {
          ctx.save();
          applyMatToCtx(ctx, xfData.localToStage);
          ctx.drawImage(pelvisImg, 0, 0, pelvisW, refPelvisH);
          ctx.restore();
        },
      };
    }

    const pelvisUVToStage = (uv: Point): Point => {
      if (!hasPelvis) {
        const hipPinId = uv.x < 0.5 ? "leftHip" : "rightHip";
        const torsoHip = rig.pinsBySlot.torso?.find((p) => p.id === hipPinId);
        if (torsoHip) return torsoUVToStage({ x: torsoHip.x, y: torsoHip.y }, 0.4);
        return torsoUVToStage({ x: uv.x < 0.5 ? 0.34 : 0.66, y: 0.88 }, 0.4);
      }
      const dxHip = uv.x - 0.5;
      const hipParallaxX = bodyTurn * pelvisW * 0.09;
      const hipPitchY = -dxHip * bodyPitch * refPelvisH * 0.1;
      const lx = (uv.x - waistJointUV.x) * pelvisW + hipParallaxX;
      const ly = (uv.y - waistJointUV.y) * refPelvisH + hipPitchY;
      const effRoll = pelvisRoll + parentLegRotRad;
      const c = Math.cos(effRoll);
      const s = Math.sin(effRoll);
      return {
        x: waistStage.x + pelvisParallaxX + pelvisChainMove.x + lx * c - ly * s,
        y: waistStage.y + pelvisChainMove.y + lx * s + ly * c,
      };
    };

    const leftHipStage = pelvisUVToStage(lHipUV);
    const rightHipStage = pelvisUVToStage(rHipUV);
    stagePins.push(
      { point: leftHipStage, color: "#22d3ee" },
      { point: rightHipStage, color: "#22d3ee" },
    );

    const baseThighLen = refTorsoH * 0.5;
    const baseShinLen = refTorsoH * 0.5;

    const legSides: {
      isRight: boolean;
      hipStage: Point;
      thighSlot: PuppetPartSlot;
      shinSlot: PuppetPartSlot;
      footSlot: PuppetPartSlot;
    }[] = [
      { isRight: true, hipStage: rightHipStage, thighSlot: "rightThigh", shinSlot: "rightShin", footSlot: "rightFoot" },
      { isRight: false, hipStage: leftHipStage, thighSlot: "leftThigh", shinSlot: "leftShin", footSlot: "leftFoot" },
    ];

    for (const side of legSides) {
      const hasShin =
        rig.partEnabled[side.shinSlot] !== false &&
        Boolean(images[side.shinSlot] || images.leftShin);
      const thighLen = baseThighLen * legLenMult * (rig.partHeightScale[side.thighSlot] ?? 1);
      const shinLen = baseShinLen * legLenMult * (rig.partHeightScale[side.shinSlot] ?? 1);
      const sideSign = side.isRight ? 1 : -1;

      let restHipOffsetX: number;
      if (hasPelvis) {
        const hipUV = side.isRight ? rHipUV : lHipUV;
        restHipOffsetX =
          (waistUV.x - neckMountUV.x) * torsoW + (hipUV.x - waistJointUV.x) * pelvisW;
      } else {
        const hipPinId = side.isRight ? "rightHip" : "leftHip";
        const hx =
          rig.pinsBySlot.torso?.find((p) => p.id === hipPinId)?.x ??
          (side.isRight ? 0.66 : 0.34);
        restHipOffsetX = (hx - neckMountUV.x) * torsoW;
      }

      // Smart Grounded Feet:
      // - When Pin Feet is ON: feet stay 100% planted for in-place squats, hip sways & jumps (within natural stride),
      //   and smoothly glide underneath the character on the floor line when moving horizontally across the stage
      //   so legs never stretch and drag behind!
      // - When Pin Feet is OFF: feet follow body X & Y freely (flying, floating, custom foot-IK walks).
      const totalHorizMoveX = torsoChainMove.x + pelvisChainMove.x + moveX;
      const maxPlantedStrideX = (thighLen + shinLen) * 0.32;
      const strideU = clamp(
        (Math.abs(totalHorizMoveX) - maxPlantedStrideX * 0.7) /
          Math.max(1, maxPlantedStrideX * 0.8),
        0,
        1,
      );
      const strideFollow = strideU * strideU * (3 - 2 * strideU);
      const groundedAnkleStage: Point = rig.pinFeetToGround
        ? {
            x:
              baseStageOriginX +
              totalHorizMoveX * strideFollow +
              restHipOffsetX +
              sideSign * thighLen * 0.08,
            y: groundAnkleY,
          }
        : {
            x:
              baseStageOriginX +
              totalHorizMoveX +
              restHipOffsetX +
              sideSign * thighLen * 0.08,
            y: groundAnkleY + torsoChainMove.y + pelvisChainMove.y + resolvedMoveY,
          };

      // Solve grounded or lifted leg target (exact port of buildLegJointTarget)
      const solveGroundedKnee = (targetAnkle: Point): { knee: Point; ankle: Point } => {
        const dx = targetAnkle.x - side.hipStage.x;
        const dy = targetAnkle.y - side.hipStage.y;
        const rawDist = Math.max(1, Math.hypot(dx, dy));
        const maxReach = (thighLen + shinLen) * 0.992;
        const minReach = Math.abs(thighLen - shinLen) + 4;
        const d = clamp(rawDist, minReach, maxReach);
        const clampedAnkle: Point =
          rawDist > maxReach
            ? {
                x: side.hipStage.x + (dx / rawDist) * maxReach,
                y: side.hipStage.y + (dy / rawDist) * maxReach,
              }
            : targetAnkle;
        const baseAng = Math.atan2(
          clampedAnkle.y - side.hipStage.y,
          clampedAnkle.x - side.hipStage.x,
        );
        const cosA = clamp(
          (thighLen * thighLen + d * d - shinLen * shinLen) /
            Math.max(1e-4, 2 * thighLen * d),
          -1,
          1,
        );
        const bend = Math.acos(cosA);
        const pPlus: Point = {
          x: side.hipStage.x + Math.cos(baseAng + bend) * thighLen,
          y: side.hipStage.y + Math.sin(baseAng + bend) * thighLen,
        };
        const pMinus: Point = {
          x: side.hipStage.x + Math.cos(baseAng - bend) * thighLen,
          y: side.hipStage.y + Math.sin(baseAng - bend) * thighLen,
        };
        const chX = pPlus.x - pMinus.x;
        const chY = pPlus.y - pMinus.y;
        const chLen = Math.hypot(chX, chY);
        const kLen = Math.hypot(1.0, 0.15);
        const s = chLen > 1e-4 ? (chX * (sideSign / kLen) + chY * (0.15 / kLen)) / chLen : 1;
        const u = clamp((s + 0.35) / 0.7, 0, 1);
        const wPlus = u * u * (3 - 2 * u);
        const chosenKnee: Point = {
          x: pMinus.x + chX * wPlus,
          y: pMinus.y + chY * wPlus,
        };
        const aDx = clampedAnkle.x - chosenKnee.x;
        const aDy = clampedAnkle.y - chosenKnee.y;
        const aDist = Math.max(1, Math.hypot(aDx, aDy));
        const clampedShin = Math.min(aDist, shinLen);
        return {
          knee: chosenKnee,
          ankle: {
            x: chosenKnee.x + (aDx / aDist) * clampedShin,
            y: chosenKnee.y + (aDy / aDist) * clampedShin,
          },
        };
      };

      let legTarget = solveGroundedKnee(groundedAnkleStage);
      const h23 = posePt(23, false);
      const h24 = posePt(24, false);
      if (h23 && h24 && Math.abs(h23.x - h24.x) > 4) {
        const leftOnScreenIs23 = h23.x <= h24.x;
        const useLeftLm = side.isRight ? !leftOnScreenIs23 : leftOnScreenIs23;
        const hipIdx = useLeftLm ? 23 : 24;
        const kneeIdx = useLeftLm ? 25 : 26;
        const ankleIdx = useLeftLm ? 27 : 28;
        const pHip = posePt(hipIdx, false);
        const pKnee = posePt(kneeIdx, true);
        if (pHip && pKnee && Math.hypot(pKnee.x - pHip.x, pKnee.y - pHip.y) > 8) {
          const a1 = Math.atan2(pKnee.y - pHip.y, pKnee.x - pHip.x);
          const knee: Point = {
            x: side.hipStage.x + Math.cos(a1) * thighLen,
            y: side.hipStage.y + Math.sin(a1) * thighLen,
          };
          const pAnkle = posePt(ankleIdx, true);
          if (pAnkle && Math.hypot(pAnkle.x - pKnee.x, pAnkle.y - pKnee.y) > 8) {
            const a2 = Math.atan2(pAnkle.y - pKnee.y, pAnkle.x - pKnee.x);
            const rawTrackedAnkle: Point = {
              x: knee.x + Math.cos(a2) * shinLen,
              y: knee.y + Math.sin(a2) * shinLen,
            };
            if (!rig.pinFeetToGround || rawTrackedAnkle.y <= groundedAnkleStage.y + 4) {
              legTarget = { knee, ankle: rawTrackedAnkle };
            } else {
              legTarget = solveGroundedKnee({
                x: rawTrackedAnkle.x,
                y: groundedAnkleStage.y,
              });
            }
          } else if (knee.y < side.hipStage.y + thighLen * 0.72) {
            legTarget = {
              knee,
              ankle: {
                x: knee.x + sideSign * shinLen * 0.08,
                y: Math.min(groundedAnkleStage.y, knee.y + shinLen),
              },
            };
          }
        }
      }

      // FK / IK chain propagation through Thigh -> Shin -> Foot
      const rawThighVec = {
        x: legTarget.knee.x - side.hipStage.x,
        y: legTarget.knee.y - side.hipStage.y,
      };
      const rawShinVec = {
        x: legTarget.ankle.x - legTarget.knee.x,
        y: legTarget.ankle.y - legTarget.knee.y,
      };

      const thighRotRad = ((rig.partRotationOffset[side.thighSlot] ?? 0) * Math.PI) / 180;
      const thighChainRot = followRotate ? thighRotRad : 0;
      const thighLocalRot = followRotate ? 0 : thighRotRad;
      const thighOffX = (rig.partOffsetX[side.thighSlot] ?? 0) * offsetUnit;
      const thighOffY = (rig.partOffsetY[side.thighSlot] ?? 0) * offsetUnit;

      const thighVecRot = rotateVec(rawThighVec, parentLegRotRad + thighChainRot);
      const thighStart = { x: side.hipStage.x + thighOffX, y: side.hipStage.y + thighOffY };
      const thighEnd = { x: thighStart.x + thighVecRot.x, y: thighStart.y + thighVecRot.y };
      const kneeForChild = followMove
        ? thighEnd
        : { x: side.hipStage.x + thighVecRot.x, y: side.hipStage.y + thighVecRot.y };

      const shinRotRad = ((rig.partRotationOffset[side.shinSlot] ?? 0) * Math.PI) / 180;
      const shinChainRot = followRotate ? shinRotRad : 0;
      const shinLocalRot = followRotate ? 0 : shinRotRad;
      const shinOffX = (rig.partOffsetX[side.shinSlot] ?? 0) * offsetUnit;
      const shinOffY = (rig.partOffsetY[side.shinSlot] ?? 0) * offsetUnit;

      const shinVecRot = rotateVec(
        rawShinVec,
        parentLegRotRad + thighChainRot + shinChainRot,
      );
      const shinStart = { x: kneeForChild.x + shinOffX, y: kneeForChild.y + shinOffY };
      const shinEnd = { x: shinStart.x + shinVecRot.x, y: shinStart.y + shinVecRot.y };
      const ankleForChild = followMove
        ? shinEnd
        : { x: kneeForChild.x + shinVecRot.x, y: kneeForChild.y + shinVecRot.y };

      // Near/far 2.5D depth scaling as the pelvis/body turns
      const legSideDepth = clamp(1 + (side.isRight ? -bodyTurn : bodyTurn) * 0.075, 0.85, 1.15);
      const thighPart = buildLimbSegmentPart(
        rig,
        images,
        side.thighSlot,
        "hipJoint",
        "kneeJoint",
        thighStart,
        thighEnd,
        baseThighLen,
        legThickMult * legSideDepth,
        false,
        thighLocalRot,
      );
      if (thighPart) partsBySlot[side.thighSlot] = thighPart;

      if (hasShin) {
        stagePins.push(
          { point: shinStart, color: "#22d3ee" },
          { point: shinEnd, color: "#22d3ee" },
        );
        const shinPart = buildLimbSegmentPart(
          rig,
          images,
          side.shinSlot,
          "kneeJoint",
          "ankleJoint",
          shinStart,
          shinEnd,
          baseShinLen,
          legThickMult * legSideDepth,
          false,
          shinLocalRot,
        );
        if (shinPart) partsBySlot[side.shinSlot] = shinPart;
      }

      // Foot part (exact 0.38 factor + ground tilt + parent rotation propagation)
      const fallbackFoot: PuppetPartSlot = side.isRight ? "leftFoot" : "rightFoot";
      const hasDirectFoot =
        rig.partEnabled[side.footSlot] !== false && Boolean(images[side.footSlot]);
      const hasFallbackFoot =
        rig.partEnabled[fallbackFoot] !== false && Boolean(images[fallbackFoot]);
      if (rig.partEnabled[side.footSlot] !== false && (hasDirectFoot || hasFallbackFoot)) {
        const activeFootSlot = hasDirectFoot ? side.footSlot : fallbackFoot;
        const footImg = images[activeFootSlot];
        if (footImg) {
          const ankleUV = getPin(rig, activeFootSlot, "ankleJoint");
          const fw = Math.max(1, footImg.naturalWidth);
          const fh = Math.max(1, footImg.naturalHeight);
          const needsMirrorFoot = !hasDirectFoot && hasFallbackFoot;
          const fXf = resolvedMirrorTransform(
            rig,
            side.footSlot,
            fallbackFoot,
            needsMirrorFoot,
          );
          const naturalFootH = refTorsoH * 0.38 * Math.max(0.85, legThickMult);
          const baseScale = naturalFootH / fh;
          const baseFootW = fw * baseScale * fXf.width;
          const baseFootH = fh * baseScale * fXf.height;

          const ankleForFoot = hasShin ? ankleForChild : kneeForChild;
          const kneeForFoot = hasShin ? shinStart : thighStart;
          const shinAngle = Math.atan2(
            ankleForFoot.x - kneeForFoot.x,
            Math.max(1, ankleForFoot.y - kneeForFoot.y),
          );
          const footOnGround =
            rig.pinFeetToGround && Math.abs(ankleForFoot.y - groundAnkleY) < 6;
          const ankleGroundTilt = footOnGround ? shinAngle * 0.05 : shinAngle * 0.22;
          const parentFootRot = followRotate
            ? parentLegRotRad + thighChainRot + (hasShin ? shinChainRot : 0)
            : 0;
          const totalFootRot =
            ankleGroundTilt + parentFootRot + (fXf.rotDeg * Math.PI) / 180;

          const fOffX = (rig.partOffsetX[side.footSlot] ?? 0) * offsetUnit;
          const fOffY = (rig.partOffsetY[side.footSlot] ?? 0) * offsetUnit;
          const fPivot = { x: ankleForFoot.x + fOffX, y: ankleForFoot.y + fOffY };
          const xfData = makeAnchoredTransform(
            fPivot,
            totalFootRot,
            (needsMirrorFoot ? -1 : 1) * (fXf.flipH ? -1 : 1),
            fXf.flipV ? -1 : 1,
            ankleUV,
            baseFootW,
            baseFootH,
          );
          partsBySlot[side.footSlot] = {
            slot: side.footSlot,
            pinSlot: activeFootSlot,
            image: footImg,
            localW: baseFootW,
            localH: baseFootH,
            localToStage: xfData.localToStage,
            boxW: xfData.boxW,
            boxH: xfData.boxH,
            boxToStage: xfData.boxToStage,
            pivotInBox: xfData.pivotInBox,
            draw: (ctx) => {
              ctx.save();
              applyMatToCtx(ctx, xfData.localToStage);
              ctx.drawImage(footImg, 0, 0, baseFootW, baseFootH);
              ctx.restore();
            },
          };
          stagePins.push({ point: fPivot, color: "#34d399" });
        }
      }
    }
  }

  // ── 5. ARMS & HANDS (Hand-Led Soft-IK + Clavicle Lead + FK/IK Chain) ──
  const baseUpperArmLen = refTorsoH * 0.52;
  const baseForearmLen = refTorsoH * 0.5;
  const headImgAspect =
    (images.head?.naturalWidth ?? 512) / Math.max(1, images.head?.naturalHeight ?? 512);
  const approxHeadW = headH * headImgAspect * (rig.partWidthScale.head ?? 1);
  const reachExag = rig.armReachExaggeration;
  const realHeadX = fRaw.present ? fRaw.rawAnchorX : cal.anchorX || 0.5;
  const realHeadY = fRaw.present ? fRaw.rawAnchorY : cal.anchorY || 0.3;
  const realHeadCameraH = clamp((fRaw.present ? fRaw.rawIOD : 0.085) * 2.8, 0.14, 0.45);

  const camShoulderSpan =
    lsPt && rsPt
      ? Math.max(32, Math.hypot(rsPt.x - lsPt.x, rsPt.y - lsPt.y))
      : cal.shoulderSpan > 0.08
        ? cal.shoulderSpan * isoUnit
        : Math.max(40, isoUnit * frameAspect * 0.22);

  const camTotalArmReachStage =
    cal.calibratedUpperArmLen &&
    cal.calibratedForearmLen &&
    (cal.calibratedUpperArmLen + cal.calibratedForearmLen) * isoUnit > 30
      ? (cal.calibratedUpperArmLen + cal.calibratedForearmLen) * isoUnit
      : fRaw.present
        ? Math.max(camShoulderSpan * 1.48, realHeadCameraH * isoUnit * 1.85)
        : camShoulderSpan * 1.55;

  const armSides: {
    isLeft: boolean;
    shoulderStage: Point;
    upperSlot: PuppetPartSlot;
    foreSlot: PuppetPartSlot;
    handSlot: PuppetPartSlot;
    handBackSlot: PuppetPartSlot;
    poseShIdx: number;
    poseElIdx: number;
    poseWrIdx: number;
  }[] = [
    {
      isLeft: true,
      shoulderStage: leftShoulderStage,
      upperSlot: "leftUpperArm",
      foreSlot: "leftForearm",
      handSlot: "leftHand",
      handBackSlot: "leftHandBack",
      poseShIdx: leftShIdx,
      poseElIdx: leftShIdx + 2,
      poseWrIdx: leftShIdx + 4,
    },
    {
      isLeft: false,
      shoulderStage: rightShoulderStage,
      upperSlot: "rightUpperArm",
      foreSlot: "rightForearm",
      handSlot: "rightHand",
      handBackSlot: "rightHandBack",
      poseShIdx: rightShIdx,
      poseElIdx: rightShIdx + 2,
      poseWrIdx: rightShIdx + 4,
    },
  ];

  for (const side of armSides) {
    const label = side.isLeft ? "L" : "R";
    const trackedHand = activeFrame.hands.find(
      (h) => h.label === label && h.landmarks.length >= 21,
    );
    const pShoulder = posePt(side.poseShIdx);
    const pElbow = posePt(side.poseElIdx, true);
    const pPoseWrist = posePt(side.poseWrIdx, true);
    const hasForearm =
      rig.partEnabled[side.foreSlot] !== false &&
      Boolean(images[side.foreSlot] || images.leftForearm);

    const upperArmLen = baseUpperArmLen * armLenMult * (rig.partHeightScale[side.upperSlot] ?? 1);
    const forearmLen = baseForearmLen * armLenMult * (rig.partHeightScale[side.foreSlot] ?? 1);
    const baseOnePieceLen = refTorsoH * 0.94;
    const onePieceLen = baseOnePieceLen * armLenMult * (rig.partHeightScale[side.upperSlot] ?? 1);

    const sway =
      Math.sin(timeSec * 2.1 + (side.isLeft ? 0 : 1.2)) * 0.04 * rig.idleMotionAmount;
    const outSign = side.isLeft ? -1 : 1;
    const restElbow: Point = {
      x: side.shoulderStage.x + outSign * upperArmLen * (0.24 + sway),
      y: side.shoulderStage.y + upperArmLen * 0.94,
    };
    const restWrist: Point = !hasForearm
      ? {
          x: side.shoulderStage.x + outSign * onePieceLen * (0.16 + sway * 0.5),
          y: side.shoulderStage.y + onePieceLen * 0.96,
        }
      : {
          x: restElbow.x + outSign * forearmLen * 0.08,
          y: restElbow.y + forearmLen * 0.9,
        };
    const restDx = restWrist.x - (hasForearm ? restElbow.x : side.shoulderStage.x);
    const restDy = restWrist.y - (hasForearm ? restElbow.y : side.shoulderStage.y);
    const restHandAngle = Math.atan2(restDy, restDx) + Math.PI * 0.5;

    let targetShoulder = side.shoulderStage;
    let targetElbow = restElbow;
    let targetWrist = restWrist;
    let targetHandAngle = restHandAngle;
    let handDepthScale = 1.0;
    let palmSign = 1.0;
    let activelyTracked = false;

    if (trackedHand) {
      activelyTracked = true;
      // Note: trackedHand.landmarks ALREADY has mirror applied in useHolisticTracker.ts!
      const wristX = trackedHand.landmarks[0].x;
      const wristY = trackedHand.landmarks[0].y;
      const palmX = trackedHand.landmarks[9].x;
      const palmY = trackedHand.landmarks[9].y;
      const handScreenX = wristX * 0.72 + palmX * 0.28;
      const handScreenY = wristY * 0.78 + palmY * 0.22;

      const camShoulderStagePt: Point =
        pShoulder ??
        (fRaw.present
          ? {
              x:
                isoXShift +
                (realHeadX + outSign * realHeadCameraH * 0.88) * frameAspect * isoUnit,
              y: (realHeadY + realHeadCameraH * 1.05) * isoUnit,
            }
          : {
              x:
                isoXShift +
                (side.isLeft ? cal.leftShoulderX : cal.rightShoulderX) *
                  frameAspect *
                  isoUnit,
              y: (side.isLeft ? cal.leftShoulderY : cal.rightShoulderY) * isoUnit,
            });
      const handStagePt: Point = {
        x: isoXShift + handScreenX * frameAspect * isoUnit,
        y: handScreenY * isoUnit,
      };
      const dCamX = (handStagePt.x - camShoulderStagePt.x) / Math.max(40, camTotalArmReachStage);
      const dCamY = (handStagePt.y - camShoulderStagePt.y) / Math.max(40, camTotalArmReachStage);

      const restArmSpan = upperArmLen + (hasForearm ? forearmLen : 0);
      const baseReachUnit = restArmSpan * Math.max(0.88, armLenMult);
      const headClearUnit = Math.max(baseReachUnit, restArmSpan + headH * 0.28);
      const effectiveReachUnit =
        baseReachUnit +
        (headClearUnit - baseReachUnit) * Math.min(1, reachExag * 0.85) +
        baseReachUnit * reachExag * 0.25;

      let desiredWrist: Point = {
        x: side.shoulderStage.x + dCamX * effectiveReachUnit,
        y: side.shoulderStage.y + dCamY * effectiveReachUnit,
      };

      if (pPoseWrist && pShoulder) {
        const pDx = (pPoseWrist.x - pShoulder.x) / Math.max(40, camTotalArmReachStage);
        const pDy = (pPoseWrist.y - pShoulder.y) / Math.max(40, camTotalArmReachStage);
        const poseTarget: Point = {
          x: side.shoulderStage.x + pDx * effectiveReachUnit,
          y: side.shoulderStage.y + pDy * effectiveReachUnit,
        };
        desiredWrist = {
          x: desiredWrist.x * 0.7 + poseTarget.x * 0.3,
          y: desiredWrist.y * 0.7 + poseTarget.y * 0.3,
        };
      }

      const camOutsideFace = outSign * (handScreenX - realHeadX);
      if (
        reachExag > 0.05 &&
        camOutsideFace > realHeadCameraH * 0.52 &&
        desiredWrist.y < side.shoulderStage.y + headH * 0.15
      ) {
        const cheekEdgeX = chainNeckStage.x + outSign * (approxHeadW * 0.52);
        const blend =
          Math.min(1, reachExag * 1.2) *
          Math.min(
            1,
            (camOutsideFace - realHeadCameraH * 0.52) / Math.max(0.05, realHeadCameraH * 0.45),
          );
        if (outSign * (desiredWrist.x - cheekEdgeX) < 0) {
          desiredWrist.x += (cheekEdgeX - desiredWrist.x) * blend;
        }
      }

      const restBlend = trackedHand.returnToRestBlend;
      if (restBlend > 0.001) {
        desiredWrist = {
          x: lerp(desiredWrist.x, restWrist.x, restBlend),
          y: lerp(desiredWrist.y, restWrist.y, restBlend),
        };
      }

      // Clavicle lead
      const rawDx = desiredWrist.x - side.shoulderStage.x;
      const rawDy = desiredWrist.y - side.shoulderStage.y;
      const distFromBase = Math.max(1, Math.hypot(rawDx, rawDy));
      let clavicleShift = 0;
      if (distFromBase > restArmSpan * 0.6) {
        const maxShift = restArmSpan * (0.04 + reachExag * 0.11) * (1 - restBlend);
        const t = Math.tanh(
          (distFromBase - restArmSpan * 0.6) / Math.max(1, restArmSpan * 0.65),
        );
        clavicleShift = maxShift * t;
      }
      targetShoulder = {
        x: side.shoulderStage.x + (rawDx / distFromBase) * clavicleShift,
        y: side.shoulderStage.y + (rawDy / distFromBase) * clavicleShift,
      };

      // Analytic Soft-IK stretch
      const effDx = desiredWrist.x - targetShoulder.x;
      const effDy = desiredWrist.y - targetShoulder.y;
      const distFromShoulder = Math.max(1, Math.hypot(effDx, effDy));
      const constraintLimit = 0.985 - rig.humanAnatomyConstraints * 0.045;
      const softStart = restArmSpan * 0.8;
      const maxSpan = restArmSpan * (1 + reachExag * 0.65);
      const softTargetDist =
        distFromShoulder <= softStart || maxSpan <= restArmSpan
          ? Math.min(distFromShoulder, restArmSpan * constraintLimit)
          : softStart +
            (maxSpan - softStart) *
              Math.tanh((distFromShoulder - softStart) / Math.max(1, maxSpan - softStart));
      const stretchFactor = Math.max(
        1,
        softTargetDist / Math.max(1, restArmSpan * constraintLimit),
      );

      const rawDepth = clamp(trackedHand.scale, 0.72, 1.55);
      const depthAmt = rig.handDepthScaleAmount ?? 0.5;
      const perspDepth = clamp(1 + (rawDepth - 1) * depthAmt, 0.65, 1.65);
      handDepthScale = lerp(perspDepth, 1.0, restBlend);
      targetHandAngle = lerpAngle(trackedHand.wristAngle, restHandAngle, restBlend);
      palmSign = lerp(trackedHand.palmFacingSign, 1.0, restBlend);

      if (hasForearm) {
        const armDepthStretch = 1 + (handDepthScale - 1) * 0.14;
        const effUpper = upperArmLen * stretchFactor;
        const effFore = forearmLen * stretchFactor * armDepthStretch;
        targetElbow = solveTwoBoneIKElbow(
          targetShoulder,
          desiredWrist,
          effUpper,
          effFore,
          side.isLeft,
          rig.humanAnatomyConstraints,
          pShoulder,
          pElbow,
          trackedHand.elbowPoleBias ?? 1,
        );
        const fDx = desiredWrist.x - targetElbow.x;
        const fDy = desiredWrist.y - targetElbow.y;
        const fDist = Math.max(1, Math.hypot(fDx, fDy));
        // Keep wrist glued to desiredWrist during smooth 2D foreshortening across the humeral roll band,
        // while still clamping to effFore when reaching beyond max arm extension.
        const clampedFore = Math.min(fDist, effFore);
        targetWrist = {
          x: targetElbow.x + (fDx / fDist) * clampedFore,
          y: targetElbow.y + (fDy / fDist) * clampedFore,
        };
      } else {
        const effOneLen = onePieceLen * stretchFactor;
        const clampedLen = clamp(distFromShoulder, onePieceLen * 0.78, effOneLen);
        targetElbow = targetShoulder;
        targetWrist = {
          x: targetShoulder.x + (effDx / distFromShoulder) * clampedLen,
          y: targetShoulder.y + (effDy / distFromShoulder) * clampedLen,
        };
      }
    } else if (
      pShoulder &&
      pElbow &&
      pPoseWrist &&
      Math.hypot(pElbow.x - pShoulder.x, pElbow.y - pShoulder.y) > 12 &&
      Math.hypot(pPoseWrist.x - pElbow.x, pPoseWrist.y - pElbow.y) > 10
    ) {
      activelyTracked = true;
      const uDx = pElbow.x - pShoulder.x;
      const uDy = pElbow.y - pShoulder.y;
      const upperAngle = Math.atan2(uDy, uDx);
      const uFore = clamp(Math.hypot(uDx, uDy) / (camShoulderSpan * 0.8), 0.65, 1.08);
      const fDx = pPoseWrist.x - pElbow.x;
      const fDy = pPoseWrist.y - pElbow.y;
      const foreAngle = Math.atan2(fDy, fDx);
      const fFore = clamp(Math.hypot(fDx, fDy) / (camShoulderSpan * 0.76), 0.65, 1.08);
      const poseStretch = 1 + reachExag * 0.22;
      const rb = activeFrame.poseReturnBlend;
      targetHandAngle = lerpAngle(foreAngle + Math.PI * 0.5, restHandAngle, rb);

      if (hasForearm) {
        const rawEl: Point = {
          x: side.shoulderStage.x + Math.cos(upperAngle) * upperArmLen * uFore * poseStretch,
          y: side.shoulderStage.y + Math.sin(upperAngle) * upperArmLen * uFore * poseStretch,
        };
        const rawWr: Point = {
          x: rawEl.x + Math.cos(foreAngle) * forearmLen * fFore * poseStretch,
          y: rawEl.y + Math.sin(foreAngle) * forearmLen * fFore * poseStretch,
        };
        targetElbow = { x: lerp(rawEl.x, restElbow.x, rb), y: lerp(rawEl.y, restElbow.y, rb) };
        targetWrist = { x: lerp(rawWr.x, restWrist.x, rb), y: lerp(rawWr.y, restWrist.y, rb) };
      } else {
        const totalAngle = Math.atan2(pPoseWrist.y - pShoulder.y, pPoseWrist.x - pShoulder.x);
        const rawWr: Point = {
          x: side.shoulderStage.x + Math.cos(totalAngle) * onePieceLen * poseStretch,
          y: side.shoulderStage.y + Math.sin(totalAngle) * onePieceLen * poseStretch,
        };
        targetElbow = side.shoulderStage;
        targetWrist = { x: lerp(rawWr.x, restWrist.x, rb), y: lerp(rawWr.y, restWrist.y, rb) };
      }
    }

    // Smooth shoulder-RELATIVE arm offsets so arms stay 100% locked to moving torso/body with ZERO lag!
    if (updateSmoothing) {
      const prev = side.isLeft ? anim.smoothArmL : anim.smoothArmR;
      const a = activelyTracked ? 0.42 : 0.24;
      const curClav: Point = {
        x: targetShoulder.x - side.shoulderStage.x,
        y: targetShoulder.y - side.shoulderStage.y,
      };
      const curElRel: Point = {
        x: targetElbow.x - targetShoulder.x,
        y: targetElbow.y - targetShoulder.y,
      };
      const curWrRel: Point = {
        x: targetWrist.x - targetShoulder.x,
        y: targetWrist.y - targetShoulder.y,
      };
      const nextSmooth: ArmSmoothEntry = prev
        ? {
            clavicleShift: {
              x: lerp(prev.clavicleShift.x, curClav.x, a),
              y: lerp(prev.clavicleShift.y, curClav.y, a),
            },
            elbowRel: {
              x: lerp(prev.elbowRel.x, curElRel.x, a),
              y: lerp(prev.elbowRel.y, curElRel.y, a),
            },
            wristRel: {
              x: lerp(prev.wristRel.x, curWrRel.x, a),
              y: lerp(prev.wristRel.y, curWrRel.y, a),
            },
            angle: lerpAngle(prev.angle, targetHandAngle, a),
          }
        : {
            clavicleShift: curClav,
            elbowRel: curElRel,
            wristRel: curWrRel,
            angle: targetHandAngle,
          };
      if (side.isLeft) anim.smoothArmL = nextSmooth;
      else anim.smoothArmR = nextSmooth;
      targetShoulder = {
        x: side.shoulderStage.x + nextSmooth.clavicleShift.x,
        y: side.shoulderStage.y + nextSmooth.clavicleShift.y,
      };
      targetElbow = {
        x: targetShoulder.x + nextSmooth.elbowRel.x,
        y: targetShoulder.y + nextSmooth.elbowRel.y,
      };
      targetWrist = {
        x: targetShoulder.x + nextSmooth.wristRel.x,
        y: targetShoulder.y + nextSmooth.wristRel.y,
      };
      targetHandAngle = nextSmooth.angle;
    }

    // Hierarchical FK / IK Chain propagation: Torso -> UpperArm -> Forearm -> Hand!
    const upperRotRad = ((rig.partRotationOffset[side.upperSlot] ?? 0) * Math.PI) / 180;
    const foreRotRad = ((rig.partRotationOffset[side.foreSlot] ?? 0) * Math.PI) / 180;
    const upperChainRot = followRotate ? upperRotRad : 0;
    const upperLocalRot = followRotate ? 0 : upperRotRad;
    const foreChainRot = followRotate ? foreRotRad : 0;
    const foreLocalRot = followRotate ? 0 : foreRotRad;

    const upperOffX = (rig.partOffsetX[side.upperSlot] ?? 0) * offsetUnit;
    const upperOffY = (rig.partOffsetY[side.upperSlot] ?? 0) * offsetUnit;
    const foreOffX = (rig.partOffsetX[side.foreSlot] ?? 0) * offsetUnit;
    const foreOffY = (rig.partOffsetY[side.foreSlot] ?? 0) * offsetUnit;

    let upperStart: Point;
    let upperEnd: Point;
    let foreStart: Point;
    let foreEnd: Point;
    let wristStage: Point;

    if (hasForearm) {
      const rawUpperVec = {
        x: targetElbow.x - targetShoulder.x,
        y: targetElbow.y - targetShoulder.y,
      };
      const upperVecRot = rotateVec(rawUpperVec, torsoChainRotRad + upperChainRot);
      upperStart = { x: targetShoulder.x + upperOffX, y: targetShoulder.y + upperOffY };
      upperEnd = { x: upperStart.x + upperVecRot.x, y: upperStart.y + upperVecRot.y };

      const elbowChildAnchor = followMove
        ? upperEnd
        : { x: targetShoulder.x + upperVecRot.x, y: targetShoulder.y + upperVecRot.y };

      const rawForeVec = {
        x: targetWrist.x - targetElbow.x,
        y: targetWrist.y - targetElbow.y,
      };
      const foreVecRot = rotateVec(
        rawForeVec,
        torsoChainRotRad + upperChainRot + foreChainRot,
      );
      foreStart = { x: elbowChildAnchor.x + foreOffX, y: elbowChildAnchor.y + foreOffY };
      foreEnd = { x: foreStart.x + foreVecRot.x, y: foreStart.y + foreVecRot.y };
      wristStage = followMove
        ? foreEnd
        : { x: elbowChildAnchor.x + foreVecRot.x, y: elbowChildAnchor.y + foreVecRot.y };
      stagePins.push({ point: foreStart, color: "#fb923c" });
    } else {
      const rawArmVec = {
        x: targetWrist.x - targetShoulder.x,
        y: targetWrist.y - targetShoulder.y,
      };
      const armVecRot = rotateVec(rawArmVec, torsoChainRotRad + upperChainRot);
      upperStart = { x: targetShoulder.x + upperOffX, y: targetShoulder.y + upperOffY };
      upperEnd = { x: upperStart.x + armVecRot.x, y: upperStart.y + armVecRot.y };
      foreStart = targetShoulder;
      foreEnd = upperEnd;
      wristStage = followMove
        ? upperEnd
        : { x: targetShoulder.x + armVecRot.x, y: targetShoulder.y + armVecRot.y };
    }
    stagePins.push({ point: wristStage, color: "#fb923c" });

    // Near/far 2.5D depth scaling as torso turns (near shoulder/arm grows subtly closer, far recedes)
    const armSideDepth = clamp(1 + (side.isLeft ? bodyTurn : -bodyTurn) * 0.075, 0.85, 1.15);
    if (hasForearm) {
      // Taper depth perspective seamlessly down the arm chain (upper arm 25%, forearm 55%, hand 100%)
      const upperDepthThick = armThickMult * armSideDepth * (1 + (handDepthScale - 1) * 0.25);
      const foreDepthThick = armThickMult * armSideDepth * (1 + (handDepthScale - 1) * 0.55);
      const upperPart = buildLimbSegmentPart(
        rig,
        images,
        side.upperSlot,
        "shoulderJoint",
        "elbowJoint",
        upperStart,
        upperEnd,
        baseUpperArmLen,
        upperDepthThick,
        false,
        upperLocalRot,
      );
      if (upperPart) partsBySlot[side.upperSlot] = upperPart;

      const forePart = buildLimbSegmentPart(
        rig,
        images,
        side.foreSlot,
        "elbowJoint",
        "wristJoint",
        foreStart,
        foreEnd,
        baseForearmLen,
        foreDepthThick,
        false,
        foreLocalRot,
      );
      if (forePart) partsBySlot[side.foreSlot] = forePart;
    } else {
      const onePart = buildLimbSegmentPart(
        rig,
        images,
        side.upperSlot,
        "shoulderJoint",
        "elbowJoint",
        upperStart,
        upperEnd,
        baseOnePieceLen,
        armThickMult * (1 + (handDepthScale - 1) * 0.35),
        palmSign < 0,
        upperLocalRot,
      );
      if (onePart) partsBySlot[side.upperSlot] = onePart;
    }

    // Hand + Back-of-Hand (exact port of PuppetStudioView.swift lines 2636-2735!)
    const hasPalmDirect = Boolean(images[side.handSlot]);
    const palmFallbackSlot: PuppetPartSlot = side.isLeft ? "rightHand" : "leftHand";
    const hasPalmFallback = Boolean(images[palmFallbackSlot]);

    const backSlot = side.handBackSlot;
    const backFallbackSlot: PuppetPartSlot = side.isLeft ? "rightHandBack" : "leftHandBack";
    const hasBackDirect =
      rig.partEnabled[backSlot] !== false && Boolean(images[backSlot]);
    const hasBackFallback =
      rig.partEnabled[backSlot] !== false && Boolean(images[backFallbackSlot]);
    const hasAnyBack = hasBackDirect || hasBackFallback;

    const isEditingBack = allowPartEditing && selectedSlot === backSlot;
    const useBackGraphic =
      hasAnyBack && (isEditingBack || (rig.dynamicPalmFlip && palmSign < -0.06));
    const hasAnyHand =
      rig.partEnabled[side.handSlot] !== false &&
      (useBackGraphic || hasPalmDirect || hasPalmFallback);

    if (hasAnyHand) {
      const activeHandSlot: PuppetPartSlot = useBackGraphic
        ? hasBackDirect
          ? backSlot
          : backFallbackSlot
        : hasPalmDirect
          ? side.handSlot
          : palmFallbackSlot;
      const transformOwner: PuppetPartSlot = useBackGraphic ? backSlot : side.handSlot;
      const transformFallback: PuppetPartSlot = useBackGraphic
        ? backFallbackSlot
        : palmFallbackSlot;
      const needsHandMirror = useBackGraphic
        ? !hasBackDirect && hasBackFallback
        : !hasPalmDirect && hasPalmFallback;

      const handImg = images[activeHandSlot];
      if (handImg) {
        const wristUV = getPin(rig, activeHandSlot, "wristPivot");
        const knuckleUV = getPin(rig, activeHandSlot, "middleKnuckle");
        const handAspect = handImg.naturalWidth / Math.max(1, handImg.naturalHeight);
        const baseHandH = stageH * rig.handScale * clampedScale * handDepthScale;
        const baseHandW = baseHandH * handAspect;
        const pinDx = (knuckleUV.x - wristUV.x) * baseHandW;
        const pinDy = (knuckleUV.y - wristUV.y) * baseHandH;
        const intrinsicHandAngle =
          Math.hypot(pinDx, pinDy) > 1 ? Math.atan2(pinDx, -pinDy) : 0;

        const handXf = resolvedMirrorTransform(
          rig,
          transformOwner,
          transformFallback,
          needsHandMirror,
        );
        const finalHandW = baseHandW * handXf.width;
        const finalHandH = baseHandH * handXf.height;
        const partRotRad = (handXf.rotDeg * Math.PI) / 180;
        const parentArmRot = followRotate
          ? torsoChainRotRad + upperChainRot + (hasForearm ? foreChainRot : 0)
          : 0;
        const flipH = handXf.flipH ? -1 : 1;
        const flipV = handXf.flipV ? -1 : 1;
        const avgCurl =
          trackedHand && trackedHand.fingerCurls.length > 0
            ? trackedHand.fingerCurls.reduce((s, c) => s + c, 0) /
              trackedHand.fingerCurls.length
            : 0;
        const curlSquashY = 1 - avgCurl * 0.16;

        const hOffX = (rig.partOffsetX[transformOwner] ?? 0) * offsetUnit;
        const hOffY = (rig.partOffsetY[transformOwner] ?? 0) * offsetUnit;
        const handPivotPt = { x: wristStage.x + hOffX, y: wristStage.y + hOffY };
        const worldHandRot = targetHandAngle + parentArmRot + partRotRad;
        const defaultHandSignX = needsHandMirror ? -1 : 1;

        let resolvedPalmFlipX = 1.0;
        if (rig.dynamicPalmFlip) {
          const persp = clamp(Math.abs(palmSign) * 1.25, 0.72, 1.0);
          resolvedPalmFlipX = useBackGraphic
            ? persp
            : (palmSign >= -0.06 ? 1 : -1) * persp;
        }
        const finalFlipX = defaultHandSignX * resolvedPalmFlipX * flipH;

        const xfData = makeHandAnchoredTransform(
          handPivotPt,
          worldHandRot,
          intrinsicHandAngle,
          finalFlipX,
          flipV * curlSquashY,
          wristUV,
          finalHandW,
          finalHandH,
        );
        const interactiveSlot: PuppetPartSlot = isEditingBack ? backSlot : side.handSlot;
        partsBySlot[side.handSlot] = {
          slot: interactiveSlot,
          pinSlot: activeHandSlot,
          image: handImg,
          localW: finalHandW,
          localH: finalHandH,
          localToStage: xfData.localToStage,
          boxW: xfData.boxW,
          boxH: xfData.boxH,
          boxToStage: xfData.boxToStage,
          pivotInBox: xfData.pivotInBox,
          draw: (ctx) => {
            ctx.save();
            applyMatToCtx(ctx, xfData.localToStage);
            ctx.drawImage(handImg, 0, 0, finalHandW, finalHandH);
            ctx.restore();
          },
        };

        if (trackedHand) {
          handChains.push({
            wristStage: handPivotPt,
            hand: trackedHand,
            visualScale: stageH * rig.handScale * clampedScale * handDepthScale * 1.8,
          });
        }
      }
    }
  }

  // Strict Back-to-Front Layer Ordering from rig.layerStack
  const orderedParts: PlacedStagePart[] = [];
  for (let i = rig.layerStack.length - 1; i >= 0; i--) {
    const slot = rig.layerStack[i];
    const p = partsBySlot[slot];
    if (p) orderedParts.push(p);
  }

  return {
    result: {
      parts: orderedParts,
      stagePins,
      trackedHandChains: handChains,
      groundAnkleY,
    },
    scaleDelta: clampedScale,
  };
}

function drawLayoutToCanvas(
  ctx: CanvasRenderingContext2D,
  w: number,
  h: number,
  rig: PuppetRigState,
  layout: StageLayoutResult,
  zoom: number,
  showPins: boolean,
  ndiBgOverride: NdiBackgroundMode | null,
) {
  if (ndiBgOverride === "alpha") {
    ctx.clearRect(0, 0, w, h);
  } else if (ndiBgOverride === "green") {
    ctx.fillStyle = "#00d926";
    ctx.fillRect(0, 0, w, h);
  } else if (ndiBgOverride === "white") {
    ctx.fillStyle = "#ffffff";
    ctx.fillRect(0, 0, w, h);
  } else {
    const bg =
      STAGE_BACKGROUNDS.find((b) => b.id === rig.stageBackground) ??
      STAGE_BACKGROUNDS[0];
    ctx.fillStyle = bg.cssColor;
    ctx.fillRect(0, 0, w, h);

    if (rig.stageBackground === "dark") {
      const grad = ctx.createRadialGradient(
        w * 0.5,
        h * 0.45,
        20,
        w * 0.5,
        h * 0.5,
        Math.max(w, h) * 0.65,
      );
      grad.addColorStop(0, "rgba(42, 54, 78, 0.25)");
      grad.addColorStop(1, "rgba(10, 12, 18, 0.35)");
      ctx.fillStyle = grad;
      ctx.fillRect(0, 0, w, h);
    }
  }

  ctx.save();
  applyMatToCtx(ctx, viewZoomTransform(w, h, zoom));

  for (const part of layout.parts) {
    part.draw(ctx);
  }

  if (showPins) {
    // Draw subtle skeletal joint crosshairs underneath interactive draggable sprite pins
    for (const pinItem of layout.stagePins) {
      ctx.save();
      ctx.strokeStyle = "rgba(34, 211, 238, 0.55)";
      ctx.lineWidth = 1;
      const r = 4;
      ctx.beginPath();
      ctx.moveTo(pinItem.point.x - r, pinItem.point.y);
      ctx.lineTo(pinItem.point.x + r, pinItem.point.y);
      ctx.moveTo(pinItem.point.x, pinItem.point.y - r);
      ctx.lineTo(pinItem.point.x, pinItem.point.y + r);
      ctx.stroke();
      ctx.restore();
    }
  }

  ctx.restore();
}

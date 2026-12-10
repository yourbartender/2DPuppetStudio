import React, { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  Play,
  Pause,
  SkipBack,
  ChevronFirst,
  ChevronLast,
  Repeat,
  Circle,
  Diamond,
  Plus,
  Trash2,
  Sparkles,
  Activity,
  ChevronRight,
  ChevronDown,
  Settings,
  Download,
  Upload,
  Layers,
  X,
  ZoomIn,
  ZoomOut,
  Maximize2,
  Magnet,
  Scissors,
} from "lucide-react";
import {
  ALL_GROUP_IDS,
  ANIMATION_GROUPS,
  ANIMATION_SUBTRACKS,
  CH,
  CHANNEL_BY_ID,
  SUBTRACKS_BY_GROUP,
  allClipTimestamps,
  channelIDsForGroup,
  channelLaneGroupsForSubTrack,
  cloneClip,
  deleteKeyframesByIds,
  duplicateKeyframesByIds,
  evaluateClipAt,
  extractPoseFromFrame,
  getArmedGroupSet,
  getTotalKeyframeCount,
  keyframeIDsAtTime,
  moveKeyframesByIds,
  parseVisemeString,
  quantizeTime,
  readPoseDiscrete,
  readPoseScalar,
  setDiscreteKeyframe,
  setEasingByIds,
  setScalarKeyframe,
  simplifyStrengthForPreset,
  smoothKeyframesByIds,
  stretchKeyframesByIds,
  summaryTimestamps,
  type AnimationClip,
  type AnimationController,
  type AnimationGroupID,
  type AnimationSubTrack,
  type EasingPreset,
  type SimplifyPreset,
  type TimelineSourceMode,
} from "@/lib/animationModel";
import type { PuppetStore } from "@/lib/puppetModel";
import type { CalibrationBaseline, TrackedFrame } from "@/lib/trackingTypes";
import { AnimationCurveEditor } from "@/components/AnimationCurveEditor";

interface AnimationTimelineProps {
  anim: AnimationController;
  store: PuppetStore;
  frameRef: React.MutableRefObject<TrackedFrame>;
  calibration: CalibrationBaseline;
  isTrackingRunning: boolean;
  onStartTracking: () => void;
  poseCountdownSeconds: number;
  isDedicatedTab?: boolean;
  onClose?: () => void;
}

interface TimelineRow {
  id: string;
  isGroupHeader: boolean;
  isChannelRow?: boolean;
  group: AnimationGroupID;
  groupAccent: string;
  subTrack?: AnimationSubTrack;
  canExpandChannels?: boolean;
  title: string;
  isPrimary: boolean;
  channelIDs: string[];
}

const ROW_HEIGHT = 26;
const RULER_HEIGHT = 24;
const TREE_WIDTH = 228;

type DopeDragMode = "moveKeys" | "stretchKeys" | "marquee" | "resizeDuration";

interface DopeDragSession {
  mode: DopeDragMode;
  baseClip: AnimationClip;
  anchorX: number;
  anchorKeyTime: number;
  startX: number;
  startY: number;
  curX: number;
  curY: number;
  keyIDs: Set<string>;
  didMove: boolean;
  stretchAnchorTime: number;
  stretchStartSpan: number;
  stretchIsLeft: boolean;
}

export function AnimationTimeline({
  anim,
  store,
  frameRef,
  calibration,
  isTrackingRunning,
  onStartTracking: _onStartTracking,
  poseCountdownSeconds,
  isDedicatedTab = true,
  onClose,
}: AnimationTimelineProps) {
  const [pixelsPerSecond, setPixelsPerSecond] = useState(110);
  const [scrollOffsetX, setScrollOffsetX] = useState(0);
  const [laneWidth, setLaneWidth] = useState(640);
  const [showSimplify, setShowSimplify] = useState(false);
  const [simplifySelectedOnly, setSimplifySelectedOnly] = useState(false);
  const [snapEnabled, setSnapEnabled] = useState(true);
  const [snapGuideTime, setSnapGuideTime] = useState<number | null>(null);
  const [expandedSubTracks, setExpandedSubTracks] = useState<Set<string>>(() => new Set());
  const [showEaseMenu, setShowEaseMenu] = useState(false);
  const [showOptions, setShowOptions] = useState(false);
  const [statusFlash, setStatusFlash] = useState("");
  const [dragHud, setDragHud] = useState("");
  const [contextMenu, setContextMenu] = useState<{ x: number; y: number } | null>(null);
  const [timecodeText, setTimecodeText] = useState("00.00s · F000");

  const timelineBodyRef = useRef<HTMLDivElement | null>(null);
  const laneWrapRef = useRef<HTMLDivElement | null>(null);
  const rulerCanvasRef = useRef<HTMLCanvasElement | null>(null);
  const dopeCanvasRef = useRef<HTMLCanvasElement | null>(null);
  const playheadLineRef = useRef<HTMLDivElement | null>(null);
  const playheadCapRef = useRef<HTMLDivElement | null>(null);
  const dragRef = useRef<DopeDragSession | null>(null);
  const rulerDraggingRef = useRef<"scrub" | "duration" | null>(null);
  const rulerDurationBaseRef = useRef<AnimationClip | null>(null);
  const rulerDurationDidMoveRef = useRef(false);
  const importAnimRef = useRef<HTMLInputElement | null>(null);
  const ppsRef = useRef(pixelsPerSecond);
  ppsRef.current = pixelsPerSecond;
  const scrollXRef = useRef(scrollOffsetX);
  scrollXRef.current = scrollOffsetX;
  const laneWRef = useRef(laneWidth);
  laneWRef.current = laneWidth;
  const clipDurRef = useRef(anim.activeClip.duration);
  clipDurRef.current = anim.activeClip.duration;

  const flash = useCallback((msg: string) => {
    setStatusFlash(msg);
    window.setTimeout(() => {
      setStatusFlash((cur) => (cur === msg ? "" : cur));
    }, 2600);
  }, []);

  const toggleSubTrackExpanded = useCallback((subId: string) => {
    setExpandedSubTracks((prev) => {
      const next = new Set(prev);
      if (next.has(subId)) next.delete(subId);
      else next.add(subId);
      return next;
    });
  }, []);

  const rows: TimelineRow[] = useMemo(() => {
    const out: TimelineRow[] = [];
    for (const grp of ANIMATION_GROUPS) {
      out.push({
        id: `group:${grp.id}`,
        isGroupHeader: true,
        group: grp.id,
        groupAccent: grp.accentHex,
        title: grp.title,
        isPrimary: true,
        channelIDs: channelIDsForGroup(grp.id),
      });
      if (anim.expandedGroups.has(grp.id)) {
        for (const sub of SUBTRACKS_BY_GROUP[grp.id]) {
          const lanes = channelLaneGroupsForSubTrack(sub);
          const canExpand = lanes.length > 1;
          out.push({
            id: `sub:${sub.id}`,
            isGroupHeader: false,
            group: grp.id,
            groupAccent: grp.accentHex,
            subTrack: sub,
            canExpandChannels: canExpand,
            title: sub.title,
            isPrimary: sub.isPrimaryControl,
            channelIDs: sub.channelIDs,
          });
          if (canExpand && expandedSubTracks.has(sub.id)) {
            for (const lane of lanes) {
              out.push({
                id: `ch:${lane.id}`,
                isGroupHeader: false,
                isChannelRow: true,
                group: grp.id,
                groupAccent: lane.colorHex,
                subTrack: sub,
                title: lane.label,
                isPrimary: false,
                channelIDs: lane.channelIDs,
              });
            }
          }
        }
      }
    }
    return out;
  }, [anim.expandedGroups, expandedSubTracks]);

  const totalRowsHeight = Math.max(ROW_HEIGHT * 6, rows.length * ROW_HEIGHT);
  const maxScroll = Math.max(
    0,
    (anim.activeClip.duration + 1.5) * pixelsPerSecond - laneWidth + 40,
  );

  // Clamp scroll when zoom or duration changes
  useEffect(() => {
    setScrollOffsetX((s) => Math.max(0, Math.min(maxScroll, s)));
  }, [maxScroll]);

  // Measure lane width via ResizeObserver
  useEffect(() => {
    const el = laneWrapRef.current;
    if (!el) return;
    const ro = new ResizeObserver((entries) => {
      const w = Math.floor(entries[0]?.contentRect.width ?? 0);
      if (w > 120) setLaneWidth(w);
    });
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  // Trackpad Pinch (ctrlKey), Alt+Scroll, Shift+VerticalScroll -> cursor-anchored timeline zoom!
  // Two-finger horizontal swipe -> smooth horizontal timeline pan!
  useEffect(() => {
    const el = timelineBodyRef.current;
    if (!el) return;
    const onWheel = (e: WheelEvent) => {
      const absX = Math.abs(e.deltaX);
      const absY = Math.abs(e.deltaY);
      const isZoomGesture =
        e.ctrlKey ||
        e.metaKey ||
        e.altKey ||
        (e.shiftKey && absY >= absX && absY > 0);

      if (isZoomGesture) {
        e.preventDefault();
        const laneRect = laneWrapRef.current?.getBoundingClientRect() ?? el.getBoundingClientRect();
        const cursorX = Math.max(0, Math.min(laneWRef.current, e.clientX - laneRect.left));
        const curPps = ppsRef.current;
        const curScroll = scrollXRef.current;
        const anchorTime = (cursorX + curScroll) / Math.max(10, curPps);
        const sensitivity = e.ctrlKey ? 0.01 : 0.0032;
        const factor = Math.exp(-e.deltaY * sensitivity);
        const nextPps = Math.max(30, Math.min(420, Math.round(curPps * factor * 10) / 10));
        const nextMaxScroll = Math.max(
          0,
          (clipDurRef.current + 1.5) * nextPps - laneWRef.current + 40,
        );
        const nextScroll = Math.max(
          0,
          Math.min(nextMaxScroll, anchorTime * nextPps - cursorX),
        );
        setPixelsPerSecond(nextPps);
        setScrollOffsetX(nextScroll);
        return;
      }

      // Two-finger horizontal pan on Mac trackpad
      if (absX > absY && absX > 0.5) {
        e.preventDefault();
        const nextMaxScroll = Math.max(
          0,
          (clipDurRef.current + 1.5) * ppsRef.current - laneWRef.current + 40,
        );
        setScrollOffsetX((prev) => Math.max(0, Math.min(nextMaxScroll, prev + e.deltaX)));
      }
    };
    el.addEventListener("wheel", onWheel, { passive: false });
    return () => el.removeEventListener("wheel", onWheel);
  }, []);

  const fitTimelineToClip = useCallback(() => {
    const dur = Math.max(1, anim.activeClip.duration);
    const targetPps = Math.max(30, Math.min(420, (laneWidth - 36) / dur));
    setPixelsPerSecond(Math.round(targetPps));
    setScrollOffsetX(0);
  }, [anim.activeClip.duration, laneWidth]);

  const timeToX = useCallback(
    (t: number) => t * pixelsPerSecond - scrollOffsetX,
    [pixelsPerSecond, scrollOffsetX],
  );
  const xToTime = useCallback(
    (x: number) => Math.max(0, (x + scrollOffsetX) / Math.max(10, pixelsPerSecond)),
    [pixelsPerSecond, scrollOffsetX],
  );

  // Isolated 60Hz playhead needle + timecode updates (0 Dope Sheet redraws during playback!)
  const updatePlayheadVisuals = useCallback(
    (t: number) => {
      const x = t * pixelsPerSecond - scrollOffsetX;
      if (playheadLineRef.current) {
        playheadLineRef.current.style.transform = `translate3d(${x}px, 0, 0)`;
        playheadLineRef.current.style.opacity = x >= -2 && x <= laneWidth + 2 ? "1" : "0";
      }
      if (playheadCapRef.current) {
        playheadCapRef.current.style.transform = `translate3d(${x - 5}px, 0, 0)`;
        playheadCapRef.current.style.opacity = x >= -10 && x <= laneWidth + 10 ? "1" : "0";
      }
      const fps = anim.activeClip.fps || 30;
      const frame = Math.round(t * fps);
      setTimecodeText(
        `${t.toFixed(2).padStart(5, "0")}s · F${String(frame).padStart(3, "0")}`,
      );
    },
    [pixelsPerSecond, scrollOffsetX, laneWidth, anim.activeClip.fps],
  );

  useEffect(() => {
    updatePlayheadVisuals(anim.playheadTimeRef.current);
    return anim.subscribePlayhead(updatePlayheadVisuals);
  }, [anim, updatePlayheadVisuals]);

  // Stamp pose keyframe for a subtrack
  const stampPoseForSubTrack = useCallback(
    (sub: AnimationSubTrack) => {
      const t = anim.playheadTimeRef.current;
      const pose =
        anim.sourceMode === "live"
          ? extractPoseFromFrame(frameRef.current, calibration, store.rig).pose
          : evaluateClipAt(anim.activeClip, t);

      anim.mutateActiveClip((clip) => {
        for (const chID of sub.channelIDs) {
          const spec = CHANNEL_BY_ID[chID];
          if (!spec) continue;
          if (spec.isDiscrete) {
            setDiscreteKeyframe(clip, chID, t, readPoseDiscrete(pose, chID), true);
          } else {
            setScalarKeyframe(clip, chID, t, readPoseScalar(pose, chID), "easeInOut", true);
          }
        }
      }, true);
      flash(`Keyed ${sub.title} @ ${t.toFixed(2)}s`);
    },
    [anim, frameRef, calibration, store.rig, flash],
  );

  const stampSelectedTrack = useCallback(() => {
    const sub =
      ANIMATION_SUBTRACKS.find((s) => s.id === anim.selectedSubTrackID) ??
      ANIMATION_SUBTRACKS[0];
    stampPoseForSubTrack(sub);
  }, [anim.selectedSubTrackID, stampPoseForSubTrack]);

  const togglePlayPause = useCallback(() => {
    if (anim.isRecording) {
      const n = anim.stopRecordingAndSimplify();
      flash(`Recorded & simplified (${n} keys)`);
      return;
    }
    if (anim.sourceMode === "live") anim.setSourceMode("timeline");
    const clip = anim.activeClip;
    if (anim.playheadTimeRef.current >= clip.duration - 0.02) {
      anim.setPlayheadTime(clip.loopIn ?? 0);
    }
    anim.setIsPlaying(!anim.isPlaying);
  }, [anim, flash]);

  const startRec = useCallback(
    (overdub: boolean) => {
      // Respect camera OFF state — allows pure stage-drag puppeteering & overdub without hijacking the camera!
      if (!isTrackingRunning) {
        flash(
          overdub
            ? "Overdub recording (camera off — drag character on stage)"
            : "Recording (camera off — drag character on stage)",
        );
      }
      anim.beginRecording(overdub);
    },
    [isTrackingRunning, anim, flash],
  );

  const startCountdownRec = useCallback(() => {
    const overdub = anim.sourceMode === "overdub";
    if (!isTrackingRunning) {
      flash("Countdown started (camera off — drag character on stage when recording begins)");
    }
    anim.startCountdownRecord(Math.max(5, poseCountdownSeconds), overdub);
  }, [isTrackingRunning, anim, poseCountdownSeconds, flash]);

  // Keyboard shortcuts (⌘A, Esc, ⌘C/⌘V, Backspace/Delete, Space, K, Arrows, Alt+Shift+Arrows, ⌘Z)
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      const target = e.target as HTMLElement | null;
      if (
        target &&
        (target.tagName === "INPUT" ||
          target.tagName === "TEXTAREA" ||
          target.tagName === "SELECT" ||
          target.isContentEditable)
      ) {
        return;
      }

      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "a") {
        e.preventDefault();
        const count = anim.selectAllKeyframes();
        flash(count > 0 ? `Selected all ${count} key(s)` : "No keyframes in clip");
        return;
      }

      if (e.key === "Escape" && anim.selectedKeyframeIDs.size > 0) {
        anim.setSelectedKeyframeIDs(new Set());
        return;
      }

      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "c") {
        if (anim.selectedKeyframeIDs.size > 0) {
          e.preventDefault();
          const n = anim.copySelectedKeyframes();
          flash(`Copied ${n} key(s)`);
        }
        return;
      }

      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "v") {
        const n = anim.pasteKeyframesAtPlayhead();
        if (n > 0) {
          e.preventDefault();
          flash(`Pasted ${n} key(s) @ ${anim.playheadTimeRef.current.toFixed(2)}s`);
        }
        return;
      }

      if (e.key === "Backspace" || e.key === "Delete") {
        if (anim.selectedKeyframeIDs.size > 0) {
          e.preventDefault();
          const count = anim.deleteSelectedKeyframes();
          flash(`Deleted ${count} key(s)`);
        }
        return;
      }

      if (e.key === " " && !e.metaKey && !e.ctrlKey && !e.altKey) {
        e.preventDefault();
        togglePlayPause();
        return;
      }

      if (e.key.toLowerCase() === "k" && !e.metaKey && !e.ctrlKey && !e.altKey) {
        e.preventDefault();
        stampSelectedTrack();
        return;
      }

      if (e.key === "ArrowLeft") {
        e.preventDefault();
        if (e.metaKey || e.ctrlKey) anim.jumpToStart();
        else if (e.altKey && e.shiftKey) anim.jumpToAdjacentKeyframeInSelectedTrack(false);
        else if (e.shiftKey) anim.jumpToAdjacentKeyframe(false);
        else anim.stepFrame(-1);
        return;
      }

      if (e.key === "ArrowRight") {
        e.preventDefault();
        if (e.metaKey || e.ctrlKey) anim.jumpToEnd();
        else if (e.altKey && e.shiftKey) anim.jumpToAdjacentKeyframeInSelectedTrack(true);
        else if (e.shiftKey) anim.jumpToAdjacentKeyframe(true);
        else anim.stepFrame(1);
        return;
      }

      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "z") {
        if (anim.canUndo || anim.canRedo) {
          e.preventDefault();
          e.stopPropagation();
          if (e.shiftKey) anim.redo();
          else anim.undo();
        }
      }
    };
    window.addEventListener("keydown", onKeyDown, true);
    return () => window.removeEventListener("keydown", onKeyDown, true);
  }, [anim, togglePlayPause, stampSelectedTrack, flash]);

  // Selected time span for stretch brackets
  const selectedSpan = useMemo(() => {
    if (anim.selectedKeyframeIDs.size < 2) return null;
    let lo = Infinity;
    let hi = -Infinity;
    for (const arr of Object.values(anim.activeClip.scalarTracks)) {
      for (const k of arr) {
        if (anim.selectedKeyframeIDs.has(k.id)) {
          lo = Math.min(lo, k.time);
          hi = Math.max(hi, k.time);
        }
      }
    }
    for (const arr of Object.values(anim.activeClip.discreteTracks)) {
      for (const k of arr) {
        if (anim.selectedKeyframeIDs.has(k.id)) {
          lo = Math.min(lo, k.time);
          hi = Math.max(hi, k.time);
        }
      }
    }
    if (!Number.isFinite(lo) || !Number.isFinite(hi) || hi - lo <= 0.04) return null;
    return { minT: lo, maxT: hi };
  }, [anim.activeClip, anim.selectedKeyframeIDs]);

  // Snap helper: magnetically snaps to any existing keyframe timestamp (or playhead) within 8px, else frame grid
  const snapTimeToTargets = useCallback(
    (
      rawTime: number,
      clip: AnimationClip,
      excludeKeyIDs?: Set<string>,
      bypassSnap = false,
      includePlayhead = true,
    ): { time: number; snappedToKey: number | null } => {
      const clamped = Math.max(0, rawTime);
      if (!snapEnabled || bypassSnap) {
        return { time: clamped, snappedToKey: null };
      }
      const tolSec = 8.5 / Math.max(10, pixelsPerSecond);
      const targets = allClipTimestamps(clip, excludeKeyIDs);
      if (includePlayhead) targets.push(anim.playheadTimeRef.current);
      let bestT: number | null = null;
      let bestD = tolSec;
      for (const t of targets) {
        const d = Math.abs(t - clamped);
        if (d < bestD) {
          bestD = d;
          bestT = t;
        }
      }
      if (bestT !== null) {
        return { time: bestT, snappedToKey: bestT };
      }
      return { time: quantizeTime(clip, clamped, true), snappedToKey: null };
    },
    [snapEnabled, pixelsPerSecond, anim.playheadTimeRef],
  );

  // Draw Time Ruler
  useEffect(() => {
    const canvas = rulerCanvasRef.current;
    if (!canvas) return;
    const dpr = window.devicePixelRatio || 1;
    canvas.width = Math.floor(laneWidth * dpr);
    canvas.height = Math.floor(RULER_HEIGHT * dpr);
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    ctx.save();
    ctx.scale(dpr, dpr);
    ctx.fillStyle = "rgba(0,0,0,0.42)";
    ctx.fillRect(0, 0, laneWidth, RULER_HEIGHT);

    const dur = anim.activeClip.duration;
    const endX = timeToX(dur);
    if (endX < laneWidth) {
      ctx.fillStyle = "rgba(0,0,0,0.38)";
      ctx.fillRect(Math.max(0, endX), 0, Math.max(0, laneWidth - Math.max(0, endX)), RULER_HEIGHT);
    }
    // Crisp draggable Out / End-of-Clip marker bar
    if (endX >= -4 && endX <= laneWidth + 4) {
      ctx.fillStyle = "#a78bfa";
      ctx.fillRect(endX - 2, 0, 4, RULER_HEIGHT);
      ctx.fillStyle = "#0f1119";
      ctx.fillRect(endX - 0.5, 5, 1, RULER_HEIGHT - 10);
    }

    const step = pixelsPerSecond >= 140 ? 0.25 : pixelsPerSecond >= 80 ? 0.5 : 1.0;
    ctx.font = "9px ui-monospace, SFMono-Regular, Menlo, monospace";
    for (let t = 0; t <= dur + 2; t += step) {
      const x = timeToX(t);
      if (x < -20 || x > laneWidth + 20) continue;
      const whole = Math.abs(t - Math.round(t)) < 1e-4;
      ctx.strokeStyle = whole ? "rgba(255,255,255,0.35)" : "rgba(255,255,255,0.16)";
      ctx.lineWidth = 1;
      ctx.beginPath();
      ctx.moveTo(x, whole ? 6 : 14);
      ctx.lineTo(x, RULER_HEIGHT);
      ctx.stroke();

      if (whole || step <= 0.5) {
        ctx.fillStyle = whole ? "rgba(255,255,255,0.75)" : "rgba(255,255,255,0.42)";
        ctx.fillText(whole ? `${Math.round(t)}s` : t.toFixed(1), x + 3, 11);
      }
    }
    ctx.restore();
  }, [laneWidth, anim.activeClip.duration, pixelsPerSecond, scrollOffsetX, timeToX]);

  // Draw Dope Sheet Canvas (keyframes, group diamonds, stretch brackets, marquee box)
  const drawDopeSheet = useCallback(() => {
    const canvas = dopeCanvasRef.current;
    if (!canvas) return;
    const dpr = window.devicePixelRatio || 1;
    const targetW = Math.floor(laneWidth * dpr);
    const targetH = Math.floor(totalRowsHeight * dpr);
    if (canvas.width !== targetW || canvas.height !== targetH) {
      canvas.width = targetW;
      canvas.height = targetH;
    }
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    ctx.save();
    ctx.scale(dpr, dpr);
    ctx.fillStyle = "#11131b";
    ctx.fillRect(0, 0, laneWidth, totalRowsHeight);

    const clip = anim.activeClip;
    const dur = clip.duration;
    const endX = timeToX(dur);
    if (endX < laneWidth) {
      ctx.fillStyle = "rgba(0,0,0,0.36)";
      ctx.fillRect(Math.max(0, endX), 0, Math.max(0, laneWidth - Math.max(0, endX)), totalRowsHeight);
    }
    // Draggable End-of-Clip boundary line (active vs inactive area)
    if (endX >= -4 && endX <= laneWidth + 4) {
      ctx.strokeStyle = "rgba(167,139,250,0.85)";
      ctx.lineWidth = 2;
      ctx.beginPath();
      ctx.moveTo(endX, 0);
      ctx.lineTo(endX, totalRowsHeight);
      ctx.stroke();
    }

    // Vertical second gridlines
    ctx.strokeStyle = "rgba(255,255,255,0.05)";
    ctx.lineWidth = 1;
    const maxSec = Math.ceil(dur) + 2;
    for (let s = 0; s <= maxSec; s++) {
      const x = timeToX(s);
      if (x < 0 || x > laneWidth) continue;
      ctx.beginPath();
      ctx.moveTo(x, 0);
      ctx.lineTo(x, totalRowsHeight);
      ctx.stroke();
    }

    const tol = (1 / Math.max(1, clip.fps)) * 0.48;

    const drawDiamond = (cx: number, cy: number, r: number, color: string, hollow: boolean) => {
      ctx.beginPath();
      ctx.moveTo(cx, cy - r);
      ctx.lineTo(cx + r, cy);
      ctx.lineTo(cx, cy + r);
      ctx.lineTo(cx - r, cy);
      ctx.closePath();
      if (hollow) {
        ctx.fillStyle = "#11131b";
        ctx.fill();
        ctx.strokeStyle = color;
        ctx.lineWidth = 1.6;
        ctx.stroke();
      } else {
        ctx.fillStyle = color;
        ctx.fill();
        ctx.strokeStyle = "rgba(0,0,0,0.85)";
        ctx.lineWidth = 1;
        ctx.stroke();
      }
    };

    const drawGlyph = (cx: number, cy: number, easing: EasingPreset, color: string, sel: boolean) => {
      const r = sel ? 5.8 : 4.6;
      if (easing === "hold") {
        ctx.fillStyle = color;
        ctx.strokeStyle = "#000";
        ctx.lineWidth = 1;
        ctx.fillRect(cx - r * 0.85, cy - r * 0.85, r * 1.7, r * 1.7);
        ctx.strokeRect(cx - r * 0.85, cy - r * 0.85, r * 1.7, r * 1.7);
      } else if (easing === "easeInOut" || easing === "bezier") {
        ctx.fillStyle = color;
        ctx.strokeStyle = "#000";
        ctx.lineWidth = 1;
        ctx.beginPath();
        ctx.arc(cx, cy, r, 0, Math.PI * 2);
        ctx.fill();
        ctx.stroke();
      } else if (easing === "easeIn") {
        ctx.beginPath();
        ctx.moveTo(cx + r, cy - r);
        ctx.lineTo(cx + r, cy + r);
        ctx.lineTo(cx - r, cy);
        ctx.closePath();
        ctx.fillStyle = color;
        ctx.fill();
        ctx.strokeStyle = "#000";
        ctx.stroke();
      } else if (easing === "easeOut") {
        ctx.beginPath();
        ctx.moveTo(cx - r, cy - r);
        ctx.lineTo(cx - r, cy + r);
        ctx.lineTo(cx + r, cy);
        ctx.closePath();
        ctx.fillStyle = color;
        ctx.fill();
        ctx.strokeStyle = "#000";
        ctx.stroke();
      } else {
        drawDiamond(cx, cy, r, color, false);
      }
    };

    ctx.font = "bold 8px ui-monospace, SFMono-Regular, Menlo, monospace";

    for (let i = 0; i < rows.length; i++) {
      const row = rows[i];
      const yTop = i * ROW_HEIGHT;
      const yMid = yTop + ROW_HEIGHT * 0.5;

      if (row.isGroupHeader) {
        ctx.fillStyle = "rgba(255,255,255,0.045)";
        ctx.fillRect(0, yTop, laneWidth, ROW_HEIGHT);
      } else if (anim.selectedSubTrackID === row.subTrack?.id) {
        ctx.fillStyle = "rgba(139,92,246,0.14)";
        ctx.fillRect(0, yTop, laneWidth, ROW_HEIGHT);
      } else if (i % 2 === 1) {
        ctx.fillStyle = "rgba(255,255,255,0.016)";
        ctx.fillRect(0, yTop, laneWidth, ROW_HEIGHT);
      }

      ctx.strokeStyle = "rgba(255,255,255,0.06)";
      ctx.lineWidth = 0.5;
      ctx.beginPath();
      ctx.moveTo(0, yTop + ROW_HEIGHT);
      ctx.lineTo(laneWidth, yTop + ROW_HEIGHT);
      ctx.stroke();

      const times = summaryTimestamps(clip, row.channelIDs);
      for (const t of times) {
        const x = timeToX(t);
        if (x < -14 || x > laneWidth + 14) continue;
        const idsHere = keyframeIDsAtTime(clip, row.channelIDs, t);
        let isSel = false;
        for (const id of idsHere) {
          if (anim.selectedKeyframeIDs.has(id)) {
            isSel = true;
            break;
          }
        }

        if (row.isGroupHeader) {
          drawDiamond(
            x,
            yMid,
            isSel ? 5.8 : 4.7,
            isSel ? "#fde047" : row.groupAccent,
            !isSel && anim.expandedGroups.has(row.group),
          );
        } else {
          let repEasing: EasingPreset = "easeInOut";
          for (const ch of row.channelIDs) {
            const k = clip.scalarTracks[ch]?.find((kf) => Math.abs(kf.time - t) <= tol);
            if (k) {
              repEasing = k.easing;
              break;
            }
            if (clip.discreteTracks[ch]?.some((kf) => Math.abs(kf.time - t) <= tol)) {
              repEasing = "hold";
            }
          }
          drawGlyph(x, yMid, repEasing, isSel ? "#fde047" : row.groupAccent, isSel);

          // Compact discrete badge (viseme / palm flip)
          for (const ch of row.channelIDs) {
            const dk = clip.discreteTracks[ch]?.find((kf) => Math.abs(kf.time - t) <= tol);
            if (dk) {
              let badge = "";
              if (ch === CH.viseme) {
                const v = parseVisemeString(dk.value);
                badge = v === "neutral" ? "M" : v === "ah" ? "Ah" : v === "oh" ? "Oh" : v === "smile" ? "Ee" : "AA";
              } else if (ch === CH.armLPalmFlip || ch === CH.armRPalmFlip) {
                badge = dk.value === "back" ? "Back" : "Palm";
              }
              if (badge) {
                ctx.fillStyle = "rgba(255,255,255,0.85)";
                ctx.fillText(badge, x + 8, yMid + 3);
              }
              break;
            }
          }
        }
      }
    }

    // Time-Stretch Brackets
    if (selectedSpan) {
      const xL = timeToX(selectedSpan.minT) - 9;
      const xR = timeToX(selectedSpan.maxT) + 9;
      ctx.save();
      ctx.strokeStyle = "rgba(250,204,21,0.65)";
      ctx.lineWidth = 2;
      ctx.setLineDash([4, 3]);
      for (const bx of [xL, xR]) {
        ctx.beginPath();
        ctx.moveTo(bx, 4);
        ctx.lineTo(bx, totalRowsHeight - 4);
        ctx.stroke();
      }
      ctx.restore();
    }

    // Active Marquee Selection Box
    const drag = dragRef.current;
    if (drag && drag.mode === "marquee") {
      const mx = Math.min(drag.startX, drag.curX);
      const my = Math.min(drag.startY, drag.curY);
      const mw = Math.abs(drag.curX - drag.startX);
      const mh = Math.abs(drag.curY - drag.startY);
      if (mw > 2 || mh > 2) {
        ctx.fillStyle = "rgba(139,92,246,0.18)";
        ctx.fillRect(mx, my, mw, mh);
        ctx.strokeStyle = "rgba(167,139,250,0.9)";
        ctx.lineWidth = 1.2;
        ctx.strokeRect(mx, my, mw, mh);
      }
    }

    ctx.restore();
  }, [
    laneWidth,
    totalRowsHeight,
    anim.activeClip,
    anim.selectedSubTrackID,
    anim.selectedKeyframeIDs,
    anim.expandedGroups,
    rows,
    selectedSpan,
    timeToX,
  ]);

  useEffect(() => {
    drawDopeSheet();
  }, [drawDopeSheet]);

  // Dope Sheet Pointer Handlers (with native setPointerCapture — NEVER drops mid-drag!)
  const handleDopePointerDown = (e: React.PointerEvent<HTMLCanvasElement>) => {
    if (e.button === 2) return; // right click handled by context menu
    setContextMenu(null);
    const rect = e.currentTarget.getBoundingClientRect();
    const x = e.clientX - rect.left;
    const y = e.clientY - rect.top;
    const clip = anim.activeClip;

    // 0. Check draggable End-of-Clip boundary line (Out point)
    const outX = timeToX(clip.duration);
    if (Math.abs(x - outX) <= 7) {
      e.currentTarget.setPointerCapture(e.pointerId);
      dragRef.current = {
        mode: "resizeDuration",
        baseClip: cloneClip(clip),
        anchorX: x,
        anchorKeyTime: clip.duration,
        startX: x,
        startY: y,
        curX: x,
        curY: y,
        keyIDs: new Set(),
        didMove: false,
        stretchAnchorTime: 0,
        stretchStartSpan: 1,
        stretchIsLeft: false,
      };
      return;
    }

    // 1. Check stretch brackets first
    if (selectedSpan) {
      const xL = timeToX(selectedSpan.minT) - 9;
      const xR = timeToX(selectedSpan.maxT) + 9;
      if (Math.abs(x - xL) <= 8 || Math.abs(x - xR) <= 8) {
        const isLeft = Math.abs(x - xL) <= 8;
        e.currentTarget.setPointerCapture(e.pointerId);
        dragRef.current = {
          mode: "stretchKeys",
          baseClip: cloneClip(clip),
          anchorX: x,
          anchorKeyTime: isLeft ? selectedSpan.minT : selectedSpan.maxT,
          startX: x,
          startY: y,
          curX: x,
          curY: y,
          keyIDs: new Set(anim.selectedKeyframeIDs),
          didMove: false,
          stretchAnchorTime: isLeft ? selectedSpan.maxT : selectedSpan.minT,
          stretchStartSpan: selectedSpan.maxT - selectedSpan.minT,
          stretchIsLeft: isLeft,
        };
        return;
      }
    }

    // 2. Hit test nearest keyframe on clicked row (11px radius!)
    const rowIdx = Math.floor(y / ROW_HEIGHT);
    if (rowIdx >= 0 && rowIdx < rows.length) {
      const row = rows[rowIdx];
      const times = summaryTimestamps(clip, row.channelIDs);
      let bestT: number | null = null;
      let bestDist = 11.5;
      for (const t of times) {
        const d = Math.abs(timeToX(t) - x);
        if (d < bestDist) {
          bestDist = d;
          bestT = t;
        }
      }

      if (bestT !== null) {
        const hitIDs = keyframeIDsAtTime(clip, row.channelIDs, bestT);
        let nextSel: Set<string>;
        if (e.shiftKey) {
          nextSel = new Set(anim.selectedKeyframeIDs);
          let allSelected = true;
          for (const id of hitIDs) if (!nextSel.has(id)) allSelected = false;
          if (allSelected) {
            for (const id of hitIDs) nextSel.delete(id);
          } else {
            for (const id of hitIDs) nextSel.add(id);
          }
        } else {
          let overlaps = false;
          for (const id of hitIDs) if (anim.selectedKeyframeIDs.has(id)) overlaps = true;
          nextSel = overlaps ? new Set(anim.selectedKeyframeIDs) : hitIDs;
        }
        anim.setSelectedKeyframeIDs(nextSel);
        if (row.subTrack) anim.setSelectedSubTrackID(row.subTrack.id);

        e.currentTarget.setPointerCapture(e.pointerId);
        dragRef.current = {
          mode: "moveKeys",
          baseClip: cloneClip(clip),
          anchorX: x,
          anchorKeyTime: bestT,
          startX: x,
          startY: y,
          curX: x,
          curY: y,
          keyIDs: nextSel,
          didMove: false,
          stretchAnchorTime: 0,
          stretchStartSpan: 1,
          stretchIsLeft: false,
        };
        return;
      }
    }

    // 3. Start marquee box-select (or single-click scrub on pointer up)
    e.currentTarget.setPointerCapture(e.pointerId);
    dragRef.current = {
      mode: "marquee",
      baseClip: clip,
      anchorX: x,
      anchorKeyTime: xToTime(x),
      startX: x,
      startY: y,
      curX: x,
      curY: y,
      keyIDs: new Set(),
      didMove: false,
      stretchAnchorTime: 0,
      stretchStartSpan: 1,
      stretchIsLeft: false,
    };
  };

  const handleDopePointerMove = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const drag = dragRef.current;
    if (!drag) return;
    const rect = e.currentTarget.getBoundingClientRect();
    const x = e.clientX - rect.left;
    const y = e.clientY - rect.top;
    drag.curX = x;
    drag.curY = y;

    if (drag.mode === "resizeDuration") {
      if (!drag.didMove && Math.abs(x - drag.anchorX) < 2) return;
      if (!drag.didMove) {
        anim.pushUndoSnapshot(drag.baseClip);
        drag.didMove = true;
      }
      const rawT = Math.max(0.5, xToTime(x));
      const snapped = snapTimeToTargets(rawT, drag.baseClip, undefined, e.metaKey || e.ctrlKey, true);
      const newDur = Math.max(0.5, Math.round(snapped.time * 100) / 100);
      setSnapGuideTime(snapped.snappedToKey);
      const next = cloneClip(drag.baseClip);
      next.duration = newDur;
      if (next.loopOut !== undefined && next.loopOut > newDur) next.loopOut = newDur;
      anim.replaceActiveClipLive(next);
      setDragHud(`Clip Length: ${newDur.toFixed(2)}s`);
      return;
    }

    if (drag.mode === "moveKeys") {
      if (drag.keyIDs.size === 0) return;
      const dx = x - drag.anchorX;
      if (!drag.didMove && Math.abs(dx) < 3) return;
      if (!drag.didMove) {
        anim.pushUndoSnapshot(drag.baseClip);
        drag.didMove = true;
      }
      const rawDt = dx / Math.max(10, pixelsPerSecond);
      const rawAnchorTarget = Math.max(0, drag.anchorKeyTime + rawDt);
      const snapped = snapTimeToTargets(
        rawAnchorTarget,
        drag.baseClip,
        e.altKey ? undefined : drag.keyIDs,
        e.metaKey || e.ctrlKey,
        true,
      );
      const dt = snapped.time - drag.anchorKeyTime;
      setSnapGuideTime(snapped.snappedToKey);
      const next = cloneClip(drag.baseClip);
      const snapToGrid = snapEnabled && !(e.metaKey || e.ctrlKey) && snapped.snappedToKey === null;
      if (e.altKey) {
        const newIDs = duplicateKeyframesByIds(next, drag.keyIDs, dt, snapToGrid);
        anim.setSelectedKeyframeIDs(newIDs);
        setDragHud(
          `Duplicate ${dt >= 0 ? "+" : ""}${dt.toFixed(2)}s${snapped.snappedToKey !== null ? " 🧲" : ""}`,
        );
      } else {
        moveKeyframesByIds(next, drag.keyIDs, dt, snapToGrid);
        setDragHud(
          `Move ${dt >= 0 ? "+" : ""}${dt.toFixed(2)}s${snapped.snappedToKey !== null ? " 🧲" : ""}`,
        );
      }
      anim.replaceActiveClipLive(next);
    } else if (drag.mode === "stretchKeys") {
      if (!drag.didMove && Math.abs(x - drag.anchorX) < 2) return;
      if (!drag.didMove) {
        anim.pushUndoSnapshot(drag.baseClip);
        drag.didMove = true;
      }
      const rawT = xToTime(x);
      const snapped = snapTimeToTargets(rawT, drag.baseClip, drag.keyIDs, e.metaKey || e.ctrlKey, true);
      setSnapGuideTime(snapped.snappedToKey);
      const curT = snapped.time;
      const newSpan = drag.stretchIsLeft
        ? Math.max(0.05, drag.stretchAnchorTime - curT)
        : Math.max(0.05, curT - drag.stretchAnchorTime);
      const scale = newSpan / Math.max(0.05, drag.stretchStartSpan);
      const next = cloneClip(drag.baseClip);
      stretchKeyframesByIds(
        next,
        drag.keyIDs,
        drag.stretchAnchorTime,
        scale,
        snapEnabled && !(e.metaKey || e.ctrlKey),
      );
      anim.replaceActiveClipLive(next);
      setDragHud(`Stretch ${Math.round(scale * 100)}%`);
    } else if (drag.mode === "marquee") {
      drawDopeSheet();
    }
  };

  const handleDopePointerUp = (e: React.PointerEvent<HTMLCanvasElement>) => {
    if (e.currentTarget.hasPointerCapture(e.pointerId)) {
      e.currentTarget.releasePointerCapture(e.pointerId);
    }
    const drag = dragRef.current;
    dragRef.current = null;
    setDragHud("");
    setSnapGuideTime(null);
    if (!drag) return;

    if (drag.mode === "marquee") {
      const mw = Math.abs(drag.curX - drag.startX);
      const mh = Math.abs(drag.curY - drag.startY);
      if (mw > 4 || mh > 4) {
        const tMin = xToTime(Math.min(drag.startX, drag.curX));
        const tMax = xToTime(Math.max(drag.startX, drag.curX));
        const rStart = Math.max(0, Math.floor(Math.min(drag.startY, drag.curY) / ROW_HEIGHT));
        const rEnd = Math.min(
          rows.length - 1,
          Math.floor(Math.max(drag.startY, drag.curY) / ROW_HEIGHT),
        );
        const found = e.shiftKey ? new Set(anim.selectedKeyframeIDs) : new Set<string>();
        for (let r = rStart; r <= rEnd; r++) {
          for (const ch of rows[r].channelIDs) {
            for (const k of anim.activeClip.scalarTracks[ch] ?? []) {
              if (k.time >= tMin && k.time <= tMax) found.add(k.id);
            }
            for (const k of anim.activeClip.discreteTracks[ch] ?? []) {
              if (k.time >= tMin && k.time <= tMax) found.add(k.id);
            }
          }
        }
        anim.setSelectedKeyframeIDs(found);
      } else {
        // Plain click on empty lane: deselect & move playhead (with magnetic snap!)
        anim.setSelectedKeyframeIDs(new Set());
        anim.setIsPlaying(false);
        anim.setSourceMode("timeline");
        const snapped = snapTimeToTargets(
          xToTime(drag.curX),
          anim.activeClip,
          undefined,
          e.metaKey || e.ctrlKey,
          false,
        );
        anim.setPlayheadTime(Math.min(anim.activeClip.duration, snapped.time));
      }
      drawDopeSheet();
    }
  };

  // Toggle Armed / Mute / Solo on a limb group
  const toggleGroupFlag = (group: AnimationGroupID, field: "armedGroups" | "mutedGroups" | "soloGroups") => {
    anim.mutateActiveClip((clip) => {
      if (field === "armedGroups") {
        const set = getArmedGroupSet(clip);
        if (set.has(group)) set.delete(group);
        else set.add(group);
        clip.armedGroups = [...set];
      } else {
        const set = new Set((clip[field] ?? []) as AnimationGroupID[]);
        if (set.has(group)) set.delete(group);
        else set.add(group);
        clip[field] = set.size > 0 ? [...set] : undefined;
      }
    }, false);
  };

  const armedSet = getArmedGroupSet(anim.activeClip);
  const mutedSet = new Set(anim.activeClip.mutedGroups ?? []);
  const soloSet = new Set(anim.activeClip.soloGroups ?? []);
  const selCount = anim.selectedKeyframeIDs.size;
  const totalKeys = getTotalKeyframeCount(anim.activeClip);

  const statusDotColor = anim.isRecording
    ? "bg-red-500 animate-pulse"
    : anim.sourceMode === "live"
      ? "bg-emerald-400"
      : anim.sourceMode === "overdub"
        ? "bg-amber-400"
        : "bg-violet-400";
  const statusLabel = anim.isRecording
    ? "RECORDING"
    : anim.recordCountdown > 0
      ? `REC IN ${anim.recordCountdown}s`
      : anim.isPlaying
        ? "PLAYING"
        : anim.sourceMode === "live"
          ? "LIVE"
          : anim.sourceMode === "overdub"
            ? "OVERDUB"
            : "TIMELINE";

  const handleImportAnim = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = "";
    if (!file) return;
    try {
      await anim.importClipFromFile(file);
      flash(`Loaded ${file.name}`);
    } catch (err) {
      alert(`Could not import animation clip: ${(err as Error).message}`);
    }
  };

  return (
    <div
      className={`relative flex h-full w-full flex-col overflow-hidden rounded-xl border bg-[#0f1119] text-xs ${
        anim.isRecording ? "border-red-500/80" : "border-violet-500/30"
      }`}
    >
      <input
        ref={importAnimRef}
        type="file"
        accept=".json,.puppetanim.json"
        onChange={handleImportAnim}
        className="hidden"
      />

      {/* Single Compact Zero-Shift Header Bar */}
      <div className="flex shrink-0 flex-wrap items-center gap-1.5 border-b border-white/10 bg-[#141724] px-2.5 py-1.5">
        {/* Flat status readout (clearly non-button!) */}
        <span className="inline-flex w-[86px] items-center gap-1.5 font-mono text-[10px] font-bold tracking-wide text-slate-300">
          <span className={`h-2 w-2 shrink-0 rounded-full ${statusDotColor}`} />
          <span className="truncate">{statusLabel}</span>
        </span>

        {/* Source Switcher (Live / Timeline / Overdub) */}
        <div className="flex items-center rounded-md bg-black/40 p-0.5 text-[10px]">
          {(["live", "timeline", "overdub"] as TimelineSourceMode[]).map((m) => {
            const active = anim.sourceMode === m;
            const activeCls =
              m === "timeline"
                ? "bg-violet-500 text-white font-semibold"
                : m === "overdub"
                  ? "bg-amber-500 text-black font-semibold"
                  : "bg-slate-600 text-white font-semibold";
            return (
              <button
                key={m}
                type="button"
                onClick={() => {
                  if (anim.isRecording) anim.stopRecordingAndSimplify();
                  anim.setSourceMode(m);
                  if (m === "timeline") anim.setStageEditMode("animate");
                  else if (m === "live") anim.setIsPlaying(false);
                }}
                className={`rounded px-2 py-0.5 capitalize transition ${
                  active ? activeCls : "text-slate-400 hover:text-white"
                }`}
              >
                {m}
              </button>
            );
          })}
        </div>

        <div className="h-4 w-px bg-white/10" />

        {/* Transport Controls (Animation = Violet) */}
        <div className="flex items-center gap-0.5">
          <button
            type="button"
            onClick={anim.jumpToStart}
            className="rounded p-1 text-slate-300 hover:bg-white/10"
            title="Jump to Start (⌘/Ctrl+←)"
          >
            <SkipBack className="h-3.5 w-3.5" />
          </button>
          <button
            type="button"
            onClick={() => anim.jumpToAdjacentKeyframe(false)}
            className="rounded p-1 text-slate-300 hover:bg-white/10"
            title="Previous Keyframe (Shift+←)"
          >
            <ChevronFirst className="h-3.5 w-3.5" />
          </button>
          <button
            type="button"
            onClick={togglePlayPause}
            className="inline-flex items-center justify-center rounded-md bg-violet-600 px-2.5 py-1 text-white hover:bg-violet-500"
            title="Play / Pause (Space)"
          >
            {anim.isPlaying ? <Pause className="h-3.5 w-3.5" /> : <Play className="h-3.5 w-3.5" />}
          </button>
          <button
            type="button"
            onClick={() => anim.jumpToAdjacentKeyframe(true)}
            className="rounded p-1 text-slate-300 hover:bg-white/10"
            title="Next Keyframe (Shift+→)"
          >
            <ChevronLast className="h-3.5 w-3.5" />
          </button>
          <button
            type="button"
            onClick={() =>
              anim.mutateActiveClip((c) => {
                c.loop = !c.loop;
              }, false)
            }
            className={`rounded p-1 transition ${
              anim.activeClip.loop
                ? "bg-violet-500/25 text-violet-300"
                : "text-slate-400 hover:bg-white/10"
            }`}
            title="Loop Playback"
          >
            <Repeat className="h-3.5 w-3.5" />
          </button>
        </div>

        {/* Record & Countdown Record (Red strictly for Record!) */}
        <div className="flex items-center gap-1">
          <button
            type="button"
            onClick={() => {
              if (anim.isRecording) {
                const n = anim.stopRecordingAndSimplify();
                flash(`Recorded & simplified (${n} keys)`);
              } else {
                startRec(anim.sourceMode === "overdub");
              }
            }}
            className={`inline-flex w-[60px] items-center justify-center gap-1 rounded-md px-2 py-1 text-[11px] font-bold transition ${
              anim.isRecording
                ? "bg-red-600 text-white hover:bg-red-500"
                : "border border-red-500/50 bg-red-500/15 text-red-400 hover:bg-red-500/25"
            }`}
            title="Record armed limbs from camera/video"
          >
            <Circle className={`h-2.5 w-2.5 ${anim.isRecording ? "fill-white" : "fill-red-500"}`} />
            {anim.isRecording ? "Stop" : "Rec"}
          </button>
          <button
            type="button"
            disabled={anim.isRecording}
            onClick={startCountdownRec}
            className={`rounded-md px-2 py-1 font-mono text-[10px] font-semibold transition disabled:opacity-40 ${
              anim.recordCountdown > 0
                ? "bg-red-600 text-white"
                : "bg-violet-500/20 text-violet-200 hover:bg-violet-500/30"
            }`}
            title={`${Math.max(5, poseCountdownSeconds)}-second countdown before recording`}
          >
            {anim.recordCountdown > 0
              ? `${anim.recordCountdown}s`
              : `${Math.max(5, poseCountdownSeconds)}s Rec`}
          </button>
        </div>

        {/* Fixed-width Timecode Readout (non-interactive flat mono) */}
        <span className="w-[98px] text-center font-mono text-[10px] text-violet-200/90">
          {timecodeText}
        </span>

        <div className="h-4 w-px bg-white/10" />

        {/* Keyframe Controls (Violet = Animation, Red = Delete) */}
        <button
          type="button"
          onClick={() => anim.setAutoKeyEnabled(!anim.autoKeyEnabled)}
          className={`inline-flex items-center gap-1 rounded-md px-2 py-1 text-[10px] font-semibold transition ${
            anim.autoKeyEnabled
              ? "bg-violet-500/25 text-violet-200"
              : "bg-white/5 text-slate-400 hover:bg-white/10"
          }`}
          title={`Auto-Key: ${anim.autoKeyEnabled ? "ON" : "OFF"}`}
        >
          <Diamond className="h-3 w-3" />
          Auto
        </button>

        <button
          type="button"
          onClick={stampSelectedTrack}
          className="inline-flex items-center gap-1 rounded-md bg-violet-500/25 px-2 py-1 text-[10px] font-semibold text-violet-200 hover:bg-violet-500/35"
          title="Insert Keyframe at Playhead (K)"
        >
          <Plus className="h-3 w-3" />
          Key
        </button>

        <button
          type="button"
          disabled={selCount === 0}
          onClick={() => {
            const count = anim.deleteSelectedKeyframes();
            flash(`Deleted ${count} key(s)`);
          }}
          className={`inline-flex items-center gap-1 rounded-md px-2 py-1 text-[10px] font-semibold transition disabled:opacity-35 ${
            selCount > 0
              ? "bg-red-500/25 text-red-300 hover:bg-red-500/35"
              : "bg-white/5 text-slate-400"
          }`}
          title="Delete Selected Keyframes (Backspace / Delete)"
        >
          <Trash2 className="h-3 w-3" />
          {selCount > 0 ? `Delete (${selCount})` : "Delete"}
        </button>

        {/* Easing & Keyframe Actions Menu */}
        <div className="relative">
          <button
            type="button"
            onClick={() => {
              setShowEaseMenu((v) => !v);
              setShowSimplify(false);
              setShowOptions(false);
            }}
            className="inline-flex items-center gap-1 rounded-md bg-white/8 px-2 py-1 text-[10px] font-medium text-slate-200 hover:bg-white/15"
          >
            Ease
            <ChevronDown className="h-3 w-3" />
          </button>
          {showEaseMenu && (
            <div className="absolute left-0 top-full z-50 mt-1 w-48 rounded-lg border border-white/15 bg-[#181c2a] p-1.5 shadow-2xl">
              {(["easeInOut", "easeIn", "easeOut", "linear", "hold"] as EasingPreset[]).map(
                (preset) => (
                  <button
                    key={preset}
                    type="button"
                    disabled={selCount === 0}
                    onClick={() => {
                      anim.mutateActiveClip(
                        (c) => setEasingByIds(c, anim.selectedKeyframeIDs, preset),
                        true,
                      );
                      setShowEaseMenu(false);
                      flash(`Easing → ${preset}`);
                    }}
                    className="block w-full rounded px-2 py-1 text-left text-[11px] text-slate-200 hover:bg-violet-500/25 disabled:opacity-40"
                  >
                    Easing: {preset}
                  </button>
                ),
              )}
              <div className="my-1 h-px bg-white/10" />
              <button
                type="button"
                disabled={selCount === 0}
                onClick={() => {
                  anim.mutateActiveClip(
                    (c) => smoothKeyframesByIds(c, anim.selectedKeyframeIDs),
                    true,
                  );
                  setShowEaseMenu(false);
                  flash(`Smoothed ${selCount} key(s)`);
                }}
                className="block w-full rounded px-2 py-1 text-left text-[11px] text-slate-200 hover:bg-white/10 disabled:opacity-40"
              >
                Smooth Selected Glitch Key(s)
              </button>
              <button
                type="button"
                disabled={selCount === 0}
                onClick={() => {
                  anim.mutateActiveClip((c) => {
                    const newIDs = duplicateKeyframesByIds(c, anim.selectedKeyframeIDs, 0.25, true);
                    anim.setSelectedKeyframeIDs(newIDs);
                  }, true);
                  setShowEaseMenu(false);
                }}
                className="block w-full rounded px-2 py-1 text-left text-[11px] text-slate-200 hover:bg-white/10 disabled:opacity-40"
              >
                Duplicate Selected (+0.25s)
              </button>
              <div className="my-1 h-px bg-white/10" />
              <button
                type="button"
                onClick={() => {
                  const n = anim.makeActiveClipSeamlessLoop();
                  setShowEaseMenu(false);
                  flash(
                    n > 0
                      ? `Sealed seamless loop (${n} tracks matched start → end)`
                      : "No keyframes to loop",
                  );
                }}
                className="block w-full rounded px-2 py-1 text-left text-[11px] font-semibold text-violet-200 hover:bg-violet-500/25"
              >
                Make Seamless Loop (Start → End)
              </button>
              <button
                type="button"
                onClick={() => {
                  const res = anim.trimActiveClipToKeyframes(true);
                  setShowEaseMenu(false);
                  flash(
                    res.trimmed
                      ? `Trimmed clip to ${res.newDuration.toFixed(2)}s`
                      : "No keyframes to trim",
                  );
                }}
                className="block w-full rounded px-2 py-1 text-left text-[11px] text-slate-200 hover:bg-white/10"
              >
                Trim Clip to Active Keyframes
              </button>
            </div>
          )}
        </div>

        {/* Safe Current-Clip Keyframe Simplifier & De-Glitch Popover */}
        <div className="relative">
          <button
            type="button"
            onClick={() => {
              const opening = !showSimplify;
              setShowSimplify(opening);
              setShowEaseMenu(false);
              setShowOptions(false);
              if (opening) {
                anim.beginSimplifySession();
                setSimplifySelectedOnly(selCount >= 3);
              } else {
                anim.endSimplifySession();
              }
            }}
            className={`inline-flex items-center gap-1 rounded-md px-2 py-1 text-[10px] font-semibold transition ${
              showSimplify
                ? "bg-violet-500 text-white"
                : "bg-violet-500/20 text-violet-200 hover:bg-violet-500/30"
            }`}
            title="Reduce dense keyframes on the current timeline (preserves all manual edits)"
          >
            <Sparkles className="h-3 w-3" />
            Simplify
          </button>
          {showSimplify && (
            <div className="absolute left-0 top-full z-50 mt-1 w-80 space-y-2.5 rounded-xl border border-white/15 bg-[#181c2a] p-3 shadow-2xl">
              <div className="flex items-center justify-between">
                <span className="font-semibold text-violet-200">Keyframe Simplifier</span>
                <span className="font-mono text-[10px] text-slate-300">
                  {anim.simplifyBaselineKeyCount !== null &&
                  anim.simplifyBaselineKeyCount !== totalKeys
                    ? `${anim.simplifyBaselineKeyCount} → ${totalKeys} keys`
                    : `${totalKeys} keys`}
                </span>
              </div>

              {/* Scope indicator + Selected Only toggle when user has keyframes selected */}
              <div className="flex items-center justify-between rounded-lg border border-white/10 bg-black/30 px-2 py-1.5 text-[10px]">
                <span className="text-slate-300">
                  {simplifySelectedOnly && selCount >= 3
                    ? `Selected Only (${selCount} keys)`
                    : anim.hasRawTake
                      ? "Fresh Take (unmodified)"
                      : "Current Timeline Keys"}
                </span>
                {selCount >= 3 && (
                  <label className="inline-flex cursor-pointer items-center gap-1 text-violet-300">
                    <input
                      type="checkbox"
                      checked={simplifySelectedOnly}
                      onChange={(e) => {
                        setSimplifySelectedOnly(e.target.checked);
                        anim.applySimplify(
                          anim.simplifyStrength,
                          anim.simplifyPreset,
                          e.target.checked,
                        );
                      }}
                      className="accent-violet-400"
                    />
                    Selection only
                  </label>
                )}
              </div>

              <div className="grid grid-cols-5 gap-1 text-[9.5px]">
                {(["extremes", "minimal", "balanced", "detailed", "raw"] as SimplifyPreset[]).map(
                  (p) => {
                    const label =
                      p === "raw"
                        ? anim.hasRawTake
                          ? "Raw"
                          : "Orig"
                        : p === "extremes"
                          ? "Extremes"
                          : p;
                    return (
                      <button
                        key={p}
                        type="button"
                        disabled={totalKeys === 0 && !anim.hasRawTake}
                        onClick={() =>
                          anim.applySimplify(
                            simplifyStrengthForPreset(p),
                            p,
                            simplifySelectedOnly && selCount >= 3,
                          )
                        }
                        className={`rounded py-1 capitalize transition disabled:opacity-40 ${
                          anim.simplifyPreset === p
                            ? "bg-violet-500 font-semibold text-white"
                            : "bg-white/8 text-slate-300 hover:bg-white/15"
                        }`}
                      >
                        {label}
                      </button>
                    );
                  },
                )}
              </div>
              <div className="space-y-1">
                <div className="flex justify-between text-[10px] text-slate-300">
                  <span>Extremes Reduction Strength</span>
                  <span className="font-mono">{anim.simplifyStrength.toFixed(2)}×</span>
                </div>
                <input
                  type="range"
                  min={0}
                  max={6}
                  step={0.1}
                  disabled={totalKeys === 0 && !anim.hasRawTake}
                  value={anim.simplifyStrength}
                  onChange={(e) =>
                    anim.applySimplify(
                      parseFloat(e.target.value),
                      undefined,
                      simplifySelectedOnly && selCount >= 3,
                    )
                  }
                  className="w-full accent-violet-400 disabled:opacity-40"
                />
                <p className="text-[9.5px] leading-snug text-slate-400">
                  Keeps motion extremes &amp; holds while letting cubic ease-in-out generate smooth inbetweens. Preserves manual edits — press ⌘Z to undo.
                </p>
              </div>
              <div className="flex gap-1.5">
                <button
                  type="button"
                  onClick={() => {
                    const removed = anim.deglitchActiveClip(1.0);
                    flash(removed > 0 ? `Scrubbed ${removed} glitch keys` : "No spikes detected");
                  }}
                  className="flex-1 rounded-md bg-violet-600 py-1.5 text-[11px] font-semibold text-white hover:bg-violet-500"
                >
                  De-Glitch Spikes
                </button>
                <button
                  type="button"
                  onClick={() => {
                    setShowSimplify(false);
                    anim.endSimplifySession();
                  }}
                  className="rounded-md bg-white/10 px-3 py-1.5 text-[11px] font-medium text-slate-200 hover:bg-white/15"
                >
                  Done
                </button>
              </div>
            </div>
          )}
        </div>

        {/* Curve Editor Toggle */}
        <button
          type="button"
          onClick={() => anim.setShowCurveEditor(!anim.showCurveEditor)}
          className={`inline-flex items-center gap-1 rounded-md px-2 py-1 text-[10px] font-semibold transition ${
            anim.showCurveEditor
              ? "bg-violet-600 text-white"
              : "bg-white/8 text-slate-300 hover:bg-white/15"
          }`}
          title="Toggle Cubic Bézier Curve Editor"
        >
          <Activity className="h-3 w-3" />
          Curves
        </button>

        {/* Magnetic Keyframe Snap Toggle */}
        <button
          type="button"
          onClick={() => setSnapEnabled((s) => !s)}
          className={`inline-flex items-center gap-1 rounded-md px-2 py-1 text-[10px] font-semibold transition ${
            snapEnabled
              ? "bg-violet-500/25 text-violet-200 ring-1 ring-violet-400/35"
              : "bg-white/5 text-slate-400 hover:bg-white/10"
          }`}
          title="Magnetic Snap to Keyframes & Frame Grid (hold ⌘/Ctrl while dragging to bypass)"
        >
          <Magnet className="h-3 w-3" />
          Snap
        </button>

        {/* Trim Empty Space to Active Keyframes */}
        <button
          type="button"
          onClick={() => {
            const res = anim.trimActiveClipToKeyframes(true);
            flash(
              res.trimmed
                ? `Trimmed clip to ${res.newDuration.toFixed(2)}s`
                : "No keyframes to trim",
            );
          }}
          className="inline-flex items-center gap-1 rounded-md bg-white/8 px-2 py-1 text-[10px] font-medium text-slate-200 hover:bg-violet-500/25 hover:text-violet-100"
          title="Trim empty lead/tail space to active keyframes (or drag the violet end-of-clip line directly!)"
        >
          <Scissors className="h-3 w-3" />
          Trim
        </button>

        {/* Visible Timeline Zoom Controls (also works via Trackpad Pinch, Alt+Scroll, or Shift+Scroll!) */}
        <div
          className="inline-flex items-center rounded-md border border-white/10 bg-black/35"
          title="Timeline Zoom · Trackpad Pinch, Option/Alt+Scroll, or Shift+Scroll anywhere on timeline"
        >
          <button
            type="button"
            onClick={() => setPixelsPerSecond((z) => Math.max(30, Math.round(z * 0.8)))}
            className="px-1.5 py-1 text-slate-300 hover:text-white"
            title="Zoom Out Timeline"
          >
            <ZoomOut className="h-3 w-3" />
          </button>
          <button
            type="button"
            onClick={fitTimelineToClip}
            className="inline-flex items-center gap-0.5 px-1.5 py-0.5 font-mono text-[9.5px] text-slate-200 hover:text-violet-300"
            title="Fit full clip duration to timeline width"
          >
            <Maximize2 className="h-2.5 w-2.5 opacity-75" />
            Fit
          </button>
          <button
            type="button"
            onClick={() => setPixelsPerSecond((z) => Math.min(420, Math.round(z * 1.25)))}
            className="px-1.5 py-1 text-slate-300 hover:text-white"
            title="Zoom In Timeline"
          >
            <ZoomIn className="h-3 w-3" />
          </button>
        </div>

        {/* Right Side: Clip Selector + .puppetanim.json Import/Export (File Ops = Emerald) + Options */}
        <div className="ml-auto flex items-center gap-1.5">
          {statusFlash && (
            <span className="font-mono text-[10px] text-violet-300">{statusFlash}</span>
          )}

          <select
            value={anim.activeClipID}
            onChange={(e) => anim.selectClip(e.target.value)}
            className="h-6 max-w-[120px] rounded-md border border-white/10 bg-black/40 px-1.5 text-[10px] text-slate-200 outline-none"
            title="Select Animation Clip"
          >
            {anim.clips.map((c) => (
              <option key={c.id} value={c.id} className="bg-[#161a24] text-white">
                {c.name}
              </option>
            ))}
          </select>

          <button
            type="button"
            onClick={anim.addNewClip}
            className="rounded-md bg-emerald-500/20 px-1.5 py-1 text-[10px] font-semibold text-emerald-300 hover:bg-emerald-500/30"
            title="New Take / Clip"
          >
            + Take
          </button>

          <button
            type="button"
            onClick={() => importAnimRef.current?.click()}
            className="rounded-md bg-emerald-500/15 p-1 text-emerald-300 hover:bg-emerald-500/25"
            title="Import .puppetanim.json Clip"
          >
            <Upload className="h-3.5 w-3.5" />
          </button>

          <button
            type="button"
            onClick={anim.exportActiveClipJson}
            className="rounded-md bg-emerald-500/15 p-1 text-emerald-300 hover:bg-emerald-500/25"
            title="Export .puppetanim.json Clip"
          >
            <Download className="h-3.5 w-3.5" />
          </button>

          {/* Options Popover */}
          <div className="relative">
            <button
              type="button"
              onClick={() => {
                setShowOptions((v) => !v);
                setShowEaseMenu(false);
                setShowSimplify(false);
              }}
              className="rounded-md bg-white/8 p-1 text-slate-300 hover:bg-white/15"
              title="Timeline Options (Idle, Auto-Blink, Onion Skin, Zoom, Duration)"
            >
              <Settings className="h-3.5 w-3.5" />
            </button>
            {showOptions && (
              <div className="absolute right-0 top-full z-50 mt-1 w-60 space-y-2 rounded-xl border border-white/15 bg-[#181c2a] p-3 text-[11px] shadow-2xl">
                <label className="flex cursor-pointer items-center justify-between">
                  <span>Onion Skin (Paused)</span>
                  <input
                    type="checkbox"
                    checked={anim.onionSkinEnabled}
                    onChange={(e) => anim.setOnionSkinEnabled(e.target.checked)}
                    className="accent-violet-400"
                  />
                </label>
                <label className="flex cursor-pointer items-center justify-between">
                  <span>Idle Motion on Playback</span>
                  <input
                    type="checkbox"
                    checked={Boolean(anim.activeClip.applyIdleMotionDuringPlayback)}
                    onChange={(e) =>
                      anim.mutateActiveClip((c) => {
                        c.applyIdleMotionDuringPlayback = e.target.checked;
                      }, false)
                    }
                    className="accent-violet-400"
                  />
                </label>
                <label className="flex cursor-pointer items-center justify-between">
                  <span>Auto-Blink on Playback</span>
                  <input
                    type="checkbox"
                    checked={Boolean(anim.activeClip.applyAutoBlinkDuringPlayback)}
                    onChange={(e) =>
                      anim.mutateActiveClip((c) => {
                        c.applyAutoBlinkDuringPlayback = e.target.checked;
                      }, false)
                    }
                    className="accent-violet-400"
                  />
                </label>
                <div className="space-y-1 border-t border-white/10 pt-2">
                  <div className="flex justify-between text-[10px] text-slate-300">
                    <span>Zoom</span>
                    <span className="font-mono">{Math.round(pixelsPerSecond)} px/s</span>
                  </div>
                  <input
                    type="range"
                    min={30}
                    max={420}
                    step={5}
                    value={pixelsPerSecond}
                    onChange={(e) => setPixelsPerSecond(Number(e.target.value))}
                    className="w-full accent-violet-400"
                  />
                </div>
                <div className="flex items-center justify-between gap-2 border-t border-white/10 pt-2">
                  <span>Duration (s)</span>
                  <input
                    type="number"
                    min={1}
                    max={300}
                    step={0.5}
                    value={anim.activeClip.duration}
                    onChange={(e) => {
                      const val = Math.max(1, Number(e.target.value) || 6);
                      anim.mutateActiveClip((c) => {
                        c.duration = val;
                      }, false);
                    }}
                    className="w-16 rounded border border-white/15 bg-black/40 px-1.5 py-0.5 text-right font-mono text-[11px]"
                  />
                </div>
                <div className="flex gap-1.5 border-t border-white/10 pt-2">
                  <button
                    type="button"
                    onClick={() => {
                      anim.duplicateActiveClip();
                      setShowOptions(false);
                    }}
                    className="flex-1 rounded bg-white/10 py-1 text-[10px] hover:bg-white/15"
                  >
                    Duplicate Clip
                  </button>
                  <button
                    type="button"
                    onClick={() => {
                      anim.deleteActiveClip();
                      setShowOptions(false);
                    }}
                    className="flex-1 rounded bg-red-500/20 py-1 text-[10px] text-red-300 hover:bg-red-500/30"
                  >
                    Clear / Delete
                  </button>
                </div>
              </div>
            )}
          </div>

          {!isDedicatedTab && onClose && (
            <button
              type="button"
              onClick={onClose}
              className="rounded-md bg-white/8 p-1 text-slate-400 hover:bg-white/15 hover:text-white"
              title="Hide Timeline Drawer"
            >
              <X className="h-3.5 w-3.5" />
            </button>
          )}
        </div>
      </div>

      {/* Contextual Quick-Insert Strip for Mouth Visemes, Blinks & Hand Palm/Gestures */}
      {!anim.showCurveEditor &&
        (anim.selectedSubTrackID === "headFace.mouth" ||
          anim.selectedSubTrackID === "headFace.eyes" ||
          anim.selectedSubTrackID === "leftArm.ik" ||
          anim.selectedSubTrackID === "rightArm.ik") && (
          <div className="flex shrink-0 flex-wrap items-center gap-1.5 border-b border-white/10 bg-[#171a2b] px-3 py-1 text-[10px]">
            {anim.selectedSubTrackID === "headFace.mouth" && (
              <>
                <span className="font-semibold text-sky-300">Insert Viseme @ Playhead:</span>
                {[
                  { v: "neutral", l: "M (Neutral)", open: 0 },
                  { v: "ah", l: "Ah (Open)", open: 0.72 },
                  { v: "oh", l: "Oh (Round)", open: 0.55 },
                  { v: "smile", l: "Ee (Smile)", open: 0.28 },
                  { v: "wide", l: "AA (Wide)", open: 0.92 },
                ].map((opt) => (
                  <button
                    key={opt.v}
                    type="button"
                    onClick={() => {
                      const t = anim.playheadTimeRef.current;
                      if (anim.sourceMode === "live") anim.setSourceMode("timeline");
                      anim.mutateActiveClip((clip) => {
                        setDiscreteKeyframe(clip, CH.viseme, t, opt.v, true);
                        setScalarKeyframe(clip, CH.mouthOpen, t, opt.open, "easeInOut", true);
                      }, true);
                      flash(`Viseme ${opt.l} @ ${t.toFixed(2)}s`);
                    }}
                    className="rounded border border-sky-400/35 bg-sky-500/15 px-2 py-0.5 font-mono font-semibold text-sky-100 hover:bg-sky-500/30"
                  >
                    +{opt.l}
                  </button>
                ))}
              </>
            )}

            {anim.selectedSubTrackID === "headFace.eyes" && (
              <>
                <span className="font-semibold text-sky-300">Insert Blink / Wink @ Playhead:</span>
                {[
                  { l: "Blink (Both)", bl: 1, br: 1, pulse: true },
                  { l: "Wink Left", bl: 1, br: 0, pulse: true },
                  { l: "Wink Right", bl: 0, br: 1, pulse: true },
                  { l: "Eyes Open", bl: 0, br: 0, pulse: false },
                ].map((opt) => (
                  <button
                    key={opt.l}
                    type="button"
                    onClick={() => {
                      const t = anim.playheadTimeRef.current;
                      if (anim.sourceMode === "live") anim.setSourceMode("timeline");
                      anim.mutateActiveClip((clip) => {
                        if (opt.pulse) {
                          setScalarKeyframe(clip, CH.blinkL, Math.max(0, t - 0.08), 0, "easeInOut", true);
                          setScalarKeyframe(clip, CH.blinkR, Math.max(0, t - 0.08), 0, "easeInOut", true);
                          setScalarKeyframe(clip, CH.blinkL, t, opt.bl, "easeInOut", true);
                          setScalarKeyframe(clip, CH.blinkR, t, opt.br, "easeInOut", true);
                          setScalarKeyframe(clip, CH.blinkL, t + 0.1, 0, "easeInOut", true);
                          setScalarKeyframe(clip, CH.blinkR, t + 0.1, 0, "easeInOut", true);
                        } else {
                          setScalarKeyframe(clip, CH.blinkL, t, 0, "easeInOut", true);
                          setScalarKeyframe(clip, CH.blinkR, t, 0, "easeInOut", true);
                        }
                      }, true);
                      flash(`${opt.l} @ ${t.toFixed(2)}s`);
                    }}
                    className="rounded border border-sky-400/35 bg-sky-500/15 px-2 py-0.5 font-semibold text-sky-100 hover:bg-sky-500/30"
                  >
                    +{opt.l}
                  </button>
                ))}
              </>
            )}

            {(anim.selectedSubTrackID === "leftArm.ik" ||
              anim.selectedSubTrackID === "rightArm.ik") && (() => {
              const isL = anim.selectedSubTrackID === "leftArm.ik";
              const palmCh = isL ? CH.armLPalmFlip : CH.armRPalmFlip;
              const gestCh = isL ? CH.armLGesture : CH.armRGesture;
              return (
                <>
                  <span className="font-semibold text-emerald-300">
                    {isL ? "L Hand" : "R Hand"} @ Playhead:
                  </span>
                  {(["palm", "back"] as const).map((side) => (
                    <button
                      key={side}
                      type="button"
                      onClick={() => {
                        const t = anim.playheadTimeRef.current;
                        if (anim.sourceMode === "live") anim.setSourceMode("timeline");
                        anim.mutateActiveClip((clip) => {
                          setDiscreteKeyframe(clip, palmCh, t, side, true);
                        }, true);
                        flash(`${isL ? "L" : "R"} Hand → ${side}`);
                      }}
                      className="rounded border border-emerald-400/35 bg-emerald-500/15 px-2 py-0.5 font-mono font-semibold capitalize text-emerald-100 hover:bg-emerald-500/30"
                    >
                      +{side}
                    </button>
                  ))}
                  <span className="ml-1 text-slate-400">Gesture:</span>
                  {["open", "point", "fist", "peace", "thumbsUp"].map((g) => (
                    <button
                      key={g}
                      type="button"
                      onClick={() => {
                        const t = anim.playheadTimeRef.current;
                        if (anim.sourceMode === "live") anim.setSourceMode("timeline");
                        anim.mutateActiveClip((clip) => {
                          setDiscreteKeyframe(clip, gestCh, t, g, true);
                        }, true);
                        flash(`${isL ? "L" : "R"} Gesture: ${g}`);
                      }}
                      className="rounded border border-violet-400/30 bg-violet-500/15 px-1.5 py-0.5 font-mono capitalize text-violet-100 hover:bg-violet-500/30"
                    >
                      +{g}
                    </button>
                  ))}
                </>
              );
            })()}
          </div>
        )}

      {/* Main Body: Curves View OR Unified Row-Locked Tree + Dope Sheet */}
      <div ref={timelineBodyRef} className="flex min-h-0 flex-1 flex-col overflow-hidden">
      {anim.showCurveEditor ? (
        <div className="flex min-h-0 flex-1 overflow-hidden">
          {/* Left Tree */}
          <div
            style={{ width: TREE_WIDTH }}
            className="shrink-0 overflow-y-auto border-r border-white/10 bg-[#121520]"
          >
            {rows
              .filter((r) => !r.isChannelRow)
              .map((row) => {
              const isExpanded = anim.expandedGroups.has(row.group);
              const isSelSub = !row.isGroupHeader && anim.selectedSubTrackID === row.subTrack?.id;
              return (
                <div
                  key={row.id}
                  style={{ height: ROW_HEIGHT }}
                  onClick={() => {
                    if (row.isGroupHeader) {
                      anim.toggleGroupExpanded(row.group);
                      const first = SUBTRACKS_BY_GROUP[row.group][0];
                      if (first) anim.setSelectedSubTrackID(first.id);
                    } else if (row.subTrack) {
                      anim.setSelectedSubTrackID(row.subTrack.id);
                    }
                  }}
                  className={`flex cursor-pointer items-center gap-1.5 border-b border-white/5 px-2 text-[10.5px] ${
                    row.isGroupHeader
                      ? "bg-white/5 font-bold text-white"
                      : isSelSub
                        ? "bg-violet-500/20 text-violet-200"
                        : "text-slate-300 hover:bg-white/5"
                  }`}
                >
                  {row.isGroupHeader ? (
                    <>
                      {isExpanded ? (
                        <ChevronDown className="h-3 w-3 text-slate-400" />
                      ) : (
                        <ChevronRight className="h-3 w-3 text-slate-400" />
                      )}
                      <span
                        className="h-2 w-2 rounded-full"
                        style={{ backgroundColor: row.groupAccent }}
                      />
                      <span className="truncate">{row.title}</span>
                    </>
                  ) : (
                    <>
                      <span className="w-3" />
                      <span
                        className="h-1.5 w-1.5 rounded-full"
                        style={{ backgroundColor: row.groupAccent }}
                      />
                      <span className="truncate">{row.title}</span>
                    </>
                  )}
                </div>
              );
            })}
          </div>
          <div className="min-w-0 flex-1">
            <AnimationCurveEditor
              anim={anim}
              pixelsPerSecond={pixelsPerSecond}
              scrollOffsetX={scrollOffsetX}
            />
          </div>
        </div>
      ) : (
        <div className="flex min-h-0 flex-1 flex-col overflow-hidden">
          {/* Fixed Ruler Header Row */}
          <div className="flex shrink-0 border-b border-white/10" style={{ height: RULER_HEIGHT }}>
            <div
              style={{ width: TREE_WIDTH }}
              className="flex shrink-0 items-center justify-between border-r border-white/10 bg-black/40 px-2.5 text-[9.5px] font-bold tracking-wider text-slate-400"
            >
              <span>LIMBS &amp; PARTS</span>
              <button
                type="button"
                onClick={anim.toggleAllGroupsExpanded}
                className="rounded p-0.5 text-slate-400 hover:bg-white/10 hover:text-white"
                title="Expand / Collapse All Groups"
              >
                <Layers className="h-3 w-3" />
              </button>
            </div>

            <div
              ref={laneWrapRef}
              className="relative min-w-0 flex-1 cursor-ew-resize overflow-hidden select-none"
              title="Click/drag to scrub playhead (snaps to keys) · Drag violet end-bar to resize clip length"
              onPointerDown={(e) => {
                e.currentTarget.setPointerCapture(e.pointerId);
                const rect = e.currentTarget.getBoundingClientRect();
                const x = e.clientX - rect.left;
                const outX = timeToX(anim.activeClip.duration);
                if (Math.abs(x - outX) <= 8) {
                  rulerDraggingRef.current = "duration";
                  rulerDurationBaseRef.current = cloneClip(anim.activeClip);
                  rulerDurationDidMoveRef.current = false;
                  return;
                }
                rulerDraggingRef.current = "scrub";
                anim.setIsPlaying(false);
                anim.setSourceMode("timeline");
                const snapped = snapTimeToTargets(
                  xToTime(x),
                  anim.activeClip,
                  undefined,
                  e.metaKey || e.ctrlKey,
                  false,
                );
                setSnapGuideTime(snapped.snappedToKey);
                anim.setPlayheadTime(Math.min(anim.activeClip.duration, snapped.time));
              }}
              onPointerMove={(e) => {
                if (!rulerDraggingRef.current) return;
                const rect = e.currentTarget.getBoundingClientRect();
                const x = e.clientX - rect.left;
                if (rulerDraggingRef.current === "duration" && rulerDurationBaseRef.current) {
                  if (!rulerDurationDidMoveRef.current) {
                    anim.pushUndoSnapshot(rulerDurationBaseRef.current);
                    rulerDurationDidMoveRef.current = true;
                  }
                  const snapped = snapTimeToTargets(
                    Math.max(0.5, xToTime(x)),
                    rulerDurationBaseRef.current,
                    undefined,
                    e.metaKey || e.ctrlKey,
                    true,
                  );
                  const newDur = Math.max(0.5, Math.round(snapped.time * 100) / 100);
                  setSnapGuideTime(snapped.snappedToKey);
                  const next = cloneClip(rulerDurationBaseRef.current);
                  next.duration = newDur;
                  if (next.loopOut !== undefined && next.loopOut > newDur) next.loopOut = newDur;
                  anim.replaceActiveClipLive(next);
                  setDragHud(`Clip Length: ${newDur.toFixed(2)}s`);
                  return;
                }
                const snapped = snapTimeToTargets(
                  xToTime(x),
                  anim.activeClip,
                  undefined,
                  e.metaKey || e.ctrlKey,
                  false,
                );
                setSnapGuideTime(snapped.snappedToKey);
                anim.setPlayheadTime(Math.min(anim.activeClip.duration, snapped.time));
              }}
              onPointerUp={(e) => {
                rulerDraggingRef.current = null;
                rulerDurationBaseRef.current = null;
                setSnapGuideTime(null);
                setDragHud("");
                if (e.currentTarget.hasPointerCapture(e.pointerId)) {
                  e.currentTarget.releasePointerCapture(e.pointerId);
                }
              }}
            >
              <canvas ref={rulerCanvasRef} className="block h-full w-full" />
              {/* Isolated 60fps Playhead Cap */}
              <div
                ref={playheadCapRef}
                className="pointer-events-none absolute left-0 top-0 h-full w-[11px]"
                style={{ willChange: "transform" }}
              >
                <svg width="11" height={RULER_HEIGHT} viewBox={`0 0 11 ${RULER_HEIGHT}`}>
                  <polygon
                    points={`0,2 11,2 11,12 5.5,${RULER_HEIGHT} 0,12`}
                    fill={anim.isRecording ? "#ef4444" : "#a78bfa"}
                  />
                </svg>
              </div>
            </div>
          </div>

          {/* ONE Unified Vertical Scroll Container: 1:1 Pixel-Locked Tree + Dope Sheet */}
          <div className="min-h-0 flex-1 overflow-y-auto overflow-x-hidden">
            <div className="flex" style={{ minHeight: totalRowsHeight }}>
              {/* Left Collapsible Limb Tree */}
              <div
                style={{ width: TREE_WIDTH, minHeight: totalRowsHeight }}
                className="shrink-0 border-r border-white/10 bg-[#121520]"
              >
                {rows.map((row, idx) => {
                  const isExpanded = anim.expandedGroups.has(row.group);
                  const isSelSub = !row.isGroupHeader && anim.selectedSubTrackID === row.subTrack?.id;
                  const armed = armedSet.has(row.group);
                  const muted = mutedSet.has(row.group);
                  const solo = soloSet.has(row.group);

                  return (
                    <div
                      key={row.id}
                      style={{ height: ROW_HEIGHT }}
                      onClick={() => {
                        if (row.isGroupHeader) {
                          anim.toggleGroupExpanded(row.group);
                          const first = SUBTRACKS_BY_GROUP[row.group][0];
                          if (first) anim.setSelectedSubTrackID(first.id);
                        } else if (row.subTrack) {
                          anim.setSelectedSubTrackID(row.subTrack.id);
                          if (row.subTrack.associatedSlot) {
                            store.setSelectedSlot(row.subTrack.associatedSlot);
                            store.setShowStageTransformBox(true);
                          }
                        }
                      }}
                      className={`flex cursor-pointer items-center gap-1 border-b border-white/5 px-2 ${
                        row.isGroupHeader
                          ? "bg-white/[0.045]"
                          : isSelSub
                            ? "bg-violet-500/20"
                            : idx % 2 === 1
                              ? "bg-white/[0.015]"
                              : ""
                      }`}
                    >
                      {row.isGroupHeader ? (
                        <>
                          <span className="text-slate-400">
                            {isExpanded ? (
                              <ChevronDown className="h-3 w-3" />
                            ) : (
                              <ChevronRight className="h-3 w-3" />
                            )}
                          </span>
                          <span
                            className="h-2 w-2 shrink-0 rounded-full"
                            style={{ backgroundColor: row.groupAccent }}
                          />
                          <span className="flex-1 truncate text-[10.5px] font-bold text-slate-100">
                            {row.title}
                          </span>
                          <button
                            type="button"
                            onClick={(e) => {
                              e.stopPropagation();
                              toggleGroupFlag(row.group, "armedGroups");
                            }}
                            className="p-0.5"
                            title={`Arm ${row.title} for recording`}
                          >
                            <span
                              className={`block h-2 w-2 rounded-full ${
                                armed ? "bg-red-500" : "bg-white/20"
                              }`}
                            />
                          </button>
                          <button
                            type="button"
                            onClick={(e) => {
                              e.stopPropagation();
                              toggleGroupFlag(row.group, "mutedGroups");
                            }}
                            className={`h-4 w-4 rounded font-mono text-[8.5px] font-bold ${
                              muted
                                ? "bg-amber-500 text-black"
                                : "bg-white/8 text-slate-400 hover:bg-white/15"
                            }`}
                            title={`Mute ${row.title}`}
                          >
                            M
                          </button>
                          <button
                            type="button"
                            onClick={(e) => {
                              e.stopPropagation();
                              toggleGroupFlag(row.group, "soloGroups");
                            }}
                            className={`h-4 w-4 rounded font-mono text-[8.5px] font-bold ${
                              solo
                                ? "bg-yellow-400 text-black"
                                : "bg-white/8 text-slate-400 hover:bg-white/15"
                            }`}
                            title={`Solo ${row.title}`}
                          >
                            S
                          </button>
                        </>
                      ) : row.isChannelRow ? (
                        <>
                          <span className="w-6 shrink-0" />
                          <span
                            className="h-1.5 w-1.5 shrink-0 rounded-sm"
                            style={{ backgroundColor: row.groupAccent }}
                          />
                          <span className="flex-1 truncate text-[10px] text-slate-400">
                            {row.title}
                          </span>
                          <button
                            type="button"
                            onClick={(e) => {
                              e.stopPropagation();
                              const t = anim.playheadTimeRef.current;
                              const ids = keyframeIDsAtTime(anim.activeClip, row.channelIDs, t);
                              if (ids.size > 0) {
                                anim.mutateActiveClip((c) => deleteKeyframesByIds(c, ids), true);
                              } else {
                                const pose =
                                  anim.sourceMode === "live"
                                    ? extractPoseFromFrame(frameRef.current, calibration, store.rig).pose
                                    : evaluateClipAt(anim.activeClip, t);
                                anim.mutateActiveClip((clip) => {
                                  for (const chID of row.channelIDs) {
                                    const spec = CHANNEL_BY_ID[chID];
                                    if (!spec) continue;
                                    if (spec.isDiscrete) {
                                      setDiscreteKeyframe(clip, chID, t, readPoseDiscrete(pose, chID), true);
                                    } else {
                                      setScalarKeyframe(clip, chID, t, readPoseScalar(pose, chID), "easeInOut", true);
                                    }
                                  }
                                }, true);
                                flash(`Keyed ${row.title} @ ${t.toFixed(2)}s`);
                              }
                            }}
                            className="rounded p-0.5 text-slate-500 hover:bg-white/10 hover:text-violet-300"
                            title={`Toggle ${row.title} keyframe at playhead`}
                          >
                            <Diamond className="h-2.5 w-2.5" />
                          </button>
                        </>
                      ) : (
                        <>
                          {row.canExpandChannels && row.subTrack ? (
                            <button
                              type="button"
                              onClick={(e) => {
                                e.stopPropagation();
                                toggleSubTrackExpanded(row.subTrack!.id);
                              }}
                              className="rounded p-0.5 text-slate-400 hover:bg-white/10 hover:text-white"
                              title="Expand separate Rotation / Position / Expression channels"
                            >
                              {expandedSubTracks.has(row.subTrack.id) ? (
                                <ChevronDown className="h-2.5 w-2.5" />
                              ) : (
                                <ChevronRight className="h-2.5 w-2.5" />
                              )}
                            </button>
                          ) : (
                            <span className="w-3.5" />
                          )}
                          <span
                            className="h-1.5 w-1.5 shrink-0 rounded-full"
                            style={{
                              backgroundColor: row.groupAccent,
                              opacity: row.isPrimary ? 1 : 0.55,
                            }}
                          />
                          <span
                            className={`flex-1 truncate text-[10.5px] ${
                              isSelSub
                                ? "font-semibold text-violet-200"
                                : row.isPrimary
                                  ? "font-medium text-slate-200"
                                  : "text-slate-400"
                            }`}
                          >
                            {row.title}
                          </span>
                          <button
                            type="button"
                            onClick={(e) => {
                              e.stopPropagation();
                              if (!row.subTrack) return;
                              anim.setSelectedSubTrackID(row.subTrack.id);
                              const ids = keyframeIDsAtTime(
                                anim.activeClip,
                                row.channelIDs,
                                anim.playheadTimeRef.current,
                              );
                              if (ids.size > 0) {
                                anim.mutateActiveClip(
                                  (c) => deleteKeyframesByIds(c, ids),
                                  true,
                                );
                              } else {
                                stampPoseForSubTrack(row.subTrack);
                              }
                            }}
                            className="rounded p-0.5 text-slate-500 hover:bg-white/10 hover:text-violet-300"
                            title="Toggle keyframe at playhead"
                          >
                            <Diamond className="h-2.5 w-2.5" />
                          </button>
                        </>
                      )}
                    </div>
                  );
                })}
              </div>

              {/* Right Pixel-Aligned Dope Sheet Canvas */}
              <div
                className="relative min-w-0 flex-1 overflow-hidden"
                style={{ height: totalRowsHeight }}
              >
                <canvas
                  ref={dopeCanvasRef}
                  onPointerDown={handleDopePointerDown}
                  onPointerMove={handleDopePointerMove}
                  onPointerUp={handleDopePointerUp}
                  onPointerCancel={handleDopePointerUp}
                  onContextMenu={(e) => {
                    e.preventDefault();
                    setContextMenu({ x: e.clientX, y: e.clientY });
                  }}
                  style={{ width: laneWidth, height: totalRowsHeight }}
                  className="block cursor-default select-none touch-none"
                />

                {/* Magnetic Keyframe Snap Guide Line */}
                {snapGuideTime !== null && (
                  <div
                    className="pointer-events-none absolute top-0 w-[1.5px] bg-yellow-400/90 shadow-[0_0_6px_rgba(250,204,21,0.8)]"
                    style={{
                      left: timeToX(snapGuideTime),
                      height: totalRowsHeight,
                    }}
                  />
                )}

                {/* Isolated 60fps Vertical Playhead Needle */}
                <div
                  ref={playheadLineRef}
                  className="pointer-events-none absolute left-0 top-0 w-[1.5px]"
                  style={{
                    height: totalRowsHeight,
                    backgroundColor: anim.isRecording ? "#ef4444" : "#a78bfa",
                    willChange: "transform",
                  }}
                />

                {dragHud && (
                  <div className="pointer-events-none absolute left-2 top-2 rounded bg-yellow-400 px-2 py-0.5 font-mono text-[10px] font-bold text-black shadow">
                    {dragHud}
                  </div>
                )}
              </div>
            </div>
          </div>

          {/* Horizontal Scrollbar */}
          {maxScroll > 2 && (
            <div className="flex shrink-0 items-center border-t border-white/10 bg-black/35 px-2 py-1">
              <div style={{ width: TREE_WIDTH }} className="shrink-0" />
              <input
                type="range"
                min={0}
                max={maxScroll}
                step={1}
                value={scrollOffsetX}
                onChange={(e) => setScrollOffsetX(Number(e.target.value))}
                className="h-2 flex-1 accent-violet-400"
              />
            </div>
          )}
        </div>
      )}
      </div>

      {/* Right-Click Context Menu */}
      {contextMenu && (
        <div
          style={{ left: contextMenu.x, top: contextMenu.y }}
          className="fixed z-50 w-48 rounded-lg border border-white/15 bg-[#181c2a] p-1.5 text-[11px] shadow-2xl"
          onMouseLeave={() => setContextMenu(null)}
        >
          {(["easeInOut", "easeIn", "easeOut", "linear", "hold"] as EasingPreset[]).map(
            (preset) => (
              <button
                key={preset}
                type="button"
                disabled={selCount === 0}
                onClick={() => {
                  anim.mutateActiveClip(
                    (c) => setEasingByIds(c, anim.selectedKeyframeIDs, preset),
                    true,
                  );
                  setContextMenu(null);
                }}
                className="block w-full rounded px-2 py-1 text-left text-slate-200 hover:bg-violet-500/25 disabled:opacity-40"
              >
                Easing: {preset}
              </button>
            ),
          )}
          <div className="my-1 h-px bg-white/10" />
          <button
            type="button"
            disabled={selCount === 0}
            onClick={() => {
              anim.mutateActiveClip((c) => {
                const newIDs = duplicateKeyframesByIds(c, anim.selectedKeyframeIDs, 0.25, true);
                anim.setSelectedKeyframeIDs(newIDs);
              }, true);
              setContextMenu(null);
            }}
            className="block w-full rounded px-2 py-1 text-left text-slate-200 hover:bg-white/10 disabled:opacity-40"
          >
            Duplicate Selected (+0.25s)
          </button>
          <button
            type="button"
            disabled={selCount === 0}
            onClick={() => {
              const count = anim.deleteSelectedKeyframes();
              setContextMenu(null);
              flash(`Deleted ${count} key(s)`);
            }}
            className="block w-full rounded px-2 py-1 text-left text-red-400 hover:bg-red-500/20 disabled:opacity-40"
          >
            Delete Selected (⌫)
          </button>
        </div>
      )}
    </div>
  );
}

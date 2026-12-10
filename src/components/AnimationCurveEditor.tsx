import React, { useEffect, useMemo, useRef, useState } from "react";
import {
  ANIMATION_SUBTRACKS,
  CH,
  CHANNEL_BY_ID,
  cloneClip,
  defaultHandlesForEasing,
  evaluateScalarTrack,
  parseVisemeString,
  quantizeTime,
  setDiscreteKeyframe,
  type AnimationClip,
  type AnimationController,
  type CubicBezierHandles,
  type ScalarKeyframe,
} from "@/lib/animationModel";

interface AnimationCurveEditorProps {
  anim: AnimationController;
  pixelsPerSecond: number;
  scrollOffsetX: number;
}

type CurveDragKind = "key" | "outHandle" | "inHandle" | "scrub";

interface CurveDragSession {
  kind: CurveDragKind;
  channelID: string;
  keyIndex: number;
  keyID: string;
  baseClip: AnimationClip;
  startX: number;
  startY: number;
  didMove: boolean;
}

export function AnimationCurveEditor({
  anim,
  pixelsPerSecond,
  scrollOffsetX,
}: AnimationCurveEditorProps) {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const containerRef = useRef<HTMLDivElement | null>(null);
  const dragRef = useRef<CurveDragSession | null>(null);
  const [size, setSize] = useState({ w: 600, h: 180 });
  const [activeChannelFilter, setActiveChannelFilter] = useState<string | "all">("all");
  const [dragHud, setDragHud] = useState<string>("");

  const subTrack = useMemo(
    () =>
      ANIMATION_SUBTRACKS.find((s) => s.id === anim.selectedSubTrackID) ??
      ANIMATION_SUBTRACKS[0],
    [anim.selectedSubTrackID],
  );

  const scalarChannelIDs = useMemo(
    () => subTrack.channelIDs.filter((id) => CHANNEL_BY_ID[id] && !CHANNEL_BY_ID[id].isDiscrete),
    [subTrack],
  );

  const discreteChannelIDs = useMemo(
    () => subTrack.channelIDs.filter((id) => CHANNEL_BY_ID[id]?.isDiscrete),
    [subTrack],
  );

  const insertDiscreteAtPlayhead = (chID: string, value: string) => {
    const t = anim.playheadTimeRef.current;
    if (anim.sourceMode === "live") anim.setSourceMode("timeline");
    anim.mutateActiveClip((clip) => {
      setDiscreteKeyframe(clip, chID, t, value, true);
    }, true);
  };

  const discreteDragRef = useRef<{
    chID: string;
    keyID: string;
    baseClip: AnimationClip;
    startX: number;
    origTime: number;
    didMove: boolean;
  } | null>(null);

  useEffect(() => {
    setActiveChannelFilter("all");
  }, [subTrack.id]);

  const visibleChannelIDs = useMemo(
    () =>
      activeChannelFilter === "all"
        ? scalarChannelIDs
        : scalarChannelIDs.filter((id) => id === activeChannelFilter),
    [scalarChannelIDs, activeChannelFilter],
  );

  useEffect(() => {
    const el = containerRef.current;
    if (!el) return;
    const ro = new ResizeObserver((entries) => {
      const rect = entries[0]?.contentRect;
      if (rect && rect.width > 10 && rect.height > 10) {
        setSize({ w: Math.floor(rect.width), h: Math.floor(rect.height) });
      }
    });
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  // Value bounds across visible scalar channels
  const bounds = useMemo(() => {
    let minV = Infinity;
    let maxV = -Infinity;
    for (const ch of visibleChannelIDs) {
      const keys = anim.activeClip.scalarTracks[ch];
      if (!keys) continue;
      for (const k of keys) {
        minV = Math.min(minV, k.value);
        maxV = Math.max(maxV, k.value);
      }
    }
    if (!Number.isFinite(minV) || !Number.isFinite(maxV)) {
      return { minV: -1, maxV: 1 };
    }
    const span = Math.max(0.25, maxV - minV);
    return { minV: minV - span * 0.22, maxV: maxV + span * 0.22 };
  }, [anim.activeClip, visibleChannelIDs]);

  const padY = 18;
  const timeToX = (t: number) => t * pixelsPerSecond - scrollOffsetX;
  const xToTime = (x: number) => Math.max(0, (x + scrollOffsetX) / Math.max(10, pixelsPerSecond));
  const valToY = (v: number) => {
    const frac = (v - bounds.minV) / Math.max(1e-5, bounds.maxV - bounds.minV);
    return size.h - padY - frac * (size.h - padY * 2);
  };
  const yToVal = (y: number) => {
    const frac = (size.h - padY - y) / Math.max(1, size.h - padY * 2);
    return bounds.minV + frac * (bounds.maxV - bounds.minV);
  };

  const drawCanvas = useRef<() => void>(() => {});
  drawCanvas.current = () => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const dpr = window.devicePixelRatio || 1;
    if (canvas.width !== Math.floor(size.w * dpr) || canvas.height !== Math.floor(size.h * dpr)) {
      canvas.width = Math.floor(size.w * dpr);
      canvas.height = Math.floor(size.h * dpr);
    }
    const ctx = canvas.getContext("2d");
    if (!ctx) return;

    ctx.save();
    ctx.scale(dpr, dpr);
    ctx.fillStyle = "#0e1017";
    ctx.fillRect(0, 0, size.w, size.h);

    const clip = anim.activeClip;

    // Horizontal zero & grid lines
    ctx.strokeStyle = "rgba(255,255,255,0.06)";
    ctx.lineWidth = 1;
    for (let i = 0; i <= 4; i++) {
      const y = padY + ((size.h - padY * 2) * i) / 4;
      ctx.beginPath();
      ctx.moveTo(0, y);
      ctx.lineTo(size.w, y);
      ctx.stroke();
    }
    if (bounds.minV < 0 && bounds.maxV > 0) {
      const zy = valToY(0);
      ctx.strokeStyle = "rgba(255,255,255,0.16)";
      ctx.beginPath();
      ctx.moveTo(0, zy);
      ctx.lineTo(size.w, zy);
      ctx.stroke();
    }

    // Vertical second lines
    const maxSec = Math.ceil(clip.duration) + 2;
    ctx.strokeStyle = "rgba(255,255,255,0.05)";
    for (let s = 0; s <= maxSec; s++) {
      const x = timeToX(s);
      if (x < 0 || x > size.w) continue;
      ctx.beginPath();
      ctx.moveTo(x, 0);
      ctx.lineTo(x, size.h);
      ctx.stroke();
    }

    // Curves + Keyframes + Bezier Handles
    for (const ch of visibleChannelIDs) {
      const spec = CHANNEL_BY_ID[ch];
      const keys = clip.scalarTracks[ch];
      if (!spec || !keys || keys.length === 0) continue;

      // Sample curve densely
      ctx.strokeStyle = spec.colorHex;
      ctx.lineWidth = 2;
      ctx.beginPath();
      const t0 = Math.max(0, xToTime(0));
      const t1 = Math.min(clip.duration, xToTime(size.w));
      const samples = Math.max(40, Math.min(360, Math.floor(size.w / 2.5)));
      for (let i = 0; i <= samples; i++) {
        const t = t0 + ((t1 - t0) * i) / samples;
        const v = evaluateScalarTrack(keys, t, spec.defaultValue, spec.isAngle);
        const x = timeToX(t);
        const y = valToY(v);
        if (i === 0) ctx.moveTo(x, y);
        else ctx.lineTo(x, y);
      }
      ctx.stroke();

      // Bezier tangent handles for selected keyframes
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        const isSel = anim.selectedKeyframeIDs.has(k.id);
        const kx = timeToX(k.time);
        const ky = valToY(k.value);

        if (isSel && i < keys.length - 1 && k.easing !== "hold") {
          const kNext = keys[i + 1];
          const dt = kNext.time - k.time;
          const dv = kNext.value - k.value;
          const h = k.handles ?? defaultHandlesForEasing(k.easing);
          const absMode = Boolean(h.absoluteValueTangents);
          const hx1 = timeToX(k.time + dt * h.x1);
          const hy1 = valToY(absMode ? k.value + h.y1 : k.value + dv * h.y1);
          const hx2 = timeToX(k.time + dt * h.x2);
          const hy2 = valToY(absMode ? kNext.value + h.y2 : k.value + dv * h.y2);

          ctx.strokeStyle = "rgba(250,204,21,0.75)";
          ctx.lineWidth = 1.25;
          ctx.beginPath();
          ctx.moveTo(kx, ky);
          ctx.lineTo(hx1, hy1);
          ctx.moveTo(timeToX(kNext.time), valToY(kNext.value));
          ctx.lineTo(hx2, hy2);
          ctx.stroke();

          for (const [hx, hy] of [
            [hx1, hy1],
            [hx2, hy2],
          ]) {
            ctx.fillStyle = "#fde047";
            ctx.strokeStyle = "#000";
            ctx.lineWidth = 1;
            ctx.beginPath();
            ctx.arc(hx, hy, 4.5, 0, Math.PI * 2);
            ctx.fill();
            ctx.stroke();
          }
        }

        // Keyframe node
        ctx.fillStyle = isSel ? "#fde047" : spec.colorHex;
        ctx.strokeStyle = "#000";
        ctx.lineWidth = 1.2;
        ctx.beginPath();
        ctx.arc(kx, ky, isSel ? 5.5 : 4.2, 0, Math.PI * 2);
        ctx.fill();
        ctx.stroke();
      }
    }

    // Playhead line
    const phX = timeToX(anim.playheadTimeRef.current);
    if (phX >= -2 && phX <= size.w + 2) {
      ctx.strokeStyle = anim.isRecording ? "#ef4444" : "#a78bfa";
      ctx.lineWidth = 1.5;
      ctx.beginPath();
      ctx.moveTo(phX, 0);
      ctx.lineTo(phX, size.h);
      ctx.stroke();
    }

    ctx.restore();
  };

  useEffect(() => {
    drawCanvas.current();
  });

  useEffect(() => {
    return anim.subscribePlayhead(() => {
      drawCanvas.current();
    });
  }, [anim]);

  const handlePointerDown = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const rect = e.currentTarget.getBoundingClientRect();
    const x = e.clientX - rect.left;
    const y = e.clientY - rect.top;
    const clip = anim.activeClip;

    // 1. Check tangent handles of selected keyframes first
    for (const ch of visibleChannelIDs) {
      const keys = clip.scalarTracks[ch];
      if (!keys) continue;
      for (let i = 0; i < keys.length - 1; i++) {
        const k = keys[i];
        if (!anim.selectedKeyframeIDs.has(k.id) || k.easing === "hold") continue;
        const kNext = keys[i + 1];
        const dt = kNext.time - k.time;
        const dv = kNext.value - k.value;
        const h = k.handles ?? defaultHandlesForEasing(k.easing);
        const absMode = Boolean(h.absoluteValueTangents);
        const hx1 = timeToX(k.time + dt * h.x1);
        const hy1 = valToY(absMode ? k.value + h.y1 : k.value + dv * h.y1);
        if (Math.hypot(x - hx1, y - hy1) <= 9) {
          e.currentTarget.setPointerCapture(e.pointerId);
          dragRef.current = {
            kind: "outHandle",
            channelID: ch,
            keyIndex: i,
            keyID: k.id,
            baseClip: cloneClip(clip),
            startX: x,
            startY: y,
            didMove: false,
          };
          return;
        }
        const hx2 = timeToX(k.time + dt * h.x2);
        const hy2 = valToY(absMode ? kNext.value + h.y2 : k.value + dv * h.y2);
        if (Math.hypot(x - hx2, y - hy2) <= 9) {
          e.currentTarget.setPointerCapture(e.pointerId);
          dragRef.current = {
            kind: "inHandle",
            channelID: ch,
            keyIndex: i,
            keyID: k.id,
            baseClip: cloneClip(clip),
            startX: x,
            startY: y,
            didMove: false,
          };
          return;
        }
      }
    }

    // 2. Check nearest keyframe node within 11px
    let bestHit: { ch: string; idx: number; key: ScalarKeyframe; dist: number } | null = null;
    for (const ch of visibleChannelIDs) {
      const keys = clip.scalarTracks[ch];
      if (!keys) continue;
      for (let i = 0; i < keys.length; i++) {
        const k = keys[i];
        const d = Math.hypot(x - timeToX(k.time), y - valToY(k.value));
        if (d <= 11 && (!bestHit || d < bestHit.dist)) {
          bestHit = { ch, idx: i, key: k, dist: d };
        }
      }
    }

    if (bestHit) {
      if (e.shiftKey) {
        anim.setSelectedKeyframeIDs((prev) => {
          const next = new Set(prev);
          if (next.has(bestHit!.key.id)) next.delete(bestHit!.key.id);
          else next.add(bestHit!.key.id);
          return next;
        });
      } else {
        anim.setSelectedKeyframeIDs(new Set([bestHit.key.id]));
      }
      e.currentTarget.setPointerCapture(e.pointerId);
      dragRef.current = {
        kind: "key",
        channelID: bestHit.ch,
        keyIndex: bestHit.idx,
        keyID: bestHit.key.id,
        baseClip: cloneClip(clip),
        startX: x,
        startY: y,
        didMove: false,
      };
      return;
    }

    // 3. Otherwise scrub playhead
    e.currentTarget.setPointerCapture(e.pointerId);
    anim.setIsPlaying(false);
    anim.setSourceMode("timeline");
    anim.setPlayheadTime(Math.min(clip.duration, xToTime(x)));
    dragRef.current = {
      kind: "scrub",
      channelID: "",
      keyIndex: -1,
      keyID: "",
      baseClip: clip,
      startX: x,
      startY: y,
      didMove: false,
    };
  };

  const handlePointerMove = (e: React.PointerEvent<HTMLCanvasElement>) => {
    const drag = dragRef.current;
    if (!drag) return;
    const rect = e.currentTarget.getBoundingClientRect();
    const x = e.clientX - rect.left;
    const y = e.clientY - rect.top;

    if (drag.kind === "scrub") {
      anim.setPlayheadTime(Math.min(anim.activeClip.duration, xToTime(x)));
      return;
    }

    if (!drag.didMove && Math.hypot(x - drag.startX, y - drag.startY) < 2.5) return;
    if (!drag.didMove) {
      anim.pushUndoSnapshot(drag.baseClip);
      drag.didMove = true;
    }

    const next = cloneClip(drag.baseClip);
    const keys = next.scalarTracks[drag.channelID];
    if (!keys) return;
    const idx = keys.findIndex((k) => k.id === drag.keyID);
    if (idx < 0) return;

    if (drag.kind === "key") {
      const nt = quantizeTime(next, xToTime(x), !e.altKey);
      const nv = yToVal(y);
      keys[idx] = { ...keys[idx], time: nt, value: nv };
      keys.sort((a, b) => a.time - b.time);
      next.scalarTracks[drag.channelID] = keys;
      anim.replaceActiveClipLive(next);
      setDragHud(`t=${nt.toFixed(2)}s  v=${nv.toFixed(2)}`);
    } else if ((drag.kind === "outHandle" || drag.kind === "inHandle") && idx < keys.length - 1) {
      const k0 = keys[idx];
      const k1 = keys[idx + 1];
      const dt = Math.max(1e-4, k1.time - k0.time);
      const existing = k0.handles ?? defaultHandlesForEasing(k0.easing);
      const absH: CubicBezierHandles = existing.absoluteValueTangents
        ? { ...existing }
        : {
            x1: existing.x1,
            y1: (k1.value - k0.value) * existing.y1,
            x2: existing.x2,
            y2: (k1.value - k0.value) * (existing.y2 - 1),
            absoluteValueTangents: true,
          };
      const normX = Math.max(0.02, Math.min(0.98, (xToTime(x) - k0.time) / dt));
      const valY = yToVal(y);
      if (drag.kind === "outHandle") {
        absH.x1 = normX;
        absH.y1 = valY - k0.value;
      } else {
        absH.x2 = normX;
        absH.y2 = valY - k1.value;
      }
      keys[idx] = { ...k0, easing: "bezier", handles: absH };
      next.scalarTracks[drag.channelID] = keys;
      anim.replaceActiveClipLive(next);
      setDragHud(`Bezier (${absH.x1.toFixed(2)}, ${absH.x2.toFixed(2)})`);
    }
  };

  const handlePointerUp = (e: React.PointerEvent<HTMLCanvasElement>) => {
    if (e.currentTarget.hasPointerCapture(e.pointerId)) {
      e.currentTarget.releasePointerCapture(e.pointerId);
    }
    dragRef.current = null;
    setDragHud("");
  };

  return (
    <div className="flex h-full flex-col overflow-hidden bg-[#0e1017]">
      {/* Channel Filter Strip */}
      <div className="flex items-center gap-1.5 border-b border-white/10 bg-black/35 px-2.5 py-1 text-[10px]">
        <span className="font-semibold text-violet-300">{subTrack.title}</span>
        <button
          type="button"
          onClick={() => setActiveChannelFilter("all")}
          className={`rounded px-1.5 py-0.5 font-medium transition ${
            activeChannelFilter === "all"
              ? "bg-violet-500/30 text-violet-200"
              : "text-muted-foreground hover:bg-white/10"
          }`}
        >
          All
        </button>
        {scalarChannelIDs.map((id) => {
          const spec = CHANNEL_BY_ID[id];
          const hasKeys = (anim.activeClip.scalarTracks[id]?.length ?? 0) > 0;
          return (
            <button
              key={id}
              type="button"
              onClick={() => setActiveChannelFilter(id)}
              className={`inline-flex items-center gap-1 rounded px-1.5 py-0.5 transition ${
                activeChannelFilter === id
                  ? "bg-white/15 text-white font-semibold"
                  : "text-muted-foreground hover:bg-white/10"
              } ${!hasKeys ? "opacity-45" : ""}`}
            >
              <span
                className="h-2 w-2 rounded-full"
                style={{ backgroundColor: spec.colorHex }}
              />
              {spec.label}
            </button>
          );
        })}
        {dragHud && (
          <span className="ml-auto rounded bg-amber-400 px-1.5 py-0.5 font-mono font-bold text-black">
            {dragHud}
          </span>
        )}
      </div>

      <div ref={containerRef} className="relative flex-1 overflow-hidden">
        <canvas
          ref={canvasRef}
          onPointerDown={handlePointerDown}
          onPointerMove={handlePointerMove}
          onPointerUp={handlePointerUp}
          onPointerCancel={handlePointerUp}
          className="h-full w-full cursor-crosshair select-none touch-none"
        />
      </div>

      {/* Interactive Discrete Event Lanes (Mouth Visemes, Palm Flip, Hand Gestures!) */}
      {discreteChannelIDs.length > 0 && (
        <div className="shrink-0 space-y-1 border-t border-white/10 bg-[#121520] px-2.5 py-1.5 text-[10px]">
          {discreteChannelIDs.map((chID) => {
            const spec = CHANNEL_BY_ID[chID];
            const keys = anim.activeClip.discreteTracks[chID] ?? [];
            const isViseme = chID === CH.viseme;
            const isPalm = chID === CH.armLPalmFlip || chID === CH.armRPalmFlip;
            const isGesture = chID === CH.armLGesture || chID === CH.armRGesture;
            const quickOptions: { value: string; label: string }[] = isViseme
              ? [
                  { value: "neutral", label: "M" },
                  { value: "ah", label: "Ah" },
                  { value: "oh", label: "Oh" },
                  { value: "smile", label: "Ee" },
                  { value: "wide", label: "Wide" },
                ]
              : isPalm
                ? [
                    { value: "palm", label: "Palm" },
                    { value: "back", label: "Back" },
                  ]
                : [
                    { value: "", label: "None" },
                    { value: "open", label: "Open" },
                    { value: "point", label: "Point" },
                    { value: "fist", label: "Fist" },
                    { value: "peace", label: "Peace" },
                  ];

            const cycleValue = (cur: string) => {
              const idx = quickOptions.findIndex((o) => o.value === cur);
              return quickOptions[(idx + 1) % quickOptions.length].value;
            };

            const badgeFor = (val: string) => {
              if (isViseme) {
                const v = parseVisemeString(val);
                return v === "neutral" ? "M" : v === "ah" ? "Ah" : v === "oh" ? "Oh" : v === "smile" ? "Ee" : "Wide";
              }
              if (isPalm) return val === "back" ? "Back" : "Palm";
              if (isGesture) return val || "None";
              return val;
            };

            return (
              <div key={chID} className="space-y-1">
                <div className="flex flex-wrap items-center gap-1">
                  <span className="font-semibold text-violet-200">{spec.label}:</span>
                  <span className="text-[9.5px] text-slate-400">Insert @ playhead:</span>
                  {quickOptions.map((opt) => (
                    <button
                      key={opt.value || "__none"}
                      type="button"
                      onClick={() => insertDiscreteAtPlayhead(chID, opt.value)}
                      className="rounded border border-violet-400/35 bg-violet-500/20 px-1.5 py-0.5 font-mono text-[9.5px] font-semibold text-violet-100 hover:bg-violet-500/35"
                    >
                      +{opt.label}
                    </button>
                  ))}
                  <span className="ml-auto text-[9px] text-slate-400">
                    Drag pill to move · Double-click to cycle · ⌫ delete
                  </span>
                </div>

                {/* Time-aligned stepped discrete strip */}
                <div className="relative h-6 overflow-hidden rounded border border-white/10 bg-black/40">
                  {keys.map((k) => {
                    const x = timeToX(k.time);
                    if (x < -40 || x > size.w + 40) return null;
                    const isSel = anim.selectedKeyframeIDs.has(k.id);
                    return (
                      <div
                        key={k.id}
                        style={{ left: x }}
                        onPointerDown={(e) => {
                          e.stopPropagation();
                          e.currentTarget.setPointerCapture(e.pointerId);
                          anim.setSelectedKeyframeIDs(new Set([k.id]));
                          discreteDragRef.current = {
                            chID,
                            keyID: k.id,
                            baseClip: cloneClip(anim.activeClip),
                            startX: e.clientX,
                            origTime: k.time,
                            didMove: false,
                          };
                        }}
                        onPointerMove={(e) => {
                          const d = discreteDragRef.current;
                          if (!d || d.keyID !== k.id) return;
                          const dx = e.clientX - d.startX;
                          if (!d.didMove && Math.abs(dx) < 3) return;
                          if (!d.didMove) {
                            anim.pushUndoSnapshot(d.baseClip);
                            d.didMove = true;
                          }
                          const dt = dx / Math.max(10, pixelsPerSecond);
                          const nt = quantizeTime(d.baseClip, Math.max(0, d.origTime + dt), true);
                          const next = cloneClip(d.baseClip);
                          next.discreteTracks[d.chID] = (next.discreteTracks[d.chID] ?? [])
                            .map((item) => (item.id === d.keyID ? { ...item, time: nt } : item))
                            .sort((a, b) => a.time - b.time);
                          anim.replaceActiveClipLive(next);
                          setDragHud(`${badgeFor(k.value)} @ ${nt.toFixed(2)}s`);
                        }}
                        onPointerUp={(e) => {
                          if (e.currentTarget.hasPointerCapture(e.pointerId)) {
                            e.currentTarget.releasePointerCapture(e.pointerId);
                          }
                          discreteDragRef.current = null;
                          setDragHud("");
                        }}
                        onDoubleClick={(e) => {
                          e.stopPropagation();
                          const nextVal = cycleValue(k.value);
                          anim.mutateActiveClip((clip) => {
                            clip.discreteTracks[chID] = (clip.discreteTracks[chID] ?? []).map(
                              (item) => (item.id === k.id ? { ...item, value: nextVal } : item),
                            );
                          }, true);
                        }}
                        title={`${spec.label}: ${badgeFor(k.value)} @ ${k.time.toFixed(2)}s (Drag to move, double-click to cycle)`}
                        className={`absolute top-1/2 -translate-x-1/2 -translate-y-1/2 cursor-ew-resize select-none rounded px-1.5 py-0.5 font-mono text-[9.5px] font-bold shadow ${
                          isSel
                            ? "z-20 bg-yellow-400 text-black ring-1 ring-white"
                            : "z-10 border border-violet-400/50 bg-violet-600/80 text-white hover:bg-violet-500"
                        }`}
                      >
                        {badgeFor(k.value)}
                      </div>
                    );
                  })}
                </div>
              </div>
            );
          })}
        </div>
      )}
    </div>
  );
}

import { useEffect, useRef, useState, type ComponentType, type SVGProps } from "react";
import { CurlyBracesIcon, DocTextIcon, GearIcon, GlobeIcon, PaintbrushIcon, PhotoIcon, PuzzleIcon } from "../components";
import "./ConversionOrbit.css";

/*
 * The converting card's centerpiece, from ConvertAnimations.swift: the
 * extension's tile in the middle, its parts (manifest, scripts, images,
 * styles, pages, build) orbiting on flattened ellipses with depth. As each
 * phase completes one part spirals in and is absorbed; the tile bumps and its
 * glow flares. While finishing, the rest cascade in, the finished tile holds
 * for a beat, then `onComplete` fires once.
 */

interface Satellite {
  Icon: ComponentType<SVGProps<SVGSVGElement>>;
  rx: number;
  ry: number;
  speed: number;
  theta0: number;
  tilt: number;
}

// Pairs absorbed around the same time share a speed and start π apart, so the
// last few stay spread out instead of clumping beside the tile.
const satellites: Satellite[] = [
  { Icon: DocTextIcon, rx: 84, ry: 26, speed: 0.55, theta0: 0.0, tilt: -0.15 },
  { Icon: CurlyBracesIcon, rx: 74, ry: 32, speed: 0.7, theta0: 2.1, tilt: 0.2 },
  { Icon: PhotoIcon, rx: 92, ry: 22, speed: 0.5, theta0: 1.2, tilt: 0.05 },
  { Icon: PaintbrushIcon, rx: 68, ry: 28, speed: 0.5, theta0: 4.34, tilt: -0.15 },
  { Icon: GlobeIcon, rx: 80, ry: 30, speed: 0.58, theta0: 0.6, tilt: 0.12 },
  { Icon: GearIcon, rx: 90, ry: 24, speed: 0.58, theta0: 3.74, tilt: -0.08 },
];

const STAGE_WIDTH = 250;
const STAGE_HEIGHT = 150;
const ABSORB_MS = 700;
const STAGGER_MS = 180;
const HOLD_MS = 1500;
const TICK_MS = 100;

export interface ConversionOrbitProps {
  /** How many parts the phases so far have absorbed (0…6). */
  absorbed: number;
  /** The run finished: absorb the rest, then call onComplete once. */
  finishing?: boolean;
  onComplete?: () => void;
}

export function ConversionOrbit({ absorbed, finishing = false, onComplete }: ConversionOrbitProps) {
  const [now, setNow] = useState(() => Date.now());
  const starts = useRef<Array<number | null>>(satellites.map(() => null));
  const completed = useRef(false);
  const latest = useRef({ absorbed, finishing, onComplete });
  latest.current = { absorbed, finishing, onComplete };
  const still = useRef(
    typeof window.matchMedia === "function" && window.matchMedia("(prefers-reduced-motion: reduce)").matches,
  );

  // The absorption schedule, on the Mac's 0.1 s ticker.
  useEffect(() => {
    const tick = () => {
      const t = Date.now();
      const { absorbed: target, finishing: done, onComplete: complete } = latest.current;
      const due = done ? satellites.length : Math.min(target, satellites.length);
      let delay = 0;
      for (let i = 0; i < due; i++) {
        if (starts.current[i] == null) {
          starts.current[i] = t + delay;
          delay += STAGGER_MS;
        }
      }
      const all = starts.current.every((s) => s != null);
      const last = Math.max(...starts.current.map((s) => s ?? 0));
      if (done && all && !completed.current && t > last + ABSORB_MS + HOLD_MS) {
        completed.current = true;
        complete?.();
      }
      if (still.current) setNow(t);
    };
    tick();
    const id = window.setInterval(tick, TICK_MS);
    return () => window.clearInterval(id);
  }, []);

  // Motion runs on animation frames; with reduced motion the ticker redraws.
  useEffect(() => {
    if (still.current || typeof window.requestAnimationFrame !== "function") return;
    let frame = 0;
    const loop = () => {
      setNow(Date.now());
      frame = window.requestAnimationFrame(loop);
    };
    frame = window.requestAnimationFrame(loop);
    return () => window.cancelAnimationFrame(frame);
  }, []);

  const seconds = now / 1000;
  const progress = (i: number) => {
    const start = starts.current[i];
    if (start == null) return 0;
    if (still.current) return 1;
    return Math.min(Math.max((now - start) / ABSORB_MS, 0), 1);
  };
  // The swallow bump: a decaying spike right after each absorption lands.
  const pulse = starts.current.reduce<number>((acc, start) => {
    if (start == null) return acc;
    const dt = (now - (start + ABSORB_MS)) / 1000;
    return dt > 0 && dt < 1 ? acc + Math.exp(-dt / 0.22) : acc;
  }, 0);
  const swallowed = starts.current.filter((s) => s != null).length;
  const glow = Math.min(0.05 + 0.012 * swallowed + 0.12 * pulse, 0.28);

  return (
    <div className="vd-orbit" style={{ width: STAGE_WIDTH, height: STAGE_HEIGHT }} aria-hidden="true">
      <span className="vd-orbit__glow" style={{ opacity: glow / 0.28 }} />
      {satellites.map((sat, i) => {
        const s = progress(i);
        if (s >= 1) return null;
        // Suck-in: the radius collapses with an ease-in while the angle speeds up.
        const pull = s * s;
        const theta = sat.theta0 + (still.current ? 0 : seconds * sat.speed) + s * 3.5;
        const r = 1 - pull;
        const ox = Math.cos(theta) * sat.rx * r;
        const oy = Math.sin(theta) * sat.ry * r;
        const x = ox * Math.cos(sat.tilt) - oy * Math.sin(sat.tilt);
        const y = ox * Math.sin(sat.tilt) + oy * Math.cos(sat.tilt);
        const front = (Math.sin(theta) + 1) / 2;
        const scale = (0.78 + 0.28 * front) * (1 - 0.5 * pull);
        const fade = s > 0.7 ? 1 - (s - 0.7) / 0.3 : 1;
        return (
          <span
            key={i}
            className="vd-orbit__satellite"
            style={{
              transform: `translate(${STAGE_WIDTH / 2 + x - 12}px, ${STAGE_HEIGHT / 2 + y - 12}px) scale(${scale})`,
              opacity: (0.55 + 0.45 * front) * fade,
              zIndex: front > 0.5 ? 2 : 0,
            }}
          >
            <sat.Icon />
          </span>
        );
      })}
      <span className="vd-orbit__tile" style={{ transform: `scale(${1 + 0.06 * Math.min(pulse, 1.4)})` }}>
        <PuzzleIcon />
      </span>
    </div>
  );
}

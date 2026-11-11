/**
 * The convert progress model from the Mac app's GlassProgressBar, advanced
 * once per 50 ms tick. It models real work rather than a timeline:
 *
 * - finishing (the CLI already exited 0): race to 100% with a strong ease;
 * - behind the real phase: catch up quickly so a fast step reads as fast;
 * - ahead of it: creep toward a soft ceiling just past the phase, slower the
 *   higher it is, so it never freezes and never overruns by much.
 */
export const PROGRESS_TICK_MS = 50;

export function nextProgress(current: number, fraction: number, finishing: boolean): number {
  if (finishing) {
    return Math.min(current + (1 - current) * 0.22 + 0.01, 1);
  }

  const gap = fraction - current;
  if (gap > 0.001) {
    return Math.min(current + gap * 0.28 + 0.002, 0.995);
  }

  const ceiling = Math.min(fraction + 0.06, 0.985);
  if (current >= ceiling) return current;

  const remaining = 1 - current;
  const creep = 0.006 * remaining * remaining;
  return Math.min(current + Math.max(creep, 0.0004), ceiling);
}

import { useCallback, useEffect, useRef, useState } from "react";
import { CANCELLED, FREE_LIMIT, useApi, type ConvertResult, type ConvertStage } from "../api";
import { useEvent } from "../hooks";

/*
 * The slice of ConverterViewModel the main window runs on: a source picked,
 * the run with its stage, the finishing beat, and how it ended.
 */

export type Phase = "idle" | "converting" | "finishing" | "done" | "failed";

export interface Source {
  /** What `convert` takes: a path or a Chrome Web Store link or id. */
  value: string;
  /** What the card calls it. */
  name: string;
  fromStore: boolean;
}

export interface ConversionState {
  phase: Phase;
  source: Source | null;
  /** The last stage Rust reported; null before the first. */
  stage: ConvertStage | null;
  fraction: number;
  result: ConvertResult | null;
  error: string | null;
  /** The engine is downloading for the first time. */
  preparing: boolean;
}

const initial: ConversionState = {
  phase: "idle",
  source: null,
  stage: null,
  fraction: 0,
  result: null,
  error: null,
  preparing: false,
};

/**
 * `onFreeLimit`: the free conversions are spent; the card stays ready behind
 * the paywall. It gets the source the run was for.
 */
export function useConversion(onFreeLimit: (source: Source) => void) {
  const api = useApi();
  const freeLimit = useRef(onFreeLimit);
  freeLimit.current = onFreeLimit;
  const [state, setState] = useState<ConversionState>(initial);
  // Runs started from outside a render (store requests) check the phase through this.
  const latest = useRef(state);
  latest.current = state;
  // A cancelled or reset run must not land on whatever came after it.
  const generation = useRef(0);
  const cancelled = useRef(false);

  useEvent(
    () =>
      api.onConvertProgress((p) => {
        setState((s) =>
          s.phase === "converting" ? { ...s, stage: p.stage, fraction: Math.max(s.fraction, p.fraction) } : s,
        );
      }),
    [api],
  );

  // First launch: the converter engine comes from npm, not the app. One short
  // wait, said out loud on the card.
  useEffect(() => {
    let alive = true;
    void (async () => {
      try {
        const engine = await api.engineStatus();
        if (engine.installed != null || !alive) return;
        setState((s) => ({ ...s, preparing: true }));
        await api.engineUpdate();
        if (alive) setState((s) => ({ ...s, preparing: false }));
      } catch (e) {
        if (alive) setState((s) => ({ ...s, preparing: false, phase: "failed", error: (e as Error).message }));
      }
    })();
    return () => {
      alive = false;
    };
  }, [api]);

  const choose = useCallback((source: Source) => {
    generation.current++;
    setState((s) => ({ ...initial, preparing: s.preparing, source }));
  }, []);

  const reset = useCallback(() => {
    generation.current++;
    setState((s) => ({ ...initial, preparing: s.preparing }));
  }, []);

  const begin = useCallback(
    async (source: Source) => {
      const run = ++generation.current;
      cancelled.current = false;
      setState((s) => ({ ...s, source, phase: "converting", stage: null, fraction: 0.03, result: null, error: null }));
      try {
        const result = await api.convert(source.value);
        if (run !== generation.current) return;
        setState((s) => ({ ...s, phase: "finishing", result, fraction: 1 }));
      } catch (e) {
        const message = (e as Error).message;
        if (run !== generation.current || cancelled.current) return;
        // Cancelled from somewhere else: back to an empty card, not a failure.
        if (message === CANCELLED) {
          setState((s) => ({ ...initial, preparing: s.preparing }));
          return;
        }
        if (message === FREE_LIMIT) {
          setState((s) => ({ ...s, phase: "idle", stage: null, fraction: 0 }));
          freeLimit.current(source);
          return;
        }
        setState((s) => ({ ...s, phase: "failed", error: message }));
      }
    },
    [api],
  );

  const start = useCallback(async () => {
    const source = state.source;
    if (!source || state.phase === "converting" || state.preparing) return;
    await begin(source);
  }, [begin, state.source, state.phase, state.preparing]);

  /** Picks `source` and converts it in one step, without waiting for a Convert click. */
  const run = useCallback(
    async (source: Source) => {
      const { phase, preparing } = latest.current;
      if (phase === "converting" || phase === "finishing" || preparing) return;
      await begin(source);
    },
    [begin],
  );

  /** Cancel stops the run and goes back to an empty card, as on macOS. */
  const cancel = useCallback(async () => {
    cancelled.current = true;
    generation.current++;
    setState((s) => ({ ...initial, preparing: s.preparing }));
    await api.convertCancel();
  }, [api]);

  /** The finishing animation has played out. */
  const complete = useCallback(() => {
    setState((s) => (s.phase === "finishing" ? { ...s, phase: "done" } : s));
  }, []);

  return { state, choose, reset, start, run, cancel, complete };
}

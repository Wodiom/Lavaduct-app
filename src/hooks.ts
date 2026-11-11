import { useCallback, useEffect, useRef, useState } from "react";
import { useApi, type InstalledAddon, type LicenseStatus } from "./api";

export interface Loaded<T> {
  data: T | null;
  error: string | null;
  reload: () => Promise<void>;
  /** Replace the value without asking Rust again (after an action returned it). */
  set: (value: T) => void;
}

/**
 * Loads `fetch` once, again whenever `reload` is called, and when the window
 * comes back to the front: as on macOS, a change made in another window or
 * outside the app (a license added in Settings, Firefox installed) shows up
 * without a restart.
 */
export function useLoaded<T>(fetch: () => Promise<T>): Loaded<T> {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState<string | null>(null);
  const latest = useRef(fetch);
  latest.current = fetch;
  const alive = useRef(true);

  const reload = useCallback(async () => {
    try {
      const value = await latest.current();
      if (!alive.current) return;
      setData(value);
      setError(null);
    } catch (e) {
      if (alive.current) setError((e as Error).message);
    }
  }, []);

  useEffect(() => {
    alive.current = true;
    void reload();
    const onFocus = () => void reload();
    window.addEventListener("focus", onFocus);
    return () => {
      alive.current = false;
      window.removeEventListener("focus", onFocus);
    };
  }, [reload]);

  return { data, error, reload, set: setData };
}

/** The add-ons persist keeps, kept current by "installed-changed". */
export function useInstalled(): Loaded<InstalledAddon[]> {
  const api = useApi();
  const loaded = useLoaded(() => api.installedList());
  const { reload } = loaded;
  useEvent(() => api.onInstalledChanged(() => void reload()), [api, reload]);
  return loaded;
}

export function useLicense(): Loaded<LicenseStatus> {
  const api = useApi();
  return useLoaded(() => api.licenseStatus());
}

/** Subscribe to a shell event for the component's lifetime. */
export function useEvent(subscribe: () => Promise<() => void>, deps: unknown[]): void {
  useEffect(() => {
    let unlisten: (() => void) | undefined;
    let cancelled = false;
    void subscribe().then((stop) => {
      if (cancelled) stop();
      else unlisten = stop;
    });
    return () => {
      cancelled = true;
      unlisten?.();
    };
    // The caller lists what its subscription depends on.
  }, deps);
}

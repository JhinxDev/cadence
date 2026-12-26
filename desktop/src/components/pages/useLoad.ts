import { useCallback, useEffect, useRef, useState } from "react";
import { errorMessage } from "../../api/errors";

/** Loads something for a page. What is already on screen stays while it refreshes. */
export function useLoad<T>(key: string, load: () => Promise<T>, initial: () => T | null = () => null) {
  const [state, setState] = useState(() => ({ data: initial(), error: null as string | null, loading: true }));
  const latest = useRef(load);
  latest.current = load;
  const run = useRef(0);

  const reload = useCallback(() => {
    const id = ++run.current;
    setState((s) => ({ ...s, error: null, loading: true }));
    latest.current().then(
      (data) => id === run.current && setState({ data, error: null, loading: false }),
      (err) =>
        id === run.current &&
        setState((s) => ({ data: s.data, error: errorMessage(err, "Could not load this page"), loading: false }))
    );
  }, []);

  useEffect(() => {
    reload();
    return () => {
      run.current += 1;
    };
  }, [key, reload]);

  return { ...state, reload };
}

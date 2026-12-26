import { useSyncExternalStore } from "react";

/** A tiny external store: plain TypeScript writes it, React reads it with useSyncExternalStore. */
export interface Store<T extends object> {
  get(): T;
  set(patch: Partial<T> | ((prev: T) => Partial<T>)): void;
  subscribe(listener: () => void): () => void;
}

export function createStore<T extends object>(initial: T): Store<T> {
  let state = initial;
  const listeners = new Set<() => void>();
  return {
    get: () => state,
    set(patch) {
      const partial = typeof patch === "function" ? patch(state) : patch;
      const changed = (Object.keys(partial) as (keyof T)[]).some(
        (key) => !Object.is(state[key], partial[key])
      );
      if (!changed) return;
      state = { ...state, ...partial };
      for (const listener of [...listeners]) listener();
    },
    subscribe(listener) {
      listeners.add(listener);
      return () => {
        listeners.delete(listener);
      };
    },
  };
}

export function useStore<T extends object>(store: Store<T>): T {
  return useSyncExternalStore(store.subscribe, store.get, store.get);
}

/**
 * Re-renders only when the selected value changes. The selector must return a value held in the
 * state (or a primitive); building a new object or array inside it would loop.
 */
export function useStoreSelector<T extends object, S>(store: Store<T>, selector: (state: T) => S): S {
  return useSyncExternalStore(
    store.subscribe,
    () => selector(store.get()),
    () => selector(store.get())
  );
}

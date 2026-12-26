import { useCallback, useEffect, useLayoutEffect, useState, type RefObject } from "react";

const OVERSCAN = 8;

export const scrollParent = (element: HTMLElement | null): HTMLElement | null =>
  element?.closest<HTMLElement>("[data-scroll]") ?? null;

/**
 * Which rows of a long list are near the screen. The list scrolls with its page or panel (the
 * closest `data-scroll` element), so a page header can scroll away above it.
 */
export function useVirtualRows(ref: RefObject<HTMLElement | null>, count: number, rowHeight: number) {
  const [range, setRange] = useState(() => ({ start: 0, end: Math.min(count, 40) }));

  const measure = useCallback(() => {
    const list = ref.current;
    if (!list) return;
    const scroller = scrollParent(list);
    const viewport = scroller?.clientHeight || window.innerHeight || 800;
    const above = scroller
      ? scroller.getBoundingClientRect().top - list.getBoundingClientRect().top
      : -list.getBoundingClientRect().top;
    const first = Math.max(0, Math.floor(above / rowHeight) - OVERSCAN);
    const start = Math.min(first, Math.max(0, count - 1));
    const end = Math.min(count, Math.max(0, Math.ceil((above + viewport) / rowHeight)) + OVERSCAN);
    setRange((old) => (old.start === start && old.end === end ? old : { start, end }));
  }, [ref, count, rowHeight]);

  useLayoutEffect(measure);

  useEffect(() => {
    const scroller = scrollParent(ref.current);
    if (!scroller) return;
    scroller.addEventListener("scroll", measure, { passive: true });
    const observer = typeof ResizeObserver === "function" ? new ResizeObserver(measure) : null;
    observer?.observe(scroller);
    return () => {
      scroller.removeEventListener("scroll", measure);
      observer?.disconnect();
    };
  }, [ref, measure]);

  return range;
}

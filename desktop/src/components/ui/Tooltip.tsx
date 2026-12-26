import { useEffect, useLayoutEffect, useRef, useState } from "react";

const DELAY_MS = 500;

/** One tooltip for the whole window, shown for anything with `data-tip`. */
export function TooltipHost() {
  const [target, setTarget] = useState<HTMLElement | null>(null);
  const box = useRef<HTMLDivElement>(null);

  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | null = null;
    let over: HTMLElement | null = null;
    const hide = () => {
      if (timer) clearTimeout(timer);
      timer = null;
      over = null;
      setTarget(null);
    };
    const find = (event: Event) =>
      event.target instanceof Element ? event.target.closest<HTMLElement>("[data-tip]") : null;
    const onOver = (event: Event) => {
      const element = find(event);
      if (element === over) return;
      hide();
      if (!element) return;
      over = element;
      timer = setTimeout(() => setTarget(element), DELAY_MS);
    };
    const onFocus = (event: Event) => {
      const element = find(event);
      // Only for keyboard focus; a click or a returned focus should not open it.
      if (element?.matches(":focus-visible")) {
        over = element;
        setTarget(element);
      }
    };
    document.addEventListener("pointerover", onOver);
    document.addEventListener("focusin", onFocus);
    document.addEventListener("focusout", hide);
    document.addEventListener("pointerdown", hide);
    document.addEventListener("keydown", hide);
    document.addEventListener("scroll", hide, true);
    return () => {
      hide();
      document.removeEventListener("pointerover", onOver);
      document.removeEventListener("focusin", onFocus);
      document.removeEventListener("focusout", hide);
      document.removeEventListener("pointerdown", hide);
      document.removeEventListener("keydown", hide);
      document.removeEventListener("scroll", hide, true);
    };
  }, []);

  useLayoutEffect(() => {
    const element = box.current;
    if (!element || !target?.isConnected) return;
    const anchor = target.getBoundingClientRect();
    const { offsetWidth: width, offsetHeight: height } = element;
    const left = Math.min(Math.max(8, anchor.left + anchor.width / 2 - width / 2), window.innerWidth - width - 8);
    const above = anchor.top - height - 8;
    element.style.left = `${left}px`;
    element.style.top = `${above >= 8 ? above : anchor.bottom + 8}px`;
  }, [target]);

  const text = target?.getAttribute("data-tip");
  if (!text) return null;
  return (
    <div ref={box} className="tooltip" role="presentation" aria-hidden="true">
      {text}
    </div>
  );
}
